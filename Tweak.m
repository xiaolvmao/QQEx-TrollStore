//
//  QQEx.dylib — QQ for iOS optimization tweak (TrollStore / TrollFools)
//  Target: com.tencent.mqq  9.3.90 (build 9.3.90.610), iOS 15.0+, arm64
//
//  Self-contained hooking: only libobjc + Foundation + UIKit are used.
//  No CydiaSubstrate / Substitute dependency (required for TrollStore).
//
//  Strategy: the App Store binary is DRM-encrypted, so method bodies cannot be
//  statically dumped. Instead the tweak scans the *runtime* Objective-C class
//  list at load time and hooks every implementation of a verified selector.
//  All selector names below were verified against the unencrypted __RODATA
//  __objc_methname section of QQ 9.3.90.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <stdarg.h>

#pragma mark - Logging

static NSString *const QQExLogPath = @"/tmp/qqex_tweak.log";

static void QQExLog(NSString *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    NSString *line = [NSString stringWithFormat:@"[QQEx] %@\n", msg];
    const char *path = [QQExLogPath fileSystemRepresentation];
    FILE *fp = fopen(path, "a");
    if (fp) {
        fputs([line UTF8String], fp);
        fclose(fp);
    }
}

#pragma mark - Preferences

static NSString *const QQExPrefsID = @"com.qqex.plist";

static NSDictionary *QQExDefaultPrefs(void) {
    return @{
        @"RemoveSplashAds":        @YES,
        @"RemoveFeedAds":          @YES,
        @"RemoveBannerAds":        @YES,
        @"RemovePopAds":           @YES,
        @"RemoveUpdateTips":       @YES,
        @"HideDrawerRedDots":      @YES,
        @"DisableShakeAd":         @YES,
        @"HideVipEntries":         @YES,
        @"DisableAutoUpdateCheck": @YES,
        @"HideGroupTopBanner":     @YES,
        @"HideDrawerItems":        @YES,
        @"HiddenDrawerKeywords":   @[ @"会员", @"钱包", @"游戏中心", @"看点", @"附近", @"购物" ],
        @"HiddenDrawerAppIDs":     @[],
        @"AutoCompleteLevelTasks": @NO,
        @"VerboseLog":             @NO,
    };
}

static NSString *QQExPrefsPath(void) {
    NSString *home = NSHomeDirectory();
    NSString *p1 = [home stringByAppendingPathComponent:@"Library/Preferences/com.qqex.plist"];
    // TrollStore apps are unsandboxed; fall back to the global preferences dir.
    NSString *p2 = @"/var/mobile/Library/Preferences/com.qqex.plist";
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm isWritableFileAtPath:[p1 stringByDeletingLastPathComponent]] || [fm fileExistsAtPath:p1]) {
        return p1;
    }
    if ([fm isWritableFileAtPath:[p2 stringByDeletingLastPathComponent]] || [fm fileExistsAtPath:p2]) {
        return p2;
    }
    return p1;
}

static NSMutableDictionary *QQExPrefsCache = nil;

static NSDictionary *QQExPrefs(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        QQExPrefsCache = [QQExDefaultPrefs() mutableCopy];
        NSString *path = QQExPrefsPath();
        NSDictionary *fromDisk = [NSDictionary dictionaryWithContentsOfFile:path];
        if (fromDisk) {
            [QQExPrefsCache addEntriesFromDictionary:fromDisk];
        } else {
            [QQExPrefsCache writeToFile:path atomically:YES];
            QQExLog(@"created default prefs at %@", path);
        }
    });
    return QQExPrefsCache;
}

static void QQExSetFlag(NSString *key, BOOL value) {
    QQExPrefs(); // ensure loaded
    QQExPrefsCache[key] = @(value);
    [QQExPrefsCache writeToFile:QQExPrefsPath() atomically:YES];
    QQExLog(@"set %@ = %@", key, value ? @"YES" : @"NO");
}

static BOOL QQExFlag(NSString *key) {
    id v = QQExPrefs()[key];
    return v ? [v boolValue] : NO;
}

static NSArray *QQExArray(NSString *key) {
    id v = QQExPrefs()[key];
    return [v isKindOfClass:[NSArray class]] ? v : @[];
}

#pragma mark - Generic FALSE IMPs (BOOL-returning methods, any arity)

