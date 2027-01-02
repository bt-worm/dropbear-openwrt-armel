# OpenWrt ARMv7-A EABI5 soft-float packages

本仓库包含五个独立构建并发布的 OpenWrt `armel` ipk 包、一个 LXC tar.gz、TY4 使用的 D-Bus launch helper，以及基于 FUSE 的 ext4 用户空间工具：

- **Dropbear**：见本文档，workflow 为 `.github/workflows/release.yml`，tag 示例 `v2026.95-2`
- **rtp2httpd**：见 [README-rtp2httpd.md](README-rtp2httpd.md)，workflow 为 `.github/workflows/rtp2httpd-release.yml`，tag 使用 `rtp2httpd-v*`（例如 `rtp2httpd-v3.18.0-2`），避免与 Dropbear 的 `v*` tag 冲突
- **openssh-sftp-server**：见 [README-openssh-sftp-server.md](README-openssh-sftp-server.md)，workflow 为 `.github/workflows/openssh-sftp-server-release.yml`，tag 使用 `openssh-sftp-server-v*`（例如 `openssh-sftp-server-v10.6p2-2`）
- **BusyBox**：见 [README-busybox.md](README-busybox.md)，workflow 为 `.github/workflows/busybox-release.yml`，tag 使用 `busybox-v*`（例如 `busybox-v1.38.0-3`）
- **opkg**：见 [README-opkg.md](README-opkg.md)，workflow 为 `.github/workflows/opkg-release.yml`，tag 使用 `opkg-v*`（例如 `opkg-v0.1.8-1`）
- **LXC**：见 [README-lxc.md](README-lxc.md)，workflow 为 `.github/workflows/lxc-release.yml`，tag 使用 `lxc-v*`（例如 `lxc-v6.0.6-2`）；目标环境不是 OpenWrt，产物为部署到 `/opt/upt/apps/lxc` 的 tar.gz，不生成 ipk
- **D-Bus launch helper**：见 [README-dbus-helper.md](README-dbus-helper.md)，workflow 为 `.github/workflows/dbus-helper-release.yml`，tag 使用 `dbus-helper-v*`（例如 `dbus-helper-v1.12.26-1`）；构建与 TY4 宿主匹配的 `dbus-daemon-launch-helper`，提供静态和动态链接两个版本
- **ext4 userspace tools**：见 [README-ext4fs.md](README-ext4fs.md)，workflow 为 `.github/workflows/ext4fs-release.yml`，tag 使用 `ext4fs-v*`（例如 `ext4fs-v1.47.4-1`）；利用 TY4 内核内置 FUSE 动态链接构建 `fuse2fs` 和 e2fsprogs 工具集，安装到 `/opt/upt/apps/ext4fs`

# Dropbear for OpenWrt (ARMv7-A EABI5 soft-float, glibc 2.30)

为运行 OpenWrt 用户态的目标容器构建并发布标准 `dropbear` ipk 包。

## 目标环境

- Linux 4.19.183
- 32 位 ARMv7-A，ELF EABI5，软浮点，不使用 VFP/NEON（`e_flags = 0x05000200`）
- glibc 2.30，位于 `/e8clib`，`/lib/ld-linux.so.3` 和 `/lib/libc.so.6` 为符号链接
- libcrypt 2.30，`/lib/libcrypt.so.1`
- zlib 1.2.13，`/usr/lib/libz.so.1 -> libz.so.1.2.13`
- 包管理器为 opkg，包架构字段使用 `armel`

产物动态链接系统已有的 `libc.so.6`、`libcrypt.so.1` 和 `libz.so.1`，不携带基础库，也不需要 `LD_LIBRARY_PATH`。

## 工作流

`.github/workflows/release.yml` 支持：

- 推送 `v*` tag：构建、验证并创建 GitHub Release
- `workflow_dispatch`：只构建并上传 Actions artifact，不发布 Release

当前版本为 Dropbear `2026.95`，包版本 `2026.95-2`。发布 tag 必须严格匹配：

```sh
git tag v2026.95-2
git push origin v2026.95-2
```

### 工具链

workflow 固定使用 Buildroot `2020.02.12`，按 `ci/buildroot-armel.config` 构建 ARMv7-A（Cortex-A7）、EABI 软浮点、无 VFP/NEON、glibc 2.30、4.19 内核头的工具链。工具链在 `debian:bullseye`（glibc 2.31）容器中构建，避免旧 Buildroot 的 host 工具与 runner 的新 glibc 冲突；容器内的 apt 源切换到 `archive.debian.org` 并关闭有效期检查，因为 bullseye 已结束支持。编译结果缓存在 GitHub Actions，缓存键包含 Buildroot 提交、`BUILDROOT_TOOLCHAIN_REV` 和配置哈希。

`scripts/verify-toolchain.sh` 会同时编译默认参数和显式 `-march=armv7-a -mfloat-abi=soft` 的 probe，确认：

