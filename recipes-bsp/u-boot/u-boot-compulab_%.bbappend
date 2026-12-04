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

# booti authenticates the kernel bundle and the device tree where the
# environment loads them, check that they are the addresses they are signed for
HAB_UBOOT_ENV_LOAD_ADDRS = "loadaddr=HAB_KERNEL_LOAD_ADDR fdt_addr=HAB_DTB_LOAD_ADDR"
HAB_UBOOT_ENV_LOAD_ADDRS:iot-gate-imx8plus = "loadaddr=HAB_KERNEL_LOAD_ADDR fdt_addr_r=HAB_DTB_LOAD_ADDR"

python do_check_hab_load_addr () {
    checks = [c.split('=', 1) for c in d.getVar('HAB_UBOOT_ENV_LOAD_ADDRS').split()]

    # Read the default environment from u-boot.bin, where it is a list of
    # NUL terminated name=value strings. u-boot-initial-env is not the same,
    # the tool that writes it does not get the UBOOT_VARS from config_resin.h
    for machine in d.getVar('UBOOT_MACHINE').split():
        with open(os.path.join(d.getVar('B'), machine, 'u-boot.bin'), 'rb') as f:
            binary = f.read()
        for name, var in checks:
            signed = d.getVar(var)
            key = b'\0' + name.encode() + b'='
            values = set()
            start = binary.find(key)
            while start != -1:
                start += len(key)
                values.add(binary[start:binary.index(b'\0', start)].decode(errors='replace').strip())
                start = binary.find(key, start)
            if not values:
                bb.fatal("%s is not in the U-Boot environment of %s, it has to load at %s %s"
                         % (name, machine, var, signed))
            for value in values:
                # U-Boot reads addresses in the environment as hex, with or without 0x
                try:
                    matches = int(value, 16) == int(signed, 16)
                except ValueError:
                    matches = False
                if not matches:
                    bb.fatal("U-Boot %s loads at %s=%s, but it is signed for %s %s, HAB authentication would fail"
                             % (machine, name, value, var, signed))
            bb.note("U-Boot %s: %s=%s matches %s" % (machine, name, ' '.join(values), var))
}
do_check_hab_load_addr[vardeps] += "HAB_KERNEL_LOAD_ADDR HAB_DTB_LOAD_ADDR"
addtask check_hab_load_addr after do_compile before do_install
