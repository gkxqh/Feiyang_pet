# 示例：飞扬娘本地聊天插件 v0.6.0（独立安装器 + 双模式）

这是通用插件安装器框架的**真实使用示例**：`feiyang_chat` 是一个自带独立桌面窗口、同时实现作者最新 `capabilities: ["chat"]` 对话服务契约的插件（协议 v1，`windows-x64`）。完整安装器由本目录清单 + 已构建载荷生成，发布在 [Mrwaaaang/Feiyang_pet 的 v0.6.0 Release](https://github.com/Mrwaaaang/Feiyang_pet/releases/tag/plugin-feiyang-chat-v0.6.0)。

## 为什么只提交清单与脚本

聊天插件的 `app\` 是约 30MB 的独立 Flutter 桌面应用 + VC++ 运行库，另有 PyInstaller onedir 打包的 `feiyang_chat_bridge.exe` + `_internal\`（约 19MB），属于独立发布的可执行载荷，不放进上游核心仓库。本目录保留生成安装器所需的**真实元数据、入口源码与示例脚本**；拿到构建好的载荷即可逐字节复现安装器。

## 文件

| 文件 | 说明 |
|---|---|
| `plugin.json` | 已发布聊天插件的真实协议 v1 清单：`id=feiyang_chat`、`version=0.6.0`、`capabilities=["chat"]`、`platforms.windows-x64.entry=feiyang_chat_bridge.exe`、动作 `open_chat`（`accepts:["*"]`，兼容当前 v0.1.0 宿主的动作入口） |
| `installer.json` | 安装器扩展元数据：`shortcut="app/feiyang_pet.exe"`、`shortcutName="飞扬娘本地聊天"`、`appGuid="C9F1B2E4-7A6D-4E3B-9F2C-5D8A1B3E6F70"`（从 0.5.4 安装器覆盖升级，仍只有一条卸载项） |
| `bridge.py` | 双模式入口源码（打包为 `feiyang_chat_bridge.exe`）：① **chat 服务模式**（无参数启动）：按上游 `docs/PLUGIN_PROTOCOL.md`「对话服务契约」常驻 stdin/stdout NDJSON——`ready {model,info}`、`delta {id,text}`、`chat_done {id,usage,cancelled?}`、`error`、`fatal` ↔ `chat {id,messages,params}`、`cancel {id}`；管理本机 `llama-server.exe`（只监听 127.0.0.1），`cancel` 立刻中断并回 `chat_done{cancelled:true}`，stdin EOF 清理子进程后退出。② **动作回退模式**（`--request <临时请求文件>`）：启动 `app\feiyang_pet.exe` 独立窗口并输出 `{"event":"result","status":"ok","summary":{"launched":true},"outputs":[]}` 后退出。 |
| `build_example.ps1` | 一键示例脚本：读取已构建载荷，把示例真实清单叠加到临时副本，再调用通用 `build_plugin_installer.ps1`；不修改原载荷目录，不提交约 30MB/19MB 的应用二进制 |
| `README.md` | 载荷布局、复现命令、产物大小/SHA-256、已验证的安装/升级/chat/cancel/停机/动作行为与边界 |

## 载荷布局（PayloadDir）

```text
<PayloadDir>/
├─ feiyang_chat_bridge.exe       # bridge.py 的 PyInstaller onedir 入口（x64，console）
├─ _internal\                    # PyInstaller onedir 运行时（必须与入口同目录）
├─ app\                          # 独立 Flutter 3.50.3 Windows x64 Release
│  ├─ feiyang_pet.exe
│  ├─ flutter_windows.dll
│  ├─ data\…（app.so / flutter_assets / icudtl.dat 等）
│  ├─ LICENSE.txt / THIRD-PARTY.md / licenses\OFL.txt
│  └─ version.json
└─ README.md                     # 插件使用者说明
```

`plugin.json` / `installer.json` 由本示例提供，打包时脚本会把它们覆盖到临时副本。桥接程序的 onedir 模式避免 onefile 在部分机器 `%TEMP%` 解压失败；入口内的 `_base_dir()` 使用 exe 同目录，因此 `app\` 和共享 `%APPDATA%\feiyang\Feiyang Pet\dlc\chat-*` 都能正确定位。

## 复现安装器

```powershell
# 在仓库根目录；Iscc 在 PATH 或设置 INNO_SETUP_DIR，也可 -Iscc 指定
powershell -ExecutionPolicy Bypass -File tool\plugin_installer\examples\feiyang_chat\build_example.ps1 `
  -PayloadDir <已构建的 feiyang_chat v0.6.0 载荷目录> `
  -OutputDir dist
```

等价于通用框架命令：

```powershell
powershell -ExecutionPolicy Bypass -File tool\plugin_installer\build_plugin_installer.ps1 `
  -PluginDir <叠加了本目录两个清单的 feiyang_chat 目录> `
  -OutputDir dist `
  -OutputBaseFilename FeiyangPet-Plugin-feiyang_chat-Setup-0.6.0
```

预期输出：`dist\FeiyangPet-Plugin-feiyang_chat-Setup-0.6.0.exe`

| 项 | 值 |
|---|---|
| 插件 id | `feiyang_chat` |
| 显示名 | `飞扬娘本地聊天` |
| 版本 | `0.6.0` |
| 能力 | `capabilities: ["chat"]`（作者最新对话服务契约）+ 动作回退 `open_chat` |
| 入口 | `feiyang_chat_bridge.exe`（无参数=对话服务；`--request`=独立窗口动作） |
| AppId | `{C9F1B2E4-7A6D-4E3B-9F2C-5D8A1B3E6F70}`（由 `installer.json` 的 `appGuid` 保持旧安装器兼容） |
| 架构 | `windows-x64` → `ArchitecturesAllowed=x64compatible` |
| 安装目录 | `%APPDATA%\feiyang\Feiyang Pet\plugins\feiyang_chat\` |
| 快捷方式 | 开始菜单「飞扬娘本地聊天」+ 卸载项；可选桌面快捷方式；完成页启动项 |
| 实际产物 | 18,686,860 bytes，SHA-256 `ae7a34f8e6f4d372703af72672fee2e1f70f6014ac4b7e60c57d494752fe16a9`（同一载荷与工具链下可复现） |

## 已验证的行为

- 真实静默安装到 `%APPDATA%\feiyang\Feiyang Pet\plugins\feiyang_chat`：退出码 0；`plugin.json` / `installer.json` / `feiyang_chat_bridge.exe` / `_internal\` / `app\feiyang_pet.exe` / `_plugin_icon.ico` 等落盘；注册卸载项 `飞扬娘本地聊天 0.6.0` 与开始菜单快捷方式；
- 从 0.5.4 安装器（同 AppId）覆盖升级：仅保留一条卸载项，显示名/版本更新为 `飞扬娘本地聊天 0.6.0`；
- 静默卸载退出码 0：插件目录、快捷方式、卸载项全部清除；卸载后重装成功；
- **chat 服务模式**（已安装插件、真实 `llama-server` + Vulkan、Gemma 3 1B）：约 3.2s 后 `ready`（`Vulkan · NVIDIA GeForce RTX 5080 Laptop GPU`）；短问答 0.57–0.81s 收到 delta 并拼成回复 + `chat_done` + `usage`；长回答中途 `cancel` 在 0.84s 内收到 `chat_done{cancelled:true}`；随后下一轮 0.03–0.08s 正常完成；关闭 stdin 后 0.14s 退出码 0，无新增残留 `llama-server`；
- **动作回退模式**：从已安装目录运行 `feiyang_chat_bridge.exe --request <临时请求文件>`：退出码 0，输出合法 `{"event":"result","status":"ok","summary":{"launched":true},"outputs":[]}`，成功启动独立响应正常的 `Feiyang Chat` 窗口；
- 最新上游 `lib/plugins/plugin_spec.dart` 解析 v0.6.0 清单为 `PluginStatus.ok`（windows-x64、entry `feiyang_chat_bridge.exe`）。

## 架构对照与边界

- **作者协议（最新 main，`bc45bf4`）**：`capabilities: ["chat"]` 规定宿主统一对话界面、常驻 stdio NDJSON 服务、完整历史每轮下发、`cancel`、标准生命周期、`error`/`fatal`；另有 `events`/`skin` 与无输入动作，设计上更先进、更通用、更利于宿主集成。但 `docs/ROADMAP.md` 与协议文档明确标注：宿主对 `capabilities` 的解析、对话界面、长驻服务管理**尚未实现**，当前 v0.1.0 只消费动作插件且动作仍会弹文件选择框。
- **本插件选择双模式**：现在（当前宿主）走 `--request` 启动独立窗口，保持全部可用体验；未来宿主实现 `chat` 后同一 `feiyang_chat_bridge.exe` 无参数启动即为合规对话后端，无需再改插件。模型仍由插件自己的独立窗口从自建更新服务器下载到共享 DLC 目录（宿主不下载模型，符合协议「模型/运行时不由宿主下载」）；也支持用户自备 `models\` + `runtime\` 布局。
- 仅 `windows-x64` 载荷；服务模式模型在启动时按默认（Gemma 3 1B）或 `FEIYANG_CHAT_MODEL` 选择，未做单次请求热切换模型；`params` 支持 `max_tokens`/`maxTokens` 与 `temperature`。
- 该示例只包含安装器生成与聊天桥接所需源码/清单/说明，不包含聊天应用/模型/推理运行时；插件独立发布，不属于核心应用功能。