// On arm64 integer/pointer args all arrive in x0..x7, so treating every
// argument as `id` is safe when we simply ignore them and return NO.
static BOOL QQExFalse0(id self, SEL _cmd) { (void)self; (void)_cmd; return NO; }
static BOOL QQExFalse1(id self, SEL _cmd, id a1) { (void)self;(void)_cmd;(void)a1; return NO; }
static BOOL QQExFalse2(id self, SEL _cmd, id a1, id a2) { (void)self;(void)_cmd;(void)a1;(void)a2; return NO; }
static BOOL QQExFalse3(id self, SEL _cmd, id a1, id a2, id a3) { (void)self;(void)_cmd;(void)a1;(void)a2;(void)a3; return NO; }
static BOOL QQExFalse4(id self, SEL _cmd, id a1, id a2, id a3, id a4) { (void)self;(void)_cmd;(void)a1;(void)a2;(void)a3;(void)a4; return NO; }

static IMP QQExFalseIMPForArgCount(unsigned int numberOfArgs) {
    unsigned int userArgs = numberOfArgs >= 2 ? numberOfArgs - 2 : 0;
    switch (userArgs) {
        case 0: return (IMP)QQExFalse0;
        case 1: return (IMP)QQExFalse1;
        case 2: return (IMP)QQExFalse2;
        case 3: return (IMP)QQExFalse3;
        default: return (IMP)QQExFalse4;
    }
}

#pragma mark - Class filtering

// Avoid touching Apple/system classes even if they happen to share a selector.
static BOOL QQExIsSystemClass(const char *name) {
    if (!name || name[0] == '\0') return YES;
    static const char *prefixes[] = {
        "NS", "UI", "CA", "CG", "CF", "AV", "PK", "SK", "CN", "PH",
        "GL", "MT", "SF", "NW", "OS", "Swift", "swift", "_", "__",
        "ObjectiveC", "JS", "WK", "IDE", "DVT", "XCTest"
    };
    for (size_t i = 0; i < sizeof(prefixes)/sizeof(prefixes[0]); i++) {
        if (strncmp(name, prefixes[i], strlen(prefixes[i])) == 0) return YES;
    }
    return NO;
}

static Method QQExFindOwnMethod(Class cls, SEL sel) {
    unsigned int count = 0;
    Method *list = class_copyMethodList(cls, &count);
    Method found = NULL;
    for (unsigned int i = 0; i < count; i++) {
        if (method_getName(list[i]) == sel) { found = list[i]; break; }
    }
    free(list);
    return found;
}

// 全局去重集合：QQ 部分类/分类是懒加载的，启动后需要重扫；
// 这些集合保证同一 Method / 同一个 Cell 类不会被重复包装。
static NSMutableSet *QQExHookedMethods = nil;
static NSMutableSet *QQExHookedCellClasses = nil;
static BOOL QQExDrawerEntryHookInstalled = NO;

#pragma mark - Core: hook every implementation of a BOOL selector

static NSInteger QQExHookBoolSelector(NSString *selName) {
    SEL sel = NSSelectorFromString(selName);
    if (!sel) return 0;

    unsigned int classCount = objc_getClassList(NULL, 0);
    if (classCount == 0) return 0;
    Class *classes = (Class *)calloc(classCount, sizeof(Class));
    objc_getClassList(classes, classCount);

    NSInteger hooked = 0;

    for (unsigned int i = 0; i < classCount; i++) {
        Class cls = classes[i];
        if (QQExIsSystemClass(class_getName(cls))) continue;

        Method m = QQExFindOwnMethod(cls, sel);
        if (!m) {
            // also inspect the metaclass for class methods
            Class meta = object_getClass(cls);
            if (meta) m = QQExFindOwnMethod(meta, sel);
        }
        if (!m) continue;

        NSValue *key = [NSValue valueWithPointer:(void *)m];
        if ([QQExHookedMethods containsObject:key]) continue;

        char retType[32] = {0};
        method_getReturnType(m, retType, sizeof(retType));
        if (retType[0] != 'c' && retType[0] != 'B') continue; // not BOOL

        IMP replacement = QQExFalseIMPForArgCount(method_getNumberOfArguments(m));
        method_setImplementation(m, replacement);
        [QQExHookedMethods addObject:key];
        hooked++;
        if (QQExFlag(@"VerboseLog")) {
            QQExLog(@"hooked BOOL %@ on %@", selName, NSStringFromClass(cls));
        }
    }

    free(classes);
    return hooked;
}

#pragma mark - Drawer (sidebar) filtering

