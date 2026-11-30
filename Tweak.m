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

// v1.2.4: 日志改为多路径冗余写入。TrollStore 下 /tmp 是 app 私有临时目录，
// 系统会随时清理且 Filza 里位置不直观，单写 /tmp 经常导致「打开开关后日志为空」。
static NSString *const QQExLogLegacyPath = @"/tmp/qqex_tweak.log";

static NSString *QQExLogPrimaryPath(void) {
    static NSString *path = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *candidates = @[
            @"/var/mobile/Documents/QQEx/qqex_tweak.log",
            [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/QQEx/qqex_tweak.log"],
            [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Preferences/qqex_tweak.log"],
        ];
        NSFileManager *fm = [NSFileManager defaultManager];
        for (NSString *c in candidates) {
            NSString *dir = [c stringByDeletingLastPathComponent];
            if ([fm isWritableFileAtPath:dir] || [fm fileExistsAtPath:c]) {
                [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
                path = c;
                break;
            }
        }
        if (!path) path = QQExLogLegacyPath;
    });
    return path;
}

static NSArray *QQExLogAllPaths(void) {
    NSMutableArray *a = [NSMutableArray arrayWithObject:QQExLogPrimaryPath()];
    if (![QQExLogLegacyPath isEqualToString:QQExLogPrimaryPath()]) [a addObject:QQExLogLegacyPath];
    return a;
}

static void QQExLog(NSString *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    NSString *line = [NSString stringWithFormat:@"[QQEx] %@\n", msg];
    const char *utf8 = [line UTF8String];
    for (NSString *p in QQExLogAllPaths()) {
        FILE *fp = fopen([p fileSystemRepresentation], "a");
        if (fp) {
            fputs(utf8, fp);
            fclose(fp);
        }
    }
}

// v1.2.4 性能修复：原实现每次 hook 调用都做 NSString 分配 + @synchronized 全局锁，
// 空间 feed 的高频 BOOL 判定（每个 cell 多次）会明显掉帧。
// 改为纯 C 的 SEL 指针数组去重：无对象分配、无锁，只在首次命中时写一次日志。
#define QQEX_LOG_HIT_SLOTS 256
static SEL QQExHitSELs[QQEX_LOG_HIT_SLOTS];
static volatile int QQExHitCount = 0;

static void QQExLogHit(SEL sel, BOOL isVoidHook) {
    if (!sel) return;
    int n = __sync_fetch_and_add(&QQExHitCount, 0);
    for (int i = 0; i < n; i++) {
        if (QQExHitSELs[i] == sel) return;   // SEL 是全局唯一指针，直接比较即可
    }
    if (n >= QQEX_LOG_HIT_SLOTS) return;
    int slot = __sync_fetch_and_add(&QQExHitCount, 1);
    if (slot >= QQEX_LOG_HIT_SLOTS) return;
    QQExHitSELs[slot] = sel;
    QQExLog(@"HIT %@ %@", isVoidHook ? @"void" : @"bool", NSStringFromSelector(sel));
}

// 供设置面板「导出日志」使用：合并所有候选路径，限制大小避免复制出超长文本。
static NSString *QQExLogText(void) {
    NSMutableString *all = [NSMutableString string];
    for (NSString *p in QQExLogAllPaths()) {
        NSData *data = [NSData dataWithContentsOfFile:p];
        if (!data || data.length == 0) continue;
        const NSUInteger maxBytes = 120 * 1024;
        if (data.length > maxBytes) {
            data = [data subdataWithRange:NSMakeRange(data.length - maxBytes, maxBytes)];
        }
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (text.length) {
            [all appendFormat:@"----- %@ -----\n%@\n", p, text];
        }
    }
    if (all.length) return all;
    // 日志真的为空时给出可诊断信息，而不是一个空白字符串。
    NSMutableString *diag = [NSMutableString stringWithString:@"(日志为空) 候选路径状态:\n"];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in QQExLogAllPaths()) {
        BOOL exists = [fm fileExistsAtPath:p];
        unsigned long long size = exists ? [[[fm attributesOfItemAtPath:p error:nil] objectForKey:NSFileSize] unsignedLongLongValue] : 0;
        [diag appendFormat:@"%@ exists=%@ size=%llu writable=%@\n",
            p, exists ? @"YES" : @"NO", size,
            [fm isWritableFileAtPath:[p stringByDeletingLastPathComponent]] ? @"YES" : @"NO"];
    }
    return diag;
}

#pragma mark - Preferences

static NSString *const QQExPrefsID = @"com.qqex.plist";

static NSDictionary *QQExDefaultPrefs(void) {
    return @{
        // 广告 / 干扰
        @"RemoveSplashAds":        @YES,
        @"RemoveFeedAds":          @YES,
        @"RemoveQzoneAds":         @YES,
        @"RemoveBannerAds":        @YES,
        @"RemovePopAds":           @YES,
        @"RemoveUpdateTips":       @YES,
        @"DisableAutoUpdateCheck": @YES,
        @"DisableShakeAd":         @YES,
        @"HideGroupTopBanner":     @YES,
        @"HideVipEntries":         @YES,
        @"HideDrawerRedDots":      @YES,

        // 侧边栏：营销推广类默认隐藏，实用功能类默认保留（均可单独开关）
        @"HideDrawer_Member":      @YES,
        @"HideDrawer_Wallet":      @YES,
        @"HideDrawer_GameCenter":  @YES,
        @"HideDrawer_Kandian":     @YES,
        @"HideDrawer_Nearby":      @YES,
        @"HideDrawer_Shopping":    @YES,
        @"HideDrawer_Live":        @YES,
        @"HideDrawer_Decoration":  @YES,
        @"HideDrawer_FreeTraffic": @YES,
        @"HideDrawer_Party":       @YES,
        @"HideDrawer_Pet":         @YES,
        @"HideDrawer_Video":       @YES,
        @"HideDrawer_Channel":     @NO,
        @"HideDrawer_Album":       @NO,
        @"HideDrawer_Favorite":    @NO,
        @"HideDrawer_File":        @NO,
        @"HideDrawer_Mail":        @NO,
        @"HideDrawer_SignIn":      @NO,

        @"HiddenDrawerAppIDs":     @[],
        @"VerboseLog":             @NO,
    };
}

