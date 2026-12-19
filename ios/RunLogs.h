// RunLogs.h (LOGS-099): one log file per app session, kept until a size cap.
//
// Header-only like RunMemory.h, included once by FullGame.m, so the Xcode project does not change (libz is already linked).
//
//  * Documents/Logs/<date>_<time>_<version>_<build>_<mode>.log   the session's stderr (and every line added here)
//    Documents is not purged by iOS, is visible in the Files app (UIFileSharingEnabled) and is excluded from backups.
//    A finished session is gzipped to .log.gz the next time the app starts.
//  * Documents/Logs/index.tsv   one line per session: start, end, duration, version, build, mode, why it ended, sizes
//  * Documents/Logs/.state.json the running session's state (active / background / ended) for the next launch
//  * Library/Caches/last-run.log and previous-run.log stay as HARD LINKS to the current / previous session file, so
//    the old readers (RunLogSize, RunLogSince, the FPS share button, pulls of Library/Caches) keep working.
//
// Lines added here carry an ISO wall-clock time:  [tag] 2026-12-14T18:31:05.123+0100 key=value ...
// They never carry passwords, tickets, tokens, account ids, PINs or packet payloads (see RLRedact).
#pragma once
#import <UIKit/UIKit.h>
#import <AVFAudio/AVFAudio.h>
#import <Network/Network.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <zlib.h>
#include <stdatomic.h>
#include <fcntl.h>
#include <dirent.h>
#include <unistd.h>
#include <limits.h>
#include <stdarg.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/sysctl.h>
#include <mach/mach.h>
#include <os/proc.h>
#include <dlfcn.h>

// ---------------------------------------------------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------------------------------------------------
static char gRLDir[PATH_MAX];            // .../Documents/Logs
static char gRLFile[PATH_MAX];           // the live log's full path (empty when stderr was not redirected)
static char gRLCaches[PATH_MAX];         // .../Library/Caches
static NSString *gRLBase;                // live log name without ".log"
static NSString *gRLMode = @"launcher";
static NSString *gRLVersion = @"0", *gRLBuild = @"0";
static NSDate *gRLStartDate;
static CFTimeInterval gRLStartUp;        // CACurrentMediaTime at launch
static NSObject *gRLLock;
static _Atomic(BOOL) gRLActive;          // stderr is our file
static _Atomic(BOOL) gRLEnded;
static _Atomic(BOOL) gRLGame;            // a game run is up: no per-touch lines
static _Atomic(BOOL) gRLGameStopped;
static BOOL gRLLinked;                   // last-run.log is a hard link to the live file
static uint64_t gRLCap = 500ull << 20;
static uint64_t gRLLiveMax = 256ull << 20;
static char gRLNet[64] = "unknown";
static NSString *(^gRLPhaseProvider)(void);
static NSString *gRLLastPhase = @"";
static double gRLThermalSecs[4];
static NSInteger gRLThermal = -1;
static CFTimeInterval gRLThermalSince;
static unsigned gRLTaps, gRLMemWarn;
static dispatch_queue_t gRLQueue;        // finalising old logs, retention, compression

static const char *const kRLThermalName[] = {"nominal", "fair", "serious", "critical"};
static const char *RLThermalName(NSInteger s) { return s >= 0 && s <= 3 ? kRLThermalName[s] : "unknown"; }

// ---------------------------------------------------------------------------------------------------------------------
// Time and text helpers
// ---------------------------------------------------------------------------------------------------------------------
static void RLStampAt(double unixTime, char out[40]) {
    time_t sec = (time_t)unixTime;
    struct tm tm;
    localtime_r(&sec, &tm);
    char a[24], z[8];
    strftime(a, sizeof a, "%Y-%m-%dT%H:%M:%S", &tm);
    strftime(z, sizeof z, "%z", &tm);
    snprintf(out, 40, "%s.%03d%s", a, (int)((unixTime - (double)sec) * 1000.0), z);
}
static void RLStamp(char out[40]) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    RLStampAt((double)tv.tv_sec + tv.tv_usec / 1e6, out);
}
static double RLUp(void) { return CACurrentMediaTime() - gRLStartUp; }

static NSRegularExpression *RLRegex(NSString *pattern) {
    return [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:nil];
}
// Text from the UI or the engine may carry something private. Take out Steam ids, long hex strings (tickets, hashes),
// e-mail addresses and anything written as secret=value. Lines are also cut to 300 characters on one line.
static NSString *RLRedact(NSString *text) {
    static NSArray<NSRegularExpression *> *rules;
    static NSArray<NSString *> *templates;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        rules = @[RLRegex(@"\\b7656119\\d{10}\\b"), RLRegex(@"\\b[0-9a-f]{24,}\\b"),
                  RLRegex(@"[\\w.+-]+@[\\w-]+\\.[\\w.-]+"),
                  RLRegex(@"\\b(token|ticket|password|passwd|pin|secret|auth|cookie|sessionid)\\b\\s*[=:]\\s*\\S+")];
        templates = @[@"<steamid>", @"<hex>", @"<email>", @"$1=<redacted>"];
    });
    NSMutableString *out = [text mutableCopy];
    for (NSUInteger i = 0; i < rules.count; ++i)
        [rules[i] replaceMatchesInString:out options:0 range:NSMakeRange(0, out.length) withTemplate:templates[i]];
    [out replaceOccurrencesOfString:@"\n" withString:@" " options:0 range:NSMakeRange(0, out.length)];
    [out replaceOccurrencesOfString:@"\r" withString:@" " options:0 range:NSMakeRange(0, out.length)];
    [out replaceOccurrencesOfString:@"\t" withString:@" " options:0 range:NSMakeRange(0, out.length)];
    if (out.length > 300) return [[out substringToIndex:300] stringByAppendingString:@"..."];
    return out;
}

