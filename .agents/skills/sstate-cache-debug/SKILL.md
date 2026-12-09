---
name: sstate-cache-debug
description: '诊断 BitBake sstate-cache 未命中、native 任务意外重建时使用。覆盖用 bitbake -S none 生成 sigdata、bitbake-diffsigs 对比任务签名、直接解析 siginfo（zstd+json）定位哈希差异根因、machine conf 中误用 export 导致 native 哈希污染、SRC_URI 绝对路径泄漏（patchdir/destsuffix）、MULTILIB_GLOBAL_VARIANTS 分裂 allarch、hash equivalence（hashserve/unihash）配置与传播斩断、活 hash 剪枝与重复统计等。触发关键词：sstate-cache、缓存未命中、sstate miss、bitbake-diffsigs、sigdata、siginfo、任务哈希、native 重建、BB_BASEHASH_IGNORE_VARS、ROOTFS_PACKAGE_ARCH、export、patchdir、destsuffix、MULTILIB_GLOBAL_VARIANTS、hashserve、unihash、hash equivalence、缓存剪枝、sstate 重复。'
argument-hint: "描述意外重建的 recipe 与两个构建目录，例如 'cmake-native 在 qemu-aarch64 与 raspberrypi4-64 间未共享 sstate'"
---

# Skill: sstate-cache-debug — 用 bitbake-diffsigs 诊断 sstate 缓存未命中

本技能覆盖如何诊断 BitBake sstate-cache 条目为何在不同构建目录或机器间未被
复用，提供对比任务签名、定位根因、应用修复的分步流程——基于 openEuler
Embedded 工作区。与 `sstate-optimizer` agent 互补：该 agent 侧重性能优化策略，
本技能侧重具体的 miss 诊断与修复操作。

---

## 前置条件

- 已激活 Python venv：`source <workspace-root>/.venv/bin/activate`
- 至少完成过一次构建（sstate 已填充且 `tmp/stamps/` 存在）
- 两个容器在运行（`docker ps` 验证）：每个构建目录一个

> 本文示例在构建容器内直接执行 `bitbake`；也可在宿主用 `oebuild bitbake ...`
> 触发（见 oebuild 技能），二者等价。

容器映射（用 `docker inspect <name>` 确认）：

- `<container-A>` → `build/qemu-aarch64`
- `<container-B>` → `build/raspberrypi4-64`

> 容器名为 Docker 自动生成的随机名，请按你实际的容器名替换。

---

## 第 1 步：确认意外重建

当 native 包（如 `cmake-native`、`python3-native`）意外重建时，先确认 sstate
未命中：

```bash
# 在新构建对应的容器内
docker exec <container-B> bash -c "
  cd /home/openeuler/build/raspberrypi4-64 &&
  source /usr1/openeuler/src/yocto-poky/oe-init-build-env . >/dev/null 2>&1 &&
  bitbake -e cmake-native 2>/dev/null | grep '^SSTATE_DIR='
"
```

确认两个构建共享同一 `SSTATE_DIR`（指向 `${OPENEULER_SP_DIR}/sstate-cache`）。

---

## 第 2 步：不执行任务生成 sigdata

用 `bitbake -S none` 仅计算并写入签名文件，不运行任何任务：

```bash
# qemu-aarch64 容器
docker exec <container-A> bash -c "
  cd /home/openeuler/build/qemu-aarch64 &&
  source /usr1/openeuler/src/yocto-poky/oe-init-build-env . >/dev/null 2>&1 &&
  bitbake -S none cmake-native 2>&1 | tail -3
"

# raspberrypi4-64 容器
docker exec <container-B> bash -c "
  cd /home/openeuler/build/raspberrypi4-64 &&
  source /usr1/openeuler/src/yocto-poky/oe-init-build-env . >/dev/null 2>&1 &&
  bitbake -S none cmake-native 2>&1 | tail -3
"
```

sigdata 文件写入：

```
tmp/stamps/<arch>/<recipe-name>/<version>.do_<task>.sigdata.<hash>
```

native 包的 arch 为 `x86_64-linux`。

