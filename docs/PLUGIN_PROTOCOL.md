# 飞扬娘本地插件协议(v1)

本文是插件协议的规格书,面向插件作者。宿主实现见 `lib/plugins/`,首个参考实现是
`plugins/csmark_remover/`(PDF 去扫描水印)。新手上路、最小示例与打包/联调步骤见
[插件开发指南](PLUGIN_DEV_GUIDE.md)。

## 设计原则

- **进程外运行**:宿主不加载插件代码(DLL/Dart/JS 都不支持)。动作型与常驻服务型(进程能力)
  插件是独立可执行程序,崩溃或卡死不影响桌宠本体;内容型插件(`skin`)只是插件目录里的图片文件。
- **零网络依赖**:插件安装是纯本地动作(解压到目录),宿主不提供在线下载、签名校验或
  自动更新;插件自身是否联网由作者自负,宿主不代为声明。
- **向前兼容**:宿主忽略不认识的清单字段与事件类型;`protocolVersion` 不匹配时插件
  目录整体标为「清单无效」,不会半加载。
- **最小接口**:一个清单文件 + 最小契约,没有别的。按「动作」与 `capabilities` 分三类:
  - **动作型**(默认):`--request` 一次性运行,做文件批处理;UI 接缝是清单的 `actions`
    (接什么文件、按钮叫什么)与启停开关。
  - **常驻服务型**(`capabilities` 含 `chat` / `events`):常驻进程,stdin/stdout 双向 NDJSON
    提供服务(对话后端或事件钩子);`chat` 已接入宿主统一对话界面,`events` 事件通道待实现。
  - **内容型**(`capabilities` 含 `skin`):只有清单与素材文件,无进程。
  各能力的宿主实现状态见「宿主侧实现索引」的状态表。

## 目录与发现

```
%APPDATA%\feiyang\Feiyang Pet\plugins\     ← 用户插件根(正式)
<仓库>\build\plugins\                      ← 仅 debug 构建附加扫描(开发调试用)
```

- 每个插件占一个子目录,目录内**必须**有 `plugin.json`;没有 `plugin.json` 的目录会在插件管理页
  显示为「清单无效(缺少 plugin.json)」并给出原因。
- 同一插件 id 出现在多个根时,用户数据目录优先;同根重复 id 先到先得,不报错。
- 插件无独立的卸载器:删掉子目录、或在插件管理页停用即可;安装版卸载在删除用户数据模式
  (默认)下随 `%APPDATA%\feiyang` 一起清理(交互卸载可选择保留数据)。

## 清单 plugin.json

```json
{
  "protocolVersion": 1,
  "id": "csmark_remover",
  "name": "PDF 去扫描水印",
  "version": "0.1.0",
  "description": "一句话用途说明",
  "author": "作者或组织",
  "license": "MIT / AGPL-3.0",
  "homepage": "https://…",
  "platforms": {
    "windows-x64": { "entry": "csmark_remover/csmark_remover.exe", "entryArgs": [] }
  },
  "actions": [
    { "id": "clean_pdf_watermark", "title": "PDF 去扫描水印",
      "accepts": ["*.pdf", "directory"] }
  ]
}
```

