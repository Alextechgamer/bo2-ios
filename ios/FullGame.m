#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <AVFAudio/AVFAudio.h>
#import <QuartzCore/QuartzCore.h>
#import "SteamInstaller.h"
#import "SteamSignInBridge.h"
#import "TouchOverlay.h"
#import "UNCServerBrowser.h"
#import "UNCDirectory.h"
#import "UNCSession.h"
#import "UNCHostForm.h"
#import "RunMemory.h"
#import <malloc/malloc.h>
#import "GameFileImport.h"
#import "GameFileSets.h"
#import "GameFileCheckView.h"
#import "LocalContent.h"
#import "BO2CustomMap.h"
#import "RunLogs.h"
#include <dlfcn.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <poll.h>
#include <ifaddrs.h>
#include <sys/stat.h>

static NSDictionary<NSString *,NSString *> *AllModes(void) {
    return @{@"sps":@"Campaign", @"mps":@"Multiplayer", @"zms":@"Zombies"};
}

// The modes this app was built with. A build made from fewer executables carries fewer of them.
static NSDictionary<NSString *,NSString *> *Modes(void) {
    static NSDictionary *built;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *found = [NSMutableDictionary new];
        [AllModes() enumerateKeysAndObjectsUsingBlock:^(NSString *mode, NSString *name, BOOL *stop) {
            NSURL *sections = [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:
                [NSString stringWithFormat:@"Modes/%@/pe_sections.bin", mode]];
            if ([sections checkResourceIsReachableAndReturnError:nil]) found[mode] = name;
        }];
        built = found;
    });
    return built;
}

static NSDictionary *ServerInfo(const void *bytes, size_t length, NSString *nonce) {
    if (length<4 || memcmp(bytes,"\xff\xff\xff\xff",4)) return nil;
    NSString *reply=[[NSString alloc] initWithBytes:(const char *)bytes+4 length:length-4 encoding:NSISOLatin1StringEncoding];
    NSArray *fields=[reply componentsSeparatedByString:@"\\"];
    if (![fields.firstObject hasPrefix:@"infoResponse"]) return nil;
    NSMutableDictionary *info=[NSMutableDictionary new];
    for (NSUInteger j=1; j+1<fields.count; j+=2) info[fields[j]]=fields[j+1];
    return [info[@"challenge"] isEqual:nonce] ? info : nil;
}

static NSDictionary *WiredServerInfo(uint16_t port, NSString *nonce) {
    int listener=socket(AF_INET,SOCK_STREAM,0);
    if (listener<0) return nil;
    int one=1;
    setsockopt(listener,SOL_SOCKET,SO_REUSEADDR,&one,sizeof(one));
    struct sockaddr_in local={.sin_len=sizeof(local),.sin_family=AF_INET,
                              .sin_port=htons(19469),.sin_addr={htonl(INADDR_LOOPBACK)}};
    struct pollfd pfd={.fd=listener,.events=POLLIN};
    int client=-1;
    if (!bind(listener,(struct sockaddr *)&local,sizeof(local)) && !listen(listener,1) && poll(&pfd,1,10000)>0)
        client=accept(listener,NULL,NULL);
    close(listener);
    if (client<0) return nil;
    struct timeval timeout={.tv_sec=3};
    setsockopt(client,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));
    setsockopt(client,SOL_SOCKET,SO_NOSIGPIPE,&one,sizeof(one));
    NSData *request=[[NSString stringWithFormat:@"%u %@\n",(unsigned)port,nonce] dataUsingEncoding:NSASCIIStringEncoding];
    NSMutableData *reply=[NSMutableData new];
    if (send(client,request.bytes,request.length,0)==(ssize_t)request.length) {
        char buffer[2048];
        while (reply.length<8192) {
            ssize_t n=recv(client,buffer,sizeof(buffer),0);
            if (n<=0) break;
            [reply appendBytes:buffer length:n];
        }
    }
    close(client);
    return ServerInfo(reply.bytes,reply.length,nonce);
}

// Launch arguments such as "-BO2ConnectDelay 80" override the default waits.
static NSTimeInterval Delay(NSString *key, NSTimeInterval fallback) {
    double value=[NSUserDefaults.standardUserDefaults doubleForKey:key];
    return value>=5 && value<=600 ? value : fallback;
}

static NSTimeInterval UNCConnectDelay(void) { return Delay(@"BO2ConnectDelay",10); }

static BOOL PrepareGuestFrontend(void *handle) {
    bool (*prepare)(const uint8_t*,size_t,const uint8_t*,size_t)=dlsym(handle,"bo2_unc_frontend_prepare");
    NSURL *ui=[NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"UNC/ui"];
    NSData *main=[NSData dataWithContentsOfURL:[ui URLByAppendingPathComponent:@"mainmenu.luac"]];
    NSData *directory=[NSData dataWithContentsOfURL:[ui URLByAppendingPathComponent:@"directory.luac"]];
    return prepare && prepare(main.bytes,main.length,directory.bytes,directory.length);
}

static uint32_t ClientState(void *handle, BOOL mp) {
    uint8_t **arena=dlsym(handle,"bo2_g_base");
    const uint8_t *base=arena ? *arena : NULL;
    if (!base) return UINT32_MAX;
    uint32_t value; memcpy(&value,base+(mp?0x10e9d88:0x10e7e18),sizeof(value));
    return value;
}

// The multiplayer lobby this game hosts: bit 0 it is the host, bit 1 the party exists, bit 2 the party is awake (it
// sleeps during a match). Guest words g_lobbyData+0x9584, +0x958c and +0x9590.
static uint32_t HostedParty(void *handle,BOOL zombies) {
    uint8_t **arena=dlsym(handle,"bo2_g_base");
    const uint8_t *base=arena ? *arena : NULL;
    if (!base) return 0;
    uint32_t host,member,active;
    // Multiplayer words at 0x11d2a44/4c/50; the same three party words in the Zombies executable are 0x11d0ad4/dc/e0.
    const uint32_t at=zombies?0x11d0ad4:0x11d2a44;
    memcpy(&host,base+at,4); memcpy(&member,base+at+8,4); memcpy(&active,base+at+12,4);
    return (host?1:0)|(member?2:0)|(active?4:0);
}

// The frontend can still be loading when the first connect is queued. Repeat
// it only while the client connection state has not moved at all.
static void QueueConnect(void *handle, void (*queue)(const char *), NSString *command, BOOL mp, unsigned retries) {
    uint32_t before=ClientState(handle,mp);
    queue(command.UTF8String);
    if (!retries || before==UINT32_MAX) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,15*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        if (ClientState(handle,mp)!=before) return;
        NSLog(@"Private connect left the client state at %u, retrying",before);
        QueueConnect(handle,queue,command,mp,retries-1);
    });
}

static void ConfigureRuntime(NSString *mode) {
    // The render worker sleeps after each pump, in addition to drawable wait and encoding.
    if (UIScreen.mainScreen.maximumFramesPerSecond > 60) setenv("BO2_PUMP_US", "1000", 1);
    // Keep the upstream play_steam.sh execution settings. The desktop launcher
    // also enables named input pipes; UIKit sends events directly to the queue.
    NSDictionary *settings = @{
        @"BO2_WINDOW":@"1", @"BO2_WINDOW_HOLD":@"0", @"BO2_STALL_ABORT":@"0",
        @"BO2_MAX_IMPORTS":@"0", @"BO2_TR_CACHE":@"0", @"BO2_MUTE":@"0", @"BO2_XAUDIO":@"1",
        @"BO2_DEPTH_BIAS":@"1", @"BO2_DEPTH_DSV":@"1", @"BO2_SV_INLINE":@"1",
        @"BO2_NO_FORCE_MAP":@"1", @"BO2_MSGB":@"150", @"BO2_VB_RESIDENT":@"1",
        @"BO2_VPX_NATIVE":@"1", @"BO2_VPX_REPLACE":@"1", @"BO2_W32_FAST":@"1",
        @"BO2_PREEMPT_W":@"20000", @"BO2_CS_COOP":@"1", @"BO2_RR_FAIR":@"1",
        @"BO2_REAL_MUTEX":@"1", @"BO2_HOST_THREADS":@"jq,snd,snddec,srv,backend", @"BO2_HW_ATOMICS":@"2"
    };
    for (NSString *key in settings) setenv(key.UTF8String, [settings[key] UTF8String], 1);
    // BO2_DIAG turns the runtime's per-frame and periodic diagnostic lines and its stack watch back on. It is off in
    // normal play. Set the environment variable, or the BO2_DIAG user default (launch argument -BO2_DIAG YES).
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (!getenv("BO2_DIAG") && [defaults boolForKey:@"BO2_DIAG"]) setenv("BO2_DIAG", "1", 1);
    // Performance Mode: the game's display mode becomes 0.85 of 1280x720 (1088x612), which the Metal drawable follows.
    // 0.85 is close to the floor: the engine drops display modes under 800x600, so 960x540 stops it in R_Init.
    // MP chooses its backbuffer before the user can select a lobby. Scale
    // independently of Performance Mode so the selected FPS remains available.
    BOOL lighterMP = [mode isEqualToString:@"mps"] && ![defaults boolForKey:@"BO2MPFullResolution"];
    if ((lighterMP || [defaults boolForKey:@"BO2PerformanceMode"]) && !getenv("BO2_RES_SCALE"))
        setenv("BO2_RES_SCALE", "0.85", 1);
    fprintf(stderr,"[render-scale] requested=%s\n",getenv("BO2_RES_SCALE") ?: "1.0");
    if ([mode isEqualToString:@"sps"]) {
        setenv("BO2_MIP_CIBLES", "0", 1);
    } else {
        setenv("BO2_SHADER_CREE", "1", 1);
        setenv("BO2_FFOTD_TU", [mode isEqualToString:@"zms"] ? "13" : "17", 1);
    }
}

// Keep assets in their source folder, with writable players beside links.
// The files come from the chosen set of game files (Documents/GameFiles/<name>, the bundle, or the old hidden
// Steam folder; BO2ChooseGameSet). The game always runs from Application Support/BO2: the real players/ (saves, stats,
// config) shared by every set, plus links to the few names the engine reads from the set (BO2GameEntryAllowed).
// nil mode: any mode, never asks. Missing files: domain BO2Files, code 1. More than one usable set and none chosen:
// domain BO2Files, code 2 (the Game Files screen lets the player choose).
// Once a game has started, the folder is pinned: one game per process, and its root was fixed when the mode loaded.
static NSURL *gPinnedGameDirectory;
static NSURL *GameDirectoryForMode(NSString *mode, NSError **error) {
    if (gPinnedGameDirectory) return gPinnedGameDirectory;
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *support = [files URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask
                           appropriateForURL:nil create:YES error:error];
    if (!support) return nil;
    BO2FilesChoice *choice = BO2ChooseAppGameFiles(mode);
    if (!choice.folder) {
        if (error) *error = [NSError errorWithDomain:@"BO2Files" code:choice.needsPick ? 2 : 1
                                            userInfo:@{NSLocalizedDescriptionKey:choice.problem ?: @"The game files are missing or incomplete."}];
        return nil;
    }
    BO2MoveImportedPlayersIn(BO2GameSetPlaces.app);
    NSURL *root = [support URLByAppendingPathComponent:@"BO2" isDirectory:YES];
    if (!BO2BuildGameFolder(root, choice.folder, error)) return nil;
    static NSString *logged;
    if (![logged isEqualToString:choice.setIdentifier]) {
        logged = [choice.setIdentifier copy];
        fprintf(stderr, "[files] game files: %s (%s)\n", choice.setIdentifier.UTF8String, choice.folder.path.UTF8String);
    }
    return root;
}
static NSURL *GameDirectory(NSError **error) { return GameDirectoryForMode(nil, error); }

static UIColor *MenuOrange(void) {
    return [UIColor colorWithRed:1 green:0.50 blue:0.12 alpha:1];
}

static UIFont *MenuFont(CGFloat size) {
    return [UIFont fontWithName:@"AvenirNextCondensed-Heavy" size:size]
        ?: [UIFont boldSystemFontOfSize:size];
}

static UIButton *Card(NSString *title, NSString *subtitle, NSString *artwork) {
    UIButtonConfiguration *look = UIButtonConfiguration.plainButtonConfiguration;
    look.attributedTitle = [[NSAttributedString alloc] initWithString:title.uppercaseString
        attributes:@{NSFontAttributeName:MenuFont(23)}];
    NSURL *file = [NSBundle.mainBundle URLForResource:artwork withExtension:@"png" subdirectory:@"Artwork"];
    UIImage *image = file ? [UIImage imageWithContentsOfFile:file.path] : nil;
    if (image) look.image = [UIImage imageWithCGImage:image.CGImage
        scale:CGImageGetWidth(image.CGImage)/30.0 orientation:UIImageOrientationUp];
    look.imagePadding = 12;
    look.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    look.contentInsets = NSDirectionalEdgeInsetsMake(2, 12, 2, 12);
    UIButton *button = [UIButton buttonWithConfiguration:look primaryAction:nil];
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    button.accessibilityLabel = title;
    button.accessibilityHint = subtitle;
    button.configurationUpdateHandler = ^(UIButton *sender) {
        UIButtonConfiguration *config = sender.configuration;
        BOOL active = sender.selected || sender.highlighted || sender.focused;
        config.baseForegroundColor = UIColor.whiteColor;
        config.background.backgroundColor = active ? [MenuOrange() colorWithAlphaComponent:0.25]
                                                   : [UIColor colorWithWhite:0.03 alpha:0.52];
        config.background.cornerRadius = 0;
        config.background.strokeWidth = active ? 2 : 0;
        config.background.strokeColor = MenuOrange();
        sender.configuration = config;
    };
    return button;
}

static UIButtonConfiguration *ChipLook(NSString *title, NSString *symbol, UIColor *tint) {
    UIButtonConfiguration *look = UIButtonConfiguration.filledButtonConfiguration;
    look.title = title;
    look.image = symbol ? [UIImage systemImageNamed:symbol] : nil;
    look.imagePadding = 8;
    look.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold];
    look.baseBackgroundColor = [UIColor colorWithWhite:0.13 alpha:1];
    look.baseForegroundColor = tint ?: [UIColor colorWithWhite:1 alpha:0.9];
    look.background.cornerRadius = 12;
    look.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        return result;
    };
    return look;
}
static NSString *PerformanceTitle(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"BO2PerformanceMode"] ? @"Performance mode: On" : @"Performance mode: Off";
}
static UIButton *Chip(NSString *title, NSString *symbol) {
    return [UIButton buttonWithConfiguration:ChipLook(title, symbol, nil) primaryAction:nil];
}

// The game writes its diagnostics to stderr, which is discarded when the app is
// opened from the Home Screen. Keep the current and previous run in Caches so a
// crash can be read afterwards. A marker file tells the next launch about it.
static NSURL *RunFile(NSString *name) {
    // RunLogs.h keeps each session in Documents/Logs and links Caches/last-run.log to the live one.
    if ([name isEqual:@"last-run.log"] && BO2RL_LivePath()) return [NSURL fileURLWithFileSystemRepresentation:BO2RL_LivePath() isDirectory:NO relativeToURL:nil];
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [caches URLByAppendingPathComponent:name];
}
static BOOL PreviousRunFailed(void) {
    return [RunFile(@"run-active") checkResourceIsReachableAndReturnError:nil];
}
static _Atomic(BOOL) gRunning;
// Leaving the app is how a session normally ends, so the marker only stays
// while the game is in the foreground.
static void MarkRun(BOOL active) {
    if (active) [NSFileManager.defaultManager createFileAtPath:RunFile(@"run-active").path contents:nil attributes:nil];
    else [NSFileManager.defaultManager removeItemAtURL:RunFile(@"run-active") error:nil];
}
static void BeginRunLog(NSString *mode) {
    NSFileManager *files = NSFileManager.defaultManager;
    gRunning = YES;
    MarkRun(YES);
    if (BO2RL_ModeStart(mode)) {
        // BO2RL_Launch already redirected stderr to this session's file and flushes it every second.
        static dispatch_source_t memory;
        memory = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_timer(memory, DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC, NSEC_PER_SEC);
        dispatch_source_set_event_handler(memory, ^{ if (gRunning) BO2ReportMemory(); });
        dispatch_resume(memory);
        return;
    }
    // Redirect only when the output would be discarded. A console, pipe or
    // file set up by a test harness keeps receiving it.
    struct stat out, null;
    if (fstat(STDERR_FILENO, &out) || stat("/dev/null", &null) || !S_ISCHR(out.st_mode) || out.st_rdev != null.st_rdev) return;
    NSURL *log = RunFile(@"last-run.log"), *previous = RunFile(@"previous-run.log");
    [files removeItemAtURL:previous error:nil];
    [files moveItemAtURL:log toURL:previous error:nil];
    if (!freopen(log.fileSystemRepresentation, "w", stderr)) return;
    // The game logs a great deal while loading. Buffer it and flush once a second,
    // so the file costs one write a second and a crash loses at most that second.
    setvbuf(stderr, NULL, _IOFBF, 1 << 16);
    static dispatch_source_t flusher;
    flusher = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(flusher, DISPATCH_TIME_NOW, NSEC_PER_SEC, NSEC_PER_SEC / 4);
    dispatch_source_set_event_handler(flusher, ^{
        static unsigned ticks;
        if(ticks++%10==0 && gRunning)BO2ReportMemory();
        fflush(stderr);
    });
    dispatch_resume(flusher);
}
// Heat and Low Power Mode both slow the phone down. Record them with the frame
// rates so a slow session can be told apart from a slow build.
static void LogDeviceState(void) {
    NSProcessInfo *info = NSProcessInfo.processInfo;
    fprintf(stderr, "[device] thermal=%ld lowPower=%d recording=%d performance=%d diag=%d\n", (long)info.thermalState,
            info.lowPowerModeEnabled, UIScreen.mainScreen.isCaptured,
            [NSUserDefaults.standardUserDefaults boolForKey:@"BO2PerformanceMode"], getenv("BO2_DIAG") != NULL);
}
static void EndRunLog(void) {
    fflush(stderr);
    gRunning = NO;
    MarkRun(NO);
}

static int64_t NowMs(void) { return (int64_t)(CACurrentMediaTime()*1000.0); }
// The run log's size, and its text from a mark on: the game prints the reason it dropped a session there, and nowhere the
// launcher can read otherwise. The caller bounds the read to the current match.
static unsigned long long RunLogSize(void) {
    NSDictionary *attributes=[NSFileManager.defaultManager attributesOfItemAtPath:RunFile(@"last-run.log").path error:nil];
    return attributes?attributes.fileSize:0;
}
static NSString *RunLogSince(unsigned long long mark) {
    NSURL *log=RunFile(@"last-run.log");
    NSFileHandle *file=[NSFileHandle fileHandleForReadingFromURL:log error:nil];
    if(!file)return nil;
    if(![file seekToOffset:mark error:nil]){[file closeAndReturnError:nil];return nil;}
    NSData *data=[file readDataUpToLength:131072 error:nil];
    [file closeAndReturnError:nil];
    return data.length?[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding]:nil;
}

// IMPORT-2: the Mods screen. A full screen of buttons (touch and controller) instead of an alert: it lists the imported custom
// Zombies maps with Play and Remove, and it can carry text an alert cannot (where maps can be downloaded). The launcher gives
// it the choices; every action is reported through onAction AFTER the screen is dismissed.
static NSString *const kMapDownloadURL = @"https://github.com/Liam-McCormack-Github/bo2-release-builds";
static NSString *const kMapDownloadText = @"github.com/Liam-McCormack-Github/bo2-release-builds";

@interface BO2ModsController : UIViewController
@property(nonatomic,strong) NSURL *base;
@property(nonatomic) BOOL multiplayer, zombies;
@property(nonatomic) BOOL scriptMods;
@property(nonatomic,copy) void (^onAction)(NSString *action, BO2CustomMap *map);
- (NSArray<UIButton *> *)screenButtons;
- (void)highlightButton:(UIButton *)button;
- (void)sampleY:(float)y confirm:(BOOL)confirm back:(BOOL)back;
- (void)reload;
- (void)confirmRemove:(BO2CustomMap *)map;
- (void)confirmRemoving:(NSString *)title item:(NSString *)item perform:(BOOL (^)(NSError **))remove;
- (void)showModError:(NSError *)failure;
@end

