# ext2/ext3/ext4 userspace tools for TY4

为 TY4 宿主机构建基于 FUSE 的 ext2/ext3/ext4 用户空间工具（`fuse2fs` 和 e2fsprogs 工具集）。

## 目标环境与背景

TY4 当前内核为 Linux 4.19.183，检查 `/proc/config.gz` 和 `/proc/filesystems` 得到：

```text
# CONFIG_EXT2_FS is not set
# CONFIG_EXT3_FS is not set
# CONFIG_EXT4_FS is not set
# CONFIG_BLK_DEV_LOOP is not set
# CONFIG_BLK_DEV_NBD is not set
CONFIG_FUSE_FS=y
```

- 内核没有 ext2/ext3/ext4 文件系统驱动，也没有对应内核模块；
- 没有 loop/NBD 设备支持；
- 内核内置 FUSE，存在 `/dev/fuse`（`crw-rw---- 10, 229`）和 `/sys/fs/fuse/connections`；
- root 具有 `CAP_SYS_ADMIN`。

因此通过用户空间 FUSE 实现 ext2/ext3/ext4 访问，不需要内核 ext4 驱动或 loop 设备。

## 工作流

`.github/workflows/ext4fs-release.yml` 支持：

- 推送 `ext4fs-v*` tag：构建、验证并创建 GitHub Release
- `workflow_dispatch`：只构建并上传 Actions artifact，不发布 Release

发布 tag 必须匹配：

```sh
git tag ext4fs-v1.47.4-1
git push origin ext4fs-v1.47.4-1
```

### 工具链

复用 `ci/buildroot-armel.config` 生成的 Buildroot ARMv7-A（Cortex-A7）、EABI5、软浮点、glibc 2.30、4.19 内核头工具链，与仓库内其他 TY4 组件一致。工具链缓存键仍为：

```text
buildroot-1a6bd98fa87996f50f42a27857a9e9f029cc83e0-2-<hash>
```

## 固定上游源码

| 组件 | 版本 | 源码 | SHA256 |
| --- | --- | --- | --- |
| e2fsprogs | 1.47.4 | `https://mirrors.edge.kernel.org/pub/linux/kernel/people/tytso/e2fsprogs/v1.47.4/e2fsprogs-1.47.4.tar.gz` | `da274408bebbfd13a5a2fc3cfc66e3ffff17c48534673aa67f88d49b99123b96` |
| libfuse | 3.18.3 | `https://github.com/libfuse/libfuse/releases/download/fuse-3.18.3/fuse-3.18.3.tar.gz` | `bcd19582c5e30f7fe45dd86a5540e998590aa01903afc7ebcbeea6c8ac5421ee` |

## 构建方式

默认采用**动态链接**方式，不修改上游源码：

- libfuse 3.18.3 使用 `meson` 交叉编译，构建共享库 `libfuse3.so.*` 和 `fusermount3`；
- e2fsprogs 1.47.4 使用 `configure` 交叉编译，启用 `--enable-elf-shlibs`、`--enable-libuuid`、`--enable-libblkid`、`--enable-fuse2fs`；
- 禁用 NLS、uuidd、defrag、e2image、fsck wrapper、e2initrd-helper、libarchive；
- 关闭 libfuse 的 io_uring（Linux 4.19 不支持），不启用 examples/tests，不安装 setuid；
- 运行时动态依赖 TY4 的 `/lib` glibc 2.30，以及安装目录内的 `lib/libfuse3.so.*`、`lib/libext2fs.so.*`、`lib/libe2p.so.*`、`lib/libcom_err.so.*`、`lib/libss.so.*`、`lib/libuuid.so.*`、`lib/libblkid.so.*`；
- 二进制/共享库使用基于 `$ORIGIN` 的相对 `RUNPATH`（`$ORIGIN:$ORIGIN/../lib`），不含构建目录或 staging 路径；整个 `/opt/upt/apps/ext4fs` 目录可以移动到其他路径，只要保持 `bin`、`lib`、`etc` 的相对关系不变；
- 不打包头文件、man 手册、pkg-config 文件和静态库。

### 构建脚本

- `scripts/build-ext4fs.sh`：交叉编译 libfuse 3.18.3 和 e2fsprogs 1.47.4，安装到 staging 的 `/opt/upt/apps/ext4fs`，并使用 host 侧 `patchelf` 将所有打包 ELF 的 `RUNPATH` 统一规范为 `$ORIGIN:$ORIGIN/../lib`；
- `scripts/check-ext4fs.sh`：检查 ELF 架构、ARMv7-A、EABI5 软浮点、解释器、动态依赖、RPATH、GLIBC 符号版本（不得高于 2.30）、无构建路径泄漏，以及工具和符号链接；
- `scripts/make-ext4fs-dist.sh`：生成 `ext4fs-1.47.4-1-armv7a-softfloat.tar.gz` 和 `SHA256SUMS`。

## 安装位置

推荐安装到持久化 UBIFS 的独立前缀：