static BOOL QQExStringMatches(id obj, NSArray *keywords) {
    if (!obj) return NO;
    NSString *s = nil;
    if ([obj isKindOfClass:[NSString class]]) s = obj;
    else s = [obj description];
    if (!s || s.length == 0) return NO;
    for (id k in keywords) {
        if (![k isKindOfClass:[NSString class]]) continue;
        if ([s rangeOfString:k options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    }
    return NO;
}

// Data-level filtering: QQ calls this to decide whether a drawer entry shows.
static NSInteger QQExHookDrawerEntryCheck(void) {
    if (QQExDrawerEntryHookInstalled) return 0;
    NSString *selName = @"checkDrawerEntryShowWithAppid:";
    SEL sel = NSSelectorFromString(selName);
    if (!sel) return 0;

    NSInteger hooked = 0;
    NSArray *appIDs = QQExArray(@"HiddenDrawerAppIDs");
    if (appIDs.count == 0) {
        // Still hook: the config may be edited and the dylib re-injected later.
    }

    unsigned int classCount = objc_getClassList(NULL, 0);
    Class *classes = (Class *)calloc(classCount, sizeof(Class));
    objc_getClassList(classes, classCount);
    for (unsigned int i = 0; i < classCount; i++) {
        Class cls = classes[i];
        if (QQExIsSystemClass(class_getName(cls))) continue;
        Method m = QQExFindOwnMethod(cls, sel);
        if (!m) {
            Class meta = object_getClass(cls);
            if (meta) m = QQExFindOwnMethod(meta, sel);
        }
        if (!m) continue;
        NSValue *key = [NSValue valueWithPointer:(void *)m];
        if ([QQExHookedMethods containsObject:key]) continue;

        char retType[32] = {0};
        method_getReturnType(m, retType, sizeof(retType));
        if (retType[0] != 'c' && retType[0] != 'B') continue;

        IMP original = method_getImplementation(m);
        IMP replacement = imp_implementationWithBlock(^BOOL(id self, id appid) {
            if ([self class] == nil) return NO;
            if (QQExStringMatches(appid, appIDs)) return NO;
            BOOL (*fn)(id, SEL, id) = (BOOL (*)(id, SEL, id))original;
            return fn(self, sel, appid);
        });
        method_setImplementation(m, replacement);
        [QQExHookedMethods addObject:key];
        hooked++;
        QQExLog(@"hooked drawer entry check on %@", NSStringFromClass(cls));
    }
    free(classes);
    if (hooked > 0) QQExDrawerEntryHookInstalled = YES;
    return hooked;
}

// Collect label text recursively so we can hide cells by visible title.
static NSString *QQExCollectText(UIView *view, int depth) {
    if (!view || depth > 5) return @"";
    NSMutableString *out = [NSMutableString string];
    if ([view isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)view).text;
        if (t.length) [out appendFormat:@"%@ ", t];
    } else if ([view isKindOfClass:[UIButton class]]) {
        NSString *t = [((UIButton *)view) titleForState:UIControlStateNormal];
        if (t.length) [out appendFormat:@"%@ ", t];
    }
    for (UIView *sub in view.subviews) {
        [out appendString:QQExCollectText(sub, depth + 1)];
    }
    return out;
}

static void QQExScrubCell(UIView *cell) {
    if (!QQExFlag(@"HideDrawerItems")) return;
    NSArray *keywords = QQExArray(@"HiddenDrawerKeywords");
    if (keywords.count == 0) return;
    NSString *text = QQExCollectText(cell, 0);
    if (QQExStringMatches(text, keywords)) {
        cell.hidden = YES;
        cell.alpha = 0.0;
        cell.userInteractionEnabled = NO;
        if (QQExFlag(@"VerboseLog")) QQExLog(@"hidden drawer cell: %@", text);
    } else {
        // Cells are reused: restore state when the item is not blacklisted.
        if (cell.hidden) {
            cell.hidden = NO;
            cell.alpha = 1.0;
            cell.userInteractionEnabled = YES;
        }
    }
}

// Hook layoutSubviews only on classes that implement it themselves, so we
// never accidentally modify UIView's global implementation.
static void QQExHookDrawerCellClass(NSString *className) {
    Class cls = objc_getClass([className UTF8String]);
    if (!cls) return;
    if ([QQExHookedCellClasses containsObject:className]) return;
    [QQExHookedCellClasses addObject:className];
    SEL sel = @selector(layoutSubviews);
    Method own = QQExFindOwnMethod(cls, sel);
    if (!own) {
        Method inherited = class_getInstanceMethod(cls, sel);
        IMP superImp = inherited ? method_getImplementation(inherited) : NULL;
        IMP newImp = imp_implementationWithBlock(^(id cell) {
            if (superImp) ((void (*)(id, SEL))superImp)(cell, sel);
            QQExScrubCell(cell);
        });
        class_addMethod(cls, sel, newImp, "v@:");
    } else {
        IMP original = method_getImplementation(own);
        IMP newImp = imp_implementationWithBlock(^(id cell) {
            ((void (*)(id, SEL))original)(cell, sel);
            QQExScrubCell(cell);
        });
        method_setImplementation(own, newImp);
    }
    QQExLog(@"installed drawer cell filter on %@", className);
}

#pragma mark - Feature wiring

#pragma mark - In-app settings entry

static BOOL QQExSettingsEntryInstalled = NO;

static void QQExPresentSettings(id settingsVC) {
    if (!settingsVC) return;
    NSArray *defs = @[
        @{ @"key": @"RemoveSplashAds",        @"title": @"屏蔽开屏/启动广告" },
        @{ @"key": @"RemoveFeedAds",          @"title": @"屏蔽信息流广告" },
        @{ @"key": @"RemoveBannerAds",        @"title": @"屏蔽横幅广告" },
        @{ @"key": @"RemovePopAds",           @"title": @"屏蔽弹窗/遮罩广告" },
        @{ @"key": @"RemoveUpdateTips",       @"title": @"屏蔽更新提示" },
        @{ @"key": @"HideDrawerRedDots",      @"title": @"隐藏侧边栏红点" },
        @{ @"key": @"DisableShakeAd",         @"title": @"关闭摇一摇广告" },
        @{ @"key": @"HideVipEntries",         @"title": @"隐藏会员营销入口" },
        @{ @"key": @"DisableAutoUpdateCheck", @"title": @"关闭自动检查更新" },
        @{ @"key": @"HideGroupTopBanner",     @"title": @"隐藏群聊顶部横幅" },
        @{ @"key": @"HideDrawerItems",        @"title": @"隐藏指定侧边栏项目" },
        @{ @"key": @"AutoCompleteLevelTasks", @"title": @"等级任务自动完成(实验)" },
    ];

    UIAlertController *sheet =
        [UIAlertController alertControllerWithTitle:@"QQEx 插件设置"
                                            message:@"开关修改后重启 QQ 生效"
                                     preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSDictionary *def in defs) {
        NSString *key = def[@"key"];
        BOOL on = QQExFlag(key);
        NSString *title = [NSString stringWithFormat:@"%@ %@", on ? @"✔" : @"✘", def[@"title"]];
        UIAlertAction *action = [UIAlertAction actionWithTitle:title
                                                         style:UIAlertActionStyleDefault
                                                       handler:^(UIAlertAction *a) {
            QQExSetFlag(key, !on);
        }];
        [sheet addAction:action];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"完成"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    if (sheet.popoverPresentationController) {
        UIView *source = [settingsVC view];
        sheet.popoverPresentationController.sourceView = source;
        sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX([source bounds]),
                                                                   CGRectGetMidY([source bounds]), 1, 1);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            [settingsVC presentViewController:sheet animated:YES completion:nil];
        } @catch (NSException *e) {
            QQExLog(@"present settings failed: %@", e);
        }
    });
}

