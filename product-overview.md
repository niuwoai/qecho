# Product Overview

> 最后更新：2026-12-31 | 当前版本：v2.11.0-rc1（构建 106，本地验证）

## 当前设计思路

- [异常语音校对](docs/voice-review.md)与文字校正、性能报告和本机音频留存分别设置。首次预选分享，用户确认后才发送短句与命中片段。管理员可试听并填写参考稿，暂不自动训练或修改个人词库。

- 日语为 macOS 首选语言时，新用户默认使用日语识别。仅地区为日本、日语位于次选或用户已完成设置时不覆盖识别偏好。界面默认使用 macOS 为应用匹配的语言，用户可以独立指定语音识别语言。日语听写可配合系统日文键盘使用，轻语输入法仍提供中文键盘。

- 首次引导先检查麦克风，再检查辅助功能和快捷键作用范围。可以直接打开系统辅助功能设置，或按图示安装、启用并选中轻语输入法。用户未授权全局监听时，只有选中轻语输入法才显示语音就绪。确认前可分别选择免费 AI 纠错和结构化整理，后者依赖前者，默认关闭。设置中可随时查看图示并打开系统输入法列表。`--preview-input-guide` 可复用已下载模型直接体验这段引导。
- 首屏提供一次下载。默认从轻语发布 CDN `img.niuwoai.com/models/sensevoice-small/model.int8.onnx` 获取 241,216,270 字节的 SenseVoice Small 加速版。下载后校验 SHA-256 并加载，已有可用模型直接复用。麦克风和跨应用快捷键权限按需提示，免费 AI 纠错仍需明确确认。已完成引导的用户可用 `--preview-onboarding` 启动一次隔离体验，复用系统已有的权限。
- 普通模式在「语音输入」里设置快捷键、本地识别、术语纠错和可选 AI 校正。在「输入历史」查看本地转写、校正对照和音频素材。
- `2.8.0`（构建 99）首次引导预选「每次语音」，用户确认前只在本机识别。升级保留原选择。普通模式免费 AI 纠错按触发方式向 some.im 的 `POST /api/v1/public/qecho/correct` 提交本地纠错后的文字和结构化选项。无密钥、录音、输入框上下文和设备标识。服务器只返回纯文本，校正前后文字加密保存 30 天，运营管理员可按条查看。清除本机历史不影响服务器记录。
- 「隐私与存储」中的开发者模式默认关闭。开启后恢复原自选服务、提示词和独立的 AI 触发方式。MCP 访问和写入各自授权。
- 可单独开启或删除[性能报告](docs/PERFORMANCE_REPORTS.md)，只监测轻语主进程。普通输入和校正流程均不依赖性能共享。
- 音频素材默认不留存，可选最近 500 条或最多 5 GB；两者均有容量保护。支持原始识别对照、试听、人工参考稿和 CER；多模型批量评测后续扩展。

轻语（QEcho）定位为 macOS 上的低打扰语音输入工具。应用优先保持后台常驻，通过全局快捷键、悬浮波形和本地语音转写能力，把 AI 语音输入送到用户正在使用的输入场景里。

## 主要功能

