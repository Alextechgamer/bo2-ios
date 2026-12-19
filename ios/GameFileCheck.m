#import "GameFileCheck.h"
#import <CommonCrypto/CommonDigest.h>
#import <stdatomic.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static NSString *const kErrorDomain = @"BO2FileCheck";
static const size_t kReadBlock = 4u << 20;   // 4 MB reads, never a mapping of a whole file

#pragma mark - Plain data classes

@implementation BO2FileProblem
- (NSString *)text {
    NSByteCountFormatter *f = NSByteCountFormatter.new;
    f.countStyle = NSByteCountFormatterCountStyleFile;
    switch (self.kind) {
        case BO2FileMissing: return @"missing";
        case BO2FileWrongSize:
            return [NSString stringWithFormat:@"wrong size (has %@, needs %@)",
                [f stringFromByteCount:(long long)self.actualSize], [f stringFromByteCount:(long long)self.expectedSize]];
        case BO2FileDamaged: return @"damaged (checksum differs)";
        case BO2FileEmpty: return @"empty";
        case BO2FileUnreadable: return @"could not be read";
    }
    return @"";
}
@end
@implementation BO2ModeResult @end
@implementation BO2GroupResult @end

@interface BO2CheckProgress (Copy)
- (BO2CheckProgress *)copyProgress;
@end
@implementation BO2CheckProgress
- (BO2CheckProgress *)copyProgress {
    BO2CheckProgress *c = BO2CheckProgress.new;
    c.phase = self.phase; c.doneBytes = self.doneBytes; c.totalBytes = self.totalBytes;
    c.doneFiles = self.doneFiles; c.totalFiles = self.totalFiles; c.currentPath = self.currentPath;
    return c;
}
@end

@interface BO2LayoutIssue ()
@property(nonatomic, strong) NSArray<NSDictionary *> *ops;   // {from,to} relative to the folder; mkdir and caseOnly optional
@end
@implementation BO2LayoutIssue
- (BOOL)fixable { return self.kind != BO2LayoutZip && self.kind != BO2LayoutBlocked && self.ops.count > 0; }
@end

@implementation BO2CheckReport
- (BOOL)hasFixableIssue { for (BO2LayoutIssue *i in self.layoutIssues) if (i.fixable) return YES; return NO; }
@end

#pragma mark - Catalog model

@interface BO2CatFile : NSObject
@property(nonatomic, copy) NSString *path, *sha;
@property(nonatomic, strong) NSArray<NSString *> *parts;
@property(nonatomic) unsigned long long size;
@property(nonatomic, weak) id group;
@end
@implementation BO2CatFile @end

@interface BO2CatGroup : NSObject
@property(nonatomic, copy) NSString *name;
@property(nonatomic, strong) NSArray<NSString *> *modes;
@property(nonatomic) BOOL language, optional;
@property(nonatomic, strong) NSMutableArray<BO2CatFile *> *files;
@end
@implementation BO2CatGroup @end