// 侧边栏完整清单：每项独立开关，keywords 用于在 cell 文本中匹配。
// 覆盖 QQ 新版抽屉的全部常见入口（依据 IPA 中的 Drawer*Entry 类与字符串）。
static NSArray *QQExDrawerItemDefinitions(void) {
    return @[
        @{ @"key":@"HideDrawer_Member",      @"title":@"会员 / 超级会员",   @"keywords":@[ @"超级会员", @"大会员", @"会员中心", @"会员", @"黄钻", @"钻戒" ] },
        @{ @"key":@"HideDrawer_Wallet",      @"title":@"钱包",              @"keywords":@[ @"钱包", @"付款码" ] },
        @{ @"key":@"HideDrawer_GameCenter",  @"title":@"游戏中心 / 小游戏",  @"keywords":@[ @"游戏中心", @"小游戏" ] },
        @{ @"key":@"HideDrawer_Kandian",     @"title":@"看点",              @"keywords":@[ @"看点", @"买买" ] },
        @{ @"key":@"HideDrawer_Nearby",      @"title":@"附近",              @"keywords":@[ @"附近" ] },
        @{ @"key":@"HideDrawer_Shopping",    @"title":@"购物",              @"keywords":@[ @"购物", @"京喜" ] },
        @{ @"key":@"HideDrawer_Live",        @"title":@"直播",              @"keywords":@[ @"直播" ] },
        @{ @"key":@"HideDrawer_Decoration",  @"title":@"个性装扮 / 厘米秀",  @"keywords":@[ @"个性装扮", @"装扮", @"厘米秀" ] },
        @{ @"key":@"HideDrawer_FreeTraffic", @"title":@"免流量 / 王卡",      @"keywords":@[ @"免流量", @"王卡" ] },
        @{ @"key":@"HideDrawer_Party",       @"title":@"一起派对",          @"keywords":@[ @"派对" ] },
        @{ @"key":@"HideDrawer_Pet",         @"title":@"宠物 / 云宠",        @"keywords":@[ @"宠物", @"云宠" ] },
        @{ @"key":@"HideDrawer_Video",       @"title":@"腾讯视频",          @"keywords":@[ @"腾讯视频", @"影视" ] },
        @{ @"key":@"HideDrawer_Channel",     @"title":@"频道",              @"keywords":@[ @"频道" ] },
        @{ @"key":@"HideDrawer_Album",       @"title":@"相册",              @"keywords":@[ @"相册" ] },
        @{ @"key":@"HideDrawer_Favorite",    @"title":@"收藏",              @"keywords":@[ @"收藏" ] },
        @{ @"key":@"HideDrawer_File",        @"title":@"文件 / 文件助手",    @"keywords":@[ @"文件助手", @"文件", @"微云" ] },
        @{ @"key":@"HideDrawer_Mail",        @"title":@"邮箱提醒",          @"keywords":@[ @"邮箱" ] },
        @{ @"key":@"HideDrawer_SignIn",      @"title":@"签到",              @"keywords":@[ @"签到" ] },
    ];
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

// 汇总所有已开启「隐藏」的侧边栏项关键词；设置面板改开关后即时生效。
static NSArray *QQExActiveDrawerKeywords(void) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSDictionary *def in QQExDrawerItemDefinitions()) {
        if (QQExFlag(def[@"key"])) {
            [all addObjectsFromArray:def[@"keywords"]];
        }
    }
    return all;
}

#pragma mark - Generic FALSE IMPs (BOOL-returning methods, any arity)

// On arm64 integer/pointer args all arrive in x0..x7, so treating every
// argument as `id` is safe when we simply ignore them and return NO.
static BOOL QQExFalse0(id self, SEL _cmd) { (void)self; QQExLogHit(_cmd, NO); return NO; }
static BOOL QQExFalse1(id self, SEL _cmd, id a1) { (void)self;(void)a1; QQExLogHit(_cmd, NO); return NO; }
static BOOL QQExFalse2(id self, SEL _cmd, id a1, id a2) { (void)self;(void)a1;(void)a2; QQExLogHit(_cmd, NO); return NO; }
static BOOL QQExFalse3(id self, SEL _cmd, id a1, id a2, id a3) { (void)self;(void)a1;(void)a2;(void)a3; QQExLogHit(_cmd, NO); return NO; }
static BOOL QQExFalse4(id self, SEL _cmd, id a1, id a2, id a3, id a4) { (void)self;(void)a1;(void)a2;(void)a3;(void)a4; QQExLogHit(_cmd, NO); return NO; }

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

// void 无操作 IMP：用于「发广告请求」类方法，直接吞掉调用，不拉广告。
// On arm64 ignoring all args is safe regardless of arity.
static void QQExVoidNoOp0(id self, SEL _cmd) { (void)self; QQExLogHit(_cmd, YES); }
static void QQExVoidNoOp(id self, SEL _cmd, ...) { (void)self; QQExLogHit(_cmd, YES); }

