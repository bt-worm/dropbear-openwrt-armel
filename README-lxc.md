# LXC 6.0.6 for ARMv7-A soft-float (glibc 2.30)

在现有 Buildroot `2020.02.12` 交叉工具链基础上构建并发布可直接部署到 `/opt/upt/apps/lxc` 的 LXC 6.0.6 tar.gz。目标环境不是 OpenWrt，因此不生成 `.ipk`、`Packages` 或 opkg 元数据。

## 目标环境

- Linux 4.19.183
- 32 位 ARMv7-A，ELF EABI5，软浮点，不使用 VFP/NEON
- glibc 2.30，解释器 `/lib/ld-linux.so.3`
- 目标系统提供以下运行库（产物不打包这些库）：
  - `libcap.so.2`（构建使用 libcap 2.43 头文件和链接桩）
  - `libdbus-1.so.3`（dbus 1.12.26）及其自身依赖（例如 `libexpat.so.1`）
  - `libcrypto.so.1.1`、`libssl.so.1.1`（OpenSSL 1.1.1k）
  - glibc 2.30 组件：`libpthread.so.0`、`librt.so.1`、`libdl.so.2`、`libutil.so.1`、`libm.so.6`
  - `libgcc_s.so.1`

目标系统不提供 `libseccomp.so.2`，因此本产物将 libseccomp 2.5.5 的运行时共享库 `libseccomp.so.2` 打包在 `/opt/upt/apps/lxc/lib/`。

## 源码版本

全部源码只在 GitHub Actions 临时目录下载并校验 SHA256：

| 组件 | 版本 | 用途 | 源码 URL | SHA256 |
| --- | --- | --- | --- | --- |
| LXC | 6.0.6 | 目标产物 | `https://github.com/lxc/lxc/releases/download/v6.0.6/lxc-6.0.6.tar.gz` | `b0ba4537258d2b848fd07dedb1044dab132de3fb3f1976d240da40a7dee1b8cf` |
| libcap | 2.43 | 仅构建期依赖 | `https://www.kernel.org/pub/linux/libs/security/linux-privs/libcap2/libcap-2.43.tar.xz` | `512a0e5fc4c1e06d472a20da26aa96a9b9bf2a26b23f094f77f1b8da56cc427f` |
| dbus | 1.12.26 | 仅构建期依赖 | `https://dbus.freedesktop.org/releases/dbus/dbus-1.12.26.tar.gz` | `8fb4917f5a253d7f9dd928419f5d85726616f92327c6ccc78ec07fb8a0a39f44` |
| expat | 2.2.10 | dbus 构建期依赖 | `https://github.com/libexpat/libexpat/releases/download/R_2_2_10/expat-2.2.10.tar.bz2` | `b2c160f1b60e92da69de8e12333096aeb0c3bf692d41c60794de278af72135a5` |
| OpenSSL | 1.1.1k | 仅构建期依赖 | `https://www.openssl.org/source/old/1.1.1/openssl-1.1.1k.tar.gz` | `892a0875b9872acd04a9fde79b1f943075d5ea162415de3047c327df33fbaee5` |
| libseccomp | 2.5.5 | LXC seccomp 支持 | `https://github.com/seccomp/libseccomp/releases/download/v2.5.5/libseccomp-2.5.5.tar.gz` | `248a2c8a4d9b9858aa6baf52712c34afefcf9c9e94b76dce02c1c9aa25fb3375` |

libcap、dbus、expat、OpenSSL 仅安装到私有 staging 目录用于 LXC 交叉编译/链接，不进入最终 tar.gz，也不修改 Buildroot sysroot。libseccomp 也先在私有 staging 目录构建；因目标系统没有 `libseccomp.so.2`，其运行时共享库会复制到最终产物的 `lib/` 中。

## 工作流和 tag

workflow 为 `.github/workflows/lxc-release.yml`，tag 前缀 `lxc-v*`，当前版本：

```text
lxc-v6.0.6-2
```

```sh
git tag lxc-v6.0.6-2
git push origin lxc-v6.0.6-2
```

触发规则：

- 推送 `lxc-v*` tag：构建、校验并创建 GitHub Release
- `workflow_dispatch`：只构建并上传 Actions artifact，不发布 Release

```sh
gh workflow run lxc-release.yml --ref main
```

## 构建配置

工具链、ELF 检查和 glibc 2.30 约束与仓库其他包一致。LXC 使用 Meson 交叉构建：

```text
prefix=/opt/upt/apps/lxc
sysconfdir=etc -> /opt/upt/apps/lxc/etc
localstatedir=/opt/upt/apps/lxc/var
lxcpath=/opt/upt/apps/lxc/var/lib/lxc
```

