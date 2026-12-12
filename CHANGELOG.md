# Changelog

## 0.2.1 — 2026-12-08

### 新增：持久化（重启 / 关终端 / 官方升级后继续生效）

- 新增 `scripts/persist.sh`：`install` / `root-install` / `bootstrap` / `launch` / `watch` / `status` / `uninstall`。
- 用户态三个 LaunchAgent：`com.uuenhance.mitm`（KeepAlive 常驻 8899）、
  `com.uuenhance.bootstrap`（登录后等端口 → 注规则 → 清权益缓存 → 拉 App）、
  `com.uuenhance.watch`（每 15 分钟比对官方 `CFBundleVersion`，升级后自动重注入）。
- 运行期资产复制到 `~/Library/Application Support/uu-enhance/`，仓库移动/删除不影响。
- `~/Applications/启动 UU远程（增强）.app`：AppleScript 启动器，先清权益缓存再开 App。
- 顺带把 Clash Verge 的 `enable_auto_launch` 置 true。

### 新增：`scripts/netcheck.sh`（远程卡顿现场体检）

- `bash scripts/netcheck.sh <被控端IP>`：一次给出本机 Wi-Fi（信号/噪声/速率）、
  网关丢包、公网丢包、到被控端的路由跨网点，并按「哪一段开始丢」给判读结论。
- 被控端屏蔽 ICMP 时会显示 100% 不回包，脚本明确标注这不代表链路断，以 App 面板为准。
- README 补判读表：网关丢=本机 Wi-Fi/路由器；公网丢=运营商出口；公网干净但到对端丢=
  跨网互联（移动↔电信）；全段干净仍卡=被控端上行/编码设置。

### 修复：应用程序里两个包都叫「UU远程」，分不出哪个是增强版

- 根因：`Contents/Resources/{en,zh-Hans}.lproj/InfoPlist.strings` 里的
  `CFBundleDisplayName` 优先级高于 `Info.plist`，install.sh 只改了后者，所以原版和副本
  在 Finder / 应用库 / 启动台里显示成同一个名字。
- 修复：`install.sh` 复制副本后同时改 Info.plist 与两份本地化 `.strings`，改成
  「UU远程（增强）」。注意这两份 `.strings` 是 UTF-16 文本，`plutil -replace` 会报
  `Conversion to OpenStep format is not supported` 且 exit 1，只能用文本方式改。
- 改完立刻 `lsregister -f` + `mdimport -f` 刷索引，不用登出就能看到新名字。
- 现状：`/Applications/UURemote.app`（原版，仍叫「UU远程」）+
  `~/Applications/UU远程（增强）.app`（增强版）——两个都在是设计如此，名字已经区分开。

### 修复：用户态日志全部搬出 root 目录（连带 8899 起不来 / open 失败）

- `persist.sh` 里三个 LaunchAgent（mitm / bootstrap / watch）的输出、`open.err`、
  `clash-verge.orig.yaml` 原来都写 `/tmp/uu-mitm`（443 守护以 root 建的 744 目录）。
  普通用户写不进去的后果是连锁的：MITM 8899 起不来、`open` 直接被重定向错误打断、
  `launch` 变成「已拉起」其实没拉起。
- 现在用户态一律写 `~/Library/Application Support/uu-enhance/logs/`（`$ULOG`），
  并给 8899 的 agent 设 `UUE_MITM_LOG=$ULOG/traffic.log`；`/tmp/uu-mitm` 只留给 root 的 443 守护。
- `status` 读改写次数：先读 `$ULOG/traffic.log`（一定可读），再退到 root 目录那份。

### 修复：助手「点什么都是同一段旧文字」

- 根因：`assistant-run.sh` 把运行日志写 `/tmp/uu-mitm/assistant.log`，而这个目录是 443 守护
  以 root 建的（`drwxr--r-- root:wheel`）。普通用户追加日志失败时，`main ... >>"$LOG"`
  的重定向错误会让 bash 在**执行 main 之前**就退出，于是 `.result` 保留上一次「已加强…」
  的内容，最后一个 `cat` 再把它读出来 —— 无论点哪一项，弹窗都是同一段旧文本。
- 修复三处：
  1. 日志改到 `~/Library/Application Support/uu-enhance/assistant.log`（用户可写），
     `main` 外层加 `|| true`，日志写不了也不影响派发；
  2. 每次调用先 `rm -f .result`，跑完为空就输出「操作没有产出结果」+ 日志路径，
     不可能再把上一次的结果当成这次的；
  3. 读 `traffic.log`（root 所有）统一走 `read_runtime_log()`：直读 → `sudo -n` → 给提示。