// v1.2.4: 带 completion: 的广告请求若直接 no-op，上层会一直等回调，表现为
// 空间 feed 卡住/转圈。这里记录每个 selector 的 block 参数位置，吞请求时
// 主动以空结果触发一次 success block，让上层正常结束 loading。
static NSMutableDictionary *QQExVoidBlockPositions = nil;

static BOOL QQExIsBlockObject(id obj) {
    if (!obj) return NO;
    Class cls = object_getClass(obj);
    const char *name = cls ? class_getName(cls) : "";
    return name && strstr(name, "Block") != NULL;
}

static void QQExVoidCompleteBlocks(id self, SEL _cmd, ...) {
    (void)self;
    QQExLogHit(_cmd, YES);
    if (!QQExVoidBlockPositions) return;
    NSArray *positions = QQExVoidBlockPositions[NSStringFromSelector(_cmd)];
    if (!positions.count) return;

    int maxIdx = 0;
    for (NSNumber *n in positions) {
        int i = n.intValue;
        if (i > maxIdx) maxIdx = i;
    }
    if (maxIdx >= 16) return;

    id args[16] = {0};
    va_list ap;
    va_start(ap, _cmd);
    for (int i = 0; i <= maxIdx; i++) args[i] = va_arg(ap, id);
    va_end(ap);

    // 只触发第一个 block（通常是 success/completion），传空结果；不触发 fail，
    // 避免上层误判请求失败后反复重试。
    for (NSNumber *n in positions) {
        id blk = args[n.intValue];
        if (QQExIsBlockObject(blk)) {
            // ARC 禁止 id -> 函数指针直接转换，需经 __bridge void * 中转。
            void *raw = (__bridge void *)blk;
            void (*call)(id, id, id) = (void (*)(id, id, id))raw;
            @try {
                call(blk, nil, nil);
            } @catch (NSException *e) {
                QQExLog(@"completion callback failed: %@", e);
            }
            break;
        }
    }
}

