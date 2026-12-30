# GitCode Actions：PR 门禁与每日构建（.gitcode/workflows/）

> **目标读者**：需要修改本门禁的人类或 AI agent。本文覆盖全部已验证的平台事实、
> 设计决策与调试经验，读完即可安全上手。文中所有"已验证"结论均有线上运行日志
> 佐证（2026-11 期间，runner 版本 0.0.11.4）；未验证的假设会显式标注。
>
> 本门禁由 Jenkins 的 `.oebuild/workflows/jenkinsfile_gate` 移植而来，
> 映射关系见 §9。

---

## 1. 这是什么

openEuler Embedded 的 PR 门禁，运行在 GitCode Actions（自托管 k8s runner）上：

| 检查 | job | 耗时 |
|---|---|---|
| 提交检查（commit_msg + commit_scope） | `code_check` | ~1 分钟；镜像 job 会等待它通过 |
| 文档构建（Sphinx，`-W` 严格模式） | `build_docs` | ~30 秒（仅 PR 触及 docs 时执行） |
| 九个镜像构建（qemu-aarch64、qemu-aarch64-kernel6、qemu-arm32、x86-64、x86-64-kernel6、hieulerpi1、qemu-riscv64、phytium、raspberrypi4-64） | `build_*` | 每个约 5~15 分钟；PR 只改 docs/.gitcode 时跳过；6 个 QEMU 目标构建成功后还会执行串口冒烟（约 +15~60 秒） |
| 结果标签（`ci_successful` / `ci_failed`） | `label_pr` | 全部 job 结束后 ~10 秒 |

触发方式：PR open/update/reopen、PR 评论 `/retest`、页面手动 workflow_dispatch
（PR 事件仅限 master 目标；其他分支仍由 Jenkins 覆盖）。
结果展示在 PR 检查页（由 `associate-pr-comment` 插件关联，仅在 build_docs 的
第一步调用一次即可）；全部检查结束后 `label_pr` 在 PR 上打 CI 结果标签。

## 2. 文件清单

```
.gitcode/
├── ci/
│   └── daily_targets.yaml          # 每日构建目标清单（必须在 workflows 外，见 §13.2）
└── workflows/
    ├── README.md                   # 本文件
    ├── pr_gate.yml                  # PR 门禁 workflow（12 个 job）
    ├── daily_build.yml              # 每日构建 workflow（见 §13）
    └── scripts/
        ├── checkout_pr.sh          # 两棵检出树：脚本用默认分支，PR 代码进 worktree；输出 pr
        ├── check_commits.sh        # commit_msg（gitlint）+ commit_scope
        ├── label_pr.sh             # 根据全部 job 结果打 ci_successful / ci_failed（PR 号来自 job outputs）
        ├── build_docs.sh           # 文档构建（切 jenkins 用户 + Sphinx）
        ├── build_image.sh          # 镜像构建（oebuild 全流程 + 三重判据 + 可选 SDK/QEMU 冒烟/上传）
        ├── upload_image.sh         # 日构建镜像与 SDK 打包/上传到 build-logs 服务器
        ├── publish_daily_images.sh # 发布 job 从共享暂存目录上传日构建镜像
        ├── build_logs_known_hosts  # build-logs 服务器固定 SSH 主机公钥
        ├── qemu_smoke.py           # QEMU 串口冒烟：启动到登录、基础检查、关机（pexpect）
        ├── daily_targets.py        # 目标选择（enabled + dispatch 子集）
        ├── daily_build.sh          # 单目标构建 + 状态文件
        └── report_daily.sh         # 每日结果汇总 + 失败时提 issue（桩）
```

依赖的仓库外资产：

- **CI 容器镜像**（Harbor `hub.oepkgs.net/openeuler-embedded`）：
  - `master_gcc:latest`：PR gate 和 daily build 的镜像构建 job；
  - `openeuler-ci-base:latest`：code_check、label、validate、report；
  - `openeuler-ci-docs:latest`：docs build、docs publish。
  平台拒绝 `image@sha256` 引用，workflow 使用 `:latest` 标签。
- **共享缓存** `$GATE_SHARE_DIR`：源码、sstate 和下载目录，host 构建下读写共享
  （见 §4.5）。

## 3. 平台已验证事实（修改前必读）

以下结论全部经过线上运行日志实证。**违反这些事实的写法会静默失败或行为错乱**。

### 3.1 步骤永远以 root 执行

`container.options: --user jenkins` 被runner 静默忽略，所有步骤 `id -un` = root。
因此**所有构建脚本必须自行切换到 jenkins 用户**（bitbake/oebuild 拒绝 root）：

```bash
if [ "$(id -un)" != "jenkins" ]; then
    exec runuser -u jenkins -- env ... bash "$0" "$@"
fi
```

见 `build_docs.sh` / `build_image.sh` 头部。root 切用户不需要 sudo，用 `runuser`。

### 3.2 checkout 插件永远检默认分支（master），不是 PR

对 PR 事件与评论事件（`/retest`，`ATOMGIT_TRIGGER_TYPE=pull_request_comment`），
插件跟随 `ATOMGIT_REF`，实测两种事件都是 `refs/heads/master`：

```
ATOMGIT_REF=refs/heads/master
ATOMGIT_WORKFLOW_REF=...pr_gate.yml@refs/heads/master
```

> **触发器必须用 `pull_request_target` 而非 `pull_request`**：评审确认
> `pull_request` 语义下 runner 会执行 **PR 侧**的 workflow 定义——PR 只要改
> `.gitcode/workflows/` 就能改写自己的门禁（如把 run 步骤换成 `exit 0`）。
> `pull_request_target` 保证 workflow 定义取自默认分支。

同一运行里可用的 PR 上下文只有：

```
ATOMGIT_HEAD_REF=test/gitcode-action   ← PR 源分支名（不含 refs/heads/）
ATOMGIT_BASE_REF=master                ← PR 目标分支
ATOMGIT_RUN_ID=<32 位 run id>          ← 用于反查 PR 号
```

`ATOMGIT_EVENT_PATH` 指向的 event.json **不存在**，环境变量里**没有 PR 编号**。
因此 PR 的定位分两步：先用 run id 调平台 API 拿 PR 号，再取 head SHA 和仓库
地址（见 §4.1）。`ATOMGIT_WORKFLOW_SHA` 是平台**缓存的 workflow 文件版本**，
不等于默认分支 tip，不要拿它当检出基准。

### 3.3 container.volumes 被忽略

workflow 里写 `volumes:` 不会挂载任何东西（mountinfo 证实）。**不要在
workflow 里配置 volumes**。共享目录必须在 runner 环境侧由运维预置
（当前 `/home/jenkins/ccache` 已预置好）。

### 3.4 其他已验证行为

- 每个 job 是独立的 k8s pod，10 个 job 并行、互相隔离（`/tmp` 不共享）。
- 步骤脚本以 `bash -e` 执行；我们的脚本另设 `set -euo pipefail`。
- `ATOMGIT_RUN_ID`（= `atomgit.run_id` 上下文）每次运行唯一，用于构建目录命名。
- pod 首次在某节点运行时要拉约 1GiB 的 master_gcc 镜像（base/docs 更小），Pending 时间已明显降低。
- workflow 文件本身取自 **master**（`ATOMGIT_WORKFLOW_REF=...@refs/heads/master`），
  PR 分支上的 workflow 改动不会生效，必须先合入 master。`pull_request_target`
  和 `pull_request_comment` 都限定 `branches: master`，非 master 目标不触发；
  LTS 等分支仍由 Jenkins 覆盖。分支守卫保留作为兜底：平台过滤失效或手工触发
  时，目标分支不是 gate 所在分支仍会带明确报错快速失败。
- 并发配置：`concurrency QUEUE` + 按 `mr_id` 抢占（yml 顶部）。
- 构建容器里 `nproc` 可能大于 runner 的实际 CPU 配额；bitbake 默认按 `nproc`
  调度，会超配内存。`build_image.sh` 用 `BB_NUMBER_THREADS`/`PARALLEL_MAKE`
  固定并行度（`GATE_BB_THREADS` 可覆盖），否则大镜像会在收尾阶段被 cgroup
  OOM 静默杀掉（日志无 ERROR，平台稍后记失败）。
- 平台提供只读的 run 记录（v8 API）和 PR 变更文件列表（v5 API），公开仓匿名
  可读。门禁用前者解析 PR，用后者决定是否构建文档（§4.1）。
- job outputs（`jobs.<id>.outputs` + `needs.<id>.outputs.<name>`）可用，且
  **失败 job 的 outputs 仍对 `needs` 消费方可见**（probe 实测）。label job
  因此直接使用 `code_check`/`build_docs` 的 `pr` 输出，不再查 run 记录。
  `ATOMGIT_EVENT_NAME` 可取 `MR`/`Note`/`Manual`/`Push`；`ATOMGIT_EVENT_PATH`
  指向的 event.json 不存在（probe 实测）。
