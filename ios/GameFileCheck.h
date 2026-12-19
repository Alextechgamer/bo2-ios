// Checks a folder of copied Black Ops II game files against the bundled list of file names, sizes and SHA-1
// checksums (GameFileCatalog.json). Foundation only. It reads; the only thing it ever changes is the layout fix
// (rename inside the folder, after the caller has asked the user), and that never overwrites or deletes.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, BO2FileProblemKind) {
    BO2FileMissing,
    BO2FileWrongSize,
    BO2FileDamaged,       // the checksum differs
    BO2FileEmpty,         // a language file that has no content (language files can only be checked this far)
    BO2FileUnreadable,
};

@interface BO2FileProblem : NSObject
@property(nonatomic, copy) NSString *path;           // relative to the folder, as the catalog spells it
@property(nonatomic) BO2FileProblemKind kind;
@property(nonatomic) unsigned long long expectedSize, actualSize;
@property(nonatomic) BOOL optional;                  // belongs to an optional pack (DLC): never fails a mode
@property(nonatomic, copy) NSString *group;
@property(nonatomic, readonly) NSString *text;       // plain words: "missing", "wrong size (…)", …
@end

typedef NS_ENUM(NSInteger, BO2ModeStatus) {
    BO2ModeReady,        // every file is there, the right size, and its checksum matched
    BO2ModeSizesMatch,   // every file is there at the right size; checksums were not (all) checked
    BO2ModeNotReady,
};

@interface BO2ModeResult : NSObject
@property(nonatomic, copy) NSString *mode;           // sps, mps, zms
@property(nonatomic) BO2ModeStatus status;
@property(nonatomic) NSUInteger fileCount, missing, wrongSize, damaged;   // damaged includes unreadable
@property(nonatomic) BOOL languageUnchecked;         // its language files could only be checked for being empty
@property(nonatomic, strong) NSArray<BO2FileProblem *> *problems;
@end

@interface BO2GroupResult : NSObject
@property(nonatomic, copy) NSString *name;
@property(nonatomic) BOOL optional;
@property(nonatomic) NSUInteger fileCount, present, missing, wrongSize, damaged;
@end

typedef NS_ENUM(NSInteger, BO2LayoutKind) {
    BO2LayoutNested,     // the game folder was copied one or more levels down
    BO2LayoutLooseZone,  // the contents of zone were copied without the zone folder
    BO2LayoutWrongCase,  // letter case differs from the game's names (iOS is case sensitive)
    BO2LayoutZip,        // a ZIP file was copied and not extracted (report only)
    BO2LayoutBlocked,    // a layout problem that cannot be fixed without overwriting something (report only)
};

@interface BO2LayoutIssue : NSObject
@property(nonatomic) BO2LayoutKind kind;
@property(nonatomic, copy) NSString *summary;        // one plain sentence
@property(nonatomic, readonly) BOOL fixable;
@property(nonatomic, strong) NSArray<NSString *> *steps;   // what a fix would do, one line each ("Move a to b")
@end

@interface BO2CheckReport : NSObject
@property(nonatomic) BOOL catalogOK;
@property(nonatomic, copy, nullable) NSString *catalogError;
@property(nonatomic) BOOL folderMissing;
@property(nonatomic) BOOL anyGameFiles;              // at least one catalog file was found
@property(nonatomic, strong) NSArray<BO2LayoutIssue *> *layoutIssues;
@property(nonatomic, readonly) BOOL hasFixableIssue;
@property(nonatomic, strong) NSArray<BO2ModeResult *> *modes;
@property(nonatomic, strong) NSArray<BO2GroupResult *> *optionalGroups;
@property(nonatomic, strong) NSArray<BO2FileProblem *> *problems;   // every problem, optional packs last
@property(nonatomic, strong) NSArray<NSString *> *otherLanguages;   // language folders found instead of english
@property(nonatomic) BOOL sizesChecked;              // the size pass ran to its end
@property(nonatomic) BOOL checksumsChecked;          // the checksum pass ran to its end
@property(nonatomic) BOOL cancelled;
@property(nonatomic) BOOL filesNotChecked;           // a fixable layout problem was found first: no file was checked
@property(nonatomic) unsigned long long presentBytes;   // size of the catalog files (in scope) found on disk: changes while a copy is still running
@property(nonatomic) unsigned long long bytesToFetch;   // size of the required files that are missing, the wrong size or damaged
@end

typedef NS_ENUM(NSInteger, BO2CheckPhase) { BO2CheckPhaseLayout, BO2CheckPhaseSizes, BO2CheckPhaseChecksums };

@interface BO2CheckProgress : NSObject
@property(nonatomic) BO2CheckPhase phase;
@property(nonatomic) unsigned long long doneBytes, totalBytes;   // checksum pass only
@property(nonatomic) NSUInteger doneFiles, totalFiles;
@property(nonatomic, copy) NSString *currentPath;
@end

@interface BO2GameFileCheck : NSObject
// A catalog is {"version":1,"language":"english","groups":[{id,name,modes,language,optional,files:[[path,size,sha1],…]}]}.
// Entries with an unsafe path (absolute, "..", empty part) make the whole catalog invalid.
+ (nullable NSDictionary *)catalogFromURL:(NSURL *)url error:(NSError **)error;
+ (nullable NSDictionary *)bundledCatalog:(NSError **)error;

// modes: the modes to check (sps, mps, zms); nil means all three. The catalog may be nil: then nothing is ever ready.
- (instancetype)initWithFolder:(NSURL *)folder catalog:(nullable NSDictionary *)catalog modes:(nullable NSArray<NSString *> *)modes;
@property(nonatomic) BOOL skipChecksums;             // sizes only (tests)
@property(nonatomic, strong, nullable) dispatch_queue_t callbackQueue;   // default: the main queue
// Runs on a background queue. progress may be called often (about ten times a second); completion once.
- (void)startWithProgress:(nullable void (^)(BO2CheckProgress *))progress completion:(void (^)(BO2CheckReport *))completion;
- (void)cancel;
// The same pass, on the calling thread, sizes only (no checksums), for the start-up decision. About a hundred stat calls.
- (BO2CheckReport *)checkNowSizesOnly;

// The layout problems of the folder (and, when fixable, what a fix would do). Synchronous; reads names only.
- (NSArray<BO2LayoutIssue *> *)layoutIssues;
// Does the fixes found by layoutIssues for the folder. Renames only: never overwrites or deletes. Returns the number
// of items moved; on a failure it stops, returns what was done and fills error.
- (NSUInteger)applyLayoutFixes:(NSArray<BO2LayoutIssue *> *)issues error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
