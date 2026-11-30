# QQEx

QQ for iOS 优化插件，供 **TrollStore / TrollFools** 注入使用。

- 目标 App：`com.tencent.mqq`（QQ 9.3.90 / build 9.3.90.610，最低 iOS 15.0，arm64）
- 产物：`QQEx.dylib`（GitHub Actions 自动构建）
- 依赖：仅 `libobjc` + `Foundation` + `UIKit`，**不依赖 CydiaSubstrate / Substitute**

## 功能

| 开关 | 默认 | 说明 |
|---|---|---|
| `RemoveSplashAds` | 开 | 屏蔽开屏/启动广告（GDT、热启动、后台回前台开屏） |
| `RemoveFeedAds` | 开 | 屏蔽空间/好友动态信息流广告 |
| `RemoveBannerAds` | 开 | 屏蔽消息列表、小程序、评论区等顶部横幅广告 |
| `RemovePopAds` | 开 | 屏蔽弹窗、遮罩、全屏广告 |
| `RemoveUpdateTips` | 开 | 屏蔽更新提示 |
| `HideDrawerRedDots` | 开 | 隐藏侧边栏入口红点 |
| `DisableShakeAd` | 开 | 关闭「摇一摇」广告 |
| `HideVipEntries` | 开 | 隐藏会员营销入口 |
| `HideGroupTopBanner` | 开 | 隐藏群聊顶部横幅 |
| `DisableAutoUpdateCheck` | 开 | 关闭自动检查更新 |
| `HideDrawerItems` | 开 | 按关键词隐藏侧边栏项目 |
| `HiddenDrawerKeywords` | 见下 | 要隐藏的侧边栏标题关键词 |
| `HiddenDrawerAppIDs` | 空 | 要隐藏的侧边栏 appid（包含匹配） |
| `AutoCompleteLevelTasks` | 关 | 实验：等级/成长任务页自动点击「完成 / 领取 / 去完成」按钮 |

### 设置入口

QQ **设置**页右上角新增 `QQEx` 按钮，点开即可逐项开关上述功能（修改后重启 QQ 生效）。

### 等级任务自动完成

默认关闭。开启后，在进入名称/标题含 `Level` / `Growth` / `等级` / `成长` 的页面时，自动扫描页面内按钮并点击「完成 / 领取 / 去完成」，每个页面最多 4 轮（每 2 秒一次）。

注意：这是**实验性 UI 自动化**，不修改任务数据、不伪造请求。若任务要求真实浏览/互动，客户端仍需要完成对应行为；实际效果以服务端校验为准。

## 原理

App Store 版 QQ 主二进制 DRM 加密（`cryptid = 1`），方法体无法静态 dump；但 Objective-C **类名与选择器名**位于未加密的 `__RODATA` 段，可完整读取（本次得到 90,635 个类名、828,243 个选择器名）。

插件采用**运行时选择器扫描**：启动时遍历 runtime 中所有类，对已验证存在的选择器逐一替换实现，无需硬编码「类-方法」映射，对同版本内的小改动更稳健。启动完成及 2s/6s 后各重扫一次，覆盖懒加载类；全局去重集合避免重复包装同一个 Method。

所有 Hook 目标选择器/类名均记录在 `tools/symbols.json`，CI 构建前由 `tools/verify_hooks.py --strict` 校验，防止源码与 IPA 符号脱节。

## 配置

首次运行自动生成配置：

```
/var/mobile/Library/Preferences/com.qqex.plist
```

修改后重启 QQ 生效。示例：

```xml
<dict>
    <key>RemoveSplashAds</key><true/>
    <key>HiddenDrawerKeywords</key>
    <array>
        <string>会员</string>
        <string>钱包</string>
        <string>游戏中心</string>
    </array>
    <key>VerboseLog</key><false/>
</dict>
```

调试日志：`/tmp/qqex_tweak.log`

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
- 等级任务自动完成仅点击页面内可见的「完成 / 领取 / 去完成」按钮，无法代替需要真实浏览、互动或付费的任务。
- 仅针对 QQ 9.3.90 验证；大版本更新后需重新分析符号并运行 `verify_hooks.py`。

## 免责声明

本项目仅用于个人学习与本地使用，请遵守当地法律法规及软件服务条款。作者不对使用后果负责。
