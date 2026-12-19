#import "BO2HijackedMap.h"
#import <CommonCrypto/CommonDigest.h>
#import "SteamServices/Content/chunk_zip.h"
#import "LocalZoneReader/local_zone.h"
#import "LocalZoneReader/hijacked_zip.h"

static id Fail(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"BO2HijackedMap" code:1
        userInfo:@{NSLocalizedDescriptionKey:message}];
    return nil;
}

static NSDictionary<NSString *, NSString *> *Files(void) {
    return @{@"zm_hijacked.ff":@"zone/all", @"en_zm_hijacked.ff":@"zone/english",
        @"mpz_hijacked.ipak":@"zone/all", @"zm_hijacked.iwd":@"main",
        @"zz_unique_sounds_mp_hijacked.all.sabl":@"sound", @"zz_unique_sounds_mp_hijacked.all.sabs":@"sound"};
}

static NSURL *NewFolder(NSError **error) {
    NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
        URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    return [NSFileManager.defaultManager createDirectoryAtURL:url withIntermediateDirectories:NO
        attributes:nil error:error] ? url : nil;
}

static BOOL Regular(NSURL *url, NSNumber **size, NSError **error) {
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:url.path error:error];
    if (!attrs) return NO;
    if (![attrs[NSFileType] isEqual:NSFileTypeRegular]) {
        Fail(error, [NSString stringWithFormat:@"%@ must be a regular file.", url.lastPathComponent]);
        return NO;
    }
    *size = attrs[NSFileSize];
    return YES;
}

static BOOL VerifyMember(NSURL *url, NSError **error) {
    NSDictionary *expected = @{
        @"zm_hijacked.ff":@"4e15d4785c3359e46a69bea23eb61eedff5ea9055dabe29871d918942737735b",
        @"en_zm_hijacked.ff":@"c696ab61874129d98e7ae744c1e5c6db349680ccbb7426a4f3284d774a935d9e",
        @"mpz_hijacked.ipak":@"e2fde66eb63efa1f6fcb858f909a63b5eacc3bb2df174e88d2a0f39ef0df9682",
        @"zm_hijacked.iwd":@"077fee9cdbd68aa2df42e9bc8819633b970a7c3a3c24101fafa956ddbd9d5b90",
        @"zz_unique_sounds_mp_hijacked.all.sabl":@"7dcabcab49e9dcf322225ed32eb72c72f735dcb4a0499c519b1380c6b83b3906",
        @"zz_unique_sounds_mp_hijacked.all.sabs":@"6ab0e133f54797f107b2a58a0ce10f7199d4b8db44d61639ae50d96339f093fb"};
    NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:url error:error];
    if (!file) return NO;
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    for (;;) {
        @autoreleasepool {
            NSData *chunk = [file readDataUpToLength:1024 * 1024 error:error];
            if (!chunk) { [file closeFile]; return NO; }
            if (!chunk.length) break;
            CC_SHA256_Update(&context, chunk.bytes, (CC_LONG)chunk.length);
        }
    }
    [file closeFile];
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(hash,&context);
    NSMutableString *digest = [NSMutableString stringWithCapacity:64];
    for (NSUInteger i = 0; i < sizeof(hash); ++i) [digest appendFormat:@"%02x",hash[i]];
    if ([digest isEqual:expected[url.lastPathComponent]]) return YES;
    Fail(error,[NSString stringWithFormat:@"%@ differs from the supplied October 2 Hijacked release.",url.lastPathComponent]);
    return NO;
}

