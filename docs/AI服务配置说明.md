# AI Provider 配置说明

## 概述

轻语（QEcho）现在收敛为专注语音输入法与系统输入法的工具：

- **AI Provider 管理**已提升为设置左侧一级菜单（设置 → **AI Provider 管理**），集中维护各个供应商的连接、鉴权、协议探测与可用模型列表。
- 在 **设置 → AI 文本处理 → 触发与服务** 中，可直接选择当前用于语音转录校正的 **AI Provider** 与 **语音校正模型**（支持从已保存/拉取的模型列表下拉切换、行内一键刷新模型、或自定义输入模型 ID），语音输入优化、上下文回改与设置页测试统一使用该选定配置。

## 支持的协议与 Provider 类型

### 标准远端协议（四协议 Tabs）

新建或编辑远端 Provider 时，表单顶部提供四个协议 Tab（参照 Magpie 供应商表单）：

1. **OpenAI 兼容（Chat Completions）** — `POST {base}/chat/completions`，默认地址 `https://api.openai.com/v1`，`Authorization: Bearer <key>`
2. **OpenAI Responses** — `POST {base}/responses`，默认地址 `https://api.openai.com/v1`，`Authorization: Bearer <key>`（运行时同步支持非流式与 SSE 流式解析）
3. **Anthropic 兼容** — `POST {root}/v1/messages`，默认根地址 `https://api.anthropic.com`，`x-api-key` + `anthropic-version: 2023-06-01`
4. **Gemini 兼容** — `POST {base}/models/{model}:generateContent`，默认地址 `https://generativelanguage.googleapis.com/v1beta`，`x-goog-api-key`

切换协议 Tab 时会自动改写当前输入框里的 Base URL（例如 `/v1` ↔ `/v1beta` ↔ 根地址）。

### 本地与网关 Provider

- **Ollama（本地）** — 默认 `http://127.0.0.1:11434`，无需 API Key；编辑页保留已下载模型与模型库一键下载流（`pullModel`）
- **Magpie（本地网关）** — 默认 `http://127.0.0.1:3425/v1`，支持快速调整网关端口（默认 3425）、拉取可用模型与四协议探测

### 兼容旧版专用协议

已保存的 DashScope、智谱 AI、MiniMax（国内/国际）、Azure OpenAI、Some.IM、OpenRouter、自定义等历史 Provider 在升级后**完全保留原协议与端点路径**，避免破坏既有配置；如需切换为标准四协议，可在编辑页手动点击「转为标准协议」。

## 配置与探测流程

在「AI Provider 管理」中新建或编辑 Provider 时，所有检测动作均基于**表单当前内容即测即所得**，不会在保存前修改本地持久化配置：

1. **填写基础信息**：输入名称、选择协议 Tab、填写 Base URL 与 API Key。
2. **检查端点**：向当前协议对应的 `/models` 接口发轻量 GET（8 秒超时），明确区分「端点可达且认证通过（2xx）」、「端点可达但鉴权/参数异常（400/401/403）」与「不可达/超时」。
3. **检测协议（Detect Protocols）**：并发向 OpenAI 兼容、OpenAI Responses、Anthropic 兼容、Gemini 兼容发送最小探测请求（16 token，20 秒超时），逐行展示各协议实际 Base URL、✓/✗、耗时或错误详情；若有可用协议，可点「使用检测结果」一键回填协议 Tab 与规范化 Base URL。
4. **获取模型**：按当前协议拉取供应商模型列表（OpenAI 系 `/models`、Anthropic `/v1/models`、Gemini `/models?pageSize=1000` 并过滤支持 `generateContent` 的模型），支持搜索过滤、全选/全不选，点击任意模型即可设为默认模型。
5. **测试模型**：对勾选及当前输入的模型逐个发最小请求测试（并发 ≤ 4，上限 30 个），在模型标签上以绿/红点标记状态并悬停查看失败原因；支持「只保留可用」一键取消勾选失败模型。
6. **保存并设为默认**：勾选「设为默认 Provider」后保存，或在列表行点击星标设为默认。

## 升级迁移说明

- 从旧版本升级时，如果曾经在「服务与模型配置」里为「语音输入优化」绑定过特定服务（含自定义模型或超时），首次启动会自动将该服务晋升为默认 Provider 并保留模型与超时覆盖，随后清理旧的场景绑定键。
- 如将版本降级到更早的旧版，且当前默认 Provider 使用了新版新增的 `OpenAI Responses` 协议，建议降级前先切回 `OpenAI 兼容` 协议。
