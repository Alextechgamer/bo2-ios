#import <UIKit/UIKit.h>
#import <AVFAudio/AVFAudio.h>
#import "SteamInstaller.h"
#import "SteamSignInBridge.h"
#import "TouchOverlay.h"
#import "UNCServerBrowser.h"
#import "UNCDirectory.h"
#import "UNCSession.h"
#import "GameFileImport.h"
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

static uint32_t ClientState(void *handle, BOOL mp) {
    uint8_t **arena=dlsym(handle,"bo2_g_base");
    const uint8_t *base=arena ? *arena : NULL;
    if (!base) return UINT32_MAX;
    uint32_t value; memcpy(&value,base+(mp?0x10e9d88:0x10e7e18),sizeof(value));
    return value;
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
    if ([mode isEqualToString:@"sps"]) {
        setenv("BO2_MIP_CIBLES", "0", 1);
    } else {
        setenv("BO2_SHADER_CREE", "1", 1);
        setenv("BO2_FFOTD_TU", [mode isEqualToString:@"zms"] ? "13" : "17", 1);
    }
}

// Keep assets in their source folder, with writable players beside links.
static NSURL *GameDirectory(NSError **error) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *assets = [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"Game"];
    NSURL *support = [files URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask
                           appropriateForURL:nil create:YES error:error];
    if (!support) return nil;
    BOOL imported=[NSUserDefaults.standardUserDefaults boolForKey:@"BO2UseImportedFiles"];
    if(imported) {
        assets=BO2ImportFolder(error);
        if(!assets || !BO2ValidateImportFolder(assets,error))return nil;
    }
    if (![assets checkResourceIsReachableAndReturnError:nil]) {
        assets = [support URLByAppendingPathComponent:@"BO2GameFiles"];
        if (![assets checkResourceIsReachableAndReturnError:nil]) {
            if (error) *error = [NSError errorWithDomain:@"BO2" code:1 userInfo:@{
                NSLocalizedDescriptionKey:@"Tap Game Files to import your files or download them from Steam."
            }];
            return nil;
        }
    }
    NSArray<NSURL *> *entries = [files contentsOfDirectoryAtURL:assets includingPropertiesForKeys:nil options:0 error:error];
    if (!entries) return nil;
    NSURL *root = [support URLByAppendingPathComponent:imported?@"BO2Imported":@"BO2"];
    if (![files createDirectoryAtURL:[root URLByAppendingPathComponent:@"players"] withIntermediateDirectories:YES
                           attributes:nil error:error]) return nil;
    if(imported) {
        // Do not leave links to files removed from a previous import.
        NSArray<NSURL *> *oldLinks=[files contentsOfDirectoryAtURL:root includingPropertiesForKeys:nil options:0 error:error];
        if(!oldLinks)return nil;
        for(NSURL *oldLink in oldLinks)if([files destinationOfSymbolicLinkAtPath:oldLink.path error:nil])
            if(![files removeItemAtURL:oldLink error:error])return nil;
    }
    for (NSURL *entry in entries) {
        if ([entry.lastPathComponent.lowercaseString isEqualToString:@"players"]) continue;
        NSURL *link = [root URLByAppendingPathComponent:entry.lastPathComponent];
        // iOS may assign a fresh bundle path on update. Replace stale links only.
        NSString *old = [files destinationOfSymbolicLinkAtPath:link.path error:nil];
        if ([old isEqualToString:entry.path]) continue;
        if (old && ![files removeItemAtURL:link error:error]) return nil;
        if (![files createSymbolicLinkAtURL:link withDestinationURL:entry error:error]) return nil;
    }
    return root;
}