- workflow 校验要求 `on.pull_request_target` 必须带 1–32 个 `branches`
  （如 `branches: ['**']`）；缺失时整个 workflow 编译失败，run 没有 job。

### 3.5 本仓库的提交规范（gitlint 强制）

commit-msg 钩子跑 gitlint，**必须有正文**（UB2: Body is missing）：

```
<area>: <subject>            # 英文，简短

正文（说明 why/what，每行 <100 字符）

Signed-off-by: ...           # git commit -s 自动加
```

只有标题没有正文的提交会被拒绝（交互确认在 CI 环境中表现为直接 Aborted）。

---

## 4. 执行模型与关键设计

### 4.1 两棵检出树：门禁脚本与被测代码分离

一次 job 里有两个互不覆盖的目录：

```
job 工作区（checkout 插件，= 默认分支 master 的完整树）
  └── .gitcode/workflows/scripts/*.sh   ← 步骤执行的门禁脚本
/tmp/gate-pr-code（git worktree，detached）
  └── PR head 的完整代码树             ← 构建脚本读取的源码
```

workflow 的每个步骤都以 job 工作区为 cwd，`bash .gitcode/workflows/scripts/...`
执行的是 **master 上的脚本**；`build_image.sh` / `build_docs.sh` 则通过
`REPO_DIR` 指向 `/tmp/gate-pr-code`，把 PR 代码作为构建输入。

**为什么必须分开**：如果把工作区切到 PR，步骤执行的脚本就变成 PR 里的版本，
PR 可以通过改 `.gitcode/` 让自己变绿；如果只用工作区，门禁测的又是 master 而
不是 PR。`pull_request_target` 只保证 YAML 来自默认分支，脚本来源要靠这层
目录分离。

**PR 定位**（`checkout_pr.sh`）：

1. 用 `ATOMGIT_RUN_ID` 调 `GET /api/v8/repos/<repo>/actions/runs/<id>`，取
   `pull_request_id`；
2. 调 `GET /api/v5/repos/<repo>/pulls/<n>`，取 `head.ref`、`base.ref`、
   `head.sha`、`head.repo.html_url`，并校验与 `ATOMGIT_HEAD_REF` /
   `ATOMGIT_BASE_REF` 一致；
3. 依次尝试：fork 仓库按 SHA 拉取 → fork 仓库按分支拉取 → origin 按 SHA →
   `refs/merge-requests/<n>/head`、`/merge`（权威 ref）→ 最后才在拿不到 SHA
   时按 origin 分支名抓取（打印“未校验”告警）；
4. 每次 fetch 成功后校验 `FETCH_HEAD` 与 `head.sha` 一致，避免 force push 或
   同名分支导致测错提交；不一致就继续下一个来源；
5. 最后 `git worktree add --detach /tmp/gate-pr-code FETCH_HEAD`。
6. 解析成功后把 PR 号写入 step output `pr`（`write_pr_output`）：label job 在
   另一个 pod，读不到 `/tmp/gate-pr-meta.json`，通过 `needs.*.outputs.pr`
   取用。分支守卫在解析之后、重置检出之前执行，被守卫拒绝的 PR 也能打
   `ci_failed`。

旧的“列 `state=open` 的 PR 并按分支名匹配”逻辑保留为兜底（run 记录不可用时）。
它的局限是看不到已合并/已关闭的 PR、同名分支会歧义、open 列表有分页上限。

其它要点：

- worktree 保留 git 历史：os-release 的 `get_oee_revision` 读
  `repo.head.object.hexsha`，detached HEAD 可正常读。
- 无 PR 上下文（`ATOMGIT_HEAD_REF` 为空且触发类型不是 PR 事件，如
  workflow_dispatch）时不动任何东西，构建回退到当前检出；**PR 事件缺
  head ref 属于平台上下文异常，直接 `exit 1`**，不静默测 base。
- **head == base 是合法 PR 形态**（fork 的 master → 上游 master，线上实证
  #3128：曾被误读为"无 PR 上下文"导致整门禁测了 base），按正常 PR 解析
  处理（run 记录/PR 列表按 head+base+source 匹配，fetch 链落在 PR head）。
- **fail-closed**：PR 上下文确认后，解析或 fetch 失败一律 `exit 1`，不静默
  回退默认分支（否则会“测错代码却报绿”）。
- **分支守卫**：workflow 已限定 master；守卫保留作为平台过滤失效/手工触发的
  兜底。若仍收到非 master base 的事件，脚本先做只读的 PR 解析并输出 PR 号，
  再在重置检出之前以明确错误退出——此时 label job 会把 `ci_failed` 打到 PR 上。
- **文档构建开关**：解析出 PR 后用 `pulls/<n>/files` 取变更文件列表，命中
  `docs/**`、`scripts/requirements-doc.txt`、`build_docs.sh` 或 gate YAML 时
  输出 `docs_changed=true`，否则 `false`；docs job 的条件步骤据此跳过构建。
  API 失败或无 PR 上下文时输出缺省，文档构建保持开启（fail-open）。
- **镜像构建开关**：同一份列表同时输出 `code_changed`；PR 只改 `docs/`、
  `.gitcode/` 或 `scripts/requirements-doc.txt` 时为 `false`，镜像 job 的
  Build 步骤据此跳过（checkout/checkout_pr 仍会执行）。API 失败时 fail-open，
  照常构建镜像。
- **API 抖动**：解析请求带 3 次重试；仍失败时，同仓 PR（
  `ATOMGIT_SOURCE_REPOSITORY_ID` 等于 `ATOMGIT_REPOSITORY_ID` 且 origin 有
  同名分支）回退到 origin 分支并打印未校验告警；fork PR 仍然 fail-closed。
- **API 认证顺序（匿名优先）**：runner 注入的 `ATOMGIT_TOKEN` 在 workflow
  未声明 `pr` 权限时会被 pulls API 拒绝（线上实证：带坏凭证比不带更糟），
  而公开仓匿名可读。因此先匿名请求、失败再带 token（覆盖私有仓，需
  workflow 声明 `pr: read`）。解析失败的真实原因会打进 job 日志。
- 构建脚本选择源码目录的方式（build_image.sh / build_docs.sh 相同）：

```bash
REPO_DIR="${GATE_PR_CODE_DIR:-/tmp/gate-pr-code}"
if [ ! -e "${REPO_DIR}/.git" ]; then          # worktree 的 .git 是文件
    REPO_DIR="$(git rev-parse --show-toplevel)"
fi
```

### 4.2 用户切换与 git 属主

- 脚本开头 `exec runuser -u jenkins -- env <保留的环境变量> bash "$0" "$@"`。
  **注意 runuser 不会透传环境变量**，需要什么（GATE_*、PATH）就在 `env` 里
  显式列出，新增环境变量时必须同步加到这里。
- 切换后 jenkins 访问 root 属主的检出/worktree 会被 git 拒绝
  （dubious ownership），脚本里已有 `git config --global --add safe.directory '*'`。

### 4.3 镜像构建流程（build_image.sh）

对 Jenkins `translateCompileToHost` + `dynamicBuild` 的等价移植：

1. **生成 compile.yaml**（python heredoc，参数经 argv 传入——**heredoc 定界符
   带引号时 shell 不展开变量**，别在引号 heredoc 里写 `$VAR`）：
   - `build_in: host`（在容器内直接构建，不用 docker-in-docker）
   - `cache_src_dir: $GATE_SHARE_DIR/$TARGET_BRANCH/oebuild_workspace/src`
     （TARGET_BRANCH = GATE_TARGET_BRANCH 覆盖值，否则取 ATOMGIT_BASE_REF，
     最后回退 master）
     （GATE_SHARE_DIR 为空则不写该字段）
   - `local_conf` 追加 `DATETIME = "20260101000000"`（**固定值**：跨运行 sstate
     复用的关键）、`INHERIT += "rm_work"`，以及 `BB_NUMBER_THREADS` /
     `PARALLEL_MAKE`（取 `GATE_BB_THREADS`，默认 8）。容器里的 `nproc` 可能
     大于实际 CPU 配额，必须显式限流，否则内存超限会被 cgroup OOM 静默杀掉。
   - `bitbake_cmds`：PR 门禁（`GATE_BUILD_SDK=0`，默认）过滤掉
     `do_populate_sdk`；日构建设置 `GATE_BUILD_SDK=1` 时保留它，样例里没有则
     在镜像命令后自动追加 `bitbake <image> -c do_populate_sdk`
2. `oebuild init /tmp/oebuild-gate-<image>-<run_id>`（每次运行临时工作区），
   init 后有存在性守卫（oebuild 报错可能 exit 0，见 §6）。
3. `ln -sfn "${REPO_DIR}" src/yocto-meta-openeuler`——**必须 `-sfn`**：
   目标已存在且是指向目录的符号链接时，`-sf` 会把链接建到旧目标*里面*，
   只有 `-n`（no-dereference）才会替换链接本身。
