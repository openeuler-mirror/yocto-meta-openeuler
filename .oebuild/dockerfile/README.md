# DockerFile介绍

openEuler Embedded涉及到的容器镜像有两种，一种是构建嵌入式镜像的容器，其相关的Dockerfile存放在openeuler-image目录，另一种是构建交叉编译链的容器，其相关的Dockerfile存放在openeuler-sdk目录，在每个目录下都会有两个Dockerfile，其中一个是Dockerfile，其用来构建对应的容器镜像，另一个是Dockerfile_CI，其用来构建所对应的基础设施运行的容器镜像。

`openeuler-sdk/Dockerfile` 基于 openEuler 24.03 LTS SP4，提供系统 GCC 12.3.1 作为统一主机编译器（ct-ng 交叉链与 LLVM/Clang 构建共用，并通过 `gcc-12`/`g++-12` 软链兼容现有构建脚本），以及 ct-ng 1.29.0、cmake 3.31.12、ninja 1.13.2，所有交叉编译链均可在同一容器中构建。详见 `.oebuild/toolchains/README.md`。

容器镜像编译命令如下（这里以构建嵌入式容器镜像为例）：

```
cd openeuler-image
docker build -t openeuler-container:latest .
```

交叉编译链容器构建命令：

```
cd openeuler-sdk
docker build -t openeuler-sdk:latest .
```
