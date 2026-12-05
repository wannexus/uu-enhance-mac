# macOS 会员伪装：实现说明（已跑通）

## 结论
Mac 版会员档位**不在本地判定**，是 `GET /api/v1/user/info` 与 `GET /api/v1/member/entitlements`
两个接口下发的。本地快照是 CryptoKit AES-GCM 加密的（密钥派生没反推出来），
但**下行响应是明文 JSON**，所以在本地把它改掉就行 —— 不需要解密钥、不需要改机器码。

实现方式：本地 HTTPS 中间人（`tools/mitm/mitm.py`）+ Clash 规则把
`api.nrd.nie.163.com` 指到中间人 + 一次性的本地 CA（登录钥匙串）。

## 用法
```bash
bash scripts/member-spoof.sh start     # 起 MITM、注入 Clash 规则、重开 App
bash scripts/member-spoof.sh status    # CA / MITM / 规则 三行状态
bash scripts/member-spoof.sh stop      # 停 MITM、还原 Clash 配置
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
- 23 个 feature 全部重写成一条授权的 period：
  `start_time = now-1d`、`end_time = 4102444800`、`grant_type = 2`
- `limit` 按类型放开：
  - `enable` → `true`（relay_connection / multi_channel / international_connect / screen_hdr / screen_super / screen_virtual / keymapping / multi_window …）
  - `quality` → `["general","high","ultra","original"]`
  - `fps` → `[30,60,90,120,144]`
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

## 已验证
- 启动即拦到 14 个接口，`user/info` 改写 3 项、`member/entitlements` 改写 24 项，且持续刷新；
- 增强版 App 连接正常（无 1001）、不再弹钥匙串；
- 会员功能可用（画质/帧率/码率上限按伪造的 entitlements 放开）；
- `stop` 后 Clash 规则数回到 188 条、`uu-mitm` 规则消失，配置无残留。

## 注意
1. **MITM 必须在启动/刷新期间常驻**：App 每次拉权益都会覆盖本地快照，关掉就回免费档。
2. **不要动 `~/Library/Preferences` 里那份加密快照**：密钥派生未破解，改了只会让快照失效。
3. 服务端仍会按账号判多通道/国际连接（对端 reject），本地只能放开「本机允许什么」。
4. Clash 规则写在 `clash-verge.yaml` 的 `proxies`/`rules` 里并经控制 socket 热重载；
   `stop` 用 `/tmp/uu-mitm/clash-verge.orig.yaml` 还原（首次 start 时自动备份干净版本）。
