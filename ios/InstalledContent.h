#pragma once
// The DLC packs, shared by the launcher (GameFileSets.m, one status line per pack) and checked against the
// runtime's ISteamApps::BIsDlcInstalled table. Plain C, so a C++ test can include this header without Foundation.
// Load zones: Multiplayer packs use dlcN_load_mp.ff; Zombies packs use dlczmN_load_zm.ff (t6zm.exe holds the literal
// "dlczm0" and builds "%s_load%s"; the PC copy on the phone has dlczm0..4_load_zm.ff). dlcN_load_zm.ff is the old guess,
// still accepted by the runtime. Nuketown 2025 is a map, not a load zone (mp_nuketown_2020.ff).
typedef struct {
    const char *name;        // as the player knows it
    unsigned mpApp, zmApp;   // Steam app ids the game asks about (0 = none)
    const char *mpZone;      // the file that shows the Multiplayer part is here (NULL = none)
    const char *zmZone;      // the file that shows the Zombies part is here (NULL = none)
    const char *zmOldZone;   // the file the launcher requires under the older rule (see below)
    const char *zmAltZone;   // the old guess dlcN_load_zm.ff, which the rebuilt runtime also accepts for the Zombies id
} BO2DLCPack;
// Game frameworks built before the sets of game files (0.8.21 and older) unlock a Zombies pack id only on dlcN_load_mp.ff or
// dlcN_load_zm.ff, never on dlczmN_load_zm.ff. 1 (the default) = frameworks whose DLC table also accepts dlczmN_load_zm.ff,
// as the runtime patch ios/release-0.8.23.patch makes them; 0 = this app carries older frameworks, so the launcher's lines
// follow the older rule (build with -DBO2_RUNTIME_DLCZM_NAMES=0 if you link frameworks without that patch). That rule is
// conservative: those frameworks took either dlcN_load_mp.ff or dlcN_load_zm.ff, but the line counts only the MP load file,
// so a Zombies-only pack may be called unused when the game would take it.
#ifndef BO2_RUNTIME_DLCZM_NAMES
#define BO2_RUNTIME_DLCZM_NAMES 1
#endif
static const BO2DLCPack kBO2DLCPacks[] = {
    {"Revolution", 219097u, 219096u, "dlc1_load_mp.ff", "dlczm1_load_zm.ff", "dlc1_load_mp.ff", "dlc1_load_zm.ff"},
    {"Uprising",   219098u, 219099u, "dlc2_load_mp.ff", "dlczm2_load_zm.ff", "dlc2_load_mp.ff", "dlc2_load_zm.ff"},
    {"Vengeance",  219101u, 219102u, "dlc3_load_mp.ff", "dlczm3_load_zm.ff", "dlc3_load_mp.ff", "dlc3_load_zm.ff"},
    {"Apocalypse", 219103u, 219104u, "dlc4_load_mp.ff", "dlczm4_load_zm.ff", "dlc4_load_mp.ff", "dlc4_load_zm.ff"},
    {"Nuketown 2025", 219091u, 0u, "mp_nuketown_2020.ff", 0, 0, 0},
    {"Nuketown Zombies", 0u, 219092u, 0, "dlczm0_load_zm.ff", "dlc0_load_mp.ff", "dlc0_load_zm.ff"},
};
static const unsigned kBO2DLCPackCount = sizeof(kBO2DLCPacks) / sizeof(kBO2DLCPacks[0]);

#ifdef __OBJC__
#import <Foundation/Foundation.h>

static inline BOOL BO2MapFilePresent(NSString *root, NSString *mapName, NSString *mode) {
    NSCharacterSet *allowed=[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789_"];
    NSString *prefix = [mode isEqual:@"mp"] ? @"mp_" : [mode isEqual:@"zm"] ? @"zm_" : nil;
    if(!root.length || !prefix || ![mapName hasPrefix:prefix] || mapName.length <= prefix.length || mapName.length>63 ||
       [mapName rangeOfCharacterFromSet:allowed.invertedSet].location!=NSNotFound)return NO;
    NSFileManager *files=NSFileManager.defaultManager;
    // The game folder the app runs from holds links to the installed folders. Listing a link fails, so follow it first.
    NSURL *zone=[[[NSURL fileURLWithPath:root isDirectory:YES] URLByAppendingPathComponent:@"zone" isDirectory:YES]
        URLByResolvingSymlinksInPath];
    NSMutableArray<NSURL *> *folders=[NSMutableArray arrayWithObject:zone];
    NSArray<NSURL *> *children=[files contentsOfDirectoryAtURL:zone includingPropertiesForKeys:@[NSURLIsDirectoryKey]
        options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
    for(NSURL *child in children) {
        NSNumber *directory=nil;[child getResourceValue:&directory forKey:NSURLIsDirectoryKey error:nil];
        if(directory.boolValue && folders.count<64)[folders addObject:child];
    }
    for(NSURL *folder in folders) {
        NSURL *file=[folder URLByAppendingPathComponent:[mapName stringByAppendingString:@".ff"]];
        NSDictionary *attributes=[files attributesOfItemAtPath:file.path error:nil];
        if([attributes[NSFileType] isEqual:NSFileTypeRegular] && [attributes[NSFileSize] unsignedLongLongValue]>0)return YES;
    }
    return NO;
}

// Pack 4 maps to app 219091 in Multiplayer. Installation is local to iOS;
// a Mac Steam receipt may list no installed DLC. Ownership remains required.
static inline BOOL BO2NuketownMPInstalled(NSString *root, BOOL ownsContent) {
    return ownsContent && BO2MapFilePresent(root,@"mp_nuketown_2020",@"mp");
}
#endif