// One line: "[tag] <ISO time> <text>". Safe from any thread. The text is redacted.
static void BO2RL_Event(NSString *tag, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
static void BO2RL_Event(NSString *tag, NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    char stamp[40];
    RLStamp(stamp);
    fprintf(stderr, "[%s] %s %s\n", tag.UTF8String, stamp, RLRedact(text).UTF8String ?: "");
}
// For lines whose text is already safe and may be long (summaries): no cutting.
static void RLRaw(NSString *tag, NSString *text) {
    char stamp[40];
    RLStamp(stamp);
    fprintf(stderr, "[%s] %s %s\n", tag.UTF8String, stamp, text.UTF8String ?: "");
}

static BOOL RLEnsureDir(const char *path) {
    mkdir(path, 0755);
    struct stat st;
    return stat(path, &st) == 0 && S_ISDIR(st.st_mode);
}
static NSString *RLPath(NSString *name) { return [[NSString stringWithUTF8String:gRLDir] stringByAppendingPathComponent:name]; }

// ---------------------------------------------------------------------------------------------------------------------
// State file (.state.json): what the next launch needs to say how this session ended
// ---------------------------------------------------------------------------------------------------------------------
static int64_t RLBootTime(void) {
    struct timeval tv;
    size_t size = sizeof tv;
    int mib[2] = {CTL_KERN, KERN_BOOTTIME};
    return sysctl(mib, 2, &tv, &size, NULL, 0) == 0 ? (int64_t)tv.tv_sec : 0;
}
static NSMutableDictionary *gRLState;
static void RLWriteState(void) {
    if (!gRLDir[0] || !gRLState) return;
    @synchronized(gRLLock) {
        NSData *data = [NSJSONSerialization dataWithJSONObject:gRLState options:0 error:nil];
        [data writeToFile:RLPath(@".state.json") atomically:YES];
    }
}
static void RLSetState(NSString *key, id value) {
    @synchronized(gRLLock) { gRLState[key] = value; }
    RLWriteState();
}

// ---------------------------------------------------------------------------------------------------------------------
// Index (index.tsv)
// columns: start end duration_s version build mode end_reason raw_bytes stored_bytes stored file summary
// ---------------------------------------------------------------------------------------------------------------------
static NSString *const kRLIndexHeader =
    @"#start\tend\tduration_s\tversion\tbuild\tmode\tend_reason\traw_bytes\tstored_bytes\tstored\tfile\tsummary";
static void RLIndexRead(NSMutableArray<NSString *> *lines) {
    NSString *text = [NSString stringWithContentsOfFile:RLPath(@"index.tsv") encoding:NSUTF8StringEncoding error:nil];
    for (NSString *line in [text componentsSeparatedByString:@"\n"])
        if (line.length && ![line hasPrefix:@"#start"]) [lines addObject:line];
}
static void RLIndexWrite(NSArray<NSString *> *lines) {
    NSMutableString *out = [kRLIndexHeader mutableCopy];
    [out appendString:@"\n"];
    for (NSString *line in lines) { [out appendString:line]; [out appendString:@"\n"]; }
    [out writeToFile:RLPath(@"index.tsv") atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
static NSString *RLIndexKey(NSString *line) {
    NSArray *cols = [line componentsSeparatedByString:@"\t"];
    return cols.count > 10 ? cols[10] : @"";
}
// Replace the line of this log (by name) or add it. "#" lines (notes) are always appended.
static void RLIndexSet(NSString *base, NSString *line) {
    @synchronized(gRLLock) {
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        RLIndexRead(lines);
        BOOL found = NO;
        for (NSUInteger i = 0; i < lines.count && base; ++i)
            if ([RLIndexKey(lines[i]) isEqualToString:base]) { lines[i] = line; found = YES; break; }
        if (!found) [lines addObject:line];
        RLIndexWrite(lines);
    }
}
static NSString *RLIndexGet(NSString *base) {
    @synchronized(gRLLock) {
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        RLIndexRead(lines);
        for (NSString *line in lines) if ([RLIndexKey(line) isEqualToString:base]) return line;
    }
    return nil;
}
static void RLIndexNote(NSString *note) {
    @synchronized(gRLLock) {
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        RLIndexRead(lines);
        [lines addObject:[@"#" stringByAppendingString:note]];
        RLIndexWrite(lines);
    }
}
static NSString *RLIndexLine(NSString *start, NSString *end, long duration, NSString *version, NSString *build, NSString *mode,
                             NSString *reason, unsigned long long raw, unsigned long long stored, NSString *storedAs,
                             NSString *base, NSString *summary) {
    return [NSString stringWithFormat:@"%@\t%@\t%ld\t%@\t%@\t%@\t%@\t%llu\t%llu\t%@\t%@\t%@", start, end, duration, version, build,
            mode, reason, raw, stored, storedAs, base, summary ?: @""];
}

// ---------------------------------------------------------------------------------------------------------------------
// Reading a log: the summary and the way it ended are worked out from the file, so they exist for a crashed run too
// ---------------------------------------------------------------------------------------------------------------------
typedef struct {
    double thermalSecs[4];
    int thermalMax;
    double fpsDisplayed, fpsWindow;                // all PRESENT windows
    double lastUp, lastHeartbeatUp;
    int heartbeats;
    long availMinMiB;
    long lastAvailMiB;
    int lastThermal;
    double bgSecs;
    double bgSince;
    int joins, joinFails, hosted, guests, taps, screens, memWarn, interrupts, netChanges, crashLines, cmdLines;
    char crashText[200];
    int lowPower;
    int batteryFirst, batteryLast;
    char nets[96];
    double lastUnix;
    BOOL sawGameStart;
    char modeSwitch[16];   // the game asked for another mode and exited ("[SHELLEXEC] steam://run/... -> zombies")
} RLScan;

static double RLNum(const char *line, const char *key, double fallback) {
    const char *p = strstr(line, key);
    return p ? atof(p + strlen(key)) : fallback;
}
static void RLScanFile(NSString *path, RLScan *s, NSMutableDictionary<NSString *, NSMutableArray *> *phases, double endUp) {
    memset(s, 0, sizeof *s);
    s->availMinMiB = -1; s->lastAvailMiB = -1; s->batteryFirst = -1; s->batteryLast = -1; s->lastThermal = -1;
    FILE *f = fopen(path.fileSystemRepresentation, "r");
    if (!f) return;
    const size_t cap = 1 << 16;
    char *line = malloc(cap);
    NSString *phase = @"launcher";
    double prevHeartbeatUp = -1;
    int prevThermal = -1;
    while (line && fgets(line, (int)cap, f)) {
        size_t n = strlen(line);
        if (n == cap - 1 && line[n - 1] != '\n') { int c; while ((c = fgetc(f)) != EOF && c != '\n') {} }   // long line: rest dropped
        if (line[0] == '[') {
            if (!strncmp(line, "[heartbeat] ", 12)) {
                double up = RLNum(line, " up=", -1);
                int thermal = -1;
                const char *t = strstr(line, " thermal=");
                if (t) for (int i = 0; i < 4; ++i) if (!strncmp(t + 9, kRLThermalName[i], strlen(kRLThermalName[i]))) thermal = i;
                if (prevHeartbeatUp >= 0 && up > prevHeartbeatUp && prevThermal >= 0) s->thermalSecs[prevThermal] += up - prevHeartbeatUp;
                prevHeartbeatUp = up; prevThermal = thermal;
                if (thermal > s->thermalMax) s->thermalMax = thermal;
                s->lastThermal = thermal;
                long avail = (long)RLNum(line, " mem_free=", -1);
                if (avail >= 0) { s->lastAvailMiB = avail; if (s->availMinMiB < 0 || avail < s->availMinMiB) s->availMinMiB = avail; }
                int bat = (int)RLNum(line, " battery=", -1);
                if (bat >= 0) { if (s->batteryFirst < 0) s->batteryFirst = bat; s->batteryLast = bat; }
                if (strstr(line, " lowpower=1")) s->lowPower = 1;
                const char *net = strstr(line, " net=");
                if (net) {
                    char one[24] = {0};
                    sscanf(net + 5, "%23s", one);
                    if (one[0] && !strstr(s->nets, one) && strlen(s->nets) + strlen(one) + 2 < sizeof s->nets) {
                        if (s->nets[0]) strcat(s->nets, "+");
                        strcat(s->nets, one);
                    }
                }
                s->lastHeartbeatUp = up; s->heartbeats++;
                if (up > s->lastUp) s->lastUp = up;
            } else if (!strncmp(line, "[phase] ", 8)) {
                const char *p = strstr(line, " phase=");
                if (p) { char name[48] = {0}; sscanf(p + 7, "%47s", name); phase = [NSString stringWithUTF8String:name]; }
            } else if (!strncmp(line, "[PRESENT] ", 10)) {
                double fen = RLNum(line, " fen=", 0), shown = RLNum(line, " affiches=", 0);
                if (fen > 0) {
                    s->fpsDisplayed += shown; s->fpsWindow += fen;
                    NSMutableArray *a = phases[phase] ?: (phases[phase] = [NSMutableArray arrayWithObjects:@0.0, @0.0, nil]);
                    a[0] = @([a[0] doubleValue] + shown); a[1] = @([a[1] doubleValue] + fen);
                }
                double unix_ = RLNum(line, " unix=", 0);
                if (unix_ > 0) s->lastUnix = unix_;
            } else if (!strncmp(line, "[lifecycle] ", 12)) {
                double up = RLNum(line, " up=", -1);
                if (up > s->lastUp) s->lastUp = up;
                if (strstr(line, " event=background")) s->bgSince = up;
                else if (strstr(line, " event=foreground") && s->bgSince > 0 && up > s->bgSince) { s->bgSecs += up - s->bgSince; s->bgSince = 0; }
            } else if (!strncmp(line, "[ui-tap] ", 9)) s->taps++;
            else if (!strncmp(line, "[screen] ", 9)) s->screens++;
            else if (!strncmp(line, "[memory-warning] ", 17)) s->memWarn++;
            else if (!strncmp(line, "[audio] ", 8)) s->interrupts++;
            else if (!strncmp(line, "[network] ", 10)) s->netChanges++;
            else if (!strncmp(line, "[menu-action] ", 14)) s->cmdLines++;
            else if (!strncmp(line, "[mode-start]", 12)) s->sawGameStart = YES;
            else if (!strncmp(line, "[CRASH]", 7) && !strstr(line, "handler armed")) {
                if (!s->crashLines++) { snprintf(s->crashText, sizeof s->crashText, "%s", line); s->crashText[strcspn(s->crashText, "\n")] = 0; }
            } else if (!strncmp(line, "[terminate]", 11) || !strncmp(line, "[objc-exception]", 16)) {
                if (!s->crashLines++) { snprintf(s->crashText, sizeof s->crashText, "%s", line); s->crashText[strcspn(s->crashText, "\n")] = 0; }
            }
        }
        // The game's own mode change (MP -> Zombies): the app restarts into the other mode, which is not a crash.
        if (!strncmp(line, "[SHELLEXEC] ", 12)) {
            const char *arrow = strstr(line, "\" -> ");
            if (arrow) {
                char mode[16] = ""; sscanf(arrow + 5, "%15s", mode);
                if (!strcmp(mode, "zombies") || !strcmp(mode, "multi") || !strcmp(mode, "campagne")) snprintf(s->modeSwitch, sizeof s->modeSwitch, "%s", mode);
            }
        }
        // Counted anywhere in a line: NSLog adds a date prefix.
        if (strstr(line, "[unc-flow] joined")) s->joins++;
        else if (strstr(line, "[unc-session] connection did not start")) s->joinFails++;
        else if (strstr(line, "[unc-host] match ended")) s->hosted++;
        else if (strstr(line, "[unc-host] first guest frame forwarded")) s->guests++;
    }
    free(line);
    fclose(f);
    if (s->bgSince > 0 && endUp > s->bgSince) s->bgSecs += endUp - s->bgSince;   // still in the background when the log ended
}
static NSString *RLSummaryText(const RLScan *s, NSDictionary<NSString *, NSMutableArray *> *phaseFPS, double durationSecs) {
    NSMutableString *t = [NSMutableString string];
    [t appendFormat:@"dur=%.0fs bg=%.0fs thermal_s=n:%.0f/f:%.0f/s:%.0f/c:%.0f thermal_max=%s", durationSecs, s->bgSecs,
        s->thermalSecs[0], s->thermalSecs[1], s->thermalSecs[2], s->thermalSecs[3], RLThermalName(s->thermalMax)];
    if (s->fpsWindow > 0) [t appendFormat:@" fps_avg=%.1f", s->fpsDisplayed / s->fpsWindow];
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *phase in [phaseFPS.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSArray *a = phaseFPS[phase];
        if ([a[1] doubleValue] >= 5) [parts addObject:[NSString stringWithFormat:@"%@:%.1f", phase, [a[0] doubleValue] / [a[1] doubleValue]]];
    }
    if (parts.count) [t appendFormat:@" fps_by_phase=%@", [parts componentsJoinedByString:@"/"]];
    [t appendFormat:@" joins=%d join_fail=%d hosted_matches=%d guests=%d taps=%d screens=%d memwarn=%d audio=%d netchg=%d",
        s->joins, s->joinFails, s->hosted, s->guests, s->taps, s->screens, s->memWarn, s->interrupts, s->netChanges];
    if (s->availMinMiB >= 0) [t appendFormat:@" mem_free_min=%ldMiB", s->availMinMiB];
    if (s->batteryFirst >= 0) [t appendFormat:@" battery=%d->%d%%", s->batteryFirst, s->batteryLast];
    if (s->lowPower) [t appendString:@" lowpower_seen=1"];
    if (s->nets[0]) [t appendFormat:@" net=%s", s->nets];
    if (s->crashLines) [t appendFormat:@" crash_lines=%d", s->crashLines];
    return t;
}
static unsigned long long RLFileSize(NSString *path) {
    struct stat st;
    return stat(path.fileSystemRepresentation, &st) == 0 ? (unsigned long long)st.st_size : 0;
}
static double RLFileMTime(NSString *path) {
    struct stat st;
    return stat(path.fileSystemRepresentation, &st) == 0 ? (double)st.st_mtimespec.tv_sec + st.st_mtimespec.tv_nsec / 1e9 : 0;
}

// ---------------------------------------------------------------------------------------------------------------------
// Compression and retention
// ---------------------------------------------------------------------------------------------------------------------
static BOOL RLGzip(NSString *source, NSString *dest) {
    NSString *tmp = [dest stringByAppendingString:@".tmp"];
    FILE *in = fopen(source.fileSystemRepresentation, "rb");
    if (!in) return NO;
    gzFile out = gzopen(tmp.fileSystemRepresentation, "wb6");
    if (!out) { fclose(in); return NO; }
    char *buffer = malloc(1 << 16);
    BOOL ok = buffer != NULL;
    size_t got;
    while (ok && (got = fread(buffer, 1, 1 << 16, in)) > 0) if (gzwrite(out, buffer, (unsigned)got) != (int)got) ok = NO;
    free(buffer);
    fclose(in);
    if (gzclose(out) != Z_OK) ok = NO;
    if (ok) ok = rename(tmp.fileSystemRepresentation, dest.fileSystemRepresentation) == 0;
    if (!ok) unlink(tmp.fileSystemRepresentation);
    return ok;
}
// Delete the oldest logs while the folder is over the cap. The live log and the support files are never deleted.
static void RLRetention(void) {
    @synchronized(gRLLock) {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *dir = [NSString stringWithUTF8String:gRLDir];
        NSMutableArray<NSDictionary *> *files = [NSMutableArray array];
        unsigned long long total = 0;
        for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:nil]) {
            if ([name hasPrefix:@"."] || [name isEqualToString:@"index.tsv"]) continue;
            NSString *path = [dir stringByAppendingPathComponent:name];
            unsigned long long size = RLFileSize(path);
            total += size;
            if (gRLBase && [name hasPrefix:gRLBase]) continue;   // the live session (.log) is not a candidate
            [files addObject:@{@"name": name, @"size": @(size), @"time": @(RLFileMTime(path))}];
        }
        [files sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"time"] compare:b[@"time"]]; }];
        const unsigned long long before = total;
        unsigned deleted = 0;
        char stampNow[40];
        RLStamp(stampNow);
        for (NSDictionary *f in files) {
            if (total <= gRLCap) break;
            NSString *name = f[@"name"];
            if (unlink([dir stringByAppendingPathComponent:name].fileSystemRepresentation) != 0) continue;
            total -= [f[@"size"] unsignedLongLongValue];
            ++deleted;
            NSString *base = name;
            for (NSString *ext in @[@".log.gz", @".log", @".json.gz"]) if ([base hasSuffix:ext]) { base = [base substringToIndex:base.length - ext.length]; break; }
            NSString *line = RLIndexGet(base);
            if (line) {
                NSMutableArray *cols = [[line componentsSeparatedByString:@"\t"] mutableCopy];
                if (cols.count > 10) { cols[8] = @"0"; cols[9] = @"deleted"; RLIndexSet(base, [cols componentsJoinedByString:@"\t"]); }
            }
            BO2RL_Event(@"runlogs", @"retention deleted=%@ bytes=%@ cap=%llu total_after=%llu", name, f[@"size"], gRLCap, total);
        }
        if (deleted) RLIndexNote([NSString stringWithFormat:@"retention %s deleted=%u cap_bytes=%llu before=%llu after=%llu", stampNow, deleted, gRLCap, before, total]);
        BO2RL_Event(@"runlogs", @"retention cap=%llu total=%llu files=%lu deleted=%u", gRLCap, total, (unsigned long)files.count, deleted);
    }
}

