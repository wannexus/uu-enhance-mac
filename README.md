# uu-enhance (macOS)

对 **UURemote.app**（网易 UU远程 macOS 客户端 4.50.0，bundle `com.netease.uuremote`）做本地增强。
Windows 版是 `version.dll` 侧载；macOS 没有这个机制，改成 **dylib 注入 + 离线 Mach-O 补丁 + 重签**。

> 本目录与 `../uu-enhance`（Windows 版）是同一目标的两套实现，互不影响。

## 现状

| 能力 | 状态 |
| --- | --- |
| dylib 注入（headerpad 插 `LC_LOAD_DYLIB` + ad-hoc 重签） | ✅ 已跑通 |
| 运行时改 `__TEXT` 机器码 | ❌ arm64 全部失败（见下），改走离线补丁 |
| 离线 Mach-O 补丁工具链（`tools/machopatch.py` / `patchsig.py`） | ✅ 已跑通 |
| 画质 / 帧率 / 码率切换 | ✅ 已跑通（2026-12-08 实机确认）：先清钥匙串里的会员权限缓存，再起 MITM，会话内切画质/帧率不再弹开通提示 |
| 被控期间仍可远控 | ⏳ 未做（mac 版 UI 层与 Windows 版不同，需重新定位） |

## 快速开始

```bash
bash scripts/build.sh                 # 编 libuuenhance.dylib（arm64 + x86_64 lipo）
bash scripts/install.sh               # 装副本 + 注入 + 打验签补丁 + 重签
bash scripts/member-spoof.sh start    # 生证书、起本地 MITM、注入 Clash 规则、清会员缓存、重开 App
bash scripts/member-spoof.sh status   # CA(按指纹) / MITM / Clash 规则 / 会员缓存 四行状态
bash scripts/member-spoof.sh reset-cache   # 只清会员权限缓存（权益不生效时先跑这个）
bash scripts/member-spoof.sh stop     # 全还原
```

`/Applications/UURemote.app` 属于 root 时，`install.sh` 不会去改它，而是在
`~/Applications/UU远程（增强）.app` 打一份副本（同一 bundle id，两份共存）。

## 给不想碰终端的人：UU增强助手.app

`dist/UU增强助手-<版本>.dmg`（构建：`bash packaging/build-app.sh`）里是图形界面版本，
双击打开就是一份中文菜单，不需要命令行：

| 菜单项 | 做什么 |
| --- | --- |
| 一键安装并启动 | 装增强副本 → 生成并信任本地证书 → 后台 MITM 常驻 → 登录自启 → 打开 App |
| 重启增强版（清缓存） | 权益没生效时用：杀 App → 清钥匙串权益缓存 → 重开 |
| 查看当前状态 | CA / MITM / 443 守护 / hosts / Clash 规则 / 副本版本 / 权益缓存，逐行看 |
| 加强：不依赖 Clash（需要密码） | 弹系统密码框，做 hosts + 443 守护 + 系统钥匙串三件事 |
| 完全卸载 | 清后台服务、自启、副本、缓存、CA；原版 App 不动 |

装完之后「应用程序」里应该只有三项：原版 `UURemote`、增强副本 `UU远程（增强）`、`UU增强助手`。
（macOS 26 起没有 Launchpad 了，那个带搜索框的「应用库」走的是 Spotlight / LaunchServices 索引，
所以别在桌面放 `.app` —— 会被索引成第二个图标；`build-app.sh` 默认只把 dmg 放 `dist/`。）
重装不会再多出副本（`install.sh` 每次从原版全新重建，备份名以点号开头，Finder 不显示）。

应用本身是 ad-hoc 签名（没有苹果开发者证书），首次打开要右键 → 打开。里面已经塞齐运行期资源
（`tools/`、`build/libuuenhance.dylib`、`certs/`、`scripts/`），拷到任何 Mac 上双击即可用。

## 远程画面卡/掉帧怎么查：先分段量，不靠感觉

```bash
bash scripts/netcheck.sh 125.67.177.155     # 参数填被控端 IP（客户端面板里能看到）
```

输出四段证据：本机 Wi-Fi（信号/速率）、网关丢包、公网丢包、到被控端的路由与跨网点。
判读口诀：

| 现象 | 结论 |
| --- | --- |
| 网关就丢包 | 本机 Wi-Fi / 路由器问题：换 5GHz、关路由器 UDP 限速、别走中继 |
| 网关干净、公网丢包 | 运营商出口拥塞：换 DNS 没用，换线路或避峰 |
| 公网干净、被控端那条路丢包 | 跨网互联（移动↔电信最常见）：App 里关「UDP 安全中转」走直连、或换线路节点 |
| 全段干净仍卡 | 不是链路：看被控端上行带宽与编码（H265 硬编）设置 |

被控端多半屏蔽 ICMP，显示 100% 不回包是正常的，以 App 面板里的丢包率为准。

## 自检：一句话确认增强还在改包