启用的选项：

- `tools=true`、`tools-multicall=true`、`commands=true`
- `capabilities=true`（libcap）
- `seccomp=true`（使用 libseccomp 2.5.5 构建，运行时 `libseccomp.so.2` 随包放在 `lib/`）
- `dbus=true`（链接目标系统 dbus 1.12.26）
- `openssl=true`（链接目标系统 OpenSSL 1.1.1k）
- `install-state-dirs=true`
- Cgroup v1：LXC 6.0.6 在编译期同时保留 cgroup v1/v2 支持，没有单独关闭 cgroup v1 的开关；本构建保持上游默认并包含 `lxc.cgroup.` 配置键支持
- Privileged Containers、Directory RootFS、veth、bridge、macvlan：保留 LXC 默认实现

禁用的选项：

- `selinux=false`（不依赖 libselinux）
- `apparmor=false`
- `pam-cgroup=false`（不构建 libpam-cgfs）
- `man=false`、`api-docs=false`、`examples=false`、`tests=false`
- `specfile=false`、`install-init-files=false`、`coverity-build=false`、`oss-fuzz=false`、`io-uring-event-loop=false`

补充说明：

- LXC 6.0.6 核心构建没有 Lua/Python 3 binding 的编译选项，也没有生成绑定文件。
- LXC 6.0.6 没有 ZFS、Btrfs、LVM 的编译期禁用开关；这三个存储后端不需要链接额外库（通过 ioctl 或调用运行时命令实现）。按“需要改源码才能禁用则不禁用”的原则保留上游内置实现，只在运行时按实际存储和命令可用性生效。
- LXC 二进制设置 `RUNPATH=$ORIGIN:$ORIGIN/../lib:$ORIGIN/../../lib`，以便在 `/opt/upt/apps/lxc` 下找到 `lib/liblxc.so.1`，同时兼容 `libexec/lxc/` 下的辅助程序。目标系统运行库由系统加载器查找。

## 产物布局

tar.gz 顶层目录直接对应 `/opt/upt/apps/lxc`：

```text
bin/               lxc-* 工具、multicall lxc、lxc-checkconfig、lxc-update-config、lxc-usernsexec
sbin/              init.lxc（以及构建成功时的 init.lxc.static）
lib/               liblxc.so.1、liblxc.so.1.8.0、libseccomp.so.2（不包含 libcap/dbus/openssl/glibc）
libexec/lxc/       lxc-monitord、lxc-user-nic（setuid 4755）、hooks
etc/lxc/           default.conf
share/lxc/         公共配置、模板、hooks
var/lib/lxc/       默认容器目录
var/cache/lxc/     缓存目录
var/log/lxc/       日志目录
```

不包含 `include/`、`lib/pkgconfig/`、`*.a`、开发用 `.so` 链接、`share/man`、文档、`.ipk`、`control`、`Packages`。

## 安装和手动测试

从 GitHub Release 下载 tar.gz 和 `SHA256SUMS` 后：

```sh
grep ' lxc-6.0.6-2-armv7a-softfloat.tar.gz$' SHA256SUMS | sha256sum -c -
mkdir -p /opt/upt/apps/lxc
tar -xzf lxc-6.0.6-2-armv7a-softfloat.tar.gz -C /opt/upt/apps/lxc
```

安装后静态检查：

```sh
ls -l /opt/upt/apps/lxc/bin/lxc /opt/upt/apps/lxc/bin/lxc-start \
  /opt/upt/apps/lxc/lib/liblxc.so.1 /opt/upt/apps/lxc/sbin/init.lxc
ls -l /opt/upt/apps/lxc/libexec/lxc/lxc-user-nic
/opt/upt/apps/lxc/bin/lxc-start --version
/opt/upt/apps/lxc/bin/lxc-start --help | head
```

`lxc-user-nic` 应为 setuid（`-rwsr-xr-x`）。CI 不运行 QEMU 或冒烟测试，实际 privileged 容器、directory rootfs、veth/bridge/macvlan 和 cgroup v1 功能由用户在目标容器中手动验证。

## 升级版本

修改 `.github/workflows/lxc-release.yml` 中的 `LXC_VERSION`、`LXC_TARBALL_URL`、`LXC_TARBALL_SHA256`、`PKG_RELEASE`，以及构建期依赖版本/URL/SHA256，核对 `scripts/build-lxc.sh` 和 `scripts/check-lxc.sh` 中的路径与选项，然后推送 `lxc-v<version>-<release>` tag。
