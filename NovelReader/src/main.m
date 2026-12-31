//
//  小说阅读器 — TXT 小说阅读器（单文件 Objective-C，无第三方库）
//  目标设备：iPhone 7 Plus / iOS 15.8.8 / TrollStore 自签（最低 iOS 14.0）
//
//  功能：
//   · 书架：列出 App Documents 里的 .txt（支持「文件」App 直接放进来 / 「导入」按钮选择）
//   · 编码自动识别：UTF-8 / GB18030(GBK) / UTF-16
//   · 自动分章（第X章/节/回/卷…），没有章节的按 2 万字切节
//   · 翻页阅读（左右点击 / 左右滑动）、目录跳转、上一章 / 下一章
//   · 字号 12–34 可调；4 种背景：白 / 米黄 / 护眼绿 / 夜间
//   · 自动记住每本书的阅读位置
//

#import <UIKit/UIKit.h>
#import <CoreText/CoreText.h>
#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <SystemConfiguration/SystemConfiguration.h>

static NSString *const kUDFontSize   = @"nr.fontSize";
static NSString *const kUDTheme      = @"nr.theme";
static NSString *const kUDProgress   = @"nr.progress";
static NSString *const kUDVoiceId    = @"nr.voiceId";     // 选中的朗读音色 identifier
static NSString *const kUDSpeechRate = @"nr.speechRate";  // 语速倍率 0.5~1.5
static NSString *const kUDLockControls = @"nr.lockControls"; // 锁屏/控制中心显示播放控制（默认开）
static NSString *const kNRBooksChanged = @"NRBooksChanged";

static BOOL NRShowLockControls(void) {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kUDLockControls];
    if (v == nil) return YES;
    return [v boolValue];
}

static NSString *const kUDVoicePrefetch = @"nr.voicePrefetch"; // 朗读时提前缓存下一页语音（默认开，关掉省流量省电）
static BOOL NRVoicePrefetchEnabled(void) {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kUDVoicePrefetch];
    if (v == nil) return YES;
    return [v boolValue];
}

static NSString *const kUDWiFiOnlyVoice = @"nr.wifiOnlyVoice"; // 仅 Wi-Fi 时使用在线音色（默认关，用流量时自动改用系统语音）
static BOOL NRWiFiOnlyVoiceEnabled(void) {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kUDWiFiOnlyVoice];
    if (v == nil) return NO;
    return [v boolValue];
}

static BOOL NRIsOnWiFi(void) {
    SCNetworkReachabilityRef r = SCNetworkReachabilityCreateWithName(NULL, "speech.platform.bing.com");
    if (!r) return NO;
    SCNetworkReachabilityFlags f = 0;
    BOOL ok = SCNetworkReachabilityGetFlags(r, &f);
    CFRelease(r);
    if (!ok) return NO;
    BOOL reachable = (f & kSCNetworkReachabilityFlagsReachable) != 0;
    BOOL wwan = (f & kSCNetworkReachabilityFlagsIsWWAN) != 0;
    return reachable && !wwan;
}

// 现在能不能用在线音色（开了「仅 Wi-Fi」且正在用流量 → 不用）
static BOOL NRCanUseOnlineVoice(void) {
    if (!NRWiFiOnlyVoiceEnabled()) return YES;
    return NRIsOnWiFi();
}

// 低电量模式 → 自动省电（不预取）
static BOOL NRLowPowerMode(void) {
    return [NSProcessInfo processInfo].isLowPowerModeEnabled;
}

#pragma mark - 主题

typedef struct {
    uint32_t bg, fg, sub, bar, barFg;
} NRThemeSpec;

static NRThemeSpec NRThemeAt(NSInteger idx) {
    switch (((idx % 4) + 4) % 4) {
        case 0:  return (NRThemeSpec){ 0xFFFFFF, 0x222222, 0x999999, 0xF2F2F2, 0x222222 }; // 白天
        case 1:  return (NRThemeSpec){ 0xF5ECD8, 0x3B2E1E, 0x9C8A6B, 0xEADFC6, 0x3B2E1E }; // 米黄
        case 2:  return (NRThemeSpec){ 0xCCE3CE, 0x1F3320, 0x6E8F72, 0xB6D3BA, 0x1F3320 }; // 护眼绿
        default: return (NRThemeSpec){ 0x111111, 0xA9A9A9, 0x666666, 0x1D1D1D, 0xD0D0D0 }; // 夜间
    }
}

static NSString *NRThemeName(NSInteger idx) {
    switch (((idx % 4) + 4) % 4) {
        case 0:  return @"白";
        case 1:  return @"黄";
        case 2:  return @"绿";
        default: return @"夜";
    }
}

static UIColor *NRHex(uint32_t v) {
    return [UIColor colorWithRed:((v >> 16) & 0xFF) / 255.0
                           green:((v >> 8) & 0xFF) / 255.0
                            blue:(v & 0xFF) / 255.0
                           alpha:1.0];
}

static UIColor *NRCoverColorForName(NSString *name) {
    static NSArray<NSNumber *> *palette = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        palette = @[@0x5C7CFA, @0x37B24D, @0xF76707, @0xAE3EC9, @0x1098AD, @0xD6336C];
    });
    if (name.length == 0) name = @"书";
    return NRHex([palette[(NSUInteger)(name.hash % palette.count)] unsignedIntValue]);
}

#pragma mark - 小工具

static NSString *NRDocs(void) {
    return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
}

static NSString *NRSizeText(unsigned long long s) {
    if (s >= 1024ULL * 1024ULL) return [NSString stringWithFormat:@"%.1f MB", s / 1048576.0];
    if (s >= 1024ULL) return [NSString stringWithFormat:@"%.0f KB", s / 1024.0];
    return [NSString stringWithFormat:@"%llu B", s];
}

static NSDictionary *NRAllProgress(void) {
    NSDictionary *d = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kUDProgress];
    return [d isKindOfClass:[NSDictionary class]] ? d : @{};
}

static void NRSaveProgressFor(NSString *path, NSUInteger off, NSUInteger len) {
    if (path.length == 0) return;
    NSMutableDictionary *all = [NRAllProgress() mutableCopy];
    all[path] = @{ @"off": @(off), @"len": @(len), @"ts": @([[NSDate date] timeIntervalSince1970]) };
    [[NSUserDefaults standardUserDefaults] setObject:all forKey:kUDProgress];
}

// 把一个外部文件（从文件 App / 分享进来）拷进 App 的 Documents，返回落盘路径
static NSString *NRImportFileAtURL(NSURL *u) {
    if (!u.isFileURL) return nil;
    BOOL sc = [u startAccessingSecurityScopedResource];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *name = u.lastPathComponent.length ? u.lastPathComponent : @"未命名.txt";
    if (![[name.pathExtension lowercaseString] isEqualToString:@"txt"]) {
        name = [name stringByAppendingString:@".txt"];
    }
    NSString *base = [name stringByDeletingPathExtension];
    NSString *dest = [NRDocs() stringByAppendingPathComponent:name];
    NSInteger i = 1;
    while ([fm fileExistsAtPath:dest]) {
        dest = [NRDocs() stringByAppendingPathComponent:
                [NSString stringWithFormat:@"%@ (%ld).txt", base, (long)i]];
        i++;
    }
    NSError *err = nil;
    BOOL ok = [fm copyItemAtURL:u toURL:[NSURL fileURLWithPath:dest] error:&err];
    if (sc) [u stopAccessingSecurityScopedResource];
    return ok ? dest : nil;
}

#pragma mark - 文本读取 / 分章（纯 Foundation，可在后台线程调用）

static NSString *NRLoadTextFile(NSString *path) {
    @autoreleasepool {
        NSData *data = [NSData dataWithContentsOfFile:path options:0 error:NULL];
        NSString *s = nil;
        if (data.length > 0) {
            s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (!s) {
                NSStringEncoding gb = CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingGB_18030_2000);
                s = [[NSString alloc] initWithData:data encoding:gb];
            }
            if (!s) s = [[NSString alloc] initWithData:data encoding:NSUTF16LittleEndianStringEncoding];
            if (!s) s = [[NSString alloc] initWithData:data encoding:NSUnicodeStringEncoding];
        }
        if (!s) s = @"";
        if (s.length > 0 && [s characterAtIndex:0] == 0xFEFF) s = [s substringFromIndex:1];
        if ([s rangeOfString:@"\r"].location != NSNotFound) {
            s = [s stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
            s = [s stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
        }
        return s;
    }
}

static BOOL NRIsNumChar(unichar c) {
    if (c >= '0' && c <= '9') return YES;
    if (c >= 0xFF10 && c <= 0xFF19) return YES;
    switch (c) {
        case 0x96F6: case 0x3007: case 0x4E00: case 0x4E8C: case 0x4E09: case 0x56DB:
        case 0x4E94: case 0x516D: case 0x4E03: case 0x516B: case 0x4E5D: case 0x5341:
        case 0x767E: case 0x5343: case 0x4E07: case 0x4E24:
            return YES;
    }
    return NO;
}

static BOOL NRIsUnitChar(unichar c) {
    switch (c) {
        case 0x7AE0: /*章*/ case 0x8282: /*节*/ case 0x56DE: /*回*/ case 0x5377: /*卷*/
        case 0x96C6: /*集*/ case 0x90E8: /*部*/ case 0x7BC7: /*篇*/
            return YES;
    }
    return NO;
}

// 扫描出章节：把每章的范围和标题填进 ranges / titles
static void NRBuildChapters(NSString *t, NSMutableArray *ranges, NSMutableArray *titles) {
    NSUInteger len = t.length;
    if (len == 0) {
        [ranges addObject:[NSValue valueWithRange:NSMakeRange(0, 0)]];
        [titles addObject:@"（空文件）"];
        return;
    }

    NSMutableArray<NSNumber *> *starts = [NSMutableArray array];
    NSUInteger pos = 0;
    while (pos < len) {
        NSRange nl = [t rangeOfString:@"\n" options:0 range:NSMakeRange(pos, len - pos)];
        NSUInteger lineEnd = (nl.location == NSNotFound) ? len : nl.location;
        NSUInteger lineLen = lineEnd - pos;
        if (lineLen >= 3 && lineLen <= 60) {
            NSUInteger i = pos;
            while (i < lineEnd) {
                unichar c = [t characterAtIndex:i];
                if (c == ' ' || c == '\t' || c == 0x3000) i++; else break;
            }
            if (i < lineEnd && [t characterAtIndex:i] == 0x7B2C) {  // 第
                NSUInteger j = i + 1;
                NSUInteger digits = 0;
                while (j < lineEnd && digits < 12 && NRIsNumChar([t characterAtIndex:j])) { j++; digits++; }
                if (digits >= 1 && j < lineEnd && NRIsUnitChar([t characterAtIndex:j]) && (lineEnd - j - 1) <= 40) {
                    [starts addObject:@(pos)];
                }
            } else if (i + 1 < lineEnd && [t characterAtIndex:i] == 0x756A && [t characterAtIndex:i + 1] == 0x5916) {
                // “番外篇第X章 …”也算章节
                [starts addObject:@(pos)];
            }
        }
        if (nl.location == NSNotFound) break;
        pos = nl.location + 1;
    }

    if (starts.count >= 3) {
        if ([starts[0] unsignedIntegerValue] > 200) {
            [ranges addObject:[NSValue valueWithRange:NSMakeRange(0, [starts[0] unsignedIntegerValue])]];
            [titles addObject:@"开篇"];
        }
        for (NSUInteger i = 0; i < starts.count; i++) {
            NSUInteger st = [starts[i] unsignedIntegerValue];
            NSUInteger en = (i + 1 < starts.count) ? [starts[i + 1] unsignedIntegerValue] : len;
            if (en <= st) continue;
            [ranges addObject:[NSValue valueWithRange:NSMakeRange(st, en - st)]];
            NSRange nr = [t rangeOfString:@"\n" options:0 range:NSMakeRange(st, en - st)];
            NSUInteger le = (nr.location == NSNotFound) ? en : nr.location;
            NSString *line = [t substringWithRange:NSMakeRange(st, le - st)];
            line = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (line.length > 28) line = [[line substringToIndex:28] stringByAppendingString:@"…"];
            if (line.length == 0) line = [NSString stringWithFormat:@"第 %lu 章", (unsigned long)i + 1];
            [titles addObject:line];
        }
    } else {
        // 没识别到章节：按 20000 字左右切块，尽量切在换行处
        NSUInteger chunk = 20000;
        NSUInteger loc = 0, idx = 1;
        while (loc < len) {
            NSUInteger end = MIN(loc + chunk, len);
            if (end < len) {
                NSUInteger rest = len - end;
                NSRange nl2 = [t rangeOfString:@"\n" options:0 range:NSMakeRange(end, MIN((NSUInteger)600, rest))];
                if (nl2.location != NSNotFound) end = nl2.location + 1;
            }
            [ranges addObject:[NSValue valueWithRange:NSMakeRange(loc, end - loc)]];
            [titles addObject:[NSString stringWithFormat:@"第 %lu 节", (unsigned long)idx]];
            loc = end;
            idx++;
        }
    }
}

// 把 App 包里自带的预装书（Preload 目录）拷进 Documents。
// 每本只拷一次：拷过就记到 nr.seeded，之后用户从书架删掉也不会再冒出来。
static void NRSeedPreloadedBooks(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"Preload"];
    NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:dir error:NULL];
    if (files.count == 0) return;

    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSArray *doneArr = [ud arrayForKey:@"nr.seeded"];
    NSMutableSet<NSString *> *done = [NSMutableSet setWithArray:(doneArr ?: @[])];
    BOOL changed = NO;

    for (NSString *f in files) {
        if (f.length == 0 || [f hasPrefix:@"."]) continue;
        NSString *src = [dir stringByAppendingPathComponent:f];
        NSString *dst = [NRDocs() stringByAppendingPathComponent:f];
        if ([done containsObject:f]) {
            // 已拷过：若 App 自带的版本换了（文件大小不同）就覆盖更新，阅读进度保留
            NSDictionary *sa = [fm attributesOfItemAtPath:src error:NULL];
            NSDictionary *da = [fm attributesOfItemAtPath:dst error:NULL];
            if (sa && da) {
                unsigned long long ssz = [[sa objectForKey:NSFileSize] unsignedLongLongValue];
                unsigned long long dsz = [[da objectForKey:NSFileSize] unsignedLongLongValue];
                if (ssz != dsz) {
                    [fm removeItemAtPath:dst error:NULL];
                    [fm copyItemAtPath:src toPath:dst error:NULL];
                }
            }
            continue;
        }
        BOOL ok = [fm fileExistsAtPath:dst] || [fm copyItemAtPath:src toPath:dst error:NULL];
        if (ok) {
            [done addObject:f];
            changed = YES;
        }
    }
    if (changed) [ud setObject:[done allObjects] forKey:@"nr.seeded"];
}

#pragma mark - 书架数据

@interface NRBook : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) unsigned long long size;
@end

@implementation NRBook
@end

@interface NRBookCell : UITableViewCell
@property (nonatomic, strong) UILabel *coverLabel;
@property (nonatomic, strong) UILabel *nameLbl;
@property (nonatomic, strong) UILabel *infoLbl;
@property (nonatomic, strong) UIView *track;
@property (nonatomic, strong) UIView *fill;
@property (nonatomic, assign) CGFloat progress;   // 0~1
@end

@implementation NRBookCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if (self = [super initWithStyle:style reuseIdentifier:reuseIdentifier]) {
        self.backgroundColor = [UIColor whiteColor];
        self.coverLabel = [[UILabel alloc] init];
        self.coverLabel.textAlignment = NSTextAlignmentCenter;
        self.coverLabel.textColor = [UIColor whiteColor];
        self.coverLabel.font = [UIFont systemFontOfSize:22 weight:UIFontWeightSemibold];
        self.coverLabel.layer.cornerRadius = 6;
        self.coverLabel.layer.masksToBounds = YES;
        [self.contentView addSubview:self.coverLabel];

        self.nameLbl = [[UILabel alloc] init];
        self.nameLbl.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
        self.nameLbl.textColor = [UIColor colorWithWhite:0.12 alpha:1];
        self.nameLbl.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:self.nameLbl];

        self.infoLbl = [[UILabel alloc] init];
        self.infoLbl.font = [UIFont systemFontOfSize:12];
        self.infoLbl.textColor = [UIColor grayColor];
        [self.contentView addSubview:self.infoLbl];

        self.track = [[UIView alloc] init];
        self.track.backgroundColor = [UIColor colorWithWhite:0.9 alpha:1];
        self.track.layer.cornerRadius = 2;
        self.track.clipsToBounds = YES;
        [self.contentView addSubview:self.track];

        self.fill = [[UIView alloc] init];
        self.fill.backgroundColor = [UIColor colorWithRed:0.13 green:0.48 blue:0.33 alpha:1];
        self.fill.layer.cornerRadius = 2;
        [self.track addSubview:self.fill];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.contentView.bounds.size.width;
    CGFloat H = self.contentView.bounds.size.height;
    self.coverLabel.frame = CGRectMake(16, (H - 60) / 2.0, 45, 60);
    CGFloat x = 16 + 45 + 14;
    self.nameLbl.frame = CGRectMake(x, 15, W - x - 16, 22);
    self.infoLbl.frame = CGRectMake(x, 39, W - x - 16, 16);
    CGFloat tw = W - x - 20;
    self.track.frame = CGRectMake(x, 62, tw, 4);
    self.fill.frame = CGRectMake(0, 0, MAX(0.0, tw * self.progress), 4);
}

- (void)configureWithName:(NSString *)name size:(unsigned long long)size hasProgress:(BOOL)has pct:(double)pct {
    self.coverLabel.text = name.length ? [name substringToIndex:1] : @"书";
    self.coverLabel.backgroundColor = NRCoverColorForName(name);
    self.nameLbl.text = name;
    if (has) {
        self.infoLbl.text = [NSString stringWithFormat:@"已读 %.0f%%  ·  %@", pct, NRSizeText(size)];
        self.progress = (CGFloat)(MAX(0.0, MIN(100.0, pct)) / 100.0);
    } else {
        self.infoLbl.text = [NSString stringWithFormat:@"未读  ·  %@", NRSizeText(size)];
        self.progress = 0;
    }
    self.fill.hidden = !has;
    [self setNeedsLayout];
}

@end

#pragma mark - 正文绘制视图

