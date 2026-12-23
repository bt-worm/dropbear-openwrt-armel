# OpenWrt ARM EABI5 soft-float packages

本仓库包含两个独立构建并发布的 OpenWrt `armel` 包：

- **Dropbear**：见本文档，workflow 为 `.github/workflows/release.yml`，tag 示例 `v2026.95-1`
- **rtp2httpd**：见 [README-rtp2httpd.md](README-rtp2httpd.md)，workflow 为 `.github/workflows/rtp2httpd-release.yml`，tag 使用 `rtp2httpd-v*`（例如 `rtp2httpd-v3.18.0-1`），避免与 Dropbear 的 `v*` tag 冲突
- **openssh-sftp-server**：见 [README-openssh-sftp-server.md](README-openssh-sftp-server.md)，workflow 为 `.github/workflows/openssh-sftp-server-release.yml`，tag 使用 `openssh-sftp-server-v*`（例如 `openssh-sftp-server-v10.6p2-1`）

# Dropbear for OpenWrt (ARM EABI5 soft-float, glibc 2.30)

为运行 OpenWrt 用户态的目标容器构建并发布标准 `dropbear` ipk 包。

## 目标环境

- Linux 4.19.183
- 32 位 ARM，ELF EABI5，软浮点（`e_flags = 0x05000200`）
- glibc 2.30，位于 `/e8clib`，`/lib/ld-linux.so.3` 和 `/lib/libc.so.6` 为符号链接
- libcrypt 2.30，`/lib/libcrypt.so.1`
- zlib 1.2.13，`/usr/lib/libz.so.1 -> libz.so.1.2.13`
- 包管理器为 opkg，包架构字段使用 `armel`

产物动态链接系统已有的 `libc.so.6`、`libcrypt.so.1` 和 `libz.so.1`，不携带基础库，也不需要 `LD_LIBRARY_PATH`。

## 工作流

`.github/workflows/release.yml` 支持：

- 推送 `v*` tag：构建、验证并创建 GitHub Release
- `workflow_dispatch`：只构建并上传 Actions artifact，不发布 Release

当前版本为 Dropbear `2026.95`，包版本 `2026.95-1`。发布 tag 必须严格匹配：

```sh
git tag v2026.95-1
git push origin v2026.95-1
```

### 工具链选择

workflow 会先下载 Bootlin 的 `armv5-eabi` glibc 预编译工具链，并校验 SHA256 后运行 `scripts/verify-toolchain.sh`。只有以下条件全部满足才会使用：

- 能生成 ELF32、ARM、EABI5、软浮点二进制
- 动态解释器为 `/lib/ld-linux.so.3`
- 能成功链接 `libc.so.6` 和 `libcrypt.so.1`
- sysroot 内 glibc 版本为 2.30

`armv5-eabi--glibc--stable-2020.02-2` 使用 glibc 2.30、GCC 8.4.0、binutils 2.32 和 Linux 4.4.215 内核头；内核头低于目标内核 4.19.183，向后兼容。该页面没有直接标明浮点 ABI 和 `ld-linux.so.3`，因此仍由 `scripts/verify-toolchain.sh` 实际编译链接检查。

Bootlin 工具链下载、解压或验证失败时，workflow 自动回退到 Buildroot `2020.02.12`，按 `ci/buildroot-armel.config` 构建 ARMv5TE 软浮点、glibc 2.30、4.19 内核头的工具链，并缓存编译结果。回退工具链在 `debian:bullseye`（glibc 2.31）容器中构建，避免旧 Buildroot 的 host 工具与 runner 的新 glibc 冲突；容器内的 apt 源切换到 `archive.debian.org` 并关闭有效期检查，因为 bullseye 已结束支持。缓存键包含 Buildroot 提交、`FALLBACK_TOOLCHAIN_REV` 和配置哈希。回退工具链同样必须通过 `scripts/verify-toolchain.sh`。

手动触发 workflow 时可将 `force_buildroot` 设为 true，专门验证回退路径：

```sh
gh workflow run release.yml --ref main -f force_buildroot=true
```

强制回退只上传 Actions artifact，不会发布 Release。回退路径已经通过该方式完成过端到端的工具链构建、Dropbear/zlib 编译和 ipk 验证。

固定上游源码版本：

| 组件 | 版本 | 固定提交 |
| --- | --- | --- |
| Dropbear | 2026.95 | `c83774d6d8271172def0d430af521b4605133e0d` |
| Buildroot（仅回退） | 2020.02.12 | `1a6bd98fa87996f50f42a27857a9e9f029cc83e0` |
| zlib | 1.2.13 | `04f42ceca40f73e2978b50e93806c2a18c1281fc` |

### 构建配置

- Dropbear 以 multicall 方式构建，安装为 `/usr/sbin/dropbear`，`dbclient`、`dropbearkey` 是指向 `../sbin/dropbear` 的符号链接
- 启用 zlib；关闭 PAM、lastlog、utmp/utmpx、wtmp/wtmpx、loginfunc、pututline
- 使用 Dropbear 源码自带的 libtomcrypt/libtommath
- zlib 1.2.13 只用同一交叉工具链编译到临时 staging 目录供链接，不放入 ipk
- `scripts/check.sh` 检查 ELF 架构、解释器、动态依赖、GLIBC 符号版本（不得高于 2.30）、RPATH/RUNPATH 和构建路径泄漏
- CI 不运行 QEMU；运行验证和 SSH 功能测试在目标容器中手动完成

## 发布产物

Release 包含：

- `dropbear_2026.95-1_armel.ipk`
- `SHA256SUMS`
- `Packages`
- `Packages.gz`

control 关键字段：

```text
Package: dropbear
Version: 2026.95-1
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
grep ' dropbear_2026.95-1_armel.ipk$' SHA256SUMS | sha256sum -c -
opkg install ./dropbear_2026.95-1_armel.ipk
```

如果该容器的 opkg 可接受架构列表中没有 `armel`，可显式强制架构：

```sh
opkg install --force-architecture ./dropbear_2026.95-1_armel.ipk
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