// ---------------------------------------------------------------------------------------------------------------------
// Finishing a session that is over (the previous process, found at the next launch; or this one at a clean end)
// ---------------------------------------------------------------------------------------------------------------------
static NSString *RLParseDateFromBase(NSString *base, double *unixOut) {
    // 2026-12-14_18-31-05_...
    struct tm tm = {0};
    if (base.length >= 19 && strptime([base substringToIndex:19].UTF8String, "%Y-%m-%d_%H-%M-%S", &tm)) {
        tm.tm_isdst = -1;
        *unixOut = (double)mktime(&tm);
        char stamp[40];
        RLStampAt(*unixOut, stamp);
        return [NSString stringWithUTF8String:stamp];
    }
    *unixOut = 0;
    return @"?";
}
// Says how a session that did not write its own end ended. state is the .state.json it left.
static NSString *RLClassify(NSDictionary *state, const RLScan *scan, NSString *base) {
    if (!state) return @"unknown(no-state)";
    NSString *s = state[@"state"], *reason = state[@"end_reason"];
    if ([s isEqual:@"ended"] && reason.length) return reason;
    const int64_t boot = RLBootTime();
    if ([state[@"boot"] longLongValue] && boot && llabs([state[@"boot"] longLongValue] - boot) > 5) return @"device-restarted";
    NSString *game = [state[@"game_stopped"] boolValue] ? @"-after-game-exit" : ([state[@"game_running"] boolValue] ? @"-during-game" : @"");
    if (scan && scan->crashLines) return [NSString stringWithFormat:@"crash-logged%@", game];
    if (scan && scan->modeSwitch[0]) return [NSString stringWithFormat:@"restart-for-mode(%s)", scan->modeSwitch];
    if ([state[@"game_stopped"] boolValue] && ![s isEqual:@"background"]) return @"game-quit-then-process-gone";
    if ([s isEqual:@"background"]) return [NSString stringWithFormat:@"backgrounded-then-gone%@", game];
    if (scan && scan->lastAvailMiB >= 0 && scan->lastAvailMiB < 150)
        return [NSString stringWithFormat:@"killed-in-foreground-low-memory%@", game];
    return [NSString stringWithFormat:@"killed-in-foreground%@", game];   // crash without a trace, memory kill, or force-quit
}
// Finish one old log: summary, index line, gzip, remove the plain file. Runs on gRLQueue.
static void RLFinalizeOld(NSString *name, NSDictionary *state) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *base = [name hasSuffix:@".log"] ? [name substringToIndex:name.length - 4] : name;
    NSString *plain = RLPath(name);
    if (![fm fileExistsAtPath:plain]) return;
    NSMutableDictionary *phases = [NSMutableDictionary dictionary];
    RLScan scan;
    const BOOL ownState = state && [state[@"file"] isEqual:base];
    double scanStart = ownState ? [state[@"start"] doubleValue] : 0;
    RLScanFile(plain, &scan, phases, scanStart > 0 ? RLFileMTime(plain) - scanStart : 0);
    NSString *known = RLIndexGet(base);
    NSString *reason;
    double startUnix;
    NSString *startISO = RLParseDateFromBase(base, &startUnix);
    if (ownState) { startUnix = [state[@"start"] doubleValue]; char s[40]; RLStampAt(startUnix, s); startISO = [NSString stringWithUTF8String:s]; }
    if (known) {
        NSArray *cols = [known componentsSeparatedByString:@"\t"];
        if (cols.count > 10 && ![cols[6] isEqual:@"running"]) reason = cols[6];   // it wrote its own end
    }
    if (!reason) reason = RLClassify(ownState ? state : nil, &scan, base);
    double endUnix = RLFileMTime(plain);
    if (known) {
        NSArray *cols = [known componentsSeparatedByString:@"\t"];
        if (cols.count > 10 && ![cols[1] isEqual:@"running"] && ![cols[1] isEqual:@"?"]) { /* keep the recorded end */ }
    }
    if (endUnix < startUnix) endUnix = startUnix;
    NSString *summary = RLSummaryText(&scan, phases, endUnix - startUnix);
    char endStamp[40];
    RLStampAt(endUnix, endStamp);
    // A clean end already wrote the summary into the file; a dead session gets one added, marked as rebuilt.
    NSString *content = nil;
    FILE *tail = fopen(plain.fileSystemRepresentation, "rb");
    if (tail) {
        fseek(tail, 0, SEEK_END);
        long size = ftell(tail);
        fseek(tail, size > 4096 ? size - 4096 : 0, SEEK_SET);
        char buf[4097];
        size_t got = fread(buf, 1, 4096, tail);
        buf[got] = 0;
        content = [NSString stringWithUTF8String:buf] ?: @"";
        fclose(tail);
    }
    if (![content containsString:@"[summary] "]) {
        FILE *append = fopen(plain.fileSystemRepresentation, "a");
        if (append) {
            char stamp[40];
            RLStamp(stamp);
            fprintf(append, "[end] %s reason=%s end=%s rebuilt=1 (the session did not write its own end)\n", stamp,
                    RLRedact(reason).UTF8String, endStamp);
            fprintf(append, "[summary] %s rebuilt=1 %s\n", stamp, summary.UTF8String);
            fclose(append);
        }
    }
    const unsigned long long raw = RLFileSize(plain);
    NSString *gz = [plain stringByAppendingString:@".gz"];
    NSString *storedAs = @"log";
    unsigned long long stored = raw;
    if (RLGzip(plain, gz)) { stored = RLFileSize(gz); storedAs = @"gz"; unlink(plain.fileSystemRepresentation); }
    // mode: from the state or the file name
    NSString *mode = ownState ? state[@"mode"] : [[base componentsSeparatedByString:@"_"] lastObject];
    NSString *version = ownState ? state[@"version"] : @"?", *build = ownState ? state[@"build"] : @"?";
    if (known) {
        NSArray *cols = [known componentsSeparatedByString:@"\t"];
        if (cols.count > 10) { version = cols[3]; build = cols[4]; mode = cols[5]; }
    }
    RLIndexSet(base, RLIndexLine(startISO, [NSString stringWithUTF8String:endStamp], (long)(endUnix - startUnix), version, build,
                                mode, reason, raw, stored, storedAs, base, summary));
    BO2RL_Event(@"runlogs", @"finished %@ reason=%@ raw=%llu stored=%llu as=%@", base, reason, raw, stored, storedAs);
}
// Sweep: finish every plain log that is not the live one (also logs left by an interrupted earlier sweep).
static void RLSweep(NSDictionary *previousState) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = [NSString stringWithUTF8String:gRLDir];
    for (NSString *name in [[fm contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
        if ([name hasSuffix:@".tmp"]) { unlink(RLPath(name).fileSystemRepresentation); continue; }
        if (![name hasSuffix:@".log"] || (gRLBase && [name isEqualToString:[gRLBase stringByAppendingString:@".log"]])) continue;
        RLFinalizeOld(name, previousState);
    }
    RLRetention();
}

// ---------------------------------------------------------------------------------------------------------------------
// Heartbeat
// ---------------------------------------------------------------------------------------------------------------------
// avail is -1 when the system does not say (the simulator returns 0).
static void RLMemory(unsigned long long *footprintMiB, long long *availMiB) {
    task_vm_info_data_t info = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    *footprintMiB = 0;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) *footprintMiB = info.phys_footprint >> 20;
    size_t avail = os_proc_available_memory();
    *availMiB = avail ? (long long)(avail >> 20) : -1;
}
// The newest displayed frame rate in the end of the log: the [PRESENT] lines come every 2 s while the game runs.
static double gRLNewFps = -1;
static double RLCurrentFPS(double *ageSecs) {
    *ageSecs = -1;
    if (!gRLFile[0]) return -1;
    int fd = open(gRLFile, O_RDONLY);
    if (fd < 0) return -1;
    struct stat st;
    fstat(fd, &st);
    const off_t want = 24576;
    off_t from = st.st_size > want ? st.st_size - want : 0;
    char *buf = malloc((size_t)want + 1);
    ssize_t got = buf ? pread(fd, buf, (size_t)want, from) : -1;
    close(fd);
    double fps = -1;
    if (got > 0) {
        buf[got] = 0;
        char *last = NULL, *p = buf;
        while ((p = strstr(p, "[PRESENT] hote=")) != NULL) { last = p; p += 10; }
        if (last) {
            char *end = strchr(last, '\n');
            if (end) *end = 0;
            double rate = RLNum(last, " aff/s=", -1), unix_ = RLNum(last, " unix=", 0);
            fps = rate;
            gRLNewFps = RLNum(last, " img/s=", -1);   // new frames only: aff/s also counts presents of an unchanged picture
            if (unix_ > 0) *ageSecs = [NSDate.date timeIntervalSince1970] - unix_;
        }
    }
    free(buf);
    return fps;
}
static void RLPhaseCheck(void) {
    NSString *phase = gRLPhaseProvider ? gRLPhaseProvider() : (gRLGame ? @"game" : @"launcher");
    if ([phase isEqualToString:gRLLastPhase]) return;
    BO2RL_Event(@"phase", @"phase=%@ prev=%@ up=%.0f", phase, gRLLastPhase.length ? gRLLastPhase : @"-", RLUp());
    gRLLastPhase = phase;
}
static void RLHeartbeat(void) {
    NSProcessInfo *info = NSProcessInfo.processInfo;
    UIDevice *device = UIDevice.currentDevice;
    unsigned long long foot; long long avail;
    RLMemory(&foot, &avail);
    double age;
    double fps = RLCurrentFPS(&age);
    NSString *phase = gRLPhaseProvider ? gRLPhaseProvider() : (gRLGame ? @"game" : @"launcher");
    NSMutableString *fpsText = [NSMutableString stringWithString:@"-"];
    if (fps >= 0) fpsText = [NSMutableString stringWithFormat:@"%.1f", fps];
    int level = device.batteryLevel >= 0 ? (int)lround(device.batteryLevel * 100) : -1;
    const BOOL charging = device.batteryState == UIDeviceBatteryStateCharging || device.batteryState == UIDeviceBatteryStateFull;
    RLPhaseCheck();
    BO2RL_Event(@"heartbeat", @"up=%.0f phase=%@ thermal=%s fps=%@ new=%.1f present_age=%.0f mem_free=%lldMiB footprint=%lluMiB battery=%d%% charging=%d lowpower=%d net=%s fg=%d",
                RLUp(), phase, RLThermalName(info.thermalState), fpsText, gRLNewFps, age, avail, foot, level, charging, info.lowPowerModeEnabled,
                gRLNet, UIApplication.sharedApplication.applicationState != UIApplicationStateBackground);
}