@interface NRPageView : UIView
@property (nonatomic, assign) CTFrameRef ctFrame;   // 接管所有权
@property (nonatomic, strong) UIImage *illustration; // 非空时这一页画插图
@property (nonatomic, strong) UIColor *pageBg;
@property (nonatomic, strong) UIColor *pageFg;
@end

@implementation NRPageView

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        self.backgroundColor = [UIColor whiteColor];
        self.opaque = YES;   // 不透明：整屏绘制不做 alpha 混合，省 GPU
        self.contentMode = UIViewContentModeRedraw;
    }
    return self;
}

- (void)setCtFrame:(CTFrameRef)f {
    if (_ctFrame == f) return;
    if (_ctFrame) CFRelease(_ctFrame);
    _ctFrame = f;
    if (f && _illustration) _illustration = nil;
    [self setNeedsDisplay];
}

- (void)setIllustration:(UIImage *)img {
    if (_illustration == img) return;
    _illustration = img;
    if (img && _ctFrame) { CFRelease(_ctFrame); _ctFrame = NULL; }
    [self setNeedsDisplay];
}

- (void)dealloc {
    if (_ctFrame) { CFRelease(_ctFrame); _ctFrame = NULL; }
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    // 背景色已由不透明图层的 backgroundColor 提供，这里不再整屏重填，省一次全屏填充
    if (self.illustration) {
        // 插图：按比例缩放居中，圆角
        CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
        CGFloat st = self.safeAreaInsets.top; if (st < 20) st = 20;
        CGFloat sb = self.safeAreaInsets.bottom;
        CGRect area = CGRectMake(16, st + 30, W - 32, H - (st + 30) - (sb + 34));
        UIImage *im = self.illustration;
        CGSize isz = im.size;
        if (isz.width > 0 && isz.height > 0 && area.size.width > 10 && area.size.height > 10) {
            CGFloat sc = MIN(area.size.width / isz.width, area.size.height / isz.height);
            CGFloat dw = isz.width * sc, dh = isz.height * sc;
            CGRect dr = CGRectMake(area.origin.x + (area.size.width - dw) / 2.0,
                                   area.origin.y + (area.size.height - dh) / 2.0, dw, dh);
            CGContextSaveGState(ctx);
            UIBezierPath *bp = [UIBezierPath bezierPathWithRoundedRect:dr cornerRadius:8.0];
            [bp addClip];
            [im drawInRect:dr];
            CGContextRestoreGState(ctx);
        }
        return;
    }
    if (self.ctFrame) {
        CGContextSaveGState(ctx);
        CGContextTranslateCTM(ctx, 0, self.bounds.size.height);
        CGContextScaleCTM(ctx, 1, -1);
        CTFrameDraw(self.ctFrame, ctx);
        CGContextRestoreGState(ctx);
    }
}
@end

#pragma mark - 阅读页分块 / 页面模型（支持插图）

@interface NRBlock : NSObject
@property (nonatomic, assign) BOOL isImage;
@property (nonatomic, assign) NSUInteger start;      // 章内起始偏移
@property (nonatomic, assign) NSUInteger length;     // 正文长度
@property (nonatomic, strong) id framesetter;        // CTFramesetterRef
@property (nonatomic, copy) NSString *imageName;     // 如 i001.jpg
@end
@implementation NRBlock
@end

@interface NRPageItem : NSObject
@property (nonatomic, assign) BOOL isImage;
@property (nonatomic, assign) NSInteger blockIdx;
@property (nonatomic, assign) NSRange range;         // 文本页：块内范围
@property (nonatomic, assign) NSUInteger chapLoc;    // 章内起始偏移
@property (nonatomic, copy) NSString *imageName;
@end
@implementation NRPageItem
@end

@interface ReaderVC : UIViewController
- (instancetype)initWithBookPath:(NSString *)path name:(NSString *)name;
@end

#pragma mark - 书架页

@interface BookshelfVC : UIViewController <UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate>
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) NSArray<NRBook *> *books;
@property (nonatomic, strong) UILabel *emptyLabel;
@end

@implementation BookshelfVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"小说阅读器";
    self.view.backgroundColor = [UIColor colorWithWhite:0.965 alpha:1.0];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"导入" style:UIBarButtonItemStylePlain
                                         target:self action:@selector(importTapped)];

    self.table = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStylePlain];
    self.table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.rowHeight = 88;
    self.table.tableFooterView = [UIView new];
    self.table.backgroundColor = [UIColor colorWithWhite:0.965 alpha:1.0];
    self.table.separatorInset = UIEdgeInsetsMake(0, 75, 0, 0);
    [self.view addSubview:self.table];

    self.emptyLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.emptyLabel.numberOfLines = 0;
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emptyLabel.font = [UIFont systemFontOfSize:15];
    self.emptyLabel.textColor = [UIColor grayColor];
    self.emptyLabel.text = @"📖\n\n书架还是空的\n\n点右上角「导入」把 TXT 小说加进来\n或者用「文件」App：\n我的 iPhone → 小说阅读器 → 把 TXT 放进去";
    [self.view addSubview:self.emptyLabel];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(reloadBooks)
                                                 name:kNRBooksChanged object:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:NO animated:animated];
    [self.navigationController setNeedsStatusBarAppearanceUpdate];
    [self reloadBooks];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    self.emptyLabel.frame = CGRectInset(self.view.bounds, 30, 100);
}

- (void)reloadBooks {
    NSMutableArray<NRBook *> *arr = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:NRDocs() error:NULL] ?: @[];
    for (NSString *n in items) {
        if (![[n.pathExtension lowercaseString] isEqualToString:@"txt"]) continue;
        NSString *p = [NRDocs() stringByAppendingPathComponent:n];
        NSDictionary *attr = [fm attributesOfItemAtPath:p error:NULL];
        NRBook *b = [NRBook new];
        b.path = p;
        b.name = [n stringByDeletingPathExtension];
        b.size = [attr[NSFileSize] unsignedLongLongValue];
        [arr addObject:b];
    }
    NSDictionary *progAll = NRAllProgress();
    [arr sortUsingComparator:^NSComparisonResult(NRBook *a, NRBook *b) {
        NSDictionary *pa = progAll[a.path];
        NSDictionary *pb = progAll[b.path];
        double ta = [pa isKindOfClass:[NSDictionary class]] ? [pa[@"ts"] doubleValue] : 0;
        double tb = [pb isKindOfClass:[NSDictionary class]] ? [pb[@"ts"] doubleValue] : 0;
        if (ta != tb) return ta > tb ? NSOrderedAscending : NSOrderedDescending;   // 最近读的排最前
        return [a.name localizedCompare:b.name];
    }];
    self.books = arr;
    self.emptyLabel.hidden = arr.count > 0;
    self.table.hidden = arr.count == 0;
    [self.table reloadData];
}

- (void)importTapped {
    UIDocumentPickerViewController *p =
        [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.plain-text", @"public.text"]
                                                              inMode:UIDocumentPickerModeImport];
    p.delegate = self;
    p.allowsMultipleSelection = YES;
    [self presentViewController:p animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *u in urls) { NRImportFileAtURL(u); }
    [self reloadBooks];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    // 用户取消，不做事
}

#pragma mark 表格

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.books.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cid = @"bookcell";
    NRBookCell *c = [tableView dequeueReusableCellWithIdentifier:cid];
    if (!c) {
        c = [[NRBookCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cid];
        c.accessoryType = UITableViewCellAccessoryNone;
    }
    NRBook *b = self.books[(NSUInteger)indexPath.row];
    NSDictionary *pg = NRAllProgress()[b.path];
    BOOL has = [pg isKindOfClass:[NSDictionary class]] && pg[@"len"] != nil;
    double pct = 0;
    if (has) {
        double off = [pg[@"off"] doubleValue];
        double len = [pg[@"len"] doubleValue];
        pct = len > 0 ? off / len * 100.0 : 0;
        if (pct > 99.9) pct = 99.9;
        if (pct < 0) pct = 0;
    }
    [c configureWithName:b.name size:b.size hasProgress:has pct:pct];
    return c;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NRBook *b = self.books[(NSUInteger)indexPath.row];
    ReaderVC *r = [[ReaderVC alloc] initWithBookPath:b.path name:b.name];
    [self.navigationController pushViewController:r animated:YES];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    NRBook *b = self.books[(NSUInteger)indexPath.row];
    UIContextualAction *del =
        [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                 title:@"删除"
                                               handler:^(UIContextualAction *action, UIView *sourceView,
                                                         void (^completionHandler)(BOOL)) {
        [[NSFileManager defaultManager] removeItemAtPath:b.path error:NULL];
        NSMutableDictionary *all = [NRAllProgress() mutableCopy];
        [all removeObjectForKey:b.path];
        [[NSUserDefaults standardUserDefaults] setObject:all forKey:kUDProgress];
        [self reloadBooks];
        completionHandler(YES);
    }];
    del.backgroundColor = [UIColor systemRedColor];
    return [UISwipeActionsConfiguration configurationWithActions:@[del]];
}

@end

#pragma mark - 目录页

@interface ChaptersVC : UITableViewController {
    BOOL _didScrollToCurrent;
}
@property (nonatomic, strong) NSArray<NSString *> *titles;
@property (nonatomic, assign) NSInteger current;
@property (nonatomic, copy) void (^onSelect)(NSInteger idx);
@end

@implementation ChaptersVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = [NSString stringWithFormat:@"目录（共 %lu 章）", (unsigned long)self.titles.count];
    self.tableView.rowHeight = 48;
    self.tableView.tableFooterView = [UIView new];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:NO animated:animated];
    [self.navigationController setNeedsStatusBarAppearanceUpdate];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self scrollToCurrentChapterIfNeeded];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self scrollToCurrentChapterIfNeeded];
}

// 打开目录时定位到当前正在读的章节（居中显示），不用从头翻
- (void)scrollToCurrentChapterIfNeeded {
    if (_didScrollToCurrent) return;
    NSInteger n = (NSInteger)self.titles.count;
    if (n == 0 || self.current < 0 || self.current >= n) return;
    if (self.tableView.bounds.size.height < 10) return;
    _didScrollToCurrent = YES;
    NSIndexPath *ip = [NSIndexPath indexPathForRow:self.current inSection:0];
    [self.tableView scrollToRowAtIndexPath:ip
                          atScrollPosition:UITableViewScrollPositionMiddle
                                  animated:NO];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.titles.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cid = @"chcell";
    UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:cid];
    if (!c) {
        c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cid];
        c.textLabel.font = [UIFont systemFontOfSize:15];
    }
    c.textLabel.text = self.titles[(NSUInteger)indexPath.row];
    if ((NSInteger)indexPath.row == self.current) {
        c.textLabel.textColor = [UIColor colorWithRed:0.13 green:0.48 blue:0.33 alpha:1.0];
        c.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    } else {
        c.textLabel.textColor = [UIColor darkTextColor];
        c.textLabel.font = [UIFont systemFontOfSize:15];
    }
    return c;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSInteger idx = (NSInteger)indexPath.row;
    if (self.onSelect) self.onSelect(idx);
    [self.navigationController popViewControllerAnimated:YES];
}

@end

#pragma mark - 微软 Edge 在线朗读（协议移植自 GitHub rany2/edge-tts，免账号免 Key）

static NSString *const kNREdgeVoicePrefix  = @"edge:";                     // 本地存 "edge:zh-CN-XiaoxiaoNeural"
static NSString *const kNREdgeDefaultVoice = @"zh-CN-XiaoxiaoNeural";
static NSString *const kNREdgeClientToken  = @"6A5AA1D4EAFF4E9FB37E23D68491D6F4";
static NSString *const kNREdgeGecVersion   = @"2-143.0.3650.75";

// —— Sec-MS-GEC v2 令牌（纯 C 移植自 edge-tts/drm.py，已与官方 Python 实现逐字节比对一致）——
static const uint32_t nr_sha_initial[8] = {0x6A09E667,0xBB67AE85,0x3C6EF372,0xA54FF53A,0x510E527F,0x9B05688C,0x1F83D9AB,0x5BE0CD19};
static const uint32_t nr_sha_state[8]   = {0xFD9FBEA2,0x91243CE7,0xBE499094,0xCD2E1E0A,0x6C006F49,0x04BD35AB,0xFEB0A7E4,0x03EFFBD2};
static const uint32_t nr_sha_schedule[14] = {0xEB24BF9E,0x1558691F,0xA0C09EE2,0x0CFA32BA,0xA622EE8C,0xD1DD9491,0xC0DD25A0,0xF9E70AB6,0xF0C31573,0x7058CE4E,0x7188E606,0x00E5AB33,0xD258B060,0x72766564};
static const uint32_t nr_sha_round[64] = {
    0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
    0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
    0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
    0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
    0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
    0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
    0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
    0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
};
#define NR_SHA_ADJ 0xC9DC06A7U
#define NR_SIGMA0_ADJ 0x059C0B80U
#define NR_SIGMA1_ADJ 0x000B92C0U

static const uint32_t nr_cs64_coef[14][2] = {
    {0xE82E91B1,0xB32700D0},{0x44DE24C6,0x88DFF51D},{0x3BEB65BC,0x29514038},{0xC89C5933,0xB328CBDF},
    {0x8D1EC211,0xD405B4D5},{0x314EF5D5,0x26E55F3C},{0xE92491B1,0x607801C6},{0xF0A5B9D5,0x82B2C1FB},
    {0x06064CF3,0xFA51A3DA},{0xDA79FA60,0x207CC464},{0xBED20560,0x3C3C74F3},{0x89F9C9F8,0xD2D14B61},
    {0x35FA38C6,0xBB04A2C1},{0xCB49E3C6,0xC5626167}
};
#define NR_CS64_FACTOR 0x82893933U
#define NR_CS64_ADJ0 0xF2F90B1AU
#define NR_CS64_ADJ1 0x0B1A0000U

static inline uint32_t nr_rol16(uint32_t v) { return (v << 16) | (v >> 16); }
static inline uint32_t nr_sigma0(uint32_t v) { return (v >> 7) ^ (v << 25) ^ (v >> 18) ^ (v << 14) ^ (v >> 3); }
static inline uint32_t nr_sigma1(uint32_t v) { return (v >> 17) ^ (v << 15) ^ (v >> 19) ^ (v << 13) ^ (v >> 10); }

static void nr_sha_rounds(const uint32_t in[8], const uint32_t w[64], int first_round, uint32_t out[8]) {
    uint32_t a=in[0], b=in[1], c=in[2], d=in[3], e=in[4], f=in[5], g=in[6], h=in[7];
    int aligned = first_round ? 16 : 0;
    for (int i = first_round; i < aligned; i++) {
        uint32_t k = (first_round == 14 && i == 14) ? NR_SHA_ADJ : nr_sha_round[i];
        uint64_t re = (uint64_t)e * 0x100000001ULL;
        uint64_t ra = (uint64_t)a * 0x100000001ULL;
        uint64_t t1 = (uint64_t)h + ((re >> 6) ^ (re >> 11) ^ (re >> 25)) + (uint64_t)(g ^ (e & (f ^ g))) + k + w[i];
        uint64_t t2 = ((ra >> 2) ^ (ra >> 13) ^ (ra >> 22)) + (uint64_t)((a & b) | (c & (a | b)));
        uint32_t na = (uint32_t)(t1 + t2);
        uint32_t ne = (uint32_t)(d + t1);
        uint32_t oa=a, ob=b, oc=c, oe=e, of=f, og=g;
        a = na; b = oa; c = ob; d = oc; e = ne; f = oe; g = of; h = og;
    }
    for (int i = aligned; i < 64; i += 8) {
#define NR_S1(re) (((re) >> 6) ^ ((re) >> 11) ^ ((re) >> 25))
#define NR_S0(ra) (((ra) >> 2) ^ ((ra) >> 13) ^ ((ra) >> 22))
        { uint64_t re=(uint64_t)e*0x100000001ULL, ra=(uint64_t)a*0x100000001ULL;
          uint64_t t1=(uint64_t)h + NR_S1(re) + (uint64_t)(g ^ (e & (f ^ g))) + nr_sha_round[i+0] + w[i+0];
          d = d + (uint32_t)t1;
          h = (uint32_t)(t1 + NR_S0(ra) + (uint64_t)((a & b) | (c & (a | b)))); }
        { uint64_t re=(uint64_t)d*0x100000001ULL, ra=(uint64_t)h*0x100000001ULL;
          uint64_t t1=(uint64_t)g + NR_S1(re) + (uint64_t)(f ^ (d & (e ^ f))) + nr_sha_round[i+1] + w[i+1];
          c = c + (uint32_t)t1;
          g = (uint32_t)(t1 + NR_S0(ra) + (uint64_t)((h & a) | (b & (h | a)))); }
        { uint64_t re=(uint64_t)c*0x100000001ULL, ra=(uint64_t)g*0x100000001ULL;
          uint64_t t1=(uint64_t)f + NR_S1(re) + (uint64_t)(e ^ (c & (d ^ e))) + nr_sha_round[i+2] + w[i+2];
          b = b + (uint32_t)t1;
          f = (uint32_t)(t1 + NR_S0(ra) + (uint64_t)((g & h) | (a & (g | h)))); }
        { uint64_t re=(uint64_t)b*0x100000001ULL, ra=(uint64_t)f*0x100000001ULL;
          uint64_t t1=(uint64_t)e + NR_S1(re) + (uint64_t)(d ^ (b & (c ^ d))) + nr_sha_round[i+3] + w[i+3];
          a = a + (uint32_t)t1;
          e = (uint32_t)(t1 + NR_S0(ra) + (uint64_t)((f & g) | (h & (f | g)))); }
        { uint64_t re=(uint64_t)a*0x100000001ULL, ra=(uint64_t)e*0x100000001ULL;
          uint64_t t1=(uint64_t)d + NR_S1(re) + (uint64_t)(c ^ (a & (b ^ c))) + nr_sha_round[i+4] + w[i+4];
          h = h + (uint32_t)t1;
          d = (uint32_t)(t1 + NR_S0(ra) + (uint64_t)((e & f) | (g & (e | f)))); }
        { uint64_t re=(uint64_t)h*0x100000001ULL, ra=(uint64_t)d*0x100000001ULL;
          uint64_t t1=(uint64_t)c + NR_S1(re) + (uint64_t)(b ^ (h & (a ^ b))) + nr_sha_round[i+5] + w[i+5];
          g = g + (uint32_t)t1;
          c = (uint32_t)(t1 + NR_S0(ra) + (uint64_t)((d & e) | (f & (d | e)))); }
        { uint64_t re=(uint64_t)g*0x100000001ULL, ra=(uint64_t)c*0x100000001ULL;
          uint64_t t1=(uint64_t)b + NR_S1(re) + (uint64_t)(a ^ (g & (h ^ a))) + nr_sha_round[i+6] + w[i+6];
          f = f + (uint32_t)t1;
          b = (uint32_t)(t1 + NR_S0(ra) + (uint64_t)((c & d) | (e & (c | d)))); }
        { uint64_t re=(uint64_t)f*0x100000001ULL, ra=(uint64_t)b*0x100000001ULL;
          uint64_t t1=(uint64_t)a + NR_S1(re) + (uint64_t)(h ^ (f & (g ^ h))) + nr_sha_round[i+7] + w[i+7];
          e = e + (uint32_t)t1;
          a = (uint32_t)(t1 + NR_S0(ra) + (uint64_t)((b & c) | (d & (b | c)))); }
#undef NR_S1
#undef NR_S0
    }
    out[0]=a; out[1]=b; out[2]=c; out[3]=d; out[4]=e; out[5]=f; out[6]=g; out[7]=h;
}

