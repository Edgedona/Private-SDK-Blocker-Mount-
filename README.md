# Private SDK Blocker (Mount)

一个 Magisk / KernelSU / APatch 模块：用 **bind mount / tmpfs** 在应用所在 zygote/usap 的 mount namespace 中覆盖指定目录（或文件），让应用看不到腾讯 X5/TBS、UC/U4、字节等内置私有 WebView/SDK 的数据目录，从而尽量回落到系统 WebView。**不移动、不复制、不删除应用原始数据**；禁用或卸载时只做 umount，原目录立即恢复原样。

> 当前版本：`v0.3.1`（模块 id：`psb_mount`）
>
> 验证状态：在本地 Android 15 / KernelSU 3.2.5 测试环境完成了真实挂载验证：`empty`、`tmpfs`、文件目标、自动创建占位目录、`restore`，以及 KernelSU WebUI 页面与桥接均通过。`v0.3.0` 增加了 WebUI 预设页、应用列表分页/懒加载图标与命令性能优化；`v0.3.1` 修复了预设页添加后其他按钮变灰的问题，并把目标页、扫描页按应用合并显示图标与目录。主机侧逻辑测试 `128 passed, 0 failed`。不同的厂商 ROM / SELinux 策略仍可能有差异，见「已知限制」。

## 它做什么，不做什么

**做：**

- 按包名、相对目录配置，在 zygote/usap 的 mount namespace 里把目标替换成：
  - `empty`：root 所有的空目录（或空文件）bind mount，应用看到正常对象但内容为空、不可写；
  - `tmpfs`：64K、`0555`、`nosuid,nodev` 的临时文件系统；
- 只处理 `/data/user/0/<包名>/` 下的指定目录或文件，配置可随时启用/禁用；
- 通过 `am force-stop --user 0 <包名>` 让变化在下一次启动应用时生效；
- 记录状态到 `/data/adb/psb_mount/state/targets.tsv`，卸载模块时自动 umount；
- 对不存在的目标按需创建空占位目录，并在禁用/还原时尝试移除（仅当它是本模块创建的且为空）；
- 提供 KernelSU WebUI 控制台（`window.ksu` 桥），同时保留全部 shell 脚本接口。

**不做：**

- 不修改 APK、不注入进程、不 Hook Java/native 代码；
- 不修改系统全局 `webview_provider` 设置，不影响其他应用；
- 不搬运或删除应用原数据，也不做备份；
- 不保证所有应用都会回落：硬编码加载私有内核、或对空目录直接崩溃的应用仍可能异常；
- 不支持多用户 / 工作资料（仅 user 0），不处理 uid < 10000 的系统应用；
- 不处理 `/data/user/0/<包名>/` 以外的数据位置（如外置存储、`/data/media`）。

## 安装

要求：已 root 的 Android 设备，管理器为 Magisk（建议 20.4+）、KernelSU 或 APatch；root shell 中需要有 `nsenter`、`mount`、`umount`、`awk`、`grep`、`sed`、`realpath`。

1. 在模块管理器里安装 `dist/psb_mount-v0.3.1.zip`（KernelSU 也可 `ksud module install <zip>`）；
2. 重启设备；
3. 首次启动后，`post-fs-data.sh` 会在 `/data/adb/psb_mount/config.conf` 放置示例配置（默认全部为 `enabled=0`，不会拦截任何东西），随后 `service.sh` 等待 user 0 解锁并执行一次 `apply.sh`。

模块文件安装在 `/data/adb/modules/psb_mount/`；持久数据在 `/data/adb/psb_mount/`。

### KernelSU WebUI

在 KernelSU 管理器中打开本模块的 WebUI（需要管理器支持 WebUI；页面由 `webui.sh` + `webroot/` 提供，全部为本地静态资源，不依赖联网）：

![WebUI 总览](docs/webui.png)