| 字段 | 必填 | 说明 |
|---|---|---|
| `protocolVersion` | ✅ | 必须是 `1`;其它值整个插件不可用 |
| `id` | ✅ | `^[a-z][a-z0-9_]{1,63}$`,全仓库唯一(重复时按扫描顺序先到先得) |
| `name` | ✅ | 界面显示名 |
| `version` | ✅ | 任意非空字符串,建议 semver |
| `description` / `author` / `license` / `homepage` | — | 展示用 |
| `capabilities` | — | 能力数组,见「能力声明 capabilities」;缺省为纯动作插件。宿主已解析该字段(未知能力静默忽略) |
| `platforms` | 进程型 ✅ / 纯内容型 — | 键为 `<os>-<arch>`:`windows-x64`、`windows-arm64`、`linux-x64`…宿主按自身平台取用。声明了进程能力(`chat`/`events`)或 `actions` 非空时必填;只声明内容能力(`skin`)且无 `actions` 时可省略 |
| `platforms.<k>.entry` | 进程型 ✅ | 插件目录内的**相对路径**(推荐正斜杠;反斜杠会被规范化接受);绝对路径、盘符、`..` 一律拒绝 |
| `platforms.<k>.entryArgs` | — | 传给入口的固定参数(字符串数组) |
| `actions` | — | 动作数组;为空则插件只在管理页展示,不出现在文件操作入口 |
| `actions[].id` | ✅ | 同 `id` 规则(当前未校验动作 id 重复) |
| `actions[].title` | ✅ | 按钮文案 |
| `actions[].accepts` | — | 接受的条目,规则不区分大小写、首尾空白忽略、空规则忽略:`*`(任意文件,不匹配文件夹)、`directory`(磁盘上存在的文件夹)、`*.pdf`(按文件名匹配扩展名)、精确文件名(按文件名匹配);**省略或空数组 = 无输入动作(命令)**,见「运行契约:动作」 |
| `skin` | — | `capabilities` 含 `skin` 时的立绘映射,见「皮肤能力」 |

宿主加载失败的降级:缺 `plugin.json` / JSON 损坏 / 字段非法 → **清单无效**(展示原因);缺少或
非法的 `platforms` → **清单无效**;清单合法但未声明当前平台键(如 `windows-x64`) →
**不支持的平台**;声明了当前平台但 `entry` 文件不存在 → **清单无效**。这几种状态都不影响宿主运行。
(纯内容插件省略 `platforms` 的规则已实现:只声明 `skin` 等已认识的内容能力且无 `actions` 时可省略。)

## 能力声明 capabilities

`plugin.json` 的可选字段 `capabilities` 是一个字符串数组,声明「动作」之外的插件能力。
缺省或空数组即普通动作插件,与现有插件完全兼容。能力分两类:

- **进程能力**(`chat`、`events`):宿主会启动一个常驻服务进程,需要 `platforms.<os-arch>.entry`。
- **内容能力**(`skin`):纯数据文件,不需要可执行入口,`platforms`/`entry` 可省略。

| 能力值 | 类别 | 含义 | 宿主接入 |
|---|---|---|---|
| `chat` | 进程服务 | 对话后端:接收消息并流式返回回复 | 已实现:宿主检测到**已启用且可加载**的 `chat` 插件时,才在面板侧栏动态显示「对话」Tab(内置 Tab 固定不变,用稳定字符串 id);首次打开该 Tab 或用户点重试时才拉起常驻服务(懒启动),停用/卸载插件即隐藏并停机;见「对话服务契约」 |
| `events` | 进程服务 | 事件钩子:接收宿主生命周期事件,可让桌宠冒气泡等 | 待宿主实现(见「事件服务契约」) |
| `skin` | 内容包 | 皮肤/立绘包:提供 10 个姿态的立绘文件替换内置皮肤 | 待宿主实现(见「皮肤能力」) |

- 未知的能力字符串宿主要**静默忽略**(向前兼容),插件仍按动作插件规则加载。
- `capabilities` 必须是字符串数组;类型不对(非数组、元素非字符串)视为清单无效。
- **`platforms` 必填规则**:声明了任一进程能力(`chat`/`events`)或 `actions` 非空时必须提供
  `platforms` 且当前平台的 `entry` 文件必须存在;只声明内容能力(`skin`)且没有 `actions` 时
  可以省略 `platforms` 与入口。
- 声明进程能力的插件,其 `entry` 是**常驻服务入口**(见各自契约,不带 `--request`);
  仍可同时声明 `actions`,按动作插件规则照常运行。
- 能力可以组合;同一入口同时声明 `chat` 与 `events` 时,宿主只启动一个进程并复用同一 stdin/stdout
  通道。宿主只按自己认识的能力值行事。
