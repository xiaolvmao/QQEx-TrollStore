# QQEx

QQ for iOS 优化插件，供 **TrollStore / TrollFools** 注入使用。

- 目标 App：`com.tencent.mqq`（QQ 9.3.90 / build 9.3.90.610，最低 iOS 15.0，arm64）
- 产物：`QQEx.dylib`（GitHub Actions 自动构建）
- 依赖：仅 `libobjc` + `Foundation` + `UIKit`，**不依赖 CydiaSubstrate / Substitute**

## 功能

| 开关 | 默认 | 说明 |
|---|---|---|
| `RemoveSplashAds` | 开 | 屏蔽开屏/启动广告（GDT、热启动、后台回前台开屏） |
| `RemoveFeedAds` | 开 | 屏蔽好友动态信息流广告 |
| `RemoveQzoneAds` | 开 | 屏蔽 QQ 空间广告（好友动态/详情页/相册/照片墙；含动态流“每 2~5 条一个广告”的插广告请求、广告 Feed 判定与模型绑定） |
| `RemoveBannerAds` | 开 | 屏蔽消息列表、小程序、评论区等顶部横幅广告 |
| `RemovePopAds` | 开 | 屏蔽弹窗、遮罩、全屏广告 |
| `RemoveUpdateTips` | 开 | 屏蔽更新提示 |
| `HideDrawerRedDots` | 开 | 隐藏侧边栏入口红点 |
| `DisableShakeAd` | 开 | 关闭「摇一摇」广告 |
| `HideVipEntries` | 开 | 隐藏会员营销入口 |
| `HideGroupTopBanner` | 开 | 隐藏群聊顶部横幅 |
| `DisableAutoUpdateCheck` | 开 | 关闭自动检查更新 |
| `HiddenDrawerAppIDs` | 空 | 要隐藏的侧边栏 appid（包含匹配） |

### 侧边栏项目（每项独立开关，开启=隐藏）

| 开关 | 默认 | 隐藏项 |
|---|---|---|
| `HideDrawer_Member` | 开 | 会员 / 超级会员 / 大会员 / 黄钻 |
| `HideDrawer_Wallet` | 开 | 钱包 |
| `HideDrawer_GameCenter` | 开 | 游戏中心 / 小游戏 |
| `HideDrawer_Kandian` | 开 | 看点 |
| `HideDrawer_Nearby` | 开 | 附近 |
| `HideDrawer_Shopping` | 开 | 购物 / 京喜 |
| `HideDrawer_Live` | 开 | 直播 |
| `HideDrawer_Decoration` | 开 | 个性装扮 / 厘米秀 |
| `HideDrawer_FreeTraffic` | 开 | 免流量 / 王卡 |
| `HideDrawer_Party` | 开 | 一起派对 |
| `HideDrawer_Pet` | 开 | 宠物 / 云宠 |
| `HideDrawer_Video` | 开 | 腾讯视频 / 影视 |
| `HideDrawer_Channel` | 关 | 频道 |
| `HideDrawer_Album` | 关 | 相册 |
| `HideDrawer_Favorite` | 关 | 收藏 |
| `HideDrawer_File` | 关 | 文件 / 文件助手 / 微云 |
| `HideDrawer_Mail` | 关 | 邮箱提醒 |
| `HideDrawer_SignIn` | 关 | 签到 |

营销推广类默认隐藏，实用功能类默认保留；全部可在设置面板中单独开关。

### 设置入口（UISwitch 开关面板）

QQ **设置**页右上角新增 `QQEx` 按钮，点开是一个 **UISwitch 开关列表**（分组：广告与干扰 / 侧边栏项目 / 诊断与日志），点开关即时写入配置。侧边栏类的开关**即时生效**（不重启也生效）；广告类 hook 需**重启 QQ 生效**。

**诊断 / 日志**分组提供三个按钮（v1.2.3 新增）：

- **复制调试日志到剪贴板**：合并所有日志路径最近 120KB 内容到剪贴板，同时保存到 `/var/mobile/Documents/QQEx/qqex_tweak.log`；可直接粘贴发给我排查。若日志为空会显示各候选路径的存在性/大小/可写状态，便于诊断。
- **保存调试日志到文件**：仅写入上述路径。
- **清空调试日志**：清空全部路径并重置命中记录。

日志采用**多路径冗余写入**（v1.2.4）：`/var/mobile/Documents/QQEx/qqex_tweak.log`、`~/Documents/QQEx/qqex_tweak.log`、`~/Library/Preferences/qqex_tweak.log`、`/tmp/qqex_tweak.log`。导出时自动合并。日志会记录：每个 Hook 目标的命中数量（0 也记录）、每个 selector 的实际调用（无需开详细日志）、启动与重扫时间。打开「详细日志」开关还会记录 hook 命中的具体类名。

> 已移除早期实验性的「等级任务自动完成」功能。