// Launcher buttons. A card is one game mode; a chip is a secondary action.
static UIButton *Card(NSString *title, NSString *subtitle, NSString *symbol) {
    UIButtonConfiguration *look = UIButtonConfiguration.filledButtonConfiguration;
    look.title = title;
    look.subtitle = subtitle;
    look.image = [UIImage systemImageNamed:symbol];
    look.imagePlacement = NSDirectionalRectEdgeTop;
    look.imagePadding = 14;
    look.titlePadding = 4;
    look.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
    look.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration configurationWithPointSize:34 weight:UIImageSymbolWeightSemibold];
    look.baseBackgroundColor = [UIColor colorWithWhite:0.13 alpha:1];
    look.baseForegroundColor = UIColor.whiteColor;
    look.background.cornerRadius = 18;
    look.background.strokeColor = [UIColor colorWithWhite:1 alpha:0.14];
    look.background.strokeWidth = 1;
    look.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = [UIFont systemFontOfSize:22 weight:UIFontWeightBold];
        return result;
    };
    look.subtitleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSForegroundColorAttributeName] = [UIColor colorWithWhite:1 alpha:0.6];
        return result;
    };
    return [UIButton buttonWithConfiguration:look primaryAction:nil];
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
static UIButton *Chip(NSString *title, NSString *symbol) {
    return [UIButton buttonWithConfiguration:ChipLook(title, symbol, nil) primaryAction:nil];
}

// The game writes its diagnostics to stderr, which is discarded when the app is
// opened from the Home Screen. Keep the current and previous run in Caches so a
// crash can be read afterwards. A marker file tells the next launch about it.
static NSURL *RunFile(NSString *name) {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [caches URLByAppendingPathComponent:name];
}
static BOOL PreviousRunFailed(void) {
    return [RunFile(@"run-active") checkResourceIsReachableAndReturnError:nil];
}
static BOOL gRunning;
// Leaving the app is how a session normally ends, so the marker only stays
// while the game is in the foreground.
static void MarkRun(BOOL active) {
    if (active) [NSFileManager.defaultManager createFileAtPath:RunFile(@"run-active").path contents:nil attributes:nil];
    else [NSFileManager.defaultManager removeItemAtURL:RunFile(@"run-active") error:nil];
}
static void BeginRunLog(void) {
    NSFileManager *files = NSFileManager.defaultManager;
    gRunning = YES;
    MarkRun(YES);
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
    dispatch_source_set_event_handler(flusher, ^{ fflush(stderr); });
    dispatch_resume(flusher);
}
// Heat and Low Power Mode both slow the phone down. Record them with the frame
// rates so a slow session can be told apart from a slow build.
static void LogDeviceState(void) {
    NSProcessInfo *info = NSProcessInfo.processInfo;
    fprintf(stderr, "[device] thermal=%ld lowPower=%d recording=%d\n", (long)info.thermalState,
            info.lowPowerModeEnabled, UIScreen.mainScreen.isCaptured);
}
static void EndRunLog(void) {
    fflush(stderr);
    gRunning = NO;
    MarkRun(NO);
}