---

## 第 3 步：定位 sigdata 并对比哈希

```bash
# 列出两个构建中 cmake-native 的 sigdata
ls build/qemu-aarch64/tmp/stamps/x86_64-linux/cmake-native/
ls build/raspberrypi4-64/tmp/stamps/x86_64-linux/cmake-native/
```

若同一任务（如 `do_compile`）的文件名哈希（`.sigdata.` 之后的部分）在两个
构建间不同，sstate 就不会被复用。

---

## 第 4 步：运行 bitbake-diffsigs

在宿主机上运行 `bitbake-diffsigs`（两个构建共享宿主机 `src/` 挂载）：

```bash
# 先激活 venv
source <workspace-root>/.venv/bin/activate

SIG1=<workspace-root>/build/qemu-aarch64/tmp/stamps/x86_64-linux/cmake-native/<version>.do_compile.sigdata.<hash1>
SIG2=<workspace-root>/build/raspberrypi4-64/tmp/stamps/x86_64-linux/cmake-native/<version>.do_compile.sigdata.<hash2>

PYTHONPATH=<workspace-root>/src/yocto-poky/bitbake/lib \
  python3 <workspace-root>/src/yocto-poky/bitbake/bin/bitbake-diffsigs "$SIG1" "$SIG2"
```

或直接用 Python API 获取机器可读输出：

```python
import sys
sys.path.insert(0, '<workspace-root>/src/yocto-poky/bitbake/lib')
import bb.siggen

result = bb.siggen.compare_sigfiles(sig1_path, sig2_path, recursecb=None, color=False, collapsed=True)
print('\n'.join(result))
```

API 签名：`compare_sigfiles(a, b, recursecb=None, color=False, collapsed=False)`

---

## 第 5 步：解读输出

diff 输出报告以下变化：

1. **变量值** —— 某变量的值在两个构建间发生了变化
2. **变量依赖列表** —— 任务所依赖的变量集合发生了变化
3. **文件校验和** —— 任务引用的某文件发生了变化

### 关键模式：变量出现在一个依赖集合而不在另一个

```
Dependency on Variable ROOTFS_PACKAGE_ARCH was removed
Dependency on Variable ROOTFS_PACKAGE_ARCH:virtclass-multilib-lib32 was removed
```

这表示该变量存在于构建 A 的任务依赖图中，但不在构建 B 中。若该变量在各
machine conf 中取值不同，会污染**所有**依赖它的任务哈希——包括本不该依赖
它的 native 任务。

---

## 历史根因：对 machine 专属变量使用 `export`（已在仓库修复）

### 问题

曾经有 machine conf 对仅对目标 rootfs 有意义的变量使用了 `export` 关键字
（`qemu-aarch64.conf` 现已无该变量，保留案例作为排查模式）：

```bitbake
# 历史写法（勿再使用）
export ROOTFS_PACKAGE_ARCH = "aarch64"
export ROOTFS_PACKAGE_ARCH:virtclass-multilib-lib32 = "armv7l"
```

`export` 关键字导致 BitBake：

1. 将该变量传递给**每个**任务的 shell 环境
2. 将其纳入**每个**任务的依赖集合（包括 `cmake-native`、`python3-native` 等）
3. 将其值纳入 sigdata 哈希

当另一 machine（如 `raspberrypi4-64`）未 export 该变量或赋不同值时，每个
native 任务都会得到不同哈希——整条 native 栈缓存未命中。

### 修复

**选项 1 —— 移除 `export`（推荐）**：该变量未被任何 `.bbclass`、`.bb` 或
shell 脚本消费，仅作为 `.conf` 文件内的信息性元数据。

```bitbake
# 修复前：
export ROOTFS_PACKAGE_ARCH = "aarch64"
export ROOTFS_PACKAGE_ARCH:virtclass-multilib-lib32 = "armv7l"

# 修复后：
ROOTFS_PACKAGE_ARCH = "aarch64"
ROOTFS_PACKAGE_ARCH:virtclass-multilib-lib32 = "armv7l"
```