static void nr_sha_init(const uint8_t *d7, uint32_t state[8]) {
    uint32_t words[64];
    memset(words, 0, sizeof(words));
    words[14] = ((uint32_t)d7[0] << 16) | ((uint32_t)d7[1] << 8) | d7[2];
    words[15] = ((uint32_t)d7[3] << 24) | ((uint32_t)d7[4] << 16) | ((uint32_t)d7[5] << 8) | d7[6];
    for (int i = 16; i < 30; i++) {
        uint64_t value = nr_sha_schedule[i - 16];
        if (i - 2 >= 14) value += (i == 16) ? (nr_sigma1(words[i-2]) ^ NR_SIGMA1_ADJ) : nr_sigma1(words[i-2]);
        if (i - 7 >= 14) value += words[i-7];
        if (i - 15 >= 14) value += (i == 29) ? (nr_sigma0(words[i-15]) ^ NR_SIGMA0_ADJ) : nr_sigma0(words[i-15]);
        words[i] = (uint32_t)value;
    }
    words[30] = nr_sigma1(words[28]) + words[23] + nr_sigma0(words[15]) + words[14] + NR_SHA_ADJ - nr_sha_round[14];
    for (int i = 31; i < 64; i++) {
        uint32_t x = words[i-2], y = words[i-15];
        words[i] = nr_sigma1(x) + words[i-7] + nr_sigma0(y) + words[i-16];
    }
    uint32_t working[8];
    nr_sha_rounds(nr_sha_state, words, 14, working);
    for (int i = 0; i < 8; i++) state[i] = nr_sha_initial[i] + working[i];
}

static void nr_sha_digest(const uint8_t *data, size_t len, uint8_t digest[32]) {
    uint32_t state[8];
    nr_sha_init(data, state);
    size_t length = 57 + len;
    size_t padZeros = (55 + 64 - (length % 64)) % 64;
    uint8_t buf[512];
    size_t n = 0;
    memcpy(buf + n, data + 7, len - 7); n += len - 7;
    buf[n++] = 0x80;
    memset(buf + n, 0, padZeros); n += padZeros;
    uint64_t bits = (uint64_t)length * 8;
    for (int i = 7; i >= 0; i--) buf[n++] = (uint8_t)(bits >> (i * 8));
    for (size_t off = 0; off < n; off += 64) {
        uint32_t words[64];
        for (int i = 0; i < 16; i++) {
            const uint8_t *p = buf + off + i * 4;
            words[i] = ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
        }
        for (int i = 16; i < 64; i++) {
            uint32_t x = words[i-2], y = words[i-15];
            words[i] = nr_sigma1(x) + words[i-7] + nr_sigma0(y) + words[i-16];
        }
        uint32_t working[8];
        nr_sha_rounds(state, words, 0, working);
        for (int i = 0; i < 8; i++) state[i] += working[i];
    }
    for (int i = 0; i < 8; i++) {
        digest[i*4+0] = (uint8_t)(state[i] >> 24);
        digest[i*4+1] = (uint8_t)(state[i] >> 16);
        digest[i*4+2] = (uint8_t)(state[i] >> 8);
        digest[i*4+3] = (uint8_t)state[i];
    }
}

static void nr_cs64_digest(const uint8_t *data, size_t len, const uint8_t digest[32], uint32_t *outA, uint32_t *outB) {
    uint32_t keyA = digest[0] | ((uint32_t)digest[1]<<8) | ((uint32_t)digest[2]<<16) | ((uint32_t)digest[3]<<24);
    uint32_t keyB = digest[4] | ((uint32_t)digest[5]<<8) | ((uint32_t)digest[6]<<16) | ((uint32_t)digest[7]<<24);
    keyA |= 1; keyB |= 1;
    uint32_t f0 = keyA * NR_CS64_FACTOR, f1 = keyB * NR_CS64_FACTOR;
    uint32_t terms[64], offsets[64];
    int nt = 0;
    for (int i = 0; i < 14; i++) {
        terms[nt] = nr_cs64_coef[i][0] * (i % 2 == 0 ? f0 : f1);
        offsets[nt] = nr_cs64_coef[i][1];
        nt++;
    }
    uint8_t buf[256];
    memset(buf, 0, sizeof(buf));
    memcpy(buf + 1, data, len);
    size_t total = len + 1;
    size_t padded = (total + 3) & ~(size_t)3;
    size_t nwords = padded / 4;
    if (nwords % 2) nwords += 1;
    for (size_t i = 0; i < nwords; i++) {
        const uint8_t *p = buf + i * 4;
        uint32_t word = p[0] | ((uint32_t)p[1]<<8) | ((uint32_t)p[2]<<16) | ((uint32_t)p[3]<<24);
        uint32_t term = word * (i % 2 == 0 ? keyA : keyB);
        uint32_t offset = nr_rol16(word) * (i % 2 == 0 ? 0xEF0569FBU : 0xC31713DBU);
        if (i == 0) { term += NR_CS64_ADJ0 * f0; offset += NR_CS64_ADJ1; }
        terms[nt] = term; offsets[nt] = offset; nt++;
    }
    uint32_t swapAcc = 0, swapLast = 0, state = 0, acc = 0;
    for (int i = 0; i < nt; i += 2) {
        uint32_t x = terms[i], y = terms[i+1];
        uint32_t t = nr_rol16(offsets[i] + x);
        uint32_t q = t * 0x76F50F34U;
        swapAcc += nr_rol16(q) * 0xC3EFEA97U + q;
        t = nr_rol16(offsets[i+1] + y);
        q = t * 0x1881CE3CU;
        swapLast = nr_rol16(q) * 0x35BD1EC9U + q;
        swapAcc = swapAcc + swapLast;
        state = state * keyA + x;
        state = nr_rol16(state) * 0xCF98B111U;
        state = nr_rol16(state) * 0x87085B9FU;
        state = nr_rol16(state) * 0x12CEB96DU;
        state = nr_rol16(state) * 0x257E1D83U;
        acc += state;
        t = state * keyB + y;
        t = nr_rol16(t) * 0xA27416F5U;
        t = nr_rol16(t) * 0xD38396FFU;
        state = nr_rol16(nr_rol16(t) * 0x7C932B89U) * 0xBFA49F69U;
        acc += state;
    }
    *outA = swapLast ^ state;
    *outB = swapAcc ^ acc;
}

static void NREdgeGecTokenForTime(long long unixSec, char *out, size_t outSize) {
    long long sec = unixSec + 11644473600LL;
    sec -= sec % 300;
    long long ticks = sec * 10000000LL;
    char src[128];
    int n = snprintf(src, sizeof(src), "%lld%s", ticks, "6A5AA1D4EAFF4E9FB37E23D68491D6F4");
    uint8_t digest[32];
    nr_sha_digest((const uint8_t *)src, (size_t)n, digest);
    uint32_t a, b;
    nr_cs64_digest((const uint8_t *)src, (size_t)n, digest, &a, &b);
    char hex64[17], hex256[65];
    snprintf(hex64, sizeof(hex64), "%02X%02X%02X%02X%02X%02X%02X%02X",
             a & 0xFF, (a>>8)&0xFF, (a>>16)&0xFF, (a>>24)&0xFF,
             b & 0xFF, (b>>8)&0xFF, (b>>16)&0xFF, (b>>24)&0xFF);
    for (int i = 0; i < 8; i++)
        snprintf(hex256 + i*8, 9, "%02X%02X%02X%02X", digest[i*4], digest[i*4+1], digest[i*4+2], digest[i*4+3]);
    snprintf(out, outSize, "%s-%s", hex64, hex256);
}

// —— 小工具 ——

static NSString *NREdgeGECToken(void) {
    char buf[128];
    NREdgeGecTokenForTime((long long)[[NSDate date] timeIntervalSince1970], buf, sizeof(buf));
    return [NSString stringWithUTF8String:buf];
}

// 微软在线中文音色（共 14 个，2026-12 实测全部可用）
static NSArray<NSDictionary *> *NREdgeVoiceList(void) {
    static NSArray<NSDictionary *> *list;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        list = @[
            @{@"id": @"zh-CN-XiaoxiaoNeural", @"name": @"晓晓", @"desc": @"女声 · 温暖"},
            @{@"id": @"zh-CN-XiaoyiNeural",   @"name": @"晓伊", @"desc": @"女声 · 活泼"},
            @{@"id": @"zh-CN-YunxiNeural",    @"name": @"云希", @"desc": @"男声 · 阳光"},
            @{@"id": @"zh-CN-YunjianNeural",  @"name": @"云健", @"desc": @"男声 · 激情"},
            @{@"id": @"zh-CN-YunyangNeural",  @"name": @"云扬", @"desc": @"男声 · 沉稳"},
            @{@"id": @"zh-CN-YunxiaNeural",   @"name": @"云夏", @"desc": @"少年声 · 可爱"},
            @{@"id": @"zh-CN-liaoning-XiaobeiNeural", @"name": @"小北", @"desc": @"女声 · 东北话"},
            @{@"id": @"zh-CN-shaanxi-XiaoniNeural",   @"name": @"小妮", @"desc": @"女声 · 陕西话"},
            @{@"id": @"zh-HK-HiuGaaiNeural",  @"name": @"晓佳", @"desc": @"粤语 · 女声"},
            @{@"id": @"zh-HK-HiuMaanNeural",  @"name": @"晓曼", @"desc": @"粤语 · 女声"},
            @{@"id": @"zh-HK-WanLungNeural",  @"name": @"云龙", @"desc": @"粤语 · 男声"},
            @{@"id": @"zh-TW-HsiaoChenNeural", @"name": @"晓臻", @"desc": @"台湾 · 女声"},
            @{@"id": @"zh-TW-HsiaoYuNeural",   @"name": @"晓雨", @"desc": @"台湾 · 女声"},
            @{@"id": @"zh-TW-YunJheNeural",    @"name": @"云哲", @"desc": @"台湾 · 男声"},
        ];
    });
    return list;
}

static NSString *NREdgeVoiceDisplayName(NSString *shortName) {
    for (NSDictionary *d in NREdgeVoiceList()) {
        if ([d[@"id"] isEqualToString:shortName]) return d[@"name"];
    }
    return shortName ?: @"";
}

// 语速倍率（0.5~1.5×）→ 接口用的百分比（-50% ~ +50%）
static NSInteger NREdgeRatePercent(double mult) {
    double m = mult;
    if (m < 0.5) m = 0.5;
    if (m > 1.5) m = 1.5;
    NSInteger p = (NSInteger)llround((m - 1.0) * 100.0);
    if (p < -50) p = -50;
    if (p > 50) p = 50;
    return p;
}

static NSString *NREdgeRateString(NSInteger pct) {
    if (pct >= 0) return [NSString stringWithFormat:@"+%ld%%", (long)pct];
    return [NSString stringWithFormat:@"%ld%%", (long)pct];
}

static NSString *NREdgeEscapeXML(NSString *s) {
    NSMutableString *out = [NSMutableString stringWithCapacity:s.length + 16];
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if ((c <= 8) || (c >= 11 && c <= 12) || (c >= 14 && c <= 31)) { [out appendString:@" "]; continue; }
        switch (c) {
            case '&':  [out appendString:@"&amp;"]; break;
            case '<':  [out appendString:@"&lt;"]; break;
            case '>':  [out appendString:@"&gt;"]; break;
            case '"':  [out appendString:@"&quot;"]; break;
            case '\'': [out appendString:@"&apos;"]; break;
            default:   [out appendString:[s substringWithRange:NSMakeRange(i, 1)]]; break;
        }
    }
    return out;
}

static NSString *NREdgeDateString(void) {
    static NSDateFormatter *df;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        df = [[NSDateFormatter alloc] init];
        df.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
        df.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"GMT"];
        df.dateFormat = @"EEE MMM dd yyyy HH:mm:ss 'GMT+0000 (Coordinated Universal Time)'";
    });
    return [df stringFromDate:[NSDate date]];
}

static NSString *NRRandomHex32(void) {
    return [[[NSUUID UUID].UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""] lowercaseString];
}

// 把一页文字切成接口允许的块（转义后每块 ≤ 约 4096 字节，尽量在句末断开）
static NSArray<NSString *> *NREdgeChunksFromText(NSString *raw) {
    NSMutableString *clean = [NSMutableString stringWithCapacity:raw.length];
    for (NSUInteger i = 0; i < raw.length; i++) {
        unichar c = [raw characterAtIndex:i];
        if ((c <= 8) || (c >= 11 && c <= 12) || (c >= 14 && c <= 31)) [clean appendString:@" "];
        else [clean appendString:[raw substringWithRange:NSMakeRange(i, 1)]];
    }
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSUInteger total = clean.length;
    NSUInteger pos = 0;
    while (pos < total) {
        NSUInteger remain = total - pos;
        NSUInteger lo = 0, hi = remain;
        while (lo < hi) {
            NSUInteger mid = (lo + hi + 1) / 2;
            NSString *sub = [clean substringWithRange:NSMakeRange(pos, mid)];
            if ([sub lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 3000) lo = mid; else hi = mid - 1;
        }
        NSUInteger take = lo ? lo : 1;
        if (pos + take < total && take > 1) {
            unichar last = [clean characterAtIndex:pos + take - 1];
            if (last >= 0xD800 && last <= 0xDBFF) take -= 1;   // 不拆开 emoji 等代理对
            NSInteger best = -1;
            NSUInteger floorTake = take > 160 ? take - 160 : 0;
            for (NSInteger k = (NSInteger)take - 1; k >= (NSInteger)floorTake; k--) {
                unichar c = [clean characterAtIndex:pos + (NSUInteger)k];
                if (c == '\n' || c == 0x3002 || c == 0xFF01 || c == 0xFF1F || c == 0xFF1B || c == 0x201D || c == 0x2026) { best = k + 1; break; }
            }
            if (best > 0) take = (NSUInteger)best;
        }
        NSString *chunk = [clean substringWithRange:NSMakeRange(pos, take)];
        if (chunk.length) [out addObject:NREdgeEscapeXML(chunk)];
        pos += take;
    }
    if (out.count == 0) [out addObject:@""];
    return out;
}

// —— 在线合成任务：一次连接/多次连接把文字合成成 mp3 数据（WebSocket，iOS 13+ 系统自带）——

@interface NREdgeSynth : NSObject <NSURLSessionWebSocketDelegate>
@property (nonatomic, copy) NSArray<NSString *> *chunks;
@property (nonatomic, copy) NSString *shortName;
@property (nonatomic, assign) NSInteger ratePct;
@property (nonatomic, copy) void (^completion)(NSData *audio, NSError *error);
@property (nonatomic, strong) NSMutableData *audio;
@property (nonatomic, copy) NSString *reqId;
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSURLSessionWebSocketTask *task;
@property (nonatomic, assign) NSInteger chunkIdx;
@property (nonatomic, assign) NSInteger retryCount;
@property (nonatomic, assign) NSInteger attemptSeq;
@property (nonatomic, assign) NSUInteger chunkStartLen;
@property (nonatomic, assign) NSTimeInterval lastActivity;
@property (nonatomic, assign) NSInteger watchdogSeq;
@property (nonatomic, assign) BOOL finished;
@property (nonatomic, copy) NSString *regKey;
+ (instancetype)synthesizeText:(NSString *)text voice:(NSString *)shortName ratePct:(NSInteger)ratePct
                    completion:(void (^)(NSData *audio, NSError *error))completion;
- (void)cancel;
@end

static NSMutableDictionary<NSString *, NREdgeSynth *> *gNREdgeActive = nil;
static NSInteger gNREdgeSeq = 0;

@implementation NREdgeSynth

+ (instancetype)synthesizeText:(NSString *)text voice:(NSString *)shortName ratePct:(NSInteger)ratePct
                    completion:(void (^)(NSData *, NSError *))completion {
    NREdgeSynth *s = [[NREdgeSynth alloc] init];
    s.chunks = NREdgeChunksFromText(text ?: @"");
    s.shortName = shortName ?: kNREdgeDefaultVoice;
    s.ratePct = ratePct;
    s.completion = completion;
    s.audio = [NSMutableData data];
    s.chunkIdx = 0;
    if (!gNREdgeActive) gNREdgeActive = [NSMutableDictionary dictionary];
    gNREdgeSeq++;
    s.regKey = [NSString stringWithFormat:@"edge-%ld-%p", (long)gNREdgeSeq, s];
    gNREdgeActive[s.regKey] = s;   // 任务进行期间保活
    [s startChunk:0];
    return s;
}

- (void)startChunk:(NSInteger)idx {
    if (self.finished) return;
    self.chunkIdx = idx;
    self.reqId = NRRandomHex32();
    NSString *urlStr = [NSString stringWithFormat:
        @"wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1?TrustedClientToken=%@&ConnectionId=%@&Sec-MS-GEC=%@&Sec-MS-GEC-Version=%@",
        kNREdgeClientToken, NRRandomHex32(), NREdgeGECToken(), kNREdgeGecVersion];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
    req.timeoutInterval = 10;
    [req setValue:@"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0" forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"no-cache" forHTTPHeaderField:@"Pragma"];
    [req setValue:@"no-cache" forHTTPHeaderField:@"Cache-Control"];
    [req setValue:@"chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold" forHTTPHeaderField:@"Origin"];
    [req setValue:@"en-US,en;q=0.9" forHTTPHeaderField:@"Accept-Language"];
    [req setValue:[NSString stringWithFormat:@"muid=%@;", [NRRandomHex32() uppercaseString]] forHTTPHeaderField:@"Cookie"];
    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.timeoutIntervalForRequest = 10;
    self.session = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:[NSOperationQueue mainQueue]];
    self.task = [self.session webSocketTaskWithRequest:req];
    [self.task resume];
    self.attemptSeq++;
    self.lastActivity = [NSDate timeIntervalSinceReferenceDate];
    [self armWatchdog];
}

