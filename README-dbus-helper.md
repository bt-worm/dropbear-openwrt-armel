# D-Bus launch helper for TY4 (ARMv7-A EABI5 soft-float, glibc 2.30)

为 TY4 宿主构建并发布官方 D-Bus `1.12.26` 的 `dbus-daemon-launch-helper`，
用于按 `/etc/dbus-1/system.conf` 和 `*.service` 文件自动激活系统服务。

## 目标环境

- Linux 4.19.183
- 32 位 ARMv7-A，ELF EABI5，软浮点
- glibc 2.30，动态解释器 `/lib/ld-linux.so.3`
- 宿主 D-Bus 为 `1.12.26`，系统配置路径为 `/etc/dbus-1/system.conf`
- TY4 上 `/etc/dbus-1 -> /opt/upt/apps/etc/dbus-1`
- 宿主提供：
  - `/lib/libdbus-1.so.3`
  - `/lib/libexpat.so.1 -> libexpat.so.1.6.0`
  - `/lib/libpthread.so.0`
  - `/lib/libc.so.6`

## 工作流

`.github/workflows/dbus-helper-release.yml` 支持：

- 推送 `dbus-helper-v*` tag：并行构建 `static` 和 `dynamic` 两个版本，验证后创建 GitHub Release
- `workflow_dispatch`：并行构建并上传两个 Actions artifact，不发布 Release

当前版本：

- D-Bus：`1.12.26`
- expat：`2.2.10`
- 包版本：`1`
- 发布 tag 必须严格匹配 `dbus-helper-v1.12.26-1`

```sh
git tag dbus-helper-v1.12.26-1
git push origin dbus-helper-v1.12.26-1
```

手动触发 workflow（只上传 artifact）：

```sh
gh workflow run dbus-helper-release.yml --ref main
```

## 两种链接版本

每次构建同时产生两个 helper：

| 产物 | libdbus / expat | glibc 运行时 |
| --- | --- | --- |
| `dbus-daemon-launch-helper-static` | 静态链接进 helper | 动态链接宿主 glibc |
| `dbus-daemon-launch-helper-dynamic` | 动态链接宿主 `libdbus-1.so.3`、`libexpat.so.1` | 动态链接宿主 glibc |

两者均：

- 编译时固定 `DBUS_SYSTEM_CONFIG_FILE=/etc/dbus-1/system.conf`
- 无 `RPATH` / `RUNPATH`
- 不含构建路径字符串
- 校验 GLIBC 符号版本不高于 `2.30`
- 安装到目标时要求 `root:root`、权限 `4755`

`static` 版本不依赖宿主 `libdbus-1.so.3` 和 `libexpat.so.1` 的具体版本，
`dynamic` 版本与 TY4 宿主已有的 D-Bus 1.12.26 动态库共用运行库。两者均已实际在
TY4 上验证可启动。

## 构建配置

- 工具链沿用 `ci/buildroot-armel.config` 构建的 Buildroot ARMv7-A soft-float 工具链，
  由 GitHub Actions 缓存复用
- 固定源码：
  - D-Bus `1.12.26`：`8fb4917f5a253d7f9dd928419f5d85726616f92327c6ccc78ec07fb8a0a39f44`
  - expat `2.2.10`：`b2c160f1b60e92da69de8e12333096aeb0c3bf692d41c60794de278af72135a5`
- D-Bus configure 关键参数：
  - `--datadir=/etc`（使默认系统配置为 `/etc/dbus-1/system.conf`）
  - `--libexecdir=/opt/upt/apps/bin`
  - 关闭 selinux、apparmor、libaudit、systemd、tests、文档、user-session 等
- `static` 模式：expat 和 libdbus 使用 `--disable-shared --enable-static`
- `dynamic` 模式：expat 和 libdbus 使用 `--enable-shared --disable-static`，
  最终 helper 由交叉 gcc 直接链接，并通过 `-Wl,-rpath-link` 在链接期解析
  staging 库，因此不会写入 RPATH
- `scripts/check-dbus-helper.sh` 校验 ELF 架构、ARMv7-A 属性、解释器、
  `NEEDED` 依赖、GLIBC 版本、无 RPATH/RUNPATH、无构建路径泄漏及 `4755` 权限

## 发布产物

GitHub Release 包含：

- `dbus-daemon-launch-helper-static`
- `SHA256SUMS-static`
- `dbus-daemon-launch-helper-dynamic`
- `SHA256SUMS-dynamic`

下载并校验：