- **暂不规划**:台词包(`lines`)。内置台词是宿主代码常量并带时段/久坐关键词过滤,自定义台词包
  需要宿主先重构台词数据源且覆盖语义复杂,仅在此登记,不定义契约。

> 宿主已实现动作型插件(含无输入动作)、`capabilities` 解析与纯内容包校验放宽、`chat` 常驻服务管理与
> 动态「对话」Tab;`events` 服务管理与 `skin` 渲染仍待实现(状态见「宿主侧实现索引」)。
>
> 插件能力的界面入口由宿主统一注册/渲染:宿主只按自己认识的**能力值**决定是否增加对应入口
> (如 `chat` →「对话」Tab),入口仅在存在已启用且可加载的对应插件时出现,不把任何能力做成
> 常驻内置界面;插件不通过清单直接注入任意 UI。

对话类插件的最小清单:

```json
{
  "protocolVersion": 1,
  "id": "llama_chat",
  "name": "本地对话 (llama.cpp)",
  "version": "0.1.0",
  "description": "用 llama.cpp 本地模型聊天",
  "capabilities": ["chat"],
  "platforms": {
    "windows-x64": { "entry": "llama_chat/llama_chat.exe", "entryArgs": [] }
  }
}
```

## 运行契约:动作(actions)

宿主这样启动一次动作:

```
<插件目录>/<entry> [entryArgs…] --request <临时请求文件>
```

请求文件(JSON,UTF-8,运行结束由宿主删除):

```json
{
  "protocol": 1,
  "plugin": "csmark_remover",
  "action": "clean_pdf_watermark",
  "params": {
    "inputs": ["C:\\path\\a.pdf", "C:\\path\\folder"],
    "outputDir": null
  }
}
```

- 文件列表走请求文件而非命令行参数,规避 Windows 命令行长度限制。
- `outputDir` 目前恒为 null;动作约定输出路径(如输入文件旁的 `cleaned/`),
  并通过 `result.outputs` 告知宿主。
- `params` 设计上允许动作自定义的额外键(`PluginRunner` / `buildPluginRequest` 支持 `extraParams`
  透传),但当前宿主尚无从清单或界面产生额外键的机制,实际只写入 `inputs` 与 `outputDir`。

### 无输入动作(命令)

`actions[].accepts` **省略或为空数组**时,该动作是**无输入的命令**:宿主只在「插件管理」卡片上
显示按钮,点击后不弹文件选择器,直接以 `params.inputs: []` 启动;它不会出现在 Drop Hub 的
文件匹配里。适合「一键执行」类工具(清理缓存、打开日志目录等)。其余契约(请求文件、NDJSON
事件、超时)与普通动作完全相同。

> 宿主已实现无输入动作:「插件管理」页点击 `accepts` 为空的动作不再弹文件选择器,直接以
> `params.inputs: []` 运行;Drop Hub 仍只匹配有输入规则的动作。

### stdout 事件(NDJSON,每行一个 JSON,UTF-8,写后立即 flush)

```jsonl
{"event":"progress","current":0,"total":3,"message":"准备处理 3 个 PDF…"}
{"event":"progress","current":1,"total":3,"file":"a.pdf","status":"ok","output":"…","message":"…"}
{"event":"result","status":"ok","summary":{"success":2,"skipped":1,"errors":0},"outputs":["C:\\path\\cleaned"]}
```

| 事件 | 字段 | 说明 |
|---|---|---|
| `progress` | `current`/`total`/`message`,可选 `file`/`status`/`output` | 可发任意多次;宿主展示为进度条/文本 |
| `result` | `status`(`ok`/`partial`/`error`)、`summary`(对象)、`outputs`(字符串数组),可选 `message` | 一次运行至多一条,作为收尾;`outputs` 通常是输出目录,宿主提供「打开」按钮 |

约定:

