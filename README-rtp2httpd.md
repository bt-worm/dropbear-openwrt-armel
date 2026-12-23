# rtp2httpd for OpenWrt (ARM EABI5 soft-float, glibc 2.30)

在同一个仓库中，为运行 OpenWrt 用户态的目标容器构建并发布标准 `rtp2httpd` ipk 包。

## 目标环境

- 32 位 ARM `armv5-eabi`，ELF EABI5，软浮点
- glibc 2.30，位于 `/e8clib`
- 动态运行时库：`libc.so.6`、`libm.so.6`、`libpthread.so.0`、`librt.so.1`
- Linux 4.19.183
- OpenWrt opkg，包架构 `armel`
- 内置 Web Player 已启用

包动态链接目标系统已有的 glibc 运行时库，不携带基础库，也不需要 `LD_LIBRARY_PATH`。rtp2httpd 不依赖 zlib、OpenSSL 或 ffmpeg；`external-m3u` 的 HTTP/HTTPS 抓取需要目标系统单独安装 `curl`。

## 工作流和 tag 约定

仓库现在同时包含 Dropbear 和 rtp2httpd。为避免与 Dropbear workflow 的 `v*` tag 冲突：

- Dropbear：`.github/workflows/release.yml`，tag 示例 `v2026.95-1`
- rtp2httpd：`.github/workflows/rtp2httpd-release.yml`，tag 前缀 `rtp2httpd-v*`

当前 rtp2httpd 版本为 `3.18.0`，包版本 `3.18.0-1`，发布 tag 必须为：

```sh
git tag rtp2httpd-v3.18.0-1
git push origin rtp2httpd-v3.18.0-1
```

触发规则：

- 推送 `rtp2httpd-v*` tag：构建、校验并创建 GitHub Release
- `workflow_dispatch`：只构建并上传 Actions artifact，不发布 Release
- `workflow_dispatch` 勾选 `force_buildroot`：跳过 Bootlin，专门验证 Buildroot 回退路径

```sh
gh workflow run rtp2httpd-release.yml --ref main -f force_buildroot=false
gh workflow run rtp2httpd-release.yml --ref main -f force_buildroot=true
```

### 工具链选择

workflow 首先下载 Bootlin `armv5-eabi--glibc--stable-2020.02-2` 工具链并校验 SHA256，然后用 `scripts/verify-toolchain.sh` 验证：

- 能生成 ELF32、ARM、EABI5、软浮点二进制
- 解释器为 `/lib/ld-linux.so.3`
- 能链接 `libc.so.6` 和 `libcrypt.so.1`
- glibc 版本为 2.30
- 工具链内核头不高于目标 Linux 4.19.183

Bootlin 工具链校验失败，或用它编译 rtp2httpd 失败时，workflow 自动回退到 Buildroot `2020.02.12`，按 `ci/buildroot-armel.config` 构建 ARM926T/ARMv5TE 软浮点、glibc 2.30、4.19 内核头工具链，并缓存结果。回退工具链在 `debian:bullseye` 容器中构建；apt 源使用 `archive.debian.org`；回退版本号、Buildroot 提交和配置哈希都包含在缓存键中。回退工具链同样必须通过 `scripts/verify-toolchain.sh`。

固定上游源码：

| 组件 | 版本 | 固定提交 |
| --- | --- | --- |
| rtp2httpd | 3.18.0 | `045d9cb555553fb02206012345496fdd7e73697f` |
| Buildroot（仅回退） | 2020.02.12 | `1a6bd98fa87996f50f42a27857a9e9f029cc83e0` |

### 构建配置

- 使用上游 `CMakeLists.txt` 交叉编译，`CMAKE_BUILD_TYPE=Release`
- `ENABLE_WEB_PLAYER=ON`，使用上游提交的 `src/embedded_web.h`，无需 Node/pnpm
- `ENABLE_AGGRESSIVE_OPT=OFF`，不使用 LTO/fast-math
- 使用上游 `openwrt-support/rtp2httpd/files/rtp2httpd.init` 和 UCI 配置模板
- `scripts/check-rtp2httpd.sh` 检查 ELF 架构、解释器、动态依赖、GLIBC 符号版本（不得高于 2.30）、RPATH/RUNPATH、构建路径、版本字符串和内置 Web Player
- CI 不运行 QEMU；运行验证在目标容器中手动完成