```sh
# 以 dynamic 为例
grep ' dbus-daemon-launch-helper-dynamic$' SHA256SUMS-dynamic | sha256sum -c -
```

## 在 TY4 上安装

从 Release 下载所需版本，校验后安装为官方 helper 的标准路径：

```sh
chown root:root dbus-daemon-launch-helper-dynamic
chmod 4755 dbus-daemon-launch-helper-dynamic
mv -f dbus-daemon-launch-helper-dynamic /opt/upt/apps/bin/dbus-daemon-launch-helper
chown root:root /opt/upt/apps/bin/dbus-daemon-launch-helper
chmod 4755 /opt/upt/apps/bin/dbus-daemon-launch-helper
```

注意：`chown` 或从部分归档解压后可能清掉 setuid 位，最终应确认：

```sh
ls -l /opt/upt/apps/bin/dbus-daemon-launch-helper
# 应为 -rwsr-xr-x，且属主 UID 为 0
sha256sum /opt/upt/apps/bin/dbus-daemon-launch-helper
```

静态版本同样操作，只需替换源文件名。

修改 `/opt/upt/apps/etc/dbus-1/system.conf`：

```xml
<servicedir>/opt/upt/apps/etc/dbus-1/services</servicedir>
<servicehelper>/opt/upt/apps/bin/dbus-daemon-launch-helper</servicehelper>
```

`system.conf` 位于 `/opt/upt/apps/etc/dbus-1/system.conf`，由 `/etc/dbus-1` 符号链接
指向。TY4 的 `start_dbus.sh` 仅在 `system.conf` 缺失或为空时复制默认配置，
因此重启后自定义配置会保留；修改后需重启 TY4 或重启 D-Bus 才能生效。

## 添加自动激活服务

在 `/opt/upt/apps/etc/dbus-1/services/` 下创建 `<服务名>.service`：

```ini
[D-BUS Service]
Name=com.ty4.dropbear
Exec=/opt/upt/apps/apps/usr/sbin/dropbear -p 192.168.1.1:2222 -r /opt/upt/apps/apps/etc/dropbear/dropbear_ed25519_host_key -D /opt/upt/apps/apps/etc/dropbear -s -g -K 300 -T 3
User=root
```

官方 helper 会：

- 读取 `/etc/dbus-1/system.conf` 和 `servicedir` 下的 `.service` 文件
- 校验服务名、`Exec`、`User`
- 以 `User` 身份（本环境为 root）执行 `Exec`
- 清空环境并设置 `DBUS_STARTER_ADDRESS`、`DBUS_STARTER_BUS_TYPE`

可以在 saf 容器的 `/etc/rc.local` 中等待宿主 socket 后触发一次激活：

```sh
#!/bin/sh
# Trigger host D-Bus activation of TY4 dropbear after the saf container boots
i=0
while [ ! -S /var/run/dbus/system_bus_socket ] && [ "$i" -lt 30 ]; do
    sleep 1
    i=$((i + 1))
done
/usr/bin/dbus-send --system --dest=com.ty4.dropbear / org.freedesktop.DBus.Peer.Ping >/dev/null 2>&1 &
exit 0
```

说明：

- 被执行的程序如果不获取 D-Bus 服务名，`dbus-daemon` 可能会在
  `service_start_timeout` 之后记录一次激活超时；这不会影响已经在后台运行的服务进程。
- TY4 上 saf 的 upper 层 `/opt/upt/apps/apps/etc/rc.local` 会覆盖原始 lower 层文件，
  修改时应同时确认容器内 `/etc/rc.local` 与 upper 文件内容一致。
- 触发激活的 `dbus-send` 建议放到后台并丢弃输出，避免阻塞启动流程。
- 若从 TY4 移除测试服务，应同时删除 `.service` 文件、对应脚本以及缓存/测试产物；
  保留 `org.freedesktop.DBus`，它是总线自身的内置服务，不可删除。

## 目录与持久化说明

- `/opt/upt/apps` 挂载为 `ubi0:apps` UBIFS，写入的文件（包括
  `/opt/upt/apps/bin`、`/opt/upt/apps/etc`）在重启后保留
- saf 容器 overlay：
  - `lowerdir=/opt/upt/framework/saf/rootfs`
  - `upperdir=/opt/upt/apps/apps`
  - `workdir=/opt/upt/apps/olwork`
- `/tmp` 不是持久目录，saf 的 `/tmp` 与宿主 `/tmp` 也不是同一个目录