@implementation BO2ModsController {
    UIScrollView *_scroll;
    UIStackView *_list;
    NSTimer *_padTimer;
    NSInteger _padDirection;
    BOOL _padConfirm, _padBack, _padArmed;
    NSMutableArray<UIButton *> *_buttons;
}
- (UIButton *)buttonTitle:(NSString *)title symbol:(NSString *)symbol tint:(UIColor *)tint action:(void (^)(void))action {
    UIButton *button = [UIButton buttonWithConfiguration:ChipLook(title, symbol, tint) primaryAction:nil];
    button.configurationUpdateHandler = ^(UIButton *sender) {
        UIButtonConfiguration *config = sender.configuration;
        BOOL active = sender.selected || sender.highlighted;
        config.background.backgroundColor = active ? [MenuOrange() colorWithAlphaComponent:0.30] : [UIColor colorWithWhite:0.13 alpha:1];
        config.background.strokeWidth = active ? 2 : 0;
        config.background.strokeColor = MenuOrange();
        sender.configuration = config;
    };
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [button addTarget:self action:@selector(touchedButton:) forControlEvents:UIControlEventTouchDown];
    [button addAction:[UIAction actionWithHandler:^(UIAction *a) { action(); }] forControlEvents:UIControlEventTouchUpInside];
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [_buttons addObject:button];
    return button;
}
- (void)touchedButton:(UIButton *)button { [self highlightButton:button]; }
- (UILabel *)labelText:(NSString *)text font:(UIFont *)font alpha:(CGFloat)alpha {
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = font;
    label.textColor = [UIColor colorWithWhite:1 alpha:alpha];
    label.numberOfLines = 0;
    return label;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.04 green:0.045 blue:0.055 alpha:1];
    _scroll = [UIScrollView new];
    _scroll.translatesAutoresizingMaskIntoConstraints = NO;
    _scroll.alwaysBounceVertical = YES;
    [self.view addSubview:_scroll];
    _list = [UIStackView new];
    _list.axis = UILayoutConstraintAxisVertical;
    _list.spacing = 10;
    _list.translatesAutoresizingMaskIntoConstraints = NO;
    [_scroll addSubview:_list];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [_scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [_list.leadingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.leadingAnchor constant:20],
        [_list.trailingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.trailingAnchor constant:-20],
        [_list.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor constant:12],
        [_list.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor constant:-16],
        [_list.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor constant:-40]]];
    [self reload];
}
- (void)reload {
    for (UIView *v in _list.arrangedSubviews.copy) { [_list removeArrangedSubview:v]; [v removeFromSuperview]; }
    _buttons = [NSMutableArray array];
    __weak typeof(self) weak = self;
    NSAttributedString *wordmark = [[NSAttributedString alloc] initWithString:@"MODS" attributes:@{
        NSKernAttributeName:@1, NSForegroundColorAttributeName:UIColor.whiteColor, NSFontAttributeName:MenuFont(30)}];
    UILabel *heading = [UILabel new];
    heading.attributedText = wordmark;
    [_list addArrangedSubview:heading];
    if (_zombies) {
        [_list addArrangedSubview:[self labelText:@"CUSTOM ZOMBIES MAPS" font:[UIFont systemFontOfSize:12 weight:UIFontWeightSemibold] alpha:0.6]];
        NSArray<BO2CustomMap *> *maps = [BO2CustomMap installedMapsWithBase:_base];
        if (!maps.count) [_list addArrangedSubview:[self labelText:@"No maps imported yet." font:[UIFont systemFontOfSize:15] alpha:0.8]];
        for (BO2CustomMap *map in maps) {
            NSString *size = [NSByteCountFormatter stringFromByteCount:(long long)map.size countStyle:NSByteCountFormatterCountStyleFile];
            NSString *caption = [NSString stringWithFormat:@"%@  ·  %@  ·  %@%@", map.title, map.name, size, map.removable ? @"" : @"  ·  in the game files"];
            UILabel *label = [self labelText:caption font:[UIFont systemFontOfSize:14] alpha:0.85];
            label.accessibilityIdentifier = [@"mods-map-" stringByAppendingString:map.name];
            [_list addArrangedSubview:label];
            UIButton *play = [self buttonTitle:[NSString stringWithFormat:@"Play %@ Zombies", map.title] symbol:@"play.fill" tint:nil action:^{
                [weak finish:@"play" map:map];
            }];
            play.accessibilityIdentifier = [@"mods-play-" stringByAppendingString:map.name];
            UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[play]];
            row.spacing = 8;
            row.distribution = UIStackViewDistributionFill;
            if (map.removable) {
                UIButton *remove = [self buttonTitle:@"Remove" symbol:@"trash" tint:[UIColor colorWithRed:1 green:0.45 blue:0.4 alpha:1] action:^{
                    [weak confirmRemove:map];
                }];
                remove.accessibilityIdentifier = [@"mods-remove-" stringByAppendingString:map.name];
                [remove setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
                [row addArrangedSubview:remove];
            }
            [_list addArrangedSubview:row];
        }
        UIButton *importButton = [self buttonTitle:@"Import a map folder…" symbol:@"folder.badge.plus" tint:nil action:^{ [weak finish:@"import-folder" map:nil]; }];
        importButton.accessibilityIdentifier = @"mods-import-folder";
        [_list addArrangedSubview:importButton];
        UIButton *zipButton = [self buttonTitle:@"Import a map ZIP…" symbol:@"doc.zipper" tint:nil action:^{ [weak finish:@"import-zip" map:nil]; }];
        zipButton.accessibilityIdentifier = @"mods-import-zip";
        [_list addArrangedSubview:zipButton];
    }
    if (_scriptMods) {
        [_list addArrangedSubview:[self labelText:@"ZOMBIES SCRIPT MODS" font:[UIFont systemFontOfSize:12 weight:UIFontWeightSemibold] alpha:0.6]];
        for (BO2ScriptMod *mod in BO2ScriptMod.installedMods) {
            NSString *identifier = [@"mods-script-toggle-" stringByAppendingString:mod.name];
            UIButton *toggle = [self buttonTitle:[NSString stringWithFormat:@"%@ · %@", mod.name, mod.enabled ? @"On" : @"Off"]
                symbol:mod.enabled ? @"checkmark.circle.fill" : @"circle" tint:nil action:^{
                NSError *failure = nil;
                if (![mod setEnabled:!mod.enabled error:&failure]) { [weak showModError:failure]; return; }
                [weak reload];
                for (UIButton *row in weak.screenButtons)
                    if ([row.accessibilityIdentifier isEqual:identifier]) { [weak highlightButton:row]; break; }
            }];
            toggle.accessibilityIdentifier = identifier;
            UIButton *remove = [self buttonTitle:@"Remove" symbol:@"trash" tint:[UIColor systemRedColor] action:^{
                [weak confirmRemoving:mod.name item:@"script mod" perform:^BOOL(NSError **failure) { return [mod removeWithError:failure]; }];
            }];
            remove.accessibilityIdentifier = [@"mods-script-remove-" stringByAppendingString:mod.name];
            [remove setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[toggle, remove]];
            row.spacing = 8;
            [_list addArrangedSubview:row];
            if (mod.lastRun.length) [_list addArrangedSubview:[self labelText:[@"Last run · " stringByAppendingString:mod.lastRun]
                font:[UIFont systemFontOfSize:13] alpha:0.75]];
        }
        UIButton *file = [self buttonTitle:@"Import Script Mod (.gsc or ZIP)" symbol:@"doc.badge.plus" tint:nil action:^{ [weak finish:@"script-mod-file" map:nil]; }];
        file.accessibilityIdentifier = @"mods-script-file";
        [_list addArrangedSubview:file];
        UIButton *folder = [self buttonTitle:@"Import Script Mod Folder" symbol:@"folder.badge.plus" tint:nil action:^{ [weak finish:@"script-mod-folder" map:nil]; }];
        folder.accessibilityIdentifier = @"mods-script-folder";
        [_list addArrangedSubview:folder];
        [_list addArrangedSubview:[self labelText:@"Import your own mods for local Zombies. Script mods are not included." font:[UIFont systemFontOfSize:13] alpha:0.75]];
    }
    if (_multiplayer) {
        UIButton *mp = [self buttonTitle:@"Play Custom Multiplayer Folder" symbol:@"folder" tint:nil action:^{ [weak finish:@"multiplayer-folder" map:nil]; }];
        mp.accessibilityIdentifier = @"mods-multiplayer-folder";
        [_list addArrangedSubview:mp];
    }
    if (_zombies) {
        UIButton *perk = [self buttonTitle:@"Play Zombies With Perk Limit Removed" symbol:@"doc" tint:nil action:^{ [weak finish:@"zombies-perk" map:nil]; }];
        perk.accessibilityIdentifier = @"mods-zombies-perk";
        [_list addArrangedSubview:perk];
        // Not included, only linked: the address is selectable text and a link.
        UITextView *note = [UITextView new];
        NSString *text = [NSString stringWithFormat:@"Maps are not included in this app. Maps in this format can be downloaded from %@", kMapDownloadText];
        NSMutableAttributedString *styled = [[NSMutableAttributedString alloc] initWithString:text attributes:@{
            NSFontAttributeName:[UIFont systemFontOfSize:13], NSForegroundColorAttributeName:[UIColor colorWithWhite:1 alpha:0.75]}];
        [styled addAttribute:NSLinkAttributeName value:[NSURL URLWithString:kMapDownloadURL] range:[text rangeOfString:kMapDownloadText]];
        note.attributedText = styled;
        note.linkTextAttributes = @{NSForegroundColorAttributeName:MenuOrange()};
        note.editable = NO;
        note.selectable = YES;
        note.scrollEnabled = NO;
        note.backgroundColor = UIColor.clearColor;
        note.textContainerInset = UIEdgeInsetsZero;
        note.accessibilityIdentifier = @"mods-download-note";
        [_list addArrangedSubview:note];
        UIButton *open = [self buttonTitle:@"Open the download page" symbol:@"safari" tint:nil action:^{
            [UIApplication.sharedApplication openURL:[NSURL URLWithString:kMapDownloadURL] options:@{} completionHandler:nil];
        }];
        open.accessibilityIdentifier = @"mods-open-download";
        [_list addArrangedSubview:open];
    }
    UIButton *close = [self buttonTitle:@"Close" symbol:@"xmark" tint:nil action:^{ [weak dismissViewControllerAnimated:YES completion:nil]; }];
    close.accessibilityIdentifier = @"mods-close";
    [_list addArrangedSubview:close];
    _padArmed = NO;
    if (_buttons.firstObject) [self highlightButton:_buttons.firstObject];
}
- (void)finish:(NSString *)action map:(BO2CustomMap *)map {
    void (^report)(NSString *, BO2CustomMap *) = self.onAction;
    [self dismissViewControllerAnimated:YES completion:^{ if (report) report(action, map); }];
}
- (void)confirmRemove:(BO2CustomMap *)map {
    [self confirmRemoving:map.title item:@"map" perform:^BOOL(NSError **failure) { return [map removeWithError:failure]; }];
}
- (void)showModError:(NSError *)failure {
    UIAlertController *problem = [UIAlertController alertControllerWithTitle:@"Could not update the mod"
        message:failure.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
    [problem addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:problem animated:YES completion:nil];
}
- (void)confirmRemoving:(NSString *)title item:(NSString *)item perform:(BOOL (^)(NSError **))remove {
    if (self.presentedViewController) return;
    UIAlertController *ask = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Remove %@?", title]
        message:[NSString stringWithFormat:@"This deletes the app’s imported copy of this %@.", item]
        preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weak = self;
    [ask addAction:[UIAlertAction actionWithTitle:@"Remove" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        NSError *failure = nil;
        BOOL removed = remove(&failure);
        fprintf(stderr, "[mods] remove %s: %s\n", title.UTF8String, removed ? "done" : failure.localizedDescription.UTF8String);
        [weak reload];
        if (!removed) [weak showModError:failure];
    }]];
    [ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ask animated:YES completion:nil];
}
- (NSArray<UIButton *> *)screenButtons { return [_buttons copy]; }
- (void)highlightButton:(UIButton *)button {
    for (UIButton *b in _buttons) b.selected = b == button;
    if (button.window) [_scroll scrollRectToVisible:[button convertRect:button.bounds toView:_scroll] animated:NO];
}
// The same stick/D-pad rule as the launcher: a press moves one row, A presses the highlighted button, B closes.
- (void)sampleY:(float)y confirm:(BOOL)confirm back:(BOOL)back {
    NSInteger direction = y > 0.55f ? -1 : y < -0.55f ? 1 : 0;
    if (!_padArmed) {
        _padArmed = direction == 0 && !confirm && !back;
        _padDirection = 0; _padConfirm = NO; _padBack = NO;
        return;
    }
    if (!direction && fabsf(y) > 0.30f) direction = _padDirection;
    NSArray<UIButton *> *rows = _buttons;
    if (!rows.count) return;
    NSInteger index = 0;
    for (UIButton *row in rows) if (row.selected) { index = [rows indexOfObject:row]; break; }
    if (direction && direction != _padDirection) index = MAX(0, MIN((NSInteger)rows.count - 1, index + direction));
    UIButton *row = rows[index];
    if (!row.selected) [self highlightButton:row];
    BOOL activate = confirm && !_padConfirm, closeNow = back && !_padBack;
    _padDirection = direction; _padConfirm = confirm; _padBack = back;
    if (closeNow) [self dismissViewControllerAnimated:YES completion:nil];
    else if (activate) [row sendActionsForControlEvents:UIControlEventTouchUpInside];
}
- (void)pollPad {
    if (!self.view.window || self.presentedViewController || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) { _padArmed = NO; return; }
    GCController *pad = GCController.current ?: GCController.controllers.firstObject;
    if (!pad) return;
    GCExtendedGamepad *extended = pad.extendedGamepad;
    GCMicroGamepad *micro = pad.microGamepad;
    float y = extended ? extended.dpad.yAxis.value : micro.dpad.yAxis.value;
    if (extended && fabsf(y) < 0.30f) y = extended.leftThumbstick.yAxis.value;
    [self sampleY:y confirm:extended ? extended.buttonA.pressed : micro.buttonA.pressed back:extended ? extended.buttonB.pressed : micro.buttonX.pressed];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!_padTimer) {
        __weak typeof(self) weak = self;
        _padTimer = [NSTimer scheduledTimerWithTimeInterval:1.0/60 repeats:YES block:^(NSTimer *timer) { [weak pollPad]; }];
    }
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_padTimer invalidate];
    _padTimer = nil;
}
@end

@interface ModePicker : UIViewController <UIDocumentPickerDelegate>
@end
@implementation ModePicker {
    UIStackView *_menu;
    UIImageView *_launcherPoster;
    UIStackView *_modeRows;
    NSTimer *_launcherPadTimer;
    GCController *_launcherPad;
    NSInteger _padDirection;
    BOOL _padConfirm, _padArmed;
    UILabel *_status;
    UIView *_mapImportOverlay;
    NSTimer *_mapImportTimer;
    SteamInstaller *_installer;
    UIButton *_steamAccount;
    UIButton *_gameFilesChip;          // top right, left of the Steam chip: opens the Game Files menu
    NSString *_filesMode;              // FILES-099: the mode waiting for game files (nil: none)
    void (^_filesRetry)(void);         // what to do once the files are there (start that mode again)
    NSTimeInterval _downloadAskedAt;   // the player chose Download in the App while signed out; the sign-in finishes it
    BO2SteamLaunch *_steamLaunch;
    BOOL _onlineRequested;
    BO2LocalContent *_customContent;
    BO2LocalContent *_runningLocalContent;
#if TARGET_OS_SIMULATOR
    BO2ScriptMod *_selfTestMod;
#endif
    id<BO2LocalZombiesMap> _pendingZombiesMap;
    BOOL _started;
    BOOL _checking;
    NSString *_server;
    uint16_t _port;
    BOOL _wired;
    NSString *_uncServerID;
    NSString *_uncPlayerName;
    NSString *_uncPin;   // a private server's PIN: memory only, for the join in progress; never stored or logged
    BOOL _uncLobby;   // the chosen row is a lobby: the notice says so (the route decides the join path)
    BO2UNCSession *_uncSession;

    NSString *_hostMap,*_hostMode;
    NSString *_hostTicket,*_hostName,*_hostPIN;
    NSUInteger _hostPlayers;
    int64_t _hostDeadline;
    BOOL _hostStarting;
    BOOL _hostPlaying;
    BOOL _closeForSteam;               // STEAM was chosen in the game: it is closing, the next opening connects first
    id _hostObserver;
    BO2UNCMatchPublisher *_publisher;
    BOOL _gameEnded;
    // A game that keeps running between UNC servers (see the join methods below).
    void *_game;                      // the running Multiplayer runtime
    NSURL *_gameFiles;                // the game files that run uses (installed-map checks)
    BO2UNCDirectoryRequest *_menuRequest;
    BOOL _findPopular;
    NSUInteger _findGeneration;
    NSArray<NSDictionary *> *_menuRows;
    BOOL _guestMenu;
    BOOL _uncZombies;
    BOOL _uncRun;                     // the run was started for UNC: the Servers control and in-process joins exist
    BOOL _uncBusy;                    // a join, search or leave is in progress: its notice and Cancel are up
    NSUInteger _joinGeneration;       // raised by every new join, cancel and the end of the game; older steps do nothing
    NSString *_uncDirectoryMode;
    NSString *_uncServerName;         // the chosen server's name, for notices
    NSString *_joinPin;               // the PIN of the join in flight, kept only to become the stay's PIN; memory only
    BOOL _inLobby;                    // the last join was a lobby that was accepted
    uint32_t _lastState;
    NSInteger _lastRoute;
    NSTimer *_monitor;
    UIButton *_serversChip;
    BO2UNCJoinWatch *_joinWatch;
    BO2UNCLeaveWatch *_leaveWatch;
    BO2UNCMatchWatch *_matchWatch;
    uint32_t _leaveSeq,_dropSeq;      // the transport's session-end counter: before the leave, and last read
    NSUInteger _automaticRejoins;
    int64_t _frontendReadyAt;
    BOOL _deliberateLeave;            // the launcher ended the session itself (a leave or a cancel)
    NSMutableSet<NSNumber *> *_leaveCallers;   // caller addresses of the game's own `disconnect` (learned, see UNCFlow.h)
    // Find Match
    NSArray<NSDictionary *> *_quickRows;
    NSUInteger _quickTried;
    NSString *_quickModeName;
    BOOL _quickActive;
    // Staying with a server after its match: the server, its name, and its PIN (memory only, for this stay)
    NSString *_stayID,*_stayName,*_stayPin;
    BO2UNCRejoinPlan *_rejoinPlan;
    BOOL _rejoinLobbyOnly;
    BO2UNCDirectoryRequest *_listRequest;
    BOOL _stayNotice,_rejoining;
    unsigned long long _logMark;
    unsigned long long _joinLogStart;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    BO2ImportFolder(nil); // Make the Files-app folder visible on first launch.
    [BO2CustomMap removeStaleRoots];   // IMPORT-2: game roots a finished run left in tmp
    self.view.backgroundColor = [UIColor colorWithRed:0.04 green:0.045 blue:0.055 alpha:1];
    NSURL *poster = [NSBundle.mainBundle URLForResource:@"Launcher" withExtension:@"jpg" subdirectory:@"Artwork"];
    UIImageView *background = [[UIImageView alloc] initWithFrame:self.view.bounds];
    _launcherPoster = background;
    background.image = poster ? [UIImage imageWithContentsOfFile:poster.path] : nil;
    background.contentMode = UIViewContentModeScaleAspectFill;
    background.clipsToBounds = YES;
    background.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:background];

    UILabel *title = [UILabel new];
    NSMutableAttributedString *wordmark = [[NSMutableAttributedString alloc] initWithString:@"BLACK OPS II"
        attributes:@{NSKernAttributeName:@1, NSForegroundColorAttributeName:UIColor.whiteColor,
                     NSFontAttributeName:MenuFont(42)}];
    [wordmark addAttribute:NSForegroundColorAttributeName value:MenuOrange() range:[wordmark.string rangeOfString:@"II"]];
    title.attributedText = wordmark;
    UIStackView *modes = [UIStackView new];
    _modeRows = modes;
    modes.axis = UILayoutConstraintAxisVertical;
    modes.distribution = UIStackViewDistributionFillEqually;
    modes.spacing = 4;
    NSDictionary *detail = @{@"sps":@[@"Story missions", @"Campaign"],
                             @"mps":@[@"Steam, local or UNC servers", @"Multiplayer"],
                             @"zms":@[@"Steam, solo or UNC servers", @"Zombies"]};
    for (NSString *mode in @[@"sps",@"mps",@"zms"]) {
        if (!Modes()[mode]) continue;
        UIButton *card = Card(Modes()[mode], detail[mode][0], detail[mode][1]);
        card.accessibilityIdentifier = mode;
        card.selected = [mode isEqualToString:@"mps"];
        [card addTarget:self action:@selector(highlightMode:) forControlEvents:UIControlEventTouchDown];
        [card addTarget:self action:@selector(choose:) forControlEvents:UIControlEventTouchUpInside];
        [modes addArrangedSubview:card];
    }

    _status = [UILabel new];
    _status.textColor = [UIColor colorWithWhite:1 alpha:0.75];
    _status.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _status.textAlignment = NSTextAlignmentLeft;
    _status.numberOfLines = 5;   // long import errors were cut off at two lines on the phone

    _menu = [[UIStackView alloc] initWithArrangedSubviews:@[title, modes, _status]];
    if (Modes()[@"mps"] || Modes()[@"zms"]) {
        UIButton *mods = Chip(@"Mods", @"puzzlepiece.extension");
        mods.accessibilityIdentifier = @"launcher-mods";
        [mods addTarget:self action:@selector(showMods) forControlEvents:UIControlEventTouchUpInside];
        [mods addTarget:self action:@selector(highlightMode:) forControlEvents:UIControlEventTouchDown];
        UIButton *performance = Chip(PerformanceTitle(), @"speedometer");
        performance.accessibilityIdentifier = @"launcher-performance";
        [performance addTarget:self action:@selector(togglePerformance:) forControlEvents:UIControlEventTouchUpInside];
        [performance addTarget:self action:@selector(highlightMode:) forControlEvents:UIControlEventTouchDown];
        // One row for both chips: a fifth row falls off the bottom of a landscape phone screen.
        UIStackView *chips = [[UIStackView alloc] initWithArrangedSubviews:@[mods, performance]];
        chips.axis = UILayoutConstraintAxisHorizontal;
        chips.distribution = UIStackViewDistributionFillEqually;
        chips.spacing = 8;
        performance.titleLabel.adjustsFontSizeToFitWidth = YES;
        performance.titleLabel.minimumScaleFactor = 0.6;
        [modes addArrangedSubview:chips];
    }
    _menu.axis = UILayoutConstraintAxisVertical;
    _menu.spacing = 12;
    _menu.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_menu];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_menu.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [modes.widthAnchor constraintEqualToAnchor:safe.widthAnchor multiplier:0.44],
        [_menu.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
        [modes.heightAnchor constraintEqualToConstant:50 * modes.arrangedSubviews.count - 2],
        [title.heightAnchor constraintEqualToConstant:54],
        [_status.heightAnchor constraintEqualToConstant:32]
    ]];
    // Steam sign-in and Game Files sit top right: the launcher's rows have no room for more chips on a landscape phone.
    _steamAccount = Chip(@"Sign in to Steam", @"person.crop.circle");
    _steamAccount.accessibilityIdentifier = @"launcher-steam";
    [_steamAccount addTarget:self action:@selector(steamAccount) forControlEvents:UIControlEventTouchUpInside];
    [_steamAccount addTarget:self action:@selector(highlightMode:) forControlEvents:UIControlEventTouchDown];
    _steamAccount.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_steamAccount];
    [NSLayoutConstraint activateConstraints:@[
        [_steamAccount.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [_steamAccount.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12],
        [_steamAccount.heightAnchor constraintEqualToConstant:36]
    ]];
    // The Game Files menu opens any time from this chip, not only when a mode was chosen without files.
    _gameFilesChip = Chip(@"Game Files", @"folder");
    _gameFilesChip.accessibilityIdentifier = @"launcher-gamefiles";
    [_gameFilesChip addTarget:self action:@selector(gameFilesChip) forControlEvents:UIControlEventTouchUpInside];
    [_gameFilesChip addTarget:self action:@selector(highlightMode:) forControlEvents:UIControlEventTouchDown];
    _gameFilesChip.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_gameFilesChip];
    [NSLayoutConstraint activateConstraints:@[
        [_gameFilesChip.trailingAnchor constraintEqualToAnchor:_steamAccount.leadingAnchor constant:-8],
        [_gameFilesChip.centerYAnchor constraintEqualToAnchor:_steamAccount.centerYAnchor],
        [_gameFilesChip.heightAnchor constraintEqualToConstant:36]
    ]];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateSteamAccount:)
        name:@"BO2SteamSignInDidChange" object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(steamLibraryPlay:)
        name:@"BO2SteamLibraryPlay" object:nil];
    [self updateSteamAccount:nil];
    if (PreviousRunFailed()) _status.text = @"The last session ended unexpectedly. Its log was kept for review.";
}
- (void)togglePerformance:(UIButton *)button {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    const BOOL on = ![defaults boolForKey:@"BO2PerformanceMode"];
    [defaults setBool:on forKey:@"BO2PerformanceMode"];
    UIButtonConfiguration *look = button.configuration;
    look.title = PerformanceTitle();
    button.configuration = look;
    _status.text = on ? @"Performance mode on: lower resolution (multiplayer and zombies) and a 40 fps limit. The resolution applies from the next game start."
                      : @"Performance mode off.";
}
// Every launcher button in order. The Mods and Performance chips share one row, so that row is a stack, not a button.
- (NSArray<UIButton *> *)launcherButtons {
    NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
    for (UIView *row in _modeRows.arrangedSubviews) {
        if ([row isKindOfClass:UIButton.class]) [buttons addObject:(UIButton *)row];
        else if ([row isKindOfClass:UIStackView.class])
            for (UIView *chip in ((UIStackView *)row).arrangedSubviews)
                if ([chip isKindOfClass:UIButton.class]) [buttons addObject:(UIButton *)chip];
    }
    // The Game Files and Steam chips (top right) come last.
    if (_gameFilesChip) [buttons addObject:_gameFilesChip];
    if (_steamAccount) [buttons addObject:_steamAccount];
    return buttons;
}
- (void)highlightMode:(UIButton *)button {
    for (UIButton *row in [self launcherButtons]) row.selected = row == button;
}
- (void)sampleLauncherY:(float)y confirm:(BOOL)confirm {
    NSInteger direction = y > 0.55f ? -1 : y < -0.55f ? 1 : 0;
    if (!_padArmed) {
        _padArmed = direction == 0 && !confirm;
        _padDirection = 0;
        _padConfirm = NO;
        return;
    }
    // Keep a held stick latched through small movements near the threshold.
    if (!direction && fabsf(y) > 0.30f) direction = _padDirection;
    NSArray<UIButton *> *rows = [self launcherButtons];
    if (!rows.count) return;
    NSInteger index = 0;
    for (UIButton *row in rows) {
        if (row.selected) { index = [rows indexOfObject:row]; break; }
    }
    if (direction && direction != _padDirection)
        index = MAX(0, MIN((NSInteger)rows.count - 1, index + direction));
    UIButton *row = rows[index];
    if (!row.selected) [self highlightMode:row];
    BOOL activate = confirm && !_padConfirm;
    _padDirection = direction;
    _padConfirm = confirm;
    if (activate) [row sendActionsForControlEvents:UIControlEventTouchUpInside];
}
- (void)pollLauncherPad {
    if (_started || _checking || _installer || self.presentedViewController || !_menu.window ||
        _menu.hidden || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        _padArmed = NO;
        return;
    }
    GCController *pad = GCController.current ?: GCController.controllers.firstObject;
    if (pad != _launcherPad) {
        _launcherPad = pad;
        _padArmed = NO;
    }
    if (!pad) return;
    GCExtendedGamepad *extended = pad.extendedGamepad;
    GCMicroGamepad *micro = pad.microGamepad;
    float y = extended ? extended.dpad.yAxis.value : micro.dpad.yAxis.value;
    if (extended && fabsf(y) < 0.30f) y = extended.leftThumbstick.yAxis.value;
    [self sampleLauncherY:y confirm:extended ? extended.buttonA.pressed : micro.buttonA.pressed];
}
- (void)didUpdateFocusInContext:(UIFocusUpdateContext *)context withAnimationCoordinator:(UIFocusAnimationCoordinator *)coordinator {
    [super didUpdateFocusInContext:context withAnimationCoordinator:coordinator];
    UIView *next = context.nextFocusedView;
    if ([next isKindOfClass:UIButton.class] && [[self launcherButtons] containsObject:(UIButton *)next])
        [self highlightMode:(UIButton *)next];
}
- (void)shareFPSLog:(UIButton *)sender {
    NSURL *file = RunFile(@"BO2-FPS.txt");
    NSURL *raw = RunFile(@"last-run.log");
    if (![raw checkResourceIsReachableAndReturnError:nil]) {
        _status.text = @"Start a game first to record frame rates.";
        return;
    }
    sender.enabled = NO;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        FILE *input = fopen(raw.fileSystemRepresentation, "r");
        NSMutableString *report = [NSMutableString string];
        char *line = NULL;
        size_t capacity = 0;
        BOOL zombies = NO;
        unsigned long long lastReady = 0;
        while (input && getline(&line, &capacity, input) >= 0) {
            double secs, ticks, target;
            unsigned submitted, fresh, displayed, displayedFresh, dropped;
            int hz, power, thermal, friction;
            char build[32], mode[8];
            unsigned long long frame;
            double interval, wait, encode, total;
            int userLimit, modeLimit, picked, calls, rx, ry, ox, oy, lt;
            if (sscanf(line, "[fps-session] build=%31[0-9.] mode=%7[a-z]", build, mode) == 2) {
                zombies = strcmp(mode, "zms") == 0;
                lastReady = 0;
                [report appendFormat:@"build=%s mode=%s\n", build, mode];
            } else if (sscanf(line, "[frame-ready] %llu %lf", &frame, &interval) == 2) {
                lastReady = frame;
                [report appendFormat:@"ready=%llu intervalMs=%.3f\n", frame, interval];
            } else if (sscanf(line, "[pace] %llu %d %d %d %d %lf", &frame, &userLimit, &modeLimit, &picked, &calls, &wait) == 6)
                [report appendFormat:@"engineFrame=%llu comMaxFPS=%d modeLimit=%d pickedFPS=%d waitCalls=%d limiterWaitMs=%.3f lastReady=%llu\n",
                    frame, userLimit, modeLimit, picked, calls, wait, lastReady];
            else if (sscanf(line, "[assist-range] %llu %d %lf %lf", &frame, &friction, &wait, &interval) == 4)
                [report appendFormat:@"assistTimeMs=%llu targetSource=%@ forwardUnits=%.1f angularOffsetRatio=%.5f lastReady=%llu\n",
                    frame, friction ? @"native" : @"crosshair", wait, interval, lastReady];
            else if (sscanf(line, "[stick] %llu %d %d %d %d %d %d", &frame, &rx, &ry, &ox, &oy, &friction, &lt) == 7)
                [report appendFormat:@"stickTimeMs=%llu rawX=%d rawY=%d assistedX=%d assistedY=%d active=%d leftTrigger=%d lastReady=%llu\n",
                    frame, rx, ry, ox, oy, friction, lt, lastReady];
            else if (sscanf(line, "[pad-friction] active=%d", &friction) == 1)
                [report appendFormat:@"controllerAssistActive=%d\n", friction];
            else if (strncmp(line, "[frame-prep] ", 13) == 0) {
                double span, draw, record, lock, publish, device;
                unsigned long long drawCalls, recordCalls;
                if (sscanf(line, "[frame-prep] %llu %lf %lf %lf %lf %lf %lf %llu %llu",
                           &frame, &span, &draw, &record, &lock, &publish, &device, &drawCalls, &recordCalls) == 9)
                    [report appendFormat:@"prepFrame=%llu drawSpanMs=%.3f drawPrepareMs=%.3f drawRecordMs=%.3f drawMutexWaitMs=%.3f publishMutexWaitMs=%.3f deviceMutexWaitMs=%.3f drawCalls=%llu recordCalls=%llu\n",
                        frame, span, draw, record, lock, publish, device, drawCalls, recordCalls];
            }
            else if (sscanf(line, "[render-pump] %llu %lf %lf %lf", &frame, &wait, &total, &encode) == 4)
                [report appendFormat:@"renderFrame=%llu mainQueueWaitMs=%.3f workerBlockedMs=%.3f metalEncodeMs=%.3f\n",
                    frame, wait, total, encode];
            else if (sscanf(line, "[frame-submit] %llu %lf %lf %lf", &frame, &wait, &encode, &total) == 4)
                [report appendFormat:@"submit=%llu pickupWaitMs=%.3f pickupToCommitMs=%.3f readyToCommitMs=%.3f\n",
                    frame, wait, encode, total];
            else if (sscanf(line, "[fps-link] max=%d callbacks=%lf target=%lf lowPower=%d thermal=%d",
                            &hz, &ticks, &target, &power, &thermal) == 5)
                [report appendFormat:@"screenMax=%d callbacksHz=%.1f targetHz=%.1f lowPower=%d thermal=%d\n",
                    hz, ticks, target, power, thermal];
            else if (sscanf(line, "[PRESENT] hote=%*f unix=%*f fen=%lfs soumis=%u soumis_neufs=%u affiches=%u affiches_neufs=%u non_affiches=%u",
                            &secs, &submitted, &fresh, &displayed, &displayedFresh, &dropped) == 6 && secs > 0)
                [report appendFormat:@"window=%.3fs submittedFPS=%.1f freshSubmittedFPS=%.1f displayedFPS=%.1f freshDisplayedFPS=%.1f dropped=%u\n",
                    secs, submitted/secs, fresh/secs, displayed/secs, displayedFresh/secs, dropped];
            else if (zombies) {
                // Export only known engine events and bounded asset identifiers.
                const char *events[] = {"Adding fastfile '", "Loading fastfile '", "Loading sounds for '", "Loaded sounds for '"};
                const char *labels[] = {"queued", "loading", "sound-start", "sound-finished"};
                const char prefix[] = "[OutputDebugString] ";
                const char *msg = strncmp(line, prefix, sizeof(prefix)-1) == 0 ? line + sizeof(prefix)-1 : line;
                for (unsigned i=0; i<4; ++i) {
                    size_t len = strlen(events[i]);
                    if (strncmp(msg, events[i], len)) continue;
                    const char *name = msg + len;
                    size_t n = strspn(name, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-");
                    if (n && n <= 96 && name[n] == '\'')
                        [report appendFormat:@"zmStage=%s zone=%.*s lastReady=%llu\n", labels[i], (int)n, name, lastReady];
                    break;
                }
                if (strstr(msg, "server script runtime error") || strstr(msg, "Terminal script error"))
                    [report appendFormat:@"zmStage=script-error lastReady=%llu\n", lastReady];
                if (sscanf(msg, "[GSC-RATE] frame=%llu", &frame) == 1)
                    [report appendFormat:@"zmScriptFrame=%llu lastReady=%llu\n", frame, lastReady];
            }
        }
        free(line);
        if (input) fclose(input);
        BOOL ok = report.length && [report writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            sender.enabled = YES;
            if (!ok) { self->_status.text = @"No frame measurements found in the last run."; return; }
            [self presentFPSLog:file sender:sender];
        });
    });
}
- (void)presentFPSLog:(NSURL *)file sender:(UIButton *)sender {
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
    share.popoverPresentationController.sourceView = sender;
    share.popoverPresentationController.sourceRect = sender.bounds;
    [self presentViewController:share animated:YES completion:nil];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!_started && !_launcherPadTimer) {
        __weak typeof(self) weakSelf = self;
        _launcherPadTimer = [NSTimer scheduledTimerWithTimeInterval:1.0/60 repeats:YES
            block:^(NSTimer *timer) { [weakSelf pollLauncherPad]; }];
    }
    NSDictionary *next = _started ? nil : [NSUserDefaults.standardUserDefaults dictionaryForKey:@"BO2SteamNextStart"];
    if (next) {   // STEAM was chosen in the game (closeForSteam:). Used once, and dropped if the app was not reopened soon.
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"BO2SteamNextStart"];
        NSString *mode = next[@"mode"];
        NSDate *chosen = next[@"at"];
        const NSTimeInterval age = [chosen isKindOfClass:NSDate.class] ? -chosen.timeIntervalSinceNow : -1;
        if (age >= 0 && age < 900 && [mode isKindOfClass:NSString.class] && Modes()[mode] && !_checking &&
            [BO2SteamSignIn accountName].length) {
            [self startSteam:mode online:YES];
            return;
        }
    }
    NSString *steamMode = [NSUserDefaults.standardUserDefaults stringForKey:@"BO2RequestedSteamMode"];
    if (Modes()[steamMode ?: @""] && !_started && !_checking) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"BO2RequestedSteamMode"];
        [self startSteam:steamMode];
        return;
    }
