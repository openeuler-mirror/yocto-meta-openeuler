.. _command_index_runqemu:

qemu仿真命令-runqemu
####################

该命令是对poky自带的runqemu做了外层包装，配合yocto-meta-openeuler构建qemu镜像默认添加了qemu仿真功能，实现在当前构建目录下的qemu仿真。该功能是在openEuler构建容器下实现的，即所应用的qemu-system工具来自于构建容器中nativesdk下的qemu-system，调用逻辑图如下所示：

.. image:: ../../../../image/oebuild/qemu-invoke.png

runqemu 的运作离不开 poky 环境的初始化，其构建目标须生成 qemuboot.conf 文件。runqemu 会依据此文件参数启动，若文件不存在，则会报错，显示"qemuboot.conf not exists"等提示。yocto-meta-openeuler 在"meta-openeuler/recipes-core/images/qemu.inc"中默认添加了'IMAGE_CLASSES += "qemuboot"'，确保构建 qemu 镜像时会自动生成 qemuboot.conf。
然而，鉴于 CPU 架构的差异，不同架构的 qemuboot 配置也各有千秋。openEuler 针对支持的四个架构提供了特定配置，这些配置文件位于"meta-openeuler/conf/machine"目录下，分别为 generic-x86-64.conf、qemu-aarch64.conf、qemu-arm.conf 和 qemu-riscv64.conf。每个文件中，"# qemuboot options"部分即为 qemuboot 的相关配置。用户可根据实际开发需求进行定制化修改，但请注意，每次修改后须重新进行构建。

.. note::

    oebuild runqemu 默认使用 tap 网络；在参数中追加 poky runqemu 原生的
    ``slirp`` 位置参数即可切换为 QEMU 用户态网络。除 ``slirp`` 外，其余
    参数与 poky runqemu 一致，详细参数可参考 poky 的 runqemu 文档。大部分
    场景属于无图形化启动，因此通常需要添加 ``nographic`` 参数：

    * 默认 tap：``oebuild runqemu nographic``
    * slirp：``oebuild runqemu nographic slirp``

网络模式
========

oebuild runqemu 支持两种网络模式：

* **tap（默认）**：在宿主机创建 tap 网口，guest 获得固定地址，支持完整的
  二层能力和双向访问；需要宿主机提供 ``/dev/net/tun`` 和 ``NET_ADMIN`` 权限。
* **slirp**：QEMU 用户态网络，完全在用户态完成转发，不需要创建 tap 网口，
  也不需要宿主机 sudo；适合 CI/CD、无 root 权限的开发者，以及只需要
  ssh/TCP 访问的冒烟测试。使用未修改的 oebuild 时，包装容器仍会带
  ``NET_ADMIN`` 并挂载 ``/dev/net/tun``，但 runqemu 不会使用它们。

.. list-table:: tap 与 slirp 对比
   :widths: 22 39 39
   :header-rows: 1

   * - 能力
     - tap（默认）
     - slirp
   * - 宿主机权限
     - 需要 ``/dev/net/tun``、``NET_ADMIN``，tap 配置通常需要 root/sudo
     - 不需要宿主机 sudo，不创建 tap；oebuild 容器仍带 ``NET_ADMIN``
       和 ``/dev/net/tun`` 挂载
   * - guest 地址
     - 静态 ``192.168.7.2/24``，网关 ``192.168.7.1``
     - 静态 ``192.168.7.2/24`` 加 DHCP 地址（默认从 ``192.168.7.15`` 开始），
       网关均为 ``192.168.7.1``
   * - 宿主机访问 guest
     - 直接访问 ``192.168.7.2``，端口不受限
     - 通过端口转发访问 ``127.0.0.1:2222`` （ssh），其他端口需额外 hostfwd
   * - guest 访问宿主机
     - 直接访问 ``192.168.7.1``
     - 访问 ``192.168.7.1`` （slirp 虚拟网关）
   * - guest 访问外网
     - 需要宿主机配置转发/NAT
     - 由 QEMU 用户态 NAT 提供，TCP/UDP/DNS/ICMP 可用
   * - L2/组播/入站
     - 支持
     - 不支持 L2/广播/组播；除 hostfwd 外无任意入站
   * - 典型场景
     - 本地调试、K3s/macvlan、网络协议测试
     - CI/CD 冒烟、ssh/scp、无 sudo 环境

tap 模式（默认）
----------------

不追加 ``slirp`` 时保持原有行为。oebuild 启动的容器挂载
``/dev/net/tun``、构建目录和源码目录，并添加 ``NET_ADMIN`` 能力；runqemu
负责创建 tap 网口并完成 guest 网络配置。guest 默认使用 ``192.168.7.2/24``、
网关 ``192.168.7.1``，宿主机可以直接 ``ssh root@192.168.7.2``。

.. note::

    tap 模式依赖宿主机允许创建 tun/tap 设备。CI/CD 环境通常不开放该权限，
    此时请使用下面的 slirp 模式。