## 原理

App Store 版 QQ 主二进制 DRM 加密（`cryptid = 1`），方法体无法静态 dump；但 Objective-C **类名与选择器名**位于未加密的 `__RODATA` 段，可完整读取（本次得到 90,635 个类名、828,243 个选择器名）。

插件采用**运行时选择器扫描**：启动时遍历 runtime 中所有类**建立一次 selector → Method 索引**（v1.2.4 性能优化，替代原先每个 selector 都全量扫描的上万次 `class_copyMethodList`），对已验证存在的选择器查表替换实现，无需硬编码「类-方法」映射，对同版本内的小改动更稳健。2s 后在**后台低优先级队列**重扫一次覆盖懒加载类；全局去重集合避免重复包装同一个 Method。

所有 Hook 目标选择器/类名均记录在 `tools/symbols.json`，CI 构建前由 `tools/verify_hooks.py --strict` 校验，防止源码与 IPA 符号脱节。`setAdFeedModel:` / `setFirstAdFeed:` 这类同名 setter 只在类名含 `QZ` / `Qzone` 的对象上生效，避免误伤其它业务模块。

## 更新记录

- **v1.2.5**：按真机日志重新定位好友动态流广告——日志证明所有 `sendQZone*GetAdRequest` 都是 0 HIT，广告是随好友动态列表下发的。新增三层拦截：① 数据源插入层 no-op（`insertAdItem:atPosition:intoDataSource:usingWeightMap:` 等 12 个）；② 广告 feed 判定返回 NO（`isADFeed` / `isAdFeed` / `isTianshuAdvFeed` 等 14 个）；③ 渲染层把广告 cell / 广告容器直接隐藏（`QZJFeedsCellActiveAdv`、`QZJFeedsCellAdvContainerAttach` 等 15 类）。另补 `setAdFeed:` / `setAdvFeed:` / `setBottomAdFeed:` / `setSecondAdFeed:` 四个 QZone setter 拦截。
- **v1.2.4**：修复「日志为空」——日志改为多路径冗余写入、导出合并读取并在空时给出路径诊断。修复「看空间卡顿」——Hook 命中记录改为无锁纯 C 实现（去掉每次调用的 NSString 分配与 `@synchronized`）；方法扫描改为一次建索引、重扫移入后台且只做一次；带 `completion:` 的广告请求被吞掉时主动以空结果回调一次 success block，避免 feed 一直等回调转圈。
- **v1.2.3**：设置面板新增「诊断 / 日志」分组（一键复制/保存/清空日志），日志增加 Hook 命中数量与每个 selector 的实际调用记录，方便定位残留广告。
- **v1.2.2**：补拦 QQ 空间好友动态流插广告接口（preload-insert-ad、推荐/按时间/已读好友流）、广告位插入与广告模型绑定，解决“每 2~5 条动态一个广告”。
- **v1.2.1**：新增 QQ 空间广告开关，拦截详情页/相册/照片墙广告请求与广告 Feed 判定。
- **v1.2.0**：设置页 UISwitch 面板、侧边栏全部项目独立开关、移除等级任务功能。
- **v1.1.0**：设置入口与开关配置。
- **v1.0.0**：首个版本。

## 配置

首次运行自动生成配置：

```
/var/mobile/Library/Preferences/com.qqex.plist
```

广告类修改后重启 QQ 生效；侧边栏开关即时生效。示例：

```xml
<dict>
    <key>RemoveSplashAds</key><true/>
    <key>HideDrawer_Member</key><true/>
    <key>HideDrawer_Wallet</key><false/>
    <key>VerboseLog</key><false/>
</dict>
```

调试日志见上文「多路径冗余写入」，推荐路径 `/var/mobile/Documents/QQEx/qqex_tweak.log`。

## 安装

1. 从 Actions 制品或 Releases 下载 `QQEx.dylib`
2. TrollFools → 选择 QQ → 注入该 dylib
3. 重启 QQ

注入前请自行备份原 App。

## 构建

GitHub Actions 使用 `ubuntu-22.04` + Theos（Linux 工具链），与普通 push / tag 触发：

```bash
# 本地（Linux / macOS + Theos）
export THEOS=~/theos
make
```

推送 `v*` 标签会额外生成 Release 并附带 dylib。

## 已知限制

- 侧边栏项目通过隐藏视图实现，列表项占位高度可能仍存在（后续版本考虑数据源层过滤）。
- 设置入口依赖 `QQNewSettingsViewController`；若 QQ 改版更换设置页类名，入口会消失，可在 plist 中继续配置。
- 仅针对 QQ 9.3.90 验证；大版本更新后需重新分析符号并运行 `verify_hooks.py`。

## 免责声明

本项目仅用于个人学习与本地使用，请遵守当地法律法规及软件服务条款。作者不对使用后果负责。