@interface ModePicker : UIViewController
@end
@implementation ModePicker {
    UIStackView *_menu;
    UILabel *_status;
    SteamInstaller *_installer;
    UIButton *_steamAccount;
    BO2SteamLaunch *_steamLaunch;
    BOOL _onlineRequested;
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
    BOOL _gameEnded;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    BO2ImportFolder(nil); // Make the Files-app folder visible on first launch.
    self.view.backgroundColor = [UIColor colorWithRed:0.04 green:0.045 blue:0.055 alpha:1];
    UILabel *title = [UILabel new];
    title.attributedText = [[NSAttributedString alloc] initWithString:@"BLACK OPS II" attributes:@{
        NSKernAttributeName:@3, NSForegroundColorAttributeName:UIColor.whiteColor,
        NSFontAttributeName:[UIFont systemFontOfSize:26 weight:UIFontWeightHeavy]}];
    _steamAccount = Chip(nil, nil);
    _steamAccount.accessibilityIdentifier = @"steam-account";
    [_steamAccount addTarget:self action:@selector(steamAccount) forControlEvents:UIControlEventTouchUpInside];
    [_steamAccount setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[title, _steamAccount]];
    header.alignment = UIStackViewAlignmentCenter;

    UIStackView *modes = [UIStackView new];
    modes.distribution = UIStackViewDistributionFillEqually;
    modes.spacing = 12;
    NSDictionary *detail = @{@"sps":@[@"Story missions", @"flag.fill"],
                             @"mps":@[@"Online with Steam or local", @"person.3.fill"],
                             @"zms":@[@"Online with Steam or solo", @"bolt.heart.fill"]};
    for (NSString *mode in @[@"sps",@"mps",@"zms"]) {
        if (!Modes()[mode]) continue;
        UIButton *card = Card(Modes()[mode], detail[mode][0], detail[mode][1]);
        card.accessibilityIdentifier = mode;
        [card addTarget:self action:@selector(choose:) forControlEvents:UIControlEventTouchUpInside];
        [modes addArrangedSubview:card];
    }

    UIButton *join = Chip(@"Join Private Server", @"network");
    [join addTarget:self action:@selector(pickServer) forControlEvents:UIControlEventTouchUpInside];
    UIButton *unc = Chip(@"UNC Servers", @"list.bullet.rectangle");
    unc.accessibilityIdentifier = @"unc-servers";
    [unc addTarget:self action:@selector(browseUNC) forControlEvents:UIControlEventTouchUpInside];
    UIButton *library = Chip(@"Steam Library", @"square.grid.2x2.fill");
    library.accessibilityIdentifier = @"steam-library";
    [library addTarget:self action:@selector(steamLibrary) forControlEvents:UIControlEventTouchUpInside];
    UIButton *files = Chip(@"Game Files", @"arrow.down.circle.fill");
    [files addTarget:self action:@selector(steamInstall) forControlEvents:UIControlEventTouchUpInside];
    UIButton *fpsLog = Chip(@"Share FPS log", @"square.and.arrow.up");
    [fpsLog addTarget:self action:@selector(shareFPSLog:) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *tools = [[UIStackView alloc] initWithArrangedSubviews:@[join, unc, library, files, fpsLog]];
    tools.distribution = UIStackViewDistributionFillEqually;
    tools.spacing = 12;

    _status = [UILabel new];
    _status.textColor = [UIColor colorWithWhite:1 alpha:0.75];
    _status.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _status.textAlignment = NSTextAlignmentCenter;
    _status.numberOfLines = 2;

    _menu = [[UIStackView alloc] initWithArrangedSubviews:@[header, modes, tools, _status]];
    _menu.axis = UILayoutConstraintAxisVertical;
    _menu.spacing = 12;
    _menu.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_menu];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_menu.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [_menu.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [_menu.topAnchor constraintEqualToAnchor:safe.topAnchor constant:14],
        [_menu.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-10],
        [header.heightAnchor constraintEqualToConstant:40],
        [tools.heightAnchor constraintEqualToConstant:44],
        [_status.heightAnchor constraintEqualToConstant:32]
    ]];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateSteamAccount:)
        name:@"BO2SteamSignInDidChange" object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(steamLibraryPlay:)
        name:@"BO2SteamLibraryPlay" object:nil];
    [self updateSteamAccount:nil];
    if (PreviousRunFailed()) _status.text = @"The last session ended unexpectedly. Its log was kept for review.";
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
    NSString *steamMode = [NSUserDefaults.standardUserDefaults stringForKey:@"BO2RequestedSteamMode"];
    if (Modes()[steamMode ?: @""] && !_started && !_checking) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"BO2RequestedSteamMode"];
        [self startSteam:steamMode];
        return;
    }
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
- (NSString *)savedAddress:(NSString *)mode {
    NSString *key = [@"BO2Server." stringByAppendingString:mode];
    NSString *saved = [NSUserDefaults.standardUserDefaults stringForKey:key];
    NSString *host = [NSBundle.mainBundle objectForInfoDictionaryKey:@"BO2PrivateServer"];
    return saved ?: (host.length ? [NSString stringWithFormat:@"%@:%d",host,
                                        [mode isEqualToString:@"mps"] ? 24985 : 24988] : @"");
}
- (void)browseUNC {
    if (_checking || _started || _installer) return;
    BO2UNCServerBrowser *browser=[[BO2UNCServerBrowser alloc] initWithStyle:UITableViewStyleInsetGrouped];
    if([[NSBundle.mainBundle objectForInfoDictionaryKey:@"BO2UNCJoiningEnabled"] boolValue]) {
        __weak typeof(self) weakSelf=self;
        browser.joinServer=^(NSDictionary *server,NSString *name,NSString *pin){
            typeof(self) self=weakSelf;if(!self || self->_started || self->_checking)return;
            NSError *failure=nil;NSURL *assets=GameDirectory(&failure);
            if(!assets){self->_status.text=failure.localizedDescription;return;}
            if([server[@"state"] isEqual:@"lobby"] &&
               ![[NSBundle.mainBundle objectForInfoDictionaryKey:@"BO2UNCLobbyJoiningEnabled"] boolValue]) {
                self->_status.text=@"This build cannot join a UNC lobby yet. Choose a server that is in a match.";return;
            }
            if(!BO2UNCHasMapFiles(assets,server[@"mapname"])) {
                self->_status.text=@"This map is not installed. Import its game files or choose another server.";return;
            }
            self->_uncServerID=server[@"id"];self->_uncPlayerName=name;self->_uncPin=BO2UNCPinValid(pin)?[pin copy]:nil;
            self->_uncLobby=[server[@"state"] isEqual:@"lobby"];
            self->_server=nil;self->_onlineRequested=NO;
            [self startLocal:@"mps"];
        };
    }
    [self presentViewController:[[UINavigationController alloc] initWithRootViewController:browser] animated:YES completion:nil];
}
- (void)uncConnectionFailed:(NSString *)message {
    // The saved run log is the only record on a phone, so the reason goes there too.
    fprintf(stderr,"[unc-session] connection did not start: %s\n",message.UTF8String?:"");
    if(_gameEnded){[[self.view viewWithTag:0xB02C] removeFromSuperview];return;}
    // Keep the reason on screen as well: an alert over the running game can go unseen.
    UILabel *notice=[self.view viewWithTag:0xB02C];
    if([notice isKindOfClass:UILabel.class])
        notice.text=[NSString stringWithFormat:@"UNC join failed: %@ Close and reopen the app to pick another server.",message];
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"UNC Connection"
        message:[message stringByAppendingString:@" Reopen the app to select another server or play with Steam."]
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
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
    [self presentViewController:alert animated:YES completion:nil];
}
// A lobby join has no single moment of success: the notice goes when the host accepts, and the join can still end later
// (failed, timed out, host lost, left). Poll its outcome (the transport keeps the deadlines) and say why when it did not work.
- (void)watchUNCLobby:(int (*)(char *,size_t))poll {
    if(_gameEnded)return;
    char reason[200]="";
    int state=poll(reason,sizeof reason);
    if(state==3){[self uncConnectionFailed:[NSString stringWithFormat:@"The lobby join ended: %s",reason]];return;}
    if(state==0 || state==4){[[self.view viewWithTag:0xB02C] removeFromSuperview];return;}
    // Accepted: the notice goes, but keep watching, so a host that is lost later is reported too.
    if(state==2)[[self.view viewWithTag:0xB02C] removeFromSuperview];
    else {
        UILabel *notice=[self.view viewWithTag:0xB02C];
        if([notice isKindOfClass:UILabel.class])notice.text=@"Joining UNC lobby...";
    }
    __weak typeof(self) weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{[weakSelf watchUNCLobby:poll];});
}
// A direct match route can be dead on arrival: a player on the host's own network is given the host's public address,
// which a router without NAT loopback never delivers. The transport counts the game's unanswered probes; once the direct
// way has failed it hands out the single relay fallback (a duplicate of the route's socket, held for this request).
// The relay is asked for on that socket, with the PIN again for a private server, every gate of the first resolve
// applies again (inside the session), and the transport is then redirected: the game keeps talking to the host's
// address and is not reconnected. Whatever happens, there is no second fallback. The PIN is kept only until the
// request leaves, and is never logged.
- (void)watchUNCRelayRoute:(int (*)(void))begin ready:(bool (*)(const char *,uint16_t))ready failed:(void (*)(void))failed
                       map:(NSString *)map checksum:(NSString *)checksum {
    if(_gameEnded){_uncPin=nil;return;}
    int descriptor=begin();
    if(descriptor==-2){_uncPin=nil;return;}   // the host answered directly, the fallback was taken, or the join ended
    if(descriptor<0) {
        __weak typeof(self) weakSelf=self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            [weakSelf watchUNCRelayRoute:begin ready:ready failed:failed map:map checksum:checksum];
        });
        return;
    }
    NSString *pin=_uncPin;_uncPin=nil;
    fprintf(stderr,"[unc-session] direct route got no reply, trying relay\n");
    UILabel *notice=[self.view viewWithTag:0xB02C];
    if([notice isKindOfClass:UILabel.class])notice.text=@"The direct route did not answer; trying the relay...";
    _uncSession=[BO2UNCSession new];
    [_uncSession resolveServer:_uncServerID mode:@"mp" pin:pin relay:YES reuseSocket:descriptor
        completion:^(BO2UNCRoute *route,NSError *failure){
        self->_uncSession=nil;if(self->_gameEnded)return;
        NSString *problem=nil;
        if(!route)problem=failure.localizedDescription?:@"No relay route was found.";
        else if(!route.relay || route.lobby)problem=@"The UNC relay answer was not usable.";
        // The game was started for one map and one wire format; a relay answer for another is not this join.
        else if(![route.serverInfo[@"mapname"] isEqual:map] || ![route.serverInfo[@"netfieldchk"] isEqual:checksum])
            problem=@"The server changed while the relay was being requested. Refresh the list and retry.";
        if(problem){
            failed();   // the direct route carries on alone; nothing is tried again
            fprintf(stderr,"[unc-session] relay fallback did not work\n");
            [self uncConnectionFailed:[NSString stringWithFormat:@"The direct route did not answer, and the relay could not be used. %@",problem]];
            return;
        }
        if(!ready(route.host.UTF8String,route.port)){
            fprintf(stderr,"[unc-session] relay fallback did not work: the join had ended\n");return;
        }
        fprintf(stderr,"[unc-session] relay route installed; waiting for the host\n");
        UILabel *waiting=[self.view viewWithTag:0xB02C];
        if([waiting isKindOfClass:UILabel.class])[waiting removeFromSuperview];
    }];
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
                message:@"Enter the private server’s IPv4 address and port." preferredStyle:UIAlertControllerStyleAlert];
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
    _status.text = @"Checking the private server…";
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
            dispatch_async(dispatch_get_main_queue(),^{self->_status.text=@"Checking the Mac USB connection…";});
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
- (void)choose:(UIButton *)sender {
    if (_checking) return;
    _uncServerID=nil;_uncPlayerName=nil;_uncPin=nil;_uncLobby=NO;
    _server=nil;
    NSString *mode = sender.accessibilityIdentifier;
    if ([mode isEqualToString:@"mps"] || [mode isEqualToString:@"zms"]) {
        UIAlertController *menu=[UIAlertController alertControllerWithTitle:Modes()[mode] message:nil preferredStyle:UIAlertControllerStyleAlert];
        [menu addAction:[UIAlertAction actionWithTitle:@"Play Online with Steam" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self startSteam:mode online:YES];
        }]];
        [menu addAction:[UIAlertAction actionWithTitle:@"Play Local" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self startLocal:mode];
        }]];
        [menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:menu animated:YES completion:nil];
        return;
    }
    [self startLocal:mode];
}
// A build with an ownership receipt starts local play from it. A build without one has no
// account of its own, so local play also runs on the signed-in Steam session, which checks ownership.
- (void)startLocal:(NSString *)mode {
    if ([NSBundle.mainBundle URLForResource:@"SteamOwnership" withExtension:@"plist"]) [self start:mode];
    else [self startSteam:mode online:NO];
}
- (void)steamInstall {
    if(_installer || _started || _checking) return;
    // A second tap pauses a running download; finished parts are kept.
    if(BO2GameDownload.running){ [BO2GameDownload cancel]; return; }
    NSString *origin=[NSBundle.mainBundle objectForInfoDictionaryKey:@"GameLibraryOrigin"];
    UIAlertController *menu=[UIAlertController alertControllerWithTitle:@"Game Files"
        message:@"Import: copy your extracted game files into Files → On My iPhone → BlackOpsII → GameFiles, then choose Use Imported Files. Keep zone directly inside GameFiles."
        preferredStyle:UIAlertControllerStyleAlert];
    [menu addAction:[UIAlertAction actionWithTitle:@"Use Imported Files" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        NSError *error=nil;NSURL *folder=BO2ImportFolder(&error);
        if(!folder || !BO2ValidateImportFolder(folder,&error)){self->_status.text=error.localizedDescription;return;}
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"BO2UseImportedFiles"];
        self->_status.text=@"Imported folder selected. Choose a mode to play. Steam sign-in is still required. Complete game files are needed for that mode.";
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Use Bundled or Downloaded Files" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"BO2UseImportedFiles"];
        self->_status.text=@"Using bundled or downloaded game files.";
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Download from Steam" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){ [self steamDownload]; }]];
    if([origin isKindOfClass:NSString.class] && origin.length)
        [menu addAction:[UIAlertAction actionWithTitle:@"Private Library" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){ [self libraryInstall]; }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:menu animated:YES completion:nil];
}
- (void)steamDownload {
    if(_installer || _started || _checking || BO2GameDownload.running) return;
    // Installed files are checked in place and any that differ from Steam's are replaced, so ask first.
    NSURL *support=[NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask
                                              appropriateForURL:nil create:NO error:nil];
    if(![[support URLByAppendingPathComponent:@"BO2GameFiles"] checkResourceIsReachableAndReturnError:nil]){ [self beginSteamDownload]; return; }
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
        if(picker) picker->_status.text=text;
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
    NSError *error = nil;
    NSURL *assets = GameDirectory(&error);
    if (!assets) { _status.text = error.localizedDescription; return; }
    NSURL *receiptURL = [NSBundle.mainBundle URLForResource:@"SteamOwnership" withExtension:@"plist"];
    NSDictionary *receipt = receiptURL ? [NSDictionary dictionaryWithContentsOfURL:receiptURL] : nil;
    _checking = YES;
    _server = nil;
    _status.text = @"Connecting to Steam…";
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
    NSURL *game = _steamLaunch ? [NSURL fileURLWithPath:_steamLaunch.gameDirectory isDirectory:YES] : GameDirectory(&error);
    if (!game) { _status.text = error.localizedDescription; return; }
    NSURL *sections = [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:
        [NSString stringWithFormat:@"Modes/%@/%@",mode,_server ? @"pluto_pe_sections.bin" : @"pe_sections.bin"]];
    if (![sections checkResourceIsReachableAndReturnError:&error]) { _status.text = error.localizedDescription; return; }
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
#if TARGET_OS_SIMULATOR
    fixture=[NSProcessInfo.processInfo.arguments containsObject:@"-BO2TransportFixturePort"];
    official |= [mode isEqualToString:@"mps"] && [NSProcessInfo.processInfo.arguments containsObject:@"-BO2ProbeOfficialMP"];
#endif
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
    if(_uncServerID) {
        bool (*uncStart)(int,const char*,uint16_t)=dlsym(handle,"bo2_unc_start");
        bool (*compat)(uint32_t)=dlsym(handle,"bo2_unc_set_netfield_checksum");
        bool (*map)(const char*,const char*)=dlsym(handle,"bo2_unc_set_map");
        bool (*joinLobby)(int,const char*,uint16_t)=dlsym(handle,"bo2_unc_join_lobby");
        int (*lobbyPoll)(char*,size_t)=dlsym(handle,"bo2_unc_lobby_poll");
        // The relay fallback exports are optional: a runtime without them joins directly only, as before.
        bool (*watchDirect)(bool)=dlsym(handle,"bo2_unc_watch_direct");
        int (*relayBegin)(void)=dlsym(handle,"bo2_unc_relay_begin");
        bool (*relayReady)(const char*,uint16_t)=dlsym(handle,"bo2_unc_relay_ready");
        void (*relayFailed)(void)=dlsym(handle,"bo2_unc_relay_failed");
        void (*queue)(const char*)=dlsym(handle,"bo2_cmd_queue");
        void (*post)(uint32_t,uint32_t,uint32_t)=dlsym(handle,"ios_game_event");
        if(![mode isEqual:@"mps"] || !uncStart || !compat || !map || !queue || !post) {
            _uncPin=nil;_status.text=@"This runtime does not support UNC Multiplayer joining.";return;
        }
        // On the test phone the title screen is up about 3 seconds after launch and the menu
        // takes about 11 seconds to load after the key press. A public match can end while this
        // waits, so the connect is queued early and runs when the menu has loaded.
        NSTimeInterval delay=UNCConnectDelay();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(MIN(4,delay-5)*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            if(!self->_started || self->_gameEnded)return;
            post(0x100,13,1);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,120*NSEC_PER_MSEC),dispatch_get_main_queue(),^{post(0x101,13,0xc0000001);});
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            if(!self->_started || self->_gameEnded){self->_uncPin=nil;return;}
            fprintf(stderr,"[unc-session] game loaded, finding a route to the server\n");
            // The PIN chosen in the list is used for the first request only; a refused PIN is asked for again below.
            NSString *firstPin=self->_uncPin;self->_uncPin=nil;   // attempt() keeps the PIN of the request in flight in _uncPin
            // Resolve after startup, so the route's NAT socket stays fresh. Nothing reaches the game until a route is
            // ready, so a refused PIN can ask again over the running game and start a new request.
            __block void (^attempt)(NSString *)=nil;
            attempt=^(NSString *pin){
            if(self->_gameEnded){attempt=nil;return;}
            const BOOL sentPIN=pin.length>0;   // not the PIN itself: the completion below must not keep it
            // Held until the join, and its relay fallback, is over: the fallback asks again for a private server.
            self->_uncPin=sentPIN?[pin copy]:nil;
            self->_uncSession=[BO2UNCSession new];
            [self->_uncSession resolveServer:self->_uncServerID mode:@"mp" pin:pin relay:NO
                completion:^(BO2UNCRoute *route,NSError *failure){
                self->_uncSession=nil;if(self->_gameEnded){attempt=nil;self->_uncPin=nil;return;}
                if(!route) {
                    self->_uncPin=nil;   // a PIN asked for again is stored by the next attempt
                    // A wrong PIN, or a server that turned out to be private, may be asked again; the player decides.
                    // A PIN lock-out, or a PIN refused as missing after one was sent, is final.
                    const BOOL ask=failure.code==BO2UNCErrorPINWrong || (failure.code==BO2UNCErrorPINRequired && !sentPIN);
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
                fprintf(stderr,"[unc-session] %s route ready, map %s, format %s\n",route.relay?"relay":"direct",
                    [route.serverInfo[@"mapname"] description].UTF8String?:"",[route.serverInfo[@"netfieldchk"] description].UTF8String?:"");
                if(!BO2UNCHasMapFiles(game,route.serverInfo[@"mapname"])) {
                    [self uncConnectionFailed:@"The server's current map is not installed."];return;
                }
                NSString *checksum=route.serverInfo[@"netfieldchk"];
                if(route.lobby) {
                    // The host is in its lobby: join its party (the guest runs the prober), no map notification.
                    if(!joinLobby || !lobbyPoll){[self uncConnectionFailed:@"This runtime cannot join a UNC lobby yet."];return;}
                    // Lobby joins through a relay have not been tried: refuse them for now.
                    if(route.relay){[self uncConnectionFailed:@"Joining a UNC lobby through a relay is not supported yet."];return;}
                    if(![@[@"1437611153",@"71093125"] containsObject:checksum?:@""] ||
                       !compat(checksum.intValue) || !joinLobby(route.socketFD,route.host.UTF8String,route.port)) {
                        [self uncConnectionFailed:@"This server's connection format is not supported."];return;
                    }
                    fprintf(stderr,"[unc-session] lobby join requested\n");
                    [self watchUNCLobby:lobbyPoll];
                    return;
                }
                if(![@[@"1437611153",@"71093125"] containsObject:checksum?:@""] ||
                   !compat(checksum.intValue) || !map([route.serverInfo[@"mapname"] UTF8String],[route.serverInfo[@"gametype"] UTF8String]) ||
                   !uncStart(route.socketFD,route.host.UTF8String,route.port)) {
                    [self uncConnectionFailed:@"This server's connection format is not supported."];return;
                }
                NSString *command=[NSString stringWithFormat:@"connect %@:%u",route.host,(unsigned)route.port];
                QueueConnect(handle,queue,command,YES,0);
                fprintf(stderr,"[unc-session] connect queued\n");
                [[self.view viewWithTag:0xB02C] removeFromSuperview];
                // A direct route whose host never answers (usually one on the player's own network) falls back to the relay once.
                if(!route.relay && !(watchDirect && relayBegin && relayReady && relayFailed))
                    fprintf(stderr,"[unc-session] this runtime has no relay fallback: direct route only\n");
                if(!route.relay && watchDirect && relayBegin && relayReady && relayFailed && watchDirect(route.punchAcknowledged)) {
                    self->_uncPin=relayPin;
                    [self watchUNCRelayRoute:relayBegin ready:relayReady failed:relayFailed
                        map:route.serverInfo[@"mapname"] checksum:route.serverInfo[@"netfieldchk"]];
                }
            }];
            };
            attempt(firstPin);
        });
    }
    _started = YES;
    _gameEnded = NO;
    if (_steamLaunch.personaName.length) setenv("BO2_NAME",_steamLaunch.personaName.UTF8String,1);
    if (_uncPlayerName.length) setenv("BO2_NAME",_uncPlayerName.UTF8String,1);
    if (_steamLaunch) setenv("BO2_DW_TRACE","0",1);   // keep network payloads out of the saved log
    BeginRunLog();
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
    if (_server) {
        UILabel *notice=[UILabel new];
        notice.text=_wired ? @"Loading private match over USB…" : @"Loading private match over Wi-Fi…";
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
    if (_uncServerID) {
        // The game has to reach its menu before it can connect, and nothing else on screen says so.
        UILabel *notice=[UILabel new];
        notice.tag=0xB02C;
        notice.text=[NSString stringWithFormat:@"Joining UNC %@. The game loads first, then connects in about %.0f seconds. Wait at the menu.",_uncLobby?@"lobby":@"match",UNCConnectDelay()];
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
    _menu.hidden = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        int result = entry(sections.fileSystemRepresentation);
        void (*uncStop)(void)=dlsym(handle,"bo2_unc_stop");
        if(uncStop)uncStop();
        if (self->_steamLaunch) NSLog(@"[steam-runtime] guest returned result=%d",result);
        EndRunLog();
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_gameEnded=YES;[self->_uncSession cancel];self->_uncSession=nil;self->_uncPin=nil;
            [self finishSteamLaunch];
            [touch removeFromSuperview];
            [surface removeFromSuperview];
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
