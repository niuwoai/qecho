# 轻语安装统计

在首次引导或升级窗口中单独预选。确认前不生成统计标识或发送事件。复用主程序的匿名 HTTPS 会话，目标为 og.niuwoai.com 上的 some.im 统计服务。标识与性能诊断、录音校对、账号无关联。用户可在「隐私与存储」关闭和删除。

- `POST /api/v1/public/telemetry/qecho/events` 只接收随机 UUID v4 的 install_id 和 events。每个事件仅包含 day（UTC 日期）、version、name。回执要求 code 为 0、data.stored 为 true。失败时本机保留最近 8 个 UTC 日的待发事件。
- `first_open` 是未检测到旧版使用迹象的主程序首次参与。已完成过引导、已有组件、曾拒绝分享或首次记录已超过补报期时计入 `existing`。两类互斥。重启、版本变化不会重复计入。卸载后重置本机设置或删除后重新参与可能产生新标识。
- `ime_installed` 为首次确认本机存在输入法组件，包含既有安装。组件已启用时还记录 `ime_enabled`。`active` 表示前台使用，`upgrade` 表示版本变化，`dictation` 表示当日有非空听写结果。后四项每天每安装每项最多一次。静默启动本身不计活跃。
- `POST /api/v1/public/telemetry/qecho/forget` 仅提交 install_id，请求删除后立即停发，收到 data.deleted 确认才清理本机标识。失败时保留重试入口。服务端仅存分域哈希，删除后保留 8 天防重放标记。累计统计所需的参与和组件首次记录保留至删除，其他日事件保留 120 天。
- 运营管理员通过 `/admin/qecho-growth` 查看 `GET /api/v1/admin/telemetry/qecho` 的聚合。活跃为窗口内有任意事件的安装数。留存为最近 30 个已到期首启日的指定日回访数除以对应首启数。计数受同意率、自报、离线和删除影响，无法代表下载量、独立自然人数或当前在装量。

### 本地验证

仅在测试环境提供 QECHO_TEST_SOCKET 和 QECHO_USAGE_PORT 启动服务端 TestQEchoDatabase。等待 usage bridge ready 后设置相同的 TEST_RUNNER_QECHO_USAGE_PORT 运行 InstallationStatsTests。测试只连接回环地址，重复上传同一批合成事件、请求删除，再确认迟到请求被拒绝。
