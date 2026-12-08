# macOS 会员伪装：实现说明与验证记录

## 结论
Mac 版会员档位**不在本地判定**，是 `GET /api/v1/user/info` 与 `GET /api/v1/member/entitlements`
两个接口下发的。本地快照是 CryptoKit AES-GCM 加密的（密钥派生没反推出来），
但**下行响应是明文 JSON**，所以在本地把它改掉就行 —— 不需要解密钥、不需要改机器码。

实现方式：本地 HTTPS 中间人（`tools/mitm/mitm.py`）+ Clash 规则把
`api.nrd.nie.163.com` 指到中间人 + 一次性的本地 CA（登录钥匙串）。

## 用法
```bash
bash scripts/member-spoof.sh start        # 起 MITM、注入 Clash 规则、清会员缓存、重开 App
bash scripts/member-spoof.sh status       # CA(指纹) / MITM / 规则 / 会员缓存 四行状态
bash scripts/member-spoof.sh reset-cache  # 只清会员权限缓存
bash scripts/member-spoof.sh stop         # 停 MITM、还原 Clash 配置
```

`start` 之后 App 的会员区出现 **VIP** 标；`stop` 后重开 App 回到免费档。

## 改写规则（tools/mitm/mitm.py）

### `/api/v1/user/info`
| 字段 | 改成 |
| --- | --- |
| `member_type` | `2`（全球会员） |
| `member_display_status` | `1` |
| `member_expired_at` | `4102444800`（2100-01-01） |
| `member_trial_status` | `0` |
| `member_additional_desc` | `全球会员（本地增强）` |

### `/api/v1/member/entitlements`
- `data.expired_at` → `4102444800`
- 23 个 feature 全部重写周期：给两条 `periods`（`grant_type=1` 正式购买 / `grant_type=2` 赠送），
  都是 `start_time = now-1d`、`end_time = 4102444800`，两种语义无论客户端认哪条都成立
- `limit` 按类型放开：
  - `enable` → `true`（relay_connection / multi_channel / international_connect / screen_hdr / screen_super / screen_virtual / keymapping / multi_window …）
  - `quality` → `["auto","general","speed","normal","highDefinition","high","blue","bluray","ultra","original"]`
    （客户端枚举见 `zh-Hans.lproj/Localizable.strings` 的 `Control.Menu.Quality.*`：
    auto 自动 / speed 省流 480P / normal 高清 1080P / highDefinition 超清 2K / blue 蓝光 4K / original 原画；
    二进制字符串表里还有裸 token `general`/`bluray`/`auto`/`high`/`blue`，两套命名都下发，客户端取交集）
  - `fps` → `[30,60,90,120,144,165]`
  - `max_bitrate` → `100000000`（100Mbps）
  - `max_total_speed` → `100000000`（文件传输 / 端口映射 / 剪贴板传文件）
  - `allow_custom` → `true`（屏保自定义）

## 组件
| 文件 | 作用 |
| --- | --- |
| `tools/mitm/mitm.py` | 本地 MITM：CONNECT → 自签证书 → 透传 + 改写；抓包落 `/tmp/uu-mitm/bodies/` |
| `certs/{ca,leaf}.pem,key` | 本地 CA 与 `api.nrd.nie.163.com` 的叶子证书 |
| `scripts/member-spoof.sh` | start/stop/status；自动装 CA、注入/还原 Clash 规则、重开 App |
| `tools/pyvendor/` | 随包的 PyYAML（改 Clash 配置用） |

## 关键坑：响应带 RSA 签名
服务端在 `user/info` 与 `member/entitlements` 的回包头里带 `x-param-ts` / `x-param-nonce` /
`x-param-sign`（512 hex，RSA-2048）。客户端用 `SecKeyVerifySignature` 验签，验不过就把 body 丢掉
（现象：改了 body、界面仍是免费档，本地快照里 ciphertext 长度不变）。

解决办法是 `tools/patchsig.py`：反汇编找到唯一调用点，把返回值钉成 true。
- arm64 `0x10070cd10` `6d163394` → `20008052`（`mov w0,#1`）
- x86_64 `0x10078f59e` `e8ff06e000` → `b801000000`（`mov eax,1`）

`scripts/install.sh` 已把这一步串进安装流程。

## 关键坑：重签后的 1001 / 钥匙串
ad-hoc 重签会带来两个副作用，都已在 dylib 里兜住：
1. **错误码 1001「请前往[设置]-[通用]-[登录项与扩展]」**：`SMAppService.status` 不再被认可。
   `src/apphook.m` 把 `-[SMAppService status]` 恒返回 `1(enabled)`、`registerAndReturnError:` 恒成功。