// ---------------------------------------------------------------------------------------------------------------------
// UI: the screen a tap happened on, taps, screens
// ---------------------------------------------------------------------------------------------------------------------
static UIViewController *RLTopVC(void) {
    UIWindow *window = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
        if ([scene isKindOfClass:UIWindowScene.class]) for (UIWindow *w in ((UIWindowScene *)scene).windows) if (w.isKeyWindow) window = w;
    if (!window) for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
        if ([scene isKindOfClass:UIWindowScene.class] && !window) window = ((UIWindowScene *)scene).windows.firstObject;
    UIViewController *vc = window.rootViewController;
    for (int i = 0; i < 12 && vc; ++i) {
        if (vc.presentedViewController) vc = vc.presentedViewController;
        else if ([vc isKindOfClass:UINavigationController.class]) vc = ((UINavigationController *)vc).visibleViewController ?: vc.childViewControllers.lastObject;
        else if ([vc isKindOfClass:UITabBarController.class]) vc = ((UITabBarController *)vc).selectedViewController;
        else break;
    }
    return vc;
}
static NSString *RLScreenName(void) {
    UIViewController *vc = RLTopVC();
    if (!vc) return @"-";
    NSString *name = NSStringFromClass(vc.class);
    if ([vc isKindOfClass:UIAlertController.class] && ((UIAlertController *)vc).title.length)
        return [NSString stringWithFormat:@"%@(\"%@\")", name, ((UIAlertController *)vc).title];
    return name;
}
static NSString *RLControlName(id sender) {
    if ([sender isKindOfClass:UIButton.class]) {
        UIButton *b = sender;
        NSString *title = b.configuration.title ?: [b titleForState:UIControlStateNormal] ?: b.titleLabel.text;
        return [NSString stringWithFormat:@"%@%@", b.accessibilityIdentifier.length ? [b.accessibilityIdentifier stringByAppendingString:@" "] : @"",
                title.length ? [NSString stringWithFormat:@"\"%@\"", title] : @""];
    }
    if ([sender isKindOfClass:UIView.class]) {
        UIView *v = sender;
        return [NSString stringWithFormat:@"%@ %@", v.accessibilityIdentifier ?: @"", v.accessibilityLabel.length ? [NSString stringWithFormat:@"\"%@\"", v.accessibilityLabel] : @""];
    }
    if ([sender isKindOfClass:UIBarButtonItem.class]) return [NSString stringWithFormat:@"\"%@\"", ((UIBarButtonItem *)sender).title ?: @""];
    return NSStringFromClass([sender class]) ?: @"?";
}
static BOOL RLTapBudget(void) {    // at most 12 tap lines a second, whatever the source
    static CFTimeInterval window;
    static int used;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - window > 1) { window = now; used = 0; }
    return ++used <= 12;
}
static BOOL RLIsTextInput(id v) {
    return [v isKindOfClass:UITextField.class] || [v isKindOfClass:UITextView.class] || [v isKindOfClass:UISearchBar.class];
}
static void RLTap(NSString *kind, NSString *what, NSString *extra) {
    if (!RLTapBudget()) return;
    ++gRLTaps;
    BO2RL_Event(@"ui-tap", @"kind=%@ screen=%@ control=%@%@", kind, RLScreenName(), what, extra.length ? [@" " stringByAppendingString:extra] : @"");
}
static void RLSwizzleInstance(Class cls, SEL sel, id block, IMP *orig) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    *orig = method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(block));
}
static void RLSwizzleClass(Class cls, SEL sel, id block, IMP *orig) {
    Method m = class_getClassMethod(cls, sel);
    if (!m) return;
    *orig = method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(block));
}
static __thread int gRLInWrap;
static void RLInstallUIHooks(void) {
    static IMP sendAction, sendEvent, appear, alertAction, uiAction;
    // 1. Buttons and other controls wired with target and action (the launcher's rows and chips).
    RLSwizzleInstance(UIApplication.class, @selector(sendAction:to:from:forEvent:),
        ^BOOL(UIApplication *self, SEL action, id target, id sender, UIEvent *event) {
            NSString *name = NSStringFromSelector(action);
            if (sender && !RLIsTextInput(sender) && ![sender isKindOfClass:UISlider.class] && ![name hasPrefix:@"highlight"] &&
                ![name hasPrefix:@"touched"] && ![name hasPrefix:@"sample"] && ![name hasPrefix:@"pad"])
                RLTap(@"control", RLControlName(sender), [NSString stringWithFormat:@"action=%@ target=%@", name, NSStringFromClass([target class]) ?: @"-"]);
            return ((BOOL (*)(id, SEL, SEL, id, id, UIEvent *))sendAction)(self, @selector(sendAction:to:from:forEvent:), action, target, sender, event);
        }, &sendAction);
    // 2. Touches that ended on something that is not a control (SwiftUI rows, list cells). Not while a game runs.
    RLSwizzleInstance(UIApplication.class, @selector(sendEvent:), ^void(UIApplication *self, UIEvent *event) {
        if (!gRLGame && event.type == UIEventTypeTouches) {
            for (UITouch *touch in event.allTouches) {
                if (touch.phase != UITouchPhaseEnded) continue;
                UIView *view = touch.view;
                BOOL skip = NO;
                for (UIView *v = view; v; v = v.superview) if ([v isKindOfClass:UIControl.class] || RLIsTextInput(v)) { skip = YES; break; }
                if (skip || !view) continue;
                NSString *label = view.accessibilityLabel.length ? view.accessibilityLabel : view.accessibilityIdentifier;
                RLTap(@"view", [NSString stringWithFormat:@"%@%@", NSStringFromClass(view.class), label.length ? [NSString stringWithFormat:@" \"%@\"", label] : @""], nil);
            }
        }
        ((void (*)(id, SEL, UIEvent *))sendEvent)(self, @selector(sendEvent:), event);
    }, &sendEvent);
    // 3. Alert choices: every UIAlertAction made from here on logs its title when chosen.
    RLSwizzleClass(UIAlertAction.class, @selector(actionWithTitle:style:handler:),
        ^id(Class cls, NSString *title, UIAlertActionStyle style, void (^handler)(UIAlertAction *)) {
            NSString *copy = [title copy];
            void (^wrapped)(UIAlertAction *) = ^(UIAlertAction *a) {
                RLTap(@"alert-choice", [NSString stringWithFormat:@"\"%@\"", copy ?: @""], [NSString stringWithFormat:@"style=%ld", (long)style]);
                if (handler) handler(a);
            };
            return ((id (*)(id, SEL, NSString *, UIAlertActionStyle, id))alertAction)(cls, @selector(actionWithTitle:style:handler:), title, style, wrapped);
        }, &alertAction);
    // 4. Buttons built with a UIAction handler (the Mods screen, menus). +actionWithHandler: may call the long form: wrap once.
    static IMP uiActionShort;
    RLSwizzleClass(UIAction.class, @selector(actionWithHandler:), ^id(Class cls, void (^handler)(__kindof UIAction *)) {
        void (^wrapped)(UIAction *) = ^(UIAction *a) {
            id sender = a.sender;
            if (!RLIsTextInput(sender)) RLTap(@"action", sender ? RLControlName(sender) : @"\"\"", nil);
            if (handler) handler(a);
        };
        gRLInWrap = 1;
        id result = ((id (*)(id, SEL, id))uiActionShort)(cls, @selector(actionWithHandler:), wrapped);
        gRLInWrap = 0;
        return result;
    }, &uiActionShort);
    RLSwizzleClass(UIAction.class, @selector(actionWithTitle:image:identifier:handler:),
        ^id(Class cls, NSString *title, UIImage *image, NSString *identifier, void (^handler)(__kindof UIAction *)) {
            if (gRLInWrap) return ((id (*)(id, SEL, NSString *, UIImage *, NSString *, id))uiAction)(cls, @selector(actionWithTitle:image:identifier:handler:), title, image, identifier, handler);
            void (^wrapped)(UIAction *) = ^(UIAction *a) {
                id sender = a.sender;
                if (!RLIsTextInput(sender)) {
                    NSString *name = sender ? RLControlName(sender) : [NSString stringWithFormat:@"\"%@\"", a.title ?: @""];
                    RLTap(@"action", name, nil);
                }
                if (handler) handler(a);
            };
            return ((id (*)(id, SEL, NSString *, UIImage *, NSString *, id))uiAction)(cls, @selector(actionWithTitle:image:identifier:handler:), title, image, identifier, wrapped);
        }, &uiAction);
    // 5. Screen changes.
    RLSwizzleInstance(UIViewController.class, @selector(viewDidAppear:), ^void(UIViewController *self, BOOL animated) {
        ((void (*)(id, SEL, BOOL))appear)(self, @selector(viewDidAppear:), animated);
        NSString *name = NSStringFromClass(self.class);
        if ([name hasPrefix:@"_"] || [name hasPrefix:@"UIInput"] || [name hasPrefix:@"UISystemKeyboard"] || [name hasPrefix:@"UIKeyboard"] ||
            [name hasPrefix:@"UICompatibility"] || [name hasPrefix:@"UIEditing"] || [name hasPrefix:@"UIPrediction"] || [name hasPrefix:@"UIRemote"])
            return;
        if (self.parentViewController && ![self.parentViewController isKindOfClass:UINavigationController.class]) return;   // child of a container
        NSString *title = [self isKindOfClass:UIAlertController.class] ? ((UIAlertController *)self).title : self.title;
        BO2RL_Event(@"screen", @"vc=%@ title=%@ presented_by=%@ game=%d", name, title.length ? [NSString stringWithFormat:@"\"%@\"", title] : @"-",
                    self.presentingViewController ? NSStringFromClass(self.presentingViewController.class) : @"-", gRLGame ? 1 : 0);
    }, &appear);
}