**选项 2 —— 加入 `BB_BASEHASH_IGNORE_VARS`**：若 `export` 确因运行时需要而
保留，则将该变量排除在哈希计算外：

```bitbake
# 在 openeuler.conf 中：
BB_BASEHASH_IGNORE_VARS:append = " ROOTFS_PACKAGE_ARCH"
```

---

## 通用规则：何时在 BitBake 中使用 `export`

仅当满足以下条件时才使用 `export`：

- 构建脚本（`do_*` 任务内的 shell 命令）确实从环境读取该变量，**且**
- 该变量的值确实影响任务输出

不要对以下变量使用 `export`：

- 仅被其他 `.conf` 变量消费的 machine 元数据
- 值随 MACHINE 变化但影响 NATIVE 任务哈希的变量
- 已在 `BB_BASEHASH_IGNORE_VARS` 中的变量

---

## 检查 BB_BASEHASH_IGNORE_VARS

验证哪些变量已被排除在哈希计算外：

```bash
docker exec <container-A> bash -c "
  cd /home/openeuler/build/qemu-aarch64 &&
  source /usr1/openeuler/src/yocto-poky/oe-init-build-env . >/dev/null 2>&1 &&
  bitbake -e 2>/dev/null | grep '^BB_BASEHASH_IGNORE_VARS='
"
```

openEuler 中 `openeuler.conf` 向该列表追加：

```bitbake
BB_BASEHASH_IGNORE_VARS:append = " OPENEULER_SP_DIR do_openeuler_fetch MANIFEST_LIST"
```

`SSTATE_DIR` 和 `SOURCE_DATE_EPOCH` 已由 poky 的 `bitbake.conf` 排除。

---

## 验证修复

移除 `export` 后，重新生成 sigdata 并验证哈希一致：

```bash
# 在两个构建中重新生成 sigdata
docker exec <container-A> bash -c "cd /home/openeuler/build/qemu-aarch64 && source /usr1/openeuler/src/yocto-poky/oe-init-build-env . >/dev/null 2>&1 && bitbake -S none cmake-native"
docker exec <container-B> bash -c "cd /home/openeuler/build/raspberrypi4-64 && source /usr1/openeuler/src/yocto-poky/oe-init-build-env . >/dev/null 2>&1 && bitbake -S none cmake-native"

# 对比文件名哈希后缀 —— 现在应一致
ls build/qemu-aarch64/tmp/stamps/x86_64-linux/cmake-native/*.do_compile.sigdata.*
ls build/raspberrypi4-64/tmp/stamps/x86_64-linux/cmake-native/*.do_compile.sigdata.*
```

若哈希后缀一致，两个构建将对该任务共享 sstate。

---

## 故障排查：容器 Python 依赖

在全新容器中运行 `bitbake -e` 时可能遇到：

```
ModuleNotFoundError: No module named 'yaml'
ModuleNotFoundError: No module named 'git'
```

修复：

```bash
docker exec <container> bash -c "pip3 install pyyaml gitpython -q"
```

---

## 根因目录（2026-12 实测案例）

除 `export` 滥用外，以下根因均已在本工作区实测确认并修复：

### 案例 1：machine conf export BSP 变量（ok-a40i）

`ok-a40i.conf` 曾 `export LOADADDR/KERNEL_SRC/LICHEE_*` 等 9 个变量，
导致构建 ok-a40i 时**整条 native 链** hash 偏移，产生一套与其他 board
内容相同、hash 不同的平行 sstate。诊断特征：污染变体的 siginfo
`varvals` 里带 `MACHINE=<board>` 及 BSP 变量，干净变体没有。
修复：赋值保留在 machine conf，`export` 挪进消费方 recipe
（`linux-sunxi.inc`，recipe 级 export 只影响该 recipe 的任务）。
验证：修复后两 machine 的 773 个 native 任务签名 diff=0。

### 案例 2：SRC_URI 绝对路径泄漏（per-构建目录分裂，比 per-machine 更严重）

