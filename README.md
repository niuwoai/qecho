# 轻语 QEcho · macOS 语音输入与中文输入法

按住快捷键说话，松开后由本机识别并插入文字。可选用 some.im 校正错字、补充标点或分段整理。

> v2.0.0 起，妙打收敛为**纯语音输入工具**；邮箱、视频、Todo 等历史产品线已不在主线。
>
> 当前正式版 **v2.10.0**，本地验证版 **v2.11.0-rc1**。普通模式提供免费 AI 纠错，开发者模式保留自选服务和自定义提示词。

在「设置 → 关于 → 检查更新」可手动检查版本。新版轻语启动后会同步更新已安装的轻语输入法，保留启用状态和个人词库。首次安装仍可在「输入法与词库」中选择「安装并启用」。

## ✨ 核心功能

### 🎤 语音输入（本地、低延迟）
- 2.10.0 在日语为首选语言的 Mac 上首次启动时，默认使用日文界面和日语听写。升级保留原设置。可在「设置 → 语音输入 → 识别语言」选择日语或自动检测。授予辅助功能权限并开启全局快捷键后，可以保留系统日文键盘。
- 首次引导预选「每次语音」，确认开启后才联网纠错。2.11.0-rc1 另提供[分享疑似识别错误](docs/voice-review.md)，单独确认后会发送候选短句及命中录音，供人工校对。只在本机处理时请关闭这两项。
- 默认按 `Fn` 录音，选择「仅 AI 快捷键」后可用 `Control + Fn` 触发 AI 校正。
- **触发方式三选**（v2.1.0 新增）：
  - `按住录音 Push-to-Talk`（默认，按下开始、松开结束）
  - `按一下切换 Toggle`（按一次开/再按一次关，适合长段口述）
  - `混合 Hybrid`（短按 = 切换、长按 ≥ 0.25s = 按住录音）