// This release stores the BSP and gameplay scripts in local ZIP entries with
// explicit sizes. Expand only the already hash-checked IWD in the private mod root.
static unsigned Read16(const uint8_t *p) { return p[0] | ((unsigned)p[1] << 8); }
static uint32_t Read32(const uint8_t *p) { return Read16(p) | ((uint32_t)Read16(p+2) << 16); }
static BOOL ExpandHijackedIWD(NSURL *folder, NSError **error) {
    NSData *archive = [NSData dataWithContentsOfURL:[folder URLByAppendingPathComponent:@"zm_hijacked.iwd"]
        options:NSDataReadingMappedIfSafe error:error];
    if (!archive) return NO;
    const uint8_t *bytes = archive.bytes;
    NSUInteger pos = 0, files = 0;
    while (archive.length-pos >= 30 && Read32(bytes+pos) == 0x04034b50) {
        const uint8_t *entry = bytes+pos;
        unsigned nameSize = Read16(entry+26);
        NSUInteger header = 30 + nameSize + Read16(entry+28);
        size_t packed = Read32(entry+18), size = Read32(entry+22);
        if (Read16(entry+6) || header > archive.length-pos || packed > archive.length-pos-header || size > 1024*1024) break;
        NSString *name = [[NSString alloc] initWithBytes:entry+30 length:nameSize encoding:NSASCIIStringEncoding];
        if (![name hasPrefix:@"maps/mp/"] && ![name hasPrefix:@"scripts/zm/"]) break;
        if ([name containsString:@".."] || [name containsString:@"\\"] || [name containsString:@"//"]) break;
        pos += header + packed;
        if ([name hasSuffix:@"/"] && !size && !packed) continue;
        if (![name.pathExtension isEqual:@"gsc"] && ![name.pathExtension isEqual:@"d3dbsp"]) break;
        NSMutableData *data = [NSMutableData dataWithLength:size];
        size_t produced = 0;
        if (!size || chunk_zip_decode(entry,header+packed,data.mutableBytes,size,&produced) || produced != size) break;
        NSURL *file = [folder URLByAppendingPathComponent:name];
        if (![NSFileManager.defaultManager createDirectoryAtURL:file.URLByDeletingLastPathComponent
            withIntermediateDirectories:YES attributes:nil error:error] ||
            ![data writeToURL:file options:NSDataWritingWithoutOverwriting error:error]) return NO;
        ++files;
    }
    if (files == 24 && archive.length-pos >= 4 && Read32(bytes+pos) == 0x02014b50) return YES;
    Fail(error,@"Could not unpack the Hijacked map scripts and BSP.");
    return NO;
}