// A status label that logs what the launcher tells the player (download and import progress, Steam state, errors).
// A repeat of the same words is logged once; a changing number (a download percentage) at most every 10 seconds.
@interface BO2RLStatusLabel : UILabel
@end
@implementation BO2RLStatusLabel {
    NSString *_lastShape;
    CFTimeInterval _lastLogged;
}
- (void)setText:(NSString *)text {
    [super setText:text];
    if (!text.length) return;
    NSString *shape = [text stringByReplacingOccurrencesOfString:@"[0-9]+(\\.[0-9]+)?" withString:@"#" options:NSRegularExpressionSearch range:NSMakeRange(0, text.length)];
    const CFTimeInterval now = CACurrentMediaTime();
    const BOOL same = [shape isEqualToString:_lastShape];
    if (same && now - _lastLogged < 10) return;
    _lastShape = shape;
    _lastLogged = now;
    BO2RL_Event(@"launcher-status", @"%@", text);
}
@end

// ---------------------------------------------------------------------------------------------------------------------
// Lifecycle, thermal, power, memory, audio, battery, network
// ---------------------------------------------------------------------------------------------------------------------
static void RLThermalChanged(NSInteger now) {
    const CFTimeInterval t = CACurrentMediaTime();
    if (gRLThermal >= 0 && gRLThermal <= 3) gRLThermalSecs[gRLThermal] += t - gRLThermalSince;
    NSInteger prev = gRLThermal;
    gRLThermal = now;
    gRLThermalSince = t;
    BO2RL_Event(@"thermal", @"state=%s prev=%s up=%.0f in_state_s=n:%.0f/f:%.0f/s:%.0f/c:%.0f", RLThermalName(now), RLThermalName(prev), RLUp(),
                gRLThermalSecs[0], gRLThermalSecs[1], gRLThermalSecs[2], gRLThermalSecs[3]);
}
static void RLObserve(NSNotificationName name, void (^block)(NSNotification *)) {
    [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:block];
}
static void RLLifecycle(const char *event) {
    unsigned long long foot; long long avail;
    RLMemory(&foot, &avail);
    BO2RL_Event(@"lifecycle", @"up=%.0f event=%s mem_free=%lldMiB footprint=%lluMiB thermal=%s", RLUp(), event, avail, foot,
                RLThermalName(NSProcessInfo.processInfo.thermalState));
}
static const char *RLInterfaceName(nw_path_t path) {
    if (nw_path_uses_interface_type(path, nw_interface_type_wifi)) return "wifi";
    if (nw_path_uses_interface_type(path, nw_interface_type_cellular)) return "cellular";
    if (nw_path_uses_interface_type(path, nw_interface_type_wired)) return "wired";
    if (nw_path_uses_interface_type(path, nw_interface_type_loopback)) return "loopback";
    return "other";
}
static void RLInstallObservers(void) {
    UIDevice.currentDevice.batteryMonitoringEnabled = YES;
    RLThermalChanged(NSProcessInfo.processInfo.thermalState);
    RLObserve(NSProcessInfoThermalStateDidChangeNotification, ^(NSNotification *n) { RLThermalChanged(NSProcessInfo.processInfo.thermalState); });
    RLObserve(NSProcessInfoPowerStateDidChangeNotification, ^(NSNotification *n) {
        BO2RL_Event(@"power", @"lowpower=%d up=%.0f", NSProcessInfo.processInfo.lowPowerModeEnabled, RLUp());
    });
    BO2RL_Event(@"power", @"lowpower=%d up=%.0f initial=1", NSProcessInfo.processInfo.lowPowerModeEnabled, RLUp());
    RLObserve(UIDeviceBatteryLevelDidChangeNotification, ^(NSNotification *n) {
        BO2RL_Event(@"battery", @"level=%d%% state=%ld", (int)lround(UIDevice.currentDevice.batteryLevel * 100), (long)UIDevice.currentDevice.batteryState);
    });
    RLObserve(UIDeviceBatteryStateDidChangeNotification, ^(NSNotification *n) {
        BO2RL_Event(@"battery", @"level=%d%% state=%ld (1 unplugged, 2 charging, 3 full)", (int)lround(UIDevice.currentDevice.batteryLevel * 100), (long)UIDevice.currentDevice.batteryState);
    });
    RLObserve(UIApplicationDidBecomeActiveNotification, ^(NSNotification *n) { RLLifecycle("active"); });
    RLObserve(UIApplicationWillResignActiveNotification, ^(NSNotification *n) { RLLifecycle("inactive"); });
    RLObserve(UIApplicationDidEnterBackgroundNotification, ^(NSNotification *n) {
        RLLifecycle("background");
        fflush(stderr);
        RLSetState(@"state", @"background");
        RLSetState(@"state_since", @([NSDate.date timeIntervalSince1970]));
    });
    RLObserve(UIApplicationWillEnterForegroundNotification, ^(NSNotification *n) {
        RLLifecycle("foreground");
        RLSetState(@"state", @"active");
        RLSetState(@"state_since", @([NSDate.date timeIntervalSince1970]));
    });
    RLObserve(UIApplicationDidReceiveMemoryWarningNotification, ^(NSNotification *n) {
        ++gRLMemWarn;
        unsigned long long foot; long long avail;
        RLMemory(&foot, &avail);
        BO2RL_Event(@"memory-warning", @"up=%.0f mem_free=%lldMiB footprint=%lluMiB count=%u", RLUp(), avail, foot, gRLMemWarn);
    });
    RLObserve(UIApplicationWillTerminateNotification, ^(NSNotification *n) {
        RLLifecycle("will-terminate");
        RLSetState(@"state", @"ended");
        RLSetState(@"end_reason", @"will-terminate(system closed the app)");
        fflush(stderr);
    });
    RLObserve(UIScreenCapturedDidChangeNotification, ^(NSNotification *n) { BO2RL_Event(@"screen-capture", @"recording=%d", UIScreen.mainScreen.isCaptured); });
    RLObserve(AVAudioSessionInterruptionNotification, ^(NSNotification *n) {
        NSDictionary *u = n.userInfo;
        BO2RL_Event(@"audio", @"interruption type=%@ reason=%@ up=%.0f", [u[AVAudioSessionInterruptionTypeKey] intValue] == 1 ? @"began" : @"ended",
                    u[AVAudioSessionInterruptionReasonKey] ?: @"-", RLUp());
    });
    RLObserve(AVAudioSessionRouteChangeNotification, ^(NSNotification *n) {
        AVAudioSessionPortDescription *out = AVAudioSession.sharedInstance.currentRoute.outputs.firstObject;   // port type only, not the device name
        BO2RL_Event(@"audio", @"route-change reason=%@ output=%@", n.userInfo[AVAudioSessionRouteChangeReasonKey] ?: @"-", out.portType ?: @"-");
    });
    RLObserve(AVAudioSessionMediaServicesWereResetNotification, ^(NSNotification *n) { BO2RL_Event(@"audio", @"media-services-reset"); });
    // Steam sign-in state as the launcher shows it (no account name).
    RLObserve(@"BO2SteamSignInDidChange", ^(NSNotification *n) { BO2RL_Event(@"steam-ui", @"sign-in state changed"); });
    RLObserve(@"BO2SteamLibraryPlay", ^(NSNotification *n) { BO2RL_Event(@"steam-ui", @"library play mode=%@", n.userInfo[@"mode"] ?: @"-"); });
    // Network path: Wi-Fi, cellular or none.
    nw_path_monitor_t monitor = nw_path_monitor_create();
    nw_path_monitor_set_queue(monitor, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
        const nw_path_status_t status = nw_path_get_status(path);
        const char *type = status == nw_path_status_satisfied ? RLInterfaceName(path) : "none";
        snprintf(gRLNet, sizeof gRLNet, "%s", type);
        BO2RL_Event(@"network", @"status=%s type=%s expensive=%d constrained=%d up=%.0f",
                    status == nw_path_status_satisfied ? "satisfied" : status == nw_path_status_unsatisfied ? "unsatisfied" : "requires-connection",
                    type, nw_path_is_expensive(path), nw_path_is_constrained(path), RLUp());
    });
    nw_path_monitor_start(monitor);
    static nw_path_monitor_t keep;
    keep = monitor;
}