```bash
bash scripts/persist.sh status      # 看最后那行「权益改写：累计 N 次，最近一次 …」
```

次数随 App 请求增长就是正常的。**清缓存只会让 App 重新拉一次会员数据，而这次拉回来的
响应依旧被本地代理改写**，所以清完缓存的下一秒会员信息「又出现」——这是增强在生效，
不是缓存没清掉。

## 持久化（重启 / 关终端 / 官方升级后继续生效）

手动 `member-spoof.sh start` 只在当前会话有效：终端一关 MITM 就死，登录后先开 App 会读到旧的
免费档权益缓存，官方升级又会把注入覆盖掉。持久化分两层：

```bash
bash scripts/persist.sh install              # 用户态，免密码
sudo bash scripts/persist.sh root-install    # 强化，要输一次密码
bash scripts/persist.sh status               # 逐层状态
bash scripts/persist.sh uninstall            # 拆掉（root 部分加 sudo 再跑一次）
```

**用户态（`install`）**

| 层 | 做法 | 解决什么 |
| --- | --- | --- |
| `com.uuenhance.mitm` | LaunchAgent + `KeepAlive`，跑 `tools/mitm/mitm.py 8899` | 关终端 / 崩溃后立即重起 |
| `com.uuenhance.bootstrap` | 登录时：等端口 → 注入 Clash 规则（重试 30s）→ 清权益缓存 → 拉起 App | 开机后自动生效，不会退回免费档 |
| `com.uuenhance.watch` | 每 15 分钟比对 `/Applications/UURemote.app` 的 `CFBundleVersion` | 官方升级后自动重新注入 + 重签 + 重开 |
| Clash Verge `enable_auto_launch: true` | 改 `verge.yaml` | 重启后 Clash 与规则都在 |
| `~/Applications/启动 UU远程（增强）.app` | AppleScript 壳，调 `persist.sh launch` | 手动启动也先清缓存，不会踩旧快照 |

所有运行期文件复制到 `~/Library/Application Support/uu-enhance/`（含证书、dylib、工具），
仓库搬走或删除都不影响。

**强化（`root-install`，不再依赖 Clash）**

| 层 | 做法 |
| --- | --- |
| `/etc/hosts` | `127.0.0.1 api.nrd.nie.163.com`（带 `# uu-enhance-begin/end` 标记，便于整块删除） |
| `/Library/LaunchDaemons/com.uuenhance.mitm443.plist` | root 在 **443** 跑同一个 MITM（透明 TLS 模式，客户端直连 127.0.0.1:443，不需要代理） |
| `/Library/Keychains/System.keychain` | CA 装进系统钥匙串，对所有用户与 App 生效 |

透明模式的实现要点：端口 443 上先 `MSG_PEEK` 看首字节，`0x16`（TLS ClientHello）就直接当 TLS
服务器，Host 头里的端口为监听端口时纠正成 443；上游 IP **不能**用 `getaddrinfo`（hosts 已经把域名
指向本地），改用 `dns_query()` 走 223.5.5.5 / 119.29.29.29 拿真实 A 记录，结果缓存 300s。

```bash
tail -f /tmp/uuenhance.log                                        # 注入日志
bash scripts/uninstall.sh ~/Applications/UU远程（增强）.app    # 回滚
```

## 目录

```
src/
  dylib.c      入口（constructor）：按 UUE_MODE 决定跑清点/自检/功能
  apphook.m    SMAppService.status 恒 enabled（压掉重签后的 1001）
  features.c   功能模块入口
  nethook.m    NSURLProtocol 抓包/改写（对会员接口无效，会员走本地 MITM）
  hook.c/.h    arm64 内联挂钩（16 字节远跳 + 跳板重编码）、objc swizzle、u32 打补丁
  inventory.c  运行时清点：ObjC 类/方法/ivar + __swift5_types，写 dump
  probe.c      按 isa 扫堆找实例（实验性）
  util.h       日志（文件 + os_log，UUE_LOG 可指定路径）
tools/
  machoslice.py  瘦/fat Mach-O 解析：sections / strings / hex / rva2off
  machopatch.py  离线改机器码：strings / hex / patch（带原文校验）/ verify
  patchsig.py    把 SecKeyVerifySignature 调用点钉成返回 true
  add_dylib.py   往 headerpad 里原地插入/移除 LC_LOAD_DYLIB
  xref_arm64.py  ADRP+ADD 字符串交叉引用扫描
  mitm/mitm.py   本地 MITM：CONNECT → 自签证书 → 透传 + 改写会员 JSON
  pyvendor/      随包 PyYAML（改 Clash 配置用）
scripts/
  build.sh install.sh uninstall.sh
  gen-certs.sh      生成本地 CA / 叶子证书
  member-spoof.sh   会员伪装一键起停
  persist.sh        持久化：LaunchAgent / LaunchDaemon / hosts / 系统 CA
  uuenhance.entitlements
docs-member.md    会员伪装的接口、字段、坑
```

## 关键技术结论（都是实机跑出来的）

