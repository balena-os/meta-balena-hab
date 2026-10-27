# The BSP chooses the bootloader and its version, this layer only adds HAB
# support on top. The append of each U-Boot it supports sets
# HAB_UBOOT_SUPPORTED. Fail when the recipe that provides virtual/bootloader
# has none, before fetching it, instead of building it without HAB support
# for the signed images. Only that recipe is checked, when it is built.
HAB_UBOOT_SUPPORTED ?= "0"

python () {
    if d.getVar('PN') == d.getVar('PREFERRED_PROVIDER_virtual/bootloader'):
        d.appendVarFlag('do_fetch', 'prefuncs', ' hab_check_bootloader')
}

python hab_check_bootloader () {
    if d.getVar('HAB_UBOOT_SUPPORTED') != '1':
        bb.fatal("meta-balena-hab has no HAB support for %s %s, the virtual/bootloader"
                 % (d.getVar('PN'), d.getVar('PV')))
}
