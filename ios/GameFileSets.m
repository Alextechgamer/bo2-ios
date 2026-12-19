#import "GameFileSets.h"
#import "GameFileCheck.h"
#include "InstalledContent.h"
#include <sys/stat.h>
#include <errno.h>
#include <string.h>
#include <stdio.h>

NSString *const BO2GameSetSteamName = @"Steam";
NSString *const BO2GameSetFlatCopyName = @"PC copy";
NSString *const BO2GameSetChosenKey = @"BO2GameSetChosen";
static NSString *const kMigratedKey = @"BO2GameFilesMovedToDocuments";   // the hidden Steam folder was moved (or there was none)
static NSString *const kMappedKey = @"BO2GameSetOldSourceMapped";        // BO2GameFilesLastSource was mapped to a set
static NSString *const kOldDownloadName = @"BO2GameFiles";
static NSString *const kBundleID = @"bundle", *const kOldDownloadID = @"old-download";

static BOOL IsRealDir(NSString *path) { struct stat st; return lstat(path.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode); }
static BOOL Exists(NSString *path) { struct stat st; return lstat(path.fileSystemRepresentation, &st) == 0; }
static NSString *SetID(NSString *name) { return [@"set:" stringByAppendingString:name]; }

@implementation BO2GameSet
- (BOOL)fromSteam {
    return self.kind == BO2GameSetOldDownload || (self.kind == BO2GameSetFolder && [self.folder.lastPathComponent isEqualToString:BO2GameSetSteamName]);
}
@end

@implementation BO2GameSetPlaces
+ (instancetype)app {
    BO2GameSetPlaces *p = BO2GameSetPlaces.new;
    NSFileManager *files = NSFileManager.defaultManager;
    p.gameFiles = BO2ImportFolder(nil) ?: [[files URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject
                                            URLByAppendingPathComponent:@"GameFiles" isDirectory:YES];
    p.support = [files URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:nil]
        ?: [files URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    p.bundledGame = [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"Game" isDirectory:YES];
    p.defaults = NSUserDefaults.standardUserDefaults;
    p.catalog = BO2AppGameFileCatalog();
    NSURL *receipt = [NSBundle.mainBundle URLForResource:@"SteamOwnership" withExtension:@"plist"];
    p.receipt = receipt ? [NSDictionary dictionaryWithContentsOfURL:receipt] : nil;
    return p;
}
@end

#pragma mark Listing

static BO2GameSet *MakeSet(BO2GameSetKind kind, NSString *identifier, NSString *title, NSURL *folder) {
    BO2GameSet *s = BO2GameSet.new;
    s.kind = kind; s.identifier = identifier; s.title = title; s.folder = folder;
    return s;
}

NSArray<BO2GameSet *> *BO2ListGameSetsIn(BO2GameSetPlaces *places) {
    NSMutableArray<BO2GameSet *> *sets = [NSMutableArray array];
    NSString *root = places.gameFiles.path;
    NSArray<NSString *> *names = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:nil]
        sortedArrayUsingSelector:@selector(localizedStandardCompare:)] ?: @[];
    if ([names containsObject:BO2GameSetSteamName] && IsRealDir([root stringByAppendingPathComponent:BO2GameSetSteamName]))
        [sets addObject:MakeSet(BO2GameSetFolder, SetID(BO2GameSetSteamName), @"Steam download",
                                [places.gameFiles URLByAppendingPathComponent:BO2GameSetSteamName isDirectory:YES])];
    for (NSString *name in names) {
        if ([name hasPrefix:@"."] || [name isEqualToString:BO2GameSetSteamName]) continue;
        if (!IsRealDir([root stringByAppendingPathComponent:name])) continue;   // files and links are not sets
        [sets addObject:MakeSet(BO2GameSetFolder, SetID(name), name, [places.gameFiles URLByAppendingPathComponent:name isDirectory:YES])];
    }
    NSURL *old = [places.support URLByAppendingPathComponent:kOldDownloadName isDirectory:YES];
    if (IsRealDir(old.path)) [sets addObject:MakeSet(BO2GameSetOldDownload, kOldDownloadID, @"Steam download (old place)", old)];
    if (places.bundledGame && IsRealDir(places.bundledGame.path))
        [sets addObject:MakeSet(BO2GameSetBundled, kBundleID, @"Built into the app", places.bundledGame)];
    return sets;
}
NSArray<BO2GameSet *> *BO2ListGameSets(void) { return BO2ListGameSetsIn(BO2GameSetPlaces.app); }