| 项 | 结果 |
| --- | --- |
| 往 headerpad 插 `LC_LOAD_DYLIB` | 成功（x86_64 剩 312B、arm64 剩 328B，补丁 56B） |
| ad-hoc 重签后启动 | 成功；`disable-library-validation` 必需，`--options runtime` 不能加 |
| 运行时清点 | 46,435 个 ObjC 类（焦点 2,555），dump 4.19 MB / 78,388 行 |
| 运行时改 `__TEXT`（mprotect / mach_vm_protect / mach_vm_write） | **全部失败**（EACCES / protection failure / SIGBUS），去签名、lldb 下也一样 → 只能离线改文件 |
| 离线补丁 | 成功：arm64 `add w0,w0,#7`→`#77`，输出 8→78，重签后可运行 |
| 会员接口改 body 但界面不变 | 回包带 `x-param-sign`（RSA-2048），客户端验签不过就丢包 → 需 `patchsig.py` |
| 重签后连不上（错误码 1001） | 两层原因：①`SMAppService` 不认 ad-hoc——`src/apphook.m` 已兜（接管工厂方法并给 `MainAppService` 等子类实例补钩），红条从「登录项与扩展」那条变成「请检查网络配置」；②`UURemoteDaemon`（root 常驻）用 `certificate leaf[subject.OU] = "PU9BNSBJW7"` 校验 XPC 客户端（日志 `Peer connection was rejected by the listener`），ad-hoc 与自签都不满足 → 红条仍在，但不影响远控会话与会员伪装 |
| 重签后弹钥匙串密码 | ACL 绑原签名 → 删一次 `NTES-NRD-MAC#member_permission_cache_device_secret` 即可 |
| 改了接口回包、UI 显示 VIP，但切画质/帧率仍弹「免费领取 3 天 VIP」 | 客户端把权益另存在钥匙串条目 `NTES-NRD-MAC#member_permission_cache_device_secret` 里，**只改回包不清缓存等于没改**；`member-spoof.sh start` 现在每次先删缓存再拉起 App |
| MITM 起来后所有接口 `SSLEOFError`、App 报「无法连接至服务器」 | 叶子证书 3650 天，超过 Apple 的 825 天上限，系统判 `-67901 Certificate exceeds maximum temporal validity period`；`gen-certs.sh` 已改成 397 天，并会自动识别旧证书重生成 |
| 同名 CA 换了指纹仍被判「已信任」 | `member-spoof.sh` 的 `ca_trusted` 改成按 SHA-256 指纹比对，不再只看 CN |

## 会员伪装（历史实现记录）

```bash
bash scripts/member-spoof.sh start
bash scripts/member-spoof.sh stop
```

会员档位来自 `GET /api/v1/user/info` 与 `GET /api/v1/member/entitlements`：本地快照虽是
CryptoKit AES-GCM 加密，但下行是明文 JSON，用本地中间人把 `member_type` 改成 2、
`expired_at` 改成 2100、23 个 feature 全部放开即可。

回包带 `x-param-sign` 签名，客户端验不过会把改过的 body 丢掉，所以 `install.sh` 里还会跑
`tools/patchsig.py` 把 `SecKeyVerifySignature` 的调用点钉成 `mov w0,#1`。
细节与字段表见 [`docs-member.md`](docs-member.md)。

## 已知问题
- ad-hoc 重签后主界面仍有「无法连接至服务器 错误码：1001」红条：`UURemoteDaemon` 按 teamID
  `PU9BNSBJW7` 校验 XPC 客户端，ad-hoc/自签证书都过不了（用 `openssl` 自签一张
  `OU=PU9BNSBJW7` 的代码签名证书重签，`codesign -R='certificate leaf[subject.OU] = "PU9BNSBJW7"'`
  能通过，但 `SMAppService` 的后台项检查仍不过）。实测不影响远控与会员伪装。
- 服务端仍按账号判多通道/国际连接（对端 reject），本地只能放开「本机允许什么」。

## 注意

- 改的是 `Contents/MacOS/UURemote` 本体，官方升级后要重跑 `install.sh` + `member-spoof.sh start`。
- 副本用 ad-hoc 签名，首次打开若提示「无法验证开发者」，右键打开。
- MITM 必须常驻：App 每次拉权益都会覆盖本地快照，关掉就回免费档。
- 权益缓存与接口回包是两套：改回包只改到「展示」，要清钥匙串里的
  `NTES-NRD-MAC#member_permission_cache_device_secret` 才会重新按回包算权益。
- 叶子证书有效期必须 ≤ 825 天（Apple 硬限制），换证书后记得重装信任。
- 切画质/帧率的判定发生在**客户端本地**（点一下不会发新请求），所以判断依据只有缓存里的权益快照。
- `certs/` 与 `build/` 不入库（含私钥），证书用 `scripts/gen-certs.sh` 现生。
- 服务端仍按账号判多通道/国际连接，本地只能放开「本机允许什么」。