// 看门狗：只要还在持续收到数据就不算超时；连续 12 秒完全没动静才判定卡死并重试
- (void)armWatchdog {
    self.watchdogSeq++;
    NSInteger seq = self.watchdogSeq;
    __weak NREdgeSynth *ws = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong NREdgeSynth *ss = ws;
        if (!ss || ss.finished || ss.watchdogSeq != seq || !ss.task) return;
        NSTimeInterval idle = [NSDate timeIntervalSinceReferenceDate] - ss.lastActivity;
        if (idle >= 12.0) {
            [ss failOrRetry:[NSError errorWithDomain:@"NREdge" code:1 userInfo:@{NSLocalizedDescriptionKey: @"连接长时间没反应"}]];
        } else {
            [ss armWatchdog];
        }
    });
}

// 失败自动重试 1 次（弱网更稳）；仍失败才交给调用方
- (void)failOrRetry:(NSError *)err {
    if (self.finished) return;
    if (self.retryCount < 2) {
        self.retryCount++;
        if (self.audio.length > self.chunkStartLen) [self.audio setLength:self.chunkStartLen];
        NSInteger idx = self.chunkIdx;
        [self closeSocket];
        [self startChunk:idx];
        return;
    }
    [self finishWithError:err];
}

- (void)closeSocket {
    NSURLSessionWebSocketTask *t = self.task;
    NSURLSession *s = self.session;
    self.task = nil;
    self.session = nil;
    [t cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
    [s invalidateAndCancel];
}

- (void)finishWithAudio:(NSData *)data {
    if (self.finished) return;
    self.finished = YES;
    [self closeSocket];
    if (self.regKey) [gNREdgeActive removeObjectForKey:self.regKey];
    void (^cb)(NSData *, NSError *) = self.completion;
    self.completion = nil;
    if (cb) cb([data copy], nil);
}

- (void)finishWithError:(NSError *)err {
    if (self.finished) return;
    self.finished = YES;
    [self closeSocket];
    if (self.regKey) [gNREdgeActive removeObjectForKey:self.regKey];
    void (^cb)(NSData *, NSError *) = self.completion;
    self.completion = nil;
    if (cb) cb(nil, err);
}

- (void)cancel {
    if (self.finished) return;
    self.finished = YES;
    self.completion = nil;
    [self closeSocket];
    if (self.regKey) [gNREdgeActive removeObjectForKey:self.regKey];
}

#pragma NSURLSessionWebSocketDelegate

- (void)URLSession:(NSURLSession *)session webSocketTask:(NSURLSessionWebSocketTask *)webSocketTask didOpenWithProtocol:(NSString *)protocol {
    if (self.finished || webSocketTask != self.task) return;
    self.lastActivity = [NSDate timeIntervalSinceReferenceDate];
    NSString *cfgStr = [NSString stringWithFormat:
        @"X-Timestamp:%@\r\nContent-Type:application/json; charset=utf-8\r\nPath:speech.config\r\n\r\n"
        @"{\"context\":{\"synthesis\":{\"audio\":{\"metadataoptions\":{\"sentenceBoundaryEnabled\":\"false\",\"wordBoundaryEnabled\":\"false\"},\"outputFormat\":\"audio-24khz-48kbitrate-mono-mp3\"}}}}\r\n",
        NREdgeDateString()];
    [self.task sendMessage:[[NSURLSessionWebSocketMessage alloc] initWithString:cfgStr] completionHandler:^(NSError *err) {}];
    NSString *chunk = (self.chunkIdx < (NSInteger)self.chunks.count) ? self.chunks[(NSUInteger)self.chunkIdx] : @"";
    NSString *ssml = [NSString stringWithFormat:
        @"<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='en-US'><voice name='%@'><prosody pitch='+0Hz' rate='%@' volume='+0%%'>%@</prosody></voice></speak>",
        self.shortName, NREdgeRateString(self.ratePct), chunk];
    NSString *msg = [NSString stringWithFormat:
        @"X-RequestId:%@\r\nContent-Type:application/ssml+xml\r\nX-Timestamp:%@Z\r\nPath:ssml\r\n\r\n%@",
        self.reqId, NREdgeDateString(), ssml];
    __weak NREdgeSynth *ws = self;
    [self.task sendMessage:[[NSURLSessionWebSocketMessage alloc] initWithString:msg] completionHandler:^(NSError *err) {
        __strong NREdgeSynth *ss = ws;
        if (err && ss && !ss.finished) [ss failOrRetry:err];
    }];
    [self receiveNext];
}

- (void)receiveNext {
    if (self.finished || !self.task) return;
    NSURLSessionWebSocketTask *t = self.task;
    __weak NREdgeSynth *ws = self;
    [t receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *message, NSError *error) {
        __strong NREdgeSynth *ss = ws;
        if (!ss || ss.finished || ss.task != t) return;
        if (error) { [ss failOrRetry:error]; return; }
        ss.lastActivity = [NSDate timeIntervalSinceReferenceDate];
        if (message.type == NSURLSessionWebSocketMessageTypeData) {
            NSData *d = message.data;
            if (d.length >= 2) {
                const uint8_t *b = (const uint8_t *)d.bytes;
                NSUInteger hlen = ((NSUInteger)b[0] << 8) | (NSUInteger)b[1];
                if (2 + hlen <= d.length) {
                    NSData *hd = [d subdataWithRange:NSMakeRange(2, hlen)];
                    NSString *hs = [[NSString alloc] initWithData:hd encoding:NSUTF8StringEncoding];
                    if ([hs containsString:@"Path:audio"]) {
                        NSUInteger alen = d.length - 2 - hlen;
                        if (alen > 0) [ss.audio appendData:[d subdataWithRange:NSMakeRange(2 + hlen, alen)]];
                    }
                }
            }
        } else {
            NSString *s = message.string ?: @"";
            if ([s containsString:@"Path:turn.end"]) {
                if (ss.chunkIdx + 1 < (NSInteger)ss.chunks.count) {
                    NSInteger nextIdx = ss.chunkIdx + 1;
                    ss.retryCount = 0;
                    ss.chunkStartLen = ss.audio.length;
                    [ss closeSocket];
                    [ss startChunk:nextIdx];
                } else if (ss.audio.length > 0) {
                    [ss finishWithAudio:ss.audio];
                } else {
                    [ss failOrRetry:[NSError errorWithDomain:@"NREdge" code:2 userInfo:@{NSLocalizedDescriptionKey: @"没有收到音频"}]];
                }
                return;
            }
        }
        [ss receiveNext];
    }];
}

- (void)URLSession:(NSURLSession *)session webSocketTask:(NSURLSessionWebSocketTask *)webSocketTask didCloseWithCode:(NSURLSessionWebSocketCloseCode)closeCode reason:(NSData *)reason {
    if (self.finished || webSocketTask != self.task) return;
    [self failOrRetry:[NSError errorWithDomain:@"NREdge" code:closeCode ?: 3 userInfo:@{NSLocalizedDescriptionKey: @"连接被关闭"}]];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (self.finished || task != self.task) return;
    [self failOrRetry:error ?: [NSError errorWithDomain:@"NREdge" code:4 userInfo:@{NSLocalizedDescriptionKey: @"网络连接中断"}]];
}

@end

#pragma mark - 朗读语音公用小工具

// 手机里已安装的中文语音里，挑质量最好的一个（优先 zh-CN；优质 > 增强 > 默认）
static AVSpeechSynthesisVoice *NRBestChineseVoice(void) {
    AVSpeechSynthesisVoice *bestCN = nil;
    AVSpeechSynthesisVoice *bestOther = nil;
    for (AVSpeechSynthesisVoice *v in [AVSpeechSynthesisVoice speechVoices]) {
        if (![v.language hasPrefix:@"zh"]) continue;
        if ([v.language hasPrefix:@"zh-CN"] || [v.language isEqualToString:@"zh_CN"]) {
            if (!bestCN || v.quality > bestCN.quality) bestCN = v;
        } else {
            if (!bestOther || v.quality > bestOther.quality) bestOther = v;
        }
    }
    if (bestCN) return bestCN;
    if (bestOther) return bestOther;
    return [AVSpeechSynthesisVoice voiceWithLanguage:@"zh-CN"];
}

static NSString *NRVoiceDisplayName(AVSpeechSynthesisVoice *v) {
    NSString *n = v.name ?: @"";
    NSString *low = [n lowercaseString];
    if ([low containsString:@"ting"] || [low containsString:@"tian"]) return @"婷婷";
    if ([low containsString:@"li-mu"] || [low containsString:@"limu"]) return @"李沐";
    if ([low containsString:@"yu-shu"] || [low containsString:@"yushu"]) return @"雨舒";
    if ([low containsString:@"mei-jia"] || [low containsString:@"meijia"]) return @"美佳";
    if ([low containsString:@"sin-ji"] || [low containsString:@"sinji"]) return @"善怡";
    return n;
}

static NSString *NRVoiceQualityText(AVSpeechSynthesisVoice *v) {
    switch (v.quality) {
        case AVSpeechSynthesisVoiceQualityPremium:   return @"优质";
        case AVSpeechSynthesisVoiceQualityEnhanced:  return @"增强";
        default:                                     return @"默认";
    }
}

static NSString *NRVoiceLangText(AVSpeechSynthesisVoice *v) {
    if ([v.language hasPrefix:@"zh-CN"]) return @"普通话";
    if ([v.language hasPrefix:@"zh-TW"]) return @"台湾";
    if ([v.language hasPrefix:@"zh-HK"]) return @"粤语";
    return v.language ?: @"";
}

static double NRSpeechRateMultiplier(void) {
    double m = [[NSUserDefaults standardUserDefaults] doubleForKey:kUDSpeechRate];
    if (m < 0.5 || m > 1.5) m = 0.9;
    return m;
}

#pragma mark - 朗读语音设置页（选音色 + 调语速）

@interface VoiceVC : UITableViewController {
    NSArray<AVSpeechSynthesisVoice *> *_voices;
    AVSpeechSynthesizer *_preview;
    AVAudioPlayer *_edgePreviewPlayer;
    NSInteger _previewGen;
}
@end

@implementation VoiceVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"朗读语音";
    self.tableView.tableFooterView = [UIView new];
    _preview = [[AVSpeechSynthesizer alloc] init];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:NO animated:animated];
    [self reloadVoices];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    _previewGen++;
    if (_preview.isSpeaking) [_preview stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    if (_edgePreviewPlayer) { [_edgePreviewPlayer stop]; _edgePreviewPlayer = nil; }
    [[AVAudioSession sharedInstance] setActive:NO
                                   withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                         error:NULL];
}

- (void)reloadVoices {
    NSMutableArray<AVSpeechSynthesisVoice *> *arr = [NSMutableArray array];
    for (AVSpeechSynthesisVoice *v in [AVSpeechSynthesisVoice speechVoices]) {
        if ([v.language hasPrefix:@"zh"]) [arr addObject:v];
    }
    [arr sortUsingComparator:^NSComparisonResult(AVSpeechSynthesisVoice *a, AVSpeechSynthesisVoice *b) {
        BOOL ac = [a.language hasPrefix:@"zh-CN"];
        BOOL bc = [b.language hasPrefix:@"zh-CN"];
        if (ac != bc) return ac ? NSOrderedAscending : NSOrderedDescending;
        if (a.quality != b.quality) return (a.quality > b.quality) ? NSOrderedAscending : NSOrderedDescending;
        return [a.name compare:b.name];
    }];
    _voices = arr;
    [self.tableView reloadData];
}

// 当前选中的音色：没选过 → 默认在线「晓晓」
- (NSString *)currentVoiceId {
    NSString *sel = [[NSUserDefaults standardUserDefaults] stringForKey:kUDVoiceId];
    if (sel.length == 0) return [kNREdgeVoicePrefix stringByAppendingString:kNREdgeDefaultVoice];
    return sel;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 6; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return (NSInteger)NREdgeVoiceList().count;
    if (section == 1) return (NSInteger)_voices.count;
    if (section == 4) return 2;
    return 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return @"在线神经音色 · 微软（点一下试听并选用，需联网）";
    if (section == 1) return @"手机系统音色（离线可用）";
    if (section == 2) return @"语速";
    if (section == 3) return @"锁屏 / 控制中心";
    if (section == 4) return @"语音缓存与省流量 / 省电";
    return nil;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 5) return 240;
    return 48;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *cur = [self currentVoiceId];
    if (indexPath.section == 0) {
        static NSString *cid = @"edgevoicecell";
        UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:cid];
        if (!c) c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cid];
        NSDictionary *d = NREdgeVoiceList()[(NSUInteger)indexPath.row];
        NSString *vid = [kNREdgeVoicePrefix stringByAppendingString:d[@"id"]];
        c.textLabel.text = d[@"name"];
        c.textLabel.font = [UIFont systemFontOfSize:16];
        c.detailTextLabel.text = [NSString stringWithFormat:@"%@ · 在线", d[@"desc"]];
        c.detailTextLabel.textColor = [UIColor grayColor];
        c.detailTextLabel.font = [UIFont systemFontOfSize:12];
        c.accessoryType = [vid isEqualToString:cur] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        return c;
    }
    if (indexPath.section == 1) {
        static NSString *cid = @"voicecell";
        UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:cid];
        if (!c) c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cid];
        AVSpeechSynthesisVoice *v = _voices[(NSUInteger)indexPath.row];
        c.textLabel.text = NRVoiceDisplayName(v);
        c.textLabel.font = [UIFont systemFontOfSize:16];
        c.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@音质", NRVoiceLangText(v), NRVoiceQualityText(v)];
        c.detailTextLabel.textColor = [UIColor grayColor];
        c.detailTextLabel.font = [UIFont systemFontOfSize:12];
        c.accessoryType = [v.identifier isEqualToString:cur] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        return c;
    }
    if (indexPath.section == 2) {
        static NSString *cid = @"ratecell";
        UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:cid];
        if (!c) {
            c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cid];
            c.selectionStyle = UITableViewCellSelectionStyleNone;
            UISlider *sl = [[UISlider alloc] init];
            sl.minimumValue = 0.5; sl.maximumValue = 1.5;
            sl.tag = 501;
            sl.autoresizingMask = UIViewAutoresizingFlexibleWidth;
            [sl addTarget:self action:@selector(rateChanged:) forControlEvents:UIControlEventValueChanged];
            [c.contentView addSubview:sl];
            UILabel *lab = [[UILabel alloc] init];
            lab.tag = 502;
            lab.textAlignment = NSTextAlignmentRight;
            lab.font = [UIFont systemFontOfSize:15];
            lab.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
            [c.contentView addSubview:lab];
        }
        UISlider *sl = (UISlider *)[c.contentView viewWithTag:501];
        UILabel *lab = (UILabel *)[c.contentView viewWithTag:502];
        CGFloat w = tableView.bounds.size.width;
        sl.frame = CGRectMake(16, 8, w - 16 - 80, 32);
        lab.frame = CGRectMake(w - 68, 8, 52, 32);
        double m = NRSpeechRateMultiplier();
        sl.value = (float)m;
        lab.text = [NSString stringWithFormat:@"%.1f×", m];
        return c;
    }
    if (indexPath.section == 3) {
        static NSString *cid = @"lockcell";
        UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:cid];
        if (!c) {
            c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cid];
            c.selectionStyle = UITableViewCellSelectionStyleNone;
            c.textLabel.text = @"在锁屏 / 控制中心显示播放控制";
            c.textLabel.font = [UIFont systemFontOfSize:16];
            c.textLabel.adjustsFontSizeToFitWidth = YES;
            UISwitch *sw = [[UISwitch alloc] init];
            sw.tag = 504;
            sw.onTintColor = [UIColor colorWithRed:0.13 green:0.48 blue:0.33 alpha:1.0];
            [sw addTarget:self action:@selector(lockSwitchChanged:) forControlEvents:UIControlEventValueChanged];
            c.accessoryView = sw;
        }
        UISwitch *sw = (UISwitch *)c.accessoryView;
        sw.on = NRShowLockControls();
        return c;
    }
    if (indexPath.section == 4) {
        BOOL wifiRow = (indexPath.row == 1);
        static NSString *cid0 = @"prefetchcell";
        static NSString *cid1 = @"wificell";
        NSString *cid = wifiRow ? cid1 : cid0;
        UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:cid];
        if (!c) {
            c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cid];
            c.selectionStyle = UITableViewCellSelectionStyleNone;
            c.textLabel.text = wifiRow ? @"仅 Wi-Fi 使用在线音色" : @"连续缓存后面几页语音";
            c.textLabel.font = [UIFont systemFontOfSize:16];
            c.textLabel.adjustsFontSizeToFitWidth = YES;
            UISwitch *sw = [[UISwitch alloc] init];
            sw.tag = wifiRow ? 506 : 505;
            sw.onTintColor = [UIColor colorWithRed:0.13 green:0.48 blue:0.33 alpha:1.0];
            [sw addTarget:self action:(wifiRow ? @selector(wifiSwitchChanged:) : @selector(prefetchSwitchChanged:)) forControlEvents:UIControlEventValueChanged];
            c.accessoryView = sw;
        }
        UISwitch *sw = (UISwitch *)c.accessoryView;
        sw.on = wifiRow ? NRWiFiOnlyVoiceEnabled() : NRVoicePrefetchEnabled();
        return c;
    }
    static NSString *cid = @"footcell";
    UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:cid];
    if (!c) {
        c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cid];
        c.selectionStyle = UITableViewCellSelectionStyleNone;
        UILabel *l = [[UILabel alloc] init];
        l.tag = 503;
        l.numberOfLines = 0;
        l.font = [UIFont systemFontOfSize:13];
        l.textColor = [UIColor grayColor];
        l.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        [c.contentView addSubview:l];
    }
    UILabel *l = (UILabel *)[c.contentView viewWithTag:503];
    l.frame = CGRectMake(16, 10, tableView.bounds.size.width - 32, 210);
    l.text = @"在线音色用微软的神经网络朗读，最像真人，但需要联网；断网时会自动换回手机系统语音。\n打开「锁屏 / 控制中心显示播放控制」后，朗读时可以像听歌一样在锁屏和控制中心暂停 / 继续 / 切上一章下一章。\n「连续缓存后面几页语音」打开时，会提前把后面最多 6 页（可跨到下一章）合成好，听完一页立刻接上几乎不用等；关掉后每页开始前要等一两秒缓冲，但能省流量和后台耗电。不朗读只看书时本来就不会联网。\n打开「仅 Wi-Fi 使用在线音色」后，用手机流量时会自动改用系统离线语音，不走流量、也更省电；手机开了低电量模式时会自动停止提前缓存。\n更多离线音色：设置 → 辅助功能 → 朗读内容 → 声音 → 中文（普通话）下载「增强 / 优质」语音，下载完会出现在上面的系统音色里。";
    return c;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        NSDictionary *d = NREdgeVoiceList()[(NSUInteger)indexPath.row];
        NSString *shortName = d[@"id"];
        [[NSUserDefaults standardUserDefaults] setObject:[kNREdgeVoicePrefix stringByAppendingString:shortName] forKey:kUDVoiceId];
        [tableView reloadData];
        [self previewEdgeVoice:shortName name:d[@"name"]];
        return;
    }
    if (indexPath.section == 1) {
        AVSpeechSynthesisVoice *v = _voices[(NSUInteger)indexPath.row];
        [[NSUserDefaults standardUserDefaults] setObject:v.identifier forKey:kUDVoiceId];
        [tableView reloadData];
        [self previewVoice:v];
        return;
    }
}