#pragma mark Moving old layouts

NSString *BO2MigrateHiddenGameFilesIn(BO2GameSetPlaces *places) {
    if ([places.defaults boolForKey:kMigratedKey]) return @"done";
    NSFileManager *files = NSFileManager.defaultManager;
    [files createDirectoryAtURL:places.gameFiles withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *old = [places.support URLByAppendingPathComponent:kOldDownloadName].path;
    NSString *oldPartial = [places.support URLByAppendingPathComponent:@"BO2GameFiles.partial"].path;
    NSString *dest = [places.gameFiles URLByAppendingPathComponent:BO2GameSetSteamName].path;
    NSString *destPartial = [places.gameFiles URLByAppendingPathComponent:@".Steam.partial"].path;
    // A first download that was paused: its journals (Application Support/BO2GameFiles.download) name files by their
    // place in Steam's manifest, not by path, so the half-done folder moves with them intact.
    if (Exists(oldPartial) && !Exists(destPartial)) {
        int r = rename(oldPartial.fileSystemRepresentation, destPartial.fileSystemRepresentation);
        fprintf(stderr, "[files] migrate BO2GameFiles.partial -> GameFiles/.Steam.partial: %s\n", r == 0 ? "ok" : strerror(errno));
    }
    if (!Exists(old)) {
        // Done only when no paused download is left behind either (its rename can fail, or GameFiles/.Steam.partial can
        // already exist): otherwise the next launch tries again (FILES-107 review 5).
        if (!Exists(oldPartial)) [places.defaults setBool:YES forKey:kMigratedKey];
        return @"none";
    }
    // One rename on the same volume: atomic, no copy, no free space. An existing non-empty GameFiles/Steam is never
    // replaced (rename fails with ENOTEMPTY/EEXIST); an empty one is.
    if (rename(old.fileSystemRepresentation, dest.fileSystemRepresentation) == 0) {
        [[NSURL fileURLWithPath:dest isDirectory:YES] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
        [places.defaults setBool:YES forKey:kMigratedKey];
        fprintf(stderr, "[files] migrate BO2GameFiles -> GameFiles/Steam: ok\n");
        return @"ok";
    }
    const int failure = errno;
    fprintf(stderr, "[files] migrate BO2GameFiles -> GameFiles/Steam: kept (%d %s)\n", failure, strerror(failure));
    return [NSString stringWithFormat:@"kept (%d)", failure];
}
NSString *BO2MigrateHiddenGameFiles(void) { return BO2MigrateHiddenGameFilesIn(BO2GameSetPlaces.app); }

static BOOL HasZoneFolder(NSString *dir) {
    for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] ?: @[])
        if ([n caseInsensitiveCompare:@"zone"] == NSOrderedSame && IsRealDir([dir stringByAppendingPathComponent:n])) return YES;
    return NO;
}

// A PC copy being moved carries this file until its zone/ (moved last) is in place, so an interrupted move resumes into
// the same folder on the next launch instead of starting "PC copy 2" (FILES-107 sim e4).
static NSString *const kMovingMarker = @".bo2-moving";