#if TARGET_OS_SIMULATOR
    {   // IMPORT-2 test entries: -BO2ModsSelfTest YES (touch, controller, validation checks), -BO2CustomMapPlay <map> (starts an
        // installed map exactly as the Play button of the Mods screen does).
        static BOOL ran=NO;
        NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
        NSString *play=[defaults stringForKey:@"BO2CustomMapPlay"];
        if(!ran && !_started && !_checking && ([defaults boolForKey:@"BO2ModsSelfTest"] || (play.length && Modes()[@"zms"]))){
            ran=YES;
            if([defaults boolForKey:@"BO2ModsSelfTest"]){
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{[self modsSelfTest];});
                return;
            }
            NSURL *base=GameDirectory(NULL);
            for(BO2CustomMap *candidate in [BO2CustomMap installedMapsWithBase:base])
                if([candidate.name isEqual:play]){
                    fprintf(stderr,"[custom-map] play %s (%s)\n",candidate.name.UTF8String,candidate.removable?"imported":"in the game files");
                    [self launchCustomContent:[BO2LocalContent zombiesMap:candidate withPerk:nil]];
                    return;
                }
            _status.text=[NSString stringWithFormat:@"%@ is not imported.",play];
            fprintf(stderr,"[custom-map] play %s: not installed\n",play.UTF8String);
            return;
        }
    }
    {   // Test entry: -BO2HijackedFolder <unpacked zm_hijacked folder> imports it and starts Zombies with it, as the Mods menu would.
        static BOOL tried=NO;
        NSString *folder=[NSUserDefaults.standardUserDefaults stringForKey:@"BO2CustomMapFolder"] ?: [NSUserDefaults.standardUserDefaults stringForKey:@"BO2HijackedFolder"];
        if(folder.length && !tried && !_started && !_checking && Modes()[@"zms"]){
            tried=YES;_checking=YES;_status.text=@"Reading custom game content…";
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
                NSError *failure=nil;
                BO2CustomMap *map=[BO2CustomMap importFromURL:[NSURL fileURLWithPath:folder] error:&failure];
                dispatch_async(dispatch_get_main_queue(),^{
                    self->_checking=NO;
                    if(!map){self->_status.text=failure.localizedDescription?:@"Could not read the map.";fprintf(stderr,"[hijacked] import failed: %s\n",failure.localizedDescription.UTF8String);return;}
                    fprintf(stderr,"[hijacked] imported %s\n",folder.UTF8String);
                    if([NSUserDefaults.standardUserDefaults boolForKey:@"BO2CustomMapImportOnly"]){fprintf(stderr,"[custom-map] import-only run: stopped after the import\n");return;}
                    [self launchCustomContent:[BO2LocalContent zombiesMap:map withPerk:nil]];
                });
            });
            return;
        }
    }