- 顺带：443 守护启动时 `relax_perms()` 把 `/tmp/uu-mitm` 放开到 755、日志 644，用户态
  助手才统计得到改写次数；`persist.sh root-install` 收尾也做同样的 chmod。
- 状态文案：443 常驻接管时，`MITM 端口 / Clash 规则` 不再显示「没起来 / 无」，改显示
  「未启用（443 常驻接管，正常）」「不需要（走 443 常驻 + hosts）」。

### 新增：状态里直接看「权益改写」次数

- `persist.sh status` 多一行：`权益改写  : 累计 N 次，最近一次 HH:MM:SS`，直接读 `traffic.log`
  里 `/api/v1/user/info` 的改写记录。次数在涨 = 代理真在改包，不用靠肉眼猜。
- 助手「重启增强版（清缓存）」的弹窗补了说明：清缓存后会员信息立刻回来是正常现象
  （App 重新拉数据、代理再改写一次），不是缓存没清掉。

### 修复：macOS 26+「应用库」里冒出重复图标

- `packaging/build-app.sh` 默认不再往桌面 `dist/` 留 `.app`（桌面被 Spotlight 索引，
  应用库会多出一个同名图标），需要时加 `--keep-app`。
- 增强副本目录名改成 `~/Applications/UU远程（增强）.app`（原来英文名在图标下被截断成 `UURemote-enh…`）。
- 重命名后同步修正 `com.netease.uuremote.agent` 登录自启 plist 里的路径，否则登录自启指向已不存在的目录。
- 清掉历史遗留：`.uu-enhance.orig` 副本、旧启动器、LaunchServices 里指向已删除路径的幽灵记录。

### 修复：安装后「应用程序」里堆出一堆同名副本

- `scripts/install.sh` 不再生成可见的 `*.uu-enhance.orig` 备份：副本分支每次都从原版全新复制，
  原位安装的备份改成点号开头（`.UURemote.app.uu-enhance.orig`），Finder / 启动台不显示。
- 增强副本写 `CFBundleDisplayName = UU远程（增强）`，启动台里和原版一眼区分。
- `scripts/uninstall.sh` 重写：连备份、旧版可见备份、`~/Applications` 副本一起清，原版未改动时明确提示。
- `packaging/build-app.sh` 改在 `/tmp` 里编译签名（桌面开 iCloud「桌面与文档」时系统会塞
  `com.apple.FinderInfo`，codesign 直接报 `resource fork, Finder information … not allowed` 拒签），
  签好再 `ditto` 回 `dist/`，并顺手刷新 `~/Applications` 副本；元信息改用 `plutil -replace/-insert`。

### 新增：图形界面安装包（给不碰终端的人）

- `packaging/` + `packaging/build-app.sh`：产出 `UU增强助手.app` 与 `UU增强助手-<版本>.dmg`。
- 菜单五项：一键安装并启动 / 重启增强版（清缓存）/ 查看当前状态 / 加强（不依赖 Clash，弹密码框）/
  完全卸载；全部走 `Resources/scripts/assistant-run.sh`，不要求用户开终端。
- 应用内自带 `tools/`、`build/libuuenhance.dylib`、`certs/`、`scripts/`，DMG 拷到任意 Mac 双击可用；
  资源只读没关系，运行期全部复制到 `~/Library/Application Support/uu-enhance/`。
- 附带 `使用说明.txt`（小白版步骤 + 常见问题）、自绘图标 `packaging/uu-enhance.icns`。

### 新增：透明 TLS 模式（不依赖 Clash）

- `tools/mitm/mitm.py` 现在同时支持：`CONNECT` 代理模式、443 透明模式（`MSG_PEEK` 首字节 `0x16` 判定）、
  `UUE_BIND` 绑定地址、`UUE_CERT_DIR` 证书目录、`UUE_TRACE` 分段计时。
- 修 `Host: host:8899` 导致上游连错端口（`port == LISTEN_PORT` 时纠正成 443）。
- 修透明模式下上游 IP 解析：不能用 `getaddrinfo`（hosts 已指向本地），改为
  `dns_query()` + `resolve_real()` 走公共 DNS 取真实 A 记录并缓存。
- `root-install` 提供 `/etc/hosts` + `com.uuenhance.mitm443`（root，占 443）+ 系统钥匙串 CA。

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