- **总览**：显示命名空间数量、启用目标、状态记录、已挂载数量；提供「刷新」「应用配置」「预演」「恢复挂载」。应用/恢复会弹出确认框。
- **目标**：选择应用（应用选择器按 24 项分页，支持包名过滤和键盘上下键；应用列表缓存 10 分钟，图标按需懒加载；应用选择器和「扫描」列表都会显示应用图标与包名，图标由 KernelSU 的 `ksu://icon/<包名>` 提供，取不到图标时回退为首字母色块）、输入相对目录或通过「浏览目录」选择、选择 `empty`/`tmpfs` 后添加。已配置目标按应用合并为一张卡片（图标 + 包名、目录标签），开关和模式对应用下所有目录生效；点目录标签上的 × 可单独移除一个目录。
- **预设**：内置常见应用的私有 WebView/SDK 目录清单（`presets.conf`）；默认只显示本机实际安装的应用，可勾选「显示未安装的预设」查看完整清单。每个预设会标出本机实际存在的目录和缺失目录；「一键添加」只把本机真实存在且尚未配置的目录写入配置，不会自动执行挂载。默认停用的高风险预设带「谨慎」标记。
- **扫描**：按常见私有 WebView/SDK 目录名扫描 `/data/user/0`，按应用分组显示候选目录数量与目录标签；点一次即可把该应用本机存在且未配置的全部候选目录加入。**不要启用 `app_webview`**（系统 WebView 自己的数据目录）。
- **日志**：查看 `/data/adb/psb_mount/logs/apply.log`。
- **诊断**：运行 `doctor.sh`、按包名查询进程 `/proc/<pid>/maps` 并给出 WebView 回落判断，以及查看模块信息。

![预设页：显示未安装的预设清单](docs/webui-presets.png)
![应用选择器：应用图标 + 包名](docs/webui-icons.png)

WebUI 使用 KernelSU 的 `window.ksu.exec` 桥调用 `webui.sh`。如果页面顶部显示「未连接」，说明当前管理器没有注入 WebUI bridge（例如非 KernelSU 环境或旧版管理器），此时请使用下方的 shell 命令。

## 配置

默认配置不会生效。可以先扫描候选目录：

```sh
su -c 'sh /data/adb/modules/psb_mount/scan.sh'
```

输出是 `包名|0|empty|相对目录` 形式的候选行（默认 `enabled=0`）。**不要启用 `app_webview`**，那是系统 WebView 自己的数据目录，拦掉会破坏系统 WebView。

编辑 `/data/adb/psb_mount/config.conf`，确认后把对应行的 `0` 改为 `1`，例如：

```conf
# 包名|启用(0/1)|模式(empty|tmpfs)|相对目录列表(空格分隔)
com.example.app|1|empty|app_x5webview files/tbs
com.example.app|1|tmpfs|app_tbs
```

然后应用：

```sh
su -c 'sh /data/adb/modules/psb_mount/apply.sh'
```

`apply.sh` 会自动 force-stop 受影响的应用。之后重新启动应用。

### 配置规则

- 每行 4 段，`|` 分隔；`#` 开头和空行忽略；`enabled=0` 的行不生效，也不会创建目标；
- 包名必须形如 `com.example.app`，且目标目录必须位于已安装应用的数据目录 `/data/user/0/<包名>` 下；
- 模式只能是 `empty` 或 `tmpfs`；
- 相对目录不能是绝对路径，不能包含 `..`、`.` 段或空段；目标及父目录不能是符号链接；
- 应用数据目录不存在（或未安装）、不是目录、uid < 10000（系统应用）、目标逃出应用目录，都会被跳过并计入错误；
- 同一 `包名|目录` 重复配置只处理一次；
- WebUI 或 `add-preset` 会按包名合并为一行（目录用空格分隔，共用 `enabled` 和 `mode`）；在目标页切换应用开关/模式或移除某个目录时，也会把该应用的旧多行配置收敛为一行；
- 目标可以是目录或普通文件：文件目标在 `empty` 模式下挂载一个 0444 空文件；`tmpfs` 仅用于目录；
- `tmpfs` 挂载点在卸载后内容消失，适合不需要保留内容的 SDK 缓存目录；`empty` 更接近「空目录但可正常 stat/read」。

### 手动命令

```sh
su -c 'sh /data/adb/modules/psb_mount/apply.sh'           # 应用当前配置
su -c 'sh /data/adb/modules/psb_mount/apply.sh --dry-run' # 只打印计划，不改挂载/状态
su -c 'sh /data/adb/modules/psb_mount/restore.sh'         # 全部 umount 并清空状态（不卸载模块）
su -c 'sh /data/adb/modules/psb_mount/status.sh'          # 查看启用项、各命名空间挂载数、最近日志
su -c 'sh /data/adb/modules/psb_mount/doctor.sh'          # 检查命令、SELinux、命名空间、日志
su -c 'sh /data/adb/modules/psb_mount/verify.sh com.example.app'  # 检查运行中进程的 maps
```