4. `oebuild <compile.yaml> | tee <log>`（实时输出 + 留档）。
5. 三重判据（§6）；失败时打印第一个 ERROR 前后 20 行和日志尾部 80 行，并保留
   完整构建日志。资源诊断（cpu/内存/磁盘/cgroup）默认关闭，只有
   `GATE_RESOURCE_DIAG=1` 时才输出，避免公开日志暴露 runner 容量。设置
   `GATE_BUILD_SDK=1` 时还会检查输出目录中的 `*-toolchain-*.sh` SDK 安装包，
   缺失即失败。
6. QEMU 冒烟（带 `--smoke` 调用时，PR 门禁的 6 个 QEMU job）：在构建判据
   通过后、清理工作区之前，定位 `build/*/tmp/deploy/images/*/*.qemuboot.conf`，
   调用 `qemu_smoke.py`（§16）启动镜像、串口登录并检查基础系统；冒烟失败时
   保留构建日志与 `*.smoke.log` 并让 job 失败。
7. 清理：删掉临时工作区（构建/冒烟失败时保留 `${IMAGE_NAME}*.log` 日志）；
   **共享缓存不动**。

### 4.4 文档构建流程（build_docs.sh）

1. 切 jenkins 用户（同 §4.2）。
2. 触发条件：只有 PR 变更文件命中 docs 相关路径时才执行（§4.1 的文档构建
   开关）；跳过时 `associate-pr-comment` 仍然执行，PR 检查页关联不受影响。
3. 从 `REPO_DIR` 复制 `docs/` 到 `/tmp` 可写副本（检出/worktree 对 jenkins
   不可写），`pip3 install -r scripts/requirements-doc.txt`（清华源），
   `make html SPHINXOPTS="-W"`（警告即失败，与官方 embedded-ci 的
   openeuler_doc 目标一致）。文档依赖与已知告警修复见仓库
   `scripts/requirements-doc.txt` 及 docs 相关 commit。

### 4.5 共享缓存（源码 / sstate / 下载）

- 路径推导：`CACHE_SRC_DIR = $GATE_SHARE_DIR/$TARGET_BRANCH/oebuild_workspace/src`
  （TARGET_BRANCH 优先级：`GATE_TARGET_BRANCH` 覆盖 → `ATOMGIT_BASE_REF`
  （runner 注入，PR/评论事件都可用）→ `master` 兜底），
  与 Jenkins `$shareDir/$branch/oebuild_workspace/src` 同构。
- oebuild 语义（`sync_repo_from_cache`）：src 里已有→跳过；缓存有→rsync；
  都没有→网络克隆，随后 `download_repo_from_manifest` checkout manifest 锁定
  版本（缓存陈旧无害，版本正确性由 checkout 保证）。
- 缓存由外部维护。注意：host 构建时 oebuild 会把 `OPENEULER_SP_DIR` 指向
  `cache_src_dir`，而模板里 `SSTATE_DIR = ${OPENEULER_SP_DIR}/sstate-cache`、
  下载目录是 `${OPENEULER_SP_DIR}/openeuler`——**共享缓存实际是读写共享**
  （不只是源码缓存），目录必须可写；并发构建共享同一份 sstate/下载目录。
  GATE_SHARE_DIR 置空即完全禁用缓存。

---

## 5. 环境变量参考

| 变量 | 定义处 | 默认 | 说明 |
|---|---|---|---|
| `GATE_RUN_ID` | workflow env（`atomgit.run_id`） | — | 每次运行唯一，构建目录命名 |
| `GATE_SHARE_DIR` | workflow env | `/home/jenkins/ccache/openeuler_embedded` | 共享缓存根；空 = 禁用 |
| `GATE_TARGET_BRANCH` | 可选 | 空（取 `ATOMGIT_BASE_REF`） | 缓存分支段（强制覆盖用） |
| `GATE_PR_CODE_DIR` | 可选 | `/tmp/gate-pr-code` | PR worktree 路径 |
| `GATE_PR_FETCH_DEPTH` | 可选 | `10` | PR 分支历史拉取深度 |
| `GATE_PR_NUMBER` | workflow label env（`needs.code_check.outputs.pr`） | 空 | label job 的目标 PR；本地调试可手工指定 |
| `GATE_PR_NUMBER_FALLBACK` | workflow label env（`needs.build_docs.outputs.pr`） | 空 | PR 号备用来源 |
| `GATE_BB_THREADS` | 可选 | `8` | bitbake `BB_NUMBER_THREADS` / `PARALLEL_MAKE` 并行度（0 或非数字回退 8） |
| `GATE_BUILD_SDK` | daily_build.sh / daily_build.yml（默认 1） | `0`（PR 门禁） | 1 时保留或追加 `do_populate_sdk` 并要求输出目录存在 `*-toolchain-*.sh` SDK 安装包；PR 门禁为 0 去掉 SDK 任务 |
| `GATE_RESOURCE_DIAG` | 可选 | `0` | 设为 1 时输出 cpu/内存/磁盘/cgroup 诊断（默认关闭） |
| `GATE_SMOKE_ROOT_PASSWORD` | 可选 | `openEuler@2021` | QEMU 串口冒烟 root 密码（对应 `openeuler-image-common.inc` 预设策略） |
| `GATE_SMOKE_BOOT_TIMEOUT` | 可选 | `300` | 等待串口 `login:` 的秒数 |
| `GATE_SMOKE_COMMAND_TIMEOUT` | 可选 | `180` | 登录交互与检查命令的秒数上限（关机等待另计 30~60s） |
| `GATE_SMOKE_TOTAL_TIMEOUT` | 可选 | `600` | 单目标冒烟总超时（build_image.sh 外层兜底再加 60s） |
| `GATE_IMAGE_UPLOAD` | workflow env | `stage`（日构建） | 日构建 build job 设为 `stage` 仅打包暂存；本地/兼容模式用 `1` 直接上传；空 = 关闭（PR 门禁） |
| `GATE_IMAGE_UPLOAD_KEY` | publish step env（`secrets.OEE_UPLOAD_TOKEN`） | 空 | 上传用 SSH 私钥内容（PEM 或 base64）；仅 publish job 注入 |
| `GATE_IMAGE_UPLOAD_KEY_FILE` | 可选 | 空 | 直接指定已有私钥文件路径（替代 `GATE_IMAGE_UPLOAD_KEY`） |
| `GATE_IMAGE_UPLOAD_STAGE_ROOT` | daily_build.sh 导出 | `$GATE_SHARE_DIR/daily-upload/<run_id>` | build job 暂存打包归档的共享目录，供 publish job 消费 |
| `GATE_IMAGE_UPLOAD_KNOWN_HOSTS` | 可选 | 空 | known_hosts 内容（固定服务器主机公钥），覆盖内置文件 |
| `GATE_IMAGE_UPLOAD_KNOWN_HOSTS_FILE` | 可选 | `scripts/build_logs_known_hosts` | 已有 known_hosts 文件路径 |
| `GATE_IMAGE_UPLOAD_HOST` | 可选 | `39.155.145.68` | build-logs 服务器地址 |
| `GATE_IMAGE_UPLOAD_PORT` | 可选 | `22009` | SSH 端口 |
| `GATE_IMAGE_UPLOAD_USER` | 可选 | `openeuler` | SSH 用户 |
| `GATE_IMAGE_UPLOAD_BASE` | 可选 | `/data/logs/packages/master` | 远端镜像根目录（下接 `<arch>/<image>/<timestamp>.tar.gz`） |
| `GATE_IMAGE_UPLOAD_TIMESTAMP` | 可选 | 目标构建开始时间 | 覆盖 14 位发布时标（Asia/Shanghai），一般无需设置 |
| `GATE_IMAGE_UPLOAD_KEEP_COUNT` | 可选 | `10` | 每个镜像目录只保留时间戳最新的 N 份 `.tar.gz`（默认 10 份） |
| `GATE_IMAGE_UPLOAD_TIMEOUT` | 可选 | `15` | SSH 连接超时秒数 |

新增 workflow env 后**必须**把它加进两个构建脚本 runuser 的 `env` 透传列表，
否则切换用户后值为空。

## 6. 判定标准（fail-closed）

镜像构建成功必须**同时满足**三项（缺一判失败）：

1. oebuild 退出码 = 0
2. 构建日志中无 `ERROR` 行
3. 工作区任意 `build/*/tmp/deploy/images` 下存在产物文件

当 `GATE_BUILD_SDK=1` 时还要求输出目录存在 `*-toolchain-*.sh` SDK 安装包。

原因：oebuild 的 root 检查等早期错误**只打日志就 return（exit 0）**，只看退出码
必然假绿。`ERROR` 是子串匹配，偏保守；必要时可收紧为 `^ERROR:`。文档构建以
`make html -W` 退出码为准（Sphinx 严格模式）。