static void QQExHookSettingsEntry(void) {
    if (QQExSettingsEntryInstalled) return;
    Class cls = objc_getClass("QQNewSettingsViewController");
    if (!cls) return;                 // 懒加载时由延迟重扫再试
    SEL sel = @selector(viewDidLoad);
    Method own = QQExFindOwnMethod(cls, sel);
    Method base = class_getInstanceMethod([UIViewController class], sel);
    IMP original = own ? method_getImplementation(own) : method_getImplementation(base);
    if (!original) return;

    SEL actionSel = NSSelectorFromString(@"qqex_openSettings");
    if (!class_getInstanceMethod(cls, actionSel)) {
        class_addMethod(cls, actionSel,
                        imp_implementationWithBlock(^(id vc) { QQExPresentSettings(vc); }),
                        "v@:");
    }

    IMP replacement = imp_implementationWithBlock(^(id vc) {
        ((void (*)(id, SEL))original)(vc, sel);
        @try {
            UIBarButtonItem *item =
                [[UIBarButtonItem alloc] initWithTitle:@"QQEx"
                                                 style:UIBarButtonItemStylePlain
                                                target:vc
                                                action:actionSel];
            UINavigationItem *navItem = [vc navigationItem];
            NSMutableArray *items = [[navItem rightBarButtonItems] mutableCopy];
            if (!items) items = [NSMutableArray array];
            [items addObject:item];
            [navItem setRightBarButtonItems:items];
        } @catch (NSException *e) {
            QQExLog(@"add settings entry failed: %@", e);
        }
    });

    if (own) method_setImplementation(own, replacement);
    else class_addMethod(cls, sel, replacement, "v@:");
    QQExSettingsEntryInstalled = YES;
    QQExLog(@"installed settings entry on %@", NSStringFromClass(cls));
}

