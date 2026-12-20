// Unit tests for GameFileSets.m, on fake files in a temporary folder (macOS, Foundation only).
// Build and run (macOS): sh ios/tests/run_gamefilesets_tests.sh
#import <Foundation/Foundation.h>
#import "GameFileSets.h"
#import "GameFileCheck.h"
#include "InstalledContent.h"
#include <sys/stat.h>
#include <unistd.h>
#include <errno.h>
#include <CommonCrypto/CommonDigest.h>

static int gPass, gFail;
#define CHECK(name, cond, ...) do { if (cond) { ++gPass; printf("PASS %s\n", name); } \
    else { ++gFail; printf("FAIL %s  -- ", name); printf("" __VA_ARGS__); printf("\n"); } } while (0)

static NSString *gTmp;
static NSFileManager *FM(void) { return NSFileManager.defaultManager; }
static NSString *P(NSString *rel) { return [gTmp stringByAppendingPathComponent:rel]; }
static void Put(NSString *path, NSString *text) {
    [FM() createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [[text dataUsingEncoding:NSUTF8StringEncoding] writeToFile:path atomically:NO];
}
static BOOL IsLink(NSString *path) { struct stat st; return lstat(path.fileSystemRepresentation, &st) == 0 && S_ISLNK(st.st_mode); }
static BOOL IsDir(NSString *path) { struct stat st; return lstat(path.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode); }
static BOOL Exists(NSString *path) { struct stat st; return lstat(path.fileSystemRepresentation, &st) == 0; }
static void Wipe(NSString *rel) { [FM() removeItemAtPath:P(rel) error:nil]; }

// A small catalog, as files_tests.py builds it: shared files, one per mode, one optional pack.
static NSDictionary<NSString *, NSString *> *Contents(void) {
    return @{@"codlogo.bmp": @"logologologologo", @"sound/cmn_root.all.sabl": @"cmncmncmncmn", @"localization.txt": @"locloc",
             @"zone/english/en_base.ipak": @"basebasebase", @"zone/all/mp_a.ff": @"mpampampa", @"sound/so_a.all.sabs": @"soasoasoa",
             @"sound/zmb_a.all.sabs": @"zmazmazma", @"zone/all/dlc0.ipak": @"dlcdlcdlc"};
}
static NSString *Sha1(NSString *text) {
    NSData *d = [text dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char h[CC_SHA1_DIGEST_LENGTH]; CC_SHA1(d.bytes, (CC_LONG)d.length, h);
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < CC_SHA1_DIGEST_LENGTH; ++i) [s appendFormat:@"%02x", h[i]];
    return s;
}
static NSDictionary *Catalog(void) {
    NSDictionary *c = Contents();
    NSArray *(^files)(NSArray *) = ^NSArray *(NSArray *paths) {
        NSMutableArray *out = [NSMutableArray array];
        for (NSString *p in paths) [out addObject:@[p, @([c[p] lengthOfBytesUsingEncoding:NSUTF8StringEncoding]), Sha1(c[p])]];
        return out;
    };
    NSDictionary *(^group)(NSString *, NSArray *, NSArray *, BOOL, BOOL) = ^NSDictionary *(NSString *i, NSArray *modes, NSArray *paths, BOOL lang, BOOL opt) {
        return @{@"id": i, @"name": i, @"modes": modes, @"language": @(lang), @"optional": @(opt), @"files": files(paths)};
    };
    NSDictionary *json = @{@"version": @1, @"language": @"english", @"groups": @[
        group(@"shared", @[@"sps", @"mps", @"zms"], @[@"codlogo.bmp", @"sound/cmn_root.all.sabl"], NO, NO),
        group(@"sharedlang", @[@"sps", @"mps", @"zms"], @[@"localization.txt", @"zone/english/en_base.ipak"], YES, NO),
        group(@"sp", @[@"sps"], @[@"sound/so_a.all.sabs"], NO, NO),
        group(@"mp", @[@"mps"], @[@"zone/all/mp_a.ff"], NO, NO),
        group(@"zm", @[@"zms"], @[@"sound/zmb_a.all.sabs"], NO, NO),
        group(@"dlc", @[@"mps"], @[@"zone/all/dlc0.ipak"], NO, YES)]};
    NSString *path = P(@"catalog.json");
    [[NSJSONSerialization dataWithJSONObject:json options:0 error:nil] writeToFile:path atomically:NO];
    NSError *error = nil;
    NSDictionary *parsed = [BO2GameFileCheck catalogFromURL:[NSURL fileURLWithPath:path] error:&error];
    if (!parsed) printf("catalog: %s\n", error.localizedDescription.UTF8String);
    return parsed;
}
// A game folder at rel. skip: paths left out (a mode that is not complete).
static void Game(NSString *rel, NSArray *skip) {
    NSDictionary *c = Contents();
    for (NSString *p in c) if (![skip containsObject:p]) Put([P(rel) stringByAppendingPathComponent:p], c[p]);
}

static BO2GameSetPlaces *gPlaces;
static NSString *gSuite;
static void Fresh(void) {
    for (NSString *rel in @[@"Documents", @"Support", @"Bundle"]) Wipe(rel);
    [FM() createDirectoryAtPath:P(@"Documents/GameFiles") withIntermediateDirectories:YES attributes:nil error:nil];
    [FM() createDirectoryAtPath:P(@"Support") withIntermediateDirectories:YES attributes:nil error:nil];
    [gPlaces.defaults removePersistentDomainForName:gSuite];
    for (NSString *k in gPlaces.defaults.dictionaryRepresentation.allKeys) if ([k hasPrefix:@"BO2"]) [gPlaces.defaults removeObjectForKey:k];
    gPlaces.receipt = nil;
}
static NSArray<NSString *> *IDs(NSArray<BO2GameSet *> *sets) {
    NSMutableArray *ids = [NSMutableArray array];
    for (BO2GameSet *s in sets) [ids addObject:s.identifier];
    return ids;
}
static NSString *Chosen(void) { return [gPlaces.defaults stringForKey:BO2GameSetChosenKey]; }

static void TestListing(void) {
    Fresh();
    Game(@"Documents/GameFiles/Steam", nil);
    Game(@"Documents/GameFiles/Call of Duty Black Ops II", nil);
    [FM() createDirectoryAtPath:P(@"Documents/GameFiles/.Steam.partial") withIntermediateDirectories:YES attributes:nil error:nil];
    [FM() createDirectoryAtPath:P(@"Documents/GameFiles/.Trash") withIntermediateDirectories:YES attributes:nil error:nil];
    Put(P(@"Documents/GameFiles/readme.txt"), @"x");
    symlink(P(@"Documents/GameFiles/Steam").fileSystemRepresentation, P(@"Documents/GameFiles/Link").fileSystemRepresentation);
    Game(@"Support/BO2GameFiles", nil);
    Game(@"Bundle/Game", nil);
    NSArray *ids = IDs(BO2ListGameSetsIn(gPlaces));
    NSArray *want = @[@"set:Steam", @"set:Call of Duty Black Ops II", @"old-download", @"bundle"];
    CHECK("list: Steam first, PC copies, old place, bundle; hidden folders, files and links are not sets", [ids isEqual:want], "%s", ids.description.UTF8String);
    BO2GameSet *steam = BO2ListGameSetsIn(gPlaces).firstObject;
    CHECK("list: the Steam folder is the Steam download", steam.fromSteam && [steam.title isEqual:@"Steam download"], "%s", steam.title.UTF8String);
}

static void TestFlatCopy(void) {
    Fresh();
    Game(@"Documents/GameFiles", nil);   // the old flat import: zone/ straight in GameFiles
    Game(@"Documents/GameFiles/Steam", nil);
    Game(@"Documents/GameFiles/Other", nil);
    Put(P(@"Documents/GameFiles/Plugins/a.Red32n"), @"p");
    NSUInteger moved = BO2MoveFlatCopyIn(gPlaces);
    CHECK("flat copy: entries move into GameFiles/PC copy", moved == 5 && IsDir(P(@"Documents/GameFiles/PC copy/zone")) &&
          IsDir(P(@"Documents/GameFiles/PC copy/Plugins")) && Exists(P(@"Documents/GameFiles/PC copy/codlogo.bmp")) &&
          !Exists(P(@"Documents/GameFiles/zone")), "moved %lu", (unsigned long)moved);
    CHECK("flat copy: Steam and other sets stay where they are", IsDir(P(@"Documents/GameFiles/Steam/zone")) && IsDir(P(@"Documents/GameFiles/Other/zone")));
    CHECK("flat copy: nothing to do the second time", BO2MoveFlatCopyIn(gPlaces) == 0);
    Game(@"Documents/GameFiles", nil);
    BO2MoveFlatCopyIn(gPlaces);
    CHECK("flat copy: a second flat copy gets its own name", IsDir(P(@"Documents/GameFiles/PC copy 2/zone")) && IsDir(P(@"Documents/GameFiles/PC copy/zone")));
    Game(@"Documents/GameFiles", nil);
    BO2GameFilesSettleSeconds = 30;
    CHECK("flat copy: not touched while a copy is running", BO2MoveFlatCopyIn(gPlaces) == 0 && IsDir(P(@"Documents/GameFiles/zone")));
    BO2GameFilesSettleSeconds = 0;
    NSArray *ids = IDs(BO2ListGameSetsIn(gPlaces));
    BO2MoveFlatCopyIn(gPlaces);
    ids = IDs(BO2ListGameSetsIn(gPlaces));
    CHECK("flat copy: sets after the moves", [ids isEqual:(@[@"set:Steam", @"set:Other", @"set:PC copy", @"set:PC copy 2", @"set:PC copy 3"])], "%s", ids.description.UTF8String);

    // Sim e4: a move interrupted part way (zone/ moves last, so it is still in GameFiles) resumes into the same folder.
    Fresh();
    Game(@"Documents/GameFiles", nil);
    Put(P(@"Documents/GameFiles/main/config.cfg"), @"c");
    Put(P(@"Documents/GameFiles/PC copy/.bo2-moving"), @"");
    rename(P(@"Documents/GameFiles/sound").fileSystemRepresentation, P(@"Documents/GameFiles/PC copy/sound").fileSystemRepresentation);
    moved = BO2MoveFlatCopyIn(gPlaces);
    ids = IDs(BO2ListGameSetsIn(gPlaces));
    CHECK("flat copy: an interrupted move resumes into the same folder", [ids isEqual:@[@"set:PC copy"]] && IsDir(P(@"Documents/GameFiles/PC copy/zone")) &&
          IsDir(P(@"Documents/GameFiles/PC copy/sound")) && IsDir(P(@"Documents/GameFiles/PC copy/main")) &&
          !Exists(P(@"Documents/GameFiles/PC copy/.bo2-moving")), "%s moved %lu", ids.description.UTF8String, (unsigned long)moved);
    CHECK("flat copy: a finished move leaves no marker and nothing to do", BO2MoveFlatCopyIn(gPlaces) == 0);
    Fresh();
    Game(@"Documents/GameFiles/PC copy", nil);
    Put(P(@"Documents/GameFiles/PC copy/.bo2-moving"), @"");   // stopped after zone/ moved, before the marker went
    Put(P(@"Documents/GameFiles/notes.txt"), @"n");
    CHECK("flat copy: a marker without zone/ in GameFiles is cleared, nothing moved", BO2MoveFlatCopyIn(gPlaces) == 0 &&
          !Exists(P(@"Documents/GameFiles/PC copy/.bo2-moving")) && Exists(P(@"Documents/GameFiles/notes.txt")));
}

static void TestStatus(void) {
    Fresh();
    Game(@"Documents/GameFiles/Steam", @[@"sound/so_a.all.sabs"]);   // no Campaign
    Game(@"Documents/GameFiles/PC", @[@"zone/all/mp_a.ff", @"sound/zmb_a.all.sabs"]);
    NSArray *sets = BO2ListGameSetsIn(gPlaces);
    BO2GameSetStatus *steam = BO2GameSetStatusIn(gPlaces, sets[0], @[@"sps", @"mps", @"zms"]);
    BO2GameSetStatus *pc = BO2GameSetStatusIn(gPlaces, sets[1], @[@"sps", @"mps", @"zms"]);
    NSString *sp = [steam statusForMode:@"sps"].line, *mp = [steam statusForMode:@"mps"].line;
    CHECK("status: a complete mode reads complete", [mp isEqual:@"Multiplayer: complete"], "%s", mp.UTF8String);
    CHECK("status: a missing mode names files and size", [sp hasPrefix:@"Campaign: missing 1 file ("] && ![steam statusForMode:@"sps"].usable, "%s", sp.UTF8String);
    CHECK("status: each set has its own lines", [pc statusForMode:@"sps"].usable && ![pc statusForMode:@"mps"].usable && ![pc statusForMode:@"zms"].usable,
          "%s", [pc statusForMode:@"zms"].line.UTF8String);
    CHECK("status: names the language it checked", [steam.language isEqual:@"English"], "%s", steam.language.UTF8String);
    CHECK("status: size of the folder", steam.totalBytes > 50 && steam.totalBytes < 500, "%llu", steam.totalBytes);
    Wipe(@"Documents/GameFiles/PC/zone/english");
    Put(P(@"Documents/GameFiles/PC/zone/french/fr_base.ipak"), @"frfr");
    pc = BO2GameSetStatusIn(gPlaces, sets[1], @[@"mps"]);
    CHECK("status: another language is named", [pc.language containsString:@"French"], "%s", pc.language.UTF8String);
}

static void TestChoice(void) {
    Fresh();
    Game(@"Documents/GameFiles/Steam", @[@"sound/so_a.all.sabs"]);   // MP + ZM
    Game(@"Documents/GameFiles/PC", nil);                              // everything
    BO2FilesChoice *c = BO2ChooseGameSetIn(gPlaces, @"mps", YES);
    CHECK("choice: two usable sets and none chosen: ask", c.needsPick && !c.folder && [c.problem containsString:@"Choose"], "%s", c.problem.UTF8String);
    c = BO2ChooseGameSetIn(gPlaces, nil, YES);
    CHECK("choice: a caller that cannot ask gets the first usable set, nothing remembered", [c.setIdentifier isEqual:@"set:Steam"] && !Chosen() && !c.needsPick);
    c = BO2ChooseGameSetIn(gPlaces, @"sps", YES);
    CHECK("choice: exactly one usable set is chosen and remembered", [c.setIdentifier isEqual:@"set:PC"] && [Chosen() isEqual:@"set:PC"] &&
          c.source == BO2FilesSourceDocuments, "%s %s", c.setIdentifier.UTF8String, Chosen().UTF8String);
    BO2RememberGameSetIn(gPlaces, @"set:Steam");
    c = BO2ChooseGameSetIn(gPlaces, @"mps", YES);
    CHECK("choice: the remembered set wins when usable", [c.setIdentifier isEqual:@"set:Steam"] && c.source == BO2FilesSourceDownload);
    c = BO2ChooseGameSetIn(gPlaces, @"sps", NO);
    CHECK("choice: remembered set not usable for the mode, one other is: that one (not remembered when asked not to)",
          [c.setIdentifier isEqual:@"set:PC"] && [Chosen() isEqual:@"set:Steam"]);
    c = BO2ChooseGameSetIn(gPlaces, @"sps", YES);
    CHECK("choice: the same with remember (the app's path): used this time, the player's choice stays",
          [c.setIdentifier isEqual:@"set:PC"] && [Chosen() isEqual:@"set:Steam"], "%s", Chosen().UTF8String);
    c = BO2ChooseGameSetIn(gPlaces, @"mps", YES);
    CHECK("choice: and the next Multiplayer start uses the chosen set again", [c.setIdentifier isEqual:@"set:Steam"]);
    BO2RememberGameSetIn(gPlaces, @"set:Gone");
    c = BO2ChooseGameSetIn(gPlaces, @"sps", YES);
    CHECK("choice: a chosen set that no longer exists: the only usable one is chosen and remembered", [c.setIdentifier isEqual:@"set:PC"] && [Chosen() isEqual:@"set:PC"]);
    BO2RememberGameSetIn(gPlaces, @"set:Steam");
    Wipe(@"Documents/GameFiles/PC/sound/zmb_a.all.sabs");
    Wipe(@"Documents/GameFiles/Steam/sound/zmb_a.all.sabs");
    c = BO2ChooseGameSetIn(gPlaces, @"zms", YES);
    CHECK("choice: nothing usable: one sentence", !c.folder && !c.needsPick && [c.problem isEqual:@"The game files for Zombies are missing or incomplete."], "%s", c.problem.UTF8String);

    Fresh();
    Game(@"Documents/GameFiles/Steam", nil);
    Game(@"Bundle/Game", nil);
    BO2RememberGameSetIn(gPlaces, @"set:Steam");
    c = BO2ChooseGameSetIn(gPlaces, @"mps", YES);
    CHECK("choice: the bundle no longer always wins", [c.setIdentifier isEqual:@"set:Steam"]);
    BO2RememberGameSetIn(gPlaces, @"bundle");
    c = BO2ChooseGameSetIn(gPlaces, @"mps", YES);
    CHECK("choice: the bundle is a set like the others", [c.setIdentifier isEqual:@"bundle"] && c.source == BO2FilesSourceBundle);

    // Review 2: the old BO2GameFilesLastSource setting no longer picks a set; with two usable sets the player is asked.
    for (NSNumber *last in @[@3, @2, @1]) {
        Fresh();
        Game(@"Documents/GameFiles/Steam", nil); Game(@"Documents/GameFiles/PC copy", nil); Game(@"Bundle/Game", nil);
        [gPlaces.defaults setInteger:last.integerValue forKey:@"BO2GameFilesLastSource"];
        c = BO2ChooseGameSetIn(gPlaces, @"mps", YES);
        NSString *name = [NSString stringWithFormat:@"choice: old source %@ does not pick: the player is asked", last];
        CHECK(name.UTF8String, c.needsPick && !Chosen(), "%s", c.setIdentifier.UTF8String);
    }
    // The phone after the update: the hidden Steam download (moved to GameFiles/Steam), a copied folder with PC extras,
    // the old setting = download. The player is asked.
    Fresh();
    Game(@"Support/BO2GameFiles", nil);
    Game(@"Documents/GameFiles/Call of Duty Black Ops II", nil);
    Put(P(@"Documents/GameFiles/Call of Duty Black Ops II/Plugins/zone/x.ff"), @"x");
    Put(P(@"Documents/GameFiles/Call of Duty Black Ops II/t6r.ini"), @"x");
    [gPlaces.defaults setInteger:3 forKey:@"BO2GameFilesLastSource"];
    BO2MigrateHiddenGameFilesIn(gPlaces);
    c = BO2ChooseGameSetIn(gPlaces, @"mps", YES);
    CHECK("choice: the phone's state after the update asks which set to use", c.needsPick && !Chosen(), "%s", c.problem.UTF8String);
    BO2RememberGameSetIn(gPlaces, @"set:Call of Duty Black Ops II");
    c = BO2ChooseGameSetIn(gPlaces, @"mps", YES);
    CHECK("choice: and then uses the copy", [c.setIdentifier isEqual:@"set:Call of Duty Black Ops II"] && c.source == BO2FilesSourceDocuments);
    Fresh();
    Game(@"Documents/GameFiles/Steam", nil); Game(@"Documents/GameFiles/Mine", nil);
    [gPlaces.defaults setBool:YES forKey:@"BO2UseImportedFiles"];
    c = BO2ChooseGameSetIn(gPlaces, @"mps", YES);
    CHECK("choice: the older 'use imported files' does not pick either", c.needsPick && !Chosen());

    // A PC copy still being written is not looked at; the Steam download is never held back.
    Fresh();
    Game(@"Documents/GameFiles/Steam", @[@"sound/so_a.all.sabs"]);
    Game(@"Documents/GameFiles/PC", nil);
    BO2GameFilesSettleSeconds = 30;
    c = BO2ChooseGameSetIn(gPlaces, @"mps", YES);
    CHECK("choice: a copy still running is skipped, the Steam set is used", [c.setIdentifier isEqual:@"set:Steam"] && c.stillChanging);
    BO2GameFilesSettleSeconds = 0;
    BO2RememberGameSetIn(gPlaces, @"set:PC");
    Put(P(@"Documents/GameFiles/PC/zone/all/dlc1_load_mp.ff"), @"new");
    BO2GameFilesSettleSeconds = 30;
    c = BO2ChooseGameSetIn(gPlaces, @"mps", YES);
    BO2GameFilesSettleSeconds = 0;
    CHECK("choice: the chosen set being copied into: Steam this time, the choice stays",
          [c.setIdentifier isEqual:@"set:Steam"] && [Chosen() isEqual:@"set:PC"], "%s", Chosen().UTF8String);
    c = BO2ChooseGameSetIn(gPlaces, @"mps", YES);
    CHECK("choice: once the copy settles the chosen set is used", [c.setIdentifier isEqual:@"set:PC"]);
}

static void TestMigration(void) {
    Fresh();
    Game(@"Support/BO2GameFiles", nil);
    Put(P(@"Support/BO2GameFiles.partial/zone/all/x.ff"), @"part");
    NSString *r = BO2MigrateHiddenGameFilesIn(gPlaces);
    CHECK("migrate: ok, one rename into GameFiles/Steam", [r isEqual:@"ok"] && IsDir(P(@"Documents/GameFiles/Steam/zone")) && !Exists(P(@"Support/BO2GameFiles")), "%s", r.UTF8String);
    CHECK("migrate: a paused first download moves to GameFiles/.Steam.partial", IsDir(P(@"Documents/GameFiles/.Steam.partial/zone")));
    CHECK("migrate: done once", [BO2MigrateHiddenGameFilesIn(gPlaces) isEqual:@"done"]);

    Fresh();
    Game(@"Support/BO2GameFiles", nil);
    Put(P(@"Documents/GameFiles/Steam/zone/all/other.ff"), @"o");
    r = BO2MigrateHiddenGameFilesIn(gPlaces);
    CHECK("migrate: destination already has files: kept, nothing copied or deleted", [r hasPrefix:@"kept ("] && IsDir(P(@"Support/BO2GameFiles/zone")) &&
          Exists(P(@"Documents/GameFiles/Steam/zone/all/other.ff")) && !Exists(P(@"Documents/GameFiles/Steam/codlogo.bmp")), "%s", r.UTF8String);
    NSArray *ids = IDs(BO2ListGameSetsIn(gPlaces));
    CHECK("migrate: the kept folder is listed as the old place", [ids containsObject:@"old-download"], "%s", ids.description.UTF8String);
    Wipe(@"Documents/GameFiles/Steam");
    r = BO2MigrateHiddenGameFilesIn(gPlaces);
    CHECK("migrate: no marker after a failure, so the next launch tries again and succeeds", [r isEqual:@"ok"] && IsDir(P(@"Documents/GameFiles/Steam/zone")), "%s", r.UTF8String);

    Fresh();
    Game(@"Support/BO2GameFiles", nil);
    [FM() createDirectoryAtPath:P(@"Documents/GameFiles/Steam") withIntermediateDirectories:YES attributes:nil error:nil];
    r = BO2MigrateHiddenGameFilesIn(gPlaces);
    CHECK("migrate: an empty GameFiles/Steam is taken over", [r isEqual:@"ok"] && IsDir(P(@"Documents/GameFiles/Steam/zone")), "%s", r.UTF8String);

    Fresh();
    Game(@"Support/BO2GameFiles", nil);
    chmod(P(@"Documents/GameFiles").fileSystemRepresentation, 0555);
    r = BO2MigrateHiddenGameFilesIn(gPlaces);
    chmod(P(@"Documents/GameFiles").fileSystemRepresentation, 0755);
    NSString *denied = [NSString stringWithFormat:@"kept (%d)", EACCES];
    CHECK("migrate: a failing rename keeps the old folder", ([r isEqual:denied] && IsDir(P(@"Support/BO2GameFiles/zone"))), "%s", r.UTF8String);
    CHECK("migrate: and retries next launch", [BO2MigrateHiddenGameFilesIn(gPlaces) isEqual:@"ok"]);

    Fresh();
    CHECK("migrate: nothing to move", [BO2MigrateHiddenGameFilesIn(gPlaces) isEqual:@"none"] && [BO2MigrateHiddenGameFilesIn(gPlaces) isEqual:@"done"]);

    // Review 5: a paused download that could not move (GameFiles/.Steam.partial already there) is not left behind for good.
    Fresh();
    Put(P(@"Support/BO2GameFiles.partial/zone/all/x.ff"), @"part");
    Put(P(@"Documents/GameFiles/.Steam.partial/zone/all/y.ff"), @"other");
    r = BO2MigrateHiddenGameFilesIn(gPlaces);
    CHECK("migrate: a paused download left behind keeps the marker unset", [r isEqual:@"none"] &&
          [BO2MigrateHiddenGameFilesIn(gPlaces) isEqual:@"none"] && Exists(P(@"Support/BO2GameFiles.partial/zone/all/x.ff")), "%s", r.UTF8String);
    Wipe(@"Documents/GameFiles/.Steam.partial");
    r = BO2MigrateHiddenGameFilesIn(gPlaces);
    CHECK("migrate: and it moves once the way is free", [r isEqual:@"none"] && Exists(P(@"Documents/GameFiles/.Steam.partial/zone/all/x.ff")) &&
          [BO2MigrateHiddenGameFilesIn(gPlaces) isEqual:@"done"], "%s", r.UTF8String);
}

static void TestGameFolder(void) {
    Fresh();
    NSString *set = P(@"Documents/GameFiles/PC");
    Game(@"Documents/GameFiles/PC", nil);
    for (NSString *n in @[@"video/intro.webm", @"localization_mp.txt", @"t6mp.exe", @"steam_api.dll", @"Plugins/OpenNetStorage/a.dat", @"Plugins/b.Red32n",
                          @"data/scripts/redacted.gsc", @"Redacted.ini", @"run.cmd", @"_Language Switcher/x.txt", @"players/demonware/stats",
                          @"main/config.cfg", @"maps/mp/x.gsc", @"scripts/zm/y.gsc", @"usermaps/zm_x/zm_x.ff", @"mods/m/mod.ff"])
        Put([set stringByAppendingPathComponent:n], @"x");
    NSArray *allowed = @[@"zone", @"sound", @"video", @"localization.txt", @"localization_mp.txt", @"codlogo.bmp", @"t6mp.exe", @"steam_api.dll", @"usermaps", @"mods"];
    NSArray *never = @[@"Plugins", @"data", @"Redacted.ini", @"run.cmd", @"_Language Switcher", @"players", @"main", @"maps", @"scripts"];
    BOOL ok = YES;
    for (NSString *n in allowed) if (!BO2GameEntryAllowed(n)) { ok = NO; printf("  not allowed: %s\n", n.UTF8String); }
    for (NSString *n in never) if ([n isEqual:@"players"] ? NO : BO2GameEntryAllowed(n)) { ok = NO; printf("  allowed: %s\n", n.UTF8String); }
    CHECK("game folder: the allowed-names list", ok);

    NSString *root = P(@"Support/BO2");
    [FM() createDirectoryAtPath:[root stringByAppendingPathComponent:@"players/saves"] withIntermediateDirectories:YES attributes:nil error:nil];
    Put([root stringByAppendingPathComponent:@"players/saves/save.svg"], @"mine");
    [FM() createDirectoryAtPath:[root stringByAppendingPathComponent:@"main"] withIntermediateDirectories:YES attributes:nil error:nil];
    Put([root stringByAppendingPathComponent:@"main/games_mp.log"], @"log");
    symlink(P(@"Support/BO2GameFiles/zone").fileSystemRepresentation, [root stringByAppendingPathComponent:@"zone"].fileSystemRepresentation);   // dangling, old place
    symlink(set.fileSystemRepresentation, [root stringByAppendingPathComponent:@"Plugins"].fileSystemRepresentation);
    symlink(P(@"Support/BO2GameFiles/maps").fileSystemRepresentation, [root stringByAppendingPathComponent:@"maps"].fileSystemRepresentation);
    NSError *error = nil;
    BOOL built = BO2BuildGameFolder([NSURL fileURLWithPath:root isDirectory:YES], [NSURL fileURLWithPath:set isDirectory:YES], &error);
    NSMutableArray *links = [NSMutableArray array];
    for (NSString *n in [FM() contentsOfDirectoryAtPath:root error:nil]) if (IsLink([root stringByAppendingPathComponent:n])) [links addObject:n];
    [links sortUsingSelector:@selector(compare:)];
    NSArray *want = [allowed sortedArrayUsingSelector:@selector(compare:)];
    CHECK("game folder: links only to the allowed names of the set", built && [links isEqual:want], "%s %s", links.description.UTF8String, error.localizedDescription.UTF8String);
    CHECK("game folder: a stale link to the old place is replaced",
          [[FM() destinationOfSymbolicLinkAtPath:[root stringByAppendingPathComponent:@"zone"] error:nil] isEqual:[set stringByAppendingPathComponent:@"zone"]]);
    CHECK("game folder: real players/ and main/ stay, saves kept, the set's players never linked",
          IsDir([root stringByAppendingPathComponent:@"players"]) && Exists([root stringByAppendingPathComponent:@"players/saves/save.svg"]) &&
          !Exists([root stringByAppendingPathComponent:@"players/demonware"]) && IsDir([root stringByAppendingPathComponent:@"main"]) &&
          Exists([root stringByAppendingPathComponent:@"main/games_mp.log"]));
    // Switching to another set relinks everything; the saves stay.
    NSString *other = P(@"Documents/GameFiles/Steam");
    Game(@"Documents/GameFiles/Steam", nil);
    built = BO2BuildGameFolder([NSURL fileURLWithPath:root isDirectory:YES], [NSURL fileURLWithPath:other isDirectory:YES], &error);
    NSString *zone = [FM() destinationOfSymbolicLinkAtPath:[root stringByAppendingPathComponent:@"zone"] error:nil];
    CHECK("game folder: switching sets relinks, links the new set lacks are removed, saves stay",
          built && [zone isEqual:[other stringByAppendingPathComponent:@"zone"]] && !Exists([root stringByAppendingPathComponent:@"t6mp.exe"]) &&
          !Exists([root stringByAppendingPathComponent:@"video"]) && Exists([root stringByAppendingPathComponent:@"players/saves/save.svg"]), "%s", zone.UTF8String);
    // A players link left by something else becomes a real folder.
    Wipe(@"Support/BO2");
    [FM() createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
    symlink([set stringByAppendingPathComponent:@"players"].fileSystemRepresentation, [root stringByAppendingPathComponent:@"players"].fileSystemRepresentation);
    BO2BuildGameFolder([NSURL fileURLWithPath:root isDirectory:YES], [NSURL fileURLWithPath:set isDirectory:YES], nil);
    CHECK("game folder: players is always a real folder", IsDir([root stringByAppendingPathComponent:@"players"]) && Exists([set stringByAppendingPathComponent:@"players/demonware/stats"]));

    // BO2Imported/players.
    Fresh();
    Put(P(@"Support/BO2Imported/players/a.svg"), @"a");
    [FM() createDirectoryAtPath:P(@"Support/BO2/players") withIntermediateDirectories:YES attributes:nil error:nil];
    CHECK("saves: BO2Imported/players moves into an empty BO2/players", BO2MoveImportedPlayersIn(gPlaces) && Exists(P(@"Support/BO2/players/a.svg")) && !Exists(P(@"Support/BO2Imported/players")));
    Put(P(@"Support/BO2Imported/players/b.svg"), @"b");
    CHECK("saves: never merged into a BO2/players that has saves", !BO2MoveImportedPlayersIn(gPlaces) && Exists(P(@"Support/BO2Imported/players/b.svg")) &&
          !Exists(P(@"Support/BO2/players/b.svg")) && Exists(P(@"Support/BO2/players/a.svg")));
}

static void TestLayout(void) {
    Fresh();
    // A typical PC layout: the game folder one level down inside the set, a PC tool with its own zone/ next to it.
    Game(@"Documents/GameFiles/Copy/Black Ops II", nil);
    Put(P(@"Documents/GameFiles/Copy/Plugins/OpenNetStorage/zone/readme.txt"), @"not a game file");
    NSURL *set = [NSURL fileURLWithPath:P(@"Documents/GameFiles/Copy") isDirectory:YES];
    NSUInteger moved = BO2FixGameFolderLayout(set, gPlaces.catalog);
    CHECK("layout: a zone/ without game files (Plugins) does not block, the game folder moves up",
          moved > 0 && IsDir(P(@"Documents/GameFiles/Copy/zone/all")) && IsDir(P(@"Documents/GameFiles/Copy/Plugins/OpenNetStorage/zone")), "moved %lu", (unsigned long)moved);
    CHECK("layout: the set is then usable", BO2GameFolderUsable(set, @[@"mps"], gPlaces.catalog, NULL));
    Fresh();
    Game(@"Documents/GameFiles/Two/A", nil);
    Game(@"Documents/GameFiles/Two/B", nil);
    BO2GameFileCheck *check = [[BO2GameFileCheck alloc] initWithFolder:[NSURL fileURLWithPath:P(@"Documents/GameFiles/Two")] catalog:gPlaces.catalog modes:nil];
    NSArray<BO2LayoutIssue *> *issues = [check layoutIssues];
    CHECK("layout: two real game folders in one set still block", issues.count == 1 && issues[0].kind == BO2LayoutBlocked);
}

static void TestDLC(void) {
    Fresh();
    NSString *set = P(@"Documents/GameFiles/PC");
    Put([set stringByAppendingPathComponent:@"zone/all/dlc1_load_mp.ff"], @"r");
    Put([set stringByAppendingPathComponent:@"zone/all/dlczm2_load_zm.ff"], @"u");
    Put([set stringByAppendingPathComponent:@"zone/all/mp_nuketown_2020.ff"], @"n");
    Put([set stringByAppendingPathComponent:@"zone/all/dlc3_load_mp.ff"], @"");   // empty: not here
    NSURL *url = [NSURL fileURLWithPath:set isDirectory:YES];
    NSDictionary *receipt = @{@"owned": @[@202990, @219097, @219092, @219102], @"installed": @[]};
    NSArray *lines = BO2DLCLinesForFolder(url, receipt);
    // Each part of a pack is judged on its own mode's file and its own app id.
    NSArray *want = @[@"Revolution (Multiplayer): files here: playable offline, on UNC and on Steam online",
                      @"Uprising (Zombies): files here: playable offline and on UNC; Steam online needs the pack on your account",
                      @"Vengeance (Zombies): files missing",
                      @"Nuketown 2025: files here: playable offline and on UNC; Steam online needs the pack on your account",
                      @"Nuketown Zombies: files missing"];
    CHECK("dlc: one line per pack part from files and the receipt", [lines isEqual:want], "%s", lines.description.UTF8String);
    lines = BO2DLCLinesForFolder(url, @{@"owned": @[@219097, @219096], @"installed": @[]});
    CHECK("dlc: owning the Zombies part with only the MP file is not playable in Zombies",
          [lines containsObject:@"Revolution (Multiplayer): files here: playable offline, on UNC and on Steam online"] &&
          [lines containsObject:@"Revolution (Zombies): files missing"], "%s", lines.description.UTF8String);
    lines = BO2DLCLinesForFolder(url, nil);
    want = @[@"Revolution (Multiplayer): files here: playable offline and on UNC; Steam online needs the pack on your account",
             BO2_RUNTIME_DLCZM_NAMES ? @"Uprising (Zombies): files here: playable offline and on UNC; Steam online needs the pack on your account"
                                     : @"Uprising (Zombies): files here, not used by the game in this version",
             @"Nuketown 2025: files here: playable offline and on UNC; Steam online needs the pack on your account"];
    CHECK("dlc: without a receipt files are playable offline and on UNC", [lines isEqual:want], "%s", lines.description.UTF8String);
    // Sim g: Zombies files without the pack's MP file.
    NSString *zmOnly = P(@"Documents/GameFiles/ZM");
    Put([zmOnly stringByAppendingPathComponent:@"zone/all/dlczm4_load_zm.ff"], @"a");
    lines = BO2DLCLinesForFolder([NSURL fileURLWithPath:zmOnly isDirectory:YES], @{@"owned": @[@219104], @"installed": @[]});
    CHECK("dlc: owned Zombies files the shipped game does not see are not called playable",
          BO2_RUNTIME_DLCZM_NAMES ? [lines isEqual:@[@"Apocalypse (Zombies): files here: playable offline, on UNC and on Steam online"]]
                                  : [lines isEqual:@[@"Apocalypse (Zombies): files here, not used by the game in this version"]],
          "%s", lines.description.UTF8String);
    Put([zmOnly stringByAppendingPathComponent:@"zone/all/dlc4_load_mp.ff"], @"m");
    lines = BO2DLCLinesForFolder([NSURL fileURLWithPath:zmOnly isDirectory:YES], @{@"owned": @[@219104, @219103], @"installed": @[]});
    CHECK("dlc: with the pack's MP file too (a full PC copy) both parts are playable", [lines isEqual:@[@"Apocalypse: files here: playable offline, on UNC and on Steam online"]],
          "%s", lines.description.UTF8String);
    Wipe(@"Documents/GameFiles/ZM");
    // The rebuilt runtime also unlocks a Zombies id on the old name dlcN_load_zm.ff, so the line agrees.
    NSString *zmAlt = P(@"Documents/GameFiles/ZMAlt");
    Put([zmAlt stringByAppendingPathComponent:@"zone/all/dlc3_load_zm.ff"], @"v");
    lines = BO2DLCLinesForFolder([NSURL fileURLWithPath:zmAlt isDirectory:YES], @{@"owned": @[@219102], @"installed": @[]});
    CHECK("dlc: owned Zombies pack on the old name dlcN_load_zm.ff follows the runtime",
          BO2_RUNTIME_DLCZM_NAMES ? [lines isEqual:@[@"Vengeance (Zombies): files here: playable offline, on UNC and on Steam online"]]
                                  : [lines isEqual:@[@"Vengeance (Zombies): files missing"]],
          "%s", lines.description.UTF8String);
    lines = BO2DLCLinesForFolder([NSURL fileURLWithPath:zmAlt isDirectory:YES], @{@"owned": @[@219101], @"installed": @[]});
    CHECK("dlc: the old Zombies name does not count for the Multiplayer part",
          [lines containsObject:@"Vengeance (Multiplayer): files missing"], "%s", lines.description.UTF8String);
    Wipe(@"Documents/GameFiles/ZMAlt");
    // Through the game folder's zone link, one folder down, as the runtime looks.
    NSString *root = P(@"Support/BO2");
    BO2BuildGameFolder([NSURL fileURLWithPath:root isDirectory:YES], url, nil);
    CHECK("dlc: found through the game folder's zone link", BO2DLCZonePresent([NSURL fileURLWithPath:root isDirectory:YES], "dlczm2_load_zm.ff") &&
          !BO2DLCZonePresent([NSURL fileURLWithPath:root isDirectory:YES], "dlczm4_load_zm.ff"));
    gPlaces.receipt = receipt;
    BO2GameSetStatus *s = BO2GameSetStatusIn(gPlaces, BO2ListGameSetsIn(gPlaces).firstObject, @[@"mps"]);
    CHECK("dlc: the set status carries the lines", s.dlcLines.count == 5, "%s", s.dlcLines.description.UTF8String);
    BOOL names = YES;
    for (unsigned i = 0; i < kBO2DLCPackCount; ++i) {
        const BO2DLCPack *p = &kBO2DLCPacks[i];
        if (p->zmZone && strncmp(p->zmZone, "dlczm", 5)) names = NO;
        if (p->mpZone && i < 4 && strncmp(p->mpZone, "dlc", 3)) names = NO;
    }
    CHECK("dlc: Zombies packs are named dlczmN_load_zm.ff in the table", names && kBO2DLCPackCount == 6);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        // GF107_TMP: run on another volume (a case-sensitive one, like the iPhone's data volume).
        NSString *base = getenv("GF107_TMP") ? @(getenv("GF107_TMP")) : @"/tmp";
        char *tmpl = strdup([base stringByAppendingPathComponent:@"gf107.XXXXXX"].fileSystemRepresentation);
        gTmp = @(mkdtemp(tmpl)); free(tmpl);
        gSuite = [NSString stringWithFormat:@"org.bo2.tests.files107.%d", getpid()];
        gPlaces = BO2GameSetPlaces.new;
        gPlaces.gameFiles = [NSURL fileURLWithPath:P(@"Documents/GameFiles") isDirectory:YES];
        gPlaces.support = [NSURL fileURLWithPath:P(@"Support") isDirectory:YES];
        gPlaces.bundledGame = [NSURL fileURLWithPath:P(@"Bundle/Game") isDirectory:YES];
        gPlaces.defaults = [[NSUserDefaults alloc] initWithSuiteName:gSuite];
        gPlaces.catalog = Catalog();
        BO2GameFilesSettleSeconds = 0;
        TestListing(); TestFlatCopy(); TestStatus(); TestChoice(); TestMigration(); TestGameFolder(); TestLayout(); TestDLC();
        [gPlaces.defaults removePersistentDomainForName:gSuite];
        [FM() removeItemAtPath:gTmp error:nil];
        printf("%d passed, %d failed\n", gPass, gFail);
    }
    return gFail ? 1 : 0;
}