带 `--smoke` 的 QEMU job（qemu-aarch64、qemu-aarch64-kernel6、qemu-arm32、
qemu-riscv64、x86-64、x86-64-kernel6）还必须
通过 `qemu_smoke.py`：串口登录成功、`/proc/interrupts`/`/proc/self/maps`/
`uname -a`/`/etc/os-release` 检查通过、`sshd` 处于 active、无未在 allowlist
中的 failed systemd unit，并能正常 poweroff 退出 QEMU。冒烟失败使
`build_image.sh` 以非 0 退出，从而让 `label_pr.sh` 打 `ci_failed`。

## 7. 常见修改配方

### 新增一个构建目标

1. 确认 `.oebuild/samples/<arch>/<name>.yaml` 存在（arch 取
   aarch64/arm32/x86-64/riscv64）。
2. 在 yml 里复制任一 `build_*` job，改名字和 `build_image.sh <arch> <name>` 参数
   （QEMU 目标额外加 `--smoke`，非 QEMU 目标不加）。
   job 结构固定为三步：Checkout → Point the build at the PR → Build。
   必须保留 `needs: code_check`、Point 步骤的 `id: pr` 和 Build 步骤的
   `if: ${{ steps.pr.outputs.code_changed != 'false' }}`，否则新 job 不会
   遵守“提交检查优先”和“纯 docs/.gitcode 跳过镜像”的规则。

### 临时停用某个构建

整段 job 注释掉即可（历史上用过行首 `#x` 前缀的方案，恢复时去掉前缀）。

### 调整缓存

- 换缓存根：改 workflow env `GATE_SHARE_DIR`（节点侧要有该目录）。
- 禁用：`GATE_SHARE_DIR: ''`。
- 新分支缓存隔离：默认已按 `ATOMGIT_BASE_REF` 自动推导；需要强制覆盖时设
  `GATE_TARGET_BRANCH`。

### 让 PR 评论触发更多指令

yml 的 `pull_request_comment.comments` 列表加条目（如 `/retest-full`），语义为
评论内容匹配。

## 8. 调试手册（故障特征 → 根因 → 处置）

| 日志特征 | 根因 | 处置 |
|---|---|---|
| `PR event (...) carries no head ref`（checkout 步骤） | 平台在 PR 事件上没给 `ATOMGIT_HEAD_REF`——上下文异常 | 平台侧排查；门禁按设计拒绝运行 |
| `PR context (...) but no PR worktree`（build 步骤） | checkout_pr.sh 未产出 worktree（被跳过/回归） | 看上一步日志；此断言防止静默退回 base |
| `head ref equals base (master) - resolving the PR...` | master→master 类 PR（head==base），正按正常 PR 解析 | 信息行；若紧接 `resolved PR !N` 即正常 |
| `no head SHA and head equals base`（checkout 步骤） | head==base 且 API/merge-ref 全失败——无校验拉 origin 分支必然是 base | 按设计拒绝；多为 API 抖动，`/retest` 重试 |
| `manual run with head equal to base` | 手动 dispatch 带 head==base 引用 | 按设计走手动回退 |
| `can not use oebuild in root` | 脚本丢失了 runuser 切换（§4.2） | 恢复脚本头部的用户切换块 |
| `cd: /tmp/oebuild-gate-...: No such file or directory` | oebuild init 静默失败（exit 0），工作区未创建 | 看 init 守卫上方日志；历史上根因是 root 拒绝或父目录不存在 |
| `detected dubious ownership in repository` | jenkins 读 root 属主的 git 仓库 | 确认 `git config --global --add safe.directory '*'` 在切换用户之后执行 |
| `basehash value changed ... metadata is not deterministic`（os-release） | 构建期间代码仓的 HEAD 变了——os-release.bbappend 在每次 parse 时读 `repo.head.object.hexsha` | **构建期间绝不能 commit/改动被测仓库**（本地复现时踩过：构建中提交注释导致 25 个 reparse 错误） |
| 构建"成功"但什么都没干（PASSED 秒回） | oebuild exit-0 假阳性 | 三重判据（§6）就是防这个；若复现说明判据被削弱了 |
| job 长时间 Pending | 节点首次拉约 1GiB 镜像 | 等待；同一节点后续秒起 |
| `/retest` 无反应 | 并发 QUEUE 排队/抢占 | 看流水线页面的队列状态 |
| `bash: .gitcode/workflows/scripts/<脚本>: No such file or directory`（exit 127） | 旧版脚本把检出重置到没有 gate 的分支 | 现版本 workflow 限定 master，并由守卫快速失败；其他分支由 Jenkins 覆盖 |
| `run record lookup failed` / `PR detail ... unavailable` | run 记录或 PR 详情 API 不可用 | 看匿名/token 的 HTTP 错误；脚本会继续走 open PR 列表兜底 |
| `no open PR matches head <分支>` | 兜底路径（open PR 列表）没找到匹配 | 核对 head/base 分支与 `ATOMGIT_SOURCE_REPOSITORY_ID`；已合并/已关闭的 PR 不在该列表里 |
| 构建在收尾阶段静默停止、无 ERROR | 并行度超过 cgroup 内存上限被 OOM | 确认 `GATE_BB_THREADS` 生效；`GATE_RESOURCE_DIAG=1` 可复现资源数据 |
| `docs gate: docs_changed=false` 但 PR 确实改了 docs | 变更文件列表 API 异常，或路径不在触发集合 | 看前一行的 `could not list PR files`；临时去掉 `if` 条件复核 |
| `PR event (...) carries no PR number from the gate jobs`（label job） | label job 没收到 job output（checkout 未执行或全部失败） | 看 code_check/build_docs 的 Point 步骤；PR 事件下这是 fail-closed |
| `discovered PR=[]`（若见到） | 旧版脚本按 PR 号发现；现版本用 run 记录 | 升级到当前版本 checkout_pr.sh |
| `QEMU smoke FAILED` / `smoke: FAILED at boot` | 镜像未到 `login:`、超时或串口无输出 | 看保留的 `*.smoke.log` 与上下文；检查 qemuboot.conf/kernel/initrd/console 配置 |
| `smoke: FAILED at checks` 中的 `failed systemd units` | 有未 allowlist 的 systemd unit 失败（如环境性 wait-online 之外的真正服务失败） | 查看失败 unit 列表；仅可对已确认的环境性 unit 加 `qemu_smoke.py` allowlist 并注释 |
| `smoke: FAILED at login` | 镜像 root 密码策略/sshd/PAM 配置变化，或串口登录失败（faillock 只允许一次尝试） | 对照 `openeuler-image-common.inc` 的 root 密码/SSH 预设；更新 `GATE_SMOKE_ROOT_PASSWORD` 或修复镜像 |
| 冒烟提示 `no *.qemuboot.conf was deployed` | QEMU job 带 `--smoke` 但产物缺失/路径变化 | 检查构建判据与 `tmp/deploy/images/*` 产物 |

### 本地复现方法（改脚本后先本地跑，再上线）

```bash
# docs 冒烟（在 docs 镜像里以 root 调用，模拟 runner）：
docker run --rm -u root --entrypoint bash \
  -v /path/to/yocto-meta-openeuler:/repo:ro \
  hub.oepkgs.net/openeuler-embedded/openeuler-ci-docs:latest \
  -c 'cd /repo && bash .gitcode/workflows/scripts/build_docs.sh'

# 镜像构建冒烟（timeout 截断，看 init/检出/cache 路径是否正常）：
docker run --rm -u root --entrypoint bash \
  -v /path/to/yocto-meta-openeuler:/repo:ro \
  hub.oepkgs.net/openeuler-embedded/master_gcc:latest \
  -c 'cd /repo && timeout 40 bash .gitcode/workflows/scripts/build_image.sh aarch64 qemu-aarch64 2>&1 | head -20'

# checkout_pr.sh 模拟（在任意克隆里运行；run 记录路径需要 run id，
# 不提供时会退回“列 open PR + 分支名匹配”）：
ATOMGIT_REPOSITORY=ComputingActionTest/yocto-meta-openeuler \
ATOMGIT_REPOSITORYURL=https://atomgit.com/ComputingActionTest/yocto-meta-openeuler.git \
ATOMGIT_API_URL=https://api.atomgit.com \
ATOMGIT_RUN_ID=<run id> \
ATOMGIT_HEAD_REF=test/gitcode-action ATOMGIT_BASE_REF=master \
  bash .gitcode/workflows/scripts/checkout_pr.sh
# 注意：脚本会把工作区切到目标分支，未提交的脚本改动会被覆盖；
# 本地验证时用绝对路径调用，或先把改动提交到分支上。
```

## 9. 与 Jenkins 原版的映射