#pragma mark - Level task auto completion (experimental, opt-in)

static NSValue *QQExLastTaskVCKey = nil;

static void QQExAutoTapButtonsInView(UIView *view, NSMutableSet *tapped) {
    if (!view) return;
    if ([view isKindOfClass:[UIButton class]]) {
        UIButton *btn = (UIButton *)view;
        NSString *t = [btn titleForState:UIControlStateNormal] ?: @"";
        if ([t rangeOfString:@"领取"].location != NSNotFound ||
            [t rangeOfString:@"完成"].location != NSNotFound ||
            [t rangeOfString:@"去完成"].location != NSNotFound) {
            NSValue *key = [NSValue valueWithPointer:(__bridge void *)btn];
            if (![tapped containsObject:key]) {
                [tapped addObject:key];
                [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
                QQExLog(@"auto-tapped task button: %@", t);
            }
        }
    }
    for (UIView *sub in view.subviews) QQExAutoTapButtonsInView(sub, tapped);
}

static void QQExAutoTryCompleteTaskPage(id vc) {
    if (!QQExFlag(@"AutoCompleteLevelTasks")) return;
    NSString *name = NSStringFromClass([vc class]);
    NSString *title = [vc title] ?: @"";
    BOOL isLevelPage =
        ([name rangeOfString:@"Level"].location != NSNotFound) ||
        ([name rangeOfString:@"Growth"].location != NSNotFound) ||
        ([title rangeOfString:@"等级"].location != NSNotFound) ||
        ([title rangeOfString:@"成长"].location != NSNotFound);
    if (!isLevelPage) return;

    NSValue *key = [NSValue valueWithPointer:(__bridge void *)vc];
    if ([QQExLastTaskVCKey isEqual:key]) return;   // 同一个页面只安排一次
    QQExLastTaskVCKey = key;

    NSMutableSet *tapped = [NSMutableSet set];
    for (int i = 0; i < 4; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((1.0 + i * 2.0) * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            NSUInteger before = tapped.count;
            @try {
                QQExAutoTapButtonsInView([vc view], tapped);
            } @catch (NSException *e) {
                QQExLog(@"auto task tap failed: %@", e);
            }
            QQExLog(@"auto task pass %d tapped %lu", i, (unsigned long)(tapped.count - before));
        });
    }
}

static void QQExHookViewControllerAppearance(void) {
    Class cls = [UIViewController class];
    SEL sel = @selector(viewDidAppear:);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    IMP original = method_getImplementation(m);
    if (!original) return;
    IMP replacement = imp_implementationWithBlock(^(id vc, BOOL animated) {
        ((void (*)(id, SEL, BOOL))original)(vc, sel, animated);
        QQExAutoTryCompleteTaskPage(vc);
    });
    method_setImplementation(m, replacement);
    QQExLog(@"installed level-task page automation hook");
}