static BOOL SafePart(NSString *part) {
    return part.length && ![part isEqual:@"."] && ![part isEqual:@".."] && [part rangeOfString:@"/"].location == NSNotFound &&
        [part rangeOfString:@"\\"].location == NSNotFound && [part rangeOfString:@"\0"].location == NSNotFound;
}
static NSArray<NSString *> *SafeParts(NSString *path) {
    if (!path.length || [path hasPrefix:@"/"]) return nil;
    NSArray *parts = [path componentsSeparatedByString:@"/"];
    for (NSString *p in parts) if (!SafePart(p)) return nil;
    return parts;
}
static BOOL IsHex40(NSString *s) {
    if (s.length != 40) return NO;
    for (NSUInteger i = 0; i < 40; ++i) {
        unichar c = [s characterAtIndex:i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return NO;
    }
    return YES;
}

static NSArray<BO2CatGroup *> *ParseCatalog(NSDictionary *catalog, NSString **problem) {
    NSString *fail = nil;
    NSMutableArray *result = [NSMutableArray array];
    NSArray *groups = [catalog[@"groups"] isKindOfClass:NSArray.class] ? catalog[@"groups"] : nil;
    if (!groups.count) fail = @"The file list inside the app is empty.";
    for (NSDictionary *g in groups) {
        if (fail) break;
        if (![g isKindOfClass:NSDictionary.class] || ![g[@"name"] isKindOfClass:NSString.class] ||
            ![g[@"modes"] isKindOfClass:NSArray.class] || ![g[@"files"] isKindOfClass:NSArray.class]) { fail = @"The file list inside the app is damaged."; break; }
        BO2CatGroup *group = BO2CatGroup.new;
        group.name = g[@"name"]; group.modes = g[@"modes"];
        group.language = [g[@"language"] boolValue]; group.optional = [g[@"optional"] boolValue];
        group.files = [NSMutableArray array];
        for (NSArray *e in g[@"files"]) {
            NSArray *parts = [e isKindOfClass:NSArray.class] && e.count == 3 && [e[0] isKindOfClass:NSString.class] ? SafeParts(e[0]) : nil;
            if (!parts || ![e[1] isKindOfClass:NSNumber.class] || ![e[2] isKindOfClass:NSString.class] || !IsHex40(e[2])) { fail = @"The file list inside the app is damaged."; break; }
            BO2CatFile *file = BO2CatFile.new;
            file.path = e[0]; file.parts = parts; file.size = [e[1] unsignedLongLongValue]; file.sha = e[2]; file.group = group;
            [group.files addObject:file];
        }
        [result addObject:group];
    }
    if (fail) { if (problem) *problem = fail; return nil; }
    return result;
}

#pragma mark - File system helpers

static const char *CPath(NSString *p) { return p.fileSystemRepresentation; }
static BOOL LStatPath(NSString *p, struct stat *st) { return lstat(CPath(p), st) == 0; }
static BOOL IsRealDir(NSString *p) { struct stat st; return LStatPath(p, &st) && S_ISDIR(st.st_mode); }
static BOOL IsRealFile(NSString *p) { struct stat st; return LStatPath(p, &st) && S_ISREG(st.st_mode); }
static BOOL Hidden(NSString *name) { return [name hasPrefix:@"."]; }
static BOOL EqualFold(NSString *a, NSString *b) { return [a compare:b options:NSCaseInsensitiveSearch] == NSOrderedSame; }
// Names exactly as stored, not looked up: a case-insensitive volume answers a lookup of the wrong case.
static NSArray<NSString *> *ListNames(NSString *dir) {
    return [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil];
}
static NSString *Join(NSString *a, NSString *b) { return a.length ? [a stringByAppendingPathComponent:b] : b; }
static BOOL HasLoadableExt(NSString *name) {
    NSString *e = name.pathExtension.lowercaseString;
    return [e isEqual:@"ff"] || [e isEqual:@"ipak"];
}

#pragma mark - The check

@implementation BO2GameFileCheck {
    NSString *_root;
    NSArray<BO2CatGroup *> *_groups;
    NSString *_catalogError;
    NSArray<NSString *> *_modes;
    atomic_bool _cancelled;
    dispatch_queue_t _queue;
    NSMutableDictionary<NSString *, id> *_dirCache;   // absolute directory -> NSSet of names, or NSNull
}

+ (NSDictionary *)catalogFromURL:(NSURL *)url error:(NSError **)error {
    NSData *data = [NSData dataWithContentsOfURL:url options:0 error:error];
    if (!data) return nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:error];
    NSString *problem = nil;
    if (![json isKindOfClass:NSDictionary.class] || !ParseCatalog(json, &problem)) {
        if (error && !*error) *error = [NSError errorWithDomain:kErrorDomain code:1 userInfo:@{NSLocalizedDescriptionKey:problem ?: @"The file list inside the app is damaged."}];
        return nil;
    }
    return json;
}
+ (NSDictionary *)bundledCatalog:(NSError **)error {
    NSURL *url = [NSBundle.mainBundle URLForResource:@"GameFileCatalog" withExtension:@"json"];
    if (!url) {
        if (error) *error = [NSError errorWithDomain:kErrorDomain code:2 userInfo:@{NSLocalizedDescriptionKey:@"This build has no file list, so the files cannot be checked."}];
        return nil;
    }
    return [self catalogFromURL:url error:error];
}