- (void)previewVoice:(AVSpeechSynthesisVoice *)v {
    _previewGen++;
    if (_edgePreviewPlayer) { [_edgePreviewPlayer stop]; _edgePreviewPlayer = nil; }
    if (_preview.isSpeaking) [_preview stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    NSString *t = [NSString stringWithFormat:@"你好，我是%@，现在用这个声音朗读小说。", NRVoiceDisplayName(v)];
    AVSpeechUtterance *u = [AVSpeechUtterance speechUtteranceWithString:t];
    u.voice = v;
    u.rate = (float)(AVSpeechUtteranceDefaultSpeechRate * NRSpeechRateMultiplier());
    [_preview speakUtterance:u];
}

// 在线音色试听：现合成一句短的，播出来
- (void)previewEdgeVoice:(NSString *)shortName name:(NSString *)name {
    _previewGen++;
    NSInteger gen = _previewGen;
    if (_preview.isSpeaking) [_preview stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    if (_edgePreviewPlayer) { [_edgePreviewPlayer stop]; _edgePreviewPlayer = nil; }
    NSString *t = [NSString stringWithFormat:@"你好，我是%@，现在用这个声音朗读小说。", name];
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback error:NULL];
    [[AVAudioSession sharedInstance] setActive:YES error:NULL];
    NSInteger ratePct = NREdgeRatePercent(NRSpeechRateMultiplier());
    __weak VoiceVC *ws = self;
    [NREdgeSynth synthesizeText:t voice:shortName ratePct:ratePct completion:^(NSData *audio, NSError *err) {
        __strong VoiceVC *ss = ws;
        if (!ss || gen != ss->_previewGen) return;
        if (audio.length > 0) {
            NSError *e = nil;
            AVAudioPlayer *p = [[AVAudioPlayer alloc] initWithData:audio error:&e];
            if (p && !e) {
                ss->_edgePreviewPlayer = p;
                [p prepareToPlay];
                [p play];
                return;
            }
        }
        UIAlertController *al = [UIAlertController alertControllerWithTitle:@"试听失败"
                                                                    message:@"连不上微软朗读服务，请检查网络。音色已选中，断网时朗读会自动换用手机系统语音。"
                                                             preferredStyle:UIAlertControllerStyleAlert];
        [al addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        if (ss.view.window) [ss presentViewController:al animated:YES completion:nil];
    }];
}

- (void)lockSwitchChanged:(UISwitch *)sw {
    [[NSUserDefaults standardUserDefaults] setBool:sw.isOn forKey:kUDLockControls];
}

- (void)prefetchSwitchChanged:(UISwitch *)sw {
    [[NSUserDefaults standardUserDefaults] setBool:sw.isOn forKey:kUDVoicePrefetch];
}

- (void)wifiSwitchChanged:(UISwitch *)sw {
    [[NSUserDefaults standardUserDefaults] setBool:sw.isOn forKey:kUDWiFiOnlyVoice];
}

- (void)rateChanged:(UISlider *)s {
    double r = round(s.value * 10.0) / 10.0;
    [[NSUserDefaults standardUserDefaults] setDouble:r forKey:kUDSpeechRate];
    NSIndexPath *ip = [NSIndexPath indexPathForRow:0 inSection:2];
    UITableViewCell *c = [self.tableView cellForRowAtIndexPath:ip];
    UILabel *lab = (UILabel *)[c.contentView viewWithTag:502];
    lab.text = [NSString stringWithFormat:@"%.1f×", r];
}

@end

// 0.5 秒静音 WAV（8kHz 16bit 单声道）：后台等下一段语音合成时循环播它，防止 App 被系统挂起
static NSData *NRSilentWavData(void) {
    static NSData *d = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        uint32_t sr = 8000, dataSize = 8000;
        NSMutableData *m = [NSMutableData data];
        [m appendBytes:"RIFF" length:4];
        uint32_t chunk = 36 + dataSize; [m appendBytes:&chunk length:4];
        [m appendBytes:"WAVE" length:4];
        [m appendBytes:"fmt " length:4];
        uint32_t fmtLen = 16; [m appendBytes:&fmtLen length:4];
        uint16_t fmt = 1; [m appendBytes:&fmt length:2];
        uint16_t ch = 1; [m appendBytes:&ch length:2];
        [m appendBytes:&sr length:4];
        uint32_t byteRate = sr * 2; [m appendBytes:&byteRate length:4];
        uint16_t blockAlign = 2; [m appendBytes:&blockAlign length:2];
        uint16_t bits = 16; [m appendBytes:&bits length:2];
        [m appendBytes:"data" length:4];
        [m appendBytes:&dataSize length:4];
        [m increaseLengthBy:dataSize];   // 全 0 = 静音
        d = [m copy];
    });
    return d;
}

#pragma mark - 阅读页

@interface ReaderVC () <AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate> {
    BOOL _menuVisible;
    BOOL _shown;        // 第一页已经显示过
    BOOL _loaded;       // 正文已解析完
    BOOL _locked;       // 锁定后：点哪里都是下一页
    BOOL _reading;      // 正在朗读（TTS）
    BOOL _readingPaused; // 朗读中但被暂停（锁屏/控制中心暂停）
    BOOL _waiting;      // 在线合成中（按钮显示「缓冲」）
    BOOL _panActive;    // 跟手拖动翻页中
    BOOL _panBlocked;   // 本次拖动不处理（菜单开着/竖划/屏幕左边缘）
    BOOL _panTurning;   // 拖动翻页收尾动画进行中
    BOOL _bgDrawSkipped; // 后台/熄屏期间跳过了页面绘制，回前台要补画
    AVSpeechSynthesizer *_synth;
    // —— 在线神经音色朗读（Edge TTS）——
    NREdgeSynth *_edgeSynth;       // 当前正在合成的这一页
    AVAudioPlayer *_edgePlayer;    // 正在播放这一页的音频
    NSTimeInterval _edgeCooldownUntil; // 在线失败后的冷却截止：冷却期间先用系统语音，过了自动再试在线
    NSTimeInterval _waitStartTime;     // 本次「缓冲」开始的时间
    NSInteger _readGen;            // 朗读代际：停止/重开一次 +1，用来丢弃过期回调
    NSInteger _currentSpeakPage;   // 当前正在读的页码
    NSMutableArray<NSDictionary *> *_prefetchQueue;         // 连续预取排队中的页
    NSMutableDictionary<NSString *, NSData *> *_audioCache; // 已缓存好的音频（key = 章-页-音色|语速）
    NSDictionary *_prefetchSynthItem;                        // 正在合成的预取条目
    NSString *_prefetchKeyPrefix;                            // 本次朗读的音色|语速
    NSMutableDictionary<NSNumber *, NSArray<NSString *> *> *_chapterPageTexts; // 其它章节按需算好的每页文字
}
@property (nonatomic, copy) NSString *bookPath;
@property (nonatomic, copy) NSString *bookName;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSString *chapterText;
@property (nonatomic, strong) NSArray<NSValue *> *chapterRanges;
@property (nonatomic, strong) NSArray<NSString *> *chapterTitles;
@property (nonatomic, assign) NSInteger chapter;
@property (nonatomic, assign) NSInteger page;
@property (nonatomic, strong) NSArray<NRBlock *> *blocks;
@property (nonatomic, strong) NSArray<NRPageItem *> *pageItems;
@property (nonatomic, assign) NSInteger fontSize;
@property (nonatomic, assign) NSInteger themeIdx;
@property (nonatomic, assign) NSUInteger pendingOffset;
@property (nonatomic, assign) BOOL hasPendingOffset;

@property (nonatomic, strong) NRPageView *pageView;
@property (nonatomic, strong) UILabel *headerLabel;
@property (nonatomic, strong) UILabel *footerLabel;
@property (nonatomic, strong) UIView *topBar;
@property (nonatomic, strong) UIView *bottomBar;
@property (nonatomic, strong) UIButton *backBtn;
@property (nonatomic, strong) UIButton *voiceBtn;
@property (nonatomic, strong) UIButton *readBtn;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *catalogBtn;
@property (nonatomic, strong) UILabel *progressLabel;
@property (nonatomic, strong) UIButton *fontMinusBtn;
@property (nonatomic, strong) UIButton *fontPlusBtn;
@property (nonatomic, strong) UIButton *themeBtn;
@property (nonatomic, strong) UIButton *prevChapBtn;
@property (nonatomic, strong) UIButton *nextChapBtn;
@property (nonatomic, strong) UIButton *lockBtn;
@property (nonatomic, strong) UISlider *pageSlider;
@property (nonatomic, strong) UIView *loadingView;
// —— 锁屏 / 控制中心（MPNowPlayingInfoCenter）——
@property (nonatomic, strong) NSMutableArray *npTargets;
@property (nonatomic, strong) UIImage *npArtwork;
// —— 朗读稳定性：在途预取任务 + 后台缓冲时的静音保活 ——
@property (nonatomic, strong) NREdgeSynth *prefetchSynth;
@property (nonatomic, strong) AVAudioPlayer *keepAlivePlayer;
@end

@implementation ReaderVC

- (instancetype)initWithBookPath:(NSString *)path name:(NSString *)name {
    if (self = [super initWithNibName:nil bundle:nil]) {
        _bookPath = [path copy];
        _bookName = [name copy];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    MPRemoteCommandCenter *cc = [MPRemoteCommandCenter sharedCommandCenter];
    for (id t in self.npTargets) {
        [cc.playCommand removeTarget:t];
        [cc.pauseCommand removeTarget:t];
        [cc.togglePlayPauseCommand removeTarget:t];
        [cc.nextTrackCommand removeTarget:t];
        [cc.previousTrackCommand removeTarget:t];
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    self.fontSize = [ud integerForKey:kUDFontSize];
    if (self.fontSize < 12 || self.fontSize > 34) self.fontSize = 20;
    self.themeIdx = [ud integerForKey:kUDTheme];

    self.pageView = [[NRPageView alloc] initWithFrame:self.view.bounds];
    self.pageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.pageView];

    self.headerLabel = [[UILabel alloc] init];
    self.headerLabel.font = [UIFont systemFontOfSize:12];
    self.headerLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.view addSubview:self.headerLabel];

    self.footerLabel = [[UILabel alloc] init];
    self.footerLabel.font = [UIFont systemFontOfSize:12];
    self.footerLabel.textAlignment = NSTextAlignmentCenter;
    [self.view addSubview:self.footerLabel];

    [self buildBars];
    [self buildLoadingView];

    _synth = [[AVSpeechSynthesizer alloc] init];
    _synth.delegate = self;

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
    [self.pageView addGestureRecognizer:tap];

    // 跟手拖动翻页（取代原来瞬时触发的左右滑）
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    pan.maximumNumberOfTouches = 1;
    [self.pageView addGestureRecognizer:pan];
    [self setupRemoteCommands];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appDidBecomeActive)
                                                 name:UIApplicationDidBecomeActiveNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appDidEnterBackground)
                                                 name:UIApplicationDidEnterBackgroundNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(audioInterrupted:)
                                                 name:AVAudioSessionInterruptionNotification
                                               object:nil];

    // 锁定状态下长按屏幕：解锁并呼出菜单
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
    lp.minimumPressDuration = 0.6;
    [self.pageView addGestureRecognizer:lp];

    [self applyThemeColors];
    [self startLoadingBook];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:YES animated:animated];
    [self setNeedsStatusBarAppearanceUpdate];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if (_reading) [self stopReading];
    [self saveProgress];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutChrome];
    [self tryShowFirstPage];
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return self.themeIdx == 3 ? UIStatusBarStyleLightContent : UIStatusBarStyleDefault;
}

- (BOOL)prefersStatusBarHidden {
    return YES;   // 看书时隐藏系统状态栏（时间 / 电量 / 信号）
}

#pragma mark 界面搭建

- (void)buildBars {
    self.topBar = [[UIView alloc] init];
    self.topBar.alpha = 0;
    self.topBar.userInteractionEnabled = NO;
    [self.view addSubview:self.topBar];

    self.backBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.backBtn setTitle:@"‹ 返回" forState:UIControlStateNormal];
    self.backBtn.titleLabel.font = [UIFont systemFontOfSize:16];
    [self.backBtn addTarget:self action:@selector(goBack) forControlEvents:UIControlEventTouchUpInside];
    [self.topBar addSubview:self.backBtn];

    self.titleLabel = [[UILabel alloc] init];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    self.titleLabel.text = self.bookName;
    self.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.topBar addSubview:self.titleLabel];

    self.catalogBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.catalogBtn setTitle:@"目录" forState:UIControlStateNormal];
    self.catalogBtn.titleLabel.font = [UIFont systemFontOfSize:16];
    [self.catalogBtn addTarget:self action:@selector(openCatalog) forControlEvents:UIControlEventTouchUpInside];
    [self.topBar addSubview:self.catalogBtn];

    self.readBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.readBtn setTitle:@"朗读" forState:UIControlStateNormal];
    self.readBtn.titleLabel.font = [UIFont systemFontOfSize:16];
    [self.readBtn addTarget:self action:@selector(readTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.topBar addSubview:self.readBtn];

    self.voiceBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.voiceBtn setTitle:@"语音" forState:UIControlStateNormal];
    self.voiceBtn.titleLabel.font = [UIFont systemFontOfSize:16];
    [self.voiceBtn addTarget:self action:@selector(voiceTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.topBar addSubview:self.voiceBtn];

    self.bottomBar = [[UIView alloc] init];
    self.bottomBar.alpha = 0;
    self.bottomBar.userInteractionEnabled = NO;
    [self.view addSubview:self.bottomBar];

    self.progressLabel = [[UILabel alloc] init];
    self.progressLabel.font = [UIFont systemFontOfSize:12];
    self.progressLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.bottomBar addSubview:self.progressLabel];

    self.fontMinusBtn = [self barButton:@"字号−" action:@selector(fontMinusTapped)];
    self.fontPlusBtn = [self barButton:@"字号＋" action:@selector(fontPlusTapped)];
    self.themeBtn = [self barButton:@"背景" action:@selector(themeTapped)];
    self.prevChapBtn = [self barButton:@"上一章" action:@selector(prevChapterTapped)];
    self.nextChapBtn = [self barButton:@"下一章" action:@selector(nextChapterTapped)];
    self.lockBtn = [self barButton:@"锁定" action:@selector(lockTapped)];
    for (UIButton *b in @[self.fontMinusBtn, self.fontPlusBtn, self.themeBtn, self.prevChapBtn, self.nextChapBtn, self.lockBtn]) {
        [self.bottomBar addSubview:b];
    }

    // 本章进度条：拖动快速定位到本章任意位置
    self.pageSlider = [[UISlider alloc] init];
    self.pageSlider.minimumValue = 0.0;
    self.pageSlider.maximumValue = 1.0;
    self.pageSlider.continuous = YES;
    [self.pageSlider addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
    [self.pageSlider addTarget:self action:@selector(sliderTouchEnded:)
             forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [self.bottomBar addSubview:self.pageSlider];
}

- (UIButton *)barButton:(NSString *)title action:(SEL)sel {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:14];
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)buildLoadingView {
    self.loadingView = [[UIView alloc] init];
    self.loadingView.userInteractionEnabled = NO;

    UIActivityIndicatorView *sp = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    sp.tag = 101;
    [sp startAnimating];
    [self.loadingView addSubview:sp];

    UILabel *ll = [[UILabel alloc] init];
    ll.tag = 102;
    ll.text = @"正在打开…";
    ll.textAlignment = NSTextAlignmentCenter;
    ll.font = [UIFont systemFontOfSize:13];
    [self.loadingView addSubview:ll];

    [self.view addSubview:self.loadingView];
}

- (void)layoutChrome {
    CGFloat W = self.view.bounds.size.width;
    CGFloat H = self.view.bounds.size.height;
    CGFloat st = self.view.safeAreaInsets.top; if (st < 20) st = 20;
    CGFloat sb = self.view.safeAreaInsets.bottom;

    self.pageView.frame = self.view.bounds;
    self.headerLabel.frame = CGRectMake(18, st + 4, W - 36, 16);
    self.footerLabel.frame = CGRectMake(18, H - sb - 30, W - 36, 16);

    self.topBar.frame = CGRectMake(0, 0, W, st + 44);
    self.backBtn.frame = CGRectMake(2, st, 64, 44);
    self.titleLabel.frame = CGRectMake(68, st, W - 68 - 172, 44);
    self.voiceBtn.frame = CGRectMake(W - 170, st, 54, 44);
    self.readBtn.frame = CGRectMake(W - 114, st, 54, 44);
    self.catalogBtn.frame = CGRectMake(W - 58, st, 54, 44);

    CGFloat barH = 112 + sb;
    self.bottomBar.frame = CGRectMake(0, H - barH, W, barH);
    self.progressLabel.frame = CGRectMake(16, 4, W - 32, 16);
    self.pageSlider.frame = CGRectMake(16, 22, W - 32, 28);

    NSArray<UIButton *> *btns = @[self.fontMinusBtn, self.fontPlusBtn, self.themeBtn, self.prevChapBtn, self.nextChapBtn, self.lockBtn];
    CGFloat gap = 4;
    CGFloat bw = (W - 24 - gap * (CGFloat)(btns.count - 1)) / (CGFloat)btns.count;
    for (NSUInteger i = 0; i < btns.count; i++) {
        btns[i].frame = CGRectMake(12 + i * (bw + gap), 54, bw, 44);
    }

    self.loadingView.frame = CGRectMake(0, H / 2 - 44, W, 88);
    [self.loadingView viewWithTag:101].frame = CGRectMake(W / 2 - 12, 0, 24, 24);
    [self.loadingView viewWithTag:102].frame = CGRectMake(0, 36, W, 20);
}

