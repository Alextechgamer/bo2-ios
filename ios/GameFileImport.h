// Finding the game files, whatever put them there (FILES-099). Foundation only.
//
// The app has three places where game files can be: a build that carries them (Game inside the app), the folder the
// user copies into from a PC (Documents/GameFiles, reachable from the Files app) and the folder the in-app Steam
// download fills (Application Support/BO2GameFiles). The player never chooses between them: the first one that has
// the files the chosen mode needs is used.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, BO2FilesSource) {
    BO2FilesSourceNone = 0,
    BO2FilesSourceBundle = 1,      // a build that carries the files; used as it is
    BO2FilesSourceDocuments = 2,   // copied from a PC (or an older import): Documents/GameFiles
    BO2FilesSourceDownload = 3,    // the in-app Steam download: Application Support/BO2GameFiles
};

@interface BO2FilesCandidate : NSObject
@property(nonatomic) BO2FilesSource source;
@property(nonatomic, strong) NSURL *folder;
+ (instancetype)candidate:(BO2FilesSource)source folder:(NSURL *)folder;
@end

@interface BO2FilesChoice : NSObject
@property(nonatomic, strong, nullable) NSURL *folder;       // the folder to run from; nil when nothing is usable
@property(nonatomic) BO2FilesSource source;
@property(nonatomic, copy, nullable) NSString *problem;     // one plain sentence, when folder is nil
@property(nonatomic) NSUInteger fixedItems;                 // moved or renamed silently in Documents/GameFiles
@property(nonatomic) BOOL stillChanging;                    // Documents/GameFiles was written to a moment ago (a copy may be running)
@property(nonatomic) unsigned long long presentBytes;       // bytes of the needed files found; steady once a copy has finished
// FILES-107: the set of game files the folder belongs to ("set:<folder name>", "bundle", "old-download"), and whether more
// than one set could be used and the player has to choose (folder is nil then; only the Game Files screen asks).
@property(nonatomic, copy, nullable) NSString *setIdentifier;
@property(nonatomic) BOOL needsPick;
@end

// Documents/GameFiles, created when missing and kept out of the device backup.
NSURL * _Nullable BO2ImportFolder(NSError * _Nullable * _Nullable error);
// The old layout test (a zone folder with at least one .ff). Used as the fallback when the file list is unavailable.
BOOL BO2ValidateImportFolder(NSURL *folder, NSError * _Nullable * _Nullable error);
// Application Support/BO2GameFiles (not created).
NSURL * _Nullable BO2DownloadFolder(void);
// The folders to look in, in the order the app uses: bundle, Documents, download.
NSArray<BO2FilesCandidate *> *BO2StandardCandidates(void);

// Picks the folder for `mode` (sps, mps, zms; nil = any mode). `catalog` is the file list (GameFileCatalog.json); nil
// means no list: then a folder with a zone folder holding a .ff file is accepted. `preferred` is tried first when more
// than one folder is usable (the one used last, so saves and settings do not switch).
//
// Before looking at Documents/GameFiles its layout is fixed without asking: the game folder copied one level down,
// zone contents copied without the zone folder, wrong letter case. Items are only renamed or moved, never replaced or
// deleted. A folder is usable when none of the files the mode needs is missing, empty or unreadable. A different size
// or checksum does not stop a start (older or patched copies run), and nothing is hashed here.
// A copy that is still running must not be touched: when anything in Documents/GameFiles changed in the last
// BO2GameFilesSettleSeconds (default 10), that folder is neither fixed nor used yet (the tests set it to 0).
extern double BO2GameFilesSettleSeconds;
BO2FilesChoice *BO2ChooseGameFiles(NSArray<BO2FilesCandidate *> *candidates, NSString * _Nullable mode,
                                   BO2FilesSource preferred, NSDictionary * _Nullable catalog);
// FILES-107: the app's choice is made between sets of game files (GameFileSets.h, BO2ChooseGameSet): the set the player
// chose, else the only usable one, else the player is asked (needsPick). The bundle no longer always wins.
BO2FilesChoice *BO2ChooseAppGameFiles(NSString * _Nullable mode);
// The modes for which at least one set of game files is usable, in sps, mps, zms order (the Game Files screen).
NSArray<NSString *> *BO2ReadyModes(NSArray<NSString *> *modes);

// The per-folder steps the set chooser uses (FILES-107).
// Usable for one of `modes` (nil = any mode): no needed file missing, empty or unreadable. `present`: bytes of needed files found.
BOOL BO2GameFolderUsable(NSURL *folder, NSArray<NSString *> * _Nullable modes, NSDictionary * _Nullable catalog,
                         unsigned long long * _Nullable present);
// The silent layout fix (renames and moves inside the folder only). Returns the number of items moved or renamed.
NSUInteger BO2FixGameFolderLayout(NSURL *folder, NSDictionary * _Nullable catalog);
// Something in the folder changed in the last BO2GameFilesSettleSeconds (a copy may still be running).
BOOL BO2GameFolderStillChanging(NSURL *folder);
// The bundled file list (GameFileCatalog.json), loaded once; nil when the build has none.
NSDictionary * _Nullable BO2AppGameFileCatalog(void);

NS_ASSUME_NONNULL_END
