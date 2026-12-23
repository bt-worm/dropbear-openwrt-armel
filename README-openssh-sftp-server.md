# openssh-sftp-server for OpenWrt (ARMv7-A EABI5 soft-float, glibc 2.30)

为运行 OpenWrt 用户态的目标容器构建并发布只包含 OpenSSH `sftp-server` 的 ipk 包。不构建也不安装完整 `openssh-server`、`sshd`、OpenSSH 客户端或其他工具。

## 目标环境

- 32 位 ARMv7-A，ELF EABI5，软浮点，不使用 VFP/NEON
- glibc 2.30，位于 `/e8clib`
- 动态运行时库：目标系统的 glibc 运行时库（至少 `libc.so.6`）
- Linux 4.19.183
- OpenWrt opkg，包架构 `armel`
- 现有 Dropbear 提供 SSH 服务，本包只提供 SFTP 子系统进程

本包使用 `--without-openssl --without-zlib` 构建。`sftp-server` 通过 stdin/stdout 与 SSH 会话通信，SSH 传输和压缩由 Dropbear 负责，因此 `sftp-server` 不需要 OpenSSL 或 zlib，也不携带基础库。

## 源码和版本

使用 OpenSSH 官方 release tarball：

```text
https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/openssh-10.6p2.tar.gz
SHA256: 9ae44872090cf2f06b3cf9ff147e7f16f309671340763ed2f99248398ae29d5b
```

tarball 自带生成的 `configure`，不需要 autoconf。构建时只执行 `make sftp-server`，不会构建 `sshd` 或其他 OpenSSH 程序。

## 工作流和 tag 约定

仓库目前包含 Dropbear、rtp2httpd 和 openssh-sftp-server 三个独立包，各自使用独立 workflow 和 tag 前缀。openssh-sftp-server 的 tag 前缀为 `openssh-sftp-server-v*`：

```text
openssh-sftp-server-v10.6p2-2
```

当前包版本为 `10.6p2-2`，发布 tag 必须为：

```sh
git tag openssh-sftp-server-v10.6p2-2
git push origin openssh-sftp-server-v10.6p2-2
```

触发规则：

- 推送 `openssh-sftp-server-v*` tag：构建、校验并创建 GitHub Release
- `workflow_dispatch`：只构建并上传 Actions artifact，不发布 Release

手动触发 workflow：

```sh
gh workflow run openssh-sftp-server-release.yml --ref main
```

### 工具链

workflow 固定使用 Buildroot `2020.02.12`，按 `ci/buildroot-armel.config` 构建 ARMv7-A（Cortex-A7）、EABI 软浮点、无 VFP/NEON、glibc 2.30、4.19 内核头的工具链，并缓存在 GitHub Actions 中。`scripts/verify-toolchain.sh` 会验证默认参数和显式 `-march=armv7-a -mfloat-abi=soft` 均能生成 ELF32 ARMv7-A EABI5 软浮点二进制、解释器为 `/lib/ld-linux.so.3`、glibc 2.30、内核头不高于 4.19.183。

## 发布产物

Release 包含：

- `openssh-sftp-server_10.6p2-2_armel.ipk`
- `SHA256SUMS`
- `Packages`
- `Packages.gz`

包内文件采用 OpenWrt 标准布局：

```text
/usr/lib/sftp-server
/usr/libexec/sftp-server -> ../lib/sftp-server
```

control 关键字段：

```text
Package: openssh-sftp-server
Version: 10.6p2-2
SourceName: openssh
License: BSD-2-Clause BSD-3-Clause ISC
Section: net
Architecture: armel
```

包不包含 init 脚本、配置文件、conffiles 或 postinst，也不声明额外依赖，安装后不会启动新服务。

## 在容器中安装和测试

从 GitHub Release 下载 `.ipk`、`SHA256SUMS` 后：

```sh
grep ' openssh-sftp-server_10.6p2-2_armel.ipk$' SHA256SUMS | sha256sum -c -
opkg install ./openssh-sftp-server_10.6p2-2_armel.ipk
```

如果 `opkg` 的架构列表没有 `armel`，可显式强制架构：

```sh
opkg install --force-architecture ./openssh-sftp-server_10.6p2-2_armel.ipk
```

检查文件、动态依赖和架构：

```sh
ls -l /usr/lib/sftp-server /usr/libexec/sftp-server
ldd /usr/lib/sftp-server
```

`ldd` 应解析到目标系统的 glibc 运行时库，不应出现 `not found`；`/usr/libexec/sftp-server` 应指向 `../lib/sftp-server`。`/usr/lib/sftp-server` 应至少解析到 `libc.so.6`（以及 glibc 的 `libdl.so.2`、`libutil.so.1`、`libresolv.so.2` 等运行时库），不应依赖 `libcrypto`、`libssl` 或 `libz`。

Dropbear 默认的 SFTP 子系统路径为 `/usr/libexec/sftp-server`，安装本包后由现有 Dropbear 服务直接调用，无需修改 Dropbear 配置或启动新的服务。可以从另一台机器使用 SFTP 客户端连接目标 Dropbear（例如 `sftp user@host`），确认可以列出目录和传输文件；本包不包含 `sshd`，不会监听额外端口。

### 卸载

```sh
opkg remove openssh-sftp-server
```

卸载只删除 `sftp-server` 二进制和符号链接，不影响 Dropbear 服务及其主机密钥。

## 升级版本

修改 `.github/workflows/openssh-sftp-server-release.yml` 中的 `OPENSSH_VERSION`、`OPENSSH_TARBALL_URL`、`OPENSSH_TARBALL_SHA256`、`PKG_RELEASE`，确保版本和 tarball 校验值一致，然后推送对应的 `openssh-sftp-server-v<version>-<release>` tag。