`patchdir=${S}/..`、`patchdir=${WORKDIR}/X`、`destsuffix=${WORKDIR}/...`
会把**绝对构建路径**展开进 SRC_URI → do_fetch basehash → 整条链。
构建目录名不同（CI 每 job workspace 带 run_id）即产生新变体，
**同一 target 每个 CI run 必 miss**。已修复案例（2026-12，全仓库
残留扫描=0）：python3-jinja2、krb5、hilog、sdio-sfc-hi3093、
distributed-middleware 全家族（10 文件 62 处）、meta-musl 4 文件、
k3s 两版本 inc（487 处 destsuffix）、cni/cri-tools（4 处）。

审计命令（**不要 head 截断输出**——首轮截断漏掉了 cni/cri-tools）：

```bash
rg -n 'patchdir=\$\{|(subdir|destsuffix|downloadfilename|unpackdir)=\$\{(WORKDIR|TOPDIR|TMPDIR|S|B)\}' \
  meta-openeuler bsp rtos meta-airos meta-musl meta-clang \
  -g '*.bb' -g '*.bbappend' -g '*.inc'
```

修复规则（语义等价，先确认解析基准）：

| 写法 | 等价相对写法 | 解析基准（代码依据） |
| --- | --- | --- |
| `patchdir=${S}/..` | `patchdir=..` | patch.bbclass：相对路径 `os.path.join(S, patchdir)` |
| `patchdir=${WORKDIR}/X`（S 为默认 `${WORKDIR}/${BPN}-${PV}`） | `patchdir=../X` | 同上；S 有覆盖时须逐个换算 |
| `destsuffix=${WORKDIR}/${BP}/...` | `destsuffix=${BP}/...` | git.py：`os.path.join(destdir, destsuffix)`，destdir=WORKDIR |

相对 `patchdir`（如 k3s `src/import`）hash 稳定，无需改。
修复后必须功能验证（`bitbake <recipe>` 确认 do_patch 成功），
不能只比签名。批量修复的分层验证法：

1. 解析级：`bitbake -e <recipe>` 确认 S 层级（默认
   `${WORKDIR}/${BPN}-${PV}` 时 `../X` 换算才成立）与 patchdir
   全相对、`normpath(join(S, rel))` 落在 WORKDIR 内；
2. hash 级：两个构建目录各 `bitbake -S none <recipe>`，
   do_fetch/do_unpack hash 应一致；
3. 功能级：`bitbake <recipe> -c patch` 实际应用成功。

特殊情形：cni/cri-tools 的 `destsuffix=${WORKDIR}/$[BP}/...` 中
`$[BP}` 是畸形语法（bitbake 不展开、保持字面量）——只去掉
`${WORKDIR}/` 前缀即可，**不要顺手把 `$[BP}` "修正"为 `${BP}`**，
那会改变实际目录名、破坏预存的 relocation 行为。

### 案例 3：multilib.conf 引入的 package 哈希分裂（已移除引用）

任何 machine conf `require conf/multilib.conf`（哪怕 `MULTILIBS=""`）
都会定义 `MULTILIB_GLOBAL_VARIANTS`/`MULTILIB_VARIANTS`，而
package.bbclass 的 do_package 引用这两个变量 → 所有 package /
package_write 任务按“是否含 multilib.conf”分组，跨机器无法共享
sstate。multilib.conf 还有 `MULTILIBS ??= "multilib:lib32"`：require
后忘置空会自动开 lib32。

本发行版默认不支持 multilib：外部工具链 `gcc -print-multi-lib` 只有
`.`（没有第二 ABI 的运行时），`gcc-runtime-external` 直接从工具链
拷贝运行时，lib32/ilp32 实际无法构建。修复是把所有 machine conf 的
`require conf/multilib.conf`、`MULTILIBS=""` 及已死的
`virtclass-multilib-*` tune 覆盖全部删除，让变量全局未定义（varvals
中为 ''）；不要改成逐个硬赋值 `MULTILIB_GLOBAL_VARIANTS=""`——仍会
留下 `MULTILIB_VARIANTS` 表达式差异。32 位目标用 32 位 machine +
32 位工具链，不需要 multilib。