// ---------------------------------------------------------------------------------------------------------------------
// Crash reports: ObjC exceptions here; MetricKit crash diagnostics (delivered by iOS up to a day later) saved as files
// ---------------------------------------------------------------------------------------------------------------------
static NSUncaughtExceptionHandler *gRLPriorException;
static void RLException(NSException *e) {
    RLRaw(@"objc-exception", [NSString stringWithFormat:@"name=%@ reason=%@", e.name, RLRedact(e.reason ?: @"")]);
    NSArray *stack = e.callStackSymbols;
    for (NSUInteger i = 0; i < stack.count && i < 30; ++i) fprintf(stderr, "[objc-exception]   %s\n", [stack[i] UTF8String]);
    fflush(stderr);
    if (gRLPriorException) gRLPriorException(e);
}
static void RLSaveDiagnostics(NSArray *payloads) {
    if (!gRLDir[0]) return;
    for (id payload in payloads) {
        NSData *json = [payload respondsToSelector:NSSelectorFromString(@"JSONRepresentation")] ? [payload valueForKey:@"JSONRepresentation"] : nil;
        if (!json.length) continue;
        char stamp[40];
        RLStamp(stamp);
        NSString *name = [NSString stringWithFormat:@"crash-report_%s.json.gz", stamp];
        name = [name stringByReplacingOccurrencesOfString:@":" withString:@"-"];
        NSString *tmp = [RLPath(name) stringByAppendingString:@".src"];
        [json writeToFile:tmp atomically:NO];
        BOOL ok = RLGzip(tmp, RLPath(name));
        unlink(tmp.fileSystemRepresentation);
        RLRaw(@"crash-report", [NSString stringWithFormat:@"saved=%@ bytes=%lu ok=%d (MetricKit diagnostics for an earlier run)", name, (unsigned long)json.length, ok]);
        RLIndexNote([NSString stringWithFormat:@"crash-report %s file=%@", stamp, name]);
    }
}
@interface BO2RLMetricSubscriber : NSObject
@end
@implementation BO2RLMetricSubscriber
- (void)didReceiveMetricPayloads:(NSArray *)payloads {}
- (void)didReceiveDiagnosticPayloads:(NSArray *)payloads { RLSaveDiagnostics(payloads); }
@end
static void RLInstallMetricKit(void) {
    if (!dlopen("/System/Library/Frameworks/MetricKit.framework/MetricKit", RTLD_LAZY)) return;
    Class manager = NSClassFromString(@"MXMetricManager");
    Protocol *protocol = NSProtocolFromString(@"MXMetricManagerSubscriber");
    if (!manager || !protocol) return;
    if (!class_conformsToProtocol(BO2RLMetricSubscriber.class, protocol)) class_addProtocol(BO2RLMetricSubscriber.class, protocol);
    static BO2RLMetricSubscriber *subscriber;
    subscriber = [BO2RLMetricSubscriber new];
    id shared = ((id (*)(id, SEL))objc_msgSend)(manager, NSSelectorFromString(@"sharedManager"));
    ((void (*)(id, SEL, id))objc_msgSend)(shared, NSSelectorFromString(@"addSubscriber:"), subscriber);
}