## 发布产物

Release 包含：

- `rtp2httpd_3.18.0-1_armel.ipk`
- `SHA256SUMS`
- `Packages`
- `Packages.gz`

control 关键字段：

```text
Package: rtp2httpd
Version: 3.18.0-1
SourceName: rtp2httpd
License: GPL-2.0-or-later
Section: net
Architecture: armel
```

包内文件：

```text
/usr/bin/rtp2httpd
/etc/init.d/rtp2httpd
/etc/config/rtp2httpd
/etc/rtp2httpd.conf
/lib/upgrade/keep.d/rtp2httpd
```

`/etc/config/rtp2httpd` 和 `/etc/rtp2httpd.conf` 是 conffiles，并加入 sysupgrade 保留列表。包安装不会自动启动或重启服务；默认 UCI 配置中 `disabled` 为 `1`，需要手动启用或启动。

## 在容器中安装和测试

从 GitHub Release 下载 `.ipk`、`SHA256SUMS` 后：

```sh
grep ' rtp2httpd_3.18.0-1_armel.ipk$' SHA256SUMS | sha256sum -c -
opkg install ./rtp2httpd_3.18.0-1_armel.ipk
```

如果 `opkg` 的架构列表没有 `armel`，可显式强制架构：

```sh
opkg install --force-architecture ./rtp2httpd_3.18.0-1_armel.ipk
```

检查动态依赖和版本：

```sh
ldd /usr/bin/rtp2httpd
/usr/bin/rtp2httpd -h | head -5
```

`ldd` 应解析到系统的 glibc 运行时库，不应出现 `not found`；`/usr/bin/rtp2httpd -h` 的输出应包含 `Version 3.18.0`。

### 配置和启动

UCI 配置位于 `/etc/config/rtp2httpd`。默认使用 UCI 参数（`use_config_file` 为 `0`），常用选项：

```text
config rtp2httpd
    option disabled '0'
    list listen '5140'
    # option upstream_interface 'iptv'
```

也可以把 `/etc/rtp2httpd.conf` 作为配置文件模式使用：在 UCI 中设置 `option use_config_file '1'`，然后编辑 `/etc/rtp2httpd.conf`。

通过 OpenWrt procd 管理：

```sh
/etc/init.d/rtp2httpd enable
/etc/init.d/rtp2httpd start
```

修改配置后重启：

```sh
/etc/init.d/rtp2httpd restart
```

重新下载并加载外部 M3U/EPG：

```sh
/etc/init.d/rtp2httpd reload_m3u
```

默认监听端口为 `5140`（以配置为准）。启动后可在浏览器访问：

- `http://<host>:5140/player`：内置 Web Player
- `http://<host>:5140/status`：状态页
- `http://<host>:5140/playlist.m3u`：播放列表

如果目标容器没有 procd，可直接运行程序进行测试（默认前台/守护行为以 `-h` 输出为准）：

```sh
/usr/bin/rtp2httpd --noconfig --listen 5140
```

确认服务正常后，再由用户执行实际的组播/RTSP 转发、客户端播放和 Web 页面测试。

### 卸载

```sh
/etc/init.d/rtp2httpd stop
/etc/init.d/rtp2httpd disable
opkg remove rtp2httpd
```

`/etc/rtp2httpd.conf` 和 `/etc/config/rtp2httpd` 是 conffiles；卸载包不会主动删除已有的用户配置，便于重新安装或回滚。

## 升级版本

修改 `.github/workflows/rtp2httpd-release.yml` 中的 `RTP2HTTPD_VERSION`、`RTP2HTTPD_COMMIT`、`PKG_RELEASE`，确保上游源码提交与版本一致，然后推送对应的 `rtp2httpd-v<version>-<release>` tag。