| Jenkins（.oebuild/workflows/） | GitCode Actions（本目录） |
|---|---|
| `jenkinsfile_gate` pipeline | `pr_gate.yml` |
| init 阶段 `downloadYoctoWithPr` → `clone_repo_with_pr` | `checkout_pr.sh`（run 记录解析 PR + SHA 校验 + worktree） |
| pre 阶段（去重/抢占登记） | yml 的 `concurrency` + 平台自身 |
| code check（commit_msg/scope） | `check_commits.sh`（gitlint 用受信 master 配置；scope 按 commit 检查，见 §15） |
| docs 阶段（embedded-ci `openeuler_doc` = `make html -W`） | `build_docs.sh`（条件执行：PR 变更涉及 docs 时） |
| 各镜像阶段 `dynamicBuild`/`buildTask` | `build_image.sh` + 各 `build_*` job（固定线程上限） |
| `translateCompileToHost`（compile yaml 生成） | build_image.sh 的 python heredoc（§4.3 步骤 1） |
| `cacheSrcDir = $shareDir/$branch/oebuild_workspace/src` | `CACHE_SRC_DIR` 同构推导（§4.5） |
| 结果评论（comment 阶段） | `label_pr.sh`（`ci_successful` / `ci_failed` 标签；PR 号来自 job outputs；不再回评论） |

## 10. 已知限制 / 待办

- **checkout** 的 PR 定位依赖 run 记录和 PR 详情 API（带重试）；重试后仍不可用
  时退回 open PR 列表，已合并/已关闭的 PR 在该路径下解析失败；同仓 PR 还可
  退回 origin 同名分支（§4.1）。**label job 不再查 run 记录**，使用
  `code_check`/`build_docs` 的 `pr` job output；PR 事件下拿不到 PR 号时
  fail-closed。
- fork PR 已支持（API 解析 + fork/merge-ref 拉取，见 §4.1）。残余限制：
  API 不可达或 token 失效时 fail-closed。
- runner 忽略 `container.volumes`/`options` 的问题已向平台反馈；若平台修复，
  可考虑恢复声明式配置——但目录分离/用户切换逻辑**仍需保留**（它们解决的是
  插件行为与 oebuild 约束，与挂载无关）。
- 共享缓存在 host 构建下同时承载 sstate 和下载目录，是读写共享（§4.5）。
- docs 跳过依赖平台变更文件列表；列表不可用时自动退回“构建文档”。
- CI 标签需要个人 token（`GATE_LABEL_TOKEN`，未配置时回退
  `DOCS_PUSH_TOKEN`）；runner token 无法写 v5 标签。标签失败只告警，不改变
  构建结果。仓库没有 `ci_failed` 标签时，平台在首次给 PR 加该标签时自动创建。
- CI 镜像已发布到 `hub.oepkgs.net/openeuler-embedded`，workflow 使用 `:latest` 标签。

## 11. 修改后的验证清单

```bash
# 1. 语法
python3 -c "import yaml; yaml.safe_load(open('.gitcode/workflows/pr_gate.yml'))"
bash -n .gitcode/workflows/scripts/*.sh
python3 -B -c 'import ast; ast.parse(open(".gitcode/workflows/scripts/qemu_smoke.py").read())'

# 2. 本地冒烟（§8 的命令）；QEMU 冒烟可直接用现有构建产物验证：
python3 -B .gitcode/workflows/scripts/qemu_smoke.py \
  --qemuboot <build>/tmp/deploy/images/<machine>/*.qemuboot.conf \
  --src-dir <workspace>/src --log /tmp/smoke.log

# 3. 提交（gitlint：必须有正文）
git commit -s -m "<area>: <subject>" -m "<正文>"

# 4. 推送到默认分支（workflow 只认默认分支，见 §3.4）
git push <remote> <branch>:master

# 5. 测试 PR（ComputingActionTest/yocto-meta-openeuler #1，
#    分支 test/gitcode-action）评论 /retest；docs 变更的正向用例可用
#    test/docs-change（PR #3）
# 6. 读日志重点：
#    - "Point the build at the PR"：resolved PR、fetched the run's PR head、
#      code under test 是否 PR head、gate scripts 是否 master
#    - docs gate: docs_changed=true/false 与 Build documentation 的
#      completed/ignored
#    - build_docs / build_* 的用户切换打印（"started as root" → "as jenkins"）
#    - build_image 的 yaml 生成输出（build_in/cache_src_dir/bitbake_cmds/
#      bb_threads）
#    - 三重判据与 PASSED
#    - QEMU job 的 "QEMU smoke: PASSED ... boot=...s total=...s" 与
#      "allowing environmental failed units"
#    - label job: "event=MR pr=N" 与 "applied label ..."（不再出现
#      run record lookup；PR 事件无 PR 号时应 exit 1）
```

## 12. 历史决策存档（为什么是这样）

- **runuser 而非 sudo**：步骤以 root 执行，root 切用户无需 sudo；runuser 参数
  原样透传，su -c 的引号拼接易错。
- **`ln -sfn`**：见 §4.3 步骤 3 的坑。
- **DATETIME 固定值**：Jenkins 用 `getNowDatetime()`（运行内固定、跨运行变化）；
  我们用固定值，跨运行 sstate 命中率更高，是严格超集。
- **worktree 而非整目录 clone**：省一次全量 clone；worktree 共享对象库且保留
  git 历史（os-release 需要）。
- **label 用 job outputs**：不同 job 是不同 pod，读不到 `/tmp/gate-pr-meta.json`；
  run record 曾是 label job 的单点。probe 证明失败 job 的 outputs 仍对
  `needs` 可见，因此 label 直接用 `code_check`/`build_docs` 的 `pr`。
- **分支守卫后置到解析之后**：保证被守卫拒绝的 PR 也能收到 `ci_failed`；
  解析是只读的，不改变“不构建未覆盖分支”的语义。
- **`env` 显式透传**：runuser 不继承环境（§4.2）。
- **文档构建复制到 /tmp**：检出目录对 jenkins 只读。
- **两棵检出树**：详见 §4.1。不用 `pull_request` 是因为那会让 PR 自带门禁定义。
- **线程上限固定**：容器内 `nproc` 不可信，按 `GATE_BB_THREADS` 限流，避免
  cgroup OOM 导致静默失败。
- **资源诊断默认关闭**：`GATE_RESOURCE_DIAG=1` 才输出，避免公开日志暴露
  runner 容量。
- **yml 的 9 个构建 job 不抽公共脚本步骤**：GitCode Actions 无 YAML 锚点，
  重复是刻意的；修改时注意同步所有 build job 与 docs/label。
- **QEMU 冒烟内嵌 build_image.sh**：镜像工作区是该 pod 的 `/tmp`，不跨 pod
  持久化；冒烟必须在 `build_image.sh` 删除 workspace 之前执行（§16）。采用
  pexpect 驱动串口而不是 SSH/TuxRun 容器（`pexpect` 缺失时运行时 pip 兜底），
  避免新增 `openssh-clients` 依赖与嵌套 Docker。

## 13. 每日构建（daily build）

每天 22:05（Asia/Shanghai）为固定板卡构建**基础镜像与 SDK**（先
`bitbake openeuler-image`，再 `bitbake openeuler-image -c do_populate_sdk`，
生成器不再去掉 SDK 任务），构建成功后把镜像和 SDK 安装包一起打包上传到
build-logs 服务器（见 §13.4；只上传制品，不上传日志），失败时提一个 issue；
也可手动触发做单目标调试。

### 13.1 触发

| 触发 | 说明 |
| --- | --- |
| `schedule: '5 22 * * *'` | 平台按 **UTC+8** 解释 cron（2026-11-27 用一对错 8 小时的探针实测，只有 `19 10` 那条在 02:19 UTC 触发），即每天北京时间 22:05（14:05 UTC）；与 docs_publish 错开分钟，避免平台在同一 cron 分钟只触发其中一个定时 workflow |
| `workflow_dispatch` + `inputs.targets` | 逗号分隔子集，留空 = 清单里所有 `enabled` 目标 |
| `workflow_dispatch` + `inputs.create_issue` | 默认 `true`；调试时填 `false`，失败也不提 issue |

**仓库守卫**：`schedule` 会在每个包含本文件的仓库（上游、测试仓、fork）各自
注册并触发。生产定时任务只允许在上游 `openeuler/yocto-meta-openeuler` 执行；
其他仓库的定时运行在脚本入口直接 no-op（见 §17），手动 dispatch 不受限。

手动调试（平台页面 → Actions → `openeuler_embedded_daily_build` → Run workflow）：

- 单目标：`targets=ok3588`；多个用逗号：`targets=ok3588,visionfive2`。
- 先不打扰 issue：`create_issue=false`。
- `ag workflow run` 现在可用（2026-11-30 实测，`ag-cli v0.7.4`），页面手动
  触发仍然可用；push 本身不会重跑已存在的 workflow，新增 workflow 文件会
  触发一次编译。

