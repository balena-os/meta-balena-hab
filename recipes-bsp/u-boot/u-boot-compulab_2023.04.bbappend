# See hab-bootloader-check.bbclass
HAB_UBOOT_SUPPORTED = "1"

SRC_URI:append:mx8m-generic-bsp = " file://spl-size.cfg"

SRC_URI:append:iot-gate-imx8 = " \
    file://iot-gate-imx8-extend-the-load-address-for-FDT-files.patch \
    file://iot-gate-imx8-add-placeholder-for-IVT-offset-to-envi.patch \
    file://iot-gate-imx8-add-placeholder-for-DTB-IVT-offset-to-.patch \
"

SRC_URI:append:iot-gate-imx8plus = " \
    file://compulab-imx8m-plus-adjust-environment-for-secure-bo.patch \
    file://u-boot-compulab-iot-gate-imx8plus-configure-for-secu.patch \
"

do_configure:prepend:mx8m-generic-bsp () {
    cat ${UNPACKDIR}/spl-size.cfg >> ${S}/configs/${MACHINE}_defconfig
}
