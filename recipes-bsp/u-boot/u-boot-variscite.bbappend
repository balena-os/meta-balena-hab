# HAB support for u-boot-variscite. Its recipe name has no version, the
# device repositories set PV. No version is supported on scarthgap, so the
# build stops before fetching, see hab-bootloader-check.bbclass
require u-boot-hab.inc

do_configure:prepend:mx8m-generic-bsp () {
    for machine in ${UBOOT_MACHINE}; do
        cat ${WORKDIR}/security.cfg >> ${S}/configs/${machine}_defconfig
    done
}