模块管理器的「操作」按钮会运行 `action.sh`，显示状态摘要。`webui.sh` 是 WebUI 后端，一般不需要直接手动调用。

## 工作流程

- `post-fs-data.sh`：创建 `/data/adb/psb_mount/{state,logs,empty}`，确保配置存在，清理遗留临时目录/锁；
- `service.sh`：等待 `sys.boot_completed=1`（默认最多 180 秒）和 user 0 解密完成（`sys.user.0.ce_available=true` 或 `/data/user/0/com.android.settings` 存在，默认最多 300 秒），然后执行一次 `apply.sh`；
- `apply.sh`：
  1. 解析并校验配置，解析每个目标（应用目录、父目录、符号链接、uid、类型）；
  2. 为 `empty`/文件目标准备 root 所有的空源目录/空文件；
  3. 找到 `zygote/zygote64/usap32/usap64` 各自的 mount namespace（按 `mnt` ns inode 去重）；
  4. 对每个需要变更的 (pid, target) 执行 `nsenter -t PID -m -- mount ...`；模式变化时先 umount 旧挂载再挂新挂载；
  5. 对已禁用/移除的旧状态项 umount，并在条件满足时删除本模块创建的占位目录；
  6. 对发生变化的包执行 `am force-stop --user 0 <包名>`；
  7. 原子替换状态文件 `state/targets.tsv`；
- `restore.sh` / 卸载：按状态文件和当前启用配置中的全部目标，对每个命名空间 umount，删除本模块创建的空占位目录，force-stop 受影响包；成功后清空状态文件；
- 日志：`/data/adb/psb_mount/logs/apply.log`（超过 256K 自动轮转一份 `.1`）；错误会写入日志并以非 0 退出，但仍会保留已完成/可重试项的记录。

### 状态文件与占位目录

`state/targets.tsv` 每行：

```text
包名|相对目录|模式|类型(dir/file)|created(0/1)
```

`created=1` 表示目标原本不存在，是本模块创建的占位目录；只有这类目录才会在禁用/还原时尝试 `rmdir`，且只在目录为空时删除。原始就存在的目录/文件永远不会被删除或改写。

## 验证

完成 apply 后，先打开一次应用（让 WebView/SDK 初始化），再运行：

```sh
su -c 'sh /data/adb/modules/psb_mount/verify.sh com.example.app'
```

- 若输出「私有内核: 未命中」「系统 WebView: 命中」，说明 maps 中已经没有私有 WebView 内核库，出现了系统 WebView 库（退出码 0）；
- 若「私有内核: 仍命中」，先确认 `status.sh` 中该包各命名空间的 `mounted` 是否等于命名空间总数（退出码 1）；
- 若配置中没有该包的启用项、应用未运行或证据不足，会提示原因并返回退出码 2（WebUI 显示「验证未完成」）；`maps` 只能反映当前已加载的库，不是 APK 静态结论。

常用排查：

```sh
su -c 'sh /data/adb/modules/psb_mount/doctor.sh'
su -c 'cat /data/adb/psb_mount/logs/apply.log'
su -c 'cat /data/adb/psb_mount/state/targets.tsv'
```

## 卸载 / 回滚

- 在 Magisk/KernelSU/APatch 管理器中移除模块：`uninstall.sh` 会先执行 `restore.sh`，成功则删除 `/data/adb/psb_mount`；
- 若管理器没有执行 `uninstall.sh`，移除模块后重启即可（mount namespace 随进程重建，bind mount 自动消失）；应用原始数据从未被移动，无需恢复；
- 只希望临时停止拦截：把配置行改为 `0`（或删除启用行）后运行 `apply.sh`；或直接运行 `restore.sh`。

**不要同时启用 Force System WebView（FSW）模块对同一批目录进行处理**：两个模块都可能操作相同的应用目录/挂载点，先卸载或停用其中一个，并确认原数据已恢复。若 FSW 已经把原目录 mv 到备份，本模块无法代替它还原；请先用 FSW 的还原流程恢复原目录。

## 与 Force System WebView、LSPosed 的对比

