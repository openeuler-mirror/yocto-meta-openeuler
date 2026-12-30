# allwinner-kernel's bsp/Kconfig sources $(BSP_TOP)platform/Kconfig and
# other fragments. linux-sunxi.inc exports BSP_TOP only on the kernel
# recipe, while make-mod-scripts runs its own `make prepare` (pulled in
# when target modules are built for the SDK) and needs the variable.
export BSP_TOP