- 生成 ELF32、小端 ARM、EABI5、软浮点二进制
- 默认目标和显式参数目标均为 ARMv7-A（`Tag_CPU_arch: v7`、`Tag_CPU_arch_profile: Application`），不使用 VFP 参数寄存器
- 动态解释器为 `/lib/ld-linux.so.3`
- 能成功链接 `libc.so.6` 和 `libcrypt.so.1`
- sysroot 内 glibc 版本为 2.30
- 工具链内核头不高于目标 Linux 4.19.183

手动触发 workflow 只上传 Actions artifact，不发布 Release：

```sh
gh workflow run release.yml --ref main
```

固定上游源码版本：

| 组件 | 版本 | 固定提交 |
| --- | --- | --- |
| Dropbear | 2026.95 | `c83774d6d8271172def0d430af521b4605133e0d` |
| Buildroot | 2020.02.12 | `1a6bd98fa87996f50f42a27857a9e9f029cc83e0` |
| zlib | 1.2.13 | `04f42ceca40f73e2978b50e93806c2a18c1281fc` |

### 构建配置

- Dropbear 以 multicall 方式构建，安装为 `/usr/sbin/dropbear`，`dbclient`、`dropbearkey` 是指向 `../sbin/dropbear` 的符号链接
- 启用 zlib；关闭 PAM、lastlog、utmp/utmpx、wtmp/wtmpx、loginfunc、pututline
- 使用 Dropbear 源码自带的 libtomcrypt/libtommath
- zlib 1.2.13 只用同一交叉工具链编译到临时 staging 目录供链接，不放入 ipk
- `scripts/check.sh` 检查 ELF 架构、ARMv7-A 属性、解释器、动态依赖、GLIBC 符号版本（不得高于 2.30）、RPATH/RUNPATH 和构建路径泄漏
- CI 不运行 QEMU；运行验证和 SSH 功能测试在目标容器中手动完成

## 发布产物

Release 包含：

- `dropbear_2026.95-2_armel.ipk`
- `SHA256SUMS`
- `Packages`
- `Packages.gz`

control 关键字段：

```text
Package: dropbear
Version: 2026.95-2
Depends: zlib
Architecture: armel
```

包内文件：

```text
/usr/sbin/dropbear
/usr/bin/dbclient
/usr/bin/dropbearkey
/etc/init.d/dropbear
/etc/config/dropbear
/lib/upgrade/keep.d/dropbear
```

`/etc/config/dropbear` 是 conffile。安装脚本只创建 `/etc/dropbear` 目录（0700），不会自动启动或重启 Dropbear。

## 在容器中安装和测试

从 GitHub Release 下载 `.ipk`、`SHA256SUMS` 后：

```sh
grep ' dropbear_2026.95-2_armel.ipk$' SHA256SUMS | sha256sum -c -
opkg install ./dropbear_2026.95-2_armel.ipk
```

如果该容器的 opkg 可接受架构列表中没有 `armel`，可显式强制架构：

```sh
opkg install --force-architecture ./dropbear_2026.95-2_armel.ipk
```

检查动态依赖和版本：

```sh
ldd /usr/sbin/dropbear
/usr/sbin/dropbear -V
/usr/bin/dropbearkey -V
```

`ldd` 应解析到系统的 glibc、libcrypt 和 `/usr/lib/libz.so.1`，不应出现 `not found`。

### 在无 procd 的容器中手动启动

包安装不会自动生成主机密钥。先在测试端口启动：

```sh
mkdir -p /etc/dropbear
chmod 700 /etc/dropbear
[ -s /etc/dropbear/dropbear_ed25519_host_key ] || \
    /usr/bin/dropbearkey -t ed25519 -f /etc/dropbear/dropbear_ed25519_host_key
[ -s /etc/dropbear/dropbear_rsa_host_key ] || \
    /usr/bin/dropbearkey -t rsa -f /etc/dropbear/dropbear_rsa_host_key

/usr/sbin/dropbear -F -E -p 2222 \
    -r /etc/dropbear/dropbear_ed25519_host_key \
    -r /etc/dropbear/dropbear_rsa_host_key
```

在另一个终端验证 SSH 登录和 zlib 压缩协商，确认无误后再停止测试实例并在 22 端口启动或启用服务。

### 在 OpenWrt 服务管理下启动

```sh
/etc/init.d/dropbear enable
/etc/init.d/dropbear start
```

UCI 配置位于 `/etc/config/dropbear`。首次启动时 init 脚本会生成 Ed25519 和 RSA 主机密钥。修改配置后：

```sh
/etc/init.d/dropbear restart
```

### 卸载

```sh
/etc/init.d/dropbear stop
/etc/init.d/dropbear disable
opkg remove dropbear
```

主机密钥在 `/etc/dropbear`，卸载包不会主动删除已有密钥，便于回滚或重新安装。

## 升级版本

修改 `.github/workflows/release.yml` 中的 `DROPBEAR_VERSION`、`DROPBEAR_COMMIT`、`PKG_RELEASE`，确保 Dropbear 源码提交与版本一致，然后推送对应的 `v<version>-<release>` tag。