- (instancetype)initWithFolder:(NSURL *)folder catalog:(NSDictionary *)catalog modes:(NSArray<NSString *> *)modes {
    if (!(self = [super init])) return nil;
    _root = folder.path;
    NSString *problem = nil;
    _groups = catalog ? ParseCatalog(catalog, &problem) : nil;
    _catalogError = _groups ? nil : (problem ?: @"This build has no file list, so the files cannot be checked.");
    NSMutableArray *wanted = [NSMutableArray array];
    for (NSString *m in @[@"sps", @"mps", @"zms"]) if (!modes || [modes containsObject:m]) [wanted addObject:m];
    _modes = wanted;
    _queue = dispatch_queue_create("bo2.filecheck", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    _dirCache = [NSMutableDictionary dictionary];
    return self;
}
- (void)cancel { atomic_store(&_cancelled, true); }
- (BOOL)isCancelled { return atomic_load(&_cancelled); }

#pragma mark Layout

- (BOOL)inScope:(BO2CatGroup *)group {
    for (NSString *m in group.modes) if ([_modes containsObject:m]) return YES;
    return NO;
}

// Other languages: language folders with files, present while zone/english is not.
- (NSArray<NSString *> *)otherLanguages {
    NSString *zone = nil;
    for (NSString *n in ListNames(_root) ?: @[]) if ([n isEqual:@"zone"] && IsRealDir(Join(_root, n))) zone = Join(_root, n);
    if (!zone) return @[];
    NSMutableArray *others = [NSMutableArray array];
    BOOL english = NO;
    for (NSString *n in ListNames(zone) ?: @[]) {
        if (Hidden(n) || !IsRealDir(Join(zone, n))) continue;
        if (EqualFold(n, @"all")) continue;
        if (EqualFold(n, @"english")) { english = YES; continue; }
        BOOL hasFile = NO;
        for (NSString *f in ListNames(Join(zone, n)) ?: @[]) if (!Hidden(f) && IsRealFile(Join(Join(zone, n), f))) { hasFile = YES; break; }
        if (hasFile) [others addObject:n];
    }
    return english ? @[] : [others sortedArrayUsingSelector:@selector(compare:)];
}

static BO2LayoutIssue *Blocked(NSString *summary) {
    BO2LayoutIssue *i = BO2LayoutIssue.new;
    i.kind = BO2LayoutBlocked; i.ops = @[]; i.steps = @[]; i.summary = summary;
    return i;
}

// Does this zone folder (or a folder directly below it) hold a file the file list names under zone/? Without a list: any
// non-empty .ff file. Links are not followed.
- (BOOL)zoneHasGameFiles:(NSString *)zone {
    NSMutableSet<NSString *> *known = nil;
    if (_groups) {
        known = [NSMutableSet set];
        for (BO2CatGroup *g in _groups) for (BO2CatFile *f in g.files)
            if (f.parts.count >= 2 && EqualFold(f.parts.firstObject, @"zone")) [known addObject:[f.parts.lastObject lowercaseString]];
    }
    BOOL (^game)(NSString *, NSString *) = ^BOOL(NSString *dir, NSString *name) {
        if (Hidden(name)) return NO;
        struct stat st;
        if (!LStatPath(Join(dir, name), &st) || !S_ISREG(st.st_mode) || st.st_size <= 0) return NO;
        return known ? [known containsObject:name.lowercaseString] : [name.pathExtension.lowercaseString isEqual:@"ff"];
    };
    NSUInteger budget = 4000;
    for (NSString *n in ListNames(zone) ?: @[]) {
        if (!budget--) break;
        if (game(zone, n)) return YES;
        NSString *sub = Join(zone, n);
        if (Hidden(n) || !IsRealDir(sub)) continue;
        for (NSString *m in ListNames(sub) ?: @[]) { if (!budget--) break; if (game(sub, m)) return YES; }
    }
    return NO;
}

- (NSArray<BO2LayoutIssue *> *)layoutIssues {
    NSMutableArray *issues = [NSMutableArray array];
    NSArray<NSString *> *names = ListNames(_root);
    if (!names) return issues;
    NSMutableArray<NSString *> *zones = [NSMutableArray array];
    for (NSString *n in names) if (EqualFold(n, @"zone") && IsRealDir(Join(_root, n))) [zones addObject:n];
    if (zones.count > 1)
        return @[Blocked([NSString stringWithFormat:@"Two folders are named zone with different letter case (%@). Keep one of them.", [zones componentsJoinedByString:@", "]])];
    if (zones.count == 1) { [self caseIssuesInto:issues]; return issues; }

    // No zone folder here. Look for the game folder one or more levels down.
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    NSMutableArray<NSArray *> *queue = [NSMutableArray array];   // {relative path, depth}
    for (NSString *n in names)
        if (!Hidden(n) && IsRealDir(Join(_root, n)) && !EqualFold(n, @"mods") && !EqualFold(n, @"usermaps") && !EqualFold(n, @"players")) [queue addObject:@[n, @1]];
    NSUInteger visited = 0;
    while (queue.count && visited++ < 400) {
        NSString *rel = queue.firstObject[0]; NSUInteger depth = [queue.firstObject[1] unsignedIntegerValue];
        [queue removeObjectAtIndex:0];
        NSString *abs = Join(_root, rel);
        NSArray *inner = ListNames(abs) ?: @[];
        BOOL hasZone = NO;
        // FILES-107: a game folder's zone/ holds game files. A zone/ of something else (a PC tool under Plugins/) does not
        // count, so it can neither block the set ("more than one game folder") nor be moved up.
        for (NSString *n in inner) if (EqualFold(n, @"zone") && IsRealDir(Join(abs, n)) && [self zoneHasGameFiles:Join(abs, n)]) hasZone = YES;
        if (hasZone) { [found addObject:rel]; continue; }
        if (depth >= 4) continue;
        for (NSString *n in inner) if (!Hidden(n) && IsRealDir(Join(abs, n))) [queue addObject:@[Join(rel, n), @(depth + 1)]];
    }
    if (found.count > 1)
        return @[Blocked([NSString stringWithFormat:@"More than one game folder was found (%@). Keep one of them in GameFiles.", [found componentsJoinedByString:@", "]])];
    if (found.count == 1) {
        NSString *rel = found.firstObject, *abs = Join(_root, rel);
        NSMutableArray *ops = [NSMutableArray array], *steps = [NSMutableArray array], *clashes = [NSMutableArray array];
        for (NSString *n in [ListNames(abs) ?: @[] sortedArrayUsingSelector:@selector(compare:)]) {
            if (Hidden(n)) continue;
            struct stat st; if (!LStatPath(Join(abs, n), &st) || S_ISLNK(st.st_mode)) continue;
            for (NSString *r in names) if (EqualFold(r, n)) [clashes addObject:r];
            [ops addObject:@{@"from":Join(rel, n), @"to":n}];
            [steps addObject:[NSString stringWithFormat:@"Move %@ up to %@", Join(rel, n), n]];
        }
        if (clashes.count)
            return @[Blocked([NSString stringWithFormat:@"The game files are inside \"%@\", but GameFiles already has %@. Nothing can be moved without replacing it.", rel, [clashes componentsJoinedByString:@", "]])];
        BO2LayoutIssue *i = BO2LayoutIssue.new; i.kind = BO2LayoutNested; i.ops = ops; i.steps = steps;
        i.summary = [NSString stringWithFormat:@"The game folder was copied one level too deep. The files are in GameFiles/%@, not in GameFiles.", rel];
        return @[i];
    }

    // The contents of zone copied without the zone folder.
    BOOL allOrEnglish = NO; NSUInteger loose = 0;
    NSArray *top = @[@"sound", @"video", @"main", @"maps", @"mods", @"scripts", @"usermaps", @"players", @"zone"];
    NSMutableArray *ops = [NSMutableArray array], *steps = [NSMutableArray array];
    NSMutableSet *lowered = [NSMutableSet set]; BOOL dup = NO;
    for (NSString *n in [names sortedArrayUsingSelector:@selector(compare:)]) {
        if (Hidden(n)) continue;
        struct stat st; if (!LStatPath(Join(_root, n), &st) || S_ISLNK(st.st_mode)) continue;
        BOOL take = NO;
        if (S_ISDIR(st.st_mode)) {
            if (EqualFold(n, @"all") || EqualFold(n, @"english")) { take = YES; allOrEnglish = YES; }
            else if (![top containsObject:n.lowercaseString]) {
                for (NSString *f in ListNames(Join(_root, n)) ?: @[]) if (HasLoadableExt(f) && IsRealFile(Join(Join(_root, n), f))) { take = YES; break; }
            }
        } else if (S_ISREG(st.st_mode) && HasLoadableExt(n)) { take = YES; loose++; }
        if (!take) continue;
        if ([lowered containsObject:n.lowercaseString]) dup = YES;
        [lowered addObject:n.lowercaseString];
        [ops addObject:@{@"from":n, @"to":[@"zone" stringByAppendingPathComponent:n], @"mkdir":@"zone"}];
        [steps addObject:[NSString stringWithFormat:@"Move %@ into a new folder named zone", n]];
    }
    if ((allOrEnglish || loose) && ops.count) {
        if (dup) return @[Blocked(@"The contents of zone were copied without the zone folder, and two of them differ only in letter case. Fix this on your PC.")];
        BO2LayoutIssue *i = BO2LayoutIssue.new; i.kind = BO2LayoutLooseZone; i.ops = ops; i.steps = steps;
        i.summary = @"The contents of the zone folder were copied without the zone folder itself.";
        return @[i];
    }

    // A ZIP that was never extracted.
    NSMutableArray *zips = [NSMutableArray array];
    for (NSString *n in names) {
        if (Hidden(n)) continue;
        NSString *abs = Join(_root, n);
        if (IsRealFile(abs) && EqualFold(n.pathExtension, @"zip")) [zips addObject:n];
        else if (IsRealDir(abs)) for (NSString *f in ListNames(abs) ?: @[]) if (EqualFold(f.pathExtension, @"zip") && IsRealFile(Join(abs, f))) [zips addObject:Join(n, f)];
    }
    if (zips.count) {
        BO2LayoutIssue *i = BO2LayoutIssue.new; i.kind = BO2LayoutZip; i.ops = @[]; i.steps = @[];
        i.summary = [NSString stringWithFormat:@"%@ not extracted. Extract the game files from the ZIP on your PC first, then copy the folder in.",
            zips.count == 1 ? [NSString stringWithFormat:@"%@ is a ZIP file that was", zips.firstObject] : [NSString stringWithFormat:@"%lu ZIP files were", (unsigned long)zips.count]];
        return @[i];
    }
    return issues;
}

// Wrong letter case in the names of catalog files, found by comparing against the names on disk.
- (void)caseIssuesInto:(NSMutableArray *)issues {
    NSMutableDictionary<NSString *, NSArray<NSString *> *> *listing = [NSMutableDictionary dictionary];   // actual relative dir -> names
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSMutableArray<NSDictionary *> *ops = [NSMutableArray array];
    NSMutableArray<NSString *> *blocked = [NSMutableArray array];
    BOOL languageSkipped = [self otherLanguages].count > 0;
    for (BO2CatGroup *group in _groups) {
        if (![self inScope:group] || (group.language && languageSkipped)) continue;
        for (BO2CatFile *file in group.files) {
            NSString *actualDir = @"", *wantedDir = @"";
            for (NSUInteger i = 0; i < file.parts.count; ++i) {
                NSString *want = file.parts[i];
                NSArray *names = listing[actualDir];
                if (!names) {
                    NSString *abs = actualDir.length ? Join(_root, actualDir) : _root;
                    names = IsRealDir(abs) ? (ListNames(abs) ?: @[]) : @[];
                    listing[actualDir] = names;
                }
                NSString *use = nil;
                if ([names containsObject:want]) use = want;
                else {
                    NSMutableArray *like = [NSMutableArray array];
                    for (NSString *n in names) if (EqualFold(n, want)) [like addObject:n];
                    if (like.count == 1) {
                        use = like.firstObject;
                        NSString *key = Join(wantedDir, use);
                        if (![seen containsObject:key]) {
                            [seen addObject:key];
                            [ops addObject:@{@"from":key, @"to":Join(wantedDir, want), @"caseOnly":@YES, @"depth":@(i)}];
                        }
                    } else if (like.count > 1) {
                        NSString *msg = [NSString stringWithFormat:@"%@ and %@", Join(wantedDir, like[0]), like[1]];
                        if (![blocked containsObject:msg]) [blocked addObject:msg];
                    }
                }
                if (!use) break;
                actualDir = Join(actualDir, use);
                wantedDir = Join(wantedDir, want);
            }
        }
    }
    if (blocked.count)
        [issues addObject:Blocked([NSString stringWithFormat:@"Names that differ only in letter case exist side by side (%@). Keep one of each on your PC.", [blocked componentsJoinedByString:@"; "]])];
    if (ops.count) {
        [ops sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"depth"] compare:b[@"depth"]]; }];
        NSMutableArray *steps = [NSMutableArray array];
        for (NSDictionary *op in ops) [steps addObject:[NSString stringWithFormat:@"Rename %@ to %@", op[@"from"], op[@"to"]]];
        BO2LayoutIssue *i = BO2LayoutIssue.new; i.kind = BO2LayoutWrongCase; i.ops = ops; i.steps = steps;
        i.summary = [NSString stringWithFormat:@"%lu file or folder name%@ use the wrong letter case. The game needs the exact case.", (unsigned long)ops.count, ops.count == 1 ? @"" : @"s"];
        [issues addObject:i];
    }
}

- (NSUInteger)applyLayoutFixes:(NSArray<BO2LayoutIssue *> *)issues error:(NSError **)error {
    NSUInteger moved = 0;
    for (BO2LayoutIssue *issue in issues) {
        if (!issue.fixable) continue;
        for (NSDictionary *op in issue.ops) {
            NSString *fail = nil;
            NSString *from = op[@"from"], *to = op[@"to"], *mk = op[@"mkdir"];
            if (!SafeParts(from) || !SafeParts(to) || (mk && !SafeParts(mk))) fail = @"A path was not safe, so nothing more was changed.";
            if (!fail && mk) {
                NSString *abs = Join(_root, mk); struct stat st;
                if (!LStatPath(abs, &st)) { if (mkdir(CPath(abs), 0755) != 0) fail = [NSString stringWithFormat:@"Could not create the folder %@.", mk]; }
                else if (!S_ISDIR(st.st_mode)) fail = [NSString stringWithFormat:@"%@ already exists and is not a folder.", mk];
            }
            struct stat src, dst;
            NSString *absFrom = Join(_root, from), *absTo = Join(_root, to);
            if (!fail && (!LStatPath(absFrom, &src) || S_ISLNK(src.st_mode))) fail = [NSString stringWithFormat:@"%@ is no longer there, so nothing more was changed.", from];
            if (!fail) {
                if ([op[@"caseOnly"] boolValue]) {
                    // On a case-insensitive volume the new name already "exists": it is the same item. Anything else is refused.
                    if (LStatPath(absTo, &dst) && !(dst.st_dev == src.st_dev && dst.st_ino == src.st_ino)) fail = [NSString stringWithFormat:@"%@ already exists.", to];
                    else if (rename(CPath(absFrom), CPath(absTo)) != 0) fail = [NSString stringWithFormat:@"Could not rename %@.", from];
                } else if (renamex_np(CPath(absFrom), CPath(absTo), RENAME_EXCL) != 0) {
                    fail = errno == EEXIST ? [NSString stringWithFormat:@"%@ already exists, so it was not replaced.", to] : [NSString stringWithFormat:@"Could not move %@.", from];
                }
            }
            if (fail) {
                if (error) *error = [NSError errorWithDomain:kErrorDomain code:3 userInfo:@{NSLocalizedDescriptionKey:fail}];
                return moved;
            }
            ++moved;
        }
    }
    return moved;
}

