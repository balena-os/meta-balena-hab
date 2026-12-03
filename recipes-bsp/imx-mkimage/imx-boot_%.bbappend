inherit hab

python __anonymous () {
    # The imx-boot recipe names the images it builds
    # imx-boot${BOOT_VARIANT}-${MACHINE}-<config>.bin-<target>, for each config
    # in UBOOT_CONFIG and target in IMXBOOT_TARGETS. It composes the names in
    # its compile loop, so compose the same ones here
    boot_variant = d.getVar('BOOT_VARIANT') or ""
    machine = d.getVar('MACHINE')
    d.setVar('SIGNING_ARTIFACTS', " ".join(
        f"imx-boot{boot_variant}-{machine}-{config}.bin-{target}"
        for config in (d.getVar('UBOOT_CONFIG') or "").split()
        for target in (d.getVar('IMXBOOT_TARGETS') or "").split()))
}

# Layout of the signed imx-boot image
#
# It is written at the start of the eMMC boot0 partition. The offsets are the
# ones mkimage prints in its log. imx_signer finds the IVTs in the image and
# signs the blocks 1, 2 and 3 in this order, as block 3 covers the FIT CSF.
# It writes each CSF where mkimage left room for it, which its IVT points to.
#
#                    Offset in the image         Loaded by, to       Blocks
# +----------------+ 0x0                         Boot ROM, OCRAM     -
# | IVT, boot data |                                                 |
# | SPL            |                                                 1
# | DDR firmware   |                                                 |
# +----------------+ csf_off                                         -
# | SPL CSF        |
# +----------------+ sld_header_off              SPL, DDR            -  -
# | FIT FDT        |                                                 |  |
# +----------------+ sld_header_off + 0x1000                         2  |
# | FIT IVT        |                                                 |  |
# +----------------+ sld_csf_off                                     -  |
# | FIT CSF        |                                                    3
# +----------------+ fit-fdt csf_off - 0x20                             |
# | FIT FDT IVT    |                                                    |
# +----------------+ fit-fdt csf_off                                    -
# | FIT FDT CSF    |
# +----------------+ fit-fdt csf_off + 0x1fe0    SPL, DDR            -
# | U-Boot, DTB    |                                                 |
# +----------------+                             SPL, OCRAM          2
# | ATF            |                                                 |
# +----------------+                                                 -
#
# 1: SPL block, the IVT, boot data, SPL and DDR firmware. Signed by the SPL
#    CSF, the boot ROM authenticates it.
# 2: FIT block, the FIT FDT and IVT, U-Boot, its DTB and ATF. Signed by the FIT
#    CSF, the SPL authenticates it once it has loaded the images.
# 3: FIT FDT block, the FIT FDT, IVT and CSF and the FIT FDT IVT. Signed by
#    the FIT FDT CSF, the SPL authenticates it before it reads the FIT
#    (CONFIG_IMX_SPL_FIT_FDT_SIGNATURE).
do_sign_hab() {
    hab_imx_signer ${S}/${1} ${S}/${1}
}

do_efuses() {
    SIGN_HAB_TYPE="${SIGN_HAB_TYPE}"

    if [ "x${SIGN_API}" = "x" ]; then
        bbnote "Signing API not defined"
        return 1
    fi

    if [ "x${SIGN_API_KEY}" = "x" ]; then
        bbfatal "Signing API key must be defined"
    fi

    if [ "${SIGN_HAB_TYPE}" = "hab" ]; then
        if [ "x${SIGN_HAB_PKI_ID}" = "x" ]; then
            bbfatal "HAB PKI ID must be defined"
        else
            SIGN_IMX_PKI_ID=${SIGN_HAB_PKI_ID}
        fi
    fi

    if [ "${SIGN_HAB_TYPE}" = "ahab" ]; then
        if [ "x${SIGN_AHAB_PKI_ID}" = "x" ]; then
            bbfatal "AHAB PKI ID must be defined"
        else
            SIGN_IMX_PKI_ID=${SIGN_AHAB_PKI_ID}
        fi
    fi

    if [ -z "${SIGN_IMX_PKI_ID}" ]; then
        bbfatal "PKI ID must be defined"
    fi

    _tmpdir=$(mktemp -d)
    # In a file, so that the key is not in the command line
    printf 'X-API-Key: %s\n' "${SIGN_API_KEY}" > "${_tmpdir}/headers"
    _timeout=60
    _status=$(CURL_CA_BUNDLE="${STAGING_DIR_NATIVE}/etc/ssl/certs/ca-certificates.crt" \
        curl --retry 5 --silent --show-error --max-time ${_timeout} -w "%{http_code}" \
        "${SIGN_API}/imx/efuses/${SIGN_IMX_PKI_ID}" -X GET -H "Content-Type: application/json" \
        -H "@${_tmpdir}/headers" --output "${_tmpdir}/response") || _status="error $?"
    case "${_status}" in
        2*)
            jq -r ".efuses" < "${_tmpdir}/response" | base64 -d > "${WORKDIR}/efuses.bin" || _status="invalid response"
            ;;
    esac
    rm -rf "${_tmpdir}"
    case "${_status}" in
        2*) ;;
        *) bbfatal "Failed to fetch the efuses of ${SIGN_IMX_PKI_ID}: ${_status}" ;;
    esac

    # lock.scr programs these words into the fuses, which cannot be undone.
    # The HAB SRK hash is a SHA-256, 8 words
    if [ "${SIGN_HAB_TYPE}" = "hab" ] && [ "$(stat -c %s "${WORKDIR}/efuses.bin")" -ne 32 ]; then
        bbfatal "The efuses of ${SIGN_IMX_PKI_ID} are not a 32 byte SRK hash"
    fi
    if [ ! -s "${WORKDIR}/efuses.bin" ]; then
        bbfatal "The efuses of ${SIGN_IMX_PKI_ID} are empty"
    fi
    # Generate efuses programming script
    xxd -e -g 4 -c 4 -u "${WORKDIR}/efuses.bin" | awk '{print "0x" $2}' | awk 'BEGIN {BANK=5; ADDR=0;} { BANK+=(ADDR==0); $0="fuse prog "BANK" "ADDR" "$0; ADDR+=1 ; ADDR%=4;}1' > ${WORKDIR}/lock.scr
}

do_deploy:append() {
    install -m 0644 "${WORKDIR}/efuses.bin" "${DEPLOYDIR}/efuses.bin"
    install -m 0644 ${WORKDIR}/lock.scr "${DEPLOYDIR}/lock.scr"
}

do_efuses[depends] += " \
    coreutils-native:do_populate_sysroot \
    curl-native:do_populate_sysroot \
    jq-native:do_populate_sysroot \
    ca-certificates-native:do_populate_sysroot \
    xxd-native:do_populate_sysroot \
"
do_efuses[network] = "1"

# See hab_imx_signer
do_efuses[vardepsexclude] += "SIGN_API_KEY"
do_efuses[vardeps] += " \
    SIGN_API \
    SIGN_HAB_PKI_ID \
    SIGN_AHAB_PKI_ID \
    SIGN_HAB_TYPE \
"
addtask sign after do_compile before do_install
addtask efuses after do_sign before do_deploy