- **编码**:stdout 与 stderr 都必须是 UTF-8。注意 Python 等运行时在管道下默认按系统
  locale(中文 Windows 为 GBK)编码,需在进程启动时显式重配置
  (参考 `csmark_worker.py` 的 `stream.reconfigure(encoding="utf-8")`)。
- **超时**:宿主对单次运行为 10 分钟兜底超时(`PluginService.runTimeout`),到时等同
  取消——直接 kill 进程并在界面提示「已自动中断」。长批处理应尽量按文件粒度发
  `progress`,让用户看到进展;协议 v1 暂不支持插件声明自定义时长。
- **退出码**:0 表示无错误;非 0 表示有失败项。宿主在「没有 `result` 事件且非 0 退出」时,
  把 stderr 内容作为错误展示(stderr 为空时显示「插件异常退出(code=…)」)。
- **stderr**:自由文本,只在异常路径使用;不要用它输出进度。
- **未知事件、非 JSON 行**:宿主静默忽略——插件可以打印自己的日志,但别指望宿主展示。
- **单飞行**:同一插件同一时刻最多有一个动作在运行;正在运行时再次触发会被忽略(不排队)。
- **取消**:宿主直接 kill 进程(不会有优雅关闭消息);长时间动作应尽量按文件粒度发
  `progress`,让取消及时生效。取消或超时只 kill 入口进程本身,不会清理它自行启动的子进程;
  动作插件若需要拉起子进程,请自行做好生命周期收尾(或改用常驻服务契约的停机约定)。

## 对话服务契约(capabilities 含 `chat`)

对话类插件是一个**常驻进程**:宿主启动它之后保持运行,通过 **stdin/stdout 双向 NDJSON** 通信
——宿主发请求,插件流式回事件。它不套用动作契约的 `--request` 请求文件、10 分钟总超时与
「每插件单飞行」规则(单飞行定义见「运行契约:动作(actions)」,服务生命周期见下面「生命周期」)。

### 启动与就绪

- 宿主执行 `<插件目录>/<entry> [entryArgs…]`,**不带 `--request`**;工作目录为插件目录。
- stdin 与 stdout 都是 UTF-8、每行一个 JSON、写后立即 flush。stdout 只放协议事件;
  诊断日志写到 stderr(宿主只保存用于报错兜底)。插件读取 stdin 前同样需把 stdin 设为 UTF-8
  (Python 等运行时在管道下默认按系统 locale 解码,需 `sys.stdin.reconfigure(encoding="utf-8")`)。
- 插件完成初始化(模型加载、子进程探测等)后发一条 `ready`;在此之前宿主显示「正在启动」。
  本地模型首次加载可能达分钟级,宿主不设总加载超时(用户随时可取消/停用)。
- 就绪后可以多次收到 `chat` 请求;插件应能持续工作,直到 stdin 关闭。

### 事件总表

方向「插件 → 宿主」(stdout):

| event | 字段 | 说明 |
|---|---|---|
| `ready` | 可选 `model`(字符串)、`info`(对象) | 服务就绪,可开始对话;模型热重载后可再发一次 |
| `delta` | `id`、`text` | 助手回复的流式**增量**文本(宿主按序追加) |
| `chat_done` | `id`、可选 `cancelled`(bool,默认 false)、可选 `usage`(如 `{"promptTokens":12,"completionTokens":34}`) | 一轮的**终结事件**:正常结束或被取消 |
| `error` | `id`(可选)、`message` | 本轮失败(带 `id`);不带 `id` 表示服务级错误。宿主展示 `message` |
| `fatal` | `message` | 服务无法工作(缺模型/缺运行时/初始化失败);宿主展示后停止进程,等用户处理后重试 |

方向「宿主 → 插件」(stdin):