只接受 `refs/heads/master`：plan 阶段发现其它 ref 直接失败（YAML 本身也只从
默认分支加载，这里防的是 dispatch 选了别的分支去 checkout）。

### 13.2 目标清单

目标清单与启用状态在 `.gitcode/ci/daily_targets.yaml`：

```yaml
builds:
  - { name: kp920, arch: aarch64, sample: kp920 }
  - { name: visionfive2, arch: riscv64, sample: visionfive2, enabled: false }
```

> 位置有讲究：平台会把 `.gitcode/workflows/` 下的**每个 yaml** 当 workflow
> 编译，放进去的普通配置文件也会在每次 push 时产生一条 FAILED 运行（实测），
> 所以清单放在 `.gitcode/ci/` 下。

- **平台不支持 `strategy.matrix`（实测编译期失败）**，所以 workflow 里每个目标
  有一个静态 job；`enabled`/`inputs.targets` 的筛选在 `daily_build.sh` 里做
  （`daily_targets.py selected <name>` 返回 0=构建、10=跳过、2=配置错误）。
- 因此新增目标要两步：在 `daily_targets.yaml` 加条目 + 在 workflow 加一个
  build job（复制现有 stanza 改 3 个参数）；暂停只需 `enabled: false`。
- **清单与 job 的一致性由 `validate` job 强制**：`daily_targets.py check-workflow`
  解析 workflow 里所有 `daily_build.sh <name> <arch> <sample>` 调用，与清单双向
  比对（缺 job、多余 job、arch/sample 不一致都会失败）；所有 build job
  `needs: validate`，先校验后构建。
- `sample` 对应 `.oebuild/samples/<arch>/<sample>.yaml`；文件缺失会让该目标
  失败，而不是静默跳过。
- 当前启用（12 个）：kp920、ok3588、ok3568、ok-a40i、visionfive2、hi3093、
  3591rc、hipico、ok3399、orangepi4-lts、orangepi5、roc-rk3588s-pc。

### 13.3 执行与结果传递

1. `validate`：核对清单与静态 job（见 §13.2），不通过则所有 build 被跳过。
2. `build_*`：一个目标一个静态 job，全部调用
   `daily_build.sh <name> <arch> <sample>`。未选中/禁用时脚本写 `skip` 状态并
   以 0 退出（pod 仍会启动，这是平台没有 matrix 的代价）。
3. 选中时 `daily_build.sh` → `build_image.sh`（host 模式、共享缓存 master
   分支、线程上限、pinned DATETIME、rm_work、`GATE_BUILD_SDK=1`）。
   `GATE_BUILD_SOURCE=checkout` 让 `build_image.sh` 直接构建当前检出（日构建
   没有 PR worktree）。`GATE_BUILD_SDK=1` 使 compile.yaml 保留或追加
   `bitbake openeuler-image -c do_populate_sdk`，在镜像构建后继续生成 SDK；
   `copy_opeueuler_sdk` 会把 `*-toolchain-*.sh` 安装包复制到同一个输出目录。
   构建三重判据（含 SDK 安装包存在性检查；以及可选 QEMU 冒烟）通过后，因
   workflow 设置了 `GATE_IMAGE_UPLOAD=stage`，调用 `upload_image.sh` 把镜像与
   SDK 一起打包并暂存到
   `$GATE_SHARE_DIR/daily-upload/<run_id>/<arch>/<image>/<timestamp>.tar.gz`；
   build job 不持有上传 secret。
4. `publish`：`needs` 全部 build job + `if: always()`，独立 pod 拥有
   `OEE_UPLOAD_TOKEN`。它从 `origin/master` 拉取受信任的 `upload_image.sh`、
   `publish_daily_images.sh` 和 `build_logs_known_hosts`（不执行触发 ref 的
   脚本），逐个上传暂存归档并执行保留策略（见 §13.4）；上传失败会把对应
   目标状态改为 `fail`。
5. `report`：`needs` 全部 build job + `publish` + `if: always()`。自行用
   `daily_targets.py list` 算期望目标（不依赖 job outputs），读取
   `$GATE_SHARE_DIR/daily/<run_id>/<name>.json`；期望目标缺状态文件或写成
   `skip` 都按失败计（pod 超时/被杀不会从报告里消失）。

### 13.4 镜像与 SDK 上传（build-logs）

日构建上传镜像和 SDK 安装包（不上传 `Build-*.log`），二者放在同一个 tar.gz
中，目标目录与 Jenkins CI 一致：

```text
/data/logs/packages/master/<arch>/<image>/<timestamp>.tar.gz
https://build-logs.openeuler.openatom.cn:38080/packages/master/<arch>/<image>/<timestamp>.tar.gz
```

归档内顶层为 `<timestamp>/`，包含镜像文件（rootfs、内核等）以及
`do_populate_sdk` 生成的 `*-toolchain-*.sh` SDK 安装包。

- 连接：`openeuler@39.155.145.68:22009`（runner 源站已放行，`openeuler` 对
  `/data/logs/` 可读写）。凭据为仓库 secret `OEE_UPLOAD_TOKEN`，内容是
  `~/.ssh/id_rsa_oee_logs` 私钥（PEM 或 base64）；secret 只注入独立的
  `publish` job，build job 拿不到。主机密钥固定在校验文件
  `scripts/build_logs_known_hosts`（`GATE_IMAGE_UPLOAD_KNOWN_HOSTS[_FILE]`
  可覆盖），SSH/SCP 使用 `StrictHostKeyChecking=yes`，不再关闭主机密钥校验。
- 打包：`build_image.sh` 为复用 sstate 把 `DATETIME` 固定为 `20260101000000`，
  因此 build job 调用的 `upload_image.sh` 在临时目录下用本次发布时标（目标
  构建开始的 Asia/Shanghai 时间 `YYYYMMDDHHMMSS`）作为顶层目录，把输出文件名
  里的 `20260101000000` 替换成该时标后 `tar zcf`，再把归档移入共享缓存
  `daily-upload/<run_id>/<arch>/<image>/`；原始输出目录不改动。SDK 安装包
  文件名不含 `20260101000000`，按原名打入同一归档。
- 传输：`publish` job 从 master 取受信脚本后执行 `upload_image.sh --publish`：
  `ssh mkdir -p <remote>/<arch>/<image>`，`scp` 到 `<timestamp>.tar.gz.tmp`
  后远端 `mv` 成最终文件名，并比较本地与远端字节数。上传成功后删除暂存归档。
  build job 与 publish job 通过 runner 的 `$GATE_SHARE_DIR` 共享暂存目录
  （与现有日构建状态文件相同的单节点共享前提）。
- 上传在 `build_image.sh` 末尾、删除临时工作区之前执行；`GATE_IMAGE_UPLOAD`
  未设置（PR 门禁）时完全跳过，PR 门禁拿不到该 secret。
- 保留策略：每次上传成功后，`upload_image.sh` 在该镜像目录按 14 位时间戳
  倒序排序，只保留最新的 `GATE_IMAGE_UPLOAD_KEEP_COUNT`（默认 10）份
  `<timestamp>.tar.gz`；同一 `<arch>/<image>` 上传第 11 份时删除最旧的第 1 份。
  仅匹配 14 位时间戳的 `.tar.gz`，不影响 `.tmp` 或其他文件；裁剪失败会使上传
  步骤失败。
- 分支范围：GitCode 工作流只允许 master 分支上传镜像——`validate` 步骤、
  `daily_build.sh`/`report_daily.sh`、`publish` job 以及
  `build_image.sh`/`publish_daily_images.sh` 均校验 `ATOMGIT_REF` 必须为
  `""` 或 `refs/heads/master`，`build_image.sh` 还要求
  `GATE_TARGET_BRANCH=master`；publish job 只运行从 `origin/master` 拉取的
  受信脚本。目标路径默认固定为 `/data/logs/packages/master`，不触碰其他
  分支目录（`packages/openEuler-*`）。PR 门禁始终关闭上传。
- `GATE_IMAGE_UPLOAD_BASE` 可在测试仓覆盖为测试前缀（例如
  `/data/logs/packages/_upload_test`），避免污染生产 `master` 目录及被
  `jenkinsfile_sync_image` 同步。
- 已在测试仓验证：`hipico` 端到端通过 build job 暂存、publish job 从 master
  拉取脚本上传/下载，tar 内容与主机密钥校验正确；计数裁剪探针上传第 11 份
  时删除最旧的一份并保留其他文件；非 master ref 会被 `validate`/`report`
  直接拒绝且不触发构建。

### 13.5 报告（桩）

- 全绿：只打印摘要，不提 issue。
- 有失败（含状态缺失）：`create_issue` 未关闭（默认 `true`；`false` 时跳过；
  定时运行无该输入，按 `true` 处理）时
  `POST /api/v5/repos/<repo>/issues`，一天一个，标题
  `每日构建失败：YYYY-MM-DD（N/M 个目标失败）`，正文为三列表格：目标硬件、
  状态（pass/fail）、指向本次构建的 actions 链接。
