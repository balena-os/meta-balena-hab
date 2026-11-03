DEPENDS:append = " coreutils-native curl-native jq-native ca-certificates-native xxd-native nxp-cst-signer-native"

inherit deploy

BALENA_SIGN_SLOT_INDEX ?= "0"
BALENA_SIGN_CERTS_KEY_LENGTH ?= "4096"
SIGN_HAB_TYPE ?= "hab"
# This is the IVT_SIZE macro in U-boot, 0x20
IVT_SIZE_D = "32"

image_size() {
    echo "$(stat -L -c %s ${1})"
}


# Signed kernel bundle and device trees
#
# The kernel bundle is the balena bootloader, the kernel linux-balena-bootloader
# builds with its initramfs. It and the device trees are files in the balena-imx
# partition, each signed for the address U-Boot loads it at. The kernel bundle
# is gzipped again after signing, what is signed is its unpacked content.
#
# Layout of a signed image
#
#                  Offset in the image         Address in DDR
# +--------------+ 0x0                         HAB_LOAD_ADDR        -
# |              |                                                  |
# |  Image data  |                                                  |
# |              |                                                  |
# +--------------+                                                   > Signed
# |  Zero fill   |                                                  |  block
# +--------------+ IVT offset, 12 KiB aligned  + IVT offset         |
# |     IVT      | Points to the CSF                                |
# +--------------+ IVT offset + 0x20           + IVT offset + 0x20  -
# |     CSF      | Signature of the signed block, up to CSF_PAD_SIZE (0x2000)
# +--------------+ End of the image
#
# do_hab_ivt writes the IVT offsets to hab_auth. U-Boot is built with them in
# its environment, as ivt_offset for the kernel bundle and dtb_ivt_offset for
# the device trees.
#
# Authentication by U-Boot
#
#   balena-imx partition                     DDR
#   +-----------+    booti unpacks it        +--------------------------------+
#   | /Image.gz | -------------------------> | loadaddr, HAB_KERNEL_LOAD_ADDR |
#   +-----------+                            +--------------------------------+
#   | /*.dtb    | -------------------------> | fdt_addr_r, HAB_DTB_LOAD_ADDR  |
#   +-----------+    U-Boot loads it         +--------------------------------+
#
#   Before booting them, for each one:
#   1. U-Boot reads the IVT at its address + ivt_offset or dtb_ivt_offset, and
#      checks that its self pointer is that address and that it points to a CSF.
#   2. HAB in the boot ROM checks the CSF. The SRK table in it against the SRK
#      hash in the fuses, the CSF and IMG certificates against the SRK, and the
#      IMG signature over the signed block.
#   3. If it fails, U-Boot panics on a closed device. On an open one HAB only
#      records the failure, which hab_status shows.

do_hab_ivt() {
    _signing_artifact="${1}"
    _load_addr="${2}"

    if [ -z "${_signing_artifact}" ] || [ -z "${_load_addr}" ]; then
        bbfatal "Both signing artifact and load address required"
    fi

    _image_size_d=$(image_size "${_signing_artifact}")
    _image_size=$(printf "0x%x" ${_image_size_d})
    # Pad to a multiple of 12 KiB. U-Boot has a single dtb_ivt_offset, so the
    # device trees must all round up to the same multiple to have the IVT at
    # the same offset. The U-Boot recipes stop the build when they do not
    _align_size=12288
    _padsize_d="$( expr \( $_image_size_d + $_align_size - 1 \) / $_align_size \* $_align_size)"
    _padsize=$(printf "0x%x" ${_padsize_d})
    _ivt_artifact="${_signing_artifact}.ivt"

    # Pad for IVT
    objcopy -I binary -O binary --pad-to ${_padsize_d} --gap-fill=0x00 "${_signing_artifact}" "${_ivt_artifact}"

    _ivt_off=$(printf 0x%x ${_padsize})
    echo "$(basename "${_signing_artifact}")_IVT_OFFSET=${_ivt_off}" >> "${STAGING_DIR_HOST}/hab_auth"
    _load_addr_d=$(printf "%d" ${_load_addr})
    _ivt_ptr=$(printf 0x%x $(expr ${_load_addr_d} + ${_padsize_d}))
    _csf_ptr=$(printf 0x%x $(expr ${_load_addr_d} + ${_padsize_d} + ${IVT_SIZE_D} ))

    bbnote "_load_addr ${_load_addr} _image_size ${_image_size} _padsize ${_padsize} _ivt_off ${_ivt_off} _ivt_ptr ${_ivt_ptr} _csf_ptr ${_csf_ptr}"
    # Append the IVT, little endian: header, entry (load address), reserved,
    # DCD pointer, boot data, self pointer, CSF pointer, reserved
    python3 -c 'import struct, sys; sys.stdout.buffer.write(struct.pack("<8I", *(int(v, 0) for v in sys.argv[1:])))' \
        0x402000D1 ${_load_addr} 0 0 0 ${_ivt_ptr} ${_csf_ptr} 0 >> "${_ivt_artifact}"
}