| event | 字段 | 说明 |
|---|---|---|
| `chat` | `id`、`messages`(数组)、可选 `params`(对象) | 请求一轮回答;`messages` 是包含系统提示词在内的**完整历史**:`[{"role":"system"\|"user"\|"assistant","content":"..."}]`,宿主每轮全量发送,插件无需保存对话状态;`params` 由宿主透传,插件自释 |
| `cancel` | `id` | 请求中止该 `id` 这一轮生成;插件应尽快停止解码并回 `chat_done {cancelled:true}` |

约定:

- **每个 `chat` 的 `id` 由宿主生成、唯一**;插件必须在同一 `id` 上先发若干 `delta`(可为 0 条),
  再发**恰好一条**终结事件:`chat_done` 或 `error`。
- **一轮在途**:宿主保证同一服务同时最多一轮未结束(串行发送 `chat`),插件无需处理并发。
  收到 `cancel` 后仍可继续服务后续 `chat`(不必重启进程)。
- **未知事件、非 JSON 行**:宿主静默忽略,插件不应依赖宿主会理解自定义事件;
  反向地,插件遇到不认识的 stdin 事件也应忽略(宿主先升级时不至于崩)。
- **取消容错**:宿主发出 `cancel` 后若 2 秒内没有收到该 `id` 的 `chat_done`,视同已停止
  (丢弃本轮后续 `delta`),插件随后迟到的 `delta` 会被宿主按 `id` 忽略。
- **`error` / `fatal` 的 `message`** 面向用户,用简体中文、可操作(如「缺少模型文件:
  models/model.gguf,请下载后放入插件目录」);与用户无关的诊断细节走 stderr。

最小交互时序:

```text
宿主                                             插件
 │ -- 启动 entry(无 --request) ──────────────────▶ │
 │ ◀─ stdout {"event":"ready","model":"…"} ─────── │
 │ -- stdin  {"event":"chat","id":"1","messages":[…]} ▶ │
 │ ◀─ stdout {"event":"delta","id":"1","text":"你"} ─ │
 │ ◀─ stdout {"event":"delta","id":"1","text":"好"} ─ │
 │ ◀─ stdout {"event":"chat_done","id":"1"} ────── │
 │ -- stdin  {"event":"chat","id":"2",…} ────────▶ │
 │ -- stdin  {"event":"cancel","id":"2"} ────────▶ │
 │ ◀─ stdout {"event":"chat_done","id":"2","cancelled":true} │
 │ -- 关闭 stdin(EOF) ───────────────────────────▶ │
 │ ◀─ 清理子进程后退出 ──────────────────────────── │
```

### 生命周期

- **启动时机**:宿主在检测到已启用且可加载的 `chat` 插件时(应用启动/启用插件/重新扫描/
  打开对话入口)拉起服务;同 id 的旧进程须先停掉再起新的。
- **不套用动作契约的超时与单飞行**:对话服务进程不设 10 分钟总超时。单轮看门狗由宿主侧实现
  决定(建议:连续 120 秒没有任何事件按超时处理并展示错误)。
- **停机顺序**:宿主先**关闭 stdin(EOF)**,插件必须停止自己拉起的子进程(例如
  llama-server)后退出;宿主等待 2 秒仍未退出则强杀进程,并在退出应用时保证没有孤儿进程。
  插件不得把子进程留到自己被杀之后继续运行。
- **崩溃/意外退出**:宿主向用户展示「对话服务已退出」并提供重试;不无限自动重启。
- **`fatal` 之后**:宿主停止该进程并保留提示;用户修好文件后可通过「重试/重新启用」再次启动。

### 资源与隐私约定

- **模型权重与第三方运行时由用户自备**:插件运行所需的模型与运行时不由宿主下载或更新
  (宿主的「检查更新」只覆盖宿主本体,见 ADR-021)。插件把所需文件放在
  自己目录下(推荐 `models/`、`runtime/` 子目录),缺少时用 `fatal` 给出可操作的中文提示。
- 插件若自行启动子进程(如本地推理服务),必须只监听环回地址并在退出时清理(见上「停机顺序」)。
- 宿主不收集、不上传对话内容;模型是什么、是否联网由插件作者自负,须在插件说明中写清。