@implementation BO2HijackedMap {
    NSURL *_files;
    NSURL *_decoded;
}
- (NSURL *)decodedZoneNamed:(NSString *)zone {
    if (![zone isEqual:@"zm_hijacked"] && ![zone isEqual:@"en_zm_hijacked"]) return nil;
    // Only the hand-registration runtime reads these; the native loader reads the map's own fastfiles. Decoded on first use.
    @synchronized (self) {
        if (!_decoded) { _decoded = NewFolder(NULL); if (!_decoded) return nil; }
        NSURL *dest = [_decoded URLByAppendingPathComponent:[zone stringByAppendingPathExtension:@"xfile"]];
        if (![NSFileManager.defaultManager fileExistsAtPath:dest.path]) {
            if (![self decodeZone:zone size:[zone isEqual:@"zm_hijacked"] ? 429987952 : 6687 error:NULL]) {
                [NSFileManager.defaultManager removeItemAtURL:dest error:nil];
                return nil;
            }
        }
        return dest;
    }
}
- (BOOL)decodeZone:(NSString *)zone size:(size_t)size error:(NSError **)error {
    NSURL *source=[_files URLByAppendingPathComponent:[zone stringByAppendingPathExtension:@"ff"]];
    NSURL *dest=[_decoded URLByAppendingPathComponent:[zone stringByAppendingPathExtension:@"xfile"]];
    FILE *input=fopen(source.fileSystemRepresentation,"rb");
    FILE *output=input ? fopen(dest.fileSystemRepresentation,"wbx") : NULL;
    struct local_zone_stats stats={0};
    BOOL complete=output && local_zone_decode(input,zone.UTF8String,output,size,&stats)==0 &&
        stats.decoded_bytes==size;
    if (output && fclose(output)!=0) complete=NO;
    if (input) fclose(input);
    if (!complete) Fail(error,[NSString stringWithFormat:@"Could not prepare the %@ zone. Check available storage and retry.",zone]);
    return complete;
}
+ (instancetype)mapFromFolder:(NSURL *)folder error:(NSError **)error {
    if (!folder.isFileURL) return Fail(error, @"Choose the unpacked zm_hijacked folder.");
    // An unpacked zm_hijacked.zip is a folder holding a second zm_hijacked folder with the files. Accept either level,
    // and a folder whose only subfolder holds them.
    NSFileManager *files = NSFileManager.defaultManager;
    if (![files fileExistsAtPath:[folder URLByAppendingPathComponent:@"zm_hijacked.ff"].path]) {
        NSMutableArray<NSURL *> *inner = [NSMutableArray arrayWithObject:[folder URLByAppendingPathComponent:@"zm_hijacked"]];
        for (NSURL *child in [files contentsOfDirectoryAtURL:folder includingPropertiesForKeys:nil
                                                    options:NSDirectoryEnumerationSkipsHiddenFiles error:nil] ?: @[])
            [inner addObject:child];
        for (NSURL *candidate in inner)
            if ([files fileExistsAtPath:[candidate URLByAppendingPathComponent:@"zm_hijacked.ff"].path]) { folder = candidate; break; }
    }
    BO2HijackedMap *map = [self new];
    map->_files = NewFolder(error);
    if (!map->_files) return nil;
    unsigned long long total = 0;
    for (NSString *name in Files()) {
        NSURL *source = [folder URLByAppendingPathComponent:name];
        NSURL *copy = [map->_files URLByAppendingPathComponent:name];
        NSNumber *size = nil;
        if (!Regular(source, &size, error)) return nil;
        if (size.unsignedLongLongValue < 16 || size.unsignedLongLongValue > 1024ull * 1024 * 1024 - total)
            return Fail(error, @"The Hijacked map package is incomplete or exceeds 1 GiB.");
        total += size.unsignedLongLongValue;
        if (![NSFileManager.defaultManager copyItemAtURL:source toURL:copy error:error]) return nil;
        NSNumber *copiedSize = nil;
        if (!Regular(copy, &copiedSize, error) || !VerifyMember(copy,error)) return nil;
    }
    return [map finishImport:error] ? map : nil;
}
- (BOOL)finishImport:(NSError **)error {
    if (!ExpandHijackedIWD(_files,error)) return NO;
    return YES;
}
+ (instancetype)mapFromURL:(NSURL *)url error:(NSError **)error {
    NSNumber *directory=nil, *size=nil;
    if (![url getResourceValue:&directory forKey:NSURLIsDirectoryKey error:error]) return nil;
    if (directory.boolValue) return [self mapFromFolder:url error:error];
    if (!Regular(url,&size,error)) return nil;
    if (size.unsignedLongLongValue!=616543533)
        return Fail(error,@"Choose the original zm_hijacked.zip or its unpacked zm_hijacked folder.");
    BO2HijackedMap *map=[self new];
    map->_files=NewFolder(error);
    if (!map->_files) return nil;
    FILE *archive=fopen(url.fileSystemRepresentation,"rb");
    if (!archive) return Fail(error,@"Could not open the Hijacked ZIP.");
    static const struct { const char *name; long offset; uint32_t size; } members[]={
        {"en_zm_hijacked.ff",42,512}, {"mpz_hijacked.ipak",1284,146931712},
        {"zm_hijacked.ff",129024540,84040576}, {"zm_hijacked.iwd",213065172,179227},
        {"zz_unique_sounds_mp_hijacked.all.sabl",213242820,237134512},
        {"zz_unique_sounds_mp_hijacked.all.sabs",414761674,202636032}
    };
    BOOL complete=YES;
    for (size_t i=0;i<sizeof(members)/sizeof(members[0]);++i) {
        NSURL *target=[map->_files URLByAppendingPathComponent:@(members[i].name)];
        FILE *dest=fopen(target.fileSystemRepresentation,"wbx");
        complete=dest && hijacked_zip_member(archive,dest,members[i].offset,members[i].name,members[i].size);
        if (dest && fclose(dest)) complete=NO;
        if (!complete) { Fail(error,@"Could not extract the Hijacked ZIP. Check the release and available storage."); break; }
        if (!VerifyMember(target,error)) { complete=NO; break; }
    }
    fclose(archive);
    return complete && [map finishImport:error] ? map : nil;
}
- (void)dealloc {
    if (_files) [NSFileManager.defaultManager removeItemAtURL:_files error:nil];
    if (_decoded) [NSFileManager.defaultManager removeItemAtURL:_decoded error:nil];
}