// ---------------------------------------------------------------------------------------------------------------------
// The session
// ---------------------------------------------------------------------------------------------------------------------
static BOOL BO2RL_Active(void) { return gRLActive; }
// The live log's path for old readers that cannot use the hard link; NULL when not redirected.
static const char *BO2RL_LivePath(void) { return gRLActive && !gRLLinked ? gRLFile : NULL; }
static void BO2RL_SetPhaseProvider(NSString *(^provider)(void)) { gRLPhaseProvider = [provider copy]; }

static void RLRenameLive(NSString *mode) {
    if (!gRLFile[0] || !gRLBase) return;
    NSMutableArray *parts = [[gRLBase componentsSeparatedByString:@"_"] mutableCopy];
    if (parts.count < 5) return;
    parts[parts.count - 1] = mode;
    NSString *newBase = [parts componentsJoinedByString:@"_"];
    if ([newBase isEqual:gRLBase]) return;
    NSString *from = RLPath([gRLBase stringByAppendingString:@".log"]), *to = RLPath([newBase stringByAppendingString:@".log"]);
    if (rename(from.fileSystemRepresentation, to.fileSystemRepresentation) != 0) return;
    @synchronized(gRLLock) {
        NSString *old = gRLBase;
        gRLBase = newBase;
        snprintf(gRLFile, sizeof gRLFile, "%s", to.fileSystemRepresentation);
        gRLState[@"file"] = newBase;
        gRLState[@"mode"] = mode;
        NSString *line = RLIndexGet(old);
        if (line) {
            NSMutableArray *cols = [[line componentsSeparatedByString:@"\t"] mutableCopy];
            cols[5] = mode; cols[10] = newBase;
            NSMutableArray *lines = [NSMutableArray array];
            RLIndexRead(lines);
            for (NSUInteger i = 0; i < lines.count; ++i) if ([RLIndexKey(lines[i]) isEqualToString:old]) lines[i] = [cols componentsJoinedByString:@"\t"];
            RLIndexWrite(lines);
        }
    }
    RLWriteState();
}
static void RLWriteRunningIndex(void) {
    char start[40];
    RLStampAt([gRLStartDate timeIntervalSince1970], start);
    RLIndexSet(gRLBase, RLIndexLine([NSString stringWithUTF8String:start], @"running", 0, gRLVersion, gRLBuild, gRLMode, @"running", 0, 0,
                                    @"running", gRLBase, @""));
}

// Called when a game run starts (BeginRunLog). Names the log after the mode.
static BOOL BO2RL_ModeStart(NSString *mode) {
    gRLMode = mode ?: @"?";
    gRLGame = YES;
    gRLGameStopped = NO;
    BO2RL_Event(@"mode-start", @"mode=%@ version=%@ build=%@ up=%.0f", gRLMode, gRLVersion, gRLBuild, RLUp());
    RLPhaseCheck();
    if (!gRLActive) return NO;
    RLRenameLive(gRLMode);
    RLSetState(@"game_running", @YES);
    RLSetState(@"game_stopped", @NO);
    RLWriteRunningIndex();
    return YES;
}
static NSString *RLLiveSummary(void) {
    fflush(stderr);
    if (!gRLFile[0]) return nil;
    NSMutableDictionary *phases = [NSMutableDictionary dictionary];
    RLScan scan;
    RLScanFile([NSString stringWithUTF8String:gRLFile], &scan, phases, RLUp());
    return RLSummaryText(&scan, phases, RLUp());
}
// The game run ended (the game returned). The process may live on at the launcher.
static void BO2RL_ModeStop(int result) {
    gRLGame = NO;
    gRLGameStopped = YES;
    BO2RL_Event(@"mode-stop", @"mode=%@ result=%d up=%.0f", gRLMode, result, RLUp());
    NSString *summary = RLLiveSummary();
    if (summary) RLRaw(@"summary", [@"game-run-ended " stringByAppendingString:summary]);
    fflush(stderr);
    if (gRLActive) { RLSetState(@"game_stopped", @YES); RLSetState(@"game_running", @NO); }
}
// The process is ending on purpose ("clean-exit", "restart-for-steam", ...). Writes the end into the log and the index.
static void BO2RL_End(NSString *reason) {
    if (atomic_exchange(&gRLEnded, YES)) return;
    NSString *summary = RLLiveSummary();
    char end[40];
    RLStamp(end);
    BO2RL_Event(@"end", @"reason=%@ up=%.0f mode=%@", reason, RLUp(), gRLMode);
    if (summary) RLRaw(@"summary", summary);
    fflush(stderr);
    if (!gRLActive) return;
    RLSetState(@"state", @"ended");
    RLSetState(@"end_reason", reason);
    char start[40];
    RLStampAt([gRLStartDate timeIntervalSince1970], start);
    RLIndexSet(gRLBase, RLIndexLine([NSString stringWithUTF8String:start], [NSString stringWithUTF8String:end], (long)RLUp(), gRLVersion,
                                    gRLBuild, gRLMode, reason, RLFileSize([NSString stringWithUTF8String:gRLFile]), RLFileSize([NSString stringWithUTF8String:gRLFile]),
                                    @"log", gRLBase, summary ?: @""));
}
static void RLAtExit(void) { BO2RL_End(gRLGameStopped ? @"game-quit-process-exit" : @"process-exit(exit called)"); }