历史教训（若将来重新引入 multilib）：`?=` 无法覆盖 multilib.conf 已
设值，需硬赋值；且不可用 vardepsexclude 排除两变体（outhash 实测
不同，pkgdata 嵌入该变量），强行排除会错误复用。

### 案例 4：SOURCE_DATE_EPOCH 输出不可复现（上游类问题，未修）

`do_deploy_source_date_epoch` 输出依赖工作目录文件 mtime，同 taskhash
不同 outhash → unihash 分裂（实测 arm32 的 jinja2 链与其余 target
不同源）。影响有界（重 unpack 时触发），记录备查，勿误判为配置 bug。

---

## 直接解析 siginfo（无需构建环境）

`bitbake-diffsigs` 需要完整构建环境（BBPATH/bblayers），在宿主裸跑会
报错。sstate 旁的 `.siginfo` 可直接解析：**zstd 压缩的 JSON**：

```python
import json, subprocess
d = json.loads(subprocess.run(
    ['zstd', '-dc', '<object>.tar.zst.siginfo'],
    capture_output=True, check=True).stdout)
# 关键字段：
#   varvals        —— 参与 hash 的变量值（找泄漏变量首选）
#   runtaskhashes  —— 依赖任务 hash（找传播源）
#   basehash       —— 任务自身输入 hash（区分"自身变"vs"纯传播"）
#   taskhash/unihash —— 等价映射前后
```

判读方法：

- `basehash` 不变、仅 `runtaskhashes` 变 → **纯传播**，向上游追；
- `varvals` 里出现 `MACHINE`/BSP 变量/绝对构建路径 → 泄漏实锤；
- 同配方多变体按 mtime 排序逐对 diff，可还原演进史。

**陷阱**：

- `tmp/stamps` 里同一任务可能存**多代 sigdata**（文件名带 hash），
  对比时必须按 `locked-sigs.inc` 里的当前 hash 选文件，不能 glob[0]；
- hashserve DB 的 `outhashes_v2.PN/task` 列可能为 NULL（版本差异），
  按 PN 查询会落空，改用 sigdata 对比。

---

## Hash Equivalence（hashserve）

### 配置现状与正确姿势

- `openeuler.conf`：`BB_SIGNATURE_HANDLER ?= "OEEquivHash"` +
  `BB_HASHSERVE ??= "auto"`。裸 auto = 每构建私有 DB
  （`${PERSISTENT_DIR}/hashserv.db`），CI 临时 workspace 每次丢弃，
  跨 job 等价知识为零——"开了但无效"。
- **静态链式架构（已落地）**：openeuler.conf 设
  `BB_HASHSERVE_UPSTREAM ??= "${@openeuler_hashserv_upstream(d)}"`
  （探测函数在 openeuler.bbclass，conf 不支持 def）：解析期 connect
  探测 `<OPENEULER_SP_DIR>/hashserve.sock`，可达则每构建的 auto
  本地服务链到共享服务，不可达返回空回退本地等价。不注入 local.conf。
  oebuild 在所有容器入口（InContainer.exec）拉起共享服务
  （unix socket + DB 在 src/，与 sstate-cache 同级，0600 权限）。
- **链式是只读消费（backfill 只拉不推，server.py:_backfill_worker）**：
  本地新上报留在本地 DB；共享 DB 的积累靠受信构建**直连**
  （`BB_HASHSERVE = "unix://<共享socket>"`）。这同时是信任边界：
  gate/本地构建物理上写不了共享 DB。
- **死 upstream 是硬失败**（server.py process_requests 连接无
  try/except），所以必须探测而非静态死指针；cooker 的启动预检是
  TCP-only，unix upstream 会有一条 gaierror 误报警告，功能正常。
- 此版本 bitbake **没有 `BB_HASHSERVE_DB_DIR`**，auto 的 DB 路径跟随
  `PERSISTENT_DIR`；hashserv sqlite 为 **WAL 模式**（setup_database 设置
  `PRAGMA journal_mode=WAL`，旁边有 `hashserve.db-wal/-shm`），快照分发
  不能只拷主库：先停服务（正常关闭会 checkpoint）或用 `VACUUM INTO`
  /backup API 导出一致副本；也不要把同一 auto DB 文件并发给多个服务
  进程写（WAL 下仍会锁冲突）；链式架构下共享 DB 由单一服务进程持有，
  天然避开。