- 系统输入法（实验性）：QEchoIME 作为独立 IMKit 输入法随主 App 分发，输入源菜单显示「轻语输入法」并使用 QEcho App 图标，设置页一键安装到 `~/Library/Input Methods` 并注册启用。打字由 librime 驱动，三方案可切换：五笔·拼音混打（默认）/ 纯五笔 86 / 纯拼音，设置页或输入法下拉菜单均可切换并双侧同步；`` ` `` 前缀拼音反查五笔编码、内联组字 + 自绘候选窗（横/竖排、字体字号、浅深两套配色、圆角间距、序号编码显隐均可在设置页定制并实时预览）。候选快捷键：数字选字、空格首选、分号次选、引号三选（纯五笔）、`-`/`=` 与 `,`/`。` 翻页、Tab 轮换、回车上原始编码；有汉字候选时 Shift 上屏当前英文编码并保持中文，无汉字候选时才切换英文。动态词频（Rime 用户词库）可在设置页开关；候选采用率学习与该开关解耦，始终在本机聚合记录候选曝光、采用次数/采用率和选择位置，不上传，关闭动态排序也不会丢失采用习惯。输入法下拉菜单提供打开轻语设置、方案切换、中英/全角开关。选中轻语输入法时，语音文本经 CFMessagePort → `IMKTextInput.insertText` 走系统输入法通道上屏（失败自动回退 CGEvent / 剪贴板），插入前自动落掉进行中的组字。语音输入（FN 热键 + 录音 + 转写）仍住在主 App，因此输入法进程在焦点进入输入框时会检查主 App 是否在跑，不在就带 `--background-launch` 静默拉起（不抢焦点、不显示窗口，15 秒节流；用户主动退出主 App 后本次开机不再拉起）——保证「只选中输入法、没开过设置窗」时按 FN 同样能唤起语音输入。词典预编译随包分发（含纯五笔 prism），用户词典、设置与采用率统计在 `~/Library/Application Support/QEchoIME/`。
- 语音输入法：默认按住快捷键录音、松开转写并插入当前输入框；设置 → 触发方式 还可切换「按一下切换」（toggle）或「混合」（短按 = 切换、长按 ≥ 0.25s = 按住录音），覆盖长段口述与短句两类场景。松键尾缓冲可由此前连续确认的绝对静音抵扣；未确认静音或音频回调不连续时保留配置等待。不分段时仅观察电平用于收尾，不中途提交文字。
- 标准语音解码与保守纠错：固定先合并 CTC 连续重复帧、再移除 blank，旧实验开关不再参与识别。出厂纠错只处理术语与标点，不删除语义词、合理叠词或数字；升级按已知旧出厂映射退役危险规则，保留个人词库与安全条目的开关和记录。本地替换按原文范围处理优先级，不连锁改写。
- 术语包：常错词管理新增「术语包」分栏。专有名词、产品名、技术术语在替换管线中优先生效且大小写不敏感，说「open ai」也能输出「OpenAI」。AI 词典只选取启用且命中当前文本的非冲突规则，术语优先，筛选后最多 20 条；本地纠错总开关仅控制自动替换，AI 触发时可独立参考这些已启用规则。
- 开发者模式 · Power Mode（场景感知 prompt）：按前台 App / 浏览器 URL 自动切换 AI 后处理 prompt 模板。出厂内置 4 套预设（邮件正式 / Slack 简短 / IM 口语 / IDE 代码注释），用户可加自定义场景（bundleId / URL 通配 / App 名 contains 三种匹配规则 OR 组合）。AX 抽 Safari/Chrome/Arc/Brave/Edge/Firefox 当前 tab URL，1s 缓存。
- 悬浮指示器位置：除「左上 / 右上 / 左下 / 右下 / 正中下方」5 个固定位置之外，新增「跟随光标」—— 录音期间小指示器贴着输入光标移动（AX 拿 caret bounds 优先，失败兜底鼠标位置）。
- 关于窗口：独立 macOS 窗口展示轻语版本、作者主页，以及包含 GitWise、象墨等产品的 83d 系列推荐应用。
- AI 语音优化：AI 快捷键可对转写文本进行口语化清理、标点补全、错字修正和轻度结构化整理；当口述内容天然包含多个事项、条件、步骤或请求时，可整理成 2-5 条短列表。
- 中英混合术语校正：内置高置信度术语/流行技术词规则（如 `麦克 app → Mac app`、`Mac OS → macOS`、`open ai → OpenAI`、`git hub → GitHub`、`type script → TypeScript`），并通过默认 AI prompt 处理需要语境推断的产品名、技术词和流行词。
- 开发者模式 · 个人技术词增强：从本机语音输入历史与 AI 校正前后记录提炼高频技术词和 ASR 变体，补齐 `AI Provider`、`GitHub`、`SWE-bench`、`Markdown`、`Origin`、`API Key`、`iPhone`、`MCP`、`JSON`、`YAML` 等英文拆词、逐字母口述和近音纠正；设置 → 语音 → 纠错规则 → 术语包支持从 AI 校正历史提炼候选、编辑审核后批量加入；规则只在术语纠错开关开启时应用。
- 开发者模式 · 同 App 短上下文联想校正：AI 语音优化会读取当前焦点输入框光标前的小段文本，只在同一 App / 当前输入框内作为参考，用于修正同音或近音误识别；动态上下文放在 user message，固定规则保留在 system prompt 以提高 DeepSeek / Kimi 等模型的 cache rate。
- 开发者模式 · AI 上下文回改：识别到“修改上一句”“润色这句”“重写”等语音指令时，读取当前 text input / textarea 的内容，只回改选中文本或光标前最近一句。
- 智能分段转写（可选，默认关闭）：关闭时松键后整段识别并插入；开启时优先按停顿后台转写，连续口述采用带重叠的识别窗口，按 CTC 帧位置对齐。普通语音逐段插入，AI 语音松开后合并优化一次。普通语音与 AI 语音均尊重同一开关，保留已有的显式选择。整段录音不再因超过原 10 MiB 备份上限而删除开头，录音仍在内存中处理；很长的口述会增加内存和松键后的识别时间。
- 会议记录：支持录音、转写、摘要与导出；录音同时 AI 流式生成「图文并茂」的结构化 Markdown 文档（要点列表、表格、勾选框行动项、mermaid 思维导图）。
- 开发者模式 · AI Provider 管理：作为设置一级侧边栏独立入口提供参照 Magpie 的四协议表单（OpenAI 兼容 / OpenAI Responses / Anthropic 兼容 / Gemini 兼容），支持端点可用性检查、四协议并发探测与结果回填、模型列表拉取/过滤/勾选持久化与逐模型并发测试，并保留 Ollama 本地模型下载、Magpie 本地网关及历史专用协议兼容；同时在「AI 文本处理」页支持直接选择语音转录校正所调用的 AI Provider 与具体模型（含行内刷新与自定义模型输入）。
- 开发者模式 · stdio MCP 服务：在设置窗新增独立「stdio MCP」页签，支持通过 `QEcho --mcp` 以 JSON-RPC 2.0 stdio 协议接入 Claude Desktop、Claude Code、Cursor、Codex 等客户端；提供 20 个工具与 6 类资源，覆盖存档 WAV 语音与转写文字查询/获取、AI 校正前后历史与效果测试、AI 配置与 Provider 增删改、活跃 AI 校正模型切换、易错词近音词库管理及应用/IME 设置读写，支持服务总开关、只读权限控制、客户端配置一键复制、握手自检与主 App 运行期实时同步。
- 开发者模式 · AI 易错词与近音词库：在「AI 文本处理」设置页提供常用易错词维护，中文词自动生成拼音读音并可手工修改，支持近音/误听别名、备注与批量导入；AI 校正与上下文回改自动按同音、模糊音（平翘舌/前后鼻音/n-l）与近编辑距离召回优先词注入 prompt。
- 邮件、聊天、Todo、视频工具和 MicroAPP 工具集合。

## 待完成问题

- 输入法收尾项：关于页展示第三方许可（librime BSD-3 / rime-wubi LGPL-3.0 / rime-pinyin-simp Apache-2.0 / rime-prelude LGPL-3.0，LICENSE 文件已随包）、安装后引导用户在输入法菜单选中「轻语输入法」的提示动画、候选窗样式自定义（当前用系统 IMKCandidates 默认样式）、词频重置入口、模糊音设置（拼音 z/zh 等）。
- 输入法真机回归：在 Safari / 微信 / VS Code / 终端等宿主里过一遍混打、翻页、Shift 切换、语音上屏与组字互斥；覆盖 Sonoma 上 IMKCandidates 的已知怪癖。
- 增加针对常见浏览器 textarea、原生 NSTextView、Electron 输入框的端到端回归测试。
- 为 AI 上下文回改补充更细粒度的用户提示，例如回写失败时提示当前应用不支持 Accessibility 回写。
- 梳理现有硬编码文案，逐步统一到本地化资源。
- IMAP IDLE 当前最小可用版只对默认账号 INBOX 监听，未来可扩到全部启用账号 + 用户开关；状态徽章未来加 NSPopover 详情面板（包含最近一次推送时间 / 重连次数）。
- 多选批量操作（archive / spam / delete）现在是串行 `await` 单条处理；账号内可并行化以提升大批量场景的体验。
- 邮件正文 WebView 渲染未来可加入 prefers-color-scheme 自适应深色 + 系统字体回退。
- IDLE 长连接的"最近 PUSH 间隔过长"自检（比如 12h 没有 EXISTS 也没有错误），目前没有兜底，长期跑可考虑加自检并主动 NOOP。

## 版本记录

- `2.7.0-rc7`（构建 97，本地验证）按键时对空闲满五分钟的常驻 INT8 模型做一次短预热。默认 300 毫秒尾缓冲收齐预计的音频块后，检测到稳定静音才允许提前封存。[首句与尾音回放方法](docs/voice-release-replay.md)
- `2.7.0`（构建 96）正式版沿用 rc6 的长口述识别、一次性 AI 校正和输入法同步升级逻辑。
- `2.7.0-rc6`（构建 95）[智能分段支持连续长口述](docs/long-dictation-rc6.md)，按音频位置核对交叠内容，保留短尾音和叠词。
- `2.7.0-rc5`（构建 94）录音期间同时探测 some.im 与 og.niuwoai.com，使用先返回 204 的入口。未探测成功时使用 some.im。每次只提交一次校正，后台可细分网关耗时。
- `2.7.0-rc4`（构建 93）仅在使用 some.im 校正的录音中，麦克风启动后发起同源 OPTIONS 预连接。普通本地识别与开发者自选服务不触发。开启性能共享后可分开查看网络与上游模型耗时。
- `2.7.0-rc3`（构建 92）启动时取得用户级单实例锁，模型和词表立即并行预热。开启性能共享后，按语音会话向 `POST /api/v1/public/telemetry/events` 发送阶段耗时，区分首句、连续输入和空闲恢复。
- `2.7.0-rc2`（构建 91）在新版主程序启动时自动更新已安装的轻语输入法。仅当随包构建号更高时执行，保留启用和选中状态。验签通过后原子替换，注册失败时换回旧包。调试构建及测试宿主不会自动修改系统输入法。

- `2.7.0-rc1` 提供普通模式、开发者模式、some.im 专用校正和按需性能报告，构建号 90。
- 在 muchtoken `0.263.0-rc1` 验证了校正与性能报告入库。手动运行 `SpeechTranscriptionIntegrationTests` 时，指定 `TEST_RUNNER_QECHO_ASR_FIXTURE_DIR` 并设置 `TEST_RUNNER_QECHO_LIVE_CORRECTION=1` 才会尝试在线校正。该用例只允许发送与预设短句匹配的 `02_repeated.wav` 本地转写，调用会计费并在服务端留存校正记录。

- `2.6.0-rc30`：随 App 首次启动追加一组高频中英文技术术语规则，覆盖 Claude Code、Codex、SourceKit、XCTest、JSONL、WebSocket、ONNX Runtime 等常用词；只追加缺失条目，不覆盖用户已有自定义映射或关闭状态。build 89。

- `2.6.0-rc29`：术语提炼支持扫描 Claude Code、Codex、ChatGPT 可读本地记录，提取高频技术词，并可调用当前 AI 推断语音变体；所有结果仍需人工审核。build 88。

- `2.6.0-rc26`：在设置「AI 文本处理」新增易错词（常用词与近音）维护与自动拼音/模糊近音召回引擎（接入全部 AI 协议校正、上下文回改与效果测试），支持批量导入、五语种本地化及 stdio MCP 读写工具（共 20 个工具）。build 85。
- `2.6.0-rc25`：新增 stdio MCP 支持（`QEcho --mcp`）与设置窗「stdio MCP」页签（服务开关、读写权限控制、JSON/Claude Code/Codex 配置复制、握手自检与工具清单）；支持通过 MCP 查询/获取存档 WAV 语音与转写文字、AI 配置与 AI 校正前后结果、新增/编辑/删除 AI Provider、切换 AI 校正模型及修改应用与 IME 设置，并与运行中的主 App 经本地 `CFMessagePort` 实时同步，五语种同步。build 84。
- `2.6.0-rc24`：将「AI Provider 管理」提升为设置左侧一级菜单；在「AI 文本处理 → 触发与服务」新增语音转录校正所用 AI Provider 与模型的直接选择（支持持久化模型列表复用、行内刷新拉取、自定义模型 ID 输入、快捷跳转管理与配置缺项提醒），五语种同步。build 83。
- `2.6.0-rc23`：收敛 AI 配置——移除「服务与模型配置」多场景绑定页与 `AIScenario` 绑定层（升级自动迁移有效语音绑定至默认 Provider 并清理旧键）；「管理 AI 服务」改造为 Magpie 风格的「AI Provider 管理」，支持四协议 tabs（含完整 OpenAI Responses 运行时与 SSE 流式解析）、端点可用性检查、四协议并发探测、模型列表拉取勾选与逐模型测试，保留 Ollama 本地模型下载与 Magpie 本地网关区。build 82。
- `2.6.0-rc22`：「AI 文本处理」新增「AI 处理活动」记录区（原文/处理后文本/状态/服务/模型/耗时，按状态筛选、分页与清空，`AIProcessingHistoryManager` JSON 持久化）；AI 输出熔断回退原因可见（空输出、异常结构、对话套话、长度膨胀、跑题幻觉按原因标注）。build 81。
- `2.6.0-rc21`：修复 BlackHole 与麦克风采样率不一致（如 48 kHz vs 44.1 kHz）时 `AVAudioNode.installTap` 因滞后 `outputFormat` 触发未捕获 `NSException` 导致 `SIGABRT` 闪退的问题；新增 CoreAudio 标称采样率前置校验、真实硬件格式解析、`FastVAudioTapBridge` ObjC 异常捕获防护与 `VoiceInputSystemAudioSafetyTests` 单测。build 80。
- `2.6.0-rc20`：语音输入文本历史由 `UserDefaults` 100 条上限升级为本地 SQLite 持久化（支持 10 万条、自动迁移、SQL 聚合统计与 `LazyVStack` 分页加载）；AI 文本优化新增 `<transcript>` 数据隔离与异常回答/跑题幻觉熔断回退，防止口述提问被模型直接回答；修复 `libonnxruntime` 签名脚本直接透传证书指纹。build 79。
- `2.6.0-rc19`：加固 Fn 释放检测（50ms 物理状态看门狗、组合键立即取消、移除释放类型强校验）；QechoIME 原生通道直传语音快捷键并自动后台唤醒主 App，新增「全局监听语音快捷键」开关（默认仅轻语输入法内响应，支持全局开启）；支持网页/输入框整段参照读取与回删替换；内置 Magpie (`getmagpie.ai`) 本地网关（默认 3425 端口可改，支持拉取模型）。build 78。
- `2.6.0-rc18`：关于页推荐清单补齐 MuseTerm、MuseEditor、FileWand 及正式图标；WillDeep 改指官网 willdeep.com。build 77。
- `2.6.0-rc17`：设置新增独立「关于」标签页（版本、检查更新、作者主页与其他 App，内容对齐 museterm 关于窗）；帮助页只留帮助；GitWise 显示名改为 MuseGit，轻记链接修正为 musemate。build 76。
- `2.6.0-rc16`：首帧等待放宽到 10 秒、键盘事件显式清修饰键，并加入无内容的采集/上屏时序诊断日志，build 75。
- `2.6.0-rc15`：清理设置界面遗留——移除孤儿 AI 模型页与不可达的 Power Mode 子页、合并重复的 AI 改写开关、快捷键与权限文案接入五语种，build 74。
- `2.6.0-rc14`：设置隐私页以磁盘最新值为基线只改自身字段，避免覆盖输入法菜单刚切换的方案；帮助页五语种修正旧页名引用，build 73。
- `2.6.0-rc13`：上屏失败余文插回队头并限制连续重试、分段失败不再重复计量、AI 分段只统一纠错一次；静音抵扣按实际音频块自适应，规则扫描单次化并补只读提示，build 72。
- `2.6.0-rc12`：长文本上屏改为一次粘贴并校验/恢复剪贴板；录音、转写和界面状态按按键会话隔离，上一轮尾缓冲期间再次按键会封存旧音频并立即开始新采集，build 71。
- `2.6.0-rc11`：直接键盘上屏改为分批让出主线程，避免网页编辑器丢掉连续合成按键造成的“只收到最后一句”，build 70。
- `2.6.0-rc10`：上屏忙时改为排队而非丢弃，批次失败重试并回收剩余文本；分段识别失败保留音频结转，末段失败重试一次。新增长音频分段覆盖与上屏队列回归，build 69。
- `2.6.0-rc9`：历史与评估默认展示文本历史，音频素材保留手动切换；同步 build 68，并记录开头丢字的专项调查，录音链路暂未变更。
- `2.6.0-rc8`：松键尾缓冲按连续确认的绝对静音抵扣；不分段时仅观察电平，分段仍默认关闭。音频断档、相对静音、时钟回退和无效电平保留等待；新增检测器按会话身份清理，build 67。模型选型与未实施的流式对比见 `docs/instant-dictation-options-2026-12-08.md`。
- `2.6.0-rc7`：固定标准 CTC 解码并移除旧实验开关；出厂规则仅保留术语与标点，精确迁移旧危险规则并保留用户配置；本地替换不连锁改写，AI 词典尊重启用状态、当前文本命中及术语优先级，build 66。
- `2.6.0-rc6`：智能分段默认关闭，修复普通语音的实时插入绕过分段开关；关闭时松键后整段识别，开启时普通语音逐段插入、AI 语音合并优化。同步两条快捷键入口的会话策略、五语种说明及四种模式组合的回归测试，build 65。
- `2.6.0`：重做首次引导与设置结构。引导覆盖输入方案、候选排序、候选样式、可选语音模型下载、AI 触发与音频留存，纯打字用户不下载语音模型也能配置完成；设置拆为输入与词库、候选窗外观、语音输入、AI 文本处理、历史与评估、隐私与存储六组。新增本地语音评估素材库（最近 500 条或最多 5 GB，默认关闭，单次音频上限 128 MB），原始识别、规则纠错与最终输出分别留存，支持试听、人工参考稿与字符错误率。AI 触发统一为关闭 / 仅专用快捷键 / 每次语音三档，录音与设置测试共用同一份服务、模型、超时与提示词解析。修设置窗口最小尺寸与侧栏边距导致的裁切，修 Debug 安装器误把 `QechoIME.app` 当主 App 产物。
- `2.5.0-rc7`：修掉静音检测单测对真实时钟的依赖——`SilenceDetector` 改为可注入时钟，测试用假时钟推进时间，高负载机器上不再假阳性失败。
- `2.5.0-rc6`：修语音识别慢（停顿或松键后要再等好几秒）。四处叠加：ONNX 线程数取逻辑核数把能效核也拉进线程池且开着自旋（本机 6 秒语音 479ms → 151ms）、模型 5 分钟空闲就卸载而 fp32 重载要 12~19 秒、启动预热用 `.utility` 把 ONNX 线程池 QoS 钉在低优先级（慢 1.5~2 倍）、加载后首次推理的惰性分配没预热。同时改掉松键后「尾缓冲 + 等分段转写」串行相加、智能分段白白重采样整段录音、音频缓冲平方复杂度拼接。改用官方 int8 量化模型（241MB，15 句测试与 fp32 逐字一致，推理快一倍），与历史 fp32 双变体共存、加载优先加速版，老用户可在设置页一键升级并回收旧模型磁盘。
- `2.5.0-rc5`：支持本地 Ollama 上的 Gemma 4（`gemma4:e4b-it-qat` / `e2b-it-qat`）做语音 AI 校正，进入推荐模型与可下载模型库；所有 Ollama 原生请求统一关思考（实测 e4b 修正一句话 20.9s → 1.6s）；Ollama 默认超时 5s → 60s 并迁移历史配置（旧值让本地模型必然超时）；按 AI 快捷键录音时并行预热本地模型，把 6~8 秒冷加载藏进录音时间里。
- `2.5.0-rc4`：修「选中轻语输入法后按 FN 唤不起语音输入，必须先打开一次设置窗口」——FN 监听住在主 App 且装配点挂在主窗口 onAppear，只选输入法时主 App 压根没在跑。现热键装配移到 App 启动阶段（无窗口也注册），输入法进程在焦点进入输入框时静默拉起主 App（`--background-launch`，不抢焦点、不显示窗口，带 15 秒节流与「用户主动退出则本次开机不再拉起」的抑制标记）；同时补齐缺辅助功能权限时的菜单栏警示与一键授权入口，授权后自动重注册热键。
- `2.5.0-rc3`：修智能分段丢字（过短片段被取出后直接丢弃，改为结转到下一段）、静音检测把整句从中间切碎（峰值只增不减导致相对阈值虚高，加入峰值衰减并区分绝对/相对静音时长）、语音输入默认快捷键与 FN 文案不符、主快捷键非 FN 时 FN+Control 完全失效。
- `2.5.0-rc2`：移除源码零引用的 GRDB.swift 与唯一 CocoaPods 集成，主 App 不再携带或链接 GRDB，测试和 Release 构建可直接使用 Xcode project。
- `2.5.0-rc1`：Shift 智能临时英文——有汉字候选时提交当前英文编码但保持中文，无汉字候选时才切换英文；新增始终开启的本地候选采用率学习，记录候选曝光、采用次数/采用率与位置，并与动态词频排序开关解耦。
- `2.4.1-rc5`：修输入源菜单显示英文原名「QechoIME」——系统取本地化 CFBundleName 而非 tsInputMethodLocalizedNamesKey，补 5 语种 InfoPlist.strings（中文「轻语输入法」）；帮助 tab 新增「版本与更新」区块（当前版本 + 检查更新入口）。已知：some.im 更新服务端 qecho/macos/stable 通道未建（404），需服务端配置后自动更新才可用。
- `2.4.1-rc4`：修输入源菜单图标偏小——模板 PDF 画布实为 12pt（px/pt 折算坑）且图形占比仅 72%；改为真 16pt 画布 + viewBox 裁留白到 88% 占比，与其它输入法图标视觉对齐。
- `2.4.1-rc3`：移除设置窗口右上角冗余的「完成」按钮（窗口自带关闭按钮），一并删掉不再使用的 `@Environment(\.dismiss)`。
- `2.4.1-rc2`：品牌产物名 QEcho → Qecho（避免大小写误解）。主 App 产物 Qecho.app、英/日/韩显示名 Qecho；输入法 target/bundle id/输入源 ID/类名/数据目录/图标全部同步为 QechoIME；主 App bundle id com.17push.musetype 不变（保权限与更新）。升级后需重新安装启用输入法、旧词库重置。
- `2.4.1-rc1`：修输入源菜单「轻语输入法」占据超高纯色区块的显示异常——模板图 PDF 画布从 768pt 改为 16pt（对齐系统 CVIconTemplate），菜单恢复正常一行图标。
- `2.4.0`：定版。轻语从语音输入工具升级为完整系统输入法（QEchoIME：五笔·拼音混打 / 自绘候选窗全定制 + 6 套预设 / 候选个数 5–9 / 输入法菜单）；设置窗成为主窗口，左侧 5 组 tab，语音输入拆 3 子 tab，新增帮助 tab；语音输入延续（FN 全局唤起 / AI 优化 / Power Mode）。build 43，前后端与 STT API 版本一致。
- `2.4.0-rc13`：移除「数据与其他」tab 的「关于」入口（设置已是主窗口，关于窗内容此 tab 已具备）。
- `2.4.0-rc12`：「语音输入」tab 拆为 3 个二级子 tab（顶部 segmented）：设置（快捷键/触发/识别语言/分段/悬浮条/插入/权限/默认语言/测试框）、统计与历史、Power Mode；Power Mode 从「AI 与模型」tab 移入语音输入子 tab。
- `2.4.0-rc11`：设置窗口成为主窗口（轻语已是输入法，打开 App/点 Dock 直接进设置窗左侧 tab，去掉旧主窗+齿轮 sheet）；测试输入框/语音输入统计/语音输入历史并入「语音输入」tab 各项设置之后；Cmd+, 与输入法菜单「打开轻语设置」改为把主窗口拉到前面。删除 VoiceInputView。
- `2.4.0-rc10`：修点击 Dock 图标出现两个主窗口（reopen 始终返回 false，由 bringToFront 找回已有窗口）；主窗口统计区加「语音输入统计」标题、历史区改为「语音输入历史」，明确数据来自语音输入。
- `2.4.0-rc9`：设置窗口结构调整。移除「常用」tab（删 Dock 隐藏开关，仅剩的隐私说明各 tab 顶部已有）；「默认语言」移入「语音输入」tab（只影响语音识别）；「输入法·打字」提为第一个且默认选中。左侧 5 组：输入法·打字/语音输入/AI 与模型/数据与其他/帮助。
- `2.4.0-rc8`：设置窗口新增「帮助」tab（左侧第 6 组），内容全面：输入法快捷键表（含 -/= 与 ,/。翻页）、语音输入指南、安装与排障、常见问题 FAQ；5 语种本地化。
- `2.4.0-rc7`：修设置窗左侧 tab 残留键盘焦点边框（.focusable(false)）；推荐应用抽出共享 `RecommendedAppsGrid`，关于窗口与设置页「数据与其他」共用同一精致网格（8 个 App，对齐 museterm 关于窗），替换原设置页手工硬编码的两个推荐；补齐性能/内存监控等文案本地化。
- `2.4.0-rc6`：候选个数 5–9 可选（menu/page_size）；候选窗 6 套一键预设皮肤（经典浅色/夜幕/清新绿/极简黑白/大字护眼/竖排水墨，均由现有可选项拼成，套用后可微调）；设置窗口重构为左侧竖向 tab 5 组（常用/语音输入/输入法·打字/AI 与模型/数据与其他）；移除主窗口 7 套界面皮肤，主窗固定系统默认配色。
- `2.4.0-rc5`：候选窗全面外观定制。自绘无边框 NSPanel + NSView 替代系统 IMKCandidates，支持横/竖排、候选字体与字号、序号/编码提示字号、7 色配色（浅色/深色两套独立可调 + 跟随系统深浅色）、圆角/间距/内边距、序号与编码提示显隐、点击选字。设置页「候选窗外观」区块带实时预览与一键恢复默认。外观经 qecho-ime-settings.json 即时通知 IME 重绘，不触发 Rime 重部署。`CandidateAppearanceTests` 12 例（含旧设置文件向后兼容），全套 80 测通过。
- `2.4.0-rc4`：输入源菜单图标改为单色矢量模板图 `QEchoIMETemplate.pdf`（脉冲麦克风），文件名以 Template 结尾由 macOS 自动明暗反色，替代此前糊/发黑的彩色 App icon 缩图；清理旧 tiff 残留引用。源图 `assets/brand/qecho-ime-menubar-template.svg` 随仓库。
- `2.4.0-rc3`：输入法阶段三 — 试用反馈打磨。输入源显示名「轻语输入法」+ App icon 菜单栏图标（tsInputMethodLocalizedNamesKey / tsInputMethodIconFileKey）；候选快捷键分号次选、引号三选（纯五笔），delimiter 相应避让；新增 `wubi86.schema.yaml` 纯五笔方案（prism 预编译随包）与纯拼音入口，三方案在设置页 segmented / 输入法下拉菜单切换，经 `qecho-ime-settings.json` 双侧同步；动态词频开关（custom 补丁 + IME 热重启部署）；输入法下拉菜单（设置入口经分布式通知唤起主 App / 方案 radio / 中英切换 / 全角开关）；IME 菜单 5 语种本地化。`IMESettingsTests` 8 例，含随包 custom 与生成器一致性防漂移。
- `2.4.0-rc2`：输入法阶段二 — librime 五笔·拼音混打。vendor librime 1.17.0 universal dylib 与 wubi_pinyin/pinyin_simp/prelude 方案数据（含预编译词典与三方 LICENSE）；新增 `RimeEngine`（C API 封装）、`RimeKeyMapping`（键值/光标偏移纯函数，共享单测）；`QEchoIMEController` 实现内联组字、IMKCandidates 候选窗、选字/翻页/Esc/回车、Shift 中英切换（flagsChanged → Rime ascii_composer）、语音上屏前自动清组字。冒烟验证 `wqvb`/`shuru`/`khk` 混出候选；全套 59 单测通过。
- `2.4.0-rc1`：系统输入法（实验性）阶段一。新增 QEchoIME IMKit target（英文直通薄壳 + CFMessagePort 语音上屏服务端），随主 App 嵌入分发；主 App 新增 `InputMethodBridgeService`（检测当前输入源 + 发送转写文本）与 `InputMethodInstaller`（安装 / TIS 注册 / 启用），三处语音插入调用点收敛到 `insertVoiceText` 统一入口并优先走输入法通道；设置页新增「输入法（实验性）」区块与 5 语种文案；`InputMethodBridgeContract` 契约 6 个单测，全套 46 测通过。
- `2.3.0-rc4`：关于窗口对齐 MuseTerm 的紧凑布局，推荐应用卡片使用更大的 42pt 图标，并新增 GitWise 与象墨（Xomo / VeilPic）两个入口及对应本地化文案、图标资源。
- `2.3.0-rc3`：Sparkle appcast 控制面显式固定为 `https://some.im`，避免未来误把 some.im/niuwoai 推理节点或用户自定义 API Base 当作更新源；更新 SomeIMUpdateConfiguration 契约测试，逐项断言 appcast 的 scheme、host、path 与查询参数。
- `2.3.0-rc2`：放大菜单栏闲置态品牌图标。`MenuBarIcon` 三档 PNG 裁掉过多透明边距并提高画布填充率，`StatusBarManager` 明确以 18pt 渲染品牌图标，使轻语图标与系统菜单栏图标并排时更接近同一视觉尺寸。
- `2.3.0-rc1`：集成 Sparkle 自动更新，支持启动检查和应用菜单手动检查更新；更新源统一使用 some.im 的 QEcho stable appcast。
- `2.2.0-rc7`：修正简体中文系统应用名为轻语，英文和其他非中文系统继续显示 QEcho。
- `2.2.0-rc6`：品牌升级为轻语（QEcho），应用产物输出为 `QEcho.app`，关于页推荐应用统一为 Q 系列命名。
- `2.2.0-rc5`：关于页推荐应用收口轻图（QPic / qpic），图片编辑、截图、上传分享类产品不再展示 MuseSnip / 简图。
- `2.2.0-rc4`：AI 后处理新增同 App 短上下文联想校正。优化语音时读取当前焦点输入框光标前最多 260 个 UTF-16 字符，只作为当前 App / 当前输入框参考，帮助把“保持工作去干净”这类同音误识别修成“保持工作区干净”。默认系统提示词与 Power Mode 4 个内置 prompt 同步加入“不复述上下文、不跨 App 使用历史、不引入外部事实”的约束；动态上下文放在 user message，固定规则留在 system prompt 以提升 DeepSeek / Kimi 等模型的 cache rate。

- `2.2.0-rc3`：AI 后处理新增中英混合与流行术语校正。内置规则增量加入 `麦克 app → Mac app`、`麦克 OS / Mac OS → macOS`、`open ai → OpenAI`、`git hub → GitHub`、`type script → TypeScript`、`swift ui → SwiftUI`、`vs code → VS Code`、`k8s → Kubernetes` 等高置信度替换；默认系统提示词和 Power Mode 4 个内置 prompt 同步加入“只在语境明确时修正，不确定时保留原文”的 AI 约束。常错词正则边界改为适配中文上下文的 ASCII 边界，并新增对应单测。

- `2.2.0-rc2`：关于窗口刷新为独立 700×500 macOS 窗口，移植 MuseTerm 的布局结构与推荐应用网格，但内容替换为轻语自己的语音输入定位、隐私承诺、版本信息和作者主页入口。新增企鹅动画帧、推荐应用图标资源，并补齐中 / 英 / 日 / 韩 / 粤 5 语种 About 本地化文案。

- `2.2.0-rc1`：AI 语音输入提示词新增输入法级别的轻度结构化整理。默认 prompt 在多事项、条件、步骤、问题或请求场景可整理成 2-5 条短列表，同时明确不强行列表化单句闲聊、不新增原文没有的信息。Power Mode 邮件 / Slack / IM 预设同步增强，IDE 预设仅对多项 TODO、步骤或条件允许多行 `// - ` 注释列表。旧出厂默认 prompt 与仍未修改的内置预设会温和迁移，用户自定义模板保持不动。

- `2.1.1-rc2`：清理主线工程里已废弃邮件链路留下的 `libetpan.a` 及其 CFNetwork/Security/zlib/sasl/iconv/resolv 依赖链接项和 `ThirdParty/libetpan/include/**` 头文件搜索路径。当前源码不再包含邮件调用层，继续链接 libetpan 只会增加旧构建/误链接触发 `mailstream_cfstream.c:912` QoS 优先级反转诊断的机会；第三方 libetpan 源码保持不改，后续如恢复邮件功能，应继续把 IMAP/SMTP 阻塞 I/O 放在 `.utility` QoS。

- `2.1.0`：定版。竞品调研驱动的「四件套」补齐，覆盖 rc1 → rc6 全部已 ship 能力：热键三模式 + 术语包（rc1）、SwiftUI 测试 host 修复（rc3）、Power Mode 上下文 prompt 模板（rc4）、QEcho 品牌图标（rc5）、光标旁悬浮指示器（rc6）。全套 41 个单测通过。Batch 4「语音指令编辑」单独立项。
- `2.1.0-rc6`：竞品调研第三批 — **光标旁悬浮指示器（Follow Cursor）**。`WaveformWindowPosition` 新增 `.followCursor` 枚举；`Services/CursorPositionLocator.swift` AX 优先链（`AXFocusedUIElement` → `AXSelectedTextRange` → `AXBoundsForRangeParameterizedAttribute` 拿 caret bounds，失败回退 focused element frame，再失败回退 `NSEvent.mouseLocation`）；`WaveformWindowManager` 加 50ms `followCursorTimer`，仅 followCursor 模式启动、hide / cleanup 即销毁。新增 `CursorPositionLocatorTests` 6 例（clamp 数学 + 多屏 + 负坐标）。5 语种 i18n 补齐 6 个位置 displayName + 1 个 hint。
- `2.1.0-rc5`：应用与 DMG 图标统一到 QEcho 新品牌。`AppIcon.appiconset` 全尺寸替换为脉冲麦克风 Logo；新增 `assets/brand/musetype-dmg-volume.icns`，打包脚本创建 DMG 时写入 `.VolumeIcon.icns` 并设置卷标自定义图标；品牌资产目录保留深浅色图形标、中英文组合字标与 PNG 尺寸导出。
- `2.1.0-rc4`：竞品调研第二批 — **Power Mode（上下文感知 prompt 模板）**。新增 `AppContextResolver`（NSWorkspace.frontmost + AX 抽浏览器 URL，1s 缓存）、`ContextProfile` / `MatchRule` 模型（bundleId 100 / urlPattern 50 / appNameContains 10 三档优先级 + `*` 通配）、`ContextProfileManager`（UserDefaults 持久化 + 出厂 4 内置预设：邮件 / Slack / IM / IDE）。`fastvApp.swift` 两个 polish 调用点注入 `resolveSystemPrompt(...)`，未启用 / 未命中走默认 `aiSystemPrompt`。设置 → AI 与模型 新增 Power Mode section 与 `ContextProfileEditorView` 编辑面板。5 语种 i18n。
- `2.1.0-rc2`：清理 v2.0.0-rc1 产品收敛后遗留的 3 个废测试。`EmailRemoteImageBlockingTests.swift` 与 `EmailTranslateStripTests.swift` 整文件删除（引用已不存在的 `EmailBodyWebViewRepresentable.stripRemoteImageSources` / `EmailViewModel.stripHTMLTagsForTranslate`），`MeetingRichDocTests.swift` 顶部 6 个引用已删 `decideRichDocTrigger` 的用例删除，保留下方 Markdown / `AIScenario` 4 个仍然有效的用例。`fastvTests` 目录里不再有 `#if false` 临时屏蔽段。
- `2.1.0-rc1`：竞品调研驱动的首批补齐。
  - **触发方式三模式**：原 push-to-talk 之外新增 toggle（按一下开/再按一下关）与 hybrid（短按切换 / 长按 ≥ 0.25s 退化为 PTT）。引入独立 `HotkeyTriggerStateMachine`（`fastv/Services/HotkeyTriggerStateMachine.swift`），把"物理按键 press/release"翻译为"有效录音 start/stop"，FN / Control / 普通键三条检测路径统一走 `dispatchRawPress` / `dispatchRawRelease`。设置 → 语音输入与快捷键 segmented 实时切换，5 语种 i18n。默认仍为 `pushToTalk` 与历史版本一致。
  - **术语包**：`CorrectionCategory` 加 `.terminology`；`CommonMistakeManager.applyCorrections` 中术语条目优先于一般错字（`getSortedMistakes` 排序时 terminology 在前），且大小写不敏感（regex `.caseInsensitive`）。`CommonMistakeManagementView` 顶部新增「错字纠正 / 术语包」分段，添加对话框在术语模式下自动写 `.terminology` 分类。5 语种 i18n。
  - 新增单测：`HotkeyTriggerStateMachineTests`（三模式状态机）、`TerminologyCorrectionTests`（术语优先 + 大小写命中）。
- `2.0.0-rc14`：CTC 去重改为标准保守流程。启用时先合并连续重复帧，再移除 blank token，尽量保留「谢谢」「我看看」「100」等 blank 分隔的正常重复；设置页文案改为实验性保守去重，并补充单测覆盖叠词与连续数字。
- `2.0.0-rc13`：设置窗口底部移除版本号 footer，避免版本号压在底部分隔线上；版本信息保留在「数据与其他」→「关于」弹窗中。
- `2.0.0-rc12`：语音输入法作为唯一主功能固定启用。设置页移除「启用语音输入法」开关，历史版本保存过关闭状态的用户升级后会自动恢复启用，快捷键注册不再依赖该旧开关。
- `2.0.0-rc11`：主窗口默认皮肤改为「淡雅雾林」。未设置过界面皮肤的新用户默认进入该风格，已手动选择过皮肤的用户保持原选择不变。
- `2.0.0-rc10`：修主窗口启动被语音模型预加载拖慢的问题。主窗口先显示并完成快捷键初始化，ONNX 语音模型延后 1.5 秒静默预热；启动预热优先级从 `.userInitiated` 降为 `.utility`，按下语音快捷键时仍保留即时预热路径。
- `2.0.0-rc9`：主窗口新增界面皮肤选择器，提供系统默认、淡雅雾林、水墨宣纸、科幻光栅、午夜岩蓝、极光暗夜、熔火石墨 7 套风格；主窗口背景、输入区、统计卡片、历史列表即时换肤。深色风格使用专门的浅色文字 token，并补齐中 / 英 / 日 / 韩 / 粤 5 语言文案。
- `2.0.0-rc8`：工程身份收尾到 `musetype`。Xcode app target、共享 scheme、test plan、CocoaPods target、测试宿主路径、`PRODUCT_NAME`、主 Bundle ID、构建/打包脚本产物名统一迁移，编译产物改为 `musetype.app` / `musetype.dmg`；单测导入同步为 `@testable import musetype`。
- `2.0.0-rc7`：回滚 rc6 的 ONNX `IntraOp=1` 实验。`ONNXRuntimeWrapper.numThreads` 恢复 `max(4, activeProcessorCount)`，删 `intraOpNumThreads` 常量。rc5 关掉的二次拼接保留。
- `2.0.0-rc6`：实验性把 ONNX `SetIntraOpNumThreads` 从 `max(4, activeProcessorCount)` 改为 `1`，验证「多 ONNX 推理互抢线程」假设。注意 IntraOp 控制单次推理内部并行，不是 session 并发，理论上单次推理时间会数倍上升。常量 `ONNXRuntimeWrapper.intraOpNumThreads` 提到类顶部方便一行回滚。
- `2.0.0-rc5`：关掉 AI 模式下的「二次拼接转写」。原机制在录音中累计 ≥3 段后会把音频合并再跑一遍 ONNX 提准，但它和前台分段转写抢 ONNX session，让分段感觉变慢；AI 模式本来就有 AI Polish 文本兜底，边际收益不值这个 CPU。新增 `enableBatchRefinementTranscription = false` 编译开关 short-circuit 掉触发点，相关代码（scheduleBatchRefinementTranscription / runBatchRefinementTranscription / partitionSegmentsForBatchRefinement）保留以备 A/B 或回滚。普通快捷键走实时插入分支，本就不触发，不受影响。
- `2.0.0-rc4`：去掉主窗口左右分栏。轻语收敛为纯语音输入工具后，左侧 160pt 的「功能」侧栏只剩 `voiceInput` 一个孤零零的入口，视觉负担大于信息密度。`ContentView` 直接渲染 `VoiceInputView` + 齿轮 toolbar + 设置 sheet，主窗口 minSize 720×520 → 560×520，删除 `SidebarItem` / `SidebarItemRow` 以及 `HSplitView` 结构。
- `1.4.3-rc9`：改名遗留收尾 + 邮件点开真正变已读。(1) 5 个 `Localizable.strings`（en/zh-Hans/ja/ko/yue）的 `app.name` 与所有 `onboarding.welcome` / `welcome.title` / 权限引导文案，外加 5 个 `InfoPlist.strings` 的 `CFBundleDisplayName`，外加 `pbxproj` 里 `INFOPLIST_KEY_CFBundleDisplayName` + 三段权限描述，一次性全部统一为 `QEcho`（en）/ `轻语`（zh-Hans/ja/ko/yue）。当时为避免 TCC 权限失效暂未改工程身份；`2.0.0-rc8` 已完成工程身份迁移。(2) `EmailViewModel.markAsRead` 改成乐观更新：先把 isRead=true 写进 EmailStore（UI 立即变已读），再异步走 IMAP STORE \Seen，IMAP 失败只记日志不回滚本地，依赖 `EmailStore.addMessages` 的 `isRead = server ? server : existing` OR-merge 兜底保住本地读态。
- `1.4.3-rc8`：邮件签名编辑器三连改造：(1) 布局从 `Form` 重构为 `ScrollView + VStack`，可用变量从两列稀疏卡片改为 `LazyVGrid` adaptive 紧凑芯片，4 行 footer 折叠到 `DisclosureGroup`，窗体 `minHeight` 600 → 520；(2) 引入 `SignatureEditorController` + 自定义 `SignatureTextEditor`(NSViewRepresentable 包 NSTextView)，变量芯片点击走 `replaceCharacters(in: selectedRange, with:)` 插入到光标位置，支持 Undo，光标自动推到插入末尾；(3) 内置签名样式从 11 套扩到 17 套，新增「精致样式」分组（品牌卡片 / 左色条 / 暖色线条 / 渐变玻璃 / 蒙德里安 / 黑白胶囊）。HTML 编辑时 NSTextView 用等宽字体。
- `1.4.3-rc7`：修「已发送(本地)」虚拟文件夹被后台同步无差别 IMAP `selectFolder` 触发 NON_EXISTANT_FOLDER（错码 33）的告警刷屏，连带修「点开本地已发送邮件不被标已读」（IMAP 抛错导致 ViewModel.markAsRead 走 catch 分支，本地 `isRead = true` 写库被跳过）。`EmailFolder` 加 `isLocal` 计算属性（以 `path == "__LocalSent__"` 判定）；`EmailService` 全部 IMAP 入口（sync/markAsRead/delete/star/move/fetchBody/fetchRaw/downloadAttachment/search）对本地文件夹短路；`EmailViewModel.startBackgroundSyncTask` 循环顶部 `if folder.isLocal { continue }` 双保险。
- `1.4.3-rc6`：消掉 Xcode runtime 的 `mailstream_cfstream.c:912` 优先级反转告警。libetpan CFStream runloop 跑在 Default QoS，调用线程被钉到 UserInitiated 时会触发 "User-initiated waiting on a lower QoS thread"。`LibEtPanWrapper.m` 的 `ensureUserInitiatedQoS` 函数体改为 `QOS_CLASS_UTILITY`；`EmailService.swift` 中 16 处包 IMAP/SMTP 同步调用的 `Task.detached(priority: .userInitiated)` 全部降为 `.utility`（已存在的 `.background` 后台同步保持不动）。
- `1.4.3-rc5`：rc4 的「正文加载失败 + 重试按钮」收尾。重试按钮先 `loadFolders` 再 `loadMessageBody`，按钮行为对得上文案；`loadMessageBody` 在 folder 解析失败后扫 `EmailStore.messages` 找同账号同 messageId 的副本借用正文（覆盖 Gmail INBOX + All Mail 双份场景），避免 `folder_id` 被 `ON DELETE SET NULL` 清空后整封邮件死锁。
- `1.4.3-rc4`：修邮件正文「正在加载正文...」永远转圈的 bug — 两条卡死路径同时堵：(1)「所有邮件」聚合视图 picked 到 ViewModel.folders 没缓存的文件夹时，原本静默 return 不写状态，现在先到 `EmailStore.accounts` 全量文件夹兜底再找，找不到才写失败态；(2) `fetchMessageBody` 加 45s 超时（`withThrowingTaskGroup` + 计时子任务），超时抛 `EmailServiceError.timedOut`。新增 `bodyLoadFailures` 字典与 `retryLoadMessageBody`，UI 失败态展示橙色三角 + 错误原因 + 重试按钮。
- `1.4.3-rc3`：修翻译时 CSS 被当正文翻译的 bug — `<style>` / `<script>` / `<head>` / 注释 / DOCTYPE 标签整段（含内容）剥离；数字字符引用还原；空白压缩。新增 14 个翻译剥离单测。
- `1.4.3-rc2`：自查 + 单测 + 补漏。给 stripRemoteImageSources 写 21 个单测一次跑挂 13 个，逼出隐私拦截的覆盖盲区，补：无引号 src / `<picture><source>` / `<input type=image>` / `<video poster>` / `<iframe>` / `<embed>` / `<object>` / `<link rel=stylesheet>` / `background:url 短写法` / `<style>` 内 `@import` 与 url(http) 全部挡掉；早退优化（无 http 直接返回）。延迟标读边界补全（selectAccount 取消）；IDLE statuses 删账号时清。
- `1.4.3-rc1`：邮件隐私加固两件套。延迟标已读（默认 3 秒，可调 1/3/5/10/立即/仅手动），换邮件自动取消，杜绝键盘浏览时一路误标；真正挡远程图片 + 追踪像素 —— 注入 HTML 前把外链 `<img src>` / `srcset` 改名为 `data-original-src`，WebKit 不再发起请求，1x1 透明追踪像素失效；其余图片显示"🖼 图片已被隐私保护挡住"占位框，点"显示图片"重新注入后图片正常加载。
- `1.4.2-rc4`：修「所有邮件」启动几秒后列表突然只剩 2 封的 bug。aggregator 改走 DB 直查（新增 `EmailStore.fetchAggregateMessagesFromDatabase`），列表与侧栏数字同源，IMAP 同步 / IDLE 推送 / 后台任务怎么折腾内存 dict 都不会再让列表变少。
- `1.4.2-rc3`：修「所有邮件」侧栏数字与列表不一致（14 vs 2）—— `showAllMessages` 现在先调 `EmailStore.loadAllFoldersForAggregateView` 把账号下所有非 spam/trash/drafts 文件夹从 DB 并发加载进内存，再 aggregator；顺带刷新各 folder 的 message 数缓存。主菜单侧边栏 tab 的 icon 左 padding 从 6 → 14，紫色选中竖条与 icon 之间留出视觉呼吸感。
- `1.4.2-rc2`：复审本轮 IDLE / 附件 / 移动改动并修 P0/P1。IDLE 取消路径补 DONE 再 disconnect；onNewMessage 改 NotificationCenter（修跨 actor 数据竞争 + 多 VM 兼容）；服务器不支持 IDLE 时停止 runLoop 不反复重连；spam / restore 合并到 moveMessageInMemory 单次写库；移动保留 uid；MIME 解析跳过 preamble / epilogue；附件解码降级到 isoLatin1 + 文件名白名单安全化；大邮件截断时附件元信息走全量解析。同时把 UI 推到"酷炫"档：邮件详情 hero header 渐变玻璃卡片、列表行选中竖条 + 蓝点 + chip 角标、toolbar IDLE 状态徽章带呼吸光晕。
- `1.4.2-rc1`：邮件 IMAP IDLE 长连接（默认账号 INBOX 收到新邮件立即推送刷新，25 分钟续期 + 异常指数退避重连）；附件按 MIME part 真实下载（IMAP `BODY.PEEK[<part>]`，按 `Content-Transfer-Encoding` 解码，老数据有 filename 匹配回退）；邮件归档 / 移动 / 标记垃圾 / 取消垃圾后立即从源文件夹移除并加入目标文件夹（新增 `EmailStore.moveMessageInMemory`），不再等下次同步。
- `1.4.1-rc1`：邮件 IMAP 操作真实现（标星 / 取消标星 / 删除 / 移动走 LibEtPan 真命令，含 COPY+EXPUNGE 模拟 MOVE 与中文文件夹 Modified UTF-7 编码）；新增搜索 / 加载 generation 序列号校验，旧任务不再覆盖新文件夹/新搜索词的 UI 结果；新增超大邮件正文保护（>10MB 截断 + UI 提示横幅）；EmailViewModel 按 AIPolish / Translate / Compose 三段拆为 extension 文件，主文件 3302 → 2443 行脱离 CLAUDE.md 3000 红线。
- `1.4.0-rc4`：邮件可靠性加固。`EmailService.backgroundSyncTasks` 全部访问改走带 NSLock 的 helper（修复多账号并发同步可能崩溃 / 泄漏 Task 句柄的隐患）；删除账号时同步取消该账号的后台同步任务；AI 翻译 / 排版优化的取消路径不再覆写已切回的原文缓存；`sendMessage` 与正文合并日志去除收件人 / 主题 / 附件名等明文敏感信息。
- `1.4.0-rc3`：邮件详情新增 AI 翻译按钮（点一次译为中文，再点切回原文，译文按消息 id 缓存）；新增 docs/code-review-2026-06.md 体检报告；清理 5 处死代码 + 4 个废枚举 + 3 个 .backup 文件，并加固 aiScenarioBindings 解码容错。
- `1.4.0-rc2`：修复工具栏齿轮设置按钮的焦点圈外观问题（`.focusable(false)`）。
- `1.4.0-rc1`：会议记录新增「实时图文文档」面板，录音过程中 AI 流式输出结构化 Markdown，支持表格、勾选框、mermaid 思维导图；AI 设置新增「会议转写修订」与「会议图文文档」两个独立场景，可分别绑定不同 provider / 模型；统一新增流式（SSE）调用能力，覆盖 OpenAI 兼容、Claude、Gemini、DashScope、Ollama 等协议。
- `1.3.0-rc6`：优化语音输入响应速度，快捷键按下即预热识别模型，降低录音缓冲延迟，并复用 token 映射减少每次转写的固定开销。
- `1.3.0-rc5`：修复单元测试宿主退出时 ONNX 语音模型预加载仍在后台初始化导致的崩溃提示，并为启动预加载增加防重入保护。
- `1.3.0-rc4`：修复内存监控阈值误判与后台持久化并发隐患，同步测试 target 版本配置，提升长期运行稳定性。
- `1.3.0-rc3`：新增共享测试 scheme、test plan 和命令行单测脚本，并补齐测试 target 依赖搜索路径，让单元测试可在命令行/CI 稳定发现、构建和执行。
- `1.3.0-rc2`：补充语音回改核心规则测试，并收敛语音输入相关日志中的用户文本输出。
- `1.3.0-rc1`：新增 AI 上下文回改最近一句，支持按标点和换行识别回改范围。