// Starts the session's log. Call first in didFinishLaunching. Returns YES when stderr now goes to the session file.
static BOOL BO2RL_Launch(void) {
    gRLLock = [NSObject new];
    gRLStartUp = CACurrentMediaTime();
    gRLStartDate = [NSDate date];
    gRLQueue = dispatch_queue_create("bo2.runlogs", DISPATCH_QUEUE_SERIAL);
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    gRLVersion = info[@"CFBundleShortVersionString"] ?: @"0";
    gRLBuild = info[@"CFBundleVersion"] ?: @"0";
    const char *cap = getenv("BO2_LOG_CAP_BYTES");
    if (!cap) cap = [NSUserDefaults.standardUserDefaults stringForKey:@"BO2LogCapBytes"].UTF8String;
    if (cap && atoll(cap) > 0) gRLCap = (uint64_t)atoll(cap);
    const char *seg = getenv("BO2_LOG_LIVE_MAX_BYTES");
    if (seg && atoll(seg) > 0) gRLLiveMax = (uint64_t)atoll(seg);

    // Redirect only when the output would be discarded (a Home Screen launch). A console, pipe or file set up by a test harness
    // keeps receiving it; BO2_RUNLOGS_FORCE=1 redirects anyway.
    struct stat out, null;
    BOOL discarded = !fstat(STDERR_FILENO, &out) && !stat("/dev/null", &null) && S_ISCHR(out.st_mode) && out.st_rdev == null.st_rdev;
    if (getenv("BO2_RUNLOGS_FORCE")) discarded = YES;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *docs = [fm URLForDirectory:NSDocumentDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:nil];
    NSURL *support = [fm URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:nil];
    NSURL *caches = [fm URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    snprintf(gRLCaches, sizeof gRLCaches, "%s", caches.fileSystemRepresentation ?: "");
    gRLState = [NSMutableDictionary dictionary];
    gRLDir[0] = 0;
    for (NSURL *root in @[docs ?: [NSNull null], support ?: [NSNull null]]) {
        if (![root isKindOfClass:NSURL.class]) continue;
        NSURL *dir = [root URLByAppendingPathComponent:@"Logs" isDirectory:YES];
        if (RLEnsureDir(dir.fileSystemRepresentation)) {
            snprintf(gRLDir, sizeof gRLDir, "%s", dir.fileSystemRepresentation);
            [dir setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
            break;
        }
    }
    RLInstallObservers();
    RLInstallUIHooks();
    gRLPriorException = NSGetUncaughtExceptionHandler();
    NSSetUncaughtExceptionHandler(RLException);
    if (!gRLDir[0] || !discarded) {
        BO2RL_Event(@"runlogs", @"not redirecting (logs dir %s, stderr discarded %d); lines stay on the console", gRLDir[0] ? gRLDir : "unavailable", discarded);
        dispatch_async(dispatch_get_main_queue(), ^{ [NSTimer scheduledTimerWithTimeInterval:10 repeats:YES block:^(NSTimer *t) { RLHeartbeat(); }]; });
        return NO;
    }

    // What the last session left behind.
    NSDictionary *previous = nil;
    NSData *stateData = [NSData dataWithContentsOfFile:RLPath(@".state.json")];
    if (stateData) previous = [NSJSONSerialization JSONObjectWithData:stateData options:0 error:nil];
    NSString *previousLine = nil, *previousReason = nil;
    NSString *previousBase = [previous[@"file"] isKindOfClass:NSString.class] ? previous[@"file"] : nil;
    if (previousBase) {
        NSString *plain = RLPath([previousBase stringByAppendingString:@".log"]);
        if ([fm fileExistsAtPath:plain]) {
            NSMutableDictionary *phases = [NSMutableDictionary dictionary];
            RLScan scan;
            RLScanFile(plain, &scan, phases, 0);
            previousReason = RLClassify(previous, &scan, previousBase);
            double startUnix = [previous[@"start"] doubleValue], endUnix = RLFileMTime(plain);
            previousLine = [NSString stringWithFormat:@"file=%@ mode=%@ version=%@ build=%@ ran=%.0fs reason=%@", previousBase, previous[@"mode"],
                            previous[@"version"], previous[@"build"], MAX(0, endUnix - startUnix), previousReason];
        }
    }

    // Hard-link rotation: previous-run.log <- last-run.log <- the new file.
    char stamp[24];
    time_t now = time(NULL);
    struct tm tm;
    localtime_r(&now, &tm);
    strftime(stamp, sizeof stamp, "%Y-%m-%d_%H-%M-%S", &tm);
    gRLBase = [NSString stringWithFormat:@"%s_%@_%@_launcher", stamp, gRLVersion, gRLBuild];
    gRLBase = [[gRLBase stringByReplacingOccurrencesOfString:@" " withString:@""] stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
    NSString *path = RLPath([gRLBase stringByAppendingString:@".log"]);
    snprintf(gRLFile, sizeof gRLFile, "%s", path.fileSystemRepresentation);
    if (!freopen(gRLFile, "a", stderr)) {
        gRLFile[0] = 0;
        return NO;
    }
    gRLActive = YES;
    setvbuf(stderr, NULL, _IOFBF, 1 << 16);
    char last[PATH_MAX], prev[PATH_MAX];
    snprintf(last, sizeof last, "%s/last-run.log", gRLCaches);
    snprintf(prev, sizeof prev, "%s/previous-run.log", gRLCaches);
    unlink(prev);
    rename(last, prev);
    unlink(last);
    gRLLinked = link(gRLFile, last) == 0;

    [gRLState setDictionary:@{@"file": gRLBase, @"start": @([gRLStartDate timeIntervalSince1970]), @"pid": @(getpid()), @"version": gRLVersion,
                              @"build": gRLBuild, @"mode": @"launcher", @"state": @"active", @"boot": @(RLBootTime()),
                              @"state_since": @([gRLStartDate timeIntervalSince1970])}];
    RLWriteState();
    RLWriteRunningIndex();
    atexit(RLAtExit);

    char start[40];
    RLStampAt([gRLStartDate timeIntervalSince1970], start);
    fprintf(stderr, "[runlogs] %s session start file=%s.log version=%s build=%s pid=%d dir=Documents/Logs cap_bytes=%llu hardlink=%d\n", start,
            gRLBase.UTF8String, gRLVersion.UTF8String, gRLBuild.UTF8String, getpid(), (unsigned long long)gRLCap, gRLLinked);
    UIDevice *device = UIDevice.currentDevice;
    fprintf(stderr, "[runlogs] %s device model=%s system=%s %s locale=%s\n", start, device.model.UTF8String, device.systemName.UTF8String,
            device.systemVersion.UTF8String, NSLocale.currentLocale.localeIdentifier.UTF8String);
    if (previousLine) {
        fprintf(stderr, "[prev-run] %s %s\n", start, RLRedact(previousLine).UTF8String);
        // A gzip of the previous log is made below, so keep this as plain text where the new log starts.
    } else fprintf(stderr, "[prev-run] %s none (first run with run logs, or the previous log was already finished)\n", start);
    fflush(stderr);

    // Flush once a second, so the file costs one write a second and a crash loses at most that second; and guard against a log that
    // grows without bound (cut to empty; the file is opened for append, so writing carries on).
    static dispatch_source_t flusher;
    flusher = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(flusher, DISPATCH_TIME_NOW, NSEC_PER_SEC, NSEC_PER_SEC / 4);
    dispatch_source_set_event_handler(flusher, ^{
        static unsigned ticks;
        fflush(stderr);
        if (++ticks % 30 == 0 && RLFileSize([NSString stringWithUTF8String:gRLFile]) > gRLLiveMax) {
            truncate(gRLFile, 0);
            BO2RL_Event(@"runlogs", @"live log passed %llu bytes and was cut to empty", (unsigned long long)gRLLiveMax);
        }
    });
    dispatch_resume(flusher);

    dispatch_async(dispatch_get_main_queue(), ^{
        RLHeartbeat();
        static NSTimer *beat;
        beat = [NSTimer scheduledTimerWithTimeInterval:10 repeats:YES block:^(NSTimer *t) { RLHeartbeat(); }];
        static NSTimer *phaseTimer;   // phase changes (joining, match) are logged within 2 s; reading the provider is a few ivars
        phaseTimer = [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *t) { RLPhaseCheck(); }];
        RLInstallMetricKit();
    });
    // Everything else that is over: compress, then keep the folder under the cap.
    dispatch_async(gRLQueue, ^{
        RLSweep(previous);
    });
    return YES;
}

#if TARGET_OS_SIMULATOR
// Simulator test: BO2_RL_SELFTEST=mode[,exit] (environment of the launch) makes the session start a fake "mps" game run
// with [PRESENT]/[unc-*] lines, so the files, index and summaries can be checked without the game.
static void BO2RL_SelfTest(void) {
    const char *spec = getenv("BO2_RL_SELFTEST");
    if (!spec) return;
    NSString *s = [NSString stringWithUTF8String:spec];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if ([s containsString:@"mode"]) {
            BO2RL_ModeStart(@"mps");
            fprintf(stderr, "[fps-session] build=%s mode=mps\n", gRLBuild.UTF8String);
        }
        BO2RL_Event(@"selftest", @"redaction token=abc123 ticket: 999 pin=4444 steam 76561190000000000 mail a@b.com hex 0123456789abcdef0123456789abcdef0123");
        __block int tick = 0;
        [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) {
            ++tick;
            fprintf(stderr, "[PRESENT] hote=1.0 unix=%.3f fen=2.000s soumis=120 soumis_neufs=120 affiches=%d affiches_neufs=100 non_affiches=0 aff/s=%.2f\n",
                    [NSDate.date timeIntervalSince1970], tick % 2 ? 110 : 80, (tick % 2 ? 110 : 80) / 2.0);
            if (tick == 2) fprintf(stderr, "[unc-flow] joined\n");
            if (tick == 3) fprintf(stderr, "[unc-session] connection did not start: server full pin=1234 ticket=abcdef\n");
            if (tick == 4) fprintf(stderr, "[unc-host] match ended, returning to the lobby\n");
            if (tick == 5 && [s containsString:@"crash"]) { fprintf(stderr, "[CRASH] SIGSEGV test\n"); fflush(stderr); }
            if (tick == 6 && [s containsString:@"exit"]) {
                BO2RL_ModeStop(0);
                exit(0);
            }
        }];
    });
}
#endif
