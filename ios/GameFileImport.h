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
// The same with the app's own folders, the bundled catalog, and the last used source remembered in the user defaults.
BO2FilesChoice *BO2ChooseAppGameFiles(NSString * _Nullable mode);
// Remember an explicit choice from the Game Files screen.
void BO2PreferPCGameFiles(void);
// The modes whose files are usable in the standard folders, in sps, mps, zms order (the Game Files screen).
NSArray<NSString *> *BO2ReadyModes(NSArray<NSString *> *modes);

NS_ASSUME_NONNULL_END