| 维度 | 本模块 `psb_mount` | Force System WebView v3.09（第三方） |
| --- | --- | --- |
| 核心机制 | `nsenter` 进入应用所在 zygote/usap 命名空间，对目标目录 bind mount 空目录/tmpfs | 采用 mv 到备份并用占位物替换的路线（具体以该版本脚本为准） |
| 原始数据 | 一个字节都不动；umount 即恢复 | 可能移动原目录，依赖备份和其还原流程 |
| 应用看到的目标 | 正常空目录或空文件；可 stat，不可写 | 不同版本可能留下非目录占位或需要重启重建 |
| 全局设置 | 不改 `webview_provider`，不影响其他应用 | 面向单应用强制系统 WebView，具体实现随版本变化 |
| 配置粒度 | 按包名 + 相对目录 + 模式，逐项启用 | 以模块自己的配置/应用列表为准 |
| 适用场景 | 需要保留原数据、希望可逆地屏蔽私有 SDK 目录 | 希望直接替换应用使用的 WebView |

关于 LSPosed：纯 Java 的 Xposed 模块无法可靠地阻止 native 层加载私有 WebView 内核（`dlopen`/classloader 之外的原生库加载），要做只能在目标进程里做 native hook 或注入，复杂度和兼容性风险都更高。本模块选择文件系统挂载这一可逆、非注入的路线，不实现 Java Hook。

## 已知限制与风险

- 只在 user 0 的 `/data/user/0` 生效；工作资料、多用户、应用双开目录不处理；
- 目标必须位于已安装应用的私有数据目录；未安装包的目录可能在重启时被 Android 清理，`service.sh` 会跳过并记录 `应用数据目录不存在`；
- 目标目录的父目录若含符号链接、或目标是符号链接，会被跳过；
- 某些系统/厂商 ROM 的 SELinux 可能拒绝从 `nsenter` 执行 mount，或拒绝应用访问挂载后的 root 属主目录；日志会显示失败，但**不会**尝试关闭 SELinux；
- 某些应用在被拦截后会反复重建目录、崩溃、或仍从 APK 内解压加载私有内核；这类应用应改回 `enabled=0`；
- `am force-stop` 依赖 `am` 或 `cmd` 命令；失败时只是提示，需手动强行停止应用；
- `tmpfs` 模式在应用运行期间创建的缓存会在下次 umount 时消失，适合缓存但不适合需要持久数据的目录；
- `service.sh` 在开机后会等待 boot/user 解锁，期间可能在后台占用一个 shell 等待（最长约 8 分钟）；这是为了确保 user 0 数据已解密；
- WebUI 依赖 KernelSU WebUI bridge（`window.ksu.exec`）；其他管理器若不提供该桥，请使用 shell 命令；
- 已在本机 Android 15 / KernelSU 3.2.5 测试环境验证挂载与 WebUI；其他 ROM 上仍建议先小范围测试。

## 开发与测试

```powershell
# 运行主机侧逻辑测试（假命名空间/假挂载后端，不触碰真实设备）
sh private-sdk-blocker/tests/test_logic.sh

# 构建模块 zip（输出到 private-sdk-blocker/dist/）
pwsh -File private-sdk-blocker/tools/build.ps1
```

当前构建：

```text
dist/psb_mount-v0.3.1.zip
size   : 39855 bytes
sha256 : 0567e01c116dc412e23156fbdcc0eb857cf7b1b943399ba8eab116b2dbd5b62f
```

主机测试 `128 passed, 0 failed`（覆盖配置解析、重复项、无效包名/模式/路径、符号链接、系统 uid 跳过、挂载/卸载、幂等 apply、部分禁用、created 占位清理、模式切换、dry-run、文件目标、占位目录、无命名空间报错、restore，以及预设清单/一键添加、同包多目录聚合与编辑）。

### 文件结构

```text
private-sdk-blocker/
├── README.md
├── docs/webui.png            # WebUI 总览截图（测试机）
├── docs/webui-icons.png      # 应用选择器截图：图标 + 包名
├── docs/webui-presets.png    # 预设应用清单截图
├── module/
│   ├── module.prop
│   ├── customize.sh
│   ├── post-fs-data.sh
│   ├── service.sh
│   ├── lib.sh                 # 核心逻辑（POSIX sh / Android mksh）
│   ├── apply.sh / restore.sh
│   ├── status.sh / verify.sh / scan.sh / doctor.sh / action.sh / uninstall.sh
│   ├── webui.sh               # WebUI JSON 后端
│   ├── presets.conf           # 预设应用目录清单
│   ├── webroot/               # index.html / styles.css / app.js
│   ├── config.example.conf
│   └── META-INF/com/google/android/{update-binary,updater-script}
├── tests/test_logic.sh
├── tools/build.ps1
└── dist/psb_mount-v0.3.1.zip
```