2. **钥匙串弹窗「想使用你储存在钥匙串」**：ACL 绑的是原签名。一次性删除旧条目即可，
   App 会用新身份重建：
   `security delete-generic-password -s com.netease.uuremote -a 'NTES-NRD-MAC#member_permission_cache_device_secret'`

## 画质 / 帧率切不过去的原因（已解决）
现象：会员区能显示 VIP，但会话里「控制中心 → 画质」点原画、点 144 帧都弹
「免费领取 3 天 VIP / 领取后可享最高原画画质。」。

两条实测结论：
1. **点击那一刻没有任何新请求**。抓包（`/tmp/uu-mitm/traffic.log`）里点击前后只有固定轮询
   （`user/info`、`member/entitlements`、`campaign/strategies`、`message/summary`、
   `device/mac_controllable`、`room/join/by_device`、`tool/configures_with_version`、
   `cloud_pc/ui_switch`、`release/fetch/*`）。判定是**纯客户端本地**读权益快照，
   所以「再等等服务器」永远不会好。
2. **权益快照另存在钥匙串里**：`NTES-NRD-MAC#member_permission_cache_device_secret`。
   MITM 改的是下行 JSON，客户端把它算完写进这条缓存后就不再回源头比对；
   缓存里还是免费档时，UI 可以因为 `user/info.member_type=2` 显示会员，
   但 `MemberBenefit` 逐项判定全部为 false，于是弹试用引导。

解决：启动前删缓存，让客户端用改写后的回包重建。
```bash
security delete-generic-password -a 'NTES-NRD-MAC#member_permission_cache_device_secret'
```
`member-spoof.sh start` 已把这一步固化成流程（先 `pkill` App → 删缓存 → `open` App）。
2026-12-08 实机确认：清缓存后会话内切画质、切帧率不再弹开通提示。

对应的客户端符号（逆向时确认过）：`MemberPermissionResolver.evaluateFeatureAccess(featureKey:)`、
`evaluateOptionAccess(featureKey:option:)`、`checkAccess(featureKey:option:)`、
`MemberPermissionCenter`（`Refresh`/`Sync`/`Push` 各一个分类）、
`KeychainMemberPermissionCacheKeyProvider`、`UserDefaultsMemberPermissionStore`、
`MemberBenefitPromptViewController`；文案 key 形如
`MemberBenefit.Prompt.Trial.{ScreenQuality,ScreenRefreshRate,CustomBitrate,HDR,TrueColor,
RelayConnection,FileTransport,MultiChannel,MultiWindow,PortMapping,SecondScreen,Gamepad,
SuperScreen,PrivacyScreensaver,PrivacyEnhanced,VirtualScreen}.subtitle`。

## 历史验证记录
- 启动即拦到 14 个接口，`user/info` 改写 3 项、`member/entitlements` 改写 24 项，且持续刷新；
- 增强版 App 连接正常（无 1001）、不再弹钥匙串；
- 2026-12-08：定位到「权益缓存在钥匙串」后，`member-spoof.sh start` 加清缓存步骤，用户实机确认
  切换画质与刷新率成功、不再弹开通提示；
- 更早的记录称画质/帧率/码率上限已放开，但当时只验证了接口字段，没验证会话内切换（接口字段不能作为
  已切到 60 帧的证据）；
- `stop` 后 Clash 规则数回到 188 条、`uu-mitm` 规则消失，配置无残留。

## 关键坑：叶子证书有效期上限 825 天
`gen-certs.sh` 早期把叶子证书签成 3650 天，Apple 从 macOS 10.15 / iOS 13 起强制
TLS 叶子有效期 ≤ 825 天，超出直接判
`-67901 Certificate exceeds maximum temporal validity period`（`SecTrustEvaluateWithError`）。
现象极具迷惑性：`curl` 走代理握手正常、Python 客户端也正常，只有 App 报
`SSLEOFError EOF occurred in violation of protocol` / 「无法连接至服务器」，看起来像签名或代理问题。
CA 根证书仍可用 3650 天（不受 825 天限制）。现在叶子签 **397 天**，脚本检测到旧证书 >825 天会自动重生成。

## 注意
1. **MITM 必须在启动/刷新期间常驻**：App 每次拉权益都会覆盖本地快照，关掉就回免费档。
2. **不要动 `~/Library/Preferences` 里那份加密快照**：密钥派生未破解，改了只会让快照失效。
3. 服务端仍会按账号判多通道/国际连接（对端 reject），本地只能放开「本机允许什么」。
4. Clash 规则写在 `clash-verge.yaml` 的 `proxies`/`rules` 里并经控制 socket 热重载；
   `stop` 用 `/tmp/uu-mitm/clash-verge.orig.yaml` 还原（首次 start 时自动备份干净版本）。