- **智能分段**：可选。优先在停顿处识别，连续口述时也会在本机提前转写。普通语音逐段插入，AI 校正等松键后统一做一次
- **多语言**：中文 / 英文 / 日文 / 韩文 / 粤语，本地 [SenseVoice-Small](https://github.com/alibaba-damo-academy/FunASR) ONNX 推理
- **菜单栏常驻**：四态徽章（闲置 / 录音 / 转写 / AI 优化），可选「跟随光标」悬浮指示器

### 🧠 术语包（v2.1.0 新增）
专有名词、产品名、技术术语优先生效且**大小写不敏感**。说「open ai」也能输出「OpenAI」，说「k8s」直接拼成「Kubernetes」。

### 🎯 开发者模式下的应用规则
按**前台 App / 浏览器 URL**自动切换 AI 后处理 prompt 模板。出厂内置 4 套预设：

| 场景 | 触发条件 | 效果 |
|---|---|---|
| 邮件正式 | Mail / Outlook / Spark / `*mail.google.com/*` | 加敬语、拆段、书面化 |
| Slack | slackmacgap / `*.slack.com/*` | 简短、加 - 项目符号 / 代码块 |
| IM 口语 | 微信 / Discord / Telegram / WhatsApp | 保留语气、不硬塞书面语 |
| 代码 / IDE | Xcode / VS Code / Cursor / JetBrains | 默认 `// ` 开头的英文注释 |

支持自定义场景，三种匹配规则（bundleId / URL 通配 / App 名 contains）任意组合。

### 🤖 AI 后处理（可选）
在「语音输入」选择「仅 AI 快捷键」或「每次语音」即可开启。普通模式从 some.im 和 og.niuwoai.com 两个服务入口中选择一个，只提交一次待校正文字和整理选项。校正前后文字加密保存 30 天，运营管理员可查看。服务不可用时保留本机结果。关闭文字纠错不改变独立的录音分享设置。

在「隐私与存储」开启开发者模式后，可改用 Ollama 或自选服务，管理模型、提示词和应用规则。两种模式分别保存触发方式，升级时原有配置留在开发者模式。

## 🚀 快速开始

### 1. 安装
从 [GitHub Releases](https://github.com/xurenlu/fastv/releases) 下载，或从源码编译：

```bash
git clone https://github.com/xurenlu/fastv.git
cd fastv
open fastv.xcodeproj
```

### 2. 准备语音输入

首次使用时下载一次[本地语音模型](https://img.niuwoai.com/models/sensevoice-small/model.int8.onnx)（约 241 MB）。从 2.9.0 起，在欢迎页点「下载语音模型」即可，已有模型会自动检查并加载。

- **麦克风**用于录音。在引导中点「打开辅助功能设置」，为轻语打开开关。授权后轻语会自动检查全局快捷键是否可用。
- 如果只想在轻语输入法下使用 Fn，点「改用轻语输入法」，按提示安装并启用，再从屏幕右上角的输入法菜单中选择「轻语输入法」。找不到时，点「打开系统输入法设置」检查输入法列表。
- 免费 AI 纠错无需配置服务或密钥。需要自动分段、列出要点时，可同时开启「结构化整理」。确认前不会发送文字，关闭开关即可仅在本机转写。

### 3. 使用
1. 在任意 App 的输入框点一下（让光标进去）
2. 按下默认快捷键 `Fn` 开始说话
3. 松开 → 文字自动落到光标位置

按键习惯和 AI 校正可在「设置 → 语音输入」调整。

## 🎛️ 设置入口

| 入口 | 功能 |
|---|---|
| 语音输入 | 快捷键、AI 校正、识别语言、本机纠错规则、模型下载和悬浮指示器 |
| 输入历史 | 转写记录、AI 校正对照和本机音频素材 |
| 隐私与存储 | 本地保留策略、异常语音分享与撤回、[性能报告](docs/PERFORMANCE_REPORTS.md)和开发者模式 |
| 开发者模式下的额外页面 | AI 文本处理、AI Provider 管理和 stdio MCP |

## 🔌 STT API（独立子项目）

把语音转文字能力暴露成 HTTP / WebSocket 接口，供外部系统集成：

```bash
cd stt-api && pip install -r requirements.txt && python stt_api.py --port 50002
```

详见 [stt-api/README.md](stt-api/README.md)。

## 🛠️ 技术栈

| 层 | 技术 |
|---|---|
| 平台 | macOS 14.6+（开发 / 测试在 macOS 26） |
| 语言 | Swift 5.9+，部分 Python（STT API） |
| UI | SwiftUI + AppKit 桥接（菜单栏、全局热键、悬浮窗口） |
| 音频 | AVFoundation、Accelerate |
| ASR | [SenseVoice-Small](https://github.com/alibaba-damo-academy/FunASR) ONNX，本地推理 |
| 特征提取 | [Kaldi Native FBank](https://github.com/kaldi-asr/kaldi) |
| 上下文 | NSWorkspace + AX（前台 App / 浏览器 URL / 文本 caret） |

### 关键文件速查
- `fastv/Services/GlobalShortcutMonitor.swift` + `fastv/Services/HotkeyTriggerStateMachine.swift` — 全局快捷键监听 + 三模式触发状态机
- `fastv/Services/AppContextResolver.swift` + `fastv/Models/ContextProfileManager.swift` — Power Mode 上下文路由
- `fastv/Models/CommonMistakeManager.swift` — 术语包 + 错字纠正管线
- `fastv/Views/WaveformView.swift` + `fastv/Services/CursorPositionLocator.swift` — 悬浮指示器 + 跟随光标
- `fastv/Services/OllamaService.swift` + `fastv/Services/AIServiceAdapter.swift` — AI Provider 适配层
- `fastv/Services/SpeechTranscriber.swift` — SenseVoice ONNX 推理入口

## 📦 测试

```bash
bash scripts/run_unit_tests.sh
```

当前共 **45 个单测 / 6 个 suite**，覆盖：热键状态机、术语包优先级与大小写命中、中英混合术语内置规则、同 App 短上下文截断、ContextProfile 匹配优先级与占位符渲染、CursorPositionLocator clamp 数学、AIScenario 与 Markdown 解析等。

## 🧩 依赖与致谢

- [Microsoft ONNX Runtime](https://github.com/microsoft/onnxruntime) — MIT，本地 ONNX 推理
- [SenseVoice (FunASR)](https://github.com/alibaba-damo-academy/FunASR) — Apache 2.0，多语种 ASR 模型
- [Kaldi Native FBank](https://github.com/kaldi-asr/kaldi) — Apache 2.0，音频特征提取
- Apple Swift / SwiftUI / Accessibility

## 📚 相关文章 / 文档

- [从零到一：打造一款高效的语音转文字输入法](https://83d.me/2025/11/22/voice-input-method-from-scratch) — 技术选型、ONNX 集成、特征提取、标点支持
- [语音转写「又快又准」策略实现详解](docs/语音转写快准策略实现详解.md) — 双路径并行 / 动态规划分批 / 松键合并
- [CHANGELOG.md](CHANGELOG.md) — 全部版本变更
- [product-overview.md](product-overview.md) — 设计思路 + 功能清单 + 未完成项

## 🗺️ Roadmap（短期）

- **Batch 4 — 语音指令编辑**（计划中）：在现有「修改 / 润色 / 重写最近一句」基础上扩展「删掉这句 / 换行 / 加粗这段 / 撤销」等编辑指令，对标 Wispr Flow Command Mode

## 📄 协议

MIT。详见 [LICENSE](LICENSE)。

## 🤝 反馈

- Issues：https://github.com/xurenlu/fastv/issues
- 博客：https://83d.me

---

**项目身份说明**：仓库名仍是 `fastv`（向后兼容历史链接）；应用产品名与 Bundle 已迁移到 **MuseType / 妙打**（v2.0.0-rc8 起）。