static NSInteger QQExApplyFeatures(void) {
    NSInteger total = 0;

    // 1. Splash / launch ads
    if (QQExFlag(@"RemoveSplashAds")) {
        NSArray *sels = @[
            @"canShowSplashAd:isReport:isColdLaunch:",
            @"canShowGdtSplashAdAndIsNeedReport:isColdlaunch:",
            @"canShowSplashAdAtHotLaunchEnterForeground",
            @"canShowGdtHotlaunchSplashAd",
            @"canShowGdtHotlaunchRealTimeNormalSplashAd",
            @"canShowGdtHotlaunchRealTimeOlympicSplashAd",
            @"canShowGDTSplash",
            @"canShowSplash",
        ];
        for (NSString *s in sels) total += QQExHookBoolSelector(s);
    }

    // 2. Feed ads
    if (QQExFlag(@"RemoveFeedAds")) {
        total += QQExHookBoolSelector(@"canShowAdFlagInForwardFeed:count:");
        total += QQExHookBoolSelector(@"isShowAd");
    }

    // 3. Banner ads
    if (QQExFlag(@"RemoveBannerAds")) {
        total += QQExHookBoolSelector(@"canShowBanner");
        total += QQExHookBoolSelector(@"canShowBanner:");
        total += QQExHookBoolSelector(@"canShowMiniAppListViewBanner");
        total += QQExHookBoolSelector(@"canShowSmallHomePushBanner");
        total += QQExHookBoolSelector(@"canShowFastCommentBanner");
        total += QQExHookBoolSelector(@"canShowWangZhePlayTogetherBanner");
    }

    // 4. Popup / mask ads
    if (QQExFlag(@"RemovePopAds")) {
        total += QQExHookBoolSelector(@"canShowPopAd");
        total += QQExHookBoolSelector(@"canShowPopBanner:");
        total += QQExHookBoolSelector(@"canShowMaskAd");
        total += QQExHookBoolSelector(@"canShowFullScreenMaskAd:");
    }

    // 5. Update prompts
    if (QQExFlag(@"RemoveUpdateTips")) {
        total += QQExHookBoolSelector(@"shouldShowUpdateTips");
        total += QQExHookBoolSelector(@"canShownUpdateTips");
    }

    // 6. Drawer red dots
    if (QQExFlag(@"HideDrawerRedDots")) {
        total += QQExHookBoolSelector(@"shouldShowDrawerRedPoint");
        total += QQExHookBoolSelector(@"shouldShowDrawerHeaderRedPoint");
    }

    // 7. Shake-to-ad
    if (QQExFlag(@"DisableShakeAd")) {
        total += QQExHookBoolSelector(@"shakeToShow");
    }

    // 8. VAS / VIP marketing entries
    if (QQExFlag(@"HideVipEntries")) {
        total += QQExHookBoolSelector(@"canShowVASVipAddonEntry");
    }

    // 9. Group top banner
    if (QQExFlag(@"HideGroupTopBanner")) {
        total += QQExHookBoolSelector(@"canShowNewBannerView:");
    }

    // 10. Auto update check
    if (QQExFlag(@"DisableAutoUpdateCheck")) {
        total += QQExHookBoolSelector(@"isAutoCheckUpdate");
    }

    // 11. Sidebar items (data + view level)
    total += QQExHookDrawerEntryCheck();
    NSArray *cellClasses = @[
        @"DrawerTableViewCell",
        @"DrawerDynamicIconViewCell",
        @"NewDrawerButton",
        @"DecorateDrawerTableViewCell",
    ];
    for (NSString *c in cellClasses) QQExHookDrawerCellClass(c);

    // 12. In-app settings entry (QQ 设置页右上角 QQEx)
    QQExHookSettingsEntry();

    QQExLog(@"installed %ld BOOL hooks", (long)total);
    return total;
}

#pragma mark - Late rescan

// 部分 QQ 类和分类是运行时才注册的（懒加载 / dlopen）。
// 在 App 启动完成及延迟时间点重扫，避免漏 hook；全局集合保证不会重复包装。
static void QQExScheduleLateRescan(void) {
    void (^rescan)(void) = ^{
        @autoreleasepool {
            NSInteger added = QQExApplyFeatures();
            QQExLog(@"late rescan installed %ld additional hooks", (long)added);
        }
    };
    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidFinishLaunchingNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) { rescan(); }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), rescan);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), rescan);
}

#pragma mark - Entry point

__attribute__((constructor)) static void QQExInit(void) {
    @autoreleasepool {
        QQExHookedMethods = [NSMutableSet set];
        QQExHookedCellClasses = [NSMutableSet set];
        QQExLog(@"========== QQEx loaded ==========");
        QQExLog(@"bundle: %@  version: %@",
                [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleIdentifier"],
                [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"]);
        @try {
            QQExApplyFeatures();
            if (QQExFlag(@"AutoCompleteLevelTasks")) {
                QQExHookViewControllerAppearance();
            }
            QQExScheduleLateRescan();
            QQExLog(@"initialization complete");
        } @catch (NSException *e) {
            QQExLog(@"FATAL: %@", e);
        }
    }
}