```text
/opt/upt/apps/ext4fs/
├── bin/
├── lib/
└── etc/
```

TY4 上的目录说明：

- `/` 为只读 squashfs，不能安装；
- `/var`、`/tmp` 为 tmpfs，重启丢失；
- `/opt/upt/apps` 为持久化 `ubi0:apps`，适合安装；
- `/opt/upt/apps/apps` 是 saf 容器 overlay upperdir，不适合放宿主工具；
- `/data`、`/bob` 空间较小；`/mnt/usb*` 为可移动介质。

安装命令：

```sh
tar -xzf ext4fs-1.47.4-1-armv7a-softfloat.tar.gz -C /
```

安装后目录位于 `/opt/upt/apps/ext4fs`。该目录可以整体移动到其他路径，库加载通过相对 `$ORIGIN` 搜索，不依赖固定安装路径。

注意：`mke2fs.conf` 和 `fuse.conf` 的默认编译路径仍为 `/opt/upt/apps/ext4fs/etc`。移动目录后：

- `mke2fs` 在没有配置文件时会使用内置默认值（实测可正常创建 ext4 镜像）；
- 如需使用移动后目录中的配置，可设置 `MKE2FS_CONFIG=<新路径>/etc/mke2fs.conf`；
- `fusermount3` 对 `fuse.conf` 的路径来自编译期固定值，如依赖其中的选项，需要保持原路径或后续做源码适配。

## 使用方式

TY4 默认 `PATH` 不包含 `/opt/upt/apps/ext4fs/bin`，建议显式设置：

```sh
export PATH=/opt/upt/apps/ext4fs/bin:$PATH
```

### 创建、检查和调整 ext 镜像/设备

```sh
mke2fs -t ext4 -F /tmp/test.ext4 64M
e2fsck -f /tmp/test.ext4
dumpe2fs -h /tmp/test.ext4
tune2fs -l /tmp/test.ext4
resize2fs /tmp/test.ext4 128M
```

也提供兼容名称：

```text
mkfs.ext2  -> mke2fs
mkfs.ext3  -> mke2fs
mkfs.ext4  -> mke2fs
fsck.ext2  -> e2fsck
fsck.ext3  -> e2fsck
fsck.ext4  -> e2fsck
```

### 通过 FUSE 挂载

挂载点建议放在 tmpfs 下，例如：

```sh
mkdir -p /var/tmp/ext4-mnt
```

挂载：

```sh
fuse2fs /path/to/image.ext4 /var/tmp/ext4-mnt
```

卸载：

```sh
fusermount3 -u /var/tmp/ext4-mnt
```

#### 读写限制和只读说明

`fuse2fs` 基于 libext2fs 在用户空间实现 ext4 操作，不等同于内核 ext4 驱动：

- 使用 journal 的 ext4 文件系统在挂载时会打印日志不支持警告；
- 异常卸载可能导致文件系统损坏，需要使用 `e2fsck -f` 检查；
- **`-o ro` 不会阻止 fuse2fs 以读写方式打开底层镜像**：在 TY4 上实测 e2fsprogs 1.47.4 的 `fuse2fs -o ro` 仍会修改镜像的 superblock/mount count（即使挂载期间没有业务写入）；
- 如需严格只读检查，使用 `e2fsck -n`、`dumpe2fs`、只读模式的 `debugfs -R ...`（不要加 `-w`），或先复制镜像再挂载；
- 如需修改镜像，建议先备份，并在卸载后执行 `e2fsck -f`；
- `fusermount3` 未设置 setuid，按 root 运行时可直接使用；非 root 用户如需挂载，需要额外配置权限。

> 说明：当前构建没有修改上游 e2fsprogs 源码。如果需要让 `fuse2fs -o ro` 在 open 镜像时真正去掉 `EXT2_FLAG_RW`，需要对 e2fsprogs 源码做补丁，实施前应先确认。

### 离线操作

不使用 FUSE 挂载时，也可以直接用 `debugfs` 等工具离线操作镜像：

```sh
debugfs -R 'ls -l /' /path/to/image.ext4
debugfs -w -R 'write /tmp/file /file' /path/to/image.ext4
```

## 验证

CI 中执行：

```sh
scripts/build-ext4fs.sh
scripts/check-ext4fs.sh
scripts/make-ext4fs-dist.sh
```

本地可在 TY4 上验证：

```sh
export PATH=/opt/upt/apps/ext4fs/bin:$PATH
mke2fs -t ext4 -F /tmp/test.ext4 16M
e2fsck -f /tmp/test.ext4
mkdir -p /var/tmp/ext4-mnt
fuse2fs /tmp/test.ext4 /var/tmp/ext4-mnt
ls -la /var/tmp/ext4-mnt
fusermount3 -u /var/tmp/ext4-mnt
e2fsck -fn /tmp/test.ext4
rm -f /tmp/test.ext4
```

`/tmp` 在 TY4 上指向 tmpfs，测试镜像和挂载点不会写入持久化存储。