#pragma mark Passes

- (NSSet<NSString *> *)namesIn:(NSString *)dir {
    id cached = _dirCache[dir];
    if (cached) return cached == NSNull.null ? nil : cached;
    NSSet *set = IsRealDir(dir) ? [NSSet setWithArray:ListNames(dir) ?: @[]] : nil;
    _dirCache[dir] = set ?: NSNull.null;
    return set;
}
// The file's path when every part exists with exactly this spelling, and no part is a link.
- (NSString *)exactPath:(BO2CatFile *)file {
    NSString *dir = _root;
    for (NSUInteger i = 0; i + 1 < file.parts.count; ++i) {
        if (![[self namesIn:dir] containsObject:file.parts[i]]) return nil;
        dir = Join(dir, file.parts[i]);
        if (![self namesIn:dir]) return nil;   // not a real directory (a link or a file)
    }
    return [[self namesIn:dir] containsObject:file.parts.lastObject] ? Join(dir, file.parts.lastObject) : nil;
}

static NSString *HexSHA1OfFile(NSString *path, unsigned long long expectedSize, atomic_bool *cancel, void (^step)(unsigned long long), BOOL *failed, BOOL *stopped) {
    *failed = NO; *stopped = NO;
    int fd = open(CPath(path), O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) { *failed = YES; return nil; }
    fcntl(fd, F_NOCACHE, 1);   // a checksum pass should not push other data out of the cache
    void *block = malloc(kReadBlock);
    CC_SHA1_CTX ctx; CC_SHA1_Init(&ctx);
    unsigned long long total = 0;
    for (;;) {
        @autoreleasepool {
            if (atomic_load(cancel)) { *stopped = YES; break; }
            ssize_t n = read(fd, block, kReadBlock);
            if (n < 0) { if (errno == EINTR) continue; *failed = YES; break; }
            if (n == 0) break;
            CC_SHA1_Update(&ctx, block, (CC_LONG)n);
            total += (unsigned long long)n;
            step((unsigned long long)n);
        }
    }
    free(block); close(fd);
    if (*failed || *stopped) return nil;
    if (total != expectedSize) { *failed = YES; return nil; }   // the file changed while it was read
    unsigned char d[CC_SHA1_DIGEST_LENGTH]; CC_SHA1_Final(d, &ctx);
    NSMutableString *s = [NSMutableString stringWithCapacity:40];
    for (int i = 0; i < CC_SHA1_DIGEST_LENGTH; ++i) [s appendFormat:@"%02x", d[i]];
    return s;
}

