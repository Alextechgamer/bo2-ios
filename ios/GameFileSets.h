// Sets of game files (FILES-107). Foundation only, so the macOS tests can drive it.
//
// Every set is one folder the Files app can see: Documents/GameFiles/<name>/. The in-app Steam download is the set named
// "Steam"; a copy from a PC is any other folder there. A build that carries the files adds one more set, "Built into the
// app". A Steam download in the old hidden place (Application Support/BO2GameFiles) that could not be moved is listed as
// "Steam download (old place)".
//
// The game never runs from a set directly: Application Support/BO2 holds the real players/ (saves, stats, config) and
// links to the few names the engine reads from the chosen set (BO2GameEntryAllowed). Everything else in a set
// (Plugins/, data/, *.ini, ...) is never linked, so the engine cannot see it.
#import <Foundation/Foundation.h>
#import "GameFileImport.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, BO2GameSetKind) {
    BO2GameSetFolder = 0,        // Documents/GameFiles/<name>
    BO2GameSetBundled = 1,       // Game inside the app
    BO2GameSetOldDownload = 2,   // Application Support/BO2GameFiles, left in place because it could not be moved
};

extern NSString *const BO2GameSetSteamName;   // "Steam": the folder the in-app download fills

@interface BO2GameSet : NSObject
@property(nonatomic) BO2GameSetKind kind;
@property(nonatomic, copy) NSString *identifier;   // "set:<folder name>", "bundle", "old-download" (what is remembered)
@property(nonatomic, copy) NSString *title;        // what the player reads
@property(nonatomic, strong) NSURL *folder;
@property(nonatomic, readonly) BOOL fromSteam;     // the in-app download (new or old place)
@end

// Where the sets live. The app uses BO2GameSetPlaces.app; the tests point every folder at a temporary one.
@interface BO2GameSetPlaces : NSObject
@property(nonatomic, strong) NSURL *gameFiles;                 // Documents/GameFiles
@property(nonatomic, strong) NSURL *support;                   // Application Support
@property(nonatomic, strong, nullable) NSURL *bundledGame;     // <app>/Game
@property(nonatomic, strong) NSUserDefaults *defaults;
@property(nonatomic, copy, nullable) NSDictionary *catalog;    // GameFileCatalog.json; nil = the old zone/.ff test
@property(nonatomic, copy, nullable) NSDictionary *receipt;    // SteamOwnership.plist (owned, installed); nil = none in this build
+ (instancetype)app;
@end

#pragma mark Listing

// The sets, in this order: Steam, the other folders by name, the old download place, the bundle. Hidden folders
// (".Steam.partial", ".Trash") are never sets.
NSArray<BO2GameSet *> *BO2ListGameSetsIn(BO2GameSetPlaces *places);
NSArray<BO2GameSet *> *BO2ListGameSets(void);

#pragma mark Moving old layouts (each only renames; nothing is copied or deleted)

// The Steam download moves from the hidden Application Support/BO2GameFiles to Documents/GameFiles/Steam with one
// rename (same volume: no copy, no free space needed). When it fails nothing changes and the old folder stays a set of
// its own. A marker is written only after success (or when there is nothing to move), so an interrupted launch tries
// again. Logs "[files] migrate BO2GameFiles -> GameFiles/Steam: ok|kept (<errno>)". Returns the logged word.
NSString *BO2MigrateHiddenGameFilesIn(BO2GameSetPlaces *places);
NSString *BO2MigrateHiddenGameFiles(void);
// A PC copy put straight into GameFiles (GameFiles/zone exists): its entries move once into GameFiles/PC copy/. Folders
// that are sets themselves (Steam, folders with their own zone/) stay. Returns the number of entries moved.
NSUInteger BO2MoveFlatCopyIn(BO2GameSetPlaces *places);
extern NSString *const BO2GameSetFlatCopyName;   // "PC copy"

#pragma mark Status

@interface BO2GameSetModeStatus : NSObject
@property(nonatomic, copy) NSString *mode;           // sps, mps, zms
@property(nonatomic) BOOL usable;
@property(nonatomic) NSUInteger missingFiles;        // needed files missing, empty or unreadable
@property(nonatomic) unsigned long long missingBytes;
@property(nonatomic, readonly) NSString *line;       // "Multiplayer: complete" / "Zombies: missing 3 files (1.2 GB)"
@end