> **宿主实现状态**:已实现。宿主解析 `capabilities` 并识别已启用且可加载的 `chat` 插件;
> 仅在存在此类插件时才在面板侧栏动态显示「对话」Tab,用户首次打开该 Tab 时才拉起常驻服务
> (懒启动,不在应用启动时后台加载模型);对话界面提供流式 `delta`、`cancel`/停止、
> 完整历史、错误/fatal/崩溃提示与重试、可编辑 system 提示词,并标注「内容由 AI 生成,仅供参考」;
> 对话记录仅保存在本机(`chat.history`,最多 200 条,可在对话页清空),不上传;
> 退出时先关 stdin、2 秒宽限后按 PID 树强杀;不下载/不管理模型与运行时(由插件自备)。
> 实现见 `lib/plugins/chat_service.dart`、`lib/panel/chat_tab.dart`。`events` 与 `skin` 的宿主实现仍待做。

## 事件服务契约(capabilities 含 `events`)

事件类插件也是**常驻 stdio NDJSON 服务**:启动、就绪、`fatal`、日志写 stderr、停机(关 stdin
→插件清理子进程→2 秒后强杀)、不套用动作契约的 10 分钟超时等规则**与「对话服务契约」相同**。
区别是:宿主不向它发 `chat`,而是推送宿主生命周期事件;插件可用 `say` 让桌宠冒气泡。

### 事件总表

方向「宿主 → 插件」(stdin):

| event | 字段 | 说明 |
|---|---|---|
| `host_event` | `name`、`data`(对象)、可选 `ts`(ISO 8601 时间) | 宿主通知一个已发生的生命周期事件;`data` 字段见下方「宿主事件清单」 |

方向「插件 → 宿主」(stdout):

| event | 字段 | 说明 |
|---|---|---|
| `ready` | 可选 `info`(对象) | 服务就绪,可以开始接收 `host_event` |
| `say` | `text`(必填)、可选 `durationMs`(默认 4000,宿主按 1000–15000 夹取)、可选 `highlight`(bool,默认 false)、可选 `allowWhenSilent`(bool,默认 false) | 让桌宠冒一句话气泡(走宿主现有提示气泡通道)。`highlight` 为 true 时气泡高亮;`allowWhenSilent` 为 false 时静音模式下不显示 |
| `error` | `message`、可选 `id` | 服务级错误(非致命),宿主可展示在插件状态里 |
| `fatal` | `message` | 服务无法工作,宿主展示后停止进程,等用户处理后重试 |

约定:

- **克制发言**:同一插件不要连续发 `say`(建议间隔 ≥ 10 秒);宿主可对 `say` 限流或丢弃。
- **气泡文案要短**:`say` 的 `text` 显示在 240×320 桌宠窗口的气泡里(可用宽约 208px),建议不超过
  约 40 个汉字(至多 2–3 行);宿主不保证超长文本完整显示。
- 宿主不等待插件对 `host_event` 的回应;插件处理失败可发 `error`,不影响宿主。
- 宿主可能新增事件名与字段;插件必须忽略不认识的事件名与字段(向前兼容)。
- 与 `chat` 相同:stdout 只放协议事件、日志写 stderr、UTF-8、逐行 flush。
- 同一入口同时声明 `chat` 与 `events` 时,宿主只启动一个进程、复用同一条 stdin/stdout 通道
  (两类事件都可能出现在 stdout,按 `event` 分发)。

### 宿主事件清单(v1 稳定承诺)