- 需要 workflow 声明 `permissions: issue: write`（实测：缺失时 v5 接口返回
  `403 apig token has not permission`；声明后创建成功）。
- 接口/权限不可用时只打 `::warning::`，不让 report job 变红（构建 job 已经是红）。
- 目标仓库默认是运行所在仓，`GATE_DAILY_ISSUE_REPO` 可覆盖。
- TODO：同日重跑去重（已有同名 open issue 则评论）、全绿自动关闭、通知渠道。

### 13.6 新增/暂停目标

1. 在 `daily_targets.yaml` 增删条目（暂停用 `enabled: false`）。
2. 在 `daily_build.yml` 复制一个 `build_*` job，改 3 个
   参数，并把它加进 `publish.needs` 和 `report.needs`；build step 只需
   `GATE_DAILY_TARGETS`，无需单独配置上传 env 或 secret（由 workflow 级
   `GATE_IMAGE_UPLOAD=stage` 与通用 `publish` job 自动处理）。
3. 确认 `.oebuild/samples/<arch>/<sample>.yaml` 存在。
4. 用 `workflow_dispatch` 传入该目标单独跑一次（`targets=<name>`、
   `create_issue=false`），通过后再放开 `enabled`。

## 14. 文档发布（docs publish）

`docs_publish.yml` 每天 22:40（Asia/Shanghai，与日构建错开分钟，避免同一 cron 分钟的触发竞争）触发一次，
先判断文档是否有变化，有变化才构建并覆盖 `gitee_pages` 分支；也可页面手动触发。
文档发布设施每天自行同步 `gitee_pages`，本工作流不负责发布设施。

**仓库守卫**：定时运行只在上游仓库执行；测试仓/fork 的定时触发在脚本入口
直接跳过（§17），不会向自己的 `gitee_pages` 推送；手动 dispatch 仍可用于调试。

### 14.1 变化判定

- 拉取远端 `master` 和全部 `openEuler-*` 分支（`--depth=1`），对每个分支计算
  `git rev-parse <ref>:docs` 树哈希。
- 上次发布的状态写在 **`gitee_pages` 最后一次提交的 message** 里：

```
docs: publish <run id>

docs-publish-state:
{ ... "docs": {"master": "<tree>", ...}, ... }
```

- **只比较 docs 树**：某个分支的 `docs/` 树变化 → 该分支进入本次发布列表；
  分支被删除 → 进入删除列表；其余分支不动。没有任何变化时直接退出。
- 首次运行（pages 分支没有状态块，例如上一次由 Jenkins 发布）会把所有分支
  当作变化分支，做一次全量发布；之后进入按分支增量发布。
- `scripts/requirements-doc.txt` 和本脚本的哈希只记录在状态里供排查，不触发
  发布；工具链改动后需要 `force=true` 手动全量刷新。
- 状态放在提交信息里而不是文件里，`gitee_pages` 的文件树与 Jenkins 发布的一致。

### 14.2 构建与推送

- 有分支变化时，仍用 `sphinx-multiversion` 构建 `master` + 匹配的
  `openEuler-*` 全部版本（保证版本切换器列表完整），执行同样的 HTML 修复，
  生成根 `index.html`。
- **只把变化分支的 `docs/build/html/<branch>/` 复制到 `gitee_pages`**，其他
  分支目录保持字节不变；删除列表中的分支目录会被删除。首次运行复制全部分支。
- 根 `docs/build/html/index.html` 只在缺失时创建，之后不改动。
- 提交并推送 `gitee_pages`；提交信息带新的状态块（记录全部分支的 docs 树）。
- pages 分支不存在时自动创建空分支后发布。
- `workflow_dispatch` 参数：`force=true` 把所有分支当作变化分支（全量重发）；
  `dry_run=true` 只构建不推送。

### 14.3 凭据与限制

- 需要仓库 secret **`DOCS_PUSH_TOKEN`**：对发布仓库（默认运行所在仓）的
  `gitee_pages` 分支有写权限的个人 token。提交人可用 `DOCS_PUSH_USER` /
  `DOCS_PUSH_EMAIL` 覆盖，默认 `openEuler Embedded CI
  <embedded-ci@openeuler.org>`。
- 工作流只由 `schedule` / `workflow_dispatch` 触发，不接受 PR 事件，token 不会
  暴露给 PR 构建。
- 只允许从 `master` 运行（脚本会拒绝其它 `ATOMGIT_REF`）；发布内容始终来自
  远端各分支的最新提交，与触发 checkout 无关。
- 版本切换器的隔离代价：新增/删除分支时，只有本次发布的分支会刷出版本列表；
  其他分支的切换器要等各自 docs 变化时才更新。需要全局刷新时用 `force=true`。
- 手动调试：

```bash
ag workflow run openeuler/yocto-meta-openeuler docs_publish.yml \
  -f dry_run=true -f force=false
```

## 15. 提交检查与 CI 标签

### 15.1 commit_check / commit_scope

`code_check` job 对 PR 的每个 commit 执行：

- **commit_msg**：`gitlint --commit <sha> -C <master>/.gitlint`。规则取自受信的
  base 检出（master），PR 修改 `.gitlint`/`scripts/gitlint` 不能放宽自己的检查。
- **commit_scope**：单个 commit 不能同时包含 `docs/` 和其它文件；merge commit
  跳过 scope；空 commit（没有任何文件变更）判定失败，与 Jenkins 版一致。
- 提交列表来自 v5 PR commits API（分页）；API 不可用时退回
  `refs/heads/<base>..HEAD`。`checkout_pr.sh` 会把
  `pr/head_sha/head_repo/base_ref` 写到 `/tmp/gate-pr-meta.json` 供检查使用。
- 无 PR 上下文（手动 dispatch）时跳过并返回成功；PR 事件下拿不到 PR 元数据
  或提交对象则 fail-closed。

`GATE_PR_FETCH_DEPTH=200` 只用于 code_check job；超过 200 个提交时会按 SHA
补拉。

### 15.2 镜像 job 的依赖与跳过

- 9 个 `build_*` job 都声明 `needs: code_check`：commit 检查失败时镜像 job
  按平台默认语义跳过，不会浪费数小时构建。
- 每个 build job 的 Point 步骤声明 `id: pr`，Build 步骤带
  `if: ${{ steps.pr.outputs.code_changed != 'false' }}`。
- `code_changed=false` 的条件：PR 变更文件全部位于 `docs/`、`.gitcode/`
  或为 `scripts/requirements-doc.txt`。纯文档、纯门禁脚本修改都不会构建镜像。
- 变更文件列表/step outputs 不可用时 fail-open：镜像照常构建。

### 15.3 CI 标签

`label_pr` job 在所有检查结束后运行（`needs` 全部 job + `if: always()`）：

- PR 号来自 `code_check` 的 job output（`needs.code_check.outputs.pr`），
  `build_docs` 的输出作为备用（`GATE_PR_NUMBER_FALLBACK`）；不再调用 v8
  run record。`checkout_pr.sh` 把解析结果写入 `pr` step output，失败 job 的
  outputs 仍对 `needs` 可见（probe 实测）。
- 任一 job 为 `failure`/`cancelled`（平台也可能报 `error`）→ `ci_failed`；
  全部为 `success`/`skipped` → `ci_successful`（docs job 跳过不算失败）。
  `GATE_JOB_RESULTS` 为空时默认 `ci_failed`（PR 号已知的前提下）。
- 无 PR 号时：`ATOMGIT_EVENT_NAME` 为 `Manual`/`Push` 直接跳过；PR 事件
  （`MR`/`Note`）打 `::error::` 并让 label job 失败（fail-closed），避免
  静默跳过留下旧标签。没有 PR 号时无法实际写标签。
- 加目标标签前先删除相反标签，保证 PR 上最多只有一个结果标签。
- 标签写入需要个人 token：优先 `GATE_LABEL_TOKEN`，未配置时回退
  `DOCS_PUSH_TOKEN`（已配置）；runner token 无法调用 v5 标签接口。
- 给 PR 添加仓库中不存在的标签时平台会自动创建；`ci_failed` 会在生产仓首次
  失败打标签时自动创建（颜色为平台默认色）。
- 标签 API/权限失败只打 `::warning::`，不让整个门禁变红；构建结果已经有独立
  check 展示。
- 手动/无 PR 上下文直接跳过。

本地调试标签脚本（会真实修改测试 PR 的标签）：

```bash
ATOMGIT_REPOSITORY=ComputingActionTest/yocto-meta-openeuler \
ATOMGIT_API_URL=https://api.atomgit.com \
ATOMGIT_EVENT_NAME=MR \
GATE_PR_NUMBER=1 GATE_JOB_RESULTS=success \
DOCS_PUSH_TOKEN="$(ag auth token)" \
  bash .gitcode/workflows/scripts/label_pr.sh
```