NSUInteger BO2MoveFlatCopyIn(BO2GameSetPlaces *places) {
    NSString *root = places.gameFiles.path;
    NSFileManager *files = NSFileManager.defaultManager;
    NSArray<NSString *> *rootNames = [[files contentsOfDirectoryAtPath:root error:nil]
        sortedArrayUsingSelector:@selector(localizedStandardCompare:)] ?: @[];
    NSString *name = nil;   // a move that was interrupted
    for (NSString *n in rootNames)
        if ([n hasPrefix:BO2GameSetFlatCopyName] && IsRealDir([root stringByAppendingPathComponent:n]) &&
            Exists([[root stringByAppendingPathComponent:n] stringByAppendingPathComponent:kMovingMarker])) { name = n; break; }
    if (!HasZoneFolder(root)) {
        // zone/ moves last, so a marker without a zone/ left in GameFiles means the move had finished.
        if (name) unlink([[root stringByAppendingPathComponent:name] stringByAppendingPathComponent:kMovingMarker].fileSystemRepresentation);
        return 0;
    }
    if (BO2GameFolderStillChanging(places.gameFiles)) return 0;   // a copy is running: touch nothing yet
    NSString *dest;
    if (name) {
        dest = [root stringByAppendingPathComponent:name];
        fprintf(stderr, "[files] flat copy in GameFiles: resuming the move into GameFiles/%s\n", name.UTF8String);
    } else {
        name = BO2GameSetFlatCopyName;
        for (int n = 2; Exists([root stringByAppendingPathComponent:name]) && n < 100; ++n)
            name = [NSString stringWithFormat:@"%@ %d", BO2GameSetFlatCopyName, n];
        dest = [root stringByAppendingPathComponent:name];
        if (mkdir(dest.fileSystemRepresentation, 0755) != 0) {
            fprintf(stderr, "[files] flat copy in GameFiles: could not create %s: %s\n", name.UTF8String, strerror(errno));
            return 0;
        }
    }
    NSString *marker = [dest stringByAppendingPathComponent:kMovingMarker];
    if (!Exists(marker) && ![[NSData data] writeToFile:marker atomically:NO]) {
        fprintf(stderr, "[files] flat copy in GameFiles: could not mark %s\n", name.UTF8String);
        return 0;
    }
    NSMutableArray<NSString *> *order = [NSMutableArray array];
    NSMutableArray<NSString *> *zones = [NSMutableArray array];
    for (NSString *n in [files contentsOfDirectoryAtPath:root error:nil] ?: @[]) {
        if ([n hasPrefix:@"."] || [n isEqualToString:name] || [n isEqualToString:BO2GameSetSteamName]) continue;
        NSString *from = [root stringByAppendingPathComponent:n];
        if ([n caseInsensitiveCompare:@"zone"] == NSOrderedSame) { [zones addObject:n]; continue; }
        if (IsRealDir(from) && HasZoneFolder(from)) continue;   // a set of its own
        if ([n hasPrefix:BO2GameSetFlatCopyName] && IsRealDir(from) && Exists([from stringByAppendingPathComponent:kMovingMarker])) continue;
        [order addObject:n];
    }
    [order addObjectsFromArray:zones];   // zone/ last: while it is still in GameFiles, the move is not finished
    NSUInteger moved = 0;
    BOOL zoneMoved = NO;
    for (NSString *n in order) {
        NSString *from = [root stringByAppendingPathComponent:n];
        if (rename(from.fileSystemRepresentation, [dest stringByAppendingPathComponent:n].fileSystemRepresentation) == 0) {
            ++moved;
            if ([zones containsObject:n]) zoneMoved = YES;
        } else fprintf(stderr, "[files] flat copy: %s not moved: %s\n", n.UTF8String, strerror(errno));
    }
    if (zoneMoved) unlink(marker.fileSystemRepresentation);
    fprintf(stderr, "[files] flat copy in GameFiles moved into GameFiles/%s: %lu item(s)%s\n", name.UTF8String, (unsigned long)moved,
            zoneMoved ? "" : " (not finished; resumes next launch)");
    return moved;
}

#pragma mark Status

static NSString *ModeName(NSString *mode) {
    return @{@"sps":@"Campaign", @"mps":@"Multiplayer", @"zms":@"Zombies"}[mode] ?: mode;
}
static NSString *Bytes(unsigned long long bytes) {
    return [NSByteCountFormatter stringFromByteCount:(long long)bytes countStyle:NSByteCountFormatterCountStyleFile];
}

@implementation BO2GameSetModeStatus
- (NSString *)line {
    if (self.usable) return [NSString stringWithFormat:@"%@: complete", ModeName(self.mode)];
    if (!self.missingFiles) return [NSString stringWithFormat:@"%@: missing files", ModeName(self.mode)];
    return [NSString stringWithFormat:@"%@: missing %lu file%@ (%@)", ModeName(self.mode), (unsigned long)self.missingFiles,
            self.missingFiles == 1 ? @"" : @"s", Bytes(self.missingBytes)];
}
@end

@implementation BO2GameSetStatus
- (BO2GameSetModeStatus *)statusForMode:(NSString *)mode {
    for (BO2GameSetModeStatus *m in self.modes) if ([m.mode isEqualToString:mode]) return m;
    return nil;
}
@end

static unsigned long long FolderBytes(NSString *path, int depth, NSUInteger *budget) {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return 0;
    if (!S_ISDIR(st.st_mode)) return S_ISREG(st.st_mode) ? (unsigned long long)st.st_size : 0;
    if (depth > 16) return 0;
    unsigned long long total = 0;
    for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:nil] ?: @[]) {
        if (!*budget) break;
        --*budget;
        total += FolderBytes([path stringByAppendingPathComponent:n], depth + 1, budget);
    }
    return total;
}