- (void)applyThemeColors {
    NRThemeSpec sp = NRThemeAt(self.themeIdx);
    UIColor *bg = NRHex(sp.bg);
    UIColor *fg = NRHex(sp.fg);
    UIColor *sub = NRHex(sp.sub);
    UIColor *bar = NRHex(sp.bar);
    UIColor *barFg = NRHex(sp.barFg);

    self.view.backgroundColor = bg;
    self.pageView.pageBg = bg;
    self.pageView.pageFg = fg;
    self.pageView.backgroundColor = bg;
    self.headerLabel.textColor = sub;
    self.footerLabel.textColor = sub;
    self.topBar.backgroundColor = bar;
    self.bottomBar.backgroundColor = bar;
    self.titleLabel.textColor = barFg;
    self.progressLabel.textColor = sub;
    [self.backBtn setTitleColor:barFg forState:UIControlStateNormal];
    [self.catalogBtn setTitleColor:barFg forState:UIControlStateNormal];
    [self.readBtn setTitleColor:barFg forState:UIControlStateNormal];
    [self.voiceBtn setTitleColor:barFg forState:UIControlStateNormal];
    for (UIButton *b in @[self.fontMinusBtn, self.fontPlusBtn, self.themeBtn, self.prevChapBtn, self.nextChapBtn, self.lockBtn]) {
        [b setTitleColor:barFg forState:UIControlStateNormal];
    }
    self.pageSlider.minimumTrackTintColor = barFg;
    self.pageSlider.maximumTrackTintColor = sub;
    [self.themeBtn setTitle:[NSString stringWithFormat:@"背景·%@", NRThemeName(self.themeIdx)]
                   forState:UIControlStateNormal];
    ((UILabel *)[self.loadingView viewWithTag:102]).textColor = sub;
    ((UIActivityIndicatorView *)[self.loadingView viewWithTag:101]).color = sub;
    [self setNeedsStatusBarAppearanceUpdate];
    [self.pageView setNeedsDisplay];
}

#pragma mark 载入书籍（后台线程解析，不卡界面）

- (void)startLoadingBook {
    NSString *path = self.bookPath;
    NSDictionary *pg = NRAllProgress()[path];
    __weak typeof(self) ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSString *text = NRLoadTextFile(path);
            NSMutableArray *ranges = [NSMutableArray array];
            NSMutableArray *titles = [NSMutableArray array];
            NRBuildChapters(text, ranges, titles);
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(ws) ss = ws;
                if (!ss) return;
                ss.text = text;
                ss.chapterRanges = ranges;
                ss.chapterTitles = titles;
                if ([pg isKindOfClass:[NSDictionary class]]) {
                    ss.pendingOffset = [pg[@"off"] unsignedIntegerValue];
                    ss.hasPendingOffset = YES;
                }
                ss->_loaded = YES;
                ss.loadingView.hidden = YES;
                [ss tryShowFirstPage];
            });
        }
    });
}

- (void)tryShowFirstPage {
    if (_shown || !_loaded) return;
    if (self.view.bounds.size.height < 200 || self.pageView.bounds.size.height < 200) return;
    _shown = YES;
    [self locateAndShow];
}

#pragma mark 排版 / 分页

// 正文区域（UIKit 坐标：原点在左上，y 向下）
- (CGRect)textAreaRect {
    CGFloat W = self.view.bounds.size.width;
    CGFloat H = self.view.bounds.size.height;
    CGFloat st = self.view.safeAreaInsets.top; if (st < 20) st = 20;
    CGFloat sb = self.view.safeAreaInsets.bottom;
    CGFloat top = st + 26;
    CGFloat bottom = sb + 36;
    return CGRectMake(18, top, W - 36, H - top - bottom);
}

// 给 CoreText 用的矩形（翻转后的坐标系，y 从下往上）
- (CGRect)ctPathRect {
    CGRect a = [self textAreaRect];
    CGFloat H = self.view.bounds.size.height;
    return CGRectMake(a.origin.x, H - CGRectGetMaxY(a), a.size.width, a.size.height);
}

- (NSAttributedString *)attributedStringForText:(NSString *)t {
    NRThemeSpec sp = NRThemeAt(self.themeIdx);
    UIFont *font = [UIFont systemFontOfSize:self.fontSize];
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    ps.lineSpacing = MAX(4.0, round(self.fontSize * 0.42));
    ps.lineBreakMode = NSLineBreakByCharWrapping;
    return [[NSAttributedString alloc] initWithString:t attributes:@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: NRHex(sp.fg),
        NSParagraphStyleAttributeName: ps
    }];
}

// 把一章正文按【插图 N】标记切成“文本块 + 插图块”
- (NSArray<NRBlock *> *)buildBlocksForChapterText:(NSString *)ct {
    NSMutableArray<NRBlock *> *blocks = [NSMutableArray array];
    if (ct.length == 0) return blocks;
    static NSRegularExpression *re = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        re = [NSRegularExpression regularExpressionWithPattern:@"【插图\\s*(\\d+)】" options:0 error:NULL];
    });
    NSUInteger cur = 0;
    NSArray<NSTextCheckingResult *> *ms = [re matchesInString:ct options:0 range:NSMakeRange(0, ct.length)];
    for (NSTextCheckingResult *m in ms) {
        NSRange mr = m.range;
        if (mr.location > cur) {
            [self addTextBlockTo:blocks text:[ct substringWithRange:NSMakeRange(cur, mr.location - cur)] start:cur];
        }
        NSString *num = [ct substringWithRange:[m rangeAtIndex:1]];
        NRBlock *b = [NRBlock new];
        b.isImage = YES;
        b.start = mr.location;
        b.imageName = [NSString stringWithFormat:@"i%@.jpg", num];
        [blocks addObject:b];
        cur = NSMaxRange(mr);
    }
    if (cur < ct.length) {
        [self addTextBlockTo:blocks text:[ct substringWithRange:NSMakeRange(cur, ct.length - cur)] start:cur];
    }
    return blocks;
}

- (void)addTextBlockTo:(NSMutableArray<NRBlock *> *)blocks text:(NSString *)t start:(NSUInteger)start {
    NSAttributedString *as = [self attributedStringForText:t];
    CTFramesetterRef fs = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)as);
    NRBlock *b = [NRBlock new];
    b.start = start;
    b.length = t.length;
    b.framesetter = (__bridge_transfer id)fs;
    [blocks addObject:b];
}

- (NSArray<NRPageItem *> *)computePagesFromBlocks:(NSArray<NRBlock *> *)blocks {
    NSMutableArray<NRPageItem *> *arr = [NSMutableArray array];
    if (blocks.count == 0) return arr;
    CGPathRef path = CGPathCreateWithRect([self ctPathRect], NULL);
    for (NSInteger bi = 0; bi < (NSInteger)blocks.count; bi++) {
        NRBlock *b = blocks[(NSUInteger)bi];
        if (b.isImage) {
            NRPageItem *it = [NRPageItem new];
            it.isImage = YES;
            it.blockIdx = bi;
            it.chapLoc = b.start;
            it.imageName = b.imageName;
            [arr addObject:it];
            continue;
        }
        CTFramesetterRef fs = (__bridge CTFramesetterRef)b.framesetter;
        CFIndex pos = 0;
        CFIndex len = (CFIndex)b.length;
        NSInteger guard = 0;
        while (pos < len && guard < 200000) {
            guard++;
            CTFrameRef f = CTFramesetterCreateFrame(fs, CFRangeMake(pos, 0), path, NULL);
            if (!f) break;
            CFRange vis = CTFrameGetVisibleStringRange(f);
            CFRelease(f);
            if (vis.length <= 0) break;
            NRPageItem *it = [NRPageItem new];
            it.blockIdx = bi;
            it.range = NSMakeRange((NSUInteger)pos, (NSUInteger)vis.length);
            it.chapLoc = b.start + (NSUInteger)pos;
            [arr addObject:it];
            pos += vis.length;
        }
    }
    CGPathRelease(path);
    return arr;
}

#pragma mark 阅读控制

- (void)locateAndShow {
    if (self.chapterRanges.count == 0) return;
    NSUInteger off = self.hasPendingOffset ? self.pendingOffset : 0;
    if (off >= self.text.length) off = 0;

    NSInteger ch = 0;
    for (NSInteger i = 0; i < (NSInteger)self.chapterRanges.count; i++) {
        NSRange r = self.chapterRanges[(NSUInteger)i].rangeValue;
        if (off >= r.location && off < NSMaxRange(r)) { ch = i; break; }
        if (off >= NSMaxRange(r)) ch = i;
    }
    NSRange cr = self.chapterRanges[(NSUInteger)ch].rangeValue;
    NSUInteger localOff = (off >= cr.location) ? (off - cr.location) : 0;
    [self openChapter:ch atLocalOffset:localOff];
}

- (void)openChapter:(NSInteger)ch atLocalOffset:(NSUInteger)localOff {
    if (self.chapterRanges.count == 0) return;
    if (ch < 0) ch = 0;
    if (ch >= (NSInteger)self.chapterRanges.count) ch = (NSInteger)self.chapterRanges.count - 1;

    self.chapter = ch;
    NSRange cr = self.chapterRanges[(NSUInteger)ch].rangeValue;
    self.chapterText = [self.text substringWithRange:cr];

    self.blocks = [self buildBlocksForChapterText:self.chapterText];
    self.pageItems = [self computePagesFromBlocks:self.blocks];

    NSInteger cnt = (NSInteger)self.pageItems.count;
    NSInteger pg = 0;
    if (cnt > 0) {
        for (NSInteger i = 0; i < cnt; i++) {
            NRPageItem *it = self.pageItems[(NSUInteger)i];
            if (localOff >= it.chapLoc) pg = i;
        }
        if (pg >= cnt) pg = cnt - 1;
    }
    self.page = pg;
    [self showPage];
}

- (NSUInteger)currentAbsOffset {
    if (self.chapterRanges.count == 0) return 0;
    NSRange cr = self.chapterRanges[(NSUInteger)self.chapter].rangeValue;
    NSUInteger loc = (self.page >= 0 && self.page < (NSInteger)self.pageItems.count)
                         ? self.pageItems[(NSUInteger)self.page].chapLoc : 0;
    return cr.location + loc;
}

- (void)showPage {
    NSInteger cnt = (NSInteger)self.pageItems.count;
    if (cnt > 0) {
        if (self.page < 0) self.page = 0;
        if (self.page >= cnt) self.page = cnt - 1;
    }
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) {
        // 熄屏 / 后台朗读翻页：不排版不重画（省电），只记进度；回到前台再补画当前页
        _bgDrawSkipped = YES;
        [self saveProgress];
        return;
    }
    if (cnt == 0) {
        [self.pageView setIllustration:nil];
        [self.pageView setCtFrame:NULL];
    } else {
        NRPageItem *it = self.pageItems[(NSUInteger)self.page];
        if (it.isImage) {
            UIImage *img = nil;
            NSString *ipath = [[NSBundle mainBundle] pathForResource:[it.imageName stringByDeletingPathExtension]
                                                              ofType:it.imageName.pathExtension
                                                         inDirectory:@"Illust"];
            if (ipath) img = [UIImage imageWithContentsOfFile:ipath];
            [self.pageView setIllustration:img];
            if (!img) [self.pageView setCtFrame:NULL];
        } else {
            NRBlock *b = (it.blockIdx >= 0 && it.blockIdx < (NSInteger)self.blocks.count)
                             ? self.blocks[(NSUInteger)it.blockIdx] : nil;
            CTFramesetterRef fs = b ? (__bridge CTFramesetterRef)b.framesetter : NULL;
            if (fs) {
                CGPathRef path = CGPathCreateWithRect([self ctPathRect], NULL);
                CTFrameRef f = CTFramesetterCreateFrame(fs, CFRangeMake((CFIndex)it.range.location, (CFIndex)it.range.length), path, NULL);
                CGPathRelease(path);
                [self.pageView setIllustration:nil];
                [self.pageView setCtFrame:f];
            } else {
                [self.pageView setIllustration:nil];
                [self.pageView setCtFrame:NULL];
            }
        }
    }

    NSRange cr = self.chapterRanges.count
                     ? self.chapterRanges[(NSUInteger)self.chapter].rangeValue : NSMakeRange(0, 0);
    NSUInteger chapLoc = (cnt > 0) ? self.pageItems[(NSUInteger)self.page].chapLoc : 0;
    NSUInteger abs = cr.location + chapLoc;

    NSString *title = (self.chapter < (NSInteger)self.chapterTitles.count)
                          ? self.chapterTitles[(NSUInteger)self.chapter] : @"";
    self.headerLabel.text = title;

    double pct = self.text.length ? (double)abs / (double)self.text.length * 100.0 : 0.0;
    NSString *foot = [NSString stringWithFormat:@"第 %ld/%ld 页  ·  %.1f%%",
                                                 (long)(self.page + 1), (long)(cnt ?: 1), pct];
    if (_locked) foot = [foot stringByAppendingString:@"  ·  🔒已锁定"];
    self.footerLabel.text = foot;
    self.progressLabel.text = [NSString stringWithFormat:@"%@  ·  %.1f%%", title, pct];

    // 本章进度条跟随当前页（拖动中不抢滑块的位置）
    if (cnt > 1) {
        self.pageSlider.enabled = YES;
        if (!self.pageSlider.isTracking) {
            self.pageSlider.value = (CGFloat)self.page / (CGFloat)(cnt - 1);
        }
    } else {
        self.pageSlider.enabled = NO;
        self.pageSlider.value = 0;
    }

    NRSaveProgressFor(self.bookPath, abs, self.text.length);
}

// 从后台回到前台：把熄屏期间跳过的那一页补画出来；朗读若被系统挂起卡在缓冲，重新拉起来
- (void)appDidBecomeActive {
    if (_bgDrawSkipped && _loaded) {
        _bgDrawSkipped = NO;
        [self showPage];
    }
    [self updateKeepAlive];
    if (_reading && !_readingPaused && _waiting && !_edgePlayer && _waitStartTime > 0
        && [NSDate timeIntervalSinceReferenceDate] - _waitStartTime > 15.0) {
        if (_edgeSynth) { [_edgeSynth cancel]; _edgeSynth = nil; }
        if (_prefetchSynth) { [_prefetchSynth cancel]; _prefetchSynth = nil; }
        [self speakCurrentPage];
    }
}

- (void)appDidEnterBackground {
    [self updateKeepAlive];
}

// 来电 / 闹钟等打断音频：自动暂停并挂到锁屏「已暂停」；打断结束后按系统建议自动继续
- (void)audioInterrupted:(NSNotification *)n {
    if (!_reading) return;
    NSInteger type = [n.userInfo[AVAudioSessionInterruptionTypeKey] integerValue];
    if (type == AVAudioSessionInterruptionTypeBegan) {
        if (!_readingPaused) [self pauseReading];
    } else {
        NSInteger opt = [n.userInfo[AVAudioSessionInterruptionOptionKey] integerValue];
        if ((opt & AVAudioSessionInterruptionOptionShouldResume) && _readingPaused) {
            [self resumeReading];
        }
    }
}

- (void)saveProgress {
    if (self.text.length == 0 || self.chapterRanges.count == 0) return;
    NSUInteger abs = [self currentAbsOffset];
    NRSaveProgressFor(self.bookPath, abs, self.text.length);
}

// 翻页滑动：先把旧页拍一张快照，换好新页后让快照滑出屏幕
- (void)flipTransition:(CGFloat)dx move:(void (^)(void))move {
    UIView *snap = [self.pageView snapshotViewAfterScreenUpdates:YES];
    if (snap) {
        snap.frame = self.pageView.frame;
        snap.userInteractionEnabled = NO;
        [self.view insertSubview:snap aboveSubview:self.pageView];
    }
    move();
    if (snap) {
        [UIView animateWithDuration:0.2 delay:0
                            options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
                             snap.frame = CGRectOffset(snap.frame, dx, 0);
                         }
                         completion:^(BOOL finished) {
                             [snap removeFromSuperview];
                         }];
    }
}

- (void)nextPage {
    if (_reading) [self stopReading];
    NSInteger cnt = (NSInteger)self.pageItems.count;
    if (self.page + 1 < cnt) {
        __weak typeof(self) ws = self;
        CGFloat w = self.view.bounds.size.width;
        [self flipTransition:-w move:^{
            ws.page++;
            [ws showPage];
        }];
    } else if (self.chapter + 1 < (NSInteger)self.chapterRanges.count) {
        [self openChapter:self.chapter + 1 atLocalOffset:0];
    }
}

- (void)prevPage {
    if (_reading) [self stopReading];
    if (self.page > 0) {
        __weak typeof(self) ws = self;
        CGFloat w = self.view.bounds.size.width;
        [self flipTransition:w move:^{
            ws.page--;
            [ws showPage];
        }];
    } else if (self.chapter > 0) {
        [self openChapter:self.chapter - 1 atLocalOffset:NSUIntegerMax];
    }
}

- (void)handleTap:(UITapGestureRecognizer *)g {
    if (!_loaded) return;
    if (_locked) { [self nextPage]; return; }   // 锁定后：点哪里都是下一页
    if (_menuVisible) { [self toggleMenu]; return; }
    CGPoint p = [g locationInView:self.view];
    CGFloat W = self.view.bounds.size.width;
    if (p.x < W * 0.3) [self prevPage];
    else if (p.x > W * 0.7) [self nextPage];
    else [self toggleMenu];
}

// 长按：锁定状态下解锁并弹出菜单；未锁定时也能呼出菜单
- (void)handleLongPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan || !_loaded) return;
    if (_locked) {
        [self setLocked:NO];
        if (!_menuVisible) [self toggleMenu];
    } else if (!_menuVisible) {
        [self toggleMenu];
    }
}

- (void)lockTapped {
    [self setLocked:!_locked];
    if (_locked && _menuVisible) [self toggleMenu];
}

- (void)setLocked:(BOOL)locked {
    _locked = locked;
    [self.lockBtn setTitle:(locked ? @"已锁定" : @"锁定") forState:UIControlStateNormal];
    if (_loaded) [self showPage];
}

