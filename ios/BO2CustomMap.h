#import "LocalContent.h"

// A community Zombies map the user imported (IMPORT-2). The app never ships a map: the user picks a folder or a ZIP that
// holds one map in the usual packaging and the files are copied into the app's own store
// (Application Support/BO2CustomMaps/<map>/). Each launch builds a private game root that links those files into the
// places the engine reads.
//
// Package layout (all in one folder, or one folder deep inside the ZIP):
//   <map>.ff (starts TAffu100)   en_<map>.ff (TAffu100)   <map>.iwd (a ZIP)   one or more *.ipak
//   one or more <bank>.sabl + <bank>.sabs pairs   version.json (optional, its "map" must equal <map>)
// <map> is zm_ followed by lowercase letters, digits and underscores.
@interface BO2CustomMap : NSObject <BO2LocalZombiesMap>
@property(nonatomic,readonly,copy) NSString *name;    // zm_hijacked
@property(nonatomic,readonly,copy) NSString *title;   // Hijacked
@property(nonatomic,readonly) unsigned long long size;   // bytes of the map's files
@property(nonatomic,readonly) BOOL removable;         // imported into the app's own store (not merely found in the game files)

// Imports a folder or a .zip, then returns the installed map. Blocks for the length of the copy: call it off the main thread.
+ (instancetype)importFromURL:(NSURL *)url error:(NSError **)error;
+ (instancetype)mapFromFolder:(NSURL *)folder error:(NSError **)error;   // same as importFromURL (older name)
// The progress counts bytes written to staging. Cancel it to stop before the atomic install.
+ (instancetype)importFromURL:(NSURL *)url progress:(NSProgress *)progress error:(NSError **)error;
// The imported maps, plus (read-only) packages found in <base>/usermaps/<map>/. Main thread is fine: no hashing, no copying.
+ (NSArray<BO2CustomMap *> *)installedMapsWithBase:(NSURL *)base;
+ (NSString *)titleForMapName:(NSString *)name;   // zm_nuketown_2020 -> Nuketown 2020
+ (void)removeStaleRoots;                          // game roots left in tmp by an earlier run
// Deletes this map's imported files (only inside the store). Nothing else is touched.
- (BOOL)removeWithError:(NSError **)error;
// BO2_LOCAL_LABELS value for the runtime: "<map>=<Title>"
- (NSString *)labelSpec;
- (NSString *)startLocation;
- (NSURL *)decodedZoneNamed:(NSString *)zone;   // only the old hand-registration runtime reads this
@end

@interface BO2ScriptMod : NSObject
@property(nonatomic,readonly) NSString *name;
@property(nonatomic,readonly) BOOL enabled;
@property(nonatomic,readonly) NSString *lastRun;
+ (NSArray<BO2ScriptMod *> *)installedMods;
+ (instancetype)importFromURL:(NSURL *)url error:(NSError **)error;
+ (void)configureForLocalZombies:(BOOL)localZombies;
- (BOOL)setEnabled:(BOOL)enabled error:(NSError **)error;
- (BOOL)removeWithError:(NSError **)error;
@end