## 16. CI 中的 QEMU 网络约定与冒烟测试

CI 中的 QEMU 启动不走 `oebuild runqemu`：runner 本身已经是容器，oebuild
会再嵌套一层 Docker，并且 oebuild 拒绝 root 用户。需要启动 QEMU 时，在构建
容器内直接调用 poky 的 `runqemu` 脚本，并显式传入 `slirp`。优先把
`*.qemuboot.conf` 作为位置参数传给 `runqemu`（避免传 MACHINE 名触发
`bitbake -e` 和 `ls -t *.qemuboot.conf` 的歧义），也不需要 source
`oe-init-build-env`：

```bash
cd "$BUILD_DIR"
python3 "$SRC_DIR/yocto-poky/scripts/runqemu" "$QEMUBOOT_CONF" \
  nographic slirp qemuparams="-no-reboot" bootparams="panic=1"
```

约定：

- 不创建 tap 网口，不挂载 `/dev/net/tun`，不需要 sudo 或 `NET_ADMIN`。
  即使 CI 镜像的 jenkins 用户配置了免密 sudo，也不要为 QEMU 网络依赖它。
- slirp 参数由机器配置
  `meta-openeuler/conf/machine/include/qemu.inc` 的 `QB_SLIRP_OPT` 提供：
  网段与 guest 静态网络对齐为 `192.168.7.0/24`，ssh 只转发到
  `127.0.0.1:2222`。修改该配置后必须重新构建镜像，qemuboot.conf 才会更新。
- ssh 只能从与 runqemu 相同的 network namespace 访问：
  `ssh -p 2222 root@127.0.0.1`。端口被占用时 runqemu 会自动顺延并打印
  `Port forward:` / `Port forward changed:`，测试脚本必须从日志读取实际
  端口，不能硬编码 2222。
- slirp 是 poky runqemu 的原生位置参数；oebuild runqemu 没有单独的
  网络模式开关，直接把 `slirp` 透传即可（`oebuild runqemu nographic
  slirp`）。CI 直接调用 runqemu 时同样使用 `slirp`。
- `qemuparams="-no-reboot"` 与 `bootparams="panic=1"` 用于让 panic/重启请求
  快速退出而不是挂死或静默重启；真正判定仍以串口输出为准，不依赖 runqemu
  退出码。

### 16.1 PR 门禁的串口冒烟

6 个 QEMU job（qemu-aarch64、qemu-aarch64-kernel6、qemu-arm32、
qemu-riscv64、x86-64、x86-64-kernel6）在
`pr_gate.yml` 中带 `--smoke` 调用 `build_image.sh`；`build_image.sh` 在构建
三重判据通过后、清理 workspace 前调用 `qemu_smoke.py`。冒烟失败即 build job
失败，`label_pr.sh` 打 `ci_failed`。

`qemu_smoke.py` 使用成熟的 `pexpect`（与 Buildroot `support/testing` 的 QEMU
仿真器一致）驱动串口，不依赖 `ssh`/`scp`/`expect` 二进制，也不需要 `Docker`。
`master_gcc` 镜像若未预装 `pexpect`，`build_image.sh` 会在冒烟前用
`pip3 install pexpect==4.9.0` 兜底安装（有免密 sudo 时系统级安装，否则
`--user`，与 pyyaml 的兜底一致）；重建 `openeuler-ci-builder` 镜像时应把
`pexpect==4.9.0` 加入 Dockerfile 的 pip 安装行：

1. 用 `configparser.RawConfigParser(interpolation=None)` 从 qemuboot.conf 读
   `machine`，向上找到含 `conf/local.conf` 的 `BUILD_DIR`；解析 `src/yocto-poky/
   scripts/runqemu` 与 qbconf，PTY 启动 `runqemu <qbconf> nographic slirp ...`。
   rm_work 会删除镜像 recipe 的 `staging_dir_native`，runqemu 可能因此回退到
   `bitbake -e`（冒烟 shell 无 bitbake）；脚本从 qbconf 的
   `staging_bindir_native` 推导仍保留的 `qemu-helper-native` sysroot，并通过
   `OECORE_NATIVE_SYSROOT` 传给 runqemu。
2. 只把 guest 输出写入日志（剥 ANSI）；等待 `login:`，期间检测
   `Kernel panic - not syncing` 等致命模式。
3. 发送 `root` + 预设密码（默认 `openEuler@2021`，可用
   `GATE_SMOKE_ROOT_PASSWORD` 覆盖）。**只尝试一次**：镜像 PAM 的
   `pam_faillock deny=3 even_deny_root` 会锁 root；密码不写日志/不回显。
4. 登录后设置 `NO_COLOR=1`、`PAGER=cat`、`stty columns 200` 和唯一 PS1/PS2
   （`__QEMU_SMOKE_<nonce>__# `），用分隔 marker 捕获命令输出，避免 ANSI/
   命令回显干扰。
5. 检查项（参考 TuxRun/LKFT boot 基准与 OEQA systemd 测试思路）：
   - `cat /proc/interrupts`、`cat /proc/self/maps`、`uname -a` 成功且输出含
     `Linux`（验证 procfs、用户态执行与内核基础能力）
   - `uname -m` 与目标架构匹配（qemu-aarch64→aarch64、qemu-arm→armv7l/armv8l、
     qemu-riscv64→riscv64、generic-x86-64→x86_64）、`uname -r` 非空
   - `/etc/os-release` 的 `ID=openeuler` 且 `NAME` 含 `openEuler`
   - `sshd.service`（或 `sshd.socket`）active，最多轮询 60s
   - `systemctl list-units --failed` 为空且命令退出码为 0（stderr 不混入单元
     列表）；允许的环境性失败 unit 写在 `qemu_smoke.py` 的
     `ALLOWED_FAILED_UNITS` 并输出提示
   - **不等待 `multi-user.target`**：slirp 下 `systemd-networkd-wait-online.service`
     会等待/超时约 2 分钟并让 `is-system-running` 停在 `starting`，因此冒烟
     以 `sshd` active + failed-units allowlist 作为系统可用判据，不把网络/IP
     可达性作为门禁项（`qemu-arm.conf` 未设 `net.ifnames=0`）。
6. 检查通过后发送 `poweroff -f` 并等待 QEMU 退出：等待时间为 60s（受总预算
   限制时最低不小于 30s），超时按失败处理并终止进程组。总超时默认 600s
   （boot 300s、命令 180s），可用 `GATE_SMOKE_*_TIMEOUT` 覆盖；典型成功耗时
   约 15~30 秒。
7. 冒烟日志（`/tmp/oebuild-gate-<image>-<run_id>.smoke.log`）头部记录
   machine/qbconf/BUILD_DIR/精确 reproducer 命令/超时，后接原始串口输出；
   失败时保留该日志与构建日志，脚本打印失败阶段、±15 行上下文和最后 100 行
   日志（剥 ANSI、密码脱敏）；成功时随 workspace 一起删除。

注意：CI 当前仍不走 `bitbake -c testimage`（`qemurunner` 只解析
`hostfwd=tcp::PORT-:22`，当前只绑 `127.0.0.1` 的配置需要适配）。若未来改为
SSH 验证或接入 TuxRun/OEQA，需要确保 CI 镜像包含 `ssh`/`scp` 客户端
（openssh-clients），且不能绕开本次构建的 `openeuler-image` rootfs。

## 17. 定时任务的仓库守卫（repo guard）

`schedule` 是仓库级的：同一份 workflow YAML 一旦存在于某个仓库的默认分支，
平台就会在该仓库注册并触发定时运行。上游上线后，测试仓和 fork 都会继续按
同一 cron 触发，与上游的日构建和文档发布冲突（重复构建、重复 issue、共享缓存
争用）。因此定时入口统一加仓库守卫：

- 实现：`.gitcode/workflows/scripts/repo_guard.sh`。
  - `ATOMGIT_REPOSITORY` 为空（本地调试）→ 放行（rc=0）。
  - 等于 `GATE_UPSTREAM_REPO`（默认 `openeuler/yocto-meta-openeuler`）→ 放行。
  - `ATOMGIT_EVENT_NAME=Manual`（`workflow_dispatch`）→ 放行。
  - 其余（定时触发等）→ 打印原因并以 rc=10 返回，调用方 `exit 0`：
    job 显示绿色、不构建、不推送、不提 issue。
- 调用点：`daily_build.sh`、`report_daily.sh`（必须在期望目标计算之前，
  否则缺失状态文件会被判为失败）和 `build_docs_publish.sh` 的入口。
- `GATE_UPSTREAM_REPO` 在 `daily_build.yml` / `docs_publish.yml` 的 workflow
  env 中显式声明（脚本内有同值默认），换仓/改名时改这一处。
- 效果：上游上线后测试仓无需删除 workflow 或改动 schedule，定时运行自动
  静默；需要调试时手动 dispatch 仍可在任意仓库执行。
