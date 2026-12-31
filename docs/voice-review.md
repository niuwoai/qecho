# 疑似识别错误分享

轻语 2.11.0-rc1 · 本地验证

## 选择与撤回

- 新装和升级首次前台使用时预选分享，用户确认后从下一次录音生效。未确认、关闭或后台启动时不会自动授权。退出引导时不回溯采样。切到仅本机时同时关掉分享，之后可在「隐私与存储」独立设置。
- 分享会把候选短句发给 some.im 及其文本模型。命中时自动上传目标附近的音频、片段文字、语言、模型与版本。授权的审核人员可试听校对，录音可能包括旁人声音。最多保留 30 天，不自动训练或发布术语。
- 「输入历史 → 录音记录 → 语音上报记录」或「隐私与存储 → 语音上报记录」可逐条撤回。关闭分享会取消进行中的任务，已上传的内容需另行撤回。未确认送达的记录也支持撤回。删除本地历史不删除远端报告。

## 采样条件

中文、粤语和自动检测模式参与采样。仅处理当前会话的新录音，临时 PCM 上限 180 秒。开启整段或智能分段均沿用本次识别的帧位置。不读取焦点输入框、既有录音、会议、STT API 或外部应用数据。

本地使用内嵌输入法词表、已启用术语和别名屏蔽已知区间，跳过含敏感模式的录音。模式匹配无法保证发现所有个人信息。词表不可用、无法完整对齐、重叠拼接缺少锚点或切片覆盖整段录音时跳过。

内存中按最近 200 次有效口述统计，单次最多观察 512 个候选。相同句子去重，至少两句才计分。重复每增加一句加 20 分，最多 60 分。左右语境均变化加 25 分，两次及以上局部 AI 改写一致加 15 分。每轮只送一个候选，60 分优先，45–59 分每天最多上传一段。总计每天最多 5 段，同词去重。尝试上传即占额度，撤回不恢复额度。退出或关闭分享会清空句子统计。

## 传输与校验

- `POST /api/v1/public/qecho/anomalies/detect` 发不超过 120 个 Unicode 码点的短句和候选区间。只接受自己提交的候选 ID，目标位置不由远端指定。
- `POST /api/v1/public/qecho/anomalies/reports` 上传 16 kHz 单声道 16 位 PCM WAV 和元数据。目标前后各预留约 600 毫秒，总长不超过 6 秒。撤回凭证在发送前写入本机钥匙串，写入失败不上传。
- `DELETE /api/v1/public/qecho/anomalies/reports/{report_id}` 用该条回执撤回。客户端仅保存报告编号、日期、确认状态与独立的日配额记录。令牌不进偏好设置、源码或日志。

## 本地回归

执行 `scripts/run_unit_tests.sh`。如已安装模型并具备项目合成语料，设置 `TEST_RUNNER_QECHO_ASR_FIXTURE_DIR`，其中的 `05_terms.wav` 包含「模型推理」。测试重识别从原始音频中截取的片段。没有语料时跳过该项。

跨项目联调先按 muchtoken 的 `docs/qecho.md` 启动隔离测试服务，等待其就绪，再运行下方命令。端口需与 Go 测试一致。该测试只连接回环地址，构造模拟峰值和合成 PCM，不读真实录音。

```sh
TEST_RUNNER_QECHO_REVIEW_PORT=49761 xcodebuild test -project fastv.xcodeproj -scheme musetype -configuration Debug -derivedDataPath .derivedData/UnitTests -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO -only-testing:fastvTests/VoiceReviewTests
```
