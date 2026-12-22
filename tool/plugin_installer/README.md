# 飞扬娘通用插件安装器框架

给飞扬娘本地插件（`docs/PLUGIN_PROTOCOL.md` v1）生成**独立 Windows 安装程序**的通用框架。输入任意符合协议的插件目录，输出一个向导式安装器：自动识别插件 id/名称/版本/作者/平台，把插件装到宿主扫描的用户插件目录，并按需创建开始菜单/桌面快捷方式；每个插件有稳定的 AppId，升级安装识别同一插件、不同插件互不覆盖。

## 文件

```text
tool/plugin_installer/
├─ build_plugin_installer.ps1                  # 通用生成脚本（入口）
├─ templates/feiyang_plugin_installer.iss.template  # Inno Setup 6 通用模板
├─ assets/
│  ├─ ChineseSimplified.isl                    # 简体中文向导
│  └─ default_plugin.ico                       # 默认安装器/卸载图标（可用 -Icon 覆盖）
├─ examples/feiyang_chat/                      # 真实示例：飞扬娘本地聊天插件（清单、bridge.py、一键脚本）
└─ README.md
```

## 环境要求

- Windows 10/11、Windows PowerShell 5+ 或 PowerShell 7
- [Inno Setup 6](https://jrsoftware.org/isinfo.php) 的 `ISCC.exe`：加入 PATH、设置 `INNO_SETUP_DIR`、传入 `-Iscc`，或装到默认 Program Files 目录
- 插件包已构建好：一个目录，里面直接是 `plugin.json` 和对应载荷（与插件 Release zip 解压后顶层 `feiyang_chat\` 的内容一致）

## 快速使用

```powershell
powershell -ExecutionPolicy Bypass -File build_plugin_installer.ps1 `
  -PluginDir path\to\your-plugin-dir `
  -OutputDir dist
```

输出：

```text
<OutputDir>\FeiyangPet-Plugin-<id>-Setup-<version>.exe
```

可用参数：

| 参数 | 说明 |
|---|---|
| `-PluginDir`（必填） | 含 `plugin.json` 的插件目录；脚本直接以该目录全部文件为载荷 |
| `-OutputDir` | 安装器输出目录；默认当前目录下 `dist` |
| `-OutputBaseFilename` | 覆盖默认文件名 `FeiyangPet-Plugin-<id>-Setup-<version>`（示例：`FeiyangPet-Plugin-feiyang_chat-Setup-0.6.0`） |
| `-Iscc` | 指定 `ISCC.exe` 路径 |
| `-Icon` | 指定安装器/卸载图标（`.ico`）；默认 `assets/default_plugin.ico` |
| `-License` | 指定许可协议文本；默认自动查找插件目录的 `LICENSE` / `LICENSE.txt` / `LICENSE.md` / `app\LICENSE.txt` / `app\LICENSE`，找不到则不显示许可页 |
| `-KeepGenerated` | 把生成的 `.iss` 也保留到输出目录便于检查 |

脚本最后输出一个对象：`PluginId / Version / Exe / Size / Sha256 / AppId / HasShortcut / Platforms`。

## 安装器如何读取插件

### 来自 `plugin.json`（上游协议 v1 字段）

| 字段 | 用途 |
|---|---|
| `protocolVersion` | 必须为 `1`，否则拒绝生成 |
| `id` | 校验 `^[a-z][a-z0-9_]{1,63}$`；决定安装目录 `%APPDATA%\feiyang\Feiyang Pet\plugins\<id>\` 与默认 AppId |
| `name` | 安装器显示名 / 卸载显示名 `<name> <version>` |
| `version` | `AppVersion` 与输出文件名中的版本；`VersionInfoVersion` 取数字部分补成 4 段（无数字则 `0.0.0.0`） |
| `author` | 发布者；缺省 `Unknown` |
| `homepage` | 发布者/帮助 URL；缺省项目主页 |
| `capabilities` | 可选字符串数组；识别 `chat`、`events`（进程能力）与 `skin`、`toolbox`（内容能力），未知能力静默忽略；类型非法拒绝生成（与协议一致） |
| `actions` | 可选动作数组；非空时按进程型插件处理。动作 `accepts` 省略/空（无输入动作）不影响安装，安装器只装文件，不执行动作 |
| `platforms` | 只识别 `windows-x64`、`windows-arm64`；声明了 `actions`（非空）或进程能力 `chat`/`events` 时至少一个，并校验每个已声明 Windows 平台的 `entry` 是插件目录内真实存在的相对文件。**纯内容包**（只声明内容能力 `skin`/`toolbox` 且无动作/进程能力）可省略 `platforms`/入口 |

架构映射：

- 仅 `windows-x64` → `ArchitecturesAllowed=x64compatible` / `ArchitecturesInstallIn64BitMode=x64compatible`
- 仅 `windows-arm64` → 两者均为 `arm64`
- 两者都有 → 两者均允许 `x64compatible arm64`（同一份插件包内含多架构目录时使用）
- 纯内容包（无入口，如 `skin`/`toolbox`）→ 两者均允许 `x64compatible arm64`（内容与架构无关，x64/ARM64 Windows 均可安装）

### 作者新协议的全部插件类型

| 插件类型 | 清单要点 | 安装器行为 |
|---|---|---|
| 动作型（文件工具，如去水印） | `actions` 非空、有 `platforms.<win>.entry` | 按 `platforms` 限制架构；通常不建程序快捷方式（由宿主调用） |
| 无输入动作/命令按钮 | `actions[].accepts` 省略或空数组 | 与动作型相同；安装器不关心 `accepts`，只安装文件（宿主侧按钮由宿主实现） |
| 对话型 `chat` | `capabilities:["chat"]` + `platforms.<win>.entry`（可选再带 `actions`） | 按进程型安装；有独立入口才可选建快捷方式（通过 `installer.json`） |
| 事件型 `events` | `capabilities:["events"]` + `platforms.<win>.entry` | 同上，常驻进程由宿主拉起，安装器不创建快捷方式 |
| 内容型皮肤包 `skin` | `capabilities:["skin"]`，只需 `plugin.json` + `skin` 素材；可无 `platforms`/`entry`/`actions` | 纯内容安装，不校验入口、不限制到单一架构、不创建程序快捷方式；仍自动发现许可页、注册卸载项 |
| 内容型工具目录 `toolbox`（协议扩展见 #8） | `capabilities:["toolbox"]` + 目录 JSON（如 `toolbox.json`）；无 `platforms`/`entry`/`actions` | 同上（纯内容安装）；示例：`图吧工具箱目录` 64 条工具纯数据插件，已用本框架生成安装器并发布在个人仓库 Release |
| 混合型 | 同时 `capabilities:["chat","events","skin"]` 与/或 `actions` | 只要任一进程能力或动作非空就按进程型校验 `platforms`；皮肤素材一并装入 |

> 纯内容包（`skin`/`toolbox`）如果错误地声明了 `actions` 或进程能力 `chat`/`events`，仍会要求 Windows 平台与真实入口；未知能力字符串不会把内容包升级成进程插件。

### 可选 `installer.json`（安装器扩展元数据，宿主不读取）

放在插件根目录（与 `plugin.json` 同级）；纯文件动作插件**不需要**这个文件，安装器只会安装插件文件并在 Windows「设置 → 应用」里注册卸载项。

```json
{
  "shortcut": "app/feiyang_pet.exe",
  "shortcutName": "飞扬娘本地聊天",
  "appGuid": "C9F1B2E4-7A6D-4E3B-9F2C-5D8A1B3E6F70"
}
```

| 键 | 必填 | 说明 |
|---|---|---|
| `shortcut` | 否 | 插件目录内可独立启动的入口（相对路径，禁止绝对路径/`..`，必须存在）。存在时安装器创建开始菜单组（程序 + 卸载）与可选桌面快捷方式，并在完成页提供「启动」勾选 |
| `shortcutName` | 否 | 快捷方式显示名；默认 `plugin.json.name` |
| `appGuid` | 否 | 固定 AppId（标准 GUID）。仅用于迁移**旧的非框架安装器**已发布的插件，避免升级出现两条卸载项；新插件不要填，使用框架确定性 GUID |

也兼容把上述字段放在 `plugin.json` 的 `"installer": {...}` 扩展对象里（协议 v1 宿主会忽略未知字段）；`installer.json` 优先。

### 默认行为

- 安装目录固定为 `{userappdata}\feiyang\Feiyang Pet\plugins\<id>`（禁用目录选择页；这正是宿主扫描的 `%APPDATA%\feiyang\Feiyang Pet\plugins\`）
- 只允许当前用户安装（`PrivilegesRequired=lowest`），不弹 UAC，不写 HKLM/系统 PATH
- AppId：默认由 `SHA-1("feiyang-pet-plugin:" + id)` 生成 RFC 4122 v5 风格确定性 GUID；同一插件跨版本保持同一 AppId，不同插件独立
- 额外写入 `<安装目录>\_plugin_icon.ico` 作为卸载图标；不修改 `plugin.json`
- 卸载：Inno 安装日志精确移除安装的文件；不删除 `%APPDATA%\feiyang` 下其他共享数据（模型、配置等），需要清理由插件自身文档说明
- 安装器不解压/不执行插件动作；只安装文件与快捷方式。安装完成后由用户从开始菜单/桌面快捷方式或宿主插件管理页启动
- 不修改宿主本体，不要求宿主已安装（目录会自动创建，宿主之后能扫描到）

## 不同插件的示例

### 1. 只有文件动作的 worker 插件（如 PDF 去水印）

插件目录：

```text
csmark_remover/
├─ plugin.json
├─ csmark_remover/…（worker 与 _internal）
└─ LICENSE
```

直接 `build_plugin_installer.ps1 -PluginDir plugins\csmark_remover -OutputDir dist`，不需要 `installer.json`：

- 安装到 `%APPDATA%\feiyang\Feiyang Pet\plugins\csmark_remover\`
- 不创建程序快捷方式（该插件由宿主的中转站/插件页在文件选中时调用）
- 卸载请到 Windows「设置 → 应用」找到「PDF 去扫描水印 <version>」；或在插件管理里停用后删除目录
- 显示许可页（如插件根有 `LICENSE`）

### 2. 自带独立界面的插件（如飞扬娘本地聊天）

插件根放 `installer.json`。本仓库的 `examples/feiyang_chat/` 就是一个**真实完整示例**：

- `examples/feiyang_chat/plugin.json`：已发布聊天插件的真实协议 v1 清单（id `feiyang_chat`、version `0.6.0`、`capabilities:["chat"]` + 动作回退 `open_chat`、windows-x64）；
- `examples/feiyang_chat/installer.json`：快捷方式与旧安装器 AppId 兼容；
- `examples/feiyang_chat/bridge.py`：双模式入口源码（无参数=作者 `chat` 协议常驻 NDJSON 服务；`--request`=启动独立聊天窗口并回报 result）；
- `examples/feiyang_chat/build_example.ps1`：读取已构建的聊天插件载荷（`feiyang_chat_bridge.exe` + `_internal\` + `app\`），叠加示例清单并调用本框架生成安装器；
- `examples/feiyang_chat/README.md`：载荷布局、复现命令、产物 SHA-256 与已验证的安装/升级/卸载记录。

安装器所需的扩展元数据格式：

```json
{ "shortcut": "app/feiyang_pet.exe", "shortcutName": "飞扬娘本地聊天", "appGuid": "C9F1B2E4-7A6D-4E3B-9F2C-5D8A1B3E6F70" }
```

```powershell
powershell -ExecutionPolicy Bypass -File build_plugin_installer.ps1 `
  -PluginDir path\to\your-plugin-dir `
  -OutputDir dist `
  -KeepGenerated
```

输出安装器额外提供开始菜单/桌面快捷方式与完成页启动选项，用户无需经过宿主协议 v1 的文件选择框。聊天插件的旧安装器使用 AppId `C9F1B2E4-7A6D-4E3B-9F2C-5D8A1B3E6F70`，因此其 `installer.json` 显式写了 `appGuid` 以支持从旧安装器无缝升级（同一卸载项被替换）。

用真实聊天插件载荷复现示例安装器：

```powershell
powershell -ExecutionPolicy Bypass -File examples\feiyang_chat\build_example.ps1 `
  -PayloadDir <已构建的 feiyang_chat 载荷目录> `
  -OutputDir dist
```

该真实示例生成的安装器为 `FeiyangPet-Plugin-feiyang_chat-Setup-0.6.0.exe`（x64、开始菜单/桌面快捷方式可选、许可页、安装到 `%APPDATA%\feiyang\Feiyang Pet\plugins\feiyang_chat\`）；实际产物与验证记录见 `examples/feiyang_chat/README.md`。

## 发布流程建议

1. 构建并单测插件载荷（如 `plugins/<id>/build_plugin.ps1`）。
2. 把发布载荷放进一个临时插件目录（`plugin.json` + 载荷 + 可选 `installer.json` / `LICENSE`）。
3. 用本框架生成安装器。
4. 在干净测试目录（或真实 `%APPDATA%` 后卸载）做一次静默安装 → 检查文件/快捷方式/卸载项 → 启动验证 → 静默卸载。
5. 把 `FeiyangPet-Plugin-<id>-Setup-<version>.exe` 作为 Release 主附件发布，并附上 SHA-256；模型/大文件仍按需下载，不打进安装器。

静默安装/卸载示例：

```powershell
.\FeiyangPet-Plugin-feiyang_chat-Setup-0.6.0.exe /VERYSILENT /SUPPRESSMSGBOXES /NORESTART
"$env:APPDATA\feiyang\Feiyang Pet\plugins\feiyang_chat\unins000.exe" /VERYSILENT /SUPPRESSMSGBOXES /NORESTART
```

## 边界与注意事项

- 框架只生成安装包，**不做代码签名**；正式分发建议对安装器做 Authenticode 签名。
- 不校验插件来源/签名：只应打包你信任的插件目录；`plugin.json` 的字符串不得包含双引号/换行（脚本会拒绝），`entry`/`shortcut`/`appGuid` 都会校验。
- `OutputDir` 下的 `.iss` 仅 `-KeepGenerated` 时保留；脚本运行临时文件在 `%TEMP%\fy-plugin-installer-*`。
- Inno Setup 6.7.4 已验证 x64、arm64 单架构与 x64+arm64 双架构的指令语法；ARM64 安装器本体仍为 x86/x64 Inno 引导（Windows 11 ARM64 可运行），实际插件载荷需与 `platforms` 声明一致。
- 插件运行时自己下载的数据（模型、缓存）不属于安装器文件，卸载默认保留，需插件文档说明清理方式。
- 该框架位于工具侧，不改变上游插件协议 v1；宿主无需任何修改。
