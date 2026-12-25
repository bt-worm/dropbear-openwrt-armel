# BusyBox for OpenWrt (ARMv7-A soft-float, glibc 2.30)

在现有工具链基础上构建并发布包含指定命令集的 `busybox` ipk 包。

## 目标环境

- Linux 4.19.183
- 32 位 ARMv7-A，ELF EABI5，软浮点，不使用 VFP/NEON
- glibc 2.30，位于 `/e8clib`
- OpenWrt opkg，包架构 `armel`
- 现有系统自带 `/bin/busybox`（旧包 `busybox 1.23.2-1`）；本包会作为同名 `busybox` 包的新版本安装，替换 `/bin/busybox` 并安装新的 applet 符号链接

## 上游源码

使用 BusyBox 官方 release tarball，并应用 OpenWrt 的 `lock`/`netmsg` 补丁：

```text
https://busybox.net/downloads/busybox-1.38.0.tar.bz2
SHA256: 34f9ea6ff8636f2c9241153b9114eefa9e65674a45318ae1ef95bb5f31c53bb2
```

仓库内保存的补丁：

- `patches/busybox/210-add_netmsg_util.patch`
- `patches/busybox/220-add_lock_util.patch`

这两个补丁来自 OpenWrt 的 `package/utils/busybox/patches/`，为 BusyBox 添加 `netmsg` 和 `lock` applet。官方源码包只在 GitHub Actions 临时目录下载并校验 SHA256，不提交到仓库。

## 工作流和 tag

workflow 为 `.github/workflows/busybox-release.yml`，tag 前缀 `busybox-v*`：

```text
busybox-v1.38.0-3
```

当前包版本为 `1.38.0-3`：

```sh
git tag busybox-v1.38.0-3
git push origin busybox-v1.38.0-3
```

触发规则：

- 推送 `busybox-v*` tag：构建、校验并创建 GitHub Release
- `workflow_dispatch`：只构建并上传 Actions artifact，不发布 Release

```sh
gh workflow run busybox-release.yml --ref main
```

## 工具链

复用仓库当前的 Buildroot `2020.02.12` ARMv7-A（Cortex-A7）+ EABI + soft-float 工具链（glibc 2.30、Linux 4.19 内核头），使用同一 Actions 缓存。构建和产物检查保持：

- ELF32 小端 ARM、EABI5、soft-float、ARMv7-A（Application profile）
- 动态解释器 `/lib/ld-linux.so.3`
- 动态链接目标系统 glibc 2.30，无 RPATH/RUNPATH，无 GLIBC 版本高于 2.30
- 包内不携带 glibc 或其他运行时库

## 包含的命令

完整清单在 `scripts/busybox-applets.txt`，构建脚本和检查脚本都以该清单为准。当前共 143 个命令，包含：

```text
[ [[ arping ash awk basename bunzip2 bzcat cat chgrp chmod chown chroot clear cmp cp crond crontab cut date dd devmem df dirname dmesg du echo egrep env expr false fgrep find free fsync fuser getopt grep gunzip gzip head hexdump hostid id ifconfig kill killall less ln lock logger ls md5sum mkdir mkfifo mknod mktemp mount mv nc netmsg netstat nice nslookup pgrep pidof ping ping6 printf ps pstree pwd readlink reset rm rmdir route sed seq sh sleep sort strings sync tail tar tee telnet telnetd test tftp time top touch tr traceroute traceroute6 true umount uname uniq uptime vi wc wget which xargs yes zcat lsof watch timeout realpath blkid nohup setsid iostat mpstat vmstat losetup unzip xz unxz insmod klogd lsmod modprobe passwd pivot_root reboot rmmod run-parts setlogcons start-stop-daemon sysctl switch_root syslogd ubiattach ubidetach vconfig watchdog mdev printenv
```

该清单完整覆盖目标主机当前 BusyBox 1.23.2 的全部 109 个 applet，并额外包含最初要求的 14 个 applet 和后续追加的 20 个 applet（`insmod klogd lsmod modprobe passwd pivot_root reboot rmmod run-parts setlogcons start-stop-daemon sysctl switch_root syslogd ubiattach ubidetach vconfig watchdog mdev printenv`）。`lock` 和 `netmsg` 不是 BusyBox 1.38.0 上游 applet，由 OpenWrt 的 210/220 补丁提供。最初要求中的 `ss` 不在 BusyBox 上游或 OpenWrt BusyBox 中，仍然省略。

追加 applet 的功能配置按上游默认值开启：完整版 `modprobe`（非 `MODPROBE_SMALL`，支持 `modules.dep`、`modules.alias`、`modules.symbols`、黑名单和 `--show-depends`）、`mdev` 的 `/etc/mdev.conf`/重命名/命令执行/固件加载/守护模式、`syslogd` 的日志轮转/远程日志/重复过滤/`syslog.conf`、`klogd` 的 `klogctl` 接口，以及 `run-parts` 和 `start-stop-daemon` 的附加选项。