// Mirror the directories receiving additions. A base symlink never becomes a
// write destination. This keeps a normal local Zombies launch independent.
static BOOL Mirror(NSURL *source, NSURL *dest, NSString *relative, NSSet<NSString *> *branches, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL exists = [fm fileExistsAtPath:source.path];
    NSArray *children = exists ? [fm contentsOfDirectoryAtURL:source.URLByResolvingSymlinksInPath
        includingPropertiesForKeys:nil options:0 error:error] : @[];
    if (!children) return NO;
    for (NSURL *child in children) {
        NSString *name = child.lastPathComponent;
        NSString *path = relative.length ? [relative stringByAppendingPathComponent:name] : name;
        if ([branches containsObject:path] || [path isEqual:@"players"]) continue;
        if (![fm createSymbolicLinkAtURL:[dest URLByAppendingPathComponent:name] withDestinationURL:child error:error]) return NO;
    }
    return YES;
}
// The stock Zombies filesystem searches main even when fs_game is empty.
// Merge the map's loose files there without writing through any base links.
static BOOL OverlayGameplayDirectory(NSURL *base, NSURL *overlay, NSURL *dest, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm createDirectoryAtURL:dest withIntermediateDirectories:NO attributes:nil error:error]) return NO;
    NSArray<NSURL *> *files = [fm contentsOfDirectoryAtURL:overlay includingPropertiesForKeys:nil options:0 error:error];
    if (!files) return NO;
    NSMutableSet *overrides = [NSMutableSet new];
    for (NSURL *file in files) {
        NSString *name = file.lastPathComponent;
        NSURL *target = [dest URLByAppendingPathComponent:name];
        BOOL directory = NO;
        if (![fm fileExistsAtPath:file.path isDirectory:&directory]) return NO;
        if (directory) {
            if (!OverlayGameplayDirectory([base URLByAppendingPathComponent:name],file,target,error)) return NO;
        } else if (![fm linkItemAtURL:file toURL:target error:error]) return NO;
        [overrides addObject:name.lowercaseString];
    }
    if (![fm fileExistsAtPath:base.path]) return YES;
    NSArray<NSURL *> *originals = [fm contentsOfDirectoryAtURL:base.URLByResolvingSymlinksInPath
        includingPropertiesForKeys:nil options:0 error:error];
    if (!originals) return NO;
    for (NSURL *original in originals) {
        if ([overrides containsObject:original.lastPathComponent.lowercaseString]) continue;
        if (![fm createSymbolicLinkAtURL:[dest URLByAppendingPathComponent:original.lastPathComponent]
            withDestinationURL:original error:error]) return NO;
    }
    return YES;
}
- (NSURL *)gameRootWithBase:(NSURL *)base error:(NSError **)error {
    if (!base.isFileURL) return Fail(error,@"The base game directory is unavailable.");
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *root = NewFolder(error);
    if (!root) return nil;
    BOOL done = NO;
    @try {
        NSArray *paths = @[@"", @"zone", @"zone/all", @"zone/english", @"sound", @"main", @"usermaps", @"mods"];
        NSMutableSet *branches = [NSMutableSet setWithArray:paths];
        [branches addObjectsFromArray:@[@"main/maps",@"main/scripts"]];
        for (NSString *path in paths) {
            NSURL *dest = path.length ? [root URLByAppendingPathComponent:path] : root;
            NSURL *src = path.length ? [base URLByAppendingPathComponent:path] : base;
            if (path.length && ![fm createDirectoryAtURL:dest withIntermediateDirectories:NO attributes:nil error:error]) return nil;
            if (!Mirror(src,dest,path,branches,error)) return nil;
        }
        if (![fm createDirectoryAtURL:[root URLByAppendingPathComponent:@"players"] withIntermediateDirectories:NO attributes:nil error:error]) return nil;
        for (NSString *name in @[@"maps",@"scripts"]) {
            NSString *path = [@"main" stringByAppendingPathComponent:name];
            if (!OverlayGameplayDirectory([base URLByAppendingPathComponent:path],[_files URLByAppendingPathComponent:name],
                [root URLByAppendingPathComponent:path],error)) return nil;
        }
        NSDictionary *files = Files();
        for (NSString *name in files) {
            NSURL *dest = [[root URLByAppendingPathComponent:files[name]] URLByAppendingPathComponent:name];
            [fm removeItemAtURL:dest error:nil];   // a copy of this file already in the game folder is mirrored as a link; the imported one wins
            if (![fm linkItemAtURL:[_files URLByAppendingPathComponent:name] toURL:dest error:error]) return nil;
        }
        [fm removeItemAtURL:[root URLByAppendingPathComponent:@"usermaps/zm_hijacked"] error:nil];   // a mirrored link of the same name
        if (![fm createSymbolicLinkAtURL:[root URLByAppendingPathComponent:@"usermaps/zm_hijacked"]
            withDestinationURL:_files error:error]) return nil;
        [fm removeItemAtURL:[root URLByAppendingPathComponent:@"mods/zm_hijacked"] error:nil];   // a mirrored link of the same name
        if (![fm createSymbolicLinkAtURL:[root URLByAppendingPathComponent:@"mods/zm_hijacked"]
            withDestinationURL:_files error:error]) return nil;
        done = YES;
        return root;
    } @finally {
        if (!done) [fm removeItemAtURL:root error:nil];
    }
}
- (NSArray<NSString *> *)startCommands {
    return @[@"xstartlocalprivateparty", @"ui_zm_gamemodegroup zclassic", @"ui_gametype zclassic",
        @"ui_zm_mapstartlocation hijacked", @"g_gametype zclassic", @"map zm_hijacked"];
}
@end