| `name` | 触发时机 | `data` 字段 |
|---|---|---|
| `app_start` | 应用启动并完成校历同步后,一次 | `timeSlot`(`morning`/`noon`/`afternoon`/`evening`/`lateNight`)、`isExamWeek`(bool)、`holidayKey`(可空)、`holidayGreeting`(可空) |
| `day_change` | 分钟轮询发现本地日期变化、校历同步后 | `date`(`YYYY-MM-DD`)、`isExamWeek`、`holidayKey`、`holidayGreeting` |
| `focus_started` | 番茄钟开始专注 | `focusMinutes`、`restMinutes`、`rounds`、`todayMinutes` |
| `focus_finished` | 专注倒计时结束、进入休息 | 同上 |
| `rest_finished` | 休息倒计时结束 | 同上 |
| `focus_stopped` | 用户手动结束本轮专注 | 同上 |
| `course_reminder` | 上课前 15 分钟内首次提醒 | `courseName`、可选 `teacher`、可选 `location`、`startSection`、`endSection`、`startsAt`(ISO 8601)、`endsAt`(ISO 8601)、`remainingMinutes` |
| `file_dropped` | 文件拖到桌宠并暂存成功 | `count`、`paths`(字符串数组) |

可见性说明(沿用宿主现有触发条件):`course_reminder` 与 `file_dropped` 只在桌宠可见且不在面板态
时产生(隐藏 / 全屏暂隐 / 面板打开期间不发);`focus_*` 不受面板态影响;`app_start` 只发一次;
`day_change` 在跨过本地午夜后的分钟轮询里检测,可能在 00:00–00:01 之间到达。

> **宿主实现状态**:事件服务与 `events` 能力同样属于已定稿、**宿主尚未实现**的接口
> (`capabilities` 解析、服务管理、事件推送都待做);`say` 对应的宿主气泡通道
> (`PetDirector.sayNotice`)已存在。

## 皮肤能力(capabilities 含 `skin`)

皮肤是**纯内容插件**:不需要可执行入口(可不写 `platforms`/`entry`),宿主读取插件目录里的
图片替换内置立绘。协议 v1 的皮肤只覆盖**桌宠 10 个姿态立绘**;表情(`expr`)与全身立绘
(`figure`)宿主暂未使用,不在本能力定义内。

### 清单字段 `skin`

```json
{
  "protocolVersion": 1,
  "id": "my_skin",
  "name": "示例皮肤",
  "version": "0.1.0",
  "description": "给飞扬娘换一套立绘",
  "capabilities": ["skin"],
  "skin": {
    "poses": {
      "stand":    { "file": "pose/stand.webp", "dark": "pose/stand_dark.webp" },
      "smile":    { "file": "pose/smile.webp", "dark": "pose/smile_dark.webp" },
      "coffee":   { "file": "pose/coffee.webp" },
      "thumbsup": { "file": "pose/thumbsup.webp", "dark": "pose/thumbsup_dark.webp" }
    }
  }
}
```

| 字段 | 必填 | 说明 |
|---|---|---|
| `skin.poses` | ✅ | 对象:键为姿态名,值为 `{ "file": "...", "dark": "..." }`;至少提供 1 个姿态 |
| `poses.<姿态>.file` | ✅ | 浅色主题用的图片,插件目录内相对路径(同 `entry` 的防逃逸校验) |
| `poses.<姿态>.dark` | — | 深色主题用的图片;省略时回退 `file`。宿主默认主题是深色,建议同时提供 |

- 姿态名取值:`stand` `smile` `thumbsup` `salute` `cool` `lively` `coffee` `wink` `angry` `shocked`
  (对应中文:站立/微笑/点赞/敬礼/酷/挥手/咖啡/眨眼/生气/震惊)。不认识的键宿主忽略。
- **缺失回退**:未声明的姿态、文件缺失或解码失败的姿态,宿主回退内置立绘;插件停用或移除后
  整体回退内置。因此皮肤可以只替换部分姿态。
- **同一时间只应用一个皮肤**:宿主在插件管理页让用户选择当前皮肤(待实现);未选择时使用内置皮肤。
- 皮肤不修改内置资产(`assets/mascot/` 仍由 `tool/gen_mascot.py` 生成);宿主运行时直接从插件
  目录读取图片。

### 素材要求(建议;宿主不做强制校验)