# Write the imx_signer configuration of the CSFs to the given path.
# imx_signer reads the keys in this order, keep them all and in the same order
prepare_imx_signer_cfg() {
    if [ "${BALENA_SIGN_SLOT_INDEX}" -lt "0" ] || [ "${BALENA_SIGN_SLOT_INDEX}" -gt "3" ]; then
        bbfatal "Invalid slot index ${BALENA_SIGN_SLOT_INDEX} - expected between 0 and 3"
    fi
    _slot_index_1=$(expr ${BALENA_SIGN_SLOT_INDEX} + 1)
    _cert_suffix="_1_sha256_${BALENA_SIGN_CERTS_KEY_LENGTH}_65537_v3_usr_crt.pem"
    cat << EOF > "${1}"
header_version=4.2
header_eng=CAAM
header_eng_config=0
srktable_file=../SRK_table.bin
srk_source_index=${BALENA_SIGN_SLOT_INDEX}
nocak_file=
csfk_file=CSF${_slot_index_1}${_cert_suffix}
unlock_engine=CAAM,OCOTP
unlock_features=MID,RNG,SRK REVOKE
unlock_uid=
img_verification_index=0
img_target_index=2
img_file=IMG${_slot_index_1}${_cert_suffix}
auth_verification_index=2
EOF
}

# hab_imx_signer <input> <output> [blocks]
#
# Sign a HAB image with imx_signer, which finds the blocks to sign from the
# IVTs in it, and write the signed image to the output path, which can be the
# input. Its cst has the server sign the CSFs.
#
# With blocks, the image must have a single IVT and imx_signer must sign
# exactly these blocks, given as "<address> <offset> <length>" in hexadecimal,
# as the CSF lists them.
#
# imx_signer writes the CSFs and signed-<image> to the current directory, so
# each call runs it in its own directory under HAB_IMX_SIGNER_DIR
hab_imx_signer() {
    _input=$(realpath "${1}")
    _output="${2}"
    _expected="${3}"

    if [ -z "${SIGN_API}" ] || [ -z "${SIGN_API_KEY}" ] || [ -z "${SIGN_HAB_PKI_ID}" ]; then
        bbfatal "SIGN_API, SIGN_API_KEY and SIGN_HAB_PKI_ID must be defined"
    fi

    mkdir -p ${HAB_IMX_SIGNER_DIR}
    _dir=$(mktemp -d ${HAB_IMX_SIGNER_DIR}/sign.XXXXXX)
    prepare_imx_signer_cfg ${_dir}/imx_signer.cfg

    # SIG_DATA_PATH is only a prefix, the shim replaces it with the PKI tree
    # path on the server
    if ! (cd ${_dir} && \
            SIG_TOOL_PATH="${STAGING_DATADIR_NATIVE}/balena-sign-cst" \
            SIG_DATA_PATH="${_dir}/pki" \
            SIGN_API="${SIGN_API}" SIGN_API_KEY="${SIGN_API_KEY}" \
            SIGN_IMX_PKI_ID="${SIGN_HAB_PKI_ID}" SIGN_HAB_TYPE="${SIGN_HAB_TYPE}" \
            CURL_CA_BUNDLE="${STAGING_DIR_NATIVE}/etc/ssl/certs/ca-certificates.crt" \
            imx_signer -d -i "${_input}" -c ${_dir}/imx_signer.cfg); then
        bbfatal "imx_signer failed to sign ${_input}"
    fi

    # imx_signer writes a CSF for each IVT it signs into the image. Check that
    # it signed something and that each CSF is in the signed image
    _signed="${_dir}/signed-$(basename "${_input}")"
    _csfs=$(ls ${_dir}/csf_image*.bin 2>/dev/null || true)
    if [ -z "${_csfs}" ]; then
        bbfatal "imx_signer signed nothing in ${_input}"
    fi
    if [ -n "${_expected}" ]; then
        # imx_signer signs every IVT it finds. Check it found only the one
        # expected, and not data in the image that looks like an IVT
        _blocks=$(sed -n 's/.*Blocks = \(0x[0-9A-F]* 0x[0-9A-F]* 0x[0-9A-F]*\) .*/\1/p' ${_dir}/csf_image*.txt)
        if [ "${_blocks}" != "${_expected}" ]; then
            bbfatal "imx_signer signed ${_blocks} in ${_input}, expected only ${_expected}"
        fi
    fi
    for _csf in ${_csfs}; do
        if ! python3 -c 'import sys; sys.exit(open(sys.argv[1], "rb").read() not in open(sys.argv[2], "rb").read())' \
                "${_csf}" "${_signed}"; then
            bbfatal "$(basename ${_csf}) is not in the signed ${_input}"
        fi
    done
    mv "${_signed}" "${_output}"
    rm -rf ${_dir}
}
# The key only authorizes the requests, it does not change what is signed.
# Keep it out of the task hashes, and so out of the signature files that are
# stored with the sstate objects
hab_imx_signer[vardepsexclude] += "SIGN_API_KEY"