slirp 模式
----------

oebuild 没有新增网络模式参数，``slirp`` 是 poky runqemu 的原生位置参数，
会被原样透传：

.. code-block:: console

    # 默认 tap
    $ oebuild runqemu nographic

    # slirp：直接使用 runqemu 的 slirp 位置参数
    $ oebuild runqemu nographic slirp

.. note::

    oebuild 启动的容器仍按 tap 模式准备：会挂载 /dev/net/tun 并添加
    NET_ADMIN 能力，但 runqemu 在 slirp 模式下不会创建 tap 网口，也不会
    调用 sudo。如果运行环境连容器级的 NET_ADMIN 或 /dev/net/tun 挂载
    都不允许，可以跳过 oebuild 包装器，在构建容器或 host 构建环境中直接
    执行 runqemu ... slirp（见 CI/CD 一节）。

slirp 模式下 runqemu 不创建 tap 网口；oebuild 容器仍然使用
``--network host``，因此端口转发在宿主机回环地址上可见。机器配置
``meta-openeuler/conf/machine/include/qemu.inc`` 中的 ``QB_SLIRP_OPT`` 提供
以下参数：

.. code-block:: text

    -netdev user,id=net0,net=192.168.7.0/24,host=192.168.7.1,dhcpstart=192.168.7.15,hostfwd=tcp:127.0.0.1:2222-:22

其中：

* ``net=192.168.7.0/24,host=192.168.7.1`` 与镜像的静态网络配置对齐，避免
  slirp 默认的 ``10.0.2.0/24`` 与 ``192.168.7.2/.1`` 形成两个默认网关；
* ``dhcpstart=192.168.7.15`` 给静态地址 ``.2`` 留出空间，DHCP 从 ``.15``
  开始分配；
* ``hostfwd=tcp:127.0.0.1:2222-:22`` 只把 guest 的 22 端口转发到宿主机
  回环地址，不暴露到其他网卡。端口被占用时 runqemu 会自动顺延，并在日志中
  打印 ``Port forward:`` / ``Port forward changed:``，请以日志中的实际端口
  为准。

启动后：

.. code-block:: console

    $ ssh -p 2222 root@127.0.0.1
    # guest 内可以访问宿主机上的服务（如 HTTP 服务）
    $ curl http://192.168.7.1:18080/
    # 也可以经用户态 NAT 访问外网（TCP/UDP/DNS/ICMP）
    $ ping -c 1 www.openeuler.org
    $ curl http://www.openeuler.org/

guest 中会同时看到 ``192.168.7.2/24``（静态配置）和 ``192.168.7.15/24``
（DHCP），两条默认路由都指向 ``192.168.7.1``，这是预期行为。断言只有单一
地址或单一默认路由的测试需要相应调整。

.. note::

    slirp 不支持 L2/广播/组播，也不能接受除 hostfwd 之外的任意入站连接。
    外部 TCP/UDP/DNS/ICMP 经用户态 NAT 可以访问（本仓库使用 QEMU 8.2 实测），
    但依赖二层能力的测试（如 K3s macvlan、网络协议一致性测试）仍需使用 tap
    或真机。若需要临时增加入站端口，可以在 ``QB_SLIRP_OPT`` 中追加 hostfwd，
    或通过 QEMU monitor 的 ``hostfwd_add`` 动态添加。

.. note::

    ``QB_SLIRP_OPT`` 在镜像构建时写入 qemuboot.conf。修改机器配置后需要重新
    构建镜像；已有的旧镜像仍会使用 runqemu 内置的默认值（10.0.2.0/24），
    可能与镜像的静态 ``192.168.7.2/24``、网关 ``192.168.7.1`` 形成双默认
    路由。

CI/CD 中的使用约定
------------------

CI/CD 不通过 oebuild runqemu 启动 qemu，而是在构建容器内直接调用 poky 的
runqemu，并显式传入 ``slirp``：

.. code-block:: console

    $ cd "$BUILD_DIR"
    $ . "$SRC_DIR/yocto-poky/oe-init-build-env" .
    $ runqemu qemu-aarch64 nographic slirp

该方式不创建 tap 网口、不需要 ``/dev/net/tun``、sudo 或 ``NET_ADMIN``。
ssh 只在本容器的 network namespace 内通过 ``127.0.0.1`` 访问；端口可能顺延，
测试脚本应从 runqemu 日志读取实际端口，不要硬编码 2222。

目录映射（tap 模式）
--------------------

tap 模式下容器与宿主机之间的关键目录/文件映射如下图所示（slirp 模式只保留
构建目录和源码目录，不再挂载 ``/dev/net/tun``）：

.. image:: ../../../../image/oebuild/docker-folder-map.png

命令的使用范例如下：

.. code-block:: console

    oebuild runqemu nographic
    oebuild runqemu nographic slirp