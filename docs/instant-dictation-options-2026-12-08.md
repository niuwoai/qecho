# 即时中文听写：尾延迟优化与模型选型

日期：2026-12-08

当前改动版本：2.6.0-rc8 / build 67。本文区分已实施的尾缓冲修改、已经查询的系统能力和尚未实施的替代引擎实验。

## 目标与约束

用户希望“说完立刻出字”，接受 1～2 GB 级模型文件和约 1 GB 内存占用。模型体积不是目标本身，运行峰值也不能从文件体积推导。约 1 GB 作为选型预算记录，最终以实际测量说明，不承诺候选均能满足。

既有产品选择保持：智能分段可选、默认关闭；关闭时不因停顿中途插入文字。真正流式计算可以在录音期间持续进行、松键后一次提交，不必强制开启停顿切段。

需要区分三种时刻：

1. 说话时可见的临时识别结果，后续可能修订。
2. 松键或再次按键停止后，识别器给出最终结果。
3. 目标 App 实际收到文字；键盘事件发送完成不等于已经确认宿主接收。

验收主指标是停止动作到最终上屏的 P50/P95，并同时报告最后音频到最终结果的耗时。不能用实时率 RTF、临时结果出现时间或纯模型 Run 耗时替代。

## 已确认的当前链路

SenseVoice int8 预热后的上一轮受控素材结果：短句完整转写约 0.08～0.11 秒，25 秒素材约 0.43 秒。此处是 2.6.0-rc7 的合成素材历史基线，不包含真实采音、停止录音、尾缓冲、AI 和跨 App 接收。

原来松键后默认固定补录 0.3 秒，再进行完整识别。它是确定存在的等待，但不能据此断言用户所有的慢都由它造成。

选型前检查的日常安装包为 2.6.0 / build 64。随后按用户要求完成本机试用安装：主 App 与输入法均为正式签名、已公证的 2.6.0-rc8 / build 67，已启动并保留原输入源选择；未更新线上分发。具体本机备份与回滚记录保存在被 Git 忽略的 `.derivedData/LocalTrial/installation-report.md`。

## 本轮已实施：抵扣确认的尾部静音

- `SilenceDetector` 独立累计连续收到的、低于绝对阈值的有效电平间隔，不复用包含相对音量下降的分段静音时长。
- 松键时只有最近回调仍有效、最近窗口全部符合绝对低电平，才允许抵扣已累计时间。配置仍限定最多补录多久，0 仍代表关闭尾缓冲。
- 相邻回调超过 0.1 秒、时钟回退、有声、非有限值、负电平或阈值边界值，都会拒绝抵扣或重新累计；恢复回调不会把断档时间补算进去。
- 默认十帧窗口是保守条件：最近仍含语音帧时保留完整尾缓冲。蓝牙或低频回调会更晚满足条件，因此不能承诺每次松键都省 300 毫秒。
- 关闭智能分段时仅安装电平观察器，不安装分段转写回调，自动分段触发阈值设为无穷大。同步和异步快捷键入口一致。
- 收尾捕获当前检测器，清理时校验对象身份，避免上一轮把下一轮检测器清空。本轮没有全面重构原有全局会话状态。

这项修改最多减少配置中的那段等待，不会让离线模型变成流式，也没有新增停止后自动追踪“未来是否还会说话”的能力。绝对电平是工程判定，真实轻声、噪声和蓝牙尾字保留仍需采音验收。

### 验证状态

- 旧版“是否静音就跳过”的尝试先后发生测试文件编译失败、结果包路径冲突和一项逻辑断言失败，均不能视为通过。
- 中间实现已通过 25 项测试、33 次执行；最终安全复核又补上相对静音、断档和默认窗口等边界。
- 最终完整相关 Release 回归：61 项测试、69 次执行全部通过，0 失败、0 跳过，含原有 6 段合成语音及金额严格预期。结果包为 `.derivedData/ASRLatency-Final-Results.xcresult`，实际构建版本为 2.6.0-rc8 / build 67。
- 此处新增时序验证使用可控时钟和合成电平；没有真实轻声/蓝牙尾字采音或跨 App 松键到上屏的延迟数据。本轮未下载替代模型、未调用外部识别；随后已完成正式签名、公证和本机试用安装，未进行对外发布。Git 提交状态以仓库记录为准。
- 独立静态复核未发现当前补丁新增的可证实问题；此结论不替代真实采音和端到端测速。

## 推荐候选

| 候选 | 计算方式 | 中文证据 | 文件和内存边界 | 定位 |
| --- | --- | --- | --- | --- |
| 当前 SenseVoice int8 | 整段/分段离线，一次前向 | 已跑本机合成普通话素材 | 已安装权重约 230 MiB；本轮未重测峰值 | 准确率及当前延迟基线 |
| Apple SpeechAnalyzer + SpeechTranscriber | 持续输入，可返回修订结果及最终结果 | 本机官方 API 确认可用、支持并已安装 `zh_CN` | 资产由系统管理，模型在应用进程之外；中文资产大小和整机峰值未知 | 第一优先流式对比候选，macOS 26+ 路径 |
| sherpa-onnx 流式 Zipformer 中英 | 保留编码器等流式状态的 Transducer | 官方列出中英及混合识别示例 | 推荐组合约 174M encoder + 14M decoder + 3.1M joiner，沿用页面 `ls -lh` 口径；峰值 RAM 未知 | 自包含、跨系统版本的第二候选 |
| sherpa-onnx 流式 Paraformer 中英 | 复用流式状态 | 官方中英流式模型说明 | INT8 两文件约 158M + 68M；FP32 约 607M + 218M；峰值未知 | 可与 Zipformer 做后续准确率对照 |
| WhisperKit large-v3-turbo | Core ML，但实时封装通常重转窗口，并非同一种有状态流式 | 上游多语言模型支持中文 | 量化目录名含 632MB，页面实际显示 646 MB；另有约 1.64 GB 目录；运行峰值未知 | 精度及 Apple 加速后端对照，不能直接承诺更快 |

文件大小是下载/磁盘量级，不是运行内存。Apple 模型在外进程运行，不能只看 App 的 RSS 宣称低于 1 GB；还要说明系统语音进程、共享内存及整机增量的测量方法。

更大的模型不必然更慢或更快，后端加速、量化、解码结构都会改变结果。对同一离线模型简单换更重权重通常增加负担，但 Core ML/ANE 的不同实现可能改变实际排序，仍需同机 A/B。

### 已完成的 Apple 本机能力查询

只执行 `isAvailable`、`supportedLocales`、`installedLocales` 和 `supportedLocale(equivalentTo:)`：

- `SpeechTranscriber.isAvailable = true`。
- `zh-CN` 的等价支持 locale 为 `zh_CN`，已安装列表包含 `zh_CN`。
- `DictationTranscriber` 同样支持且已安装 `zh_CN`，可作为兼容研究项。
- 未请求麦克风权限、未录制或读取用户音频、未下载模型资产，也未进行实际转写。

本机 SDK 确认存在 `.volatileResults`、`.fastResults` 和 `finalizeAndFinishThroughEndOfInput()`。本轮网页抓取未取得 `fastResults` 文档完整正文，因此不凭名称承诺其上下文、准确率或毫秒改善。

Apple 官方说明：临时结果可被修订；`isFinal` 为真的范围不再修订。结束时必须送完音频并结束输入序列，再等待定稿和结果消费。`finalizeAndFinishThroughEndOfInput()` 不等于立即返回，也不替调用方结束仍在生产的输入流。

### 流式模型不能沿用默认端点等待

sherpa 流式 Paraformer 页面示例包含 1.2/2.4 秒尾部静音端点规则。这是持续语音的自动分句配置，不应在明确松键停止后继续白等同一静音阈值。

按键停止应走明确的结束输入、尾部排空和最终结果路径；如模型要求补齐右上下文，按其接口处理，不能擅自裁掉尾音。具体分块、前瞻与收尾成本必须实测，不能把“流式”解释成零等待。

### 暂不优先

- Qwen3-ASR 等更大中文模型：值得做准确率研究，但本轮没有核验到官方 Mac 原生接入和约 1 GB 运行峰值保证；不能仅根据参数量或 CUDA/vLLM 吞吐来推荐作首选即时引擎。
- FluidAudio 的中文 Paraformer Core ML：是有价值的离线加速研究项，但厂商在不同芯片上的吞吐与内存不能外推为本机松键延迟；批量模型的滑窗调用也不能当作保留声学状态的原生流式。
- 英语专用 Distil-Whisper、Parakeet 的部分英语/欧洲语言模型：不能直接承担中文输入，应逐一核对实际版本的语言列表。

## 后续 A/B 原型：推荐但尚未实施

优先接入 Apple 流式路径，与当前 SenseVoice 进行同录音对比；保留现有引擎作为旧系统和不支持语言的回退。若 Apple 在中文准确率、最终尾延迟或资源上不达标，再接 sherpa 中英流式模型。

建议的原型边界：

1. 预热和能力检查提前完成，录音期间持续喂同一时间轴的音频；可在工具条展示临时结果，但不按停顿强制提交。
2. 明确停止动作结束本次输入，排空并等待最终结果，再走现有上屏接口；不把可修订文本冒充最终结果。
3. 原型普通语音不让 AI 润色阻塞首次提交；AI 仍按用户选定的专用模式处理，不能盲目覆盖等待期间已经编辑的宿主文本。
4. 每轮音频与任务归属明确，先处理跨 await 的会话隔离，再比较新引擎，避免拿现有交错风险污染结论。
5. 新引擎接入前更新模块边界与架构文档；本轮没有加入新语音框架、模型权重或网络服务。

### 验收建议

以约 200 毫秒级的热启动松键后定稿作为实验目标，不是已实现承诺。至少记录：

- 同一批普通话、中英术语、金额/编号、轻声尾字及长口述，分别统计内容 CER、关键字段正确率、尾字遗漏率。
- 松键到最终识别、松键到目标 App 实际文字的 P50/P95；临时首字延迟另列。
- 冷启动、热运行、长时间连续使用、系统负载和蓝牙设备分别统计。
- App 与系统语音进程的资源增量、峰值与测量口径；不能以文件大小代替。
- 人工参考稿独立于 AI，全部留在本机；未同意录音留存时只用合成/明确提供的素材，不上传私人音频。

## 官方资料

- [Apple WWDC25：SpeechAnalyzer、流式结果和系统资源](https://developer.apple.com/videos/play/wwdc2025/277/)
- [Apple SpeechTranscriber](https://developer.apple.com/documentation/speech/speechtranscriber)
- [Apple 最终化接口](https://developer.apple.com/documentation/speech/speechanalyzer/finalizeandfinishthroughendofinput())
- [Apple fastResults 页面](https://developer.apple.com/documentation/speech/speechtranscriber/reportingoption/fastresults)
- [sherpa-onnx 在线 Zipformer 模型](https://k2-fsa.github.io/sherpa/onnx/pretrained_models/online-transducer/zipformer-transducer-models.html)
- [Zipformer 中英源模型卡与授权](https://huggingface.co/csukuangfj/k2fsa-zipformer-chinese-english-mixed)
- [sherpa-onnx 在线 Paraformer 模型](https://k2-fsa.github.io/sherpa/onnx/pretrained_models/online-paraformer/paraformer-models.html)
- [sherpa-onnx macOS 支持](https://k2-fsa.github.io/sherpa/onnx/install/macos.html)
- [sherpa-onnx Swift 接口](https://github.com/k2-fsa/sherpa-onnx/blob/master/swift-api-examples/SherpaOnnx.swift)
- [WhisperKit turbo 量化目录](https://huggingface.co/argmaxinc/whisperkit-coreml/tree/main/openai_whisper-large-v3-v20240930_turbo_632MB)
- [WhisperKit turbo 普通目录](https://huggingface.co/argmaxinc/whisperkit-coreml/tree/main/openai_whisper-large-v3-v20240930_turbo)
- [Qwen3-ASR 官方项目](https://github.com/QwenLM/Qwen3-ASR)
- [FluidAudio 官方项目](https://github.com/FluidInference/FluidAudio)
