# QuizGate iOS 孩子端 · 需求与拦截方案

## 1. 目标需求（硬需求，不可让步）

家长在后台设定某个 App（当前靶子＝红果短剧）后：

1. 孩子**正在使用该 App**时，累计时长到阈值；
2. **必须当场把该 App 拦下来 / 挡住**，逼孩子答题；
3. 答对才解锁放行。

> 「到点发一条通知提醒」不满足需求——已明确否决。要的是**拦截**，不是提醒。

## 2. 平台现实（一句话）

iOS 上「拦住另一个 App」这件事，**只有一条正门**，且要付费开发者账号 + 正规签名才能生效：

| 路线 | 机制 | 前置 | 是否需要 Apple 特批 |
|---|---|---|---|
| A · Screen Time 盾 | FamilyControls / DeviceActivity / ManagedSettings | 付费账号 + 描述文件 | **要**（Family Controls 是受限权限，逐个扩展申请，人工审核） |

- **纯侧载（TrollStore / 越狱免签）过不去强制层**：实测里系统对授权恒回 `Not Determined`、盾牌写入回读恒为空。
- 曾经并列的第二条路（VPN 掐网）已在 2026-12-16 整条拆除，理由见 §4。

## 3. 路线 A · Screen Time 盾（唯一实现）

- 代码在 `Extensions/`（Monitor / ShieldAction / ShieldConfig）+ `Kit/Sources/`（GatePolicy / ShieldWriter）。
- 语义就是「选谁锁谁」：家长在选择器里勾上的 App，玩满阈值后被系统挡住，答对一道题才放行。
  落盾只写 `shield.applications` / `shield.webDomains` 两格，**不写分类令牌**（实测被系统拒收，回读 nil）。
- 效力边界（**这句已被撤回，12-17**）：这里原本写着「iOS 的盾只在 App 启动那一刻判定，不打断已经在前台
  跑着的那一次」，还标着"已设备实证"。**它没有实证**：这台机上带令牌的落盾从没生效过，
  我们唯一真见过的盾牌是不带代号那次探针的 3 秒，而当时并没有记录"前台有没有正开着别的 App"。
  拿一个从没让它生效过的通道去断言它的时机边界，就是把推断写成测量。
  同类（要求 iOS 17+ 的松树自律/晷）在用户侧的观察是**到点会当场盖住正在用的 App**，
  那正是同一套 ManagedSettings 盾牌 —— 所以"公开 API 做不到抢屏"这句也不成立。
  现在两条都记作**未定**，判决要等带画盾计数的那枚包：到点后**什么都不用做**，
  正在玩的那个 App 被盖住 / 被踢回桌面 = 会打断前台；同时后台该出现「系统调用盾牌模板」那一行。
- 要让这条真正拦得住，必须拿到 Apple 审批下来的 Family Controls 权限并用其重签。

## 4. 路线 B · VPN 掐网（已拆除，留档说明为什么）

曾经做过一整条：包隧道扩展常驻 + 到点换路由（放行档 ↔ 掐网档），
契约在 `Kit/Sources/VpnIntent.swift`，落地在 `Extensions/Tunnel/TunnelProvider.swift`。

2026-12-16 按「把 iOS 端做简单」这一条整条删掉，删除的理由不是它不工作，而是四条：

1. **它掩盖了真正要验的那一格。** 断网生效时手机确实"不能玩了"，于是「盾牌到底落没落地」
   这个问题在现象上被答成"拦住了"，而账面上盾牌从没写过。两条腿并存 = 读数不可归因。
2. **它的天花板比盾牌更低。** 孩子能在「设置 → 通用 → VPN」里关掉或删除那枚配置，
   而补发只有在"我们这边还有代码在跑"时才补得动；真正的"关不掉"需要 MDM，侧载给不了。
3. **它自己会把闸门掐死。** 掐网档要额外放行两枚出口（后端 IP + 域名后端所需的 DNS），
   少任一边，取题和判分一起死 —— 那是闸门最不该长成的样子。
4. **它有体积成本。** 一枚 extension 静态链接一份 Kit + 生成的 protobuf，压缩后约 1.67 MB，
   占整包约 13.7%。

删掉的东西：`App/Sources/VpnCutoff.swift`、`Kit/Sources/VpnIntent.swift`、`Kit/Sources/VpnPlan.swift`、
`Extensions/Tunnel/`（含 entitlements）、两枚 `QUIZGATE_TUNNEL_ALLOW_*` build setting、
宿主的 `networking.vpn.api` 与 `networking.networkextension` 两条 entitlement，
以及状态里的 `vpnCutEnabled`。删字段不抬 schema 版本：JSONDecoder 忽略 payload 里多出来的键，
旧包落盘的状态照样解得出来（`SharedStateTests` 里有这一条反例）。

## 5. 决策与下一步

1. 拦截只走 Screen Time 盾这一条。下一格要拿到的读数是：**侧载签名下 `shield.applications = 令牌`
   系统到底收不收**（写后回读计数已经在 `ShieldWriter` 里，探针按钮 3 秒自动解除）。
2. 收下了 ⇒ 剩下的只是"到点谁来写"；收不下 ⇒ 回到「要不要办付费账号 + 描述文件」这个总前提。

## 6. 范围外（本轮不做，登记备查）

- 服务端 / 家长后台（Vue）改动——仍按冻结约定不推。
- 协议 proto 变更——冻结。