// 拖动本章进度条：直接跳到对应页（无动画）
- (void)sliderChanged:(UISlider *)s {
    NSInteger cnt = (NSInteger)self.pageItems.count;
    if (cnt <= 1) return;
    if (_reading) [self stopReading];
    NSInteger pg = (NSInteger)lroundf(s.value * (CGFloat)(cnt - 1));
    if (pg < 0) pg = 0;
    if (pg > cnt - 1) pg = cnt - 1;
    if (pg == self.page) return;
    self.page = pg;
    [self showPage];
}

- (void)sliderTouchEnded:(UISlider *)s {
    NSInteger cnt = (NSInteger)self.pageItems.count;
    if (cnt > 1) s.value = (CGFloat)self.page / (CGFloat)(cnt - 1);
}

#pragma mark 跟手拖动翻页

- (void)handlePan:(UIPanGestureRecognizer *)g {
    if (!_loaded || _menuVisible || _panTurning) return;
    CGFloat W = self.view.bounds.size.width;
    CGPoint tr = [g translationInView:self.view];
    if (g.state == UIGestureRecognizerStateBegan) {
        _panActive = NO;
        _panBlocked = NO;
        CGPoint p0 = [g locationInView:self.view];
        if (p0.x < 28) { _panBlocked = YES; return; }   // 屏幕最左边留给系统「侧滑返回」
        if (_reading) [self stopReading];
        return;
    }
    if (_panBlocked) return;
    if (g.state == UIGestureRecognizerStateChanged) {
        if (!_panActive) {
            if (fabs(tr.x) < 8.0) return;
            if (fabs(tr.y) > fabs(tr.x)) { _panBlocked = YES; return; }   // 竖着划不算翻页
            _panActive = YES;
        }
        self.pageView.transform = CGAffineTransformMakeTranslation(tr.x, 0);
        return;
    }
    if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled || g.state == UIGestureRecognizerStateFailed) {
        if (!_panActive) return;
        _panActive = NO;
        CGFloat dx = tr.x;
        CGFloat vx = [g velocityInView:self.view].x;
        BOOL far = fabs(dx) > W * 0.22;
        BOOL fast = fabs(vx) > 650 && fabs(dx) > 20;
        BOOL turn = (far || fast) && g.state == UIGestureRecognizerStateEnded;
        if (!turn) {
            [UIView animateWithDuration:0.18 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
                self.pageView.transform = CGAffineTransformIdentity;
            } completion:nil];
            return;
        }
        BOOL next = _locked ? YES : (fabs(vx) > 250 ? (vx < 0) : (dx < 0));
        [self animatePanTurn:next];
    }
}

// 拖动松手后：当前页顺势滑出 → 新页归位
- (void)animatePanTurn:(BOOL)next {
    _panTurning = YES;
    CGFloat W = self.view.bounds.size.width;
    CGFloat off = next ? -W : W;
    __weak typeof(self) ws = self;
    [UIView animateWithDuration:0.16 delay:0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
                         ws.pageView.transform = CGAffineTransformMakeTranslation(off, 0);
                     } completion:^(BOOL finished) {
                         __strong typeof(ws) ss = ws;
                         if (!ss) return;
                         ss.pageView.transform = CGAffineTransformIdentity;
                         [ss turnPageQuietly:next];
                         ss->_panTurning = NO;
                     }];
}

// 直接换页（无过渡，供拖动翻页收尾）
- (void)turnPageQuietly:(BOOL)next {
    if (next) {
        NSInteger cnt = (NSInteger)self.pageItems.count;
        if (self.page + 1 < cnt) {
            self.page++;
            [self showPage];
        } else if (self.chapter + 1 < (NSInteger)self.chapterRanges.count) {
            [self openChapter:self.chapter + 1 atLocalOffset:0];
        }
    } else {
        if (self.page > 0) {
            self.page--;
            [self showPage];
        } else if (self.chapter > 0) {
            [self openChapter:self.chapter - 1 atLocalOffset:NSUIntegerMax];
        }
    }
}

- (void)toggleMenu {
    _menuVisible = !_menuVisible;
    BOOL show = _menuVisible;
    self.topBar.userInteractionEnabled = show;
    self.bottomBar.userInteractionEnabled = show;
    [UIView animateWithDuration:0.18 animations:^{
        self.topBar.alpha = show ? 1.0 : 0.0;
        self.bottomBar.alpha = show ? 1.0 : 0.0;
        self.headerLabel.alpha = show ? 0.0 : 1.0;
        self.footerLabel.alpha = show ? 0.0 : 1.0;
    }];
}

- (void)goBack {
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)openCatalog {
    if (!_loaded) return;
    ChaptersVC *c = [[ChaptersVC alloc] initWithStyle:UITableViewStylePlain];
    c.titles = self.chapterTitles;
    c.current = self.chapter;
    __weak typeof(self) ws = self;
    c.onSelect = ^(NSInteger idx) {
        if (idx != ws.chapter) {
            [ws stopReading];
            [ws openChapter:idx atLocalOffset:0];
        }
    };
    [self.navigationController pushViewController:c animated:YES];
}

#pragma mark 设置项

- (void)fontMinusTapped { [self changeFontBy:-2]; }
- (void)fontPlusTapped  { [self changeFontBy:+2]; }

- (void)changeFontBy:(NSInteger)delta {
    if (!_loaded || self.chapterRanges.count == 0) return;
    if (_reading) [self stopReading];
    NSInteger ns = self.fontSize + delta;
    if (ns < 12) ns = 12;
    if (ns > 34) ns = 34;
    if (ns == self.fontSize) return;

    NSUInteger abs = [self currentAbsOffset];
    self.fontSize = ns;
    [[NSUserDefaults standardUserDefaults] setInteger:ns forKey:kUDFontSize];
    NSRange cr = self.chapterRanges[(NSUInteger)self.chapter].rangeValue;
    NSUInteger off = (abs >= cr.location) ? (abs - cr.location) : 0;
    [self openChapter:self.chapter atLocalOffset:off];
}

- (void)themeTapped {
    if (!_loaded || self.chapterRanges.count == 0) return;
    if (_reading) [self stopReading];
    NSUInteger abs = [self currentAbsOffset];
    self.themeIdx = (self.themeIdx + 1) % 4;
    [[NSUserDefaults standardUserDefaults] setInteger:self.themeIdx forKey:kUDTheme];
    [self applyThemeColors];
    NSRange cr = self.chapterRanges[(NSUInteger)self.chapter].rangeValue;
    NSUInteger off = (abs >= cr.location) ? (abs - cr.location) : 0;
    [self openChapter:self.chapter atLocalOffset:off];
}

- (void)prevChapterTapped {
    if (!_loaded || self.chapterRanges.count == 0) return;
    if (_reading) [self stopReading];
    if (self.chapter > 0) [self openChapter:self.chapter - 1 atLocalOffset:0];
}

- (void)nextChapterTapped {
    if (!_loaded || self.chapterRanges.count == 0) return;
    if (_reading) [self stopReading];
    if (self.chapter + 1 < (NSInteger)self.chapterRanges.count) {
        [self openChapter:self.chapter + 1 atLocalOffset:0];
    }
}

#pragma mark 朗读（优先微软 Edge 神经音色；断网自动退回系统语音）

- (void)readTapped {
    if (!_loaded || self.chapterRanges.count == 0) return;
    if (_reading) { [self stopReading]; return; }
    _reading = YES;
    _readingPaused = NO;
    _waiting = NO;
    _edgeCooldownUntil = 0;
    _waitStartTime = 0;
    _readGen++;
    if (_prefetchSynth) { [_prefetchSynth cancel]; _prefetchSynth = nil; }
    _prefetchSynthItem = nil;
    _prefetchQueue = [NSMutableArray array];
    _audioCache = [NSMutableDictionary dictionary];
    _chapterPageTexts = [NSMutableDictionary dictionary];
    _prefetchKeyPrefix = nil;
    if ([[self selectedVoiceId] hasPrefix:kNREdgeVoicePrefix]) {
        _prefetchKeyPrefix = [NSString stringWithFormat:@"%@|%ld", [self selectedVoiceId],
                              (long)NREdgeRatePercent(NRSpeechRateMultiplier())];
    }
    _currentSpeakPage = -1;
    [self updateReadButton];
    if (_menuVisible) [self toggleMenu];
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback error:NULL];
    [[AVAudioSession sharedInstance] setActive:YES error:NULL];
    if (NRShowLockControls()) {
        [self startNowPlayingSession];
        [self refreshNowPlayingWithRate:0.0];
    }
    [self speakCurrentPage];
}

- (void)updateReadButton {
    NSString *title = @"朗读";
    if (_reading) title = _waiting ? @"缓冲" : @"停止";
    [self.readBtn setTitle:title forState:UIControlStateNormal];
}

// 当前选中的音色：没选过 → 默认在线「晓晓」
- (NSString *)selectedVoiceId {
    NSString *vid = [[NSUserDefaults standardUserDefaults] stringForKey:kUDVoiceId];
    if (vid.length == 0) return [kNREdgeVoicePrefix stringByAppendingString:kNREdgeDefaultVoice];
    return vid;
}

// 现在能不能走在线音色：开了仅 Wi-Fi 时看网络，另外失败后有 45 秒冷却期
- (BOOL)onlineVoiceReady {
    if (!NRCanUseOnlineVoice()) return NO;
    return [NSDate timeIntervalSinceReferenceDate] >= _edgeCooldownUntil;
}

// 读当前页：在线音色走 Edge，系统音色走 AVSpeechSynthesizer
- (void)speakCurrentPage {
    if (!_reading || _readingPaused) return;
    NSInteger cnt = (NSInteger)self.pageItems.count;
    if (cnt == 0) { [self stopReading]; return; }
    NSInteger guard = 0;
    while (guard++ < 200) {
        if (self.page < 0 || self.page >= cnt) { [self stopReading]; return; }
        NRPageItem *it = self.pageItems[(NSUInteger)self.page];
        NSString *t = nil;
        if (!it.isImage && it.chapLoc < self.chapterText.length) {
            NSUInteger len = MIN(it.range.length, self.chapterText.length - it.chapLoc);
            t = [self.chapterText substringWithRange:NSMakeRange(it.chapLoc, len)];
        }
        if (t.length == 0) {
            // 插图页 / 空页：直接翻到下一页继续
            if (![self advanceReadingPage]) { [self stopReading]; return; }
            cnt = (NSInteger)self.pageItems.count;
            continue;
        }

        if (_edgeSynth) { [_edgeSynth cancel]; _edgeSynth = nil; }
        if (_edgePlayer) { [_edgePlayer stop]; _edgePlayer.delegate = nil; _edgePlayer = nil; }
        _currentSpeakPage = self.page;

        NSString *vid = [self selectedVoiceId];
        if ([vid hasPrefix:kNREdgeVoicePrefix] && [self onlineVoiceReady]) {
            NSInteger ratePct = NREdgeRatePercent(NRSpeechRateMultiplier());
            NSString *cacheKey = [self prefetchKeyForChapter:self.chapter page:self.page];
            // 1) 这一页音频已经提前合成好 → 直接播，同时继续往后缓存
            NSData *cached = cacheKey ? _audioCache[cacheKey] : nil;
            if (cached.length > 0) {
                [_audioCache removeObjectForKey:cacheKey];
                if ([self playEdgeAudio:cached]) {
                    [self ensurePrefetchQueue];
                    return;
                }
            }
            NSString *shortName = [vid substringFromIndex:kNREdgeVoicePrefix.length];
            // 2) 这一页正在预取合成中 → 不重开连接，安静等它，好了马上播
            if (_prefetchSynth && !_prefetchSynth.finished && _prefetchSynthItem
                && cacheKey && [_prefetchSynthItem[@"key"] isEqualToString:cacheKey]) {
                _waiting = YES;
                _waitStartTime = [NSDate timeIntervalSinceReferenceDate];
                [self updateReadButton];
                [self updateKeepAlive];
                return;
            }
            // 3) 没有预取 → 现合成（按钮显示「缓冲」）
            _waiting = YES;
            _waitStartTime = [NSDate timeIntervalSinceReferenceDate];
            [self updateReadButton];
            [self updateKeepAlive];
            NSInteger gen = _readGen;
            NSInteger pg = self.page;
            __weak ReaderVC *ws = self;
            _edgeSynth = [NREdgeSynth synthesizeText:t voice:shortName ratePct:ratePct
                                          completion:^(NSData *audio, NSError *err) {
                __strong ReaderVC *ss = ws;
                if (!ss || !ss->_reading || gen != ss->_readGen || pg != ss->_currentSpeakPage) return;
                ss->_edgeSynth = nil;
                ss->_waiting = NO;
                [ss updateReadButton];
                if (audio.length > 0 && ss->_readingPaused) {
                    // 锁屏暂停期间合成完了：先存着，点「继续」立刻播
                    NSString *k = [ss prefetchKeyForChapter:ss.chapter page:pg];
                    if (k) {
                        if (!ss->_audioCache) ss->_audioCache = [NSMutableDictionary dictionary];
                        ss->_audioCache[k] = audio;
                    }
                    return;
                }
                if (audio.length > 0 && [ss playEdgeAudio:audio]) {
                    [ss ensurePrefetchQueue];
                    return;
                }
                // 连不上 / 合成失败 → 这一阵先用系统语音接着读（不中断），45 秒后自动再试在线音色
                ss->_edgeCooldownUntil = [NSDate timeIntervalSinceReferenceDate] + 45.0;
                [ss speakCurrentPage];
            }];
            // 同时开始在后台连续缓存后面几页：等这一页播完，后面早就备好了
            [self ensurePrefetchQueue];
            return;
        }

        // 系统离线语音
        AVSpeechUtterance *u = [AVSpeechUtterance speechUtteranceWithString:t];
        AVSpeechSynthesisVoice *v = [vid hasPrefix:kNREdgeVoicePrefix] ? nil : [AVSpeechSynthesisVoice voiceWithIdentifier:vid];
        if (!v) v = NRBestChineseVoice();
        if (v) u.voice = v;
        u.rate = (float)(AVSpeechUtteranceDefaultSpeechRate * NRSpeechRateMultiplier());
        if (_waiting) { _waiting = NO; [self updateReadButton]; }
        [_synth speakUtterance:u];
        if (NRShowLockControls()) [self refreshNowPlayingWithRate:1.0];
        return;
    }
    [self stopReading];
}

// 播放合成好的 mp3（AVAudioPlayer 直接播内存里的数据）
- (BOOL)playEdgeAudio:(NSData *)data {
    if (data.length == 0) return NO;
    [self stopKeepAlive];
    if (_edgePlayer) { [_edgePlayer stop]; _edgePlayer.delegate = nil; _edgePlayer = nil; }
    NSError *e = nil;
    AVAudioPlayer *p = [[AVAudioPlayer alloc] initWithData:data error:&e];
    if (!p || e) return NO;
    p.delegate = self;
    _edgePlayer = p;
    [p prepareToPlay];
    BOOL ok = [p play];
    if (ok) {
        _edgeCooldownUntil = 0;
        if (NRShowLockControls()) [self refreshNowPlayingWithRate:1.0];
    }
    return ok;
}

// 后台等合成时循环播静音：让音频会话保持「正在播放」，App 就不会被系统挂起
- (void)updateKeepAlive {
    BOOL bg = [UIApplication sharedApplication].applicationState != UIApplicationStateActive;
    BOOL need = _reading && !_readingPaused && _waiting && bg && _edgePlayer == nil;
    if (need) {
        if (!self.keepAlivePlayer) {
            NSError *e = nil;
            AVAudioPlayer *p = [[AVAudioPlayer alloc] initWithData:NRSilentWavData() error:&e];
            if (p && !e) {
                p.numberOfLoops = -1;
                p.volume = 0.0;
                [p prepareToPlay];
                self.keepAlivePlayer = p;
            }
        }
        if (self.keepAlivePlayer && !self.keepAlivePlayer.isPlaying) [self.keepAlivePlayer play];
    } else {
        [self stopKeepAlive];
    }
}

- (void)stopKeepAlive {
    if (self.keepAlivePlayer.isPlaying) [self.keepAlivePlayer stop];
}

// 正在等这一页的合成：缓存/预取一完成，立刻接手播放
- (void)tryPlayPrefetchIfWaiting {
    if (!_reading || _readingPaused || !_waiting || _edgePlayer) return;
    if (_currentSpeakPage != self.page) return;
    NSString *key = [self prefetchKeyForChapter:self.chapter page:self.page];
    NSData *d = key ? _audioCache[key] : nil;
    if (d.length == 0) return;
    [_audioCache removeObjectForKey:key];
    _waiting = NO;
    [self updateReadButton];
    if ([self playEdgeAudio:d]) {
        [self ensurePrefetchQueue];
    }
}

// 算某一章第一页的文字（纯计算，不改当前阅读状态）
- (NSString *)firstPageTextOfChapter:(NSInteger)ch {
    if (ch < 0 || ch >= (NSInteger)self.chapterRanges.count) return nil;
    NSRange cr = self.chapterRanges[(NSUInteger)ch].rangeValue;
    if (cr.length == 0) return nil;
    NSString *ct = [self.text substringWithRange:cr];
    NSArray<NRBlock *> *bl = [self buildBlocksForChapterText:ct];
    NSArray<NRPageItem *> *its = [self computePagesFromBlocks:bl];
    if (its.count == 0) return nil;
    NRPageItem *it0 = its[0];
    if (it0.isImage || it0.chapLoc >= ct.length) return nil;
    NSUInteger len = MIN(it0.range.length, ct.length - it0.chapLoc);
    if (len == 0) return nil;
    return [ct substringWithRange:NSMakeRange(it0.chapLoc, len)];
}

// 缓存 key：章-页-音色|语速
- (NSString *)prefetchKeyForChapter:(NSInteger)ch page:(NSInteger)pg {
    if (!_prefetchKeyPrefix) return nil;
    return [NSString stringWithFormat:@"%ld-%ld-%@", (long)ch, (long)pg, _prefetchKeyPrefix];
}