@interface BO2GameSetStatus : NSObject
@property(nonatomic, strong) BO2GameSet *set;
@property(nonatomic, strong) NSArray<BO2GameSetModeStatus *> *modes;
@property(nonatomic, strong) NSArray<NSString *> *dlcLines;   // "Revolution: files here, you own it: playable"
@property(nonatomic, copy) NSString *language;                // the language the check looked at ("English")
@property(nonatomic) unsigned long long totalBytes;           // everything in the folder
@property(nonatomic) BOOL stillChanging;                      // a copy into it is still running: not looked at yet
- (nullable BO2GameSetModeStatus *)statusForMode:(NSString *)mode;
@end

// The status of one set for the given modes (the modes this build has). Fixes the layout of a PC copy first, as the
// chooser does.
BO2GameSetStatus *BO2GameSetStatusIn(BO2GameSetPlaces *places, BO2GameSet *set, NSArray<NSString *> *modes);
NSArray<BO2GameSetStatus *> *BO2GameSetStatuses(NSArray<NSString *> *modes);

// One line per DLC pack for a folder (see InstalledContent.h for the packs and their files). ownership: the receipt
// (owned / installed app ids); nil = no receipt, ownership is only known when the game starts.
NSArray<NSString *> *BO2DLCLinesForFolder(NSURL *folder, NSDictionary * _Nullable receipt);
// Is the pack's load zone in the folder's zone/ (or a folder below it)? Links are followed.
BOOL BO2DLCZonePresent(NSURL *folder, const char *zoneName);

#pragma mark Choosing

extern NSString *const BO2GameSetChosenKey;   // user default: the identifier of the set the player chose

// 1. the remembered set, when it is usable for the mode; 2. else, when exactly one set is usable, that one (remembered
// when `remember` and no chosen set still exists; a chosen set that exists but cannot run the mode now stays chosen);
// 3. else needsPick (more than one usable) or problem (none usable). mode nil = any mode, and never
// needsPick: the first usable set in list order is used (callers that cannot show the picker). Steam sign-in plays no part.
// The old BO2GameFilesLastSource setting no longer picks a set.
BO2FilesChoice *BO2ChooseGameSetIn(BO2GameSetPlaces *places, NSString * _Nullable mode, BOOL remember);
BO2FilesChoice *BO2ChooseGameSet(NSString * _Nullable mode);
void BO2RememberGameSetIn(BO2GameSetPlaces *places, NSString *identifier);
void BO2RememberGameSet(NSString *identifier);
NSString * _Nullable BO2RememberedGameSet(void);

#pragma mark The game folder

// Is this top-level name linked from a set into the game folder? zone, sound, video, mods, usermaps,
// localization*.txt, codlogo.bmp, and the PC exe/dll names (linked when present, never needed).
BOOL BO2GameEntryAllowed(NSString *name);
// Builds the game folder `root` for `set`: a real players/ (never a link), links to the allowed entries of the set,
// stale links removed (links only, found with lstat; real folders such as main/ and players/ stay).
BOOL BO2BuildGameFolder(NSURL *root, NSURL *setFolder, NSError **error);

typedef NS_ENUM(NSInteger, BO2AddOnKind) {
    BO2AddOnMod,
    BO2AddOnMap,
};

// Install one fastfile package into a writable game set. The loader decides whether it can use the files.
BOOL BO2ImportAddOnFolder(NSURL *source, BO2GameSet *set, BO2AddOnKind kind, NSError **error);
// Saves of the old Documents source (Application Support/BO2Imported/players) move to BO2/players only when that is
// empty; otherwise both are kept and it is logged. Returns YES when moved.
BOOL BO2MoveImportedPlayersIn(BO2GameSetPlaces *places);

// The folder the Steam download fills: Documents/GameFiles/Steam, or the old hidden folder while that could not be moved.
NSURL *BO2SteamDownloadFolder(void);
// Where a first download is assembled before it becomes the Steam set (Documents/GameFiles/.Steam.partial, hidden).
NSURL *BO2SteamPartialFolder(void);

NS_ASSUME_NONNULL_END