// 从方法签名里找出 block 参数（编码为 @?）相对 self/_cmd 的偏移。
static NSArray *QQExBlockArgumentPositions(Method m) {
    NSMutableArray *positions = [NSMutableArray array];
    if (!m) return positions;
    unsigned int nargs = method_getNumberOfArguments(m);
    for (unsigned int a = 2; a < nargs && a < 18; a++) {
        char type[16] = {0};
        method_getArgumentType(m, a, type, sizeof(type));
        if (type[0] == '@' && type[1] == '?') [positions addObject:@(a - 2)];
    }
    return positions;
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

// v1.2.4 性能修复：QQ 注册了上万个 Objective-C 类。原实现里每个 selector 都要
// objc_getClassList + 逐类 class_copyMethodList，乘法下来在主线程会造成数秒卡顿，
// 2s/6s 两次重扫又各来一遍。这里把类列表缓存，一次获取、所有 hook 复用。
static Class *QQExClassCache = NULL;
static unsigned int QQExClassCount = 0;

// v1.2.4: 一次性建立 selector -> Method 索引。原实现每个 selector 都对所有类做
// class_copyMethodList（80 × 上万类 ≈ 百万次 malloc/free），是启动卡顿主因。
// 索引按 SEL 指针（NSValue）为键，一轮扫描建好，所有 hook 直接查表。
static NSMutableDictionary *QQExMethodIndex = nil;   // NSValue(SEL) -> NSArray<NSValue(Method)>
static NSMutableDictionary *QQExMethodOwner = nil;   // NSValue(Method) -> NSString(类名)

static void QQExBuildMethodIndex(void) {
    QQExMethodIndex = [NSMutableDictionary dictionary];
    QQExMethodOwner = [NSMutableDictionary dictionary];
    unsigned int count = QQExClassCount;
    Class *classes = QQExClassCache;
    if (!classes) return;

    void (^indexList)(Method *, unsigned int, NSString *) = ^(Method *list, unsigned int mc, NSString *owner) {
        for (unsigned int j = 0; j < mc; j++) {
            SEL s = method_getName(list[j]);
            if (!s) continue;
            NSValue *selKey = [NSValue valueWithPointer:(void *)s];
            NSMutableArray *arr = QQExMethodIndex[selKey];
            if (!arr) {
                arr = [NSMutableArray array];
                QQExMethodIndex[selKey] = arr;
            }
            NSValue *mKey = [NSValue valueWithPointer:(void *)list[j]];
            [arr addObject:mKey];
            QQExMethodOwner[mKey] = owner;
        }
    };

    for (unsigned int i = 0; i < count; i++) {
        Class cls = classes[i];
        const char *cname = class_getName(cls);
        if (QQExIsSystemClass(cname)) continue;
        NSString *owner = [NSString stringWithUTF8String:cname] ?: @"?";

        unsigned int mc = 0;
        Method *list = class_copyMethodList(cls, &mc);
        if (list) { indexList(list, mc, owner); free(list); }

        Class meta = object_getClass(cls);
        if (meta) {
            mc = 0;
            list = class_copyMethodList(meta, &mc);
            if (list) { indexList(list, mc, owner); free(list); }
        }
    }
    QQExLog(@"method index built: %lu selectors", (unsigned long)QQExMethodIndex.count);
}

static void QQExRefreshClassCache(void) {
    free(QQExClassCache);
    QQExClassCache = NULL;
    QQExClassCount = objc_getClassList(NULL, 0);
    if (QQExClassCount == 0) return;
    QQExClassCache = (Class *)calloc(QQExClassCount, sizeof(Class));
    objc_getClassList(QQExClassCache, QQExClassCount);
    QQExBuildMethodIndex();
}

static NSArray *QQExMethodsForSelector(NSString *selName) {
    SEL sel = NSSelectorFromString(selName);
    if (!sel) return nil;
    return QQExMethodIndex[[NSValue valueWithPointer:(void *)sel]];
}

#pragma mark - Core: hook every implementation of a BOOL selector

static NSInteger QQExHookBoolSelector(NSString *selName) {
    NSArray *methods = QQExMethodsForSelector(selName);
    if (!methods) return 0;

    NSInteger hooked = 0;
    for (NSValue *key in methods) {
        if ([QQExHookedMethods containsObject:key]) continue;
        Method m = (Method)[key pointerValue];

        char retType[32] = {0};
        method_getReturnType(m, retType, sizeof(retType));
        if (retType[0] != 'c' && retType[0] != 'B') continue;

        IMP replacement = QQExFalseIMPForArgCount(method_getNumberOfArguments(m));
        method_setImplementation(m, replacement);
        [QQExHookedMethods addObject:key];
        hooked++;
        if (QQExFlag(@"VerboseLog")) {
            QQExLog(@"hooked BOOL %@ on %@", selName, QQExMethodOwner[key] ?: @"?");
        }
    }
    QQExLog(@"hook-bool %@ => %ld", selName, (long)hooked);
    return hooked;
}

// Hook 所有返回 void 的方法实现为无操作（用于广告拉取请求：不发起请求即无广告）。
static NSInteger QQExHookVoidSelector(NSString *selName) {
    NSArray *methods = QQExMethodsForSelector(selName);
    if (!methods) return 0;

    NSInteger hooked = 0;
    for (NSValue *key in methods) {
        if ([QQExHookedMethods containsObject:key]) continue;
        Method m = (Method)[key pointerValue];

        char retType[32] = {0};
        method_getReturnType(m, retType, sizeof(retType));
        if (retType[0] != 'v') continue;

        IMP replacement = (IMP)QQExVoidNoOp;
        NSArray *blockPositions = QQExBlockArgumentPositions(m);
        if (blockPositions.count) {
            QQExVoidBlockPositions[selName] = blockPositions;
            replacement = (IMP)QQExVoidCompleteBlocks;
        }
        method_setImplementation(m, replacement);
        [QQExHookedMethods addObject:key];
        hooked++;
        if (QQExFlag(@"VerboseLog")) {
            QQExLog(@"void-hooked %@ on %@", selName, QQExMethodOwner[key] ?: @"?");
        }
    }
    QQExLog(@"hook-void %@ => %ld", selName, (long)hooked);
    return hooked;
}

// 只对类名包含指定关键字的类吞掉 void 方法，避免影响其它业务模块的同名 setter
// （例如 setAdFeedModel: 在天气等模块也存在，不能全局无差别处理）。
static NSInteger QQExHookVoidSelectorInClasses(NSString *selName, NSArray *classKeywords) {
    NSArray *methods = QQExMethodsForSelector(selName);
    if (!methods || classKeywords.count == 0) return 0;

    NSInteger hooked = 0;
    for (NSValue *key in methods) {
        NSString *owner = QQExMethodOwner[key];
        BOOL matched = NO;
        for (NSString *kw in classKeywords) {
            if ([owner rangeOfString:kw options:NSCaseInsensitiveSearch].location != NSNotFound) {
                matched = YES;
                break;
            }
        }
        if (!matched) continue;
        if ([QQExHookedMethods containsObject:key]) continue;
        Method m = (Method)[key pointerValue];

        char retType[32] = {0};
        method_getReturnType(m, retType, sizeof(retType));
        if (retType[0] != 'v') continue;

        IMP replacement = (IMP)QQExVoidNoOp;
        NSArray *blockPositions = QQExBlockArgumentPositions(m);
        if (blockPositions.count) {
            QQExVoidBlockPositions[selName] = blockPositions;
            replacement = (IMP)QQExVoidCompleteBlocks;
        }
        method_setImplementation(m, replacement);
        [QQExHookedMethods addObject:key];
        hooked++;
        if (QQExFlag(@"VerboseLog")) {
            QQExLog(@"void-hooked-class %@ on %@", selName, owner ?: @"?");
        }
    }
    QQExLog(@"hook-void-class %@ => %ld", selName, (long)hooked);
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
    NSArray *methods = QQExMethodsForSelector(selName);
    if (!methods) return 0;

    for (NSValue *key in methods) {
        if ([QQExHookedMethods containsObject:key]) continue;
        Method m = (Method)[key pointerValue];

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
        QQExLog(@"hooked drawer entry check on %@", QQExMethodOwner[key] ?: @"?");
    }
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
    NSArray *keywords = QQExActiveDrawerKeywords();
    NSString *text = QQExCollectText(cell, 0);
    if (text.length == 0) return;
    if (keywords.count > 0 && QQExStringMatches(text, keywords)) {
        if (!cell.hidden) {
            cell.hidden = YES;
            cell.alpha = 0.0;
            cell.userInteractionEnabled = NO;
            if (QQExFlag(@"VerboseLog")) QQExLog(@"hidden drawer cell: %@", text);
        }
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

#pragma mark - v1.2.5: hide pure-ad feed cells / views

static NSMutableSet *QQExHookedAdCellClasses = nil;

// 广告 cell / 广告容器 view 是纯广告展示，直接隐藏即可。
// 用 layoutSubviews 兜底：无论数据是随列表下发还是运行时插入，最终都会走这里。
static void QQExHideAdCell(UIView *cell) {
    if (!cell) return;
    if (!cell.hidden) {
        cell.hidden = YES;
        cell.alpha = 0.0;
        cell.userInteractionEnabled = NO;
    }
}

static void QQExHookAdCellClass(NSString *className) {
    if (!QQExFlag(@"RemoveQzoneAds")) return;
    Class cls = objc_getClass([className UTF8String]);
    if (!cls) {
        if (QQExFlag(@"VerboseLog")) QQExLog(@"ad-cell class not found: %@", className);
        return;
    }
    if ([QQExHookedAdCellClasses containsObject:className]) return;
    [QQExHookedAdCellClasses addObject:className];
    SEL sel = @selector(layoutSubviews);
    Method own = QQExFindOwnMethod(cls, sel);
    if (!own) {
        Method inherited = class_getInstanceMethod(cls, sel);
        IMP superImp = inherited ? method_getImplementation(inherited) : NULL;
        IMP newImp = imp_implementationWithBlock(^(id cell) {
            if (superImp) ((void (*)(id, SEL))superImp)(cell, sel);
            QQExHideAdCell(cell);
        });
        class_addMethod(cls, sel, newImp, "v@:");
    } else {
        IMP original = method_getImplementation(own);
        IMP newImp = imp_implementationWithBlock(^(id cell) {
            ((void (*)(id, SEL))original)(cell, sel);
            QQExHideAdCell(cell);
        });
        method_setImplementation(own, newImp);
    }
    QQExLog(@"installed ad-cell filter on %@", className);
}

#pragma mark - Feature wiring

#pragma mark - In-app settings entry (UISwitch panel)

static BOOL QQExSettingsEntryInstalled = NO;

// 设置面板的分组数据：广告/干扰 + 侧边栏全部项目。
static NSArray *QQExSettingsGroups(void) {
    NSArray *general = @[
        @{ @"key": @"RemoveSplashAds",        @"title": @"屏蔽开屏 / 启动广告" },
        @{ @"key": @"RemoveFeedAds",          @"title": @"屏蔽信息流广告" },
        @{ @"key": @"RemoveQzoneAds",         @"title": @"屏蔽 QQ 空间广告（含动态流插广告）" },
        @{ @"key": @"RemoveBannerAds",        @"title": @"屏蔽横幅广告" },
        @{ @"key": @"RemovePopAds",           @"title": @"屏蔽弹窗 / 遮罩广告" },
        @{ @"key": @"RemoveUpdateTips",       @"title": @"屏蔽更新提示" },
        @{ @"key": @"DisableAutoUpdateCheck", @"title": @"关闭自动检查更新" },
        @{ @"key": @"DisableShakeAd",         @"title": @"关闭摇一摇广告" },
        @{ @"key": @"HideGroupTopBanner",     @"title": @"隐藏群聊顶部横幅" },
        @{ @"key": @"HideVipEntries",         @"title": @"隐藏会员营销入口" },
        @{ @"key": @"HideDrawerRedDots",      @"title": @"隐藏侧边栏红点" },
        @{ @"key": @"VerboseLog",             @"title": @"详细日志（记录每个 Hook 的类名）" },
    ];

    NSMutableArray *drawerRows = [NSMutableArray array];
    for (NSDictionary *def in QQExDrawerItemDefinitions()) {
        [drawerRows addObject:@{ @"key": def[@"key"], @"title": def[@"title"] }];
    }

    NSArray *diagnostics = @[
        @{ @"key": @"__Action_CopyLog", @"title": @"复制调试日志到剪贴板" },
        @{ @"key": @"__Action_SaveLog", @"title": @"保存调试日志到文件" },
        @{ @"key": @"__Action_ClearLog", @"title": @"清空调试日志" },
    ];

    return @[
        @{ @"title": @"广告与干扰", @"rows": general },
        @{ @"title": @"侧边栏项目（开启=隐藏该项）", @"rows": drawerRows },
        @{ @"title": @"诊断 / 日志", @"rows": diagnostics },
    ];
}

static NSArray *QQExSettingsFlatRows(void) {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *group in QQExSettingsGroups()) {
        [rows addObjectsFromArray:group[@"rows"]];
    }
    return rows;
}

static NSDictionary *QQExSettingsRowForIndexPath(NSIndexPath *ip) {
    NSArray *groups = QQExSettingsGroups();
    if (!ip || ip.section < 0 || ip.section >= (NSInteger)groups.count) return nil;
    NSInteger flat = 0;
    for (NSInteger s = 0; s < ip.section; s++) flat += (NSInteger)[groups[s][@"rows"] count];
    flat += ip.row;
    NSArray *rows = QQExSettingsFlatRows();
    return (flat >= 0 && flat < (NSInteger)rows.count) ? rows[flat] : nil;
}

static BOOL QQExIsActionKey(NSString *key) {
    return [key hasPrefix:@"__Action_"];
}

static void QQExShowMessage(id vc, NSString *title, NSString *msg) {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [(UIViewController *)vc presentViewController:ac animated:YES completion:nil];
}

static void QQExActionCopyLog(id vc) {
    NSString *text = QQExLogText();
    [UIPasteboard generalPasteboard].string = text;
    NSString *saved = nil;
    @try {
        NSString *dir = @"/var/mobile/Documents/QQEx";
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                     withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *dst = [dir stringByAppendingPathComponent:@"qqex_tweak.log"];
        if ([text writeToFile:dst atomically:YES encoding:NSUTF8StringEncoding error:nil]) saved = dst;
    } @catch (NSException *e) {
        QQExLog(@"save log failed: %@", e);
    }
    QQExShowMessage(vc, @"已复制调试日志",
                    saved ? [NSString stringWithFormat:@"已复制到剪贴板，并保存到：\n%@\n\n可直接粘贴发送。", saved]
                          : @"已复制到剪贴板，可直接粘贴发送。");
}

static void QQExActionSaveLog(id vc) {
    NSString *text = QQExLogText();
    NSString *dst = @"/var/mobile/Documents/QQEx/qqex_tweak.log";
    BOOL ok = NO;
    @try {
        NSString *dir = [dst stringByDeletingLastPathComponent];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                     withIntermediateDirectories:YES attributes:nil error:nil];
        ok = [text writeToFile:dst atomically:YES encoding:NSUTF8StringEncoding error:nil];
    } @catch (NSException *e) {
        QQExLog(@"save log failed: %@", e);
    }
    QQExShowMessage(vc, ok ? @"日志已保存" : @"保存失败",
                    ok ? dst : @"无法写入 /var/mobile/Documents/QQEx/");
}

static void QQExActionClearLog(id vc) {
    for (NSString *p in QQExLogAllPaths()) {
        [@"" writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    QQExHitCount = 0;   // 让 HIT 记录也重新开始
    QQExLog(@"log cleared from settings panel");
    QQExShowMessage(vc, @"已清空", @"调试日志已清空，重新开始记录。");
}

// 运行时动态创建设置面板类，避免依赖任何外部资源。
static Class QQExSettingsPanelClass(void) {
    static Class cls = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cls = objc_allocateClassPair([UITableViewController class], "QQExSettingsPanel", 0);
        if (!cls) return;

        // viewDidLoad
        class_addMethod(cls, @selector(viewDidLoad), imp_implementationWithBlock(^(id me) {
            Class superCls = class_getSuperclass(cls);
            IMP sup = class_getMethodImplementation(superCls, @selector(viewDidLoad));
            if (sup) ((void (*)(id, SEL))sup)(me, @selector(viewDidLoad));
            [me setTitle:@"QQEx 插件设置"];
            UITableView *tv = (UITableView *)[me tableView];
            [tv setDataSource:me];
            [tv setDelegate:me];
            [tv registerClass:[UITableViewCell class] forCellReuseIdentifier:@"QQExSwitchCell"];
            [me navigationItem].rightBarButtonItem =
                [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                              target:me
                                                              action:@selector(qqexDismiss:)];
        }), "v@:");

        // 关闭：面板由 UINavigationController 承载，从 nav 发起 dismiss
        class_addMethod(cls, NSSelectorFromString(@"qqexDismiss:"), imp_implementationWithBlock(^(id me, id sender) {
            UINavigationController *nav = [me navigationController];
            if (nav) [nav dismissViewControllerAnimated:YES completion:nil];
            else [(UIViewController *)me dismissViewControllerAnimated:YES completion:nil];
        }), "v@:@");

        // 开关切换
        class_addMethod(cls, NSSelectorFromString(@"qqexToggle:"), imp_implementationWithBlock(^(id me, UISwitch *sw) {
            NSArray *rows = QQExSettingsFlatRows();
            NSInteger idx = sw.tag;
            if (idx < 0 || idx >= (NSInteger)rows.count) return;
            NSString *key = rows[idx][@"key"];
            QQExSetFlag(key, sw.on);
        }), "v@:@");

        // 分区数
        class_addMethod(cls, @selector(numberOfSectionsInTableView:), imp_implementationWithBlock(^NSInteger(id me, UITableView *tv) {
            return (NSInteger)QQExSettingsGroups().count;
        }), "q@:@");

        // 每区行数
        class_addMethod(cls, @selector(tableView:numberOfRowsInSection:), imp_implementationWithBlock(^NSInteger(id me, UITableView *tv, NSInteger section) {
            NSArray *groups = QQExSettingsGroups();
            if (section < 0 || section >= (NSInteger)groups.count) return 0;
            return (NSInteger)[groups[section][@"rows"] count];
        }), "q@:@q");

        // 分区标题
        class_addMethod(cls, @selector(tableView:titleForHeaderInSection:), imp_implementationWithBlock(^NSString *(id me, UITableView *tv, NSInteger section) {
            NSArray *groups = QQExSettingsGroups();
            if (section < 0 || section >= (NSInteger)groups.count) return nil;
            return groups[section][@"title"];
        }), "@@:@q");

        // Cell
        class_addMethod(cls, @selector(tableView:cellForRowAtIndexPath:), imp_implementationWithBlock(^UITableViewCell *(id me, UITableView *tv, NSIndexPath *ip) {
            UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"QQExSwitchCell" forIndexPath:ip];
            NSDictionary *row = QQExSettingsRowForIndexPath(ip);
            NSString *key = row[@"key"];
            cell.textLabel.text = row ? row[@"title"] : @"";

            if (QQExIsActionKey(key)) {
                cell.accessoryView = nil;
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
                return cell;
            }

            cell.accessoryType = UITableViewCellAccessoryNone;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UISwitch *sw = (UISwitch *)cell.accessoryView;
            if (![sw isKindOfClass:[UISwitch class]]) {
                sw = [[UISwitch alloc] init];
                [sw addTarget:me action:NSSelectorFromString(@"qqexToggle:") forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = sw;
            }
            NSArray *rows = QQExSettingsFlatRows();
            sw.tag = (NSInteger)[rows indexOfObject:row];
            [sw setOn:(row ? QQExFlag(key) : NO) animated:NO];
            return cell;
        }), "@@:@:@");

        // 诊断行的点击动作
        class_addMethod(cls, @selector(tableView:didSelectRowAtIndexPath:), imp_implementationWithBlock(^(id me, UITableView *tv, NSIndexPath *ip) {
            [tv deselectRowAtIndexPath:ip animated:YES];
            NSDictionary *row = QQExSettingsRowForIndexPath(ip);
            NSString *key = row[@"key"];
            if ([key isEqualToString:@"__Action_CopyLog"]) QQExActionCopyLog(me);
            else if ([key isEqualToString:@"__Action_SaveLog"]) QQExActionSaveLog(me);
            else if ([key isEqualToString:@"__Action_ClearLog"]) QQExActionClearLog(me);
        }), "v@:@:@");

        objc_registerClassPair(cls);
    });
    return cls;
}

static void QQExPresentSettings(id settingsVC) {
    if (!settingsVC) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            Class panelCls = QQExSettingsPanelClass();
            if (!panelCls) return;
            UITableViewController *panel =
                [(UITableViewController *)[panelCls alloc] initWithStyle:UITableViewStyleGrouped];
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:panel];
            if (nav.popoverPresentationController) {
                UIView *source = [settingsVC view];
                nav.popoverPresentationController.sourceView = source;
                nav.popoverPresentationController.sourceRect =
                    CGRectMake(CGRectGetMidX([source bounds]), CGRectGetMidY([source bounds]), 1, 1);
            }
            [settingsVC presentViewController:nav animated:YES completion:nil];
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

static NSInteger QQExApplyFeatures(void) {
    NSInteger total = 0;
    QQExRefreshClassCache();   // v1.2.4: 每轮只扫描一次类列表，hook 全部复用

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

    // 2. Feed ads (好友动态)
    if (QQExFlag(@"RemoveFeedAds")) {
        total += QQExHookBoolSelector(@"canShowAdFlagInForwardFeed:count:");
        total += QQExHookBoolSelector(@"isShowAd");
    }

    // 2b. Qzone 空间广告（独立广告系统：好友动态/详情页/相册/照片墙）
    if (QQExFlag(@"RemoveQzoneAds")) {
        // 广告 Feed 判定与请求许可：让空间信息流不把 feed 当作广告展示，
        // 并关闭“按位置插入广告”的前置判断。
        NSArray *boolSels = @[
            @"isQZFeedListNormalAdvTypeFeed",
            @"isQZFeedListNormalAdShowTypeFeed",
            @"isQZoneGDTRecommendAdFeed",
            @"isNeedReloadAdvFeed",
            @"enablePreloadADFeedPlayer",
            @"canInsertAdWithAccessIndex:",
            @"shouldRequestAd",
            @"canRequestAd",
            @"shouldRequestTianshuAd",
            @"needRequestAdWhenOpen",
            @"shouldShowAd",
            @"shouldShowAdFlag",
        ];
        for (NSString *s in boolSels) total += QQExHookBoolSelector(s);

        // 广告拉取请求：吞掉后不向服务端请求广告数据，从源头消除广告位。
        // v1.2.2 重点补充：好友动态“每 2~5 条动态一个广告”由下面这组
        // preload-insert-ad 接口驱动，只有把请求和插入一起拦掉才彻底。
        NSMutableArray *voidSels = [NSMutableArray arrayWithArray:@[
            @"sendQZonePreloadGetAdRequestWithQzoneInfo:busiType:success:fail:",
            @"sendQZoneDetailBottomGetAdRequestWithUnionId:isPrivateFeed:commentAndReplyCount:commentItems:success:fail:",
            @"sendQZoneDetailCommentGetAdRequestWithUnionId:isPrivateFeed:commentItems:success:fail:",
            @"sendQZonePhotoAlbumListGetAdRequestWithUin:albumCount:success:fail:",
            @"sendQZonePhotoDetailGetAdRequestWithUin:albumID:photoCount:hasEnoughSpace:qzAlbumType:success:fail:",
            @"sendQZonePhotoDetailGetAdRequestWithUin:albumID:photoCount:hasEnoughSpace:success:fail:",
            @"sendQZonePhotoFeedGetAdRequestWithParam:success:fail:",
            @"sendQZonePhotoTailGetAdRequestWithDict:success:fail:",
            @"sendGroupAlbumHomePageBottomGetAdRequestWithGroupId:albumId:feedCount:success:fail:",
            @"sendGroupFeedsDetailPageBottomGetAdRequestWithGroupId:albumId:visibleCommentAndReplyCount:success:fail:",
            @"requestAdWithFeedModel:bottomAdCompletion:",
        ]];
        [voidSels addObjectsFromArray:@[
            // 动态流插广告：好友动态 / 按时间 / 已读好友 / 推荐流
            @"sendGetQzoneRecommendAdRequest:success:fail:",
            @"sendGetAdRequest:success:fail:",
            @"sendGetAdRequest:reqParams:success:fail:",
            @"sendQQCommonGetAdRequest:adCount:success:fail:",
            @"sendQQCommonGetAdRequest:success:fail:",
            @"sendAdGetReqWithPosition:count:isBack:",
            @"sendAdRequestWithFeedCount:",
            @"requestFriendByTimePreloadInsertAdWithFeedList:refreshId:completion:",
            @"requestPreloadInsertAdWithFeedList:splitPointIndex:refreshId:",
            @"requestReadFriendPreloadInsertAdByTimeWithFeedList:refreshId:",
            @"requestReadFriendPreloadInsertAdWithFeedList:refreshId:",
            @"requestRecommendPreloadInsertAdWithFeedList:refer:",
            @"sendPreloadAdRequestWithOriginalFeeds:preloadFeeds:busiType:isSplitModeJumpout:isSplitLineJumped:publicPageRefer:publicPageIsTab:logTag:completion:",
            @"updatePreloadAdFeedData:",
            @"updatePreloadReadFriendAdFeedData:",
            @"updatePreloadReadFriendByTimeAdFeedData:",
            @"updatePreloadRecommendAdFeedData:",
            @"parseAdFeedPosListFromResponse:",
            @"requestAdInfoWithBlock:",
            // 广告位数据落到 Feed / Cell 的收尾环节
            @"addAdInfoToModel:withSTFeed:",
            @"insertPhotoFeedAdWithIndex:adInfo:extInfoDict:requestCount:",
            @"insertPhotoFeedAdWithIndex:adInfo:extInfoDict:requestCount:sceneType:",
            @"handlePhotoFeedAdInsertWithIndex:adInfo:extInfoDict:requestCount:",
            @"layout_QzoneFeedCellAdvContainerAttach:info:param:",
        ]];

        // v1.2.5 核心：真机日志显示上面所有 sendQZone*GetAdRequest 都是 0 HIT，
        // 说明好友动态流广告是随列表一起下发的，由「数据源插入」方法混排进去。
        [voidSels addObjectsFromArray:@[
            @"insertAdItem:atPosition:intoDataSource:usingWeightMap:",
            @"insertAdItem:afterResID:inDataSource:",
            @"feedsNeededInsertArrAddFeed:",
            @"feedsNeededInsertArrRemoveFeed:",
            @"appendCommonRowsAndFinalizeWithAdInfo:picked:maxRowCount:excludeWechatGameLabelsInTags:",
            @"createAdvertiseModelWithStFeed:from:feedModel:",
            @"recordDiscardedAdAidsFromStFeeds:",
            @"adDisplayedFeedTypesFromModels:",
            @"appendDisplayedFeedTypes:",
            @"insertDisplayedFeedTypesAtHead:",
            @"handleFeedsPersonalAdv:feedModel:cell:param:",
            @"parseAndSetAdFeedModel:",
        ]];
        for (NSString *s in voidSels) total += QQExHookVoidSelector(s);

        // 同名 setter 只在 QZone 类上生效，防止误伤其它模块的广告模型绑定。
        NSArray *qzClassKeywords = @[ @"QZ", @"Qzone", @"QZone" ];
        total += QQExHookVoidSelectorInClasses(@"setAdFeedModel:", qzClassKeywords);
        total += QQExHookVoidSelectorInClasses(@"setFirstAdFeed:", qzClassKeywords);
        total += QQExHookVoidSelectorInClasses(@"setAdFeed:", qzClassKeywords);
        total += QQExHookVoidSelectorInClasses(@"setAdvFeed:", qzClassKeywords);
        total += QQExHookVoidSelectorInClasses(@"setBottomAdFeed:", qzClassKeywords);
        total += QQExHookVoidSelectorInClasses(@"setSecondAdFeed:", qzClassKeywords);

        // v1.2.5 兜底：广告判定返回 NO（这些是「是不是广告 feed」判定，返回 NO 会让
        // 上层把广告 feed 当普通数据跳过展示，不同于拉取请求，风险可控）。
        NSArray *feedAdBoolSels = @[
            @"isADFeed", @"isAdFeed", @"isAdvFeed",
            @"isFirstAdFeed", @"isDetailAdFeed", @"isContractAdFeed",
            @"isTianshuAdvFeed", @"isTianshuAdvFeedModel", @"isGDTVideoTopAdvFeed",
            @"isPublicAdFeed", @"isPassiveAdvFeed", @"isAppAdvFeed",
            @"isShouldShowRecommendAd", @"isSingleAdvType",
        ];
        for (NSString *s in feedAdBoolSels) total += QQExHookBoolSelector(s);

        // v1.2.5 渲染层兜底：把好友动态流里的纯广告 cell / 广告容器直接隐藏。
        NSArray *adCellClasses = @[
            @"QZJFeedsCellActiveAdv", @"QZJFeedsCellAdvContainerAttach",
            @"QZJFeedsCellCornerAdv", @"QZJFeedsCellQbossPsvAdv",
            @"QzoneFeedCellAdvContainerAttach", @"QzoneFeedCellCornerAdv",
            @"QzoneFeedCellGdtAdLR", @"QzoneFeedCellQBossPsvAdv",
            @"QZGDTCarouselAdCell", @"QZGDTGalleryAdlCell",
            @"QZGDTSinglePictureFeed", @"QZGDTVideoFeed", @"QZGDTInteractionFeed",
            @"QZoneAdFeedModel", @"QZoneAdFeedModelManager",
        ];
        for (NSString *c in adCellClasses) QQExHookAdCellClass(c);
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
// v1.2.4: 重扫放到后台低优先级队列、只做一次 2s 延迟；原先主线程 3 次全量扫描
// 是刷空间卡顿的主要原因之一。hook 写操作本身仍在主线程启动阶段完成。
static void QQExScheduleLateRescan(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
        @autoreleasepool {
            NSInteger added = QQExApplyFeatures();
            QQExLog(@"late rescan installed %ld additional hooks", (long)added);
        }
    });
}

#pragma mark - Entry point

__attribute__((constructor)) static void QQExInit(void) {
    @autoreleasepool {
        QQExHookedMethods = [NSMutableSet set];
        QQExHookedCellClasses = [NSMutableSet set];
        QQExHookedAdCellClasses = [NSMutableSet set];
        QQExVoidBlockPositions = [NSMutableDictionary dictionary];
        QQExLog(@"========== QQEx loaded v1.2.5 ==========");
        QQExLog(@"bundle: %@  version: %@",
                [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleIdentifier"],
                [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"]);
        @try {
            QQExApplyFeatures();
            QQExScheduleLateRescan();
            QQExLog(@"initialization complete");
        } @catch (NSException *e) {
            QQExLog(@"FATAL: %@", e);
        }
    }
}