// 某一章每一页要读的文字（插图页为空串）；当前章直接用现成的分页，其它章按需算一次并缓存
- (NSArray<NSString *> *)readPageTextsForChapter:(NSInteger)ch {
    if (ch < 0 || ch >= (NSInteger)self.chapterRanges.count) return nil;
    if (ch == self.chapter) {
        NSMutableArray<NSString *> *arr = [NSMutableArray array];
        NSString *ct = self.chapterText ?: @"";
        for (NRPageItem *it in self.pageItems) {
            NSString *t = @"";
            if (!it.isImage && it.chapLoc < ct.length) {
                NSUInteger len = MIN(it.range.length, ct.length - it.chapLoc);
                if (len > 0) t = [ct substringWithRange:NSMakeRange(it.chapLoc, len)];
            }
            [arr addObject:t];
        }
        return arr;
    }
    if (!_chapterPageTexts) _chapterPageTexts = [NSMutableDictionary dictionary];
    NSArray<NSString *> *cached = _chapterPageTexts[@(ch)];
    if (cached) return cached;
    NSRange cr = self.chapterRanges[(NSUInteger)ch].rangeValue;
    if (cr.length == 0) return nil;
    NSString *ct = [self.text substringWithRange:cr];
    NSArray<NRBlock *> *bl = [self buildBlocksForChapterText:ct];
    NSArray<NRPageItem *> *its = [self computePagesFromBlocks:bl];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NRPageItem *it in its) {
        NSString *t = @"";
        if (!it.isImage && it.chapLoc < ct.length) {
            NSUInteger len = MIN(it.range.length, ct.length - it.chapLoc);
            if (len > 0) t = [ct substringWithRange:NSMakeRange(it.chapLoc, len)];
        }
        [out addObject:t];
    }
    if (out.count) _chapterPageTexts[@(ch)] = out;
    return out;
}

// 连续预取：把后面最多 6 页（可以跨到下一章）的语音一直排队合成好，听完一页立刻接上
- (void)ensurePrefetchQueue {
    if (!_reading || !_prefetchKeyPrefix) return;
    if (!NRVoicePrefetchEnabled() || NRLowPowerMode() || ![self onlineVoiceReady]) return;
    if (!_prefetchQueue) _prefetchQueue = [NSMutableArray array];
    if (!_audioCache) _audioCache = [NSMutableDictionary dictionary];

    // 清掉已经读过 / 太远 / 音色语速对不上的缓存
    for (NSString *k in [_audioCache.allKeys copy]) {
        NSArray<NSString *> *parts = [k componentsSeparatedByString:@"-"];
        if (parts.count < 2) { [_audioCache removeObjectForKey:k]; continue; }
        NSInteger c = [parts[0] integerValue], p = [parts[1] integerValue];
        if (c < self.chapter || (c == self.chapter && p < self.page) || c > self.chapter + 1
            || ![k hasSuffix:_prefetchKeyPrefix]) {
            [_audioCache removeObjectForKey:k];
        }
    }
    NSMutableArray *keep = [NSMutableArray array];
    for (NSDictionary *item in _prefetchQueue) {
        NSInteger c = [item[@"ch"] integerValue], p = [item[@"pg"] integerValue];
        if (c > self.chapter || (c == self.chapter && p > self.page)) [keep addObject:item];
    }
    _prefetchQueue = keep;

    const NSInteger kAhead = 6;
    NSInteger have = (NSInteger)_audioCache.count + (NSInteger)_prefetchQueue.count + (_prefetchSynthItem ? 1 : 0);
    NSInteger need = kAhead - have;
    if (need > 0) {
        NSMutableSet *queuedKeys = [NSMutableSet set];
        for (NSDictionary *item in _prefetchQueue) [queuedKeys addObject:item[@"key"]];
        if (_prefetchSynthItem[@"key"]) [queuedKeys addObject:_prefetchSynthItem[@"key"]];
        NSInteger maxCh = MIN((NSInteger)self.chapterRanges.count - 1, self.chapter + 1);
        NSInteger ch = self.chapter;
        NSInteger pg = self.page + 1;
        while (need > 0 && ch <= maxCh) {
            NSArray<NSString *> *texts = nil;
            @try {
                texts = [self readPageTextsForChapter:ch];
            } @catch (NSException *e) { texts = nil; }
            NSInteger n = (NSInteger)texts.count;
            if (ch != self.chapter) pg = 0;
            while (pg < n && need > 0) {
                NSString *t = texts[(NSUInteger)pg];
                NSString *key = [self prefetchKeyForChapter:ch page:pg];
                if (key && t.length > 0 && !_audioCache[key] && ![queuedKeys containsObject:key]) {
                    [_prefetchQueue addObject:@{@"ch": @(ch), @"pg": @(pg), @"text": t, @"key": key}];
                    [queuedKeys addObject:key];
                    need--;
                }
                pg++;
            }
            ch++;
            pg = 0;
        }
    }
    [self startNextPrefetchIfIdle];
}

// 预取队列空闲时，开始合成队首那一页
- (void)startNextPrefetchIfIdle {
    if (!_reading || !_prefetchKeyPrefix) return;
    if (!NRVoicePrefetchEnabled() || NRLowPowerMode() || ![self onlineVoiceReady]) return;
    if (_prefetchSynth || _prefetchQueue.count == 0) return;
    NSDictionary *item = _prefetchQueue[0];
    [_prefetchQueue removeObjectAtIndex:0];
    NSString *vid = [self selectedVoiceId];
    if (![vid hasPrefix:kNREdgeVoicePrefix]) return;
    NSString *shortName = [vid substringFromIndex:kNREdgeVoicePrefix.length];
    NSInteger ratePct = NREdgeRatePercent(NRSpeechRateMultiplier());
    NSInteger gen = _readGen;
    _prefetchSynthItem = item;
    __weak ReaderVC *ws = self;
    _prefetchSynth = [NREdgeSynth synthesizeText:item[@"text"] voice:shortName ratePct:ratePct completion:^(NSData *audio, NSError *err) {
        __strong ReaderVC *ss = ws;
        if (!ss || !ss->_reading || gen != ss->_readGen) return;
        ss->_prefetchSynth = nil;
        ss->_prefetchSynthItem = nil;
        NSString *key = item[@"key"];
        if (audio.length > 0) {
            if (!ss->_audioCache) ss->_audioCache = [NSMutableDictionary dictionary];
            ss->_audioCache[key] = audio;
            [ss tryPlayPrefetchIfWaiting];
            [ss ensurePrefetchQueue];          // 合成好一页，继续排队下一段
            return;
        }
        // 预取失败：如果现在正好在等这一页 → 按在线失败处理（先系统语音接着读，冷却后自动再试）
        if (ss->_waiting && !ss->_edgePlayer && ss->_currentSpeakPage == ss.page
            && [item[@"ch"] integerValue] == ss.chapter && [item[@"pg"] integerValue] == ss.page) {
            ss->_edgeCooldownUntil = [NSDate timeIntervalSinceReferenceDate] + 45.0;
            [ss speakCurrentPage];
            return;
        }
        // 只是预取失败：这轮先不追，等下一段开始时再补队列
        [ss->_prefetchQueue removeAllObjects];
    }];
}

// 打开「朗读语音」设置页：选音色、调语速
- (void)voiceTapped {
    if (_reading) [self stopReading];
    VoiceVC *vc = [[VoiceVC alloc] init];
    [self.navigationController pushViewController:vc animated:YES];
}

// 朗读模式下自动翻到下一页/下一章（返回 NO 表示已经是全书最后一页）
- (BOOL)advanceReadingPage {
    NSInteger cnt = (NSInteger)self.pageItems.count;
    if (self.page + 1 < cnt) {
        self.page++;
        [self showPage];
        return YES;
    }
    if (self.chapter + 1 < (NSInteger)self.chapterRanges.count) {
        [self openChapter:self.chapter + 1 atLocalOffset:0];
        return YES;
    }
    return NO;
}

- (void)stopReading {
    _reading = NO;
    _readingPaused = NO;
    _waiting = NO;
    _readGen++;
    if (_edgeSynth) { [_edgeSynth cancel]; _edgeSynth = nil; }
    if (_prefetchSynth) { [_prefetchSynth cancel]; _prefetchSynth = nil; }
    if (_edgePlayer) { [_edgePlayer stop]; _edgePlayer.delegate = nil; _edgePlayer = nil; }
    [self stopKeepAlive];
    _prefetchSynthItem = nil;
    _prefetchQueue = nil;
    _audioCache = nil;
    _chapterPageTexts = nil;
    _prefetchKeyPrefix = nil;
    _waitStartTime = 0;
    if (_synth.isSpeaking || _synth.isPaused) {
        [_synth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    }
    [self updateReadButton];
    [self teardownNowPlaying];
    // 读完/停止后立刻归还音频会话（不占着音频硬件，省电并让别的 App 声音恢复正常）
    [[AVAudioSession sharedInstance] setActive:NO
                                   withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                         error:NULL];
}

#pragma mark 锁屏 / 控制中心（像听歌一样：播放 · 暂停 · 上一章 · 下一章）

- (void)setupRemoteCommands {
    MPRemoteCommandCenter *cc = [MPRemoteCommandCenter sharedCommandCenter];
    self.npTargets = [NSMutableArray array];
    __weak ReaderVC *ws = self;
    void (^reg)(MPRemoteCommand *, SEL) = ^(MPRemoteCommand *cmd, SEL sel) {
        id tok = [cmd addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
            __strong ReaderVC *ss = ws;
            if (!ss) return MPRemoteCommandHandlerStatusCommandFailed;
            dispatch_async(dispatch_get_main_queue(), ^{
                #pragma clang diagnostic push
                #pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                [ss performSelector:sel];
                #pragma clang diagnostic pop
            });
            return MPRemoteCommandHandlerStatusSuccess;
        }];
        if (tok) [ws.npTargets addObject:tok];
    };
    reg(cc.playCommand, @selector(remotePlay));
    reg(cc.pauseCommand, @selector(remotePause));
    reg(cc.togglePlayPauseCommand, @selector(remoteToggle));
    reg(cc.nextTrackCommand, @selector(remoteNextChapter));
    reg(cc.previousTrackCommand, @selector(remotePrevChapter));
    [self enableRemoteCommands:NO];
}

- (void)enableRemoteCommands:(BOOL)on {
    MPRemoteCommandCenter *cc = [MPRemoteCommandCenter sharedCommandCenter];
    cc.playCommand.enabled = on;
    cc.pauseCommand.enabled = on;
    cc.togglePlayPauseCommand.enabled = on;
    cc.nextTrackCommand.enabled = on;
    cc.previousTrackCommand.enabled = on;
}

- (void)startNowPlayingSession {
    [self enableRemoteCommands:YES];
}

- (void)teardownNowPlaying {
    [self enableRemoteCommands:NO];
    MPNowPlayingInfoCenter *c = [MPNowPlayingInfoCenter defaultCenter];
    c.nowPlayingInfo = nil;
    c.playbackState = MPNowPlayingPlaybackStateStopped;
}

- (UIImage *)makeNowPlayingArtwork {
    NSString *ch = self.bookName.length ? [self.bookName substringToIndex:1] : @"读";
    UIColor *col = NRCoverColorForName(self.bookName);
    CGSize sz = CGSizeMake(512, 512);
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:sz];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *rc) {
        CGContextRef c = rc.CGContext;
        CGContextSetFillColorWithColor(c, col.CGColor);
        CGContextFillRect(c, CGRectMake(0, 0, 512, 512));
        NSDictionary *attrs = @{ NSFontAttributeName: [UIFont systemFontOfSize:280 weight:UIFontWeightSemibold],
                                 NSForegroundColorAttributeName: [UIColor whiteColor] };
        CGSize ts = [ch sizeWithAttributes:attrs];
        [ch drawAtPoint:CGPointMake((512 - ts.width) / 2.0, (512 - ts.height) / 2.0) withAttributes:attrs];
    }];
}

- (void)refreshNowPlayingWithRate:(double)rate {
    if (!NRShowLockControls()) return;
    NSString *chap = (self.chapter < (NSInteger)self.chapterTitles.count)
                         ? self.chapterTitles[(NSUInteger)self.chapter] : @"";
    if (chap.length == 0) chap = self.bookName ?: @"小说";
    NSString *book = self.bookName.length ? self.bookName : @"小说阅读器";
    if ([book isEqualToString:chap]) book = @"小说阅读器";

    NSString *vname = @"系统语音";
    NSString *vid = [self selectedVoiceId];
    if ([vid hasPrefix:kNREdgeVoicePrefix]) {
        NSString *sn = [vid substringFromIndex:kNREdgeVoicePrefix.length];
        for (NSDictionary *d in NREdgeVoiceList()) {
            if ([d[@"id"] isEqualToString:sn]) { vname = d[@"name"]; break; }
        }
    } else {
        AVSpeechSynthesisVoice *v = [AVSpeechSynthesisVoice voiceWithIdentifier:vid];
        if (v) vname = NRVoiceDisplayName(v);
    }

    if (!self.npArtwork) self.npArtwork = [self makeNowPlayingArtwork];
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[MPMediaItemPropertyTitle] = chap;
    info[MPMediaItemPropertyArtist] = book;
    info[MPMediaItemPropertyAlbumTitle] = vname;
    if (self.npArtwork) {
        UIImage *art = self.npArtwork;
        info[MPMediaItemPropertyArtwork] = [[MPMediaItemArtwork alloc] initWithBoundsSize:CGSizeMake(512, 512)
                                                                         requestHandler:^UIImage *(CGSize size) {
            return art;
        }];
    }
    if (_edgePlayer && _edgePlayer.duration > 0) {
        info[MPMediaItemPropertyPlaybackDuration] = @(_edgePlayer.duration);
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(_edgePlayer.currentTime);
    }
    info[MPNowPlayingInfoPropertyPlaybackRate] = @(rate);
    info[MPNowPlayingInfoPropertyMediaType] = @(MPNowPlayingInfoMediaTypeAudio);

    MPNowPlayingInfoCenter *c = [MPNowPlayingInfoCenter defaultCenter];
    c.nowPlayingInfo = info;
    c.playbackState = rate > 0 ? MPNowPlayingPlaybackStatePlaying : MPNowPlayingPlaybackStatePaused;
}

- (void)pauseReading {
    if (!_reading || _readingPaused) return;
    _readingPaused = YES;
    [self stopKeepAlive];
    if (_edgePlayer.isPlaying) [_edgePlayer pause];
    if (_synth.isSpeaking) [_synth pauseSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    if (NRShowLockControls()) [self refreshNowPlayingWithRate:0.0];
}

- (void)resumeReading {
    if (!_reading || !_readingPaused) return;
    _readingPaused = NO;
    // 被来电等打断后音频会话可能被系统停了，重新激活再继续
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback error:NULL];
    [[AVAudioSession sharedInstance] setActive:YES error:NULL];
    if (_edgePlayer) {
        [_edgePlayer play];
        if (NRShowLockControls()) [self refreshNowPlayingWithRate:1.0];
        return;
    }
    if (_synth.isPaused) {
        [_synth continueSpeaking];
        if (NRShowLockControls()) [self refreshNowPlayingWithRate:1.0];
        return;
    }
    [self speakCurrentPage];   // 暂停时还在缓冲/等合成：重新走一遍当前页
}

- (void)remotePlay {
    if (_reading && _readingPaused) { [self resumeReading]; return; }
    if (!_reading && _loaded && self.chapterRanges.count > 0) [self readTapped];
}

- (void)remotePause {
    if (_reading && !_readingPaused) [self pauseReading];
}

- (void)remoteToggle {
    if (_reading && !_readingPaused) [self pauseReading];
    else [self remotePlay];
}

- (void)remoteSkipChapter:(NSInteger)delta {
    if (!_loaded || self.chapterRanges.count == 0) return;
    NSInteger nch = self.chapter + delta;
    if (nch < 0 || nch >= (NSInteger)self.chapterRanges.count) return;
    BOOL cont = _reading;
    if (cont) [self stopReading];
    [self openChapter:nch atLocalOffset:(delta > 0 ? 0 : NSUIntegerMax)];
    if (cont) [self readTapped];
}

- (void)remoteNextChapter { [self remoteSkipChapter:1]; }
- (void)remotePrevChapter { [self remoteSkipChapter:-1]; }

#pragma mark AVSpeechSynthesizerDelegate（系统离线语音：一页读完 → 翻下一页接着读）

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didFinishSpeechUtterance:(AVSpeechUtterance *)utterance {
    if (!_reading) return;
    if ([self advanceReadingPage]) {
        [self speakCurrentPage];
    } else {
        [self stopReading];
    }
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didCancelSpeechUtterance:(AVSpeechUtterance *)utterance {
    // 用户点了停止或被系统打断；真实停止时 _reading 已是 NO
}

#pragma mark AVAudioPlayerDelegate（在线音色：一页读完 → 翻下一页接着读）

- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)player successfully:(BOOL)flag {
    if (player != _edgePlayer) return;
    _edgePlayer = nil;
    if (!_reading) return;
    if ([self advanceReadingPage]) {
        [self speakCurrentPage];
    } else {
        [self stopReading];
    }
}

- (void)audioPlayerDecodeErrorDidOccur:(AVAudioPlayer *)player error:(NSError *)error {
    if (player != _edgePlayer) return;
    _edgePlayer = nil;
    if (!_reading) return;
    _edgeCooldownUntil = [NSDate timeIntervalSinceReferenceDate] + 45.0;
    [self speakCurrentPage];
}

@end

#pragma mark - 导航控制器（让状态栏样式跟随阅读页）

@interface NRNavController : UINavigationController <UIGestureRecognizerDelegate>
@end

@implementation NRNavController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.interactivePopGestureRecognizer.delegate = self;   // 开启系统侧滑返回
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    return self.viewControllers.count > 1;
}
- (UIViewController *)childViewControllerForStatusBarStyle { return self.topViewController; }
- (UIViewController *)childViewControllerForStatusBarHidden { return self.topViewController; }
@end

#pragma mark - AppDelegate

@interface NRAppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation NRAppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    NRSeedPreloadedBooks();     // 首次启动：把 App 自带的书拷进书架
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    BookshelfVC *root = [[BookshelfVC alloc] init];
    NRNavController *nav = [[NRNavController alloc] initWithRootViewController:root];
    nav.navigationBar.tintColor = [UIColor colorWithRed:0.13 green:0.48 blue:0.33 alpha:1.0];
    self.window.rootViewController = nav;
    [self.window makeKeyAndVisible];
    return YES;
}

- (BOOL)application:(UIApplication *)app openURL:(NSURL *)url options:(NSDictionary<UIApplicationOpenURLOptionsKey, id> *)options {
    if (url.isFileURL) {
        NSString *dest = NRImportFileAtURL(url);
        if (dest) {
            [[NSNotificationCenter defaultCenter] postNotificationName:kNRBooksChanged object:nil];
        }
    }
    return YES;
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([NRAppDelegate class]));
    }
}