do_sign_hab() {
    _signing_artifact="${1}"
    _load_addr="${HAB_LOAD_ADDR}"

    if [ -z "${_signing_artifact}" ]; then
        bbfatal "Artifact name to sign is required"
    fi
    bbnote "Signing ${_signing_artifact}"
    if [ -z "${HAB_LOAD_ADDR}" ]; then
        bbfatal "Load address is required"
    fi

    # do_hab_ivt writes the padded image with the IVT to <artifact>.ivt
    do_hab_ivt ${_signing_artifact} ${HAB_LOAD_ADDR}
    _ivt_artifact="${_signing_artifact}.ivt"

    # The image is signed from the load address up to the IVT, which
    # do_hab_ivt appended at the end
    _csf_off=$(image_size ${_ivt_artifact})
    hab_imx_signer ${_ivt_artifact} ${_signing_artifact} \
        "$(printf "0x%08X 0x%08X 0x%08X" ${HAB_LOAD_ADDR} 0 ${_csf_off})"

    # Check that only the CSF was appended to the image
    if ! cmp -s -n ${_csf_off} ${_ivt_artifact} ${_signing_artifact} || \
            [ "$(image_size ${_signing_artifact})" -le "${_csf_off}" ]; then
        bbfatal "${_signing_artifact} is not the IVT image with its CSF appended"
    fi
}

do_sign_ahab() {
    bbfatal "Unimplemented AHAB signing"
}

do_sign() {
    if [ -z "${SIGNING_ARTIFACTS}" ]; then
        bbfatal "No artifacts to sign"
    fi
    bbnote "Signing ${SIGNING_ARTIFACTS}"
    for SIGNING_ARTIFACT in ${SIGNING_ARTIFACTS}; do
        do_sign_${SIGN_HAB_TYPE} ${SIGNING_ARTIFACT}
    done
}

do_sign[depends] += " \
    coreutils-native:do_populate_sysroot \
    curl-native:do_populate_sysroot \
    jq-native:do_populate_sysroot \
    ca-certificates-native:do_populate_sysroot \
"
do_sign[network] = "1"
# The directories of the hab_imx_signer calls, emptied when the task starts so
# that it does not keep those of an interrupted run
HAB_IMX_SIGNER_DIR = "${WORKDIR}/imx-signer"
do_sign[cleandirs] = "${HAB_IMX_SIGNER_DIR}"

do_sign[vardeps] += " \
    SIGN_API \
    SIGN_HAB_PKI_ID \
    SIGN_AHAB_PKI_ID \
    SIGN_HAB_TYPE \
"

do_deploy:append() {
    for SIGNING_ARTIFACT in ${SIGNING_ARTIFACTS}; do
        if [ -f "${SIGNING_ARTIFACT}.signed" ]; then
            install -m 0644 "${SIGNING_ARTIFACT}.signed" "${DEPLOYDIR}/$(basename ${SIGNING_ARTIFACT})"
        fi
    done
}