BOOL BO2DLCZonePresent(NSURL *folder, const char *zoneName) {
    if (!zoneName) return NO;
    NSString *name = @(zoneName);
    NSFileManager *files = NSFileManager.defaultManager;
    // zone may be a link (the game folder); follow it, as the runtime does.
    NSString *zone = [folder URLByAppendingPathComponent:@"zone" isDirectory:YES].URLByResolvingSymlinksInPath.path;
    BOOL (^present)(NSString *) = ^BOOL(NSString *dir) {
        struct stat st;
        return stat([dir stringByAppendingPathComponent:name].fileSystemRepresentation, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0;
    };
    if (present(zone)) return YES;
    NSUInteger n = 0;
    for (NSString *child in [files contentsOfDirectoryAtPath:zone error:nil] ?: @[]) {
        if ([child hasPrefix:@"."] || ++n > 64) continue;
        if (present([zone stringByAppendingPathComponent:child])) return YES;
    }
    return NO;
}

// One part of a pack (its Multiplayer or its Zombies app id): the files the game in this app looks for, and ownership.
// The Multiplayer part counts only its MP file and the Zombies part only its ZM file (FILES-107 review 3), as
// runtime/integ/steam_dlc_table.h now does. While the app carries game frameworks older than that table
// (BO2_RUNTIME_DLCZM_NAMES 0), the Zombies part is seen by the game only through the pack's old name (zmOldZone,
// the MP load file), so the line says so instead of promising a pack the game keeps hidden (FILES-107 sim g).
// The rebuilt runtime also takes the old Zombies guess dlcN_load_zm.ff (altZone), so the line counts it too (REVIEW-108 2).
static NSString *DLCPartText(NSURL *folder, unsigned app, const char *zone, const char *oldZone, const char *altZone,
                             NSDictionary *receipt, NSArray *owned, NSArray *installed) {
    BOOL files = BO2DLCZonePresent(folder, zone);
    BOOL seen = files;
#if BO2_RUNTIME_DLCZM_NAMES
    if (!files && altZone) seen = files = BO2DLCZonePresent(folder, altZone);
#else
    (void)altZone;
    if (oldZone) seen = files && BO2DLCZonePresent(folder, oldZone);
#endif
    BOOL own = NO;
    for (NSNumber *a in [owned arrayByAddingObjectsFromArray:installed]) if ([a isKindOfClass:NSNumber.class] && a.unsignedIntValue == app) own = YES;
    if (!receipt) {
        if (!files) return nil;
        return seen ? @"files here, ownership checked when the game starts" : @"files here, not used by the game in this version";
    }
    if (files && own) return seen ? @"files here, you own it: playable" : @"files here, you own it, not used by the game in this version";
    if (files) return @"files here, not owned: hidden in the game";
    if (own) return @"owned, files missing";
    return nil;
}

NSArray<NSString *> *BO2DLCLinesForFolder(NSURL *folder, NSDictionary *receipt) {
    NSMutableArray *lines = [NSMutableArray array];
    NSArray *owned = [receipt[@"owned"] isKindOfClass:NSArray.class] ? receipt[@"owned"] : @[];
    NSArray *installed = [receipt[@"installed"] isKindOfClass:NSArray.class] ? receipt[@"installed"] : @[];
    for (unsigned i = 0; i < kBO2DLCPackCount; ++i) {
        const BO2DLCPack *pack = &kBO2DLCPacks[i];
        NSString *mp = pack->mpApp && pack->mpZone ? DLCPartText(folder, pack->mpApp, pack->mpZone, NULL, NULL, receipt, owned, installed) : nil;
        NSString *zm = pack->zmApp && pack->zmZone ? DLCPartText(folder, pack->zmApp, pack->zmZone, pack->zmOldZone, pack->zmAltZone, receipt, owned, installed) : nil;
        if (mp && zm && [mp isEqualToString:zm]) [lines addObject:[NSString stringWithFormat:@"%s: %@", pack->name, mp]];
        else if (mp && zm) {
            [lines addObject:[NSString stringWithFormat:@"%s (Multiplayer): %@", pack->name, mp]];
            [lines addObject:[NSString stringWithFormat:@"%s (Zombies): %@", pack->name, zm]];
        } else if (mp || zm) [lines addObject:[NSString stringWithFormat:@"%s%@: %@", pack->name,
                                               pack->mpApp && pack->zmApp ? (mp ? @" (Multiplayer)" : @" (Zombies)") : @"", mp ?: zm]];
    }
    return lines;
}

// Blocks only on a needed file that is missing, empty or unreadable (the same rule as GameFileImport.m).
static BOOL Blocks(BO2FileProblem *problem) {
    if (problem.optional) return NO;
    switch (problem.kind) {
        case BO2FileMissing: case BO2FileEmpty: case BO2FileUnreadable: return YES;
        case BO2FileWrongSize: return problem.actualSize == 0;
        case BO2FileDamaged: return NO;
    }
    return NO;
}

// The layout of a PC copy is fixed before it is looked at; the Steam download and the bundle are used as they are.
static BOOL Prepare(BO2GameSet *set, NSDictionary *catalog, BOOL *changing, NSUInteger *fixed) {
    if (set.kind != BO2GameSetFolder || set.fromSteam) return YES;
    if (BO2GameFolderStillChanging(set.folder)) { if (changing) *changing = YES; return NO; }
    NSUInteger n = BO2FixGameFolderLayout(set.folder, catalog);
    if (fixed) *fixed += n;
    return YES;
}

BO2GameSetStatus *BO2GameSetStatusIn(BO2GameSetPlaces *places, BO2GameSet *set, NSArray<NSString *> *modes) {
    BO2GameSetStatus *status = BO2GameSetStatus.new;
    status.set = set;
    NSUInteger budget = 200000;
    status.totalBytes = FolderBytes(set.folder.path, 0, &budget);
    NSString *language = [places.catalog[@"language"] isKindOfClass:NSString.class] ? places.catalog[@"language"] : @"english";
    status.language = language.capitalizedString;
    BOOL changing = NO;
    if (!Prepare(set, places.catalog, &changing, NULL)) {
        status.stillChanging = changing;
        status.modes = @[]; status.dlcLines = @[];
        return status;
    }
    NSMutableArray *results = [NSMutableArray array];
    for (NSString *mode in modes) {
        BO2GameSetModeStatus *m = BO2GameSetModeStatus.new;
        m.mode = mode;
        m.usable = set.kind == BO2GameSetBundled || BO2GameFolderUsable(set.folder, @[mode], places.catalog, NULL);
        if (!m.usable && places.catalog) {
            BO2GameFileCheck *check = [[BO2GameFileCheck alloc] initWithFolder:set.folder catalog:places.catalog modes:@[mode]];
            BO2CheckReport *report = [check checkNowSizesOnly];
            for (BO2FileProblem *p in report.problems) if (Blocks(p)) { m.missingFiles++; m.missingBytes += p.expectedSize; }
            if (report.otherLanguages.count)
                status.language = [NSString stringWithFormat:@"%@ (not found; %@ files were not checked)", language.capitalizedString,
                                   [report.otherLanguages componentsJoinedByString:@", "].capitalizedString];
        }
        [results addObject:m];
    }
    status.modes = results;
    status.dlcLines = BO2DLCLinesForFolder(set.folder, places.receipt);
    return status;
}

NSArray<BO2GameSetStatus *> *BO2GameSetStatuses(NSArray<NSString *> *modes) {
    BO2GameSetPlaces *places = BO2GameSetPlaces.app;
    BO2MoveFlatCopyIn(places);
    NSMutableArray *list = [NSMutableArray array];
    for (BO2GameSet *set in BO2ListGameSetsIn(places)) [list addObject:BO2GameSetStatusIn(places, set, modes)];
    return list;
}

#pragma mark Choosing

void BO2RememberGameSetIn(BO2GameSetPlaces *places, NSString *identifier) {
    [places.defaults setObject:identifier forKey:BO2GameSetChosenKey];
    fprintf(stderr, "[files] game files chosen: %s\n", identifier.UTF8String);
}
void BO2RememberGameSet(NSString *identifier) { BO2RememberGameSetIn(BO2GameSetPlaces.app, identifier); }
NSString *BO2RememberedGameSet(void) { return [NSUserDefaults.standardUserDefaults stringForKey:BO2GameSetChosenKey]; }

// The source an older build remembered (BO2GameFilesLastSource: 1 bundle, 2 Documents, 3 download) no longer picks a
// set (FILES-107 review 2): saves are shared by every set now, so there is nothing to keep in place, and on a phone that
// had both the hidden Steam download and a copied folder the old value would hide the picker for good. It is logged once.
static void MapOldSource(BO2GameSetPlaces *places) {
    NSUserDefaults *defaults = places.defaults;
    if ([defaults boolForKey:kMappedKey]) return;
    [defaults setBool:YES forKey:kMappedKey];
    if ([defaults objectForKey:@"BO2GameFilesLastSource"])
        fprintf(stderr, "[files] old source %ld not used: the player chooses (or the only usable set is used)\n",
                (long)[defaults integerForKey:@"BO2GameFilesLastSource"]);
}

static BO2FilesSource SourceOf(BO2GameSet *set) {
    return set.kind == BO2GameSetBundled ? BO2FilesSourceBundle : set.fromSteam ? BO2FilesSourceDownload : BO2FilesSourceDocuments;
}

BO2FilesChoice *BO2ChooseGameSetIn(BO2GameSetPlaces *places, NSString *mode, BOOL remember) {
    BO2FilesChoice *choice = BO2FilesChoice.new;
    BO2MoveFlatCopyIn(places);
    NSArray<BO2GameSet *> *sets = BO2ListGameSetsIn(places);
    MapOldSource(places);
    NSArray<NSString *> *modes = mode.length ? @[mode] : nil;
    NSMutableArray<BO2GameSet *> *usable = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSNumber *> *present = [NSMutableDictionary dictionary];
    for (BO2GameSet *set in sets) {
        BOOL changing = NO; NSUInteger fixed = 0;
        if (!Prepare(set, places.catalog, &changing, &fixed)) { if (changing) choice.stillChanging = YES; continue; }
        choice.fixedItems += fixed;
        unsigned long long bytes = 0;
        if (set.kind == BO2GameSetBundled || BO2GameFolderUsable(set.folder, modes, places.catalog, &bytes)) {
            [usable addObject:set];
            present[set.identifier] = @(bytes);
        }
    }
    NSString *remembered = [places.defaults stringForKey:BO2GameSetChosenKey];
    BO2GameSet *pick = nil;
    for (BO2GameSet *set in usable) if ([set.identifier isEqualToString:remembered]) pick = set;
    if (!pick && usable.count == 1) {
        pick = usable.firstObject;
        // Remembered only when the player has no choice that still exists (FILES-107 review 1): a chosen set that lacks
        // this mode, or is still being copied into, is used again next time once it can be.
        BOOL rememberedListed = NO;
        for (BO2GameSet *set in sets) if ([set.identifier isEqualToString:remembered]) rememberedListed = YES;
        if (remember && !rememberedListed) BO2RememberGameSetIn(places, pick.identifier);
        else if (remembered) fprintf(stderr, "[files] chosen set %s cannot run %s now: %s used this time\n", remembered.UTF8String,
                                     mode.length ? ModeName(mode).UTF8String : "the game", pick.identifier.UTF8String);
    }
    if (!pick && usable.count > 1) {
        if (mode.length) {
            choice.needsPick = YES;
            choice.problem = [NSString stringWithFormat:@"More than one set of game files has what %@ needs. Choose the one to use.", ModeName(mode)];
            return choice;
        }
        pick = usable.firstObject;   // a caller that cannot ask (mods list, Steam library): the first, nothing remembered
    }
    if (!pick) {
        choice.problem = mode.length ? [NSString stringWithFormat:@"The game files for %@ are missing or incomplete.", ModeName(mode)]
                                     : @"The game files are missing or incomplete.";
        return choice;
    }
    choice.folder = pick.folder;
    choice.source = SourceOf(pick);
    choice.setIdentifier = pick.identifier;
    choice.presentBytes = present[pick.identifier].unsignedLongLongValue;
    return choice;
}
BO2FilesChoice *BO2ChooseGameSet(NSString *mode) { return BO2ChooseGameSetIn(BO2GameSetPlaces.app, mode, YES); }

#pragma mark The game folder

BOOL BO2GameEntryAllowed(NSString *name) {
    NSString *l = name.lowercaseString;
    static NSSet *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSSet setWithArray:@[@"zone", @"sound", @"video", @"mods", @"usermaps", @"codlogo.bmp",
                                      @"t6mp.exe", @"t6zm.exe", @"t6sp.exe", @"steam_api.dll", @"binkw32.dll"]];
    });
    if ([names containsObject:l]) return YES;
    return [l hasPrefix:@"localization"] && [l.pathExtension isEqualToString:@"txt"] && [l rangeOfString:@"/"].location == NSNotFound;
}

