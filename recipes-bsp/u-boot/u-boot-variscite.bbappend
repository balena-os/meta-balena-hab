# HAB support for u-boot-variscite. Its recipe name has no version, the
# device repositories set PV. Only 2026.04 is supported, the build stops
# before fetching any other version, see hab-bootloader-check.bbclass
require u-boot-hab.inc

HAB_UBOOT_SUPPORTED = "${@'1' if d.getVar('PV') == '2026.04' else '0'}"

# Load the compressed kernel bundle out of the way of the unpacked one, which
# can then be up to 124M, and the device tree at the address it is signed for.
# Add the IVT offsets, which config_resin.h defines, and check the kernel is
# unpacked at the address it is signed for. This runs after all the patches,
# as the BSP layer patches the same lines.
HAB_IMG_ADDR ?= "0x70000000"
hab_variscite_env() {
    env="${S}/board/variscite/imx8mp_var_dart/imx8mp_var_dart.env"
    kernel_ivt=$(sed -n 's/^#define KERNEL_SIGN_IVT_OFFSET //p' ${S}/include/config_resin.h)
    dtb_ivt=$(sed -n 's/^#define DTB_SIGN_IVT_OFFSET //p' ${S}/include/config_resin.h)
    if [ -z "$kernel_ivt" ] || [ -z "$dtb_ivt" ]; then
        bbfatal "IVT offsets not found in config_resin.h"
    fi
    if ! grep -q "^CONFIG_SYS_LOAD_ADDR=${HAB_KERNEL_LOAD_ADDR}$" ${S}/configs/imx8mp_var_dart_defconfig; then
        bbfatal "The kernel is not unpacked at ${HAB_KERNEL_LOAD_ADDR}, where it is signed for"
    fi
    sed -i -e 's/^img_addr=.*/img_addr=${HAB_IMG_ADDR}/' \
        -e 's/^fdt_addr_r=.*/fdt_addr_r=${HAB_DTB_LOAD_ADDR}/' \
        -e 's/^fdt_addr=.*/fdt_addr=${HAB_DTB_LOAD_ADDR}/' \
        -e '/^ivt_offset=/d' -e '/^dtb_ivt_offset=/d' "$env"
    printf 'ivt_offset=%s\ndtb_ivt_offset=%s\n' "$kernel_ivt" "$dtb_ivt" >> "$env"
    for v in img_addr=${HAB_IMG_ADDR} fdt_addr_r=${HAB_DTB_LOAD_ADDR} fdt_addr=${HAB_DTB_LOAD_ADDR}; do
        grep -q "^$v$" "$env" || bbfatal "Failed to set $v in the U-Boot environment"
    done
}
do_configure:prepend:imx8mp-var-dart-pl1000pp() {
    hab_variscite_env
}