- (void)startWithProgress:(void (^)(BO2CheckProgress *))progress completion:(void (^)(BO2CheckReport *))completion {
    dispatch_queue_t out = self.callbackQueue ?: dispatch_get_main_queue();
    dispatch_async(_queue, ^{
        BO2CheckReport *report = [self run:^(BO2CheckProgress *p) { if (progress) dispatch_async(out, ^{ progress(p); }); }];
        dispatch_async(out, ^{ completion(report); });
    });
}

- (BO2CheckReport *)checkNowSizesOnly {
    self.skipChecksums = YES;
    return [self run:^(BO2CheckProgress *p) {}];
}

- (BO2CheckReport *)run:(void (^)(BO2CheckProgress *))report {
    BO2CheckReport *result = BO2CheckReport.new;
    result.layoutIssues = @[]; result.modes = @[]; result.optionalGroups = @[]; result.problems = @[]; result.otherLanguages = @[];
    if (!_groups) { result.catalogOK = NO; result.catalogError = _catalogError; return result; }
    result.catalogOK = YES;
    struct stat rs;
    result.folderMissing = !(stat(CPath(_root), &rs) == 0 && S_ISDIR(rs.st_mode));
    BO2CheckProgress *p = BO2CheckProgress.new; p.phase = BO2CheckPhaseLayout; p.currentPath = @"";
    report([p copyProgress]);

    result.layoutIssues = result.folderMissing ? @[] : [self layoutIssues];
    NSMutableArray<BO2ModeResult *> *modeResults = [NSMutableArray array];
    if (result.hasFixableIssue) {
        // Everything would read as missing. Fix the folder first, then check.
        result.filesNotChecked = YES;
        for (NSString *m in _modes) { BO2ModeResult *r = BO2ModeResult.new; r.mode = m; r.status = BO2ModeNotReady; r.problems = @[]; [modeResults addObject:r]; }
        result.modes = modeResults;
        return result;
    }
    NSArray<NSString *> *otherLanguages = result.folderMissing ? @[] : [self otherLanguages];
    result.otherLanguages = otherLanguages;
    BOOL languageSkipped = otherLanguages.count > 0;

    NSMutableArray<BO2CatFile *> *files = [NSMutableArray array];
    for (BO2CatGroup *g in _groups) {
        if (![self inScope:g] || (g.language && languageSkipped)) continue;
        [files addObjectsFromArray:g.files];
    }

    // 1. Sizes.
    p.phase = BO2CheckPhaseSizes; p.totalFiles = files.count;
    NSMutableDictionary<NSString *, BO2FileProblem *> *problems = [NSMutableDictionary dictionary];   // by path
    NSMutableArray<BO2CatFile *> *sized = [NSMutableArray array];
    unsigned long long hashBytes = 0;
    CFAbsoluteTime lastReport = 0;
    NSUInteger found = 0, done = 0;
    unsigned long long presentBytes = 0;
    for (BO2CatFile *file in files) {
        if ([self isCancelled]) break;
        BO2CatGroup *g = file.group;
        BO2FileProblem *prob = nil;
        NSString *abs = result.folderMissing ? nil : [self exactPath:file];
        struct stat st;
        if (!abs || !LStatPath(abs, &st) || !S_ISREG(st.st_mode)) {
            prob = BO2FileProblem.new; prob.kind = BO2FileMissing;
        } else {
            ++found; presentBytes += (unsigned long long)st.st_size;
            if (access(CPath(abs), R_OK) != 0) { prob = BO2FileProblem.new; prob.kind = BO2FileUnreadable; prob.actualSize = (unsigned long long)st.st_size; }
            else if ((unsigned long long)st.st_size != file.size) { prob = BO2FileProblem.new; prob.kind = BO2FileWrongSize; prob.actualSize = (unsigned long long)st.st_size; }
            else { [sized addObject:file]; hashBytes += file.size; }
        }
        if (prob) { prob.path = file.path; prob.expectedSize = file.size; prob.optional = g.optional; prob.group = g.name; problems[file.path] = prob; }
        ++done;
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - lastReport > 0.1) { lastReport = now; p.doneFiles = done; p.currentPath = file.path; report([p copyProgress]); }
    }
    result.anyGameFiles = found > 0;
    result.presentBytes = presentBytes;
    BOOL sizesComplete = ![self isCancelled];
    result.sizesChecked = sizesComplete;

    // 2. Checksums of every file whose size matched.
    BOOL checksumsComplete = NO;
    if (sizesComplete && !self.skipChecksums) {
        p.phase = BO2CheckPhaseChecksums; p.totalBytes = hashBytes; p.doneBytes = 0; p.totalFiles = sized.count; p.doneFiles = 0;
        __block unsigned long long doneBytes = 0;
        __block CFAbsoluteTime last = 0;
        BO2CheckProgress *shared = p;
        BOOL stopped = NO;
        for (BO2CatFile *file in sized) {
            shared.currentPath = file.path;
            BOOL failed = NO, cut = NO;
            NSString *hex = HexSHA1OfFile([self exactPath:file], file.size, &_cancelled, ^(unsigned long long n) {
                doneBytes += n;
                CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
                if (now - last > 0.1) { last = now; BO2CheckProgress *q = [shared copyProgress]; q.doneBytes = doneBytes; report(q); }
            }, &failed, &cut);
            if (cut) { stopped = YES; break; }
            BO2CatGroup *g = file.group;
            if (failed || ![hex isEqual:file.sha]) {
                BO2FileProblem *prob = BO2FileProblem.new; prob.path = file.path; prob.expectedSize = file.size; prob.actualSize = file.size;
                prob.kind = failed ? BO2FileUnreadable : BO2FileDamaged; prob.optional = g.optional; prob.group = g.name;
                problems[file.path] = prob;
            }
            shared.doneFiles++;
        }
        checksumsComplete = !stopped;
        p.doneBytes = doneBytes; report([p copyProgress]);
    }
    result.checksumsChecked = checksumsComplete;
    result.cancelled = [self isCancelled];

    // 3. Language files of another language: only that they are not empty.
    NSMutableArray<BO2FileProblem *> *emptyProblems = [NSMutableArray array];
    for (NSString *lang in otherLanguages) {
        NSString *dir = Join(Join(_root, @"zone"), lang);
        for (NSString *f in [ListNames(dir) ?: @[] sortedArrayUsingSelector:@selector(compare:)]) {
            struct stat st;
            if (Hidden(f) || !LStatPath(Join(dir, f), &st) || !S_ISREG(st.st_mode) || st.st_size > 0) continue;
            BO2FileProblem *prob = BO2FileProblem.new; prob.path = [NSString stringWithFormat:@"zone/%@/%@", lang, f];
            prob.kind = BO2FileEmpty; prob.group = @"Language files"; [emptyProblems addObject:prob];
        }
    }

    // 4. Per mode and per optional pack.
    NSMutableArray<BO2FileProblem *> *allProblems = [NSMutableArray array];
    NSMutableSet<NSString *> *listed = [NSMutableSet set];
    unsigned long long fetch = 0;
    for (NSString *m in _modes) {
        BO2ModeResult *r = BO2ModeResult.new; r.mode = m; r.languageUnchecked = languageSkipped;
        NSMutableArray *mp = [NSMutableArray array];
        for (BO2CatGroup *g in _groups) {
            if (g.optional || ![g.modes containsObject:m] || (g.language && languageSkipped)) continue;
            for (BO2CatFile *f in g.files) {
                ++r.fileCount;
                BO2FileProblem *prob = problems[f.path];
                if (!prob) continue;
                [mp addObject:prob];
                if (prob.kind == BO2FileMissing) ++r.missing; else if (prob.kind == BO2FileWrongSize) ++r.wrongSize; else ++r.damaged;
                if (![listed containsObject:f.path]) { [listed addObject:f.path]; [allProblems addObject:prob]; fetch += f.size; }
            }
        }
        for (BO2FileProblem *e in emptyProblems) { [mp addObject:e]; ++r.damaged; }
        r.problems = mp;
        // A check stopped during the size pass has not seen every file: never "ready" or "sizes match".
        if (r.fileCount == 0 || r.missing || r.wrongSize || r.damaged || !sizesComplete) r.status = BO2ModeNotReady;
        else r.status = checksumsComplete ? BO2ModeReady : BO2ModeSizesMatch;
        [modeResults addObject:r];
    }
    [allProblems addObjectsFromArray:emptyProblems];
    NSMutableArray<BO2GroupResult *> *optionals = [NSMutableArray array];
    for (BO2CatGroup *g in _groups) {
        if (!g.optional || ![self inScope:g]) continue;
        BO2GroupResult *gr = BO2GroupResult.new; gr.name = g.name; gr.optional = YES; gr.fileCount = g.files.count;
        for (BO2CatFile *f in g.files) {
            BO2FileProblem *prob = problems[f.path];
            if (!prob) { ++gr.present; continue; }
            if (prob.kind == BO2FileMissing) ++gr.missing;
            else if (prob.kind == BO2FileWrongSize) { ++gr.wrongSize; ++gr.present; }
            else { ++gr.damaged; ++gr.present; }
            [allProblems addObject:prob];
        }
        [optionals addObject:gr];
    }
    result.modes = modeResults; result.optionalGroups = optionals; result.problems = allProblems; result.bytesToFetch = fetch;
    return result;
}
@end
