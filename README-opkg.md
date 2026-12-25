# opkg 0.1.8 for OpenWrt (ARMv7-A soft-float, glibc 2.30)

在现有工具链基础上构建并发布 OpenWrt 补丁版 `opkg 0.1.8` ipk 包。

## 目标环境

- Linux 4.19.183
- 32 位 ARMv7-A，ELF EABI5，软浮点，不使用 VFP/NEON
- glibc 2.30，位于 `/e8clib`
- OpenWrt opkg，包架构 `armel`
- 目标主机当前 `opkg --version` 为 `opkg version 0.1.8`，包版本为 `9c97d5ecd795709c8584e972bfdf3aee3a5b846d-9`

## 源码和补丁

使用 opkg 0.1.8 的上游提交 `9c97d5ecd795709c8584e972bfdf3aee3a5b846d`（`openwrt/opkg-lede`），并在 Actions 临时目录下载、校验 SHA256：

```text
https://github.com/openwrt/opkg-lede/archive/9c97d5ecd795709c8584e972bfdf3aee3a5b846d.tar.gz
SHA256: 99a9535a2f408e320c80c4208b9d98383769317d0d01efba175b9b5c61b9d510
```

仓库 `patches/opkg/` 保存 OpenWrt/LEDE 的 27 个 opkg 0.1.8 补丁，提供与 saf 当前 opkg 一致的功能，包括：

- usign 签名校验与 `/usr/sbin/opkg-key`
- sha256 校验
- `find` 命令、`--size`、`--force-checksum`、`--force-signature`
- `--lists-dir`、gzip 包列表
- 升级时执行 prerm/postrm 等修复

## 工作流和 tag

workflow 为 `.github/workflows/opkg-release.yml`，tag 前缀 `opkg-v*`：

```text
opkg-v0.1.8-1
```

当前包版本为 `0.1.8-1`：

```sh
git tag opkg-v0.1.8-1
git push origin opkg-v0.1.8-1
```

触发规则：

- 推送 `opkg-v*` tag：构建、校验并创建 GitHub Release
- `workflow_dispatch`：只构建并上传 Actions artifact，不发布 Release

```sh
gh workflow run opkg-release.yml --ref main
```

## 工具链和构建配置

复用仓库当前的 Buildroot `2020.02.12` ARMv7-A（Cortex-A7）+ EABI + soft-float 工具链（glibc 2.30、Linux 4.19 内核头），使用同一 Actions 缓存。

构建配置：

```text
--disable-curl
--disable-gpg
--disable-openssl
--disable-pathfinder
--enable-sha256
--enable-usign
--disable-md5
--with-opkgetcdir=/etc
--with-opkglockfile=/var/lock/opkg.lock
```

产物动态链接目标系统 glibc 2.30，不携带 glibc 或其他运行时库。下载使用系统已有的 `wget`，签名校验通过 `/usr/sbin/opkg-key` 调用系统已有的 `usign`。

## 包内容和布局

包内文件与 saf 当前 opkg 包布局一致：

```text
/bin/opkg
/usr/sbin/opkg-key
/etc/opkg.conf
/etc/opkg/customfeeds.conf
/etc/opkg/distfeeds.conf
/etc/opkg/keys/
/etc/uci-defaults/20_migrate-feeds
/lib/upgrade/keep.d/opkg
```

配置文件内容与 saf 当前文件一致：

- `/etc/opkg.conf`：包含 `option check_signature 1`、`arch bcm6855v2 200`、`arch armel 100` 等
- `/etc/opkg/customfeeds.conf`：默认注释模板
- `/etc/opkg/distfeeds.conf`：现有 Chaos Calmer BCM6855V2 feeds
- `/etc/opkg/keys/`：空目录，保留目标已有密钥
- `conffiles`：`/etc/opkg.conf`、`/etc/opkg/customfeeds.conf`

control 关键字段：

```text
Package: opkg
Version: 0.1.8-1
Essential: yes
SourceName: opkg
License: GPL-2.0
Section: base
Architecture: armel
```

## 安装和手动测试

从 GitHub Release 下载 `.ipk`、`SHA256SUMS` 后：

```sh
grep ' opkg_0.1.8-1_armel.ipk$' SHA256SUMS | sha256sum -c -
opkg install ./opkg_0.1.8-1_armel.ipk
```

安装后静态检查：

```sh
opkg --version
opkg print-architecture
opkg status opkg
ls -l /bin/opkg /usr/sbin/opkg-key /etc/opkg.conf
```

`opkg --version` 应输出 `opkg version 0.1.8`。CI 不运行 QEMU 或冒烟测试，实际安装、feed 更新和包管理功能由用户在目标容器中手动验证。

## 升级版本

修改 `.github/workflows/opkg-release.yml` 中的 `OPKG_VERSION`、`OPKG_COMMIT`、`OPKG_TARBALL_URL`、`OPKG_TARBALL_SHA256`、`PKG_RELEASE`，核对 `patches/opkg/` 和 `packaging/opkg/`，然后推送 `opkg-v<version>-<release>` tag。