- CI 目标形态：受信发布构建直连写中心 DB；DB+sstate 同周期快照进缓存
  镜像；gate 经 auto+upstream 只读消费（或 --read-only 副本）。
- sanity.bbclass 对 `unix:// + SSTATE_MIRRORS` 无 upstream 一律警告
  "local hash server"——共享 DB 设计下属误报，可忽略。

### 传播斩断机制与验证

下游任务 hash 用依赖的 **unihash** 计算：上游"输入变、输出不变"时
等价类不变 → 下游 hash 不变、不重建、不产生新 sstate。

- 斩断发生在 **sstate 任务层**（do_populate_sysroot 等）；非 sstate
  任务（do_install）的 outhash 含输出 mtime，自身不合并，但不阻塞
  下游稳定。
- 真实输出变化（版本升级）必须传播，不可也不应斩断。

验证协议（扰动测试）：

1. 记录基线：目标 recipe 及下游的 `locked-sigs.inc` hash；
2. 给上游配方某任务函数**加一行注释**（taskhash 变、输出不变）；
3. `oebuild bitbake <上游recipe>` 重跑该任务；
4. `oebuild bitbake -S none <下游recipe>`：hash 应不变；
   sstate 目录无新对象；stamps 新 sigdata 的 unihash 指向旧等价类；
5. 还原注释。

---

## 缓存剪枝与重复统计

### 活 hash 剪枝（发布/净化缓存的标准方法）

```bash
# 每个 target 各跑一次（解析级，不执行任务）
oebuild bitbake -S none openeuler-image   # 生成 locked-sigs.inc
```

活集合 = 所有 target 的 locked-sigs taskhash 并集，再经 hashserve DB
扩展 unihash（`select unihash from unihashes_v2 where taskhash=?`，
无映射则自身）。sstate 对象名 hash 不在活集合 → 删除（tar.zst +
.siginfo 成对）。**判据是活 hash，不是 mtime 最新**。

### 扫描/统计陷阱（实测踩过）

- sstate 对象分布在两级与三级目录（如 `openeuler-24.03/xx/yy/`），
  **必须 `os.walk` 递归**，浅层 glob 会漏掉整个子目录；
- 文件名解析正则须允许空字段（`sstate:recipe::pv:r0::10:` 的
  tsys/arch 可为空）：用 `([^:]*)` 而非 `([^:]+)`；
- 任务名取 `rsplit('_', 1)` 会把 `populate_sysroot` 与
  `prepare_recipe_sysroot` 混为 `sysroot`——统计用完整任务名；
- **重复分类**：按 (recipe, pv, task, arch/tune) 分组后，跨 arch 的
  多份是合法 target 变体；arch 内多份才是问题（泄漏/历史死重）。

---

## 参考变量

| 变量 | 用途 | 是否排除于哈希 |
|----------|---------|---------------------|
| `BB_SIGNATURE_HANDLER` | 签名算法（`OEEquivHash`） | 不适用（配置项） |
| `BB_HASHSERVE` | 本地哈希等价服务 socket | 是（在 `BB_HASHEXCLUDE_COMMON`） |
| `BB_BASEHASH_IGNORE_VARS` | 排除于任务哈希的变量 | 不适用 |
| `SSTATE_DIR` | sstate 缓存目录 | 是（在 `BB_BASEHASH_IGNORE_VARS`） |
| `SSTATE_MIRRORS` | 远程 sstate 镜像 URL | 默认未设置 |
| `SOURCE_DATE_EPOCH` | 可复现构建 epoch | 是（在 `BB_BASEHASH_IGNORE_VARS`） |
| `ROOTFS_PACKAGE_ARCH` | 目标 rootfs 包架构标签 | **未排除** —— 不要 `export` |