#endif
    NSString *requested = [NSUserDefaults.standardUserDefaults stringForKey:@"BO2RequestedMode"];
    // The game can ask for a mode this app was built without.
    if (AllModes()[requested ?: @""] && !Modes()[requested] && !_started) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"BO2RequestedMode"];
        _status.text = [NSString stringWithFormat:@"%@ is not part of this build.", AllModes()[requested]];
        return;
    }
    if (Modes()[requested ?: @""] && !_started) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"BO2RequestedMode"];
        [self start:requested];
    }
}
#if TARGET_OS_SIMULATOR
// IMPORT-2 simulator test (-BO2ModsSelfTest YES): touch-down and controller-style focus movement on every launcher button and
// every Mods-screen button, the validation messages, and (-BO2ModsSelfTestRemove YES) the Remove button on the app's own copy.
static NSInteger SelectedIndex(NSArray<UIButton *> *rows) {
    NSInteger found = -1, count = 0;
    for (NSUInteger i = 0; i < rows.count; ++i) if (rows[i].selected) { found = (NSInteger)i; ++count; }
    return count == 1 ? found : -(count + 100);
}
static NSString *ButtonName(UIButton *b) { return b.accessibilityIdentifier ?: b.configuration.title ?: b.currentTitle ?: @"?"; }
- (void)modsSelfTest {
    NSError *modError = nil;
    NSURL *sample = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:
        [NSString stringWithFormat:@"mods-selftest-%@.gsc", NSUUID.UUID.UUIDString]];
    if ([@"init() {}\n" writeToURL:sample atomically:YES encoding:NSUTF8StringEncoding error:&modError]) {
        _selfTestMod = [BO2ScriptMod importFromURL:sample error:&modError];
        [NSFileManager.defaultManager removeItemAtURL:sample error:nil];
    }
    fprintf(stderr, "[selftest] script import=%d enabled=%d%s%s\n", _selfTestMod != nil, _selfTestMod.enabled,
            modError ? " error=" : "", modError.localizedDescription.UTF8String ?: "");
    fprintf(stderr, "[selftest] launcher: %lu buttons\n", (unsigned long)[self launcherButtons].count);
    NSArray<UIButton *> *rows = [self launcherButtons];
    for (UIButton *b in rows) {
        [b sendActionsForControlEvents:UIControlEventTouchDown];
        fprintf(stderr, "[selftest] launcher touch-down %s: selected index %ld (expected %lu)\n", ButtonName(b).UTF8String,
                (long)SelectedIndex(rows), (unsigned long)[rows indexOfObject:b]);
    }
    _padArmed = NO;
    [self highlightMode:rows.firstObject];
    [self sampleLauncherY:0 confirm:NO];
    NSMutableString *path = [NSMutableString stringWithString:@"down:"];
    for (NSUInteger i = 0; i < rows.count + 1; ++i) {
        [self sampleLauncherY:-1 confirm:NO]; [self sampleLauncherY:0 confirm:NO];
        [path appendFormat:@" %ld", (long)SelectedIndex(rows)];
    }
    [path appendString:@"  up:"];
    for (NSUInteger i = 0; i < rows.count + 1; ++i) {
        [self sampleLauncherY:1 confirm:NO]; [self sampleLauncherY:0 confirm:NO];
        [path appendFormat:@" %ld", (long)SelectedIndex(rows)];
    }
    fprintf(stderr, "[selftest] launcher pad %s\n", path.UTF8String);
    // A on the Performance chip: toggles twice (back to the saved value)
    UIButton *perf = nil;
    for (UIButton *b in rows) if ([b.accessibilityIdentifier isEqual:@"launcher-performance"]) perf = b;
    if (perf) {
        BOOL before = [NSUserDefaults.standardUserDefaults boolForKey:@"BO2PerformanceMode"];
        [self highlightMode:perf];
        for (int i = 0; i < 2; ++i) { [self sampleLauncherY:0 confirm:YES]; [self sampleLauncherY:0 confirm:NO]; }
        fprintf(stderr, "[selftest] launcher pad A on performance chip x2: value %d -> %d\n", before, [NSUserDefaults.standardUserDefaults boolForKey:@"BO2PerformanceMode"]);
    }
    for (UIButton *b in rows) if ([b.accessibilityIdentifier isEqual:@"launcher-mods"]) { [self highlightMode:b]; [self sampleLauncherY:0 confirm:YES]; [self sampleLauncherY:0 confirm:NO]; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self modsScreenSelfTest]; });
}
- (void)modsScreenSelfTest {
    BO2ModsController *mods = [self.presentedViewController isKindOfClass:BO2ModsController.class] ? (BO2ModsController *)self.presentedViewController : nil;
    fprintf(stderr, "[selftest] mods screen presented: %d\n", mods != nil);
    if (!mods) return;
    NSArray<UIButton *> *rows = mods.screenButtons;
    NSMutableString *names = [NSMutableString string];
    for (UIButton *b in rows) [names appendFormat:@" %@", ButtonName(b)];
    fprintf(stderr, "[selftest] mods buttons (%lu):%s\n", (unsigned long)rows.count, names.UTF8String);
    for (UIButton *b in rows) {
        [b sendActionsForControlEvents:UIControlEventTouchDown];
        fprintf(stderr, "[selftest] mods touch-down %s: selected index %ld (expected %lu)\n", ButtonName(b).UTF8String,
                (long)SelectedIndex(rows), (unsigned long)[rows indexOfObject:b]);
    }
    [mods highlightButton:rows.firstObject];
    [mods sampleY:0 confirm:NO back:NO];
    NSMutableString *path = [NSMutableString stringWithString:@"down:"];
    for (NSUInteger i = 0; i < rows.count + 1; ++i) { [mods sampleY:-1 confirm:NO back:NO]; [mods sampleY:0 confirm:NO back:NO]; [path appendFormat:@" %ld", (long)SelectedIndex(rows)]; }
    [path appendString:@"  up:"];
    for (NSUInteger i = 0; i < rows.count + 1; ++i) { [mods sampleY:1 confirm:NO back:NO]; [mods sampleY:0 confirm:NO back:NO]; [path appendFormat:@" %ld", (long)SelectedIndex(rows)]; }
    fprintf(stderr, "[selftest] mods pad %s\n", path.UTF8String);
    if (_selfTestMod) {
        NSString *ident = [@"mods-script-toggle-" stringByAppendingString:_selfTestMod.name];
        for (int i = 0; i < 2; ++i) {
            for (UIButton *b in mods.screenButtons) if ([b.accessibilityIdentifier isEqual:ident]) {
                [b sendActionsForControlEvents:UIControlEventTouchUpInside]; break;
            }
            fprintf(stderr, "[selftest] script toggle=%d expected=%d\n", _selfTestMod.enabled, i);
        }
        [self scriptActionsSelfTest:mods];
    } else {
        [self finishModsNavigationSelfTest:mods];
    }
}
- (void)finishModsNavigationSelfTest:(BO2ModsController *)mods {
    NSArray<UIButton *> *rows = mods.screenButtons;
    // The text in the screen: the download address must be there as selectable text.
    for (UIView *v in mods.view.subviews.firstObject.subviews.firstObject.subviews)
        if ([v isKindOfClass:UIStackView.class])
            for (UIView *item in ((UIStackView *)v).arrangedSubviews)
                if ([item isKindOfClass:UITextView.class]) fprintf(stderr, "[selftest] mods note selectable=%d text='%s'\n", ((UITextView *)item).selectable, ((UITextView *)item).text.UTF8String);
    // Validation messages with throw-away packages built in tmp.
    [self validationSelfTest];
    BOOL doRemove = [NSUserDefaults.standardUserDefaults boolForKey:@"BO2ModsSelfTestRemove"];
    if (!doRemove) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self actionsSelfTest:mods]; });
        return;
    }
    UIButton *remove = nil;
    for (UIButton *b in rows) if ([b.accessibilityIdentifier hasPrefix:@"mods-remove-"]) remove = b;
    if (!remove) { fprintf(stderr, "[selftest] remove: no removable map\n"); return; }
    NSString *name = [remove.accessibilityIdentifier substringFromIndex:12];
    NSURL *support = [NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:nil];
    NSString *folder = [[support URLByAppendingPathComponent:@"BO2CustomMaps"].path stringByAppendingPathComponent:name];
    fprintf(stderr, "[selftest] remove %s: folder exists before: %d\n", name.UTF8String, [NSFileManager.defaultManager fileExistsAtPath:folder]);
    [remove sendActionsForControlEvents:UIControlEventTouchDown];
    [remove sendActionsForControlEvents:UIControlEventTouchUpInside];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        UIAlertController *ask = [mods.presentedViewController isKindOfClass:UIAlertController.class] ? (UIAlertController *)mods.presentedViewController : nil;
        fprintf(stderr, "[selftest] remove confirmation shown: %d title='%s'\n", ask != nil, ask.title.UTF8String);
        if (!ask) return;
        [ask dismissViewControllerAnimated:NO completion:^{   // Cancel: nothing may change
            fprintf(stderr, "[selftest] remove cancelled: folder still exists: %d\n", [NSFileManager.defaultManager fileExistsAtPath:folder]);
            [mods confirmRemove:[[BO2CustomMap installedMapsWithBase:nil] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"name == %@", name]].firstObject];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                UIAlertController *second = [mods.presentedViewController isKindOfClass:UIAlertController.class] ? (UIAlertController *)mods.presentedViewController : nil;
                for (UIAlertAction *action in second.actions) if ([action.title isEqual:@"Remove"]) {
                    void (^handler)(UIAlertAction *) = [action valueForKey:@"handler"];
                    [second dismissViewControllerAnimated:NO completion:^{
                        handler(action);
                        fprintf(stderr, "[selftest] remove confirmed: folder exists after: %d; buttons now %lu\n",
                                [NSFileManager.defaultManager fileExistsAtPath:folder], (unsigned long)mods.screenButtons.count);
                        fprintf(stderr, "[selftest] done\n");
                    }];
                }
            });
        }];
    });
}
static UIButton *ModsButton(BO2ModsController *m, NSString *ident) {
    for (UIButton *b in m.screenButtons) if ([b.accessibilityIdentifier isEqual:ident]) return b;
    return nil;
}
static void After(double seconds, dispatch_block_t block) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}
static void WaitForModal(UIViewController *owner, Class kind, CFTimeInterval deadline, void (^ready)(UIViewController *)) {
    UIViewController *visible = owner.presentedViewController;
    if ([visible isKindOfClass:kind] && visible.viewIfLoaded.window && !visible.isBeingPresented) { ready(visible); return; }
    if (CACurrentMediaTime() >= deadline) {
        fprintf(stderr, "[selftest] modal timeout expected=%s visible=%s\n", NSStringFromClass(kind).UTF8String, NSStringFromClass(visible.class).UTF8String ?: "none");
        ready(nil); return;
    }
    After(0.1, ^{ WaitForModal(owner, kind, deadline, ready); });
}
- (void)scriptPickerSelfTest:(BO2ModsController *)mods kind:(NSString *)kind complete:(void (^)(BO2ModsController *))complete {
    NSString *purpose = [@"script-mod-" stringByAppendingString:kind];
    NSString *expected = [kind isEqual:@"folder"] ? @"public.folder" : @"public.data";
    UIButton *button = ModsButton(mods, [@"mods-script-" stringByAppendingString:kind]);
    fprintf(stderr, "[selftest] script press %s button=%d enabled=%d\n", kind.UTF8String, button != nil, button.enabled);
    [button sendActionsForControlEvents:UIControlEventTouchUpInside];
    WaitForModal(self, UIDocumentPickerViewController.class, CACurrentMediaTime()+15.0, ^(UIViewController *visible) {
        UIDocumentPickerViewController *picker = (UIDocumentPickerViewController *)visible;
        NSArray *types = nil;
        @try { types = [picker valueForKey:@"documentTypes"]; } @catch (NSException *e) {}
        BOOL ok = [picker.restorationIdentifier isEqual:purpose] && [types isEqual:@[expected]];
        fprintf(stderr, "[selftest] script picker %s type=%s verified=%d class=%s purpose=%s\n", kind.UTF8String,
                [types componentsJoinedByString:@","].UTF8String ?: "?", ok, NSStringFromClass(picker.class).UTF8String ?: "none",
                picker.restorationIdentifier.UTF8String ?: "none");
        if (!picker) return;
        [picker dismissViewControllerAnimated:NO completion:^{
            [self documentPickerWasCancelled:picker];
            WaitForModal(self, BO2ModsController.class, CACurrentMediaTime()+15.0, ^(UIViewController *returned) {
                BO2ModsController *menu = (BO2ModsController *)returned;
                fprintf(stderr, "[selftest] script picker %s cancel returned=%d\n", kind.UTF8String, menu != nil);
                if (menu) complete(menu);
            });
        }];
    });
}
- (void)scriptActionsSelfTest:(BO2ModsController *)mods {
    [self scriptPickerSelfTest:mods kind:@"file" complete:^(BO2ModsController *next) {
        [self scriptPickerSelfTest:next kind:@"folder" complete:^(BO2ModsController *last) {
            [self scriptRemoveSelfTest:last confirm:NO];
        }];
    }];
}
- (void)scriptRemoveSelfTest:(BO2ModsController *)mods confirm:(BOOL)confirm {
    NSString *name = _selfTestMod.name;
    if (!name || ![name hasPrefix:@"mods-selftest-"]) return;
    NSString *ident = [@"mods-script-remove-" stringByAppendingString:name];
    [ModsButton(mods, ident) sendActionsForControlEvents:UIControlEventTouchUpInside];
    WaitForModal(mods, UIAlertController.class, CACurrentMediaTime()+15.0, ^(UIViewController *visible) {
        UIAlertController *alert = (UIAlertController *)visible;
        UIAlertAction *chosen = nil;
        for (UIAlertAction *a in alert.actions)
            if (a.style == (confirm ? UIAlertActionStyleDestructive : UIAlertActionStyleCancel)) chosen = a;
        BOOL rightMod = [alert.title isEqual:[NSString stringWithFormat:@"Remove %@?", name]];
        fprintf(stderr, "[selftest] script remove prompt correct=%d action=%s\n", rightMod, chosen.title.UTF8String ?: "?");
        if (!rightMod || !chosen) return;
        void (^handler)(UIAlertAction *) = [chosen valueForKey:@"handler"];
        if (handler) handler(chosen);
        [alert dismissViewControllerAnimated:NO completion:^{
            BOOL present = [[BO2ScriptMod.installedMods valueForKey:@"name"] containsObject:name];
            fprintf(stderr, "[selftest] script remove %s present=%d row=%d verified=%d\n", confirm ? "confirm" : "cancel",
                present, ModsButton(mods, ident) != nil, present == !confirm && (ModsButton(mods, ident) != nil) == !confirm);
            if (!confirm) [self scriptRemoveSelfTest:mods confirm:YES];
            else { self->_selfTestMod = nil; [self finishModsNavigationSelfTest:mods]; }
        }];
    });
}
// The buttons' real actions (touch-up): Import folder / ZIP -> document picker, Play -> offer alert, Close, B, and the error alert of
// a failed import.
- (void)actionsSelfTest:(BO2ModsController *)first {
    [ModsButton(first, @"mods-import-folder") sendActionsForControlEvents:UIControlEventTouchUpInside];
    After(2.5, ^{
        UIViewController *p = self.presentedViewController;
        NSString *types = @"?";
        @try { types = [[p valueForKey:@"documentTypes"] componentsJoinedByString:@","]; } @catch (NSException *e) {}
        fprintf(stderr, "[selftest] action import-folder: presented %s types=%s\n", NSStringFromClass(p.class).UTF8String, types.UTF8String);
        [p dismissViewControllerAnimated:NO completion:^{
            [self showMods];
            After(1.5, ^{
                BO2ModsController *m2 = (BO2ModsController *)self.presentedViewController;
                [ModsButton(m2, @"mods-import-zip") sendActionsForControlEvents:UIControlEventTouchUpInside];
                After(2.5, ^{
                    UIViewController *p2 = self.presentedViewController;
                    NSString *types2 = @"?";
                    @try { types2 = [[p2 valueForKey:@"documentTypes"] componentsJoinedByString:@","]; } @catch (NSException *e) {}
                    fprintf(stderr, "[selftest] action import-zip: presented %s types=%s\n", NSStringFromClass(p2.class).UTF8String, types2.UTF8String);
                    [p2 dismissViewControllerAnimated:NO completion:^{
                        [self showMods];
                        After(1.5, ^{
                            BO2ModsController *m3 = (BO2ModsController *)self.presentedViewController;
                            [ModsButton(m3, @"mods-play-zm_hijacked") sendActionsForControlEvents:UIControlEventTouchUpInside];
                            After(2.0, ^{
                                UIAlertController *offer = [self.presentedViewController isKindOfClass:UIAlertController.class] ? (UIAlertController *)self.presentedViewController : nil;
                                NSMutableString *titles = [NSMutableString string];
                                for (UIAlertAction *a in offer.actions) [titles appendFormat:@"[%@]", a.title];
                                fprintf(stderr, "[selftest] action play: offer alert title='%s' actions=%s\n", offer.title.UTF8String, titles.UTF8String);
                                [offer dismissViewControllerAnimated:NO completion:^{
                                    [self showMods];
                                    After(1.5, ^{
                                        BO2ModsController *m4 = (BO2ModsController *)self.presentedViewController;
                                        [ModsButton(m4, @"mods-close") sendActionsForControlEvents:UIControlEventTouchUpInside];
                                        After(1.5, ^{
                                            fprintf(stderr, "[selftest] action close: screen gone=%d\n", self.presentedViewController == nil);
                                            [self showMods];
                                            After(1.5, ^{
                                                BO2ModsController *m5 = (BO2ModsController *)self.presentedViewController;
                                                [m5 sampleY:0 confirm:NO back:NO];
                                                [m5 sampleY:0 confirm:NO back:YES];
                                                After(1.5, ^{
                                                    fprintf(stderr, "[selftest] pad B: screen gone=%d\n", self.presentedViewController == nil);
                                                    [self failedImportSelfTest];
                                                });
                                            });
                                        });
                                    });
                                }];
                            });
                        });
                    }];
                });
            });
        }];
    });
}
- (void)failedImportSelfTest {
    NSURL *empty = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:@"BO2Import-selftest-empty" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:empty withIntermediateDirectories:YES attributes:nil error:nil];
    UIDocumentPickerViewController *fake = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.folder"] inMode:UIDocumentPickerModeOpen];
    fake.restorationIdentifier = @"custom-map-folder";
    [self documentPicker:fake didPickDocumentsAtURLs:@[empty]];
    After(4.0, ^{
        UIAlertController *problem = [self.presentedViewController isKindOfClass:UIAlertController.class] ? (UIAlertController *)self.presentedViewController : nil;
        fprintf(stderr, "[selftest] failed import: alert title='%s' message='%s'\n", problem.title.UTF8String, problem.message.UTF8String);
        UIAlertAction *ok = problem.actions.firstObject;
        void (^handler)(UIAlertAction *) = [ok valueForKey:@"handler"];
        [problem dismissViewControllerAnimated:NO completion:^{
            if (handler) handler(ok);
            After(1.5, ^{
                fprintf(stderr, "[selftest] failed import: mods screen shown after OK=%d\n", [self.presentedViewController isKindOfClass:BO2ModsController.class]);
                [NSFileManager.defaultManager removeItemAtURL:empty error:nil];
                fprintf(stderr, "[selftest] done (screen left open)\n");
            });
        }];
    });
}
- (void)validationSelfTest {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *tmp = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:@"BO2Import-selftest" isDirectory:YES];
    [fm removeItemAtURL:tmp error:nil];
    NSData *ff = [@"TAffu100 test" dataUsingEncoding:NSASCIIStringEncoding], *zip = [NSData dataWithBytes:"PK\x03\x04junk" length:8];
    void (^make)(NSString *, NSDictionary<NSString *, NSData *> *) = ^(NSString *folder, NSDictionary *files) {
        NSURL *dir = [tmp URLByAppendingPathComponent:folder];
        [fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
        for (NSString *n in files) [files[n] writeToURL:[dir URLByAppendingPathComponent:n] atomically:NO];
    };
    NSDictionary *good = @{@"zm_test.ff":ff, @"en_zm_test.ff":ff, @"zm_test.iwd":zip, @"a.ipak":zip, @"b.sabl":zip, @"b.sabs":zip};
    NSMutableDictionary *(^without)(NSString *) = ^(NSString *n) { NSMutableDictionary *d = [good mutableCopy]; [d removeObjectForKey:n]; return d; };
    make(@"nomap", @{@"readme.txt":ff});
    make(@"noen", without(@"en_zm_test.ff"));
    make(@"noiwd", without(@"zm_test.iwd"));
    make(@"noipak", without(@"a.ipak"));
    make(@"nosabs", without(@"b.sabs"));
    NSMutableDictionary *badmagic = [good mutableCopy]; badmagic[@"zm_test.ff"] = zip; make(@"badmagic", badmagic);
    NSMutableDictionary *badver = [good mutableCopy]; badver[@"version.json"] = [@"{\"map\":\"zm_other\"}" dataUsingEncoding:NSASCIIStringEncoding]; make(@"badver", badver);
    NSMutableDictionary *badname = [@{@"zm_Test.ff":ff, @"en_zm_Test.ff":ff, @"zm_Test.iwd":zip, @"a.ipak":zip, @"b.sabl":zip, @"b.sabs":zip} mutableCopy]; make(@"badname", badname);
    make(@"two", @{@"zm_a.ff":ff, @"zm_b.ff":ff});
    for (NSString *folder in @[@"nomap", @"noen", @"noiwd", @"noipak", @"nosabs", @"badmagic", @"badver", @"badname", @"two"]) {
        NSError *error = nil;
        BO2CustomMap *m = [BO2CustomMap importFromURL:[tmp URLByAppendingPathComponent:folder] error:&error];
        fprintf(stderr, "[selftest] validate %s: %s '%s'\n", folder.UTF8String, m ? "ACCEPTED" : "rejected", error.localizedDescription.UTF8String);
    }
    [fm removeItemAtURL:tmp error:nil];
}
#endif
- (NSString *)savedAddress:(NSString *)mode {
    NSString *key = [@"BO2Server." stringByAppendingString:mode];
    NSString *saved = [NSUserDefaults.standardUserDefaults stringForKey:key];
    NSString *host = [NSBundle.mainBundle objectForInfoDictionaryKey:@"BO2PrivateServer"];
    return saved ?: (host.length ? [NSString stringWithFormat:@"%@:%d",host,
                                        [mode isEqualToString:@"mps"] ? 24985 : 24988] : @"");
}
// ---- UNC servers: pick one, switch to another, search by mode and stay with a server, all while the game runs ----
// The game process starts once per launch. A join is a sequence that can run again inside it: leave the current server
// (the game's own `disconnect`), wait for the client to be back at its menu, resolve a route, queue the connect, and watch
// the client's connection state to tell whether the join worked. Every step belongs to a generation number: a new join,
// a cancel or the end of the game raises it, and every continuation of an older one (resolve completion, PIN prompt,
// relay watcher, lobby poll, timers) checks it and does nothing, so a stale step can never act on a newer join.
- (void *)gameFunction:(const char *)name { return _game ? dlsym(_game,name) : NULL; }
- (BO2UNCPhase)uncPhase { return _game ? BO2UNCClientPhase(ClientState(_game,!_uncZombies)) : BO2UNCPhaseUnknown; }
// Whether the transport's route is open: -1 unknown (the runtime lacks bo2_unc_active), 0 closed, 1 open. The game's own
// disconnect closes it, so it tells a session's end without depending on what the client state values mean.
- (NSInteger)uncRouteOpen {
    bool (*active)(void)=[self gameFunction:"bo2_unc_active"];
    return active?(active()?1:0):-1;
}
// At the game's menu: the client state says so, or the route is closed and the client is not in a match.
- (BOOL)uncAtMenu {
    const BO2UNCPhase phase=[self uncPhase];
    return phase==BO2UNCPhaseMenu || ([self uncRouteOpen]==0 && phase!=BO2UNCPhaseActive);
}
- (BOOL)uncLobbiesEnabled { return [[NSBundle.mainBundle objectForInfoDictionaryKey:@"BO2UNCLobbyJoiningEnabled"] boolValue]; }
- (BOOL)uncRunning { return _started && !_gameEnded && _uncRun; }
// The reason a row cannot be joined at all, or nil: the gates a list tap, Find Match and a rejoin all share.
- (NSString *)uncRefusalForRow:(NSDictionary *)server files:(NSURL *)files {
    NSString *reason=BO2UNCJoinUnavailableReason(server);
    if(reason)return reason;
    if ([self uncRunning] && _uncZombies != [server[@"mode"] isEqual:@"zm"])
        return @"Choose a server for the running game mode.";
    if([server[@"state"] isEqual:@"lobby"] && ![self uncLobbiesEnabled])
        return @"This build cannot join a UNC lobby yet. Choose a server that is in a match.";
    if(![server[@"state"] isEqual:@"lobby"] && !BO2UNCHasMapFiles(files,server[@"mapname"],server[@"mode"]))return @"This map is not installed. Import its game files or choose another server.";
    return nil;
}
- (NSURL *)uncGameFiles:(NSString **)problem {
    if(_gameFiles)return _gameFiles;
    NSError *failure=nil;NSURL *assets=GameDirectory(&failure);
    if(!assets&&problem)*problem=failure.localizedDescription?:@"The game files could not be opened.";
    return assets;
}
// What the player sees while a join runs, a floating line at the top with a Cancel button.
- (void)showUNCNotice:(NSString *)text cancellable:(BOOL)cancellable {
    UILabel *notice=(UILabel *)[self.view viewWithTag:0xB02C];
    if(![notice isKindOfClass:UILabel.class]) {
        notice=[UILabel new];notice.tag=0xB02C;
        notice.numberOfLines=0;notice.textAlignment=NSTextAlignmentCenter;
        notice.textColor=UIColor.whiteColor;
        notice.backgroundColor=[UIColor.blackColor colorWithAlphaComponent:0.75];
        notice.font=[UIFont preferredFontForTextStyle:UIFontTextStyleCallout];
        notice.translatesAutoresizingMaskIntoConstraints=NO;
        [self.view addSubview:notice];
        [NSLayoutConstraint activateConstraints:@[
            [notice.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
            [notice.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:8],
            [notice.widthAnchor constraintLessThanOrEqualToAnchor:self.view.widthAnchor multiplier:0.7]
        ]];
    }
    notice.text=text;
    UIButton *cancel=(UIButton *)[self.view viewWithTag:0xB02D];
    if(cancellable && ![cancel isKindOfClass:UIButton.class]) {
        cancel=Chip(@"Cancel",@"xmark");cancel.tag=0xB02D;cancel.accessibilityIdentifier=@"unc-cancel";
        [cancel addTarget:self action:@selector(cancelUNC) forControlEvents:UIControlEventTouchUpInside];
        cancel.translatesAutoresizingMaskIntoConstraints=NO;
        [self.view addSubview:cancel];
        [NSLayoutConstraint activateConstraints:@[
            [cancel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
            [cancel.topAnchor constraintEqualToAnchor:notice.bottomAnchor constant:6],
            [cancel.heightAnchor constraintEqualToConstant:34]
        ]];
    } else if(!cancellable) [cancel removeFromSuperview];
}
- (void)clearUNCNotice {
    [[self.view viewWithTag:0xB02C] removeFromSuperview];
    [[self.view viewWithTag:0xB02D] removeFromSuperview];
}
- (NSString *)uncJoinNotice {
    NSString *name=_uncServerName.length?_uncServerName:@"the server";
    if(_rejoining)return [NSString stringWithFormat:@"Rejoining %@...",name];
    if(_quickActive)return BO2UNCQuickJoinSearching(_quickModeName,_quickTried);
    return [NSString stringWithFormat:@"Joining %@...",name];
}
// The small Servers control: shown only at the game's menu (not loading, not in a match), so it never covers play and
// cannot be hit by accident mid-match. Top right, clear of the touch controls.
- (void)installServersChip {
    UIButton *chip=Chip(@"Servers",@"list.bullet.rectangle");
    chip.tag=0xB02E;chip.accessibilityIdentifier=@"unc-servers-chip";chip.hidden=YES;
    chip.translatesAutoresizingMaskIntoConstraints=NO;
    [chip addTarget:self action:@selector(browseUNC) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:chip];
    [NSLayoutConstraint activateConstraints:@[
        [chip.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-12],
        [chip.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:8],
        [chip.heightAnchor constraintEqualToConstant:34]
    ]];
    _serversChip=chip;
}
- (void)updateServersChip {
    _serversChip.hidden=![self uncRunning] || _uncBusy || ![self uncAtMenu] || self.presentedViewController!=nil;
}
- (void)browseUNC {
    if (_checking || _installer || _uncBusy) return;
    const BOOL running=[self uncRunning];
    if (_started && !running) return;
    // The state is read again here: the Servers control follows the game's state a moment late.
    if (running && ![self uncAtMenu]) return;
    // Opening the list is a player action: it ends any automatic rejoin and forgets the remembered PIN.
    [self clearStay];
    [self presentUNCList:nil];
}
- (void)presentUNCList:(NSString *)message {
    [self presentUNCList:message selectedMode:nil];
}
- (void)presentUNCList:(NSString *)message selectedMode:(NSString *)selectedMode {
    if (_guestMenu && message.length) { [self finishUNCAttempt:message]; return; }
    BO2UNCServerBrowser *browser=[[BO2UNCServerBrowser alloc] initWithStyle:UITableViewStyleInsetGrouped];
    browser.message=message;
    if([[NSBundle.mainBundle objectForInfoDictionaryKey:@"BO2UNCJoiningEnabled"] boolValue]) {
        __weak typeof(self) weakSelf=self;
        browser.joinServer=^(NSDictionary *server,NSString *name,NSString *pin){[weakSelf joinUNCServer:server name:name pin:pin];};
        browser.findMatch=^(NSDictionary *mode,NSArray<NSDictionary *> *rows,NSString *name){[weakSelf quickJoinMode:mode rows:rows name:name];};
        browser.runningMode=selectedMode;
        if([self uncRunning]) {
            browser.lockedName=_uncPlayerName;
            browser.runningMode=_uncZombies ? @"zm" : @"mp";
        }
    }
    UIViewController *top=self;
    while(top.presentedViewController && !top.presentedViewController.isBeingDismissed)top=top.presentedViewController;
    [top presentViewController:[[UINavigationController alloc] initWithRootViewController:browser] animated:YES completion:nil];
}
- (void)prepareUNCJoinForRow:(NSDictionary *)server name:(NSString *)name pin:(NSString *)pin {
    _uncDirectoryMode=[server[@"mode"] copy];
    _uncServerID=server[@"id"];_uncServerName=server[@"hostname"];_uncPlayerName=name;
    _uncPin=BO2UNCPinValid(pin)?[pin copy]:nil;
    _uncLobby=[server[@"state"] isEqual:@"lobby"];
    _server=nil;
    if (!_started) _onlineRequested=NO;
}
// A server chosen in the list, before the game has started (the first join starts it) or while it runs (a switch).
- (void)joinUNCServer:(NSDictionary *)server name:(NSString *)name pin:(NSString *)pin {
    if(_checking || _uncBusy)return;
    const BOOL running=[self uncRunning];
    if(_started && !running)return;
    NSString *problem=nil;
    NSURL *files=[self uncGameFiles:&problem];
    NSString *refusal=files?[self uncRefusalForRow:server files:files]:problem;
    if(refusal){
        if(running)[self presentUNCList:refusal];else _status.text=refusal;
        return;
    }
    _quickActive=NO;_quickRows=nil;_rejoining=NO;
    [self prepareUNCJoinForRow:server name:name pin:pin];
    if(running)[self beginUNCSwitch];else [self startLocal:[_uncDirectoryMode isEqual:@"zm"] ? @"zms" : @"mps"];
}
// Find Match: the first suitable open server for the chosen mode, with at most BO2UNCQuickJoinAttempts() tries in all.
// It never hosts: with nothing suitable it says so.
- (void)quickJoinMode:(NSDictionary *)mode rows:(NSArray<NSDictionary *> *)rows name:(NSString *)name {
    if(_checking || _uncBusy)return;
    const BOOL running=[self uncRunning];
    if(_started && !running)return;
    NSString *problem=nil;
    NSURL *files=[self uncGameFiles:&problem];
    if(!files){if(running)[self presentUNCList:problem];else _status.text=problem;return;}
    NSArray<NSDictionary *> *order=BO2UNCQuickJoinOrder(rows,mode[@"key"],[self uncLobbiesEnabled],^NSString *(NSDictionary *row){
        return [self uncRefusalForRow:row files:files];
    });
    fprintf(stderr,"[unc-quick] %lu candidates for the chosen mode\n",(unsigned long)order.count);
    if(!order.count) {
        NSString *none=BO2UNCQuickJoinNoServers(mode[@"name"]);
        if(running)[self presentUNCList:none];else _status.text=none;
        return;
    }
    _quickRows=order;_quickTried=0;_quickModeName=[mode[@"name"] copy];_quickActive=YES;_rejoining=NO;
    _uncPlayerName=name;
    [self quickJoinTryNext:nil];
}
// Starts the next candidate, or ends the search. Returns after having handled the failure that called it.
- (void)quickJoinTryNext:(NSString *)previousFailure {
    if(!_quickActive)return;
    if(_quickTried>=BO2UNCQuickJoinAttempts() || _quickTried>=_quickRows.count) {
        NSString *ended=_quickTried==0?BO2UNCQuickJoinNoServers(_quickModeName):BO2UNCQuickJoinGaveUp(_quickModeName,_quickTried);
        if(previousFailure.length)ended=[ended stringByAppendingFormat:@" Last reason: %@",previousFailure];
        _quickActive=NO;_quickRows=nil;
        [self finishUNCAttempt:ended];
        return;
    }
    NSDictionary *row=_quickRows[_quickTried++];
    fprintf(stderr,"[unc-quick] try %lu of %lu\n",(unsigned long)_quickTried,(unsigned long)BO2UNCQuickJoinAttempts());
    [self prepareUNCJoinForRow:row name:_uncPlayerName pin:nil];
    if([self uncRunning])[self beginUNCSwitch];else [self startLocal:[_uncDirectoryMode isEqual:@"zm"] ? @"zms" : @"mps"];
}
// Leave whatever the game is doing (a match, a load, a stale join), reach the menu, then run the join chosen above.
- (void)beginUNCSwitch {
    const NSUInteger generation=++_joinGeneration;
    _uncBusy=YES;_deliberateLeave=NO;
    [_joinWatch cancel];[_matchWatch stop];[_uncSession cancel];_uncSession=nil;_joinPin=nil;
    [self showUNCNotice:[self uncJoinNotice] cancellable:YES];
    const BO2UNCPhase phase=[self uncPhase];
    // With neither a state word nor the route export nothing can be told: treat the game as at its menu (as before).
    const BOOL atMenu=[self uncAtMenu] || (phase==BO2UNCPhaseUnknown && [self uncRouteOpen]<0);
    if(atMenu) {
        // Already at the menu (a failed join, a dropped match, the first screen): a short pause, then the join. A lobby
        // the player is sitting in is at the menu too: it is left with the same disconnect (unverified on a device).
        if(_inLobby) {
            void (*leave)(const char *)=[self gameFunction:"bo2_cmd_queue"];
            if(leave){leave("disconnect");fprintf(stderr,"[unc-flow] leaving the lobby\n");}
            _inLobby=NO;
            [self settleThenJoin:generation after:4.0];
            return;
        }
        [self settleThenJoin:generation after:phase==BO2UNCPhaseUnknown?0:1.0];
        return;
    }
    void (*queue)(const char *)=[self gameFunction:"bo2_cmd_queue"];
    if(!queue){[self uncConnectionFailed:@"The game cannot be told to leave its current server."];return;}
    fprintf(stderr,"[unc-flow] leaving the current server (client state %u)\n",ClientState(_game,!_uncZombies));
    [self showUNCNotice:@"Leaving the current server..." cancellable:YES];
    _deliberateLeave=YES;[_matchWatch stop];
    uint32_t seq=0;bool (*last)(uint32_t *,uint32_t *,bool *,int32_t *)=[self gameFunction:"bo2_unc_last_disconnect"];
    if(last)last(&seq,NULL,NULL,NULL);
    _leaveSeq=seq;
    queue("disconnect");
    _leaveWatch=[BO2UNCLeaveWatch new];[_leaveWatch beginAt:NowMs()];
    [self pollLeave:generation];
}
- (void)pollLeave:(NSUInteger)generation {
    if(generation!=_joinGeneration || _gameEnded)return;
    switch([_leaveWatch tickPhase:[self uncPhase] at:NowMs() routeOpen:[self uncRouteOpen]]) {
    case 1: {   // back at the menu
        // Record the observed caller as a veto for subsequent automatic rejoins.
        uint32_t seq=0,caller=0;bool (*last)(uint32_t *,uint32_t *,bool *,int32_t *)=[self gameFunction:"bo2_unc_last_disconnect"];
        if(last && last(&seq,&caller,NULL,NULL) && seq!=_leaveSeq && caller)[self learnLeaveCaller:caller];
        _dropSeq=seq?seq:_dropSeq;
        _deliberateLeave=NO;
        void (*uncStop)(void)=[self gameFunction:"bo2_unc_stop"];
        if(uncStop)uncStop();   // every start, map and format call refuses while a route is still open
        fprintf(stderr,"[unc-flow] back at the menu, joining\n");
        // The frontend needs a few seconds after a disconnect before it takes a connect command.
        [self settleThenJoin:generation after:4.0];
        return;
    }
    case 2:
        [self uncConnectionFailed:@"The game did not get back to its menu. Wait for it to settle, then choose a server again."];
        return;
    default:
        break;
    }
    __weak typeof(self) weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{[weakSelf pollLeave:generation];});
}
- (void)learnLeaveCaller:(uint32_t)caller {
    if(!_leaveCallers)_leaveCallers=[NSMutableSet new];
    if([_leaveCallers containsObject:@(caller)])return;
    [_leaveCallers addObject:@(caller)];
    [NSUserDefaults.standardUserDefaults setObject:_leaveCallers.allObjects forKey:@"BO2UNCLeaveCallers"];
    fprintf(stderr,"[unc-flow] learned the caller address of the game's own leave\n");
}
- (void)settleThenJoin:(NSUInteger)generation after:(NSTimeInterval)seconds {
    __weak typeof(self) weakSelf=self;
    seconds=MAX(seconds,(_frontendReadyAt-NowMs())/1000.0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(seconds*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        typeof(self) self=weakSelf;
        if(!self || self->_gameEnded || generation!=self->_joinGeneration)return;
        [self runUNCJoin:generation];
    });
}
// Tears down what a join left running, without ending the game: the join's own work, then the connection (a disconnect
// when the client is not at its menu) and the transport's route.
- (void)teardownUNCConnection {
    const NSUInteger generation=_joinGeneration;
    _deliberateLeave=NO;
    [_joinWatch cancel];[_matchWatch stop];[_uncSession cancel];_uncSession=nil;_uncPin=nil;_joinPin=nil;_inLobby=NO;
    void (*queue)(const char *)=[self gameFunction:"bo2_cmd_queue"];
    if(queue && _game && ![self uncAtMenu]) {
        // The game's own disconnect ends the session and closes the route: its caller is recorded (that is how the
        // launcher learns which caller is the game's own leave) and the host gets the final packets. Closing the route
        // here as well would hide the disconnect from the transport, so the stop is only a fallback a few seconds later.
        queue("disconnect");
        __weak typeof(self) weakSelf=self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(3*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            typeof(self) self=weakSelf;
            if(!self || self->_gameEnded || generation!=self->_joinGeneration || self->_uncBusy || self->_matchWatch.watching)return;
            void (*stop)(void)=[self gameFunction:"bo2_unc_stop"];
            if(stop)stop();
        });
        return;
    }
    void (*uncStop)(void)=[self gameFunction:"bo2_unc_stop"];
    if(uncStop)uncStop();
}
- (void)cancelUNC {
    fprintf(stderr,"[unc-session] cancelled by the player\n");
    ++_joinGeneration;
    _quickActive=NO;_quickRows=nil;_rejoining=NO;
    [self clearStay];
    [self teardownUNCConnection];
    [self finishUNCAttempt:@"The join was cancelled."];
}
// A join, search or rejoin is over without a match: the notice goes and the player is back at the server list with the reason.
- (void)finishUNCAttempt:(NSString *)message {
    _uncBusy=NO;_rejoining=NO;
    [self clearUNCNotice];
    if(_gameEnded)return;
    if(_guestMenu || self.presentedViewController){
        // A list or a prompt is already up: say it on the game instead, for a while.
        [self showUNCNotice:message cancellable:NO];
        const NSUInteger generation=_joinGeneration;__weak typeof(self) weakSelf=self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(15*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            typeof(self) self=weakSelf;
            if(self && generation==self->_joinGeneration)[self clearUNCNotice];
        });
        return;
    }
    [self presentUNCList:message];
}
- (void)uncConnectionFailed:(NSString *)message {
    // The saved run log is the only record on a phone, so the reason goes there too.
    fprintf(stderr,"[unc-session] connection did not start: %s\n",message.UTF8String?:"");
    if(_gameEnded){[self clearUNCNotice];return;}
    ++_joinGeneration;
    [self teardownUNCConnection];
    _stayPin=nil;
    if(_quickActive){[self quickJoinTryNext:message];return;}
    [self finishUNCAttempt:[NSString stringWithFormat:@"UNC join failed: %@",message]];
}
// The match join worked: the client is in the match. From here a drop to the menu is watched (see matchDropped).
- (void)uncJoined {
    fprintf(stderr,"[unc-flow] joined\n");
    [self clearUNCNotice];
    if(!_rejoining)_automaticRejoins=0;
    _uncBusy=NO;_quickActive=NO;_quickRows=nil;_rejoining=NO;_deliberateLeave=NO;
    _stayID=_uncServerID;_stayName=_uncServerName;_stayPin=_joinPin;_inLobby=_uncLobby;
    if (_uncServerID.length) {
        NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
        NSMutableArray *recent=[[defaults stringArrayForKey:@"BO2UNCRecentServerIDs"] mutableCopy] ?: [NSMutableArray new];
        [recent removeObject:_uncServerID];
        [recent insertObject:_uncServerID atIndex:0];
        if (recent.count>20) [recent removeObjectsInRange:NSMakeRange(20,recent.count-20)];
        [defaults setObject:recent forKey:@"BO2UNCRecentServerIDs"];
    }
    if(!_uncLobby) {
        // Stay with this server when its match ends. The PIN, if one was used, is kept in memory for this stay only.
        _matchWatch=[BO2UNCMatchWatch new];[_matchWatch beginAt:NowMs()];
        _logMark=RunLogSize();
    }
    _joinPin=nil;
}
// ---- staying with the same server ----
// Forgets the stay: no automatic rejoin, and the remembered PIN is gone. Called when the player leaves, cancels, opens the
// list, is kicked or the game ends.
- (void)clearStay {
    [_rejoinPlan cancel];_rejoinPlan=nil;[_listRequest cancel];_listRequest=nil;
    BOOL notice=_stayNotice;_stayNotice=NO;
    _stayID=nil;_stayName=nil;_stayPin=nil;
    [_matchWatch stop];
    if(notice && !_uncBusy)[self clearUNCNotice];
}
- (void)matchDropped:(int64_t)activeMs {
    NSString *stayID=_stayID,*stayName=_stayName;
    if(!stayID.length)return;
    uint32_t seq=0,caller=0;bool heard=false;int32_t quiet=-1;
    bool (*last)(uint32_t *,uint32_t *,bool *,int32_t *)=[self gameFunction:"bo2_unc_last_disconnect"];
    BOOL fresh=last && last(&seq,&caller,&heard,&quiet) && seq!=_dropSeq;
    if(fresh)_dropSeq=seq;
    const BOOL deliberate=_deliberateLeave;
    // The game prints why it drops a session to its log; give that a moment to be written, then read the end of it.
    fflush(stderr);
    const unsigned long long size=RunLogSize(),mark=MAX(_logMark,size>131072?size-131072:0);
    NSString *dropLog=RunLogSince(mark);
    const NSUInteger generation=_joinGeneration;__weak typeof(self) weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.6*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        typeof(self) self=weakSelf;
        if(!self || self->_gameEnded || generation!=self->_joinGeneration || ![stayID isEqual:self->_stayID])return;
        NSString *reason=[(dropLog?:@"") stringByAppendingString:RunLogSince(size)?:@""];
        NSString *why=nil;
        NSMutableSet<NSNumber *> *serverDriven=[NSMutableSet new];
        for(id item in [NSUserDefaults.standardUserDefaults arrayForKey:@"BO2UNCServerDrivenCallers"]) {
            // Filled from a device log (the "session ended by a disconnect from 0x..." line): numbers or 0x... text.
            const unsigned long value=[item isKindOfClass:NSString.class]?strtoul([(NSString *)item UTF8String],NULL,0):[item unsignedLongValue];
            if(value)[serverDriven addObject:@(value)];
        }
        BOOL lobbyOnly=NO;
        const BOOL returnToLobby=!self->_uncZombies && [self uncLobbiesEnabled];
        const BOOL eligible=BO2UNCShouldRejoin(deliberate,YES,activeMs,reason,fresh?caller:0,self->_leaveCallers,serverDriven,fresh&&heard,fresh?quiet:-1,returnToLobby,&lobbyOnly,&why);
        // A full round starts a fresh retry allowance. Repeated immediate drops still stop after three attempts.
        if(returnToLobby && eligible && activeMs>=20000)self->_automaticRejoins=0;
        const BOOL again=eligible && reason.length && self->_automaticRejoins<3;
        fprintf(stderr,"[unc-flow] the match lasted %lld s and the session ended: %s, %s\n",activeMs/1000,why.UTF8String?:"",again?"rejoining":"not rejoining");
        if(!again){[self clearStay];return;}
        ++self->_automaticRejoins;
        self->_rejoinLobbyOnly=lobbyOnly;
        self->_rejoinPlan=[[BO2UNCRejoinPlan alloc] initAt:NowMs() lobbyOnly:lobbyOnly];
        self->_stayNotice=YES;
        [self showUNCNotice:[NSString stringWithFormat:lobbyOnly?@"Waiting for %@ to return to its lobby...":@"Rejoining %@... waiting for its next match.",stayName] cancellable:YES];
    });
}
// The same server is looked for in the public list (HTTPS): joins are never used to poll, each would count as a PIN attempt.
- (void)pollRejoinList {
    if(_listRequest)return;
    BO2UNCRejoinPlan *plan=_rejoinPlan;const NSUInteger generation=_joinGeneration;
    _listRequest=[BO2UNCDirectoryRequest new];
    __weak typeof(self) weakSelf=self;
    [_listRequest start:^(NSArray<NSDictionary *> *rows,NSError *error){
        typeof(self) self=weakSelf;
        if(!self)return;
        self->_listRequest=nil;
        if(plan!=self->_rejoinPlan || generation!=self->_joinGeneration || plan.over || self->_gameEnded)return;
        const int64_t now=NowMs();
        NSDictionary *found=nil;NSInteger step;
        if(error)step=[plan stepForFailedListAt:now];
        else {
            for(NSDictionary *row in rows)if([row[@"id"] isEqual:self->_stayID]){found=row;break;}
            NSString *hard=nil;
            if(found){
                NSString *files=nil;NSURL *url=[self uncGameFiles:&files];
                if([found[@"state"] isEqual:@"lobby"] && ![self uncLobbiesEnabled])
                    hard=BO2UNCJoinUnavailableReason(found);
                else hard=url?[self uncRefusalForRow:found files:url]:files;
                if([hard hasPrefix:@"This server is full"])hard=nil;   // a full server is waited for, not given up on
            }
            step=[plan stepForRow:found lobbiesAllowed:[self uncLobbiesEnabled] hardRefusal:hard at:now];
        }
        if(step==1) {
            // The one attempt: the stay's name and PIN go to a normal join.
            NSString *pin=self->_stayPin;
            self->_stayNotice=NO;self->_rejoinPlan=nil;
            self->_quickActive=NO;self->_quickRows=nil;self->_rejoining=YES;
            [self prepareUNCJoinForRow:found name:self->_uncPlayerName pin:pin];
            self->_stayPin=nil;self->_stayID=nil;
            [self beginUNCSwitch];
        } else if(step==2) {
            NSString *name=self->_stayName?:@"the server",*why=plan.reason;
            [self clearStay];
            [self finishUNCAttempt:[NSString stringWithFormat:@"Could not rejoin %@. %@",name,why]];
        }
    }];
}
// Every half second while the game runs a UNC session: the client's state, the join's outcome, a match that dropped, the
// rejoin wait, and whether the Servers control shows.
- (void)refreshGuestDirectory {
    if (_menuRequest) return;
    BO2UNCDirectoryRequest *request=[BO2UNCDirectoryRequest new];
    _menuRequest=request;
    [request start:^(NSArray<NSDictionary *> *rows,NSError *error){
        if (self->_menuRequest!=request) return;
        self->_menuRequest=nil;
        if (![self uncRunning]) return;
        if (!error) self->_menuRows=rows;
        NSMutableString *snapshot=[NSMutableString stringWithFormat:@"I\tstatus\t%@\n",error?@"Refresh failed - retry":@"Refresh server list"];
        if (self->_steamLaunch && self->_onlineRequested) [snapshot appendString:@"A\tsteam\tonline\n"];
        NSCharacterSet *validKeys=[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_:-"].invertedSet;
        void (^append)(NSString *,NSString *,NSString *)=^(NSString *kind, NSString *key, NSString *label) {
            if (!key.length || key.length>50 || [key rangeOfCharacterFromSet:validKeys].location!=NSNotFound) return;
            NSString *line=[NSString stringWithFormat:@"%@\t%@\t%@\n",kind,key,[label stringByReplacingOccurrencesOfString:@"^" withString:@""]];
            if ([snapshot lengthOfBytesUsingEncoding:NSUTF8StringEncoding]+[line lengthOfBytesUsingEncoding:NSUTF8StringEncoding]<65536) [snapshot appendString:line];
        };
        for (NSDictionary *mode in BO2UNCFindModes(self->_menuRows))
            if ([mode[@"key"] isEqual:@"zombies"] == self->_uncZombies) append(@"P",mode[@"key"],mode[@"name"]);
        NSArray *recent=[NSUserDefaults.standardUserDefaults stringArrayForKey:@"BO2UNCRecentServerIDs"];
        for (NSDictionary *r in self->_menuRows) if ([r[@"mode"] isEqual:@"mp"]) {
            NSUInteger index=recent ? [recent indexOfObject:r[@"id"]] : NSNotFound;
            append(@"S",r[@"id"],[NSString stringWithFormat:@"%@\t%@\t%@\t%@\t%@\t%d\t%d\t%lu\t%@",r[@"state"],r[@"gametype"],r[@"players"],r[@"max"],r[@"mapname"],BO2UNCServerNeedsPIN(r),[r[@"modded"] boolValue],(unsigned long)(index==NSNotFound?0:index+1),r[@"hostname"]]);
        }
        void (*publish)(const char*)=[self gameFunction:"bo2_unc_menu_data"];
        if (publish) publish(snapshot.UTF8String);
        if (self->_findPopular) {
            self->_findPopular=NO;
            if (self->_findGeneration!=self->_joinGeneration || self->_uncBusy || ![self uncAtMenu]) return;
            if (error) [self finishUNCAttempt:@"Could not refresh the server list. Try Find Match again."];
            else [self quickJoinMode:@{@"key":@"popular",@"name":@"Multiplayer"} rows:rows name:self->_uncPlayerName];
        }
    }];
}
// STEAM in the game's main menu. A host listing that outlives the lobby is withdrawn first; this build then closes the game and
// the next opening connects to Steam before the game starts and goes straight into the same mode (askCloseForSteam:).
- (void)connectSteam {
    if (_gameEnded || _closeForSteam) { fprintf(stderr,"[steam-tap] not started: the game is closing\n"); return; }
    if (_onlineRequested) {
        fprintf(stderr,"[steam-tap] not started: already on Steam\n");
        [self steamNotice:@"Already connected to Steam."];
        return;
    }
    if (_publisher) {
        // STEAM is a main menu row, so the player has normally left the lobby already, but the listing outlives it until its own deadline
        // (9 s after the last lobby report, 2 minutes while a match loads). A tap in that window used to be refused and looked dead.
        const uint32_t state=ClientState(_game,!_uncZombies),party=HostedParty(_game,_uncZombies);
        const BOOL stillHosting=state==10 || _hostPlaying || (party&3)==3;
        fprintf(stderr,"[steam-tap] a host listing is up: state=%u party=%u playing=%d -> %s\n",state,party,_hostPlaying,
                stillHosting?"still hosting, not started":"the lobby was left, withdrawing the listing now");
        if (stillHosting) { [self steamNotice:@"You are hosting a lobby. Leave it first, then choose STEAM again."]; return; }
        [self endUNCMatch];   // sends bye to the directory before the game closes
    }
    if (_uncBusy) { fprintf(stderr,"[steam-tap] not started: a join is running\n"); [self steamNotice:@"A join is running. Cancel it, then choose STEAM again."]; return; }
    if (self.presentedViewController) { fprintf(stderr,"[steam-tap] not started: another screen is open\n"); return; }
    if (![BO2SteamSignIn accountName].length) {
        fprintf(stderr,"[steam-tap] sign in first\n");
        if (_guestMenu) [self finishUNCAttempt:@"Sign in, then choose STEAM again."];
        [BO2SteamSignIn presentFromViewController:self];
        return;
    }
    [self askCloseForSteam:nil];
}
// A short line over the game (the UNC notice), for a tap that cannot start anything.
- (void)steamNotice:(NSString *)text {
    [self showUNCNotice:text cancellable:NO];
    const NSUInteger generation=_joinGeneration;__weak typeof(self) weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        typeof(self) self=weakSelf;
        if(self && generation==self->_joinGeneration && !self->_uncBusy)[self clearUNCNotice];
    });
}
// STEAM remembers the mode and closes the game; the next opening connects before the game starts and goes straight into that
// mode (viewDidAppear:).
- (void)askCloseForSteam:(NSString *)reason {
    NSString *mode=_uncZombies?@"zms":@"mps";
    UIAlertController *ask=[UIAlertController alertControllerWithTitle:@"Connect to Steam?"
        message:[NSString stringWithFormat:@"%@The game has to close first. Open it again and it will connect to Steam and go straight to %@.",
                 reason?[reason stringByAppendingString:@" "]:@"",Modes()[mode]]
        preferredStyle:UIAlertControllerStyleAlert];
    [ask addAction:[UIAlertAction actionWithTitle:@"Not Now" style:UIAlertActionStyleCancel handler:nil]];
    [ask addAction:[UIAlertAction actionWithTitle:@"Close Game" style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action){ [self closeForSteam:mode]; }]];
    [self presentViewController:ask animated:YES completion:nil];
}
- (void)closeForSteam:(NSString *)mode {
    if (_closeForSteam || _gameEnded) return;
    _closeForSteam=YES;
    [NSUserDefaults.standardUserDefaults setObject:@{@"mode":mode,@"at":NSDate.date} forKey:@"BO2SteamNextStart"];
    [NSUserDefaults.standardUserDefaults synchronize];
    fprintf(stderr,"[steam-start] closing %s to reconnect with Steam\n",mode.UTF8String);
    EndRunLog();   // a chosen close, not a crash: the game's quit ends the process itself
    // The game's own quit saves its settings. Close anyway if it has not returned in time.
    void (*queue)(const char *)=[self gameFunction:"bo2_cmd_queue"];
    if (queue) queue("quit");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)((queue?6:0)*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        fprintf(stderr,"[steam-start] closed without waiting for the game\n");
        BO2RL_End(@"restart-for-steam");
        fflush(stderr);
        _exit(0);
    });
}
- (void)handleGuestMenu {
    bool (*take)(char *,size_t)=[self gameFunction:"bo2_unc_menu_action"];
    char buffer[80];
    if (!take || !take(buffer,sizeof(buffer))) return;
    NSString *command=[NSString stringWithUTF8String:buffer];
    // STEAM is always answered: take() has already removed the tap, so a quiet return here would look like a dead button.
    if ([command isEqual:@"bo2_unc_steam"]) {
        fprintf(stderr,"[steam-tap] received: busy=%d atMenu=%d presented=%d online=%d\n",
                _uncBusy,[self uncAtMenu],self.presentedViewController!=nil,_onlineRequested);
        [self connectSteam];
        return;
    }
    if (_uncBusy || ![self uncAtMenu] || self.presentedViewController) return;
    NSString *setupPrefix=@"bo2_unc_find setup:";
    if ([command hasPrefix:setupPrefix]) {
        [self presentUNCHostSetup:[command substringFromIndex:setupPrefix.length]];
        return;
    }
    NSString *createPrefix=@"bo2_unc_find host:";
    if ([command hasPrefix:createPrefix]) {
        [self receiveUNCParty:[command substringFromIndex:createPrefix.length]];
        return;
    }
    if(_publisher)return;
    if ([command isEqual:@"bo2_unc_refresh"]) { [self refreshGuestDirectory]; return; }
    if ([command isEqual:@"bo2_unc_find popular"]) {
        _findPopular=YES;
        _findGeneration=_joinGeneration;
        [self refreshGuestDirectory];
        return;
    }
    for (NSDictionary *r in _menuRows) {
        if (![command isEqual:[@"bo2_unc_join " stringByAppendingString:r[@"id"]]]) continue;
        if (BO2UNCServerNeedsPIN(r)) [self askUNCPin:r[@"hostname"] submit:^(NSString *pin){[self joinUNCServer:r name:self->_uncPlayerName pin:pin];} cancel:^{}];
        else [self joinUNCServer:r name:_uncPlayerName pin:nil];
        return;
    }
    for (NSDictionary *mode in BO2UNCFindModes(_menuRows))
        if ([command isEqual:[@"bo2_unc_find " stringByAppendingString:mode[@"key"]]]) { [self quickJoinMode:mode rows:_menuRows name:_uncPlayerName]; return; }
    [self finishUNCAttempt:@"This entry has changed. Refresh the server list."];
}
- (void)uncTick {
    if(![self uncRunning]){return;}
    if (_guestMenu) [self handleGuestMenu];
    if (_publisher){[self tickUNCParty];return;}
    bool (*takeBrowserRequest)(void)=[self gameFunction:"bo2_unc_take_browser_request"];
    if(takeBrowserRequest && takeBrowserRequest() && !self.presentedViewController)[self browseUNC];
    const uint32_t previousState=_lastState;
    const uint32_t state=ClientState(_game,!_uncZombies);
    if(state!=_lastState){fprintf(stderr,"[unc-flow] client state %u -> %u\n",_lastState,state);_lastState=state;}
    const BO2UNCPhase phase=BO2UNCClientPhase(state);
    const NSInteger route=[self uncRouteOpen];
    if(route!=_lastRoute){fprintf(stderr,"[unc-flow] route %s\n",route<0?"unknown":route?"open":"closed");_lastRoute=route;}
    const int64_t now=NowMs();
    if(_inLobby && phase==BO2UNCPhaseActive && route==1 && _stayID.length) {
        _inLobby=NO;
        _matchWatch=[BO2UNCMatchWatch new];[_matchWatch beginAt:now];
        _logMark=RunLogSize();
    }
    if(_joinWatch.active) {
        if (phase==BO2UNCPhaseMenu && BO2UNCClientPhase(previousState)==BO2UNCPhaseConnecting) {
            const unsigned long long end=RunLogSize();
            const unsigned long long from=MAX(_joinLogStart,end>131072?end-131072:0);
            if ([RunLogSince(from) containsString:@"Com_ERROR: EXE_SERVERISFULL"]) {
                [_joinWatch cancel];
                [self uncConnectionFailed:@"The server filled up before the match started."];
                return;
            }
        }
        const NSInteger outcome=[_joinWatch tickPhase:phase at:now routeOpen:route];
        if(outcome==1)[self uncJoined];
        else if(outcome==2)[self uncConnectionFailed:_joinWatch.reason];
    } else if(_matchWatch.watching) {
        const int64_t lasted=[_matchWatch tickPhase:phase at:now routeOpen:route];
        if(lasted>=0)[self matchDropped:lasted];
    }
    if(_rejoinPlan && !_rejoinPlan.over && [_rejoinPlan dueAt:now])[self pollRejoinList];
    [self updateServersChip];
}
// Asks for a private UNC server's PIN over the running game. The PIN goes only to submit: it is not stored, logged or
// shown in the alert text, and the field is cleared when read. Malformed input asks again without sending anything.
- (void)askUNCPin:(NSString *)message submit:(void (^)(NSString *pin))submit cancel:(void (^)(void))cancel {
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"Private UNC Server" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field){
        field.placeholder=@"4-digit PIN";field.secureTextEntry=YES;field.keyboardType=UIKeyboardTypeNumberPad;
        field.autocorrectionType=UITextAutocorrectionTypeNo;field.autocapitalizationType=UITextAutocapitalizationTypeNone;
        field.spellCheckingType=UITextSpellCheckingTypeNo;field.accessibilityIdentifier=@"unc-pin";
    }];
    __weak UIAlertController *weakAlert=alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action){cancel();}]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Join" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        UITextField *field=weakAlert.textFields.firstObject;
        NSString *pin=[field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];field.text=nil;
        if(!BO2UNCPinValid(pin)){[self askUNCPin:@"A PIN is exactly 4 digits. Enter it again." submit:submit cancel:cancel];return;}
        submit(pin);
    }]];
    UIViewController *top=self;
    while(top.presentedViewController)top=top.presentedViewController;
    [top presentViewController:alert animated:YES completion:nil];
}
// A lobby join has no single moment of success: the notice goes when the host accepts, and the join can still end later
// (failed, timed out, host lost, left). Poll its outcome (the transport keeps the deadlines) and say why when it did not work.
- (void)watchUNCLobby:(int (*)(char *,size_t))poll generation:(NSUInteger)generation {
    if(_gameEnded || generation!=_joinGeneration)return;
    char reason[200]="";
    int state=poll(reason,sizeof reason);
    // The frontend pumps console commands even when it is not polling game packets.
    if(state!=2){
        void (*queue)(const char*)=[self gameFunction:"bo2_cmd_queue"];
        if(queue)queue("bo2_unc_party_tick");
    }
    if(state==3){[self uncConnectionFailed:[NSString stringWithFormat:@"The lobby join ended: %s",reason]];return;}
    if(state==0 || state==4){
        // Left or cancelled: nothing more to report (a leave started by the player already cleaned up).
        if(_uncBusy){_uncBusy=NO;_quickActive=NO;[self clearUNCNotice];}
        return;
    }
    // Accepted: the notice goes, but keep watching, so a host that is lost later is reported too.
    if(state==2){if(_uncBusy)[self uncJoined];}
    else [self showUNCNotice:@"Joining UNC lobby..." cancellable:YES];
    __weak typeof(self) weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{[weakSelf watchUNCLobby:poll generation:generation];});
}
// A direct match route can be dead on arrival: a player on the host's own network is given the host's public address,
// which a router without NAT loopback never delivers. The transport counts the game's unanswered probes; once the direct
// way has failed it hands out the single relay fallback (a duplicate of the route's socket, held for this request).
// The relay is asked for on that socket, with the PIN again for a private server, every gate of the first resolve
// applies again (inside the session), and the transport is then redirected: the game keeps talking to the host's
// address and is not reconnected. Whatever happens, there is no second fallback. The PIN is kept only until the
// request leaves, and is never logged. Every step belongs to its join's generation.
- (void)watchUNCRelayRoute:(int (*)(void))begin ready:(bool (*)(const char *,uint16_t))ready failed:(void (*)(void))failed
                       lobby:(BOOL)lobby map:(NSString *)map checksum:(NSString *)checksum generation:(NSUInteger)generation {
    if(_gameEnded || generation!=_joinGeneration)return;
    int descriptor=begin();
    if(descriptor==-2){_uncPin=nil;return;}   // the host answered directly, the fallback was taken, or the join ended
    if(descriptor<0) {
        __weak typeof(self) weakSelf=self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            [weakSelf watchUNCRelayRoute:begin ready:ready failed:failed lobby:lobby map:map checksum:checksum generation:generation];
        });
        return;
    }
    NSString *pin=_uncPin;_uncPin=nil;
    fprintf(stderr,"[unc-session] direct route got no reply, trying relay\n");
    if(_uncBusy)[self showUNCNotice:@"The direct route did not answer; trying the relay..." cancellable:YES];
    _uncSession=[BO2UNCSession new];
    [_uncSession resolveServer:_uncServerID mode:_uncDirectoryMode pin:pin relay:YES reuseSocket:descriptor
        completion:^(BO2UNCRoute *route,NSError *failure){
        if(self->_gameEnded || generation!=self->_joinGeneration)return;
        self->_uncSession=nil;
        NSString *problem=nil;
        if(!route)problem=failure.localizedDescription?:@"No relay route was found.";
        else if(!route.relay || route.lobby!=lobby)problem=@"The UNC relay answer was not usable.";
        // The game was started for one map and one wire format; a relay answer for another is not this join.
        else if((!lobby && ![route.serverInfo[@"mapname"] isEqual:map]) || ![route.serverInfo[@"netfieldchk"] isEqual:checksum])
            problem=@"The server changed while the relay was being requested. Refresh the list and retry.";
        if(problem){
            if(failure.code==BO2UNCErrorRateLimited){self->_quickActive=NO;self->_quickRows=nil;}
            failed();   // the direct route carries on alone; nothing is tried again
            fprintf(stderr,"[unc-session] relay fallback did not work\n");
            [self uncConnectionFailed:[NSString stringWithFormat:@"The direct route did not answer, and the relay could not be used. %@",problem]];
            return;
        }
        if(!ready(route.host.UTF8String,route.port)){
            fprintf(stderr,"[unc-session] relay fallback did not work: the join had ended\n");return;
        }
        fprintf(stderr,"[unc-session] relay route installed; waiting for the host\n");
        if(self->_uncBusy)[self showUNCNotice:[self uncJoinNotice] cancellable:YES];
    }];
}
// The join sequence, the same for the first join of a launch and for every later one: resolve a route to the chosen
// server (asking for its PIN when it refuses one), then hand it to the game's transport and queue the connect. Called
// once the game is at its menu. The generation says which join this is; nothing here acts for an older one.
- (void)runUNCJoin:(NSUInteger)generation {
    void *handle=_game;NSURL *game=_gameFiles;
    bool (*uncStart)(int,const char*,uint16_t)=dlsym(handle,"bo2_unc_start");
    bool (*compat)(uint32_t)=dlsym(handle,"bo2_unc_set_netfield_checksum");
    bool (*map)(const char*,const char*)=dlsym(handle,_uncZombies ? "bo2_unc_set_zombies_map" : "bo2_unc_set_map");
    bool (*joinLobby)(int,const char*,uint16_t)=dlsym(handle,"bo2_unc_join_lobby");
    int (*lobbyPoll)(char*,size_t)=dlsym(handle,"bo2_unc_lobby_poll");
    // The relay fallback exports are optional: a runtime without them joins directly only, as before.
    bool (*watchDirect)(bool)=dlsym(handle,"bo2_unc_watch_direct");
    int (*relayBegin)(void)=dlsym(handle,"bo2_unc_relay_begin");
    bool (*relayReady)(const char*,uint16_t)=dlsym(handle,"bo2_unc_relay_ready");
    void (*relayFailed)(void)=dlsym(handle,"bo2_unc_relay_failed");
    void (*uncStop)(void)=dlsym(handle,"bo2_unc_stop");
    void (*queue)(const char*)=dlsym(handle,"bo2_cmd_queue");
    if(!uncStart || !compat || !map || !queue){[self uncConnectionFailed:@"This runtime does not support UNC joins for this game mode."];return;}
    // A route left over from an earlier join would make every call below refuse; the client is at its menu, so end it.
    if(uncStop)uncStop();
    [_joinWatch cancel];
    fprintf(stderr,"[unc-session] game loaded, finding a route to the server\n");
    // The PIN chosen in the list is used for the first request only; a refused PIN is asked for again below.
    NSString *firstPin=_uncPin;_uncPin=nil;   // attempt() keeps the PIN of the request in flight in _uncPin
    // Resolve after startup, so the route's NAT socket stays fresh. Nothing reaches the game until a route is
    // ready, so a refused PIN can ask again over the running game and start a new request.
    __block void (^attempt)(NSString *)=nil;
    attempt=^(NSString *pin){
    if(self->_gameEnded || generation!=self->_joinGeneration){attempt=nil;return;}
    const BOOL sentPIN=pin.length>0;   // not the PIN itself: the completion below must not keep it
    // Held until the join, and its relay fallback, is over: the fallback asks again for a private server.
    self->_uncPin=sentPIN?[pin copy]:nil;
    self->_uncSession=[BO2UNCSession new];
    [self->_uncSession resolveServer:self->_uncServerID mode:self->_uncDirectoryMode pin:pin relay:NO
        completion:^(BO2UNCRoute *route,NSError *failure){
        if(self->_gameEnded || generation!=self->_joinGeneration){attempt=nil;return;}
        self->_uncSession=nil;
        if(!route) {
            self->_uncPin=nil;   // a PIN asked for again is stored by the next attempt
            // A wrong PIN, or a server that turned out to be private, may be asked again; the player decides. A search
            // never stops to ask (it moves on to the next server). A PIN lock-out, or a PIN refused as missing after one
            // was sent, is final.
            if(failure.code==BO2UNCErrorRateLimited){self->_quickActive=NO;self->_quickRows=nil;}
            const BOOL ask=!self->_quickActive && (failure.code==BO2UNCErrorPINWrong || (failure.code==BO2UNCErrorPINRequired && !sentPIN));
            if(ask) {
                [self askUNCPin:failure.localizedDescription submit:^(NSString *entered){if(attempt)attempt(entered);}
                    cancel:^{attempt=nil;[self uncConnectionFailed:@"PIN entry was cancelled, so the join was not made."];}];
                return;
            }
            attempt=nil;
            [self uncConnectionFailed:failure.localizedDescription?:@"No route to the server was found."];return;
        }
        attempt=nil;   // a route is ready: no further PIN attempts
        // Every early return below must leave no PIN behind: it is put back only for the relay watch at the end.
        NSString *relayPin=self->_uncPin;self->_uncPin=nil;
        if(self->_rejoining && self->_rejoinLobbyOnly && !route.lobby) {
            [self uncConnectionFailed:@"The server has already left its lobby."];return;
        }
        fprintf(stderr,"[unc-session] %s route ready, map %s, format %s\n",route.relay?"relay":"direct",
            [route.serverInfo[@"mapname"] description].UTF8String?:"",[route.serverInfo[@"netfieldchk"] description].UTF8String?:"");
        if(!route.lobby && !BO2UNCHasMapFiles(game,route.serverInfo[@"mapname"],route.serverInfo[@"mode"])) {
            [self uncConnectionFailed:@"The server's current map is not installed."];return;
        }
        NSString *checksum=route.serverInfo[@"netfieldchk"];
        self->_uncLobby=route.lobby;
        if(route.lobby) {
            // The host is in its lobby: join its party (the guest runs the prober), no map notification.
            if(![self uncLobbiesEnabled] || !joinLobby || !lobbyPoll){[self uncConnectionFailed:@"This runtime cannot join a UNC lobby yet."];return;}
            if(![@[@"1437611153",@"71093125"] containsObject:checksum?:@""] ||
               !compat(checksum.intValue) || !joinLobby(route.socketFD,route.host.UTF8String,route.port)) {
                [self uncConnectionFailed:@"This server's connection format is not supported."];return;
            }
            fprintf(stderr,"[unc-session] lobby join requested\n");
            self->_joinPin=relayPin;
            [self watchUNCLobby:lobbyPoll generation:generation];
        } else {
            if(![@[@"1437611153",@"71093125"] containsObject:checksum?:@""] ||
               !compat(checksum.intValue) || !map([route.serverInfo[@"mapname"] UTF8String],[route.serverInfo[@"gametype"] UTF8String]) ||
               !uncStart(route.socketFD,route.host.UTF8String,route.port)) {
                [self uncConnectionFailed:@"This server's connection format is not supported."];return;
            }
            NSString *command=[NSString stringWithFormat:@"connect %@:%u",route.host,(unsigned)route.port];
            self->_joinLogStart=RunLogSize();
            QueueConnect(handle,queue,command,!self->_uncZombies,0);
            fprintf(stderr,"[unc-session] connect queued\n");
            // The join has worked when the client is in the match: watch its connection state. A runtime without the state
            // word cannot tell, so the notice just goes, as it always did.
            self->_joinPin=relayPin.length?[relayPin copy]:nil;
            if(ClientState(handle,!self->_uncZombies)!=UINT32_MAX) {
                self->_joinWatch=[BO2UNCJoinWatch new];[self->_joinWatch beginAt:NowMs()];
                if(self->_uncBusy)[self showUNCNotice:[[self uncJoinNotice] stringByAppendingString:@" Connecting to the server."] cancellable:YES];
            } else [self uncJoined];
        }
        // A direct route whose host never answers (usually one on the player's own network) falls back to the relay once.
        if(!route.relay && !(watchDirect && relayBegin && relayReady && relayFailed))
            fprintf(stderr,"[unc-session] this runtime has no relay fallback: direct route only\n");
        if(!route.relay && watchDirect && relayBegin && relayReady && relayFailed && watchDirect(route.punchAcknowledged)) {
            self->_uncPin=relayPin;
            [self watchUNCRelayRoute:relayBegin ready:relayReady failed:relayFailed
                lobby:route.lobby map:route.serverInfo[@"mapname"] checksum:route.serverInfo[@"netfieldchk"] generation:generation];
        }
    }];
    };
    attempt(firstPin);
}
- (void)pickServer {
    if (_checking || _started || _installer) return;
    UIAlertController *list = [UIAlertController alertControllerWithTitle:@"Join Private Server"
        message:nil preferredStyle:UIAlertControllerStyleAlert];
    for (NSString *mode in @[@"mps", @"zms"]) {
        if (!Modes()[mode]) continue;
        NSString *title = [mode isEqualToString:@"mps"] ? @"Aftermath · Multiplayer" : @"TranZit · Zombies";
        [list addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
            UIAlertController *edit = [UIAlertController alertControllerWithTitle:title
                message:@"Enter the private serverâ€™s IPv4 address and port." preferredStyle:UIAlertControllerStyleAlert];
            [edit addTextFieldWithConfigurationHandler:^(UITextField *field){
                field.text = [self savedAddress:mode];
                field.placeholder = @"address:port";
                field.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
                field.autocorrectionType = UITextAutocorrectionTypeNo;
            }];
            [edit addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
            [edit addAction:[UIAlertAction actionWithTitle:@"Join" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
                [self join:mode address:edit.textFields.firstObject.text];
            }]];
            [self presentViewController:edit animated:YES completion:nil];
        }]];
    }
    [list addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:list animated:YES completion:nil];
}
- (void)join:(NSString *)mode address:(NSString *)input {
    if (_checking || _started || _installer) return;
    _uncServerID=nil;_uncPlayerName=nil;_uncPin=nil;_uncLobby=NO;
    NSArray<NSString *> *parts = [[input stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet] componentsSeparatedByString:@":"];
    struct in_addr ip;
    NSString *portText = parts.lastObject;
    NSInteger port = portText.integerValue;
    if (parts.count != 2 || inet_pton(AF_INET,parts.firstObject.UTF8String,&ip) != 1 ||
        port < 1 || port > 65535 || ![[NSString stringWithFormat:@"%ld",(long)port] isEqual:portText]) {
        _status.text = @"Enter an IPv4 address and a port from 1 to 65535.";
        return;
    }
    _checking = YES;
    _status.text = @"Checking the private serverâ€¦";
    NSLog(@"Checking private %@ server",Modes()[mode]);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        int fd = socket(AF_INET,SOCK_DGRAM,0);
        struct sockaddr_in peer = {.sin_len=sizeof(peer),.sin_family=AF_INET,.sin_addr=ip,.sin_port=htons((uint16_t)port)};
        NSString *nonce = NSUUID.UUID.UUIDString;
        NSMutableData *query = [NSMutableData dataWithBytes:"\xff\xff\xff\xff" length:4];
        [query appendData:[[NSString stringWithFormat:@"getinfo %@",nonce] dataUsingEncoding:NSASCIIStringEncoding]];
        NSDictionary *info=nil;
        BOOL wired=NO;
        if (fd >= 0 && !connect(fd,(struct sockaddr *)&peer,sizeof(peer))) {
            struct timeval timeout = {.tv_sec=1};
            setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));
            for (int i=0; i<6 && !info; i++) {
                if (send(fd,query.bytes,query.length,0)<0) { usleep(250000); continue; }
                char buffer[8192];
                ssize_t n=recv(fd,buffer,sizeof(buffer),0);
                if (n>0) info=ServerInfo(buffer,(size_t)n,nonce);
            }
        }
        if (!info) {
            int netError=errno;
            struct ifaddrs *list=NULL;
            BOOL wifi=NO;
            if (!getifaddrs(&list)) {
                for (struct ifaddrs *it=list; it; it=it->ifa_next)
                    if (it->ifa_addr && it->ifa_addr->sa_family==AF_INET && !strcmp(it->ifa_name,"en0")) wifi=YES;
                freeifaddrs(list);
            }
            NSLog(@"Private UDP query failed: error %d, Wi-Fi IPv4 available=%d",netError,wifi);
        }
        if (fd>=0) close(fd);
        if (!info && [parts.firstObject isEqual:[NSBundle.mainBundle objectForInfoDictionaryKey:@"BO2PrivateServer"]]
            && (port==24985 || port==24988)) {
            dispatch_async(dispatch_get_main_queue(),^{self->_status.text=@"Checking the Mac USB connectionâ€¦";});
            info=WiredServerInfo((uint16_t)port,nonce);
            wired=info!=nil;
        }
        BOOL mp=[mode isEqualToString:@"mps"];
        BOOL compatible=[info[@"sessionmode"] isEqual:mp?@"0":@"1"] && [info[@"protocol"] isEqual:mp?@"2091":@"2089"] &&
                        [info[@"isInGame"] isEqual:@"1"];
        if (info) NSLog(@"Private server answered over %@, compatible=%d",wired?@"USB":@"Wi-Fi",compatible);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_checking = NO;
            if (!info) { self->_status.text=@"Server did not answer. Check Wi-Fi and Local Network access, or connect to the Mac with USB and try again."; return; }
            if (!compatible) { self->_status.text=@"The server is not running a compatible match for this mode."; return; }
            [NSUserDefaults.standardUserDefaults setObject:[parts componentsJoinedByString:@":"] forKey:[@"BO2Server." stringByAppendingString:mode]];
            self->_server=parts.firstObject;
            self->_port=(uint16_t)port;
            self->_wired=wired;
            [self start:mode];
        });
    });
}
#include "UNCMatchMenu.inc"
- (void)choose:(UIButton *)sender {
    if (_checking || _started || _installer || self.presentedViewController) return;
    _customContent=nil;
    _uncServerID=nil;_uncPlayerName=nil;_uncPin=nil;_uncLobby=NO;
    _server=nil;
    NSString *mode = sender.accessibilityIdentifier;
    // Without files for this mode (or with several sets and none chosen) the Game Files screen opens, and the
    // choice goes on by itself once the files are there.
    __weak ModePicker *weakSelf = self;
    if (![self gameFolderForMode:mode retry:^{ [weakSelf choose:sender]; }]) return;
    if ([mode isEqual:@"sps"]) {
        [self startLocal:mode];
        return;
    }
    UIAlertController *menu=[UIAlertController alertControllerWithTitle:Modes()[mode] message:nil
        preferredStyle:UIAlertControllerStyleActionSheet];
    menu.popoverPresentationController.sourceView=sender;
    menu.popoverPresentationController.sourceRect=sender.bounds;
    [menu addAction:[UIAlertAction actionWithTitle:@"Play Online with Steam" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        if ([BO2SteamSignIn accountName].length) [self startSteam:mode online:YES];
        else [self steamAccount];
    }]];
    if ([[NSBundle.mainBundle objectForInfoDictionaryKey:@"BO2UNCJoiningEnabled"] boolValue])
        [menu addAction:[UIAlertAction actionWithTitle:@"UNC Servers / Find Match" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
            if (![BO2SteamSignIn accountName].length && ![NSBundle.mainBundle URLForResource:@"SteamOwnership" withExtension:@"plist"]) {
                [self steamAccount];
                return;
            }
            [self clearStay];
            [self presentUNCList:nil selectedMode:[mode isEqual:@"zms"] ? @"zm" : @"mp"];
        }]];

    [menu addAction:[UIAlertAction actionWithTitle:@"Local Play" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        [self startLocal:mode];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:menu animated:YES completion:nil];
}
// A build with an ownership receipt starts local play from it. A build without one has no
// account of its own, so local play also runs on the signed-in Steam session, which checks ownership.
- (void)startLocal:(NSString *)mode {
    _onlineRequested=NO;
    if ([NSBundle.mainBundle URLForResource:@"SteamOwnership" withExtension:@"plist"]) [self start:mode];
    else if ([BO2SteamSignIn accountName].length) [self startSteam:mode online:NO];
    else [self steamAccount];
}
- (void)steamInstall {
    if(_installer || _started || _checking) return;
    // A second tap pauses a running download; finished parts are kept.
    if(BO2GameDownload.running){ [BO2GameDownload cancel]; return; }
    NSString *origin=[NSBundle.mainBundle objectForInfoDictionaryKey:@"GameLibraryOrigin"];
    UIAlertController *menu=[UIAlertController alertControllerWithTitle:@"Game Files"
        message:@"Game files live in Files > On My iPhone > BlackOpsII > GameFiles, one folder per set. Choose which set to use, or download the game from Steam."
        preferredStyle:UIAlertControllerStyleAlert];
    [menu addAction:[UIAlertAction actionWithTitle:@"Game File Sets" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        dispatch_async(dispatch_get_main_queue(),^{ [self presentGameFilesForMode:nil sentence:[self gameFilesSentence] retry:nil]; });
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Download from Steam" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){ [self steamDownload]; }]];
    [self addModActionsToMenu:menu];
    if([origin isKindOfClass:NSString.class] && origin.length)
        [menu addAction:[UIAlertAction actionWithTitle:@"Private Library" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){ [self libraryInstall]; }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:menu animated:YES completion:nil];
}
// One sentence for the Game Files screen opened without a mode waiting: which modes have files on this iPhone.
- (NSString *)gameFilesSentence {
    NSMutableArray *built=[NSMutableArray array];
    for(NSString *mode in @[@"sps",@"mps",@"zms"])if(Modes()[mode])[built addObject:mode];
    NSMutableArray *names=[NSMutableArray array];
    for(NSString *mode in BO2ReadyModes(built))[names addObject:Modes()[mode]];
    return names.count?[NSString stringWithFormat:@"The game files are on this iPhone and ready for %@.",[names componentsJoinedByString:@", "]]
                      :@"The game files are not on this iPhone yet.";
}
- (void)gameFilesChip {
    if (self.presentedViewController) return;
    [self steamInstall];   // a download in progress is paused by this tap, as before
}
// The mode's game folder, or nil after the Game Files screen was opened with one sentence about what is missing.
- (NSURL *)gameFolderForMode:(NSString *)mode retry:(void (^)(void))retry {
    NSError *problem=nil;
    NSURL *folder=GameDirectoryForMode(mode,&problem);
    if (folder) return folder;
    _status.text=problem.localizedDescription;
    if ([problem.domain isEqual:@"BO2Files"]) [self presentGameFilesForMode:mode sentence:problem.localizedDescription retry:retry];
    return nil;
}
// The Game Files screen. mode != nil: that mode was chosen and its files are missing; the screen watches the folder and the
// game starts as soon as the files are there (a copy from a PC) or when the in-app download ends.
- (void)presentGameFilesForMode:(NSString *)mode sentence:(NSString *)sentence retry:(void (^)(void))retry {
    if(_installer || _started || _checking || self.presentedViewController) return;
    BO2GameFilesController *screen=[BO2GameFilesController new];
    screen.message=sentence;
    screen.pendingMode=mode;
    screen.probe=^BO2FilesChoice *{ return BO2ChooseAppGameFiles(mode); };
    NSMutableArray *built=[NSMutableArray array];
    for(NSString *m in @[@"sps",@"mps",@"zms"])if(Modes()[m])[built addObject:m];
    screen.modes=built;
    screen.modalPresentationStyle=UIModalPresentationFullScreen;
    _filesMode=mode;
    _filesRetry=retry;
    __weak ModePicker *weak=self;
    screen.onAction=^(NSString *action){
        ModePicker *picker=weak;
        if(!picker)return;
        if([action isEqual:@"download"]) [picker downloadInApp];
        else if([action isEqual:@"ready"]){
            void (^go)(void)=picker->_filesRetry;
            picker->_filesRetry=nil;
            if(go)go();
        } else picker->_filesRetry=nil;   // closed
    };
    [self presentViewController:screen animated:YES completion:nil];
}
// Download in the App: signed in it starts at once; signed out it opens the sign-in and starts when the sign-in is done.
- (void)downloadInApp {
    if(_installer || _started || _checking || BO2GameDownload.running) return;
    if(![BO2SteamSignIn accountName].length){
        _downloadAskedAt=NSDate.timeIntervalSinceReferenceDate;
        _status.text=@"Sign in to Steam to download the game files.";
        [BO2SteamSignIn presentFromViewController:self];
        return;
    }
    _downloadAskedAt=0;
    // The sign-in sheet may still be closing: an alert cannot be presented over it, so start without the question then.
    if(self.presentedViewController) [self beginSteamDownload];
    else [self steamDownload];
}
// The download ended (finished, paused or failed): when the mode that was waiting has its files now, it starts.
- (void)downloadEnded {
    void (^go)(void)=_filesRetry;
    if(!go || _started || _checking || self.presentedViewController) return;
    if(!BO2GameDownload.lastRunSucceeded) return;   // paused or failed: a paused run can leave files at full size with holes
    NSError *problem=nil;
    if(!GameDirectoryForMode(_filesMode,&problem)) return;   // paused or failed: the message stays on screen
    _filesRetry=nil;
    go();
}
- (void)showMods {
    if (_installer || _started || _checking || self.presentedViewController) return;
    [self presentModsScreen];
}
// IMPORT-2: the Mods screen (touch and controller); its actions come back here after it is dismissed.
- (void)presentModsScreen {
    NSError *problem = nil;
    BO2ModsController *mods = [BO2ModsController new];
    mods.base = GameDirectory(&problem);   // nil without game files: then only imported maps are listed
    mods.multiplayer = Modes()[@"mps"] != nil;
    mods.scriptMods = Modes()[@"zms"] != nil;
    mods.zombies = Modes()[@"zms"] && [[NSBundle.mainBundle objectForInfoDictionaryKey:@"BO2HijackedMapEnabled"] boolValue];
    mods.modalPresentationStyle = UIModalPresentationFullScreen;
    __weak typeof(self) weak = self;
    mods.onAction = ^(NSString *action, BO2CustomMap *map) {
        ModePicker *picker = weak;
        if (!picker) return;
        if ([action isEqual:@"play"] && map) { picker->_pendingZombiesMap = map; [picker offerHijackedPerk:nil]; }
        else [picker pickLocalContent:[action hasPrefix:@"import-"] ? [@"custom-map-" stringByAppendingString:[action substringFromIndex:7]] : action];
    };
    [self presentViewController:mods animated:YES completion:nil];
}
- (void)addModActionsToMenu:(UIAlertController *)menu {
    if(Modes()[@"mps"] || Modes()[@"zms"])[menu addAction:[UIAlertAction actionWithTitle:@"Mods and Custom Maps" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        dispatch_async(dispatch_get_main_queue(),^{ if(!self.presentedViewController)[self presentModsScreen]; });
    }]];
}
- (void)pickLocalContent:(NSString *)purpose {
    if(![purpose isEqual:@"hijacked-perk"])_pendingZombiesMap=nil;
    NSString *type=[purpose hasSuffix:@"folder"]?@"public.folder":[purpose isEqual:@"custom-map-zip"]?@"public.zip-archive":@"public.data";
    NSArray *types=@[type];   // one type per picker: the folder picker is the phone-proven one
    UIDocumentPickerViewController *picker=[[UIDocumentPickerViewController alloc] initWithDocumentTypes:types inMode:UIDocumentPickerModeOpen];
    picker.restorationIdentifier=purpose;
    picker.delegate=self;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)launchCustomContent:(BO2LocalContent *)content {
    _pendingZombiesMap=nil;
    _onlineRequested=NO;_server=nil;_uncServerID=nil;_uncPin=nil;
    _customContent=content;
    [self startLocal:content.usesZombies?@"zms":@"mps"];
}
- (void)offerHijackedPerk:(NSString *)message {
    UIAlertController *choice=[UIAlertController alertControllerWithTitle:[_pendingZombiesMap isKindOfClass:BO2CustomMap.class] ? [NSString stringWithFormat:@"%@ Zombies",((BO2CustomMap *)_pendingZombiesMap).title] : @"Zombies"
        message:message?:@"Play the imported map with its original rules, or select Perk_Limit_Removed-compiled.gsc."
        preferredStyle:UIAlertControllerStyleAlert];
    [choice addAction:[UIAlertAction actionWithTitle:@"Play Map" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        [self launchCustomContent:[BO2LocalContent zombiesMap:self->_pendingZombiesMap withPerk:nil]];
    }]];
    [choice addAction:[UIAlertAction actionWithTitle:@"Choose Perk Script and Play" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        [self pickLocalContent:@"hijacked-perk"];
    }]];
    [choice addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action){
        self->_pendingZombiesMap=nil;
    }]];
    [self presentViewController:choice animated:YES completion:nil];
}
- (void)showMapImportProgress:(NSProgress *)progress {
    UIView *overlay = [UIView new];
    overlay.translatesAutoresizingMaskIntoConstraints = NO;
    overlay.accessibilityViewIsModal = YES;
    overlay.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.9];
    [self.view addSubview:overlay];
    _mapImportOverlay = overlay;

    UILabel *title = [UILabel new];
    title.text = @"Importing map";
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    title.textColor = UIColor.whiteColor;
    UILabel *detail = [UILabel new];
    detail.text = @"Reading package…";
    detail.accessibilityIdentifier = @"map-import-bytes";
    detail.textColor = UIColor.whiteColor;
    detail.textAlignment = NSTextAlignmentCenter;
    UIProgressView *bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    bar.accessibilityIdentifier = @"map-import-progress";
    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    [cancel setTitle:@"Cancel Import" forState:UIControlStateNormal];
    cancel.accessibilityIdentifier = @"map-import-cancel";
    [cancel addAction:[UIAction actionWithHandler:^(UIAction *action) {
        [progress cancel];
        ((UIButton *)action.sender).enabled = NO;
        detail.text = @"Cancelling…";
    }] forControlEvents:UIControlEventTouchUpInside];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[title, bar, detail, cancel]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [overlay addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [overlay.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [overlay.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [overlay.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [overlay.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [stack.centerXAnchor constraintEqualToAnchor:overlay.safeAreaLayoutGuide.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:overlay.safeAreaLayoutGuide.centerYAnchor],
        [bar.widthAnchor constraintEqualToConstant:220],
        [cancel.heightAnchor constraintGreaterThanOrEqualToConstant:44]
    ]];
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, title);
    NSByteCountFormatter *formatter = [NSByteCountFormatter new];
    formatter.countStyle = NSByteCountFormatterCountStyleFile;
    _mapImportTimer = [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
        int64_t total = progress.totalUnitCount;
        if (total <= 0 || progress.cancelled) return;
        int64_t done = progress.completedUnitCount;
        bar.progress = (float)((double)done / total);
        detail.text = [NSString stringWithFormat:@"%@ of %@ · %.0f%%", [formatter stringFromByteCount:done],
                       [formatter stringFromByteCount:total], floor(100.0 * done / total)];
    }];
}
- (void)hideMapImportProgress {
    [_mapImportTimer invalidate];
    _mapImportTimer = nil;
    [_mapImportOverlay removeFromSuperview];
    _mapImportOverlay = nil;
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    if([controller.restorationIdentifier hasPrefix:@"custom-map"] || [controller.restorationIdentifier hasPrefix:@"script-mod"]){dispatch_async(dispatch_get_main_queue(),^{if(!self.presentedViewController)[self presentModsScreen];});return;}
    if(_pendingZombiesMap)[self dismissViewControllerAnimated:YES completion:^{[self offerHijackedPerk:nil];}];
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *folder=urls.firstObject;
    if(!folder || _started || _checking)return;
    NSString *purpose=controller.restorationIdentifier;
    _checking=YES;_status.text=@"Reading custom game content…";
    NSProgress *mapProgress = [purpose hasPrefix:@"custom-map"] ? [NSProgress discreteProgressWithTotalUnitCount:-1] : nil;
    NSFileCoordinator *reader = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    if (mapProgress) {
        mapProgress.cancellationHandler = ^{ [reader cancel]; };
        [self showMapImportProgress:mapProgress];
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        BOOL scoped=[folder startAccessingSecurityScopedResource];
        __block BO2LocalContent *content=nil;
        __block id<BO2LocalZombiesMap> map=nil;
        __block BO2ScriptMod *mod=nil;
        __block NSError *failure=nil;
        NSError *coordination=nil;
        [reader coordinateReadingItemAtURL:folder options:0 error:&coordination byAccessor:^(NSURL *url){
            if([purpose hasPrefix:@"script-mod"]) { mod=[BO2ScriptMod importFromURL:url error:&failure]; return; }
            if([purpose hasPrefix:@"custom-map"]) {
                map=[BO2CustomMap importFromURL:url progress:mapProgress error:&failure];
                return;
            }
            content=[purpose isEqual:@"multiplayer-folder"]?[BO2LocalContent readFolder:url error:&failure]:[BO2LocalContent readZombiesScript:url error:&failure];
        }];
        if(scoped)[folder stopAccessingSecurityScopedResource];
        dispatch_async(dispatch_get_main_queue(),^{
            self->_checking=NO;
            if (mapProgress) {
                mapProgress.cancellationHandler = nil;
                [self hideMapImportProgress];
                if (!map && mapProgress.cancelled) {
                    self->_status.text = @"Map import cancelled.";
                    [self presentModsScreen];
                    return;
                }
            }
            if(mod) { self->_status.text=[NSString stringWithFormat:@"%@ imported.",mod.name]; [self presentModsScreen]; return; }
            if(map){
                BO2CustomMap *imported=(BO2CustomMap *)map;
                self->_status.text=[NSString stringWithFormat:@"%@ imported.",imported.title];
                [self presentModsScreen];
                return;
            }
            if([purpose hasPrefix:@"custom-map"] || [purpose hasPrefix:@"script-mod"]){
                NSString *reason=(failure?:coordination).localizedDescription?:@"Could not read the selection.";
                self->_status.text=reason;
                UIAlertController *problem=[UIAlertController alertControllerWithTitle:[purpose hasPrefix:@"script-mod"] ? @"Could not import the script mod" : @"Could not import the map" message:reason preferredStyle:UIAlertControllerStyleAlert];
                [problem addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a){[self presentModsScreen];}]];
                [self presentViewController:problem animated:YES completion:nil];
                return;
            }
            if(!content){
                NSString *reason=(failure?:coordination).localizedDescription?:@"Could not read the selected content.";
                self->_status.text=reason;
                if(self->_pendingZombiesMap)[self offerHijackedPerk:reason];
                return;
            }
            if(self->_pendingZombiesMap)content=[BO2LocalContent zombiesMap:self->_pendingZombiesMap withPerk:content];
            [self launchCustomContent:content];
        });
    });
}
- (void)steamDownload {
    if(_installer || _started || _checking || BO2GameDownload.running) return;
    // Installed files are checked on a copy and any that differ from Steam's are replaced, so ask first.
    if(![BO2SteamDownloadFolder() checkResourceIsReachableAndReturnError:nil]){ [self beginSteamDownload]; return; }
    UIAlertController *ask=[UIAlertController alertControllerWithTitle:@"Check game files with Steam?"
        message:@"Download missing DLC owned by your signed-in Steam account and check existing game files. Files that already match are kept; files that differ from Steam's copy are replaced."
        preferredStyle:UIAlertControllerStyleAlert];
    [ask addAction:[UIAlertAction actionWithTitle:@"Check and Repair" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){ [self beginSteamDownload]; }]];
    [ask addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ask animated:YES completion:nil];
}
- (void)beginSteamDownload {
    if(_installer || _started || _checking || BO2GameDownload.running) return;
    __weak ModePicker *weakSelf=self;
    [BO2GameDownload startWithStatus:^(NSString *text,BOOL done){
        ModePicker *picker=weakSelf;
        if(!picker)return;
        picker->_status.text=text;
        if(done)[picker downloadEnded];
    }];
}
- (void)libraryInstall {
    if(_installer || _started || _checking || BO2GameDownload.running) return;
    _installer=[SteamInstaller new];
    _installer.window=self.view.window;
    __weak ModePicker *weakSelf=self;
    _installer.status=^(NSString *text,BOOL done){
        ModePicker *picker=weakSelf;
        if(!picker)return;
        picker->_status.text=text;
        if(done)picker->_installer=nil;
    };
    [_installer begin];
}
- (void)updateSteamAccount:(NSNotification *)notification {
    // Show only whether a session exists. The account name stays off the screen.
    BOOL signedIn = [BO2SteamSignIn accountName].length > 0;
    if (signedIn && _downloadAskedAt > 0) {
        BOOL fresh = NSDate.timeIntervalSinceReferenceDate - _downloadAskedAt < 900;
        _downloadAskedAt = 0;
        if (fresh) dispatch_async(dispatch_get_main_queue(), ^{ [self downloadInApp]; });
    }
    _steamAccount.configuration = signedIn
        ? ChipLook(@"Steam · Signed in", @"checkmark.circle.fill", [UIColor colorWithRed:0.45 green:0.85 blue:0.5 alpha:1])
        : ChipLook(@"Sign in to Steam", @"person.crop.circle", nil);
}
- (void)steamAccount {
    if (_installer || _started || _checking) return;
    [BO2SteamSignIn presentFromViewController:self];
}
- (void)steamLibrary {
    if (_installer || _started || _checking) return;
    [BO2SteamSignIn presentLibraryFromViewController:self];
}
- (void)steamLibraryPlay:(NSNotification *)notification {
    NSString *mode=notification.userInfo[@"mode"];
    if (![mode isKindOfClass:NSString.class] || !Modes()[mode]) return;
    [self startSteam:mode];
}
- (void)finishSteamLaunch {
    [_steamLaunch finish];
    _steamLaunch = nil;
}
- (void)startSteam:(NSString *)mode {
    if (_installer || _started || _checking || !Modes()[mode]) return;
    _uncServerID=nil;_uncPlayerName=nil;_uncPin=nil;_uncLobby=NO;
    [self startSteam:mode online:NO];
}
- (void)startSteam:(NSString *)mode online:(BOOL)online {
    if (_installer || _started || _checking || !Modes()[mode]) return;
    if (BO2GameDownload.running) { _status.text=@"Game files are still downloading. Tap Game Files to pause."; return; }
    __weak ModePicker *weakSelf = self;
    NSURL *assets = [self gameFolderForMode:mode retry:^{ [weakSelf startSteam:mode online:online]; }];
    if (!assets) return;
    NSURL *receiptURL = [NSBundle.mainBundle URLForResource:@"SteamOwnership" withExtension:@"plist"];
    NSDictionary *receipt = receiptURL ? [NSDictionary dictionaryWithContentsOfURL:receiptURL] : nil;
    _checking = YES;
    _server = nil;
    _status.text = @"Connecting to Steamâ€¦";
    [BO2SteamRuntime prepareMode:mode assets:assets legacySteamID:[receipt[@"account"] unsignedLongLongValue]
        completion:^(BO2SteamLaunch *launch, NSError *failure) {
            self->_checking = NO;
            if (!launch) {

                self->_status.text = failure.localizedDescription;
                NSLog(@"[steam-runtime] preparation failed");
                return;
            }
            self->_steamLaunch = launch;
            self->_onlineRequested = online;
            [self start:mode];
            if (!self->_started) [self finishSteamLaunch];
        }];
}
- (void)start:(NSString *)mode {
    if (_installer || _started || !Modes()[mode]) return;
    if (BO2GameDownload.running) { _status.text=@"Game files are still downloading. Tap Game Files to pause."; return; }
    NSError *error = nil;
    if (!_steamLaunch) {
        __weak ModePicker *weakSelf = self;
        if (![self gameFolderForMode:mode retry:^{ [weakSelf start:mode]; }]) return;
    }
    NSURL *game = _steamLaunch ? [NSURL fileURLWithPath:_steamLaunch.gameDirectory isDirectory:YES] : GameDirectoryForMode(mode, &error);

    BO2LocalContent *content=_customContent;
    _customContent=nil;
    if(content && game) {
        if(_server || _uncServerID || _onlineRequested || ![mode isEqual:content.usesZombies?@"zms":@"mps"]) {
            _status.text=@"Custom content requires local play in its selected mode.";return;
        }
        game=[content gameRootWithBase:game error:&error];
    }
    if (!game) { _status.text = error.localizedDescription; return; }
    NSURL *sections = [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:
        [NSString stringWithFormat:@"Modes/%@/%@",mode,_server ? @"pluto_pe_sections.bin" : @"pe_sections.bin"]];
    if (![sections checkResourceIsReachableAndReturnError:&error]) { _status.text = error.localizedDescription; return; }
    // BO2_LOCAL_ZM_HIJACKED belongs to the Hijacked import: set for it, cleared for everything else, so a stale value from
    // an earlier start in this process cannot leak. A value the app was LAUNCHED with (simulator test runner:
    // SIMCTL_CHILD_BO2_LOCAL_ZM_HIJACKED, which the old unconditional unsetenv removed before the runtime read it) is
    // remembered on the first start and put back instead of being cleared. A phone launch carries none, so nothing changes.
    static char *launchedHijackedFlag = NULL;
    static dispatch_once_t launchedHijackedOnce;
    dispatch_once(&launchedHijackedOnce, ^{ const char *v = getenv("BO2_LOCAL_ZM_HIJACKED"); if (v) launchedHijackedFlag = strdup(v); });
    if (launchedHijackedFlag) setenv("BO2_LOCAL_ZM_HIJACKED",launchedHijackedFlag,1);
    else unsetenv("BO2_LOCAL_ZM_HIJACKED");
    // IMPORT-2: the loading-screen labels of an imported map (Hijacked too) come from BO2_LOCAL_LABELS="<map>=<Title>". A value the
    // app was launched with (simulator runner) is remembered and put back for starts without an imported map.
    static char *launchedLabels = NULL;
    static dispatch_once_t launchedLabelsOnce;
    dispatch_once(&launchedLabelsOnce, ^{ const char *v = getenv("BO2_LOCAL_LABELS"); if (v) launchedLabels = strdup(v); });
    if ([mode isEqualToString:@"zms"] && [content.zombiesMap isKindOfClass:BO2CustomMap.class])
        setenv("BO2_LOCAL_LABELS",[(BO2CustomMap *)content.zombiesMap labelSpec].UTF8String,1);
    else if (launchedLabels)
        setenv("BO2_LOCAL_LABELS",launchedLabels,1);
    else
        unsetenv("BO2_LOCAL_LABELS");
    setenv("BO2_GAME_DIR",game.fileSystemRepresentation,1);
    ConfigureRuntime(mode);
    BOOL assist = !_server && ([mode isEqualToString:@"mps"] || [mode isEqualToString:@"zms"]);
    setenv("BO2_CONTROLLER_ASSIST", assist ? "1" : "0", 1);
    if (setenv("BO2_DW_TRANSPORT","local",1)) { _status.text=@"Could not configure game networking."; return; }
    if (chdir(game.fileSystemRepresentation)) { _status.text=@"Could not open the game directory."; return; }
    NSURL *library = [NSBundle.mainBundle.privateFrameworksURL URLByAppendingPathComponent:
        [NSString stringWithFormat:@"%@.framework/%@",mode,mode]];
    void *handle = dlopen(library.fileSystemRepresentation, RTLD_NOW|RTLD_LOCAL);
    if (!handle) { _status.text = [NSString stringWithUTF8String:dlerror()]; return; }
    // The runtime fixed its root when the mode loaded; later lookups (Steam switch, UNC, mods) keep this set.
    if (!gPinnedGameDirectory) gPinnedGameDirectory = GameDirectoryForMode(mode, NULL);
    // A Zombies runtime without the hand-registration entries (bo2_zm_prepare_hijacked_*) loads the imported map's own
    // unsigned fastfiles (UnsignedZone.cpp) and takes its compiled gameplay scripts by name from BO2_LOCAL_SCRIPTS.
    const BOOL hijackedMap=[content.zombiesMap isKindOfClass:BO2CustomMap.class];
    const BOOL nativeHijacked=hijackedMap && !dlsym(handle,"bo2_zm_prepare_hijacked_bank");
    if(nativeHijacked)   // IMPORT-2: scripts and the entity file come from the map's own files; the app carries none
        fprintf(stderr,"[hijacked] native map load %s, no script bundle\n",((BO2CustomMap *)content.zombiesMap).name.UTF8String);
    void (*mapQueue)(const char*)=content.zombiesMap?dlsym(handle,"bo2_cmd_queue"):NULL;
    const char *(*mapStatus)(void)=content.zombiesMap?dlsym(handle,"bo2_zm_hijacked_status"):NULL;
    if(content.zombiesMap && (!mapQueue || (!mapStatus && !nativeHijacked) || !content.zombiesMap.startCommands.count)){
        _status.text=@"This Zombies runtime could not start the custom map.";return;
    }
    UIView *(*makeSurface)(CGRect) = (UIView *(*)(CGRect))dlsym(handle,"bo2_ios_create_surface");
    int (*entry)(const char *) = (int (*)(const char *))dlsym(handle,"bo2_ios_start");
    if (!makeSurface || !entry) { _status.text=@"Game entry point missing."; return; }
    if (_steamLaunch && ![_steamLaunch installInHandle:handle]) {
        _status.text = @"This game build does not support Steam sessions yet.";
        NSLog(@"[steam-runtime] provider ABI unavailable");
        return;
    }
    if (_steamLaunch) NSLog(@"[steam-runtime] provider installed before guest entry");
    BOOL fixture=NO, official=_onlineRequested && ([mode isEqualToString:@"mps"] || [mode isEqualToString:@"zms"]);
    // A diagnostic launch can give the stock Local lobby an unlisted LAN
    // socket. Only endpoints named by this launch can exchange guest packets.
    NSArray<NSString *> *arguments=NSProcessInfo.processInfo.arguments;
    BOOL hostLAN=[arguments containsObject:@"-BO2UNCHostBind"] || [arguments containsObject:@"-BO2UNCHostPeers"];

#if TARGET_OS_SIMULATOR
    fixture=[NSProcessInfo.processInfo.arguments containsObject:@"-BO2TransportFixturePort"];
    official |= [mode isEqualToString:@"mps"] && [NSProcessInfo.processInfo.arguments containsObject:@"-BO2ProbeOfficialMP"];
#endif
    if(content && (hostLAN || fixture || official)){_status.text=@"Custom content requires local play.";return;}
    [BO2ScriptMod configureForLocalZombies:[mode isEqual:@"zms"] && !official && !hostLAN && !fixture && !_server && !_uncServerID];
    if(content.zombiesPerk) {
        bool (*preparePerk)(const uint8_t *,size_t)=dlsym(handle,"bo2_zm_prepare_local_perk");
        if(!preparePerk || !preparePerk(content.zombiesPerk.bytes,content.zombiesPerk.length)){
            _status.text=@"This Zombies framework could not register the selected perk script.";return;
        }
    } else if(content && !content.usesZombies) {
        void (*publish)(const char *)=dlsym(handle,"bo2_unc_menu_data");
        if(!publish || !PrepareGuestFrontend(handle)){_status.text=@"This build needs the custom Local Multiplayer menu.";return;}
        NSMutableString *settings=[NSMutableString stringWithString:@"A\tcustom\tlocal\n"];
        for(NSString *rule in content.rules) {
            NSArray *parts=[rule componentsSeparatedByString:@" "];
            [settings appendFormat:@"R\t%@\t%@\n",parts[1],parts[2]];
        }
        if(content.mapName)[settings appendFormat:@"M\tmap\t%@\n",content.mapName];
        publish(settings.UTF8String);
    }
    if(hostLAN && (_uncServerID || _server || official || fixture || [mode isEqual:@"sps"])){
        _status.text=@"Choose Local Multiplayer or Zombies for the unlisted LAN host.";return;
    }
    if (_steamLaunch && (fixture || official)) {
        bool (*enableAccount)(void)=dlsym(handle,"bo2_dw_enable_account_transport");
        if (!enableAccount || !enableAccount()) {
            _status.text=@"Game networking requires an active Steam session."; return;
        }
        if (fixture) {
            NSInteger port=[NSUserDefaults.standardUserDefaults integerForKey:@"BO2TransportFixturePort"];
            bool (*configureFixture)(uint16_t)=dlsym(handle,"bo2_dw_set_loopback_fixture");
            if (port<1 || port>UINT16_MAX || !configureFixture || !configureFixture((uint16_t)port)) {
                _status.text=@"Could not start the local networking test."; return;
            }
            NSLog(@"[steam-runtime] loopback fixture configured");
        }
        if (setenv("BO2_DW_TRANSPORT","online",1)) { _status.text=@"Could not select game networking."; return; }
    }
    if (_server) {
        bool (*transport)(const char*,uint16_t,bool)=dlsym(handle,"bo2_pluto_start");
        void (*queue)(const char*)=dlsym(handle,"bo2_cmd_queue");
        void (*post)(uint32_t,uint32_t,uint32_t)=dlsym(handle,"ios_game_event");
        if (!queue || !post || !transport || !transport(_server.UTF8String,_port,_wired)) {
            _status.text=@"Could not start the private server connection."; return;
        }
        BOOL mp=[mode isEqualToString:@"mps"];
        NSTimeInterval connectDelay=Delay(@"BO2ConnectDelay",65);
        NSTimeInterval keyDelay=MIN(Delay(@"BO2MenuKeyDelay",30),connectDelay-5);
        if (mp) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(keyDelay*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            post(0x100,13,1);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,120*NSEC_PER_MSEC),dispatch_get_main_queue(),^{post(0x101,13,0xc0000001);});
        });
        NSString *command=[NSString stringWithFormat:@"connect %@:%u",_server,(unsigned)_port];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(connectDelay*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            QueueConnect(handle,queue,command,mp,2);
        });
    }
    BOOL zombiesUNC = [mode isEqual:@"zms"] && dlsym(handle,"bo2_unc_set_zombies_map") != NULL;
    if(!content && !hostLAN && (_uncServerID || (!_server && ([mode isEqual:@"mps"] || (zombiesUNC && !official)) && [[NSBundle.mainBundle objectForInfoDictionaryKey:@"BO2UNCJoiningEnabled"] boolValue]))) {
        // The exports the join needs (looked up again for every join, in runUNCJoin).
        bool (*uncStart)(int,const char*,uint16_t)=dlsym(handle,"bo2_unc_start");
        bool (*compat)(uint32_t)=dlsym(handle,"bo2_unc_set_netfield_checksum");
        bool (*map)(const char*,const char*)=dlsym(handle,"bo2_unc_set_map");
        void (*queue)(const char*)=dlsym(handle,"bo2_cmd_queue");
        void (*post)(uint32_t,uint32_t,uint32_t)=dlsym(handle,"ios_game_event");
        if((![mode isEqual:@"mps"] && !zombiesUNC) || !uncStart || !compat || !map || !queue || !post) {
            _uncPin=nil;_status.text=@"This runtime does not support UNC joins for this game mode.";return;
        }
        _uncZombies=zombiesUNC;
        _game=handle;_gameFiles=game;_uncRun=YES;_uncBusy=(_uncServerID!=nil);_inLobby=NO;_deliberateLeave=NO;
        bool (*prepareMenu)(const uint8_t *,size_t)=dlsym(handle,"bo2_unc_menu_prepare");
        NSURL *options=[NSBundle.mainBundle URLForResource:@"optionssettings" withExtension:@"luac" subdirectory:@"UNC/ui"];
        NSData *chunk=options?[NSData dataWithContentsOfURL:options]:nil;
        if(!zombiesUNC && prepareMenu && chunk && !prepareMenu(chunk.bytes,chunk.length))
            fprintf(stderr,"[unc-menu] incompatible options bytecode\n");
        _guestMenu=!zombiesUNC && PrepareGuestFrontend(handle);
        void (*publish)(const char *)=dlsym(handle,"bo2_unc_menu_data");
        if (_guestMenu && publish && _steamLaunch && official) publish("I\tstatus\tREFRESH\nA\tsteam\tonline\n");
        if (!_uncPlayerName.length) {
            NSString *name=[NSUserDefaults.standardUserDefaults stringForKey:@"BO2UNCPlayerName"];
            if (!BO2UNCPlayerNameValid(name)) name=_steamLaunch.personaName;
            _uncPlayerName=BO2UNCPlayerNameValid(name)?name:@"iOS Player";
        }
        const NSUInteger generation=++_joinGeneration;
        // On the test phone the title screen is up about 3 seconds after launch and the menu
        // takes about 11 seconds to load after the key press. A public match can end while this
        // waits, so the connect is queued early and runs when the menu has loaded. The key press
        // belongs to this first start only: later joins run with the game already at its menu.
        NSTimeInterval delay=MAX(15.0,UNCConnectDelay());
        _frontendReadyAt=NowMs()+(int64_t)(delay*1000);
        if (_uncServerID) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(MIN(4,UNCConnectDelay()-5)*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            if(!self->_started || self->_gameEnded)return;
            post(0x100,13,1);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,120*NSEC_PER_MSEC),dispatch_get_main_queue(),^{post(0x101,13,0xc0000001);});
        });
        if (_uncServerID) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            if(!self->_started || self->_gameEnded || generation!=self->_joinGeneration)return;
            [self runUNCJoin:generation];
        });
    }
    void (*stopHostLAN)(void)=NULL;
    if([mode isEqual:@"zms"] && !_server && !official){
        bool (*prepareReady)(const uint8_t *,size_t)=dlsym(handle,"bo2_zm_ready_prepare");
        NSURL *resource=[NSBundle.mainBundle URLForResource:@"zombie_ready" withExtension:@"luac" subdirectory:@"UNC/ui"];
        NSData *chunk=resource?[NSData dataWithContentsOfURL:resource]:nil;
        if(prepareReady && chunk && !prepareReady(chunk.bytes,chunk.length))
            fprintf(stderr,"[unc-host] incompatible Zombies ready menu bytecode\n");
    }
    id hostBackgroundObserver=nil;
    if(hostLAN){
        bool (*openHost)(const char *,const char *)=dlsym(handle,"bo2_unc_host_lan_open");
        stopHostLAN=dlsym(handle,"bo2_unc_host_lan_stop");
        NSUInteger bindIndex=[arguments indexOfObject:@"-BO2UNCHostBind"],peerIndex=[arguments indexOfObject:@"-BO2UNCHostPeers"];
        if(!openHost || !stopHostLAN ||
           bindIndex==NSNotFound || peerIndex==NSNotFound || bindIndex+1>=arguments.count || peerIndex+1>=arguments.count ||
           !openHost(arguments[bindIndex+1].UTF8String,arguments[peerIndex+1].UTF8String)){
            _status.text=@"Could not open the unlisted LAN host. Check the local bind address and peer ports.";
            return;
        }
        hostBackgroundObserver=[NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){stopHostLAN();}];
    }
    if (hijackedMap && !nativeHijacked) {
        NSURL *mainZone=[(BO2CustomMap *)content.zombiesMap decodedZoneNamed:@"zm_hijacked"];
        NSURL *entities=[game URLByAppendingPathComponent:@"mods/zm_hijacked/maps/mp/zm_hijacked.d3dbsp"];
        NSData *text=[NSData dataWithContentsOfURL:entities options:0 error:&error];
        bool (*loadEntities)(const char *,const uint8_t *,size_t)=dlsym(handle,"bo2_zm_prepare_hijacked_entities");
        if (!text || !loadEntities || !loadEntities(mainZone.fileSystemRepresentation,text.bytes,text.length)) {
            _status.text=error.localizedDescription ?: @"Could not prepare the Hijacked spawn entities.";
            return;
        }
        NSURL *scripts=[NSBundle.mainBundle URLForResource:@"HijackedScripts" withExtension:nil];
        NSURL *navigation=[NSBundle.mainBundle URLForResource:@"HijackedNavigation" withExtension:@"bin"];
        NSURL *assets=[NSBundle.mainBundle URLForResource:@"HijackedAssets" withExtension:@"bin"];
        if (assets) {
            NSData *package=[NSData dataWithContentsOfURL:assets options:NSDataReadingMappedIfSafe error:&error];
            bool (*loadAssets)(const uint8_t *,size_t)=dlsym(handle,"bo2_zm_prepare_hijacked_assets");
            if (!package || !loadAssets || !loadAssets(package.bytes,package.length)) {
                _status.text=error.localizedDescription ?: @"Could not prepare Hijacked map assets.";
                return;
            }
        }
        if (navigation) {
            NSData *graph=[NSData dataWithContentsOfURL:navigation options:0 error:&error];
            bool (*loadNavigation)(const uint8_t *,size_t)=dlsym(handle,"bo2_zm_prepare_hijacked_navigation");
            if (!graph || !loadNavigation || !loadNavigation(graph.bytes,graph.length)) {
                _status.text=error.localizedDescription ?: @"Could not prepare Hijacked navigation.";
                return;
            }
        }
        if (scripts) {
            bool (*loadScripts)(const char *)=dlsym(handle,"bo2_zm_prepare_hijacked_scripts");
            if (!loadScripts || !loadScripts(scripts.fileSystemRepresentation)) {
                _status.text=@"Could not prepare the Hijacked gameplay scripts.";
                return;
            }
        }
        NSURL *localized=[(BO2CustomMap *)content.zombiesMap decodedZoneNamed:@"en_zm_hijacked"];
        NSData *bank=[NSData dataWithContentsOfURL:localized options:NSDataReadingMappedIfSafe error:&error];
        bool (*prepare)(const uint8_t *,size_t)=dlsym(handle,"bo2_zm_prepare_hijacked_bank");
        if (!bank || !prepare || !prepare(bank.bytes,bank.length)) {
            _status.text=error.localizedDescription ?: @"Could not prepare the Hijacked English soundbank.";
            return;
        }
    }
    _started = YES;
    _runningLocalContent=content;
    [_launcherPadTimer invalidate];
    _launcherPadTimer = nil;
    _launcherPad = nil;
    _gameEnded = NO;
    if (_steamLaunch.personaName.length) setenv("BO2_NAME",_steamLaunch.personaName.UTF8String,1);
    if (_uncPlayerName.length) setenv("BO2_NAME",_uncPlayerName.UTF8String,1);
    if (_steamLaunch) setenv("BO2_DW_TRACE","0",1);   // keep network payloads out of the saved log
    BeginRunLog(mode);
    BO2InstallTerminationLog();
    if(hostLAN)fprintf(stderr,"[unc-host] unlisted LAN transport ready for the stock Local lobby\n");
    fprintf(stderr, "[fps-session] build=%s mode=%s\n",
            [[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"] UTF8String], mode.UTF8String);
    LogDeviceState();
    for (NSNotificationName name in @[NSProcessInfoThermalStateDidChangeNotification,
            NSProcessInfoPowerStateDidChangeNotification, UIScreenCapturedDidChangeNotification])
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(NSNotification *note) { LogDeviceState(); }];
    UIView *surface = makeSurface(self.view.bounds);
    [self.view addSubview:surface];
    // The launcher supplies the touch controls. Frameworks built before that
    // carry their own copy, which is taken out so the two never both send input.
    for (UIView *builtIn in surface.subviews.copy)
        if ([NSStringFromClass(builtIn.class) isEqualToString:@"BO2TouchControls"]) [builtIn removeFromSuperview];
    BO2TouchOverlay *touch = [[BO2TouchOverlay alloc] initWithFrame:self.view.bounds handle:handle mode:mode];
    touch.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    if (touch) [self.view addSubview:touch];

    UIButton *startMap=nil;
    NSString *mapTitle=[content.zombiesMap isKindOfClass:BO2CustomMap.class]?((BO2CustomMap *)content.zombiesMap).title:@"Map";
    if(content.zombiesMap) {
        startMap=[UIButton buttonWithType:UIButtonTypeSystem];
        startMap.configuration=UIButtonConfiguration.filledButtonConfiguration;
        const CFTimeInterval startedAt=CACurrentMediaTime();
        startMap.enabled=NO;
        [startMap setTitle:[NSString stringWithFormat:@"Loading %@…",mapTitle] forState:UIControlStateNormal];
        NSArray<NSString *> *commands=[content.zombiesMap.startCommands copy];
        [startMap addAction:[UIAction actionWithHandler:^(UIAction *action){
            UIButton *button=(UIButton *)action.sender;
            button.enabled=NO;
            const uint32_t before=ClientState(handle,NO);
            for(NSString *command in commands)mapQueue(command.UTF8String);
            fprintf(stderr,"[hijacked] start commands queued, client state %u\n",before);
            if(!nativeHijacked || before==UINT32_MAX){[button removeFromSuperview];return;}
            __block int seconds=0;
            [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer){
                if(!button.superview){[timer invalidate];return;}
                if(ClientState(handle,NO)!=before){[button removeFromSuperview];[timer invalidate];return;}
                if(++seconds<40)return;
                [timer invalidate];   // nothing moved: the frontend probably was not ready, offer the start again
                fprintf(stderr,"[hijacked] start commands had no effect after 40 s, button re-enabled\n");
                button.enabled=YES;
                [button setTitle:[NSString stringWithFormat:@"Start %@ (retry)",mapTitle] forState:UIControlStateNormal];
            }];
        }] forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:startMap];
        [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer){
            if (!startMap.superview) { [timer invalidate]; return; }
            const char *status=mapStatus?mapStatus():(CACurrentMediaTime()-startedAt>20.0?"":NULL);
            if (!status) return;
            [timer invalidate];
            startMap.enabled=!*status;
            [startMap setTitle:*status ? [NSString stringWithUTF8String:status] : [@"Start " stringByAppendingString:mapTitle]
                      forState:UIControlStateNormal];
        }];
        startMap.translatesAutoresizingMaskIntoConstraints=NO;
        [NSLayoutConstraint activateConstraints:@[[startMap.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:6],
            [startMap.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-8]]];
    }
    if (_server) {
        UILabel *notice=[UILabel new];
        notice.text=_wired ? @"Loading private match over USBâ€¦" : @"Loading private match over Wi-Fiâ€¦";
        notice.textColor=UIColor.whiteColor;
        notice.backgroundColor=[UIColor.blackColor colorWithAlphaComponent:0.75];
        notice.font=[UIFont preferredFontForTextStyle:UIFontTextStyleCallout];
        notice.translatesAutoresizingMaskIntoConstraints=NO;
        [self.view addSubview:notice];
        [NSLayoutConstraint activateConstraints:@[
            [notice.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
            [notice.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:8]
        ]];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(Delay(@"BO2ConnectDelay",65)*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ [notice removeFromSuperview]; });
    }
    if (_uncRun) {
        // The game has to reach its menu before it can connect, and nothing else on screen says so.
        if (_uncServerID) [self showUNCNotice:[NSString stringWithFormat:@"%@ The game loads first, then connects in about %.0f seconds. Wait at the menu.",
            [self uncJoinNotice],MAX(15.0,UNCConnectDelay())] cancellable:YES];
        if (!_guestMenu) [self installServersChip];
        _lastState=0xFFFFFFFEu;_lastRoute=-2;
        _leaveCallers=[NSMutableSet setWithArray:[NSUserDefaults.standardUserDefaults arrayForKey:@"BO2UNCLeaveCallers"]?:@[]];
        __weak typeof(self) weakSelf=self;
        _monitor=[NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer){[weakSelf uncTick];}];
    }
    _menu.hidden = YES;
    // The game covers the launcher for the entire run. Drop its decoded artwork.
    _launcherPoster.image = nil;
    id pressureObserver = [NSNotificationCenter.defaultCenter
        addObserverForName:UIApplicationDidReceiveMemoryWarningNotification object:nil
        queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            fprintf(stderr, "[memory] UIKit pressure warning\n");
            BO2ReportMemory();
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                // Ask the allocator to return unused pages without disturbing live game data.
                size_t released = malloc_zone_pressure_relief(NULL, 0);
                fprintf(stderr, "[memory] allocator released %zu KiB\n", released >> 10);
                BO2ReportMemory();
                fflush(stderr);
            });
        }];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        int result = entry(sections.fileSystemRepresentation);
        if(stopHostLAN)stopHostLAN();
        if(hostBackgroundObserver)[NSNotificationCenter.defaultCenter removeObserver:hostBackgroundObserver];
        void (*uncStop)(void)=dlsym(handle,"bo2_unc_stop");
        if(uncStop)uncStop();
        if (self->_steamLaunch) NSLog(@"[steam-runtime] guest returned result=%d",result);
        EndRunLog();
        BO2RL_ModeStop(result);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_closeForSteam) { BO2RL_End(@"restart-for-steam"); _exit(0); }
            self->_gameEnded=YES;
            [self endUNCMatch];
            [self->_menuRequest cancel];self->_menuRows=nil;self->_joinPin=nil;[self->_uncSession cancel];self->_uncSession=nil;self->_uncPin=nil;
            ++self->_joinGeneration;[self->_monitor invalidate];self->_monitor=nil;
            [self clearStay];self->_uncRun=NO;self->_uncBusy=NO;self->_quickActive=NO;[self->_serversChip removeFromSuperview];[self clearUNCNotice];
            [self finishSteamLaunch];
            [touch removeFromSuperview];
            [startMap removeFromSuperview];
            self->_runningLocalContent=nil;
            [surface removeFromSuperview];
            [NSNotificationCenter.defaultCenter removeObserver:pressureObserver];
            NSURL *poster = [NSBundle.mainBundle URLForResource:@"Launcher" withExtension:@"jpg" subdirectory:@"Artwork"];
            self->_launcherPoster.image = poster ? [UIImage imageWithContentsOfFile:poster.path] : nil;
            self->_menu.hidden = NO;
            self->_status.text = [NSString stringWithFormat:@"%@ exited (%d). Reopen the app to start again.", Modes()[mode],result];
        });
    });
}
@end

@interface GameApp : UIResponder <UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation GameApp
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    BO2RL_Launch();   // this session's own log file, lifecycle, thermal state, network, heartbeat
    // One visible folder. The Steam download moves out of hidden Application Support (one rename), and a PC copy
    // put straight into GameFiles becomes the set "PC copy".
    BO2MigrateHiddenGameFiles();
    BO2MoveFlatCopyIn(BO2GameSetPlaces.app);
    // Game audio should play with the ring switch on silent, as other games do.
    [AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryPlayback error:nil];
    [AVAudioSession.sharedInstance setActive:YES error:nil];
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [ModePicker new];
    [self.window makeKeyAndVisible];
    return YES;
}
- (void)applicationDidEnterBackground:(UIApplication *)app { fflush(stderr); MarkRun(NO); }
- (void)applicationWillEnterForeground:(UIApplication *)app { if (gRunning) MarkRun(YES); }
@end
int main(int argc,char **argv) {
    @autoreleasepool { return UIApplicationMain(argc,argv,nil,NSStringFromClass(GameApp.class)); }
}
