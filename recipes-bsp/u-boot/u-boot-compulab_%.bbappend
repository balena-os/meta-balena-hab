# HAB support common to every u-boot-compulab version. Each supported version
# has its own append, u-boot-compulab_<version>.bbappend
require u-boot-hab.inc

do_configure:prepend:mx8m-generic-bsp () {
    cat ${UNPACKDIR}/security.cfg >> ${S}/configs/${MACHINE}_defconfig
    cat ${UNPACKDIR}/fit-fdt-signature.cfg >> ${S}/configs/${MACHINE}_defconfig
    # loadaddr, where the environment unpacks the kernel bundle, has to be the
    # address it is signed for
    echo "CONFIG_SYS_LOAD_ADDR=${HAB_KERNEL_LOAD_ADDR}" >> ${S}/configs/${MACHINE}_defconfig
}

# The environment patches load the device tree at HAB_DTB_LOAD_ADDR
UBOOT_VARS:append:mx8m-generic-bsp = " HAB_DTB_LOAD_ADDR"
