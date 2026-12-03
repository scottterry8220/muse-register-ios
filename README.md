# Muse Register iOS（IPA）

把仓库里已跑通的注册协议移植成原生 SwiftUI App。全部逻辑在 App 内完成，不依赖电脑、不依赖中继服务。网络层用 `URLSession` + `connectionProxyDictionary`，TLS 走 iOS 原生栈（与 Safari 同栈），CONNECT 时由代理端解析 `muse.ai`，绕开本地 DNS 污染。

## 文件

```
ios-app/
├── build-ipa.sh                          本机 macOS 一键编译脚本
├── .github/workflows/build-ipa.yml       GitHub Actions 云端编译（免 Mac）
└── MuseRegisterIOS/
    ├── project.yml                       XcodeGen 工程定义
    └── Sources/
        ├── MuseRegisterApp.swift         App 入口
        ├── HTTPClient.swift              URLSession + 代理配置 + JSON
        ├── TempMail.swift                chat-tempmail.com 建箱/轮询/OTP 提取
        ├── Caa.swift                     caa-events 注册漏斗埋点
        ├── MuseClient.swift              muse.ai 注册 + 兑换全流程
        ├── ContentView.swift             SwiftUI 界面 + 配置持久化
```

## 生成 IPA

本机没有 macOS / Xcode / swift（`uname` = MINGW64_NT-10.0，`swift`/`xcodebuild` 均 command not found），**编译步骤未在本机执行**。用下面任一方式产出 IPA：

### 方式 A：GitHub Actions（无需 Mac）

1. 把整个 `muse-auto-register` 仓库推到你的 GitHub（workflow 文件已在 `.github/workflows/build-ipa.yml`）。
2. 打开仓库 → Actions → `Build MuseRegister IPA` → `Run workflow`。
3. 跑完后在 Artifacts 下载 `MuseRegisterIOS-ipa`，解压得到 `MuseRegisterIOS.ipa`。

或本地直接触发：

```powershell
cd "C:\Users\admin\WorkBuddy\2026-12-02-10-33-20\muse-auto-register"
git init
git add ios-app
git commit -m "add iOS app"
git remote add origin https://github.com/<你的账号>/<你的仓库>.git
git push -u origin main
```

### 方式 B：Mac 本机

```bash
cd ios-app
bash build-ipa.sh
# 输出: ios-app/MuseRegisterIOS/MuseRegisterIOS.ipa
```

脚本做的是 `xcodegen generate` → `xcodebuild -sdk iphoneos CODE_SIGNING_ALLOWED=NO build` → 把 `.app` 塞进 `Payload/` 打 zip 成 IPA。未签名 IPA 不能直接装，需要签名。

## 安装到手机

未签名 IPA 用 AltStore / Sideloadly / 爱思助手自签：

| 工具 | 签名方式 | 有效期 |
| --- | --- | --- |
| AltStore / AltPal | 个人 Apple ID，设备端签名 | 7 天，需每周续签 |
| Sideloadly | 个人 Apple ID，电脑端签名 | 7 天 |
| Xcode（Mac） | Personal Team | 7 天 |

以 Sideloadly 为例：装好 Sideloadly → 拖入 `MuseRegisterIOS.ipa` → 填 Apple ID → Start → 手机「设置 → 通用 → VPN与设备管理」信任证书。

## App 内操作

界面就三块：凭证、账号信息、一键按钮。

1. **chat-tempmail API Key**：填 `mk_...` 开头的 Key（和你给 Python 版的是同一个）。
2. **代理**：填 `http://180.34.95.17:8080` 或 `socks5h://101.36.104.46:10808`。留空则直连——国内直连会被 DNS 污染到 `157.240.x.x`，必须填代理。
3. **代理**：`socks5h://` 在 iOS `connectionProxyDictionary` 上不保证生效（系统支持度未核实），优先用 HTTP 代理 `http://180.34.95.17:8080`。SOCKS 节点可先在手机上安装 Shadowrocket/Stash 做全局代理，App 里留空代理。
4. **邮箱域名**：留空自动取 `chat-tempmail.com`。
5. **复用邮箱 ID**：可选。API Key 日配额耗尽时填已有的 mailbox id 复用。
6. **姓名 / 生日**：留空则用 `近藤 三郎` + 随机 1970~1999 生日（满足 ≥18 年）。
7. **邀请码**：留空只注册不兑换。

点「一键注册」，日志区实时滚动 10 个阶段，结束后结果区显示 `account_id`、验证码、`tos 版本`、`vm_id`、兑换结果、`hatch_sess` 长度。

配置自动存在 `UserDefaults`，下次打开不用重填。

## 与 Python 版的差异

| 项 | Python 版 | iOS 版 |
| --- | --- | --- |
| TLS 指纹 | Python `ssl`（OpenSSL） | iOS 原生 TLS（Safari 同栈） |
| 密码字段 | 可选，用 `crypto_box_seal` 加密 | 不发送（注册不需要密码） |
| falco 埋点 | 可选上报 | 未移植（不参与注册判定） |
| caa 漏斗 | 完整 | 完整移植 |

密码字段是可选的：`register-completion` 不强制要求 password；iOS 版省略它以避开 libsodium 依赖，避免 IPA 需要额外动态库。

## 编译前自查清单

本机无 Swift 工具链，**Swift 源码未做编译验证**。拿到 Mac 后先跑：

```bash
cd ios-app/MuseRegisterIOS
xcodegen generate --use-cache
xcodebuild -project MuseRegisterIOS.xcodeproj -scheme MuseRegisterIOS -configuration Debug -sdk iphonesimulator build
```

若报编译错误，把错误首行发回，按行修。常见是 Swift 5.9 与 Xcode 版本差异导致的 API 签名问题。