- 透明背景 PNG / WebP;背景必须透明。
- 角色底对齐、裁掉多余透明区域;各姿态人物在画面中的比例一致。
- 建议像素高度 360–720px(参考内置:站立 172×360、点赞 360×720、酷 274×480);整套皮肤总大小
  建议 ≤ 2MB。
- 命中分区提示:桌宠的摸头/戳脸/身体判定按立绘高度比例计算(顶部 28% 为头、28%–52% 为脸/戳脸区、
  52% 以下为身体),构图差异过大会影响点击判定,请让角色在画面中的位置与内置立绘接近。

> **宿主实现状态**:`skin` 能力、清单校验放宽(纯内容插件可无 `platforms`)、本地图片渲染与
> 皮肤选择界面均为**待实现**。

## 打包与分发

插件 zip 的布局(**顶层必须有 id 同名目录**,解压后 `plugin.json` 落在二级):

```
FeiyangPet-Plugin-CsmarkRemover-v0.1.0-windows-x64.zip
└── csmark_remover/
    ├── plugin.json
    └── csmark_remover/          ← PyInstaller onedir 载荷
        ├── csmark_remover.exe
        └── _internal/…
```

用户把 zip 解压到插件根(得到 `<plugins>\csmark_remover\plugin.json`),在
「工具箱 → 插件管理」点「重新扫描」。**进程型插件**(含动作 / `chat` / `events`)按目标平台命名,
如 `…-windows-x64.zip`;构建入口 `plugins/<id>/build_plugin.ps1`(worker 构建、单测门禁
与 PE 机器类型校验内建,产物一律 x64)。

**纯内容包例外**(`skin` 且无进程入口):直接压缩 `<id>/` 目录即可,无需构建脚本与 PE 校验,
可用平台中立命名 `FeiyangPet-Plugin-<Name>-v<ver>.zip`(详见「皮肤能力」与开发指南 7.2)。

仓库另提供可选的**通用插件安装器生成框架** `tool/plugin_installer/`：读取任意符合本协议的 `plugin.json`（以及可选的 `installer.json` 快捷方式信息），生成当前用户安装程序，自动装到 `<plugins>\<id>\`、按插件 id 使用稳定 AppId，并按 `platforms` 生成对应架构限制。它是纯工具，不改变本协议、宿主或插件格式；用法、真实聊天插件示例与边界见 `tool/plugin_installer/README.md`。

## 宿主侧实现索引

| 逻辑 | 位置 |
|---|---|
| 清单解析与校验、平台键(`Abi.current()`) | `lib/plugins/plugin_spec.dart` |
| 请求文件、进程启动、NDJSON 解析、取消 | `lib/plugins/plugin_runner.dart` |
| 扫描发现、启停持久化、动作匹配、运行编排 | `lib/plugins/plugin_registry.dart` |
| 管理页 UI(插件管理) | `lib/toolbox/toolbox_panel.dart` |
| 中转站动作按钮 | `lib/toolbox/drop_hub_view.dart` |
| 抽屉 PDF 角标与动作目标判断 | `lib/toolbox/drop_hub_mini_shelf.dart` |
| `capabilities` 解析、纯内容插件加载、无输入动作 | `lib/plugins/plugin_spec.dart`、`lib/toolbox/toolbox_panel.dart`(`accepts` 为空直接运行,`inputs: []`) |
| 能力→界面入口(仅启用插件时动态出现)、纯内容插件校验 | `lib/plugins/plugin_registry.dart`(`hasEnabledCapability`)、`lib/panel/panel_view.dart` |
| 对话服务管理、流式状态、取消/超时/停机、历史持久化 | `lib/plugins/chat_service.dart` |
| 对话界面(面板「对话」Tab) | `lib/panel/chat_tab.dart`、`lib/panel/panel_view.dart` |
| `events` 服务管理/事件推送、`skin` 渲染 | **待实现**(协议已定稿) |
