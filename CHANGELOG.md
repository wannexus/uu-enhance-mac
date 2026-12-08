# Changelog

## 0.2.0 — 2026-12-08

### 修复：会员伪装「更新后失效」

- **叶子证书有效期**：`gen-certs.sh` 原先生成 3650 天证书，超过 Apple 强制的 825 天上限，
  系统判 `-67901 Certificate exceeds maximum temporal validity period`，App 内所有接口变成
  `SSLEOFError` /「无法连接至服务器」（`curl` 与 Python 客户端却正常，极具迷惑性）。
  现在叶子签 397 天，CA 根仍 3650 天；脚本检测到旧证书 >825 天会自动重生成。
- **会员权益缓存**：客户端把权益快照另存在钥匙串 `NTES-NRD-MAC#member_permission_cache_device_secret`。
  只改下行 JSON 不清缓存时，UI 显示 VIP 但 `MemberBenefit` 逐项为 false，切画质/帧率仍弹
  「免费领取 3 天 VIP」。抓包确认点击时**没有任何新请求**，判定纯本地。
  `member-spoof.sh start` 现在固定流程：`pkill` App → 删权益缓存 → 拉起 App；新增 `reset-cache` 子命令。
- **CA 信任判定**：`ca_trusted` 改为按 SHA-256 指纹比对（历史 CN 从 `UUEnhance Test CA` 变过，
  按名字匹配会把旧 CA 误判为已信任，导致新旧证书错配）。

### 改进

- `tools/mitm/mitm.py`
  - `limit.quality` 同时下发两套命名：`auto/general/speed/normal/highDefinition/high/blue/bluray/ultra/original`
  - `limit.fps` 放开到 165
  - 每个 feature 下发 `grant_type=1`（正式）与 `grant_type=2`（赠送）两条周期
  - `data` 为数组时不再抛 `AttributeError: 'list' object has no attribute 'get'`
  - 新增 `UUE_DUMP_HDRS=1` 落请求头到 `/tmp/uu-mitm/hdrs/`
- `src/apphook.m`：接管 `SMAppService` 的 `+mainAppService` / `+agentServiceWithPlistName:` /
  `+daemonServiceWithPlistName:` / `+loginItemServiceWithIdentifier:`，对返回实例所属的私有子类
  （`MainAppService` 等）补钩 `-status` / `-registerAndReturnError:`，此前只钩基类被子类覆盖。
- `src/nethook.m`：默认关闭，仅 `UUE_NET=log` 时装载自定义 `NSURLProtocol`（会弄坏 `URLSessionWebSocketTask`）。
- `src/diag.m`：`UUE_DIAG=1` 时记录 `NSError` 的 domain/code/userInfo 与 `Common.Error.*` 文案 key。
- 文档补画质/帧率门控的实测结论、客户端符号与证书坑；`README` 增加「已知问题」。

### 已知问题

- ad-hoc 重签后主界面仍有「错误码：1001」红条：`UURemoteDaemon`（root 常驻）按 teamID
  `PU9BNSBJW7` 校验 XPC 客户端（`Peer connection was rejected by the listener`），
  ad-hoc 与自签证书都过不了。实测不影响远控会话与会员伪装。

## 0.1.0 — 2026-12-05

- 首版：dylib 注入（headerpad 插 `LC_LOAD_DYLIB` + ad-hoc 重签）、离线 Mach-O 补丁工具链、
  运行时清点、`SecKeyVerifySignature` 补丁、本地 MITM 会员伪装、Clash 规则注入脚本。