static BOOL AddOnError(NSError **error, NSString *description) {
    if (error) *error = [NSError errorWithDomain:@"BO2AddOnImport" code:1
        userInfo:@{NSLocalizedDescriptionKey: description}];
    return NO;
}

static BOOL ValidAddOnFolder(NSURL *folder, NSError **error) {
    NSFileManager *files = NSFileManager.defaultManager;
    __block NSError *walkError = nil;
    NSDirectoryEnumerator<NSURL *> *tree = [files enumeratorAtURL:folder includingPropertiesForKeys:nil
        options:0 errorHandler:^BOOL(NSURL *url, NSError *problem) {
            walkError = problem;
            return NO;
        }];
    NSUInteger fastfiles = 0;
    for (NSURL *item in tree) {
        struct stat st;
        if (lstat(item.fileSystemRepresentation, &st) != 0)
            return AddOnError(error, @"A package file could not be read.");
        if (S_ISDIR(st.st_mode)) continue;
        if (S_ISREG(st.st_mode) && [item.lastPathComponent isEqualToString:@".DS_Store"]) continue;
        if (!S_ISREG(st.st_mode) || st.st_size <= 0 || ![item.pathExtension.lowercaseString isEqualToString:@"ff"])
            return AddOnError(error, @"Choose a folder containing only nonempty .ff files and their subfolders.");
        fastfiles++;
    }
    if (walkError) {
        if (error) *error = walkError;
        return NO;
    }
    return fastfiles > 0 || AddOnError(error, @"No .ff files were found in that folder.");
}