`[`、`[[`、`test` 分别由 BusyBox 的 `TEST1`、`TEST2`、`TEST` 配置提供，`sh` 由 `ASH` 和 `SH_IS_ASH` 提供，并启用 `ASH_TEST`、`ASH_BASH_COMPAT` 以支持 shell 内建 `[[ ... ]]`。

## 长选项处理

除 OpenWrt 的 210/220 补丁外不修改 BusyBox 源码；所有包内 applet 只要上游提供可配置的长选项支持，均已开启：

- `CONFIG_LONG_OPTS=y`：启用 `getopt32long` 及 `ENABLE_LONG_OPTS` 控制的 applet 长选项，包括 `env`、`mkdir`、`mv`、`grep`/`egrep`/`fgrep`、`xargs`、`cmp`、`ls`、`cut`、`date`、`sed`、`rmdir`、`touch`、`uname`、`mktemp` 等
- 逐 applet 长选项配置全部开启：`CONFIG_FEATURE_CP_LONG_OPTIONS=y`、`CONFIG_FEATURE_CHOWN_LONG_OPTIONS=y`、`CONFIG_FEATURE_GZIP_LONG_OPTIONS=y`、`CONFIG_FEATURE_GUNZIP_LONG_OPTIONS=y`、`CONFIG_FEATURE_TAR_LONG_OPTIONS=y`、`CONFIG_FEATURE_NSLOOKUP_LONG_OPTIONS=y`、`CONFIG_FEATURE_WGET_LONG_OPTIONS=y`、`CONFIG_FEATURE_RUN_PARTS_LONG_OPTIONS=y`、`CONFIG_FEATURE_START_STOP_DAEMON_LONG_OPTIONS=y`
- `modprobe` 使用完整实现并启用 `FEATURE_GETOPT_LONG`/`LONG_OPTS` 提供的 `--show-depends`；`insmod`、`rmmod`、`lsmod` 上游没有 `--...` 长选项表
- `CONFIG_FEATURE_GETOPT_LONG=y`：启用 `getopt` 的长选项支持
- `CONFIG_FEATURE_PS_LONG=y`、`CONFIG_FEATURE_PS_WIDE=y`：启用 `ps` 原生 `-l`/`-w` 输出选项；`ps` 上游没有 GNU `--...` 长选项表
- `find` 上游使用单横线选项（如 `-maxdepth`、`-mindepth`），没有 GNU `--...` 长选项表，无法仅通过配置开启

未包含在包内的 applet（如 `diff`、`bc`、`install`、`ipcalc`、`ftpget`/`ftpput`、`setconsole`）不启用，其长选项配置不适用于本包。

## 包内容和布局

使用标准 BusyBox 安装布局：

```text
/bin/busybox
/bin/<applet> -> busybox
/sbin/<applet> -> ../bin/busybox
/usr/bin/<applet> -> ../../bin/busybox
/usr/sbin/<applet> -> ../../bin/busybox
```

包不包含 `/etc/busybox.conf`、init 脚本、conffiles 或 postinst，不启动任何服务。

control 关键字段：

```text
Package: busybox
Version: 1.38.0-3
Essential: yes
SourceName: busybox
License: GPL-2.0-only
Section: base
Architecture: armel
```

## 安装和手动测试

从 GitHub Release 下载 `.ipk`、`SHA256SUMS` 后：

```sh
grep ' busybox_1.38.0-3_armel.ipk$' SHA256SUMS | sha256sum -c -
opkg install ./busybox_1.38.0-3_armel.ipk
```

目标 `/etc/opkg.conf` 已有 `arch armel 100`；如果其他环境缺少该行，可添加或使用 `--force-architecture`。由于目标已有同名旧 `busybox` 包，安装会将其升级/替换；`busybox` 是基础系统包，卸载前请确认不会破坏 `/bin/sh` 等基础命令。

安装后静态检查：

```sh
ls -l /bin/busybox /bin/lock /bin/netmsg /bin/sh /usr/bin/date /usr/bin/sed /usr/bin/tar
ldd /bin/busybox
/bin/busybox --list | head -20
```

逐项验证命令可由 `scripts/busybox-applets.txt` 对照，例如：

```sh
for cmd in awk find grep sed tar ps xz unxz lsof; do command -v "$cmd"; done
```

不需要自动启动服务；`crond`、`telnetd` 等命令按需手动运行。CI 不运行 QEMU 或冒烟测试，功能验证在目标容器中手动完成。

## 升级版本

修改 `.github/workflows/busybox-release.yml` 中的 `BUSYBOX_VERSION`、`BUSYBOX_TARBALL_URL`、`BUSYBOX_TARBALL_SHA256`、`PKG_RELEASE`，核对 `scripts/busybox-applets.txt` 和 `ci/busybox.config` 所需 applet 均存在，然后推送 `busybox-v<version>-<release>` tag。