BOOL BO2ImportAddOnFolder(NSURL *source, BO2GameSet *set, BO2AddOnKind kind, NSError **error) {
    if (kind != BO2AddOnMap && kind != BO2AddOnMod)
        return AddOnError(error, @"Choose whether to import a mod or a custom map.");
    if (!source.isFileURL || !IsRealDir(source.path))
        return AddOnError(error, @"Choose an extracted package folder.");
    if (set.kind == BO2GameSetBundled || !IsRealDir(set.folder.path))
        return AddOnError(error, @"Choose a writable game-file set first.");
    NSString *name = source.lastPathComponent;
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"] invertedSet];
    if (!name.length || name.length > 64 || [name rangeOfCharacterFromSet:invalid].location != NSNotFound)
        return AddOnError(error, @"Use a package folder name with up to 64 letters, numbers, underscores or hyphens.");
    // The source must be outside the destination set so the staging directory cannot be copied into itself.
    NSString *setPath = set.folder.URLByResolvingSymlinksInPath.path;
    NSString *sourcePath = source.URLByResolvingSymlinksInPath.path;
    if ([sourcePath isEqualToString:setPath] || [sourcePath hasPrefix:[setPath stringByAppendingString:@"/"]] ||
        [setPath hasPrefix:[sourcePath stringByAppendingString:@"/"]])
        return AddOnError(error, @"Choose a package folder outside the destination game-file set.");
    if (!ValidAddOnFolder(source, error)) return NO;

    NSFileManager *files = NSFileManager.defaultManager;
    NSString *directoryName = kind == BO2AddOnMap ? @"usermaps" : @"mods";
    NSArray<NSString *> *setEntries = [files contentsOfDirectoryAtPath:set.folder.path error:error];
    if (!setEntries) return NO;
    NSString *existing = nil;
    for (NSString *entry in setEntries) {
        if ([entry caseInsensitiveCompare:directoryName] != NSOrderedSame) continue;
        if (existing) return AddOnError(error, @"The game set has more than one folder for this content type.");
        existing = entry;
    }
    NSURL *directory = [set.folder URLByAppendingPathComponent:existing ?: directoryName isDirectory:YES];
    if (!existing && ![files createDirectoryAtURL:directory withIntermediateDirectories:NO attributes:nil error:error]) return NO;
    if (!IsRealDir(directory.path)) return AddOnError(error, @"The destination must be a real folder in the game set.");
    NSArray<NSString *> *installed = [files contentsOfDirectoryAtPath:directory.path error:error];
    if (!installed) return NO;
    for (NSString *entry in installed)
        if ([entry caseInsensitiveCompare:name] == NSOrderedSame)
            return AddOnError(error, @"A package with this name is already in the selected set.");

    NSURL *destination = [directory URLByAppendingPathComponent:name isDirectory:YES];
    NSURL *stage = [directory URLByAppendingPathComponent:[@".import-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    BOOL ready = [files copyItemAtURL:source toURL:stage error:error] &&
        IsRealDir(stage.path) && ValidAddOnFolder(stage, error);
    if (ready && renamex_np(stage.fileSystemRepresentation, destination.fileSystemRepresentation, RENAME_EXCL) == 0)
        return YES;
    int moveError = errno;
    [files removeItemAtURL:stage error:nil];
    if (ready && error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:moveError userInfo:nil];
    return NO;
}

BOOL BO2BuildGameFolder(NSURL *root, NSURL *setFolder, NSError **error) {
    NSFileManager *files = NSFileManager.defaultManager;
    if (![files createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    NSString *players = [root URLByAppendingPathComponent:@"players"].path;
    struct stat st;
    if (lstat(players.fileSystemRepresentation, &st) == 0 && S_ISLNK(st.st_mode)) [files removeItemAtPath:players error:nil];
    if (![files createDirectoryAtPath:players withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    NSMutableDictionary<NSString *, NSString *> *wanted = [NSMutableDictionary dictionary];
    NSArray<NSString *> *entries = [files contentsOfDirectoryAtPath:setFolder.path error:error];
    if (!entries) return NO;
    for (NSString *n in entries) {
        if ([n hasPrefix:@"."] || [n.lowercaseString isEqualToString:@"players"] || !BO2GameEntryAllowed(n)) continue;
        wanted[n] = [setFolder.path stringByAppendingPathComponent:n];
    }
    // Stale links: any link whose name is no longer wanted or that points elsewhere (another set, the old hidden folder).
    for (NSString *n in [files contentsOfDirectoryAtPath:root.path error:nil] ?: @[]) {
        NSString *path = [root.path stringByAppendingPathComponent:n];
        if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISLNK(st.st_mode)) continue;   // real folders (players, main) stay
        NSString *target = [files destinationOfSymbolicLinkAtPath:path error:nil];
        if (wanted[n] && [target isEqualToString:wanted[n]]) continue;
        if (![files removeItemAtPath:path error:error]) return NO;
    }
    for (NSString *n in wanted) {
        NSString *link = [root.path stringByAppendingPathComponent:n];
        if (lstat(link.fileSystemRepresentation, &st) == 0) {
            if (!S_ISLNK(st.st_mode)) fprintf(stderr, "[files] game folder: %s is a real item, not replaced by a link\n", n.UTF8String);
            continue;   // a link still here points at the right place (others were removed above)
        }
        if (![files createSymbolicLinkAtPath:link withDestinationPath:wanted[n] error:error]) return NO;
    }
    return YES;
}

BOOL BO2MoveImportedPlayersIn(BO2GameSetPlaces *places) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *old = [places.support URLByAppendingPathComponent:@"BO2Imported/players"].path;
    NSString *dest = [places.support URLByAppendingPathComponent:@"BO2/players"].path;
    if (!IsRealDir(old)) return NO;
    if (Exists(dest)) {
        NSArray *inside = [files contentsOfDirectoryAtPath:dest error:nil];
        if (!IsRealDir(dest) || inside.count) {
            static BOOL said;
            if (!said) fprintf(stderr, "[files] BO2Imported/players kept: BO2/players already has saves (not merged)\n");
            said = YES;
            return NO;
        }
        rmdir(dest.fileSystemRepresentation);
    }
    [files createDirectoryAtPath:dest.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    if (rename(old.fileSystemRepresentation, dest.fileSystemRepresentation) != 0) {
        fprintf(stderr, "[files] BO2Imported/players not moved: %s\n", strerror(errno));
        return NO;
    }
    fprintf(stderr, "[files] BO2Imported/players -> BO2/players: ok\n");
    return YES;
}

NSURL *BO2SteamDownloadFolder(void) {
    BO2GameSetPlaces *places = BO2GameSetPlaces.app;
    NSURL *dest = [places.gameFiles URLByAppendingPathComponent:BO2GameSetSteamName isDirectory:YES];
    NSURL *old = [places.support URLByAppendingPathComponent:kOldDownloadName isDirectory:YES];
    return (!Exists(dest.path) && IsRealDir(old.path)) ? old : dest;   // the old place only while it could not be moved
}
NSURL *BO2SteamPartialFolder(void) {
    BO2GameSetPlaces *places = BO2GameSetPlaces.app;
    NSURL *partial = [places.gameFiles URLByAppendingPathComponent:@".Steam.partial" isDirectory:YES];
    NSURL *old = [places.support URLByAppendingPathComponent:@"BO2GameFiles.partial" isDirectory:YES];
    return !Exists(partial.path) && IsRealDir(old.path) ? old : partial;
}
