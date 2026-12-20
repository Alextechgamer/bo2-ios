#import "BO2CustomMap.h"
#import <zlib.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#import "LocalZoneReader/local_zone.h"

// IMPORT-2: generic importer for community Zombies maps. See BO2CustomMap.h for the package layout.

static NSString *const kDomain = @"BO2CustomMap";
static NSString *const kDeclassifiedMessage = @"Zombies Declassified requires Black Ops II with all DLC, including Revolution. This build cannot yet play its shared mod package.";
static const unsigned long long kMaxPackage = 6ull << 30;   // 6 GiB

static id Fail(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:kDomain code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
    return nil;
}
static BOOL FailNo(NSError **error, NSString *message) { Fail(error, message); return NO; }

// ---- store -----------------------------------------------------------------------------------------------------------
static NSURL *StoreURL(BOOL create) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *support = [fm URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask appropriateForURL:nil
        create:create error:nil];
    NSURL *store = [support URLByAppendingPathComponent:@"BO2CustomMaps" isDirectory:YES];
    if (create && ![fm fileExistsAtPath:store.path]) {
        if ([fm createDirectoryAtURL:store withIntermediateDirectories:YES attributes:nil error:nil])
            [store setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];   // 0.5 GB+ per map: keep it out of backups
    }
    return store;
}

static NSURL *NewTemp(NSString *prefix, NSError **error) {
    NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
        URLByAppendingPathComponent:[prefix stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    return [NSFileManager.defaultManager createDirectoryAtURL:url withIntermediateDirectories:NO attributes:nil error:error] ? url : nil;
}

// ---- package inspection ------------------------------------------------------------------------------------------------
static BOOL HasPrefix(NSURL *file, const void *bytes, size_t length) {
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingFromURL:file error:nil];
    if (!handle) return NO;
    NSData *head = [handle readDataUpToLength:length error:nil];
    [handle closeFile];
    return head.length == length && !memcmp(head.bytes, bytes, length);
}

static BOOL ValidMapName(NSString *name) {
    if (![name hasPrefix:@"zm_"] || name.length < 4 || name.length > 48) return NO;
    for (NSUInteger i = 0; i < name.length; ++i) {
        unichar c = [name characterAtIndex:i];
        if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_')) return NO;
    }
    return YES;
}

// Where each kind of file goes inside the game root.
static NSString *Destination(NSString *file) {
    NSString *lower = file.lowercaseString, *ext = lower.pathExtension;
    if ([ext isEqual:@"ff"]) return [lower hasPrefix:@"en_"] ? @"zone/english" : @"zone/all";
    if ([ext isEqual:@"ipak"]) return @"zone/all";
    if ([ext isEqual:@"iwd"]) return @"main";
    if ([ext isEqual:@"sabl"] || [ext isEqual:@"sabs"]) return @"sound";
    return nil;
}

static BOOL AllowedMember(NSString *base) {
    if (!base.length || [base hasPrefix:@"."]) return NO;
    return Destination(base) != nil || [base.lowercaseString isEqual:@"version.json"];
}

// A folder holding one map's files directly. Returns @{name, files, size} or nil with the reason.
static NSDictionary *InspectDirectory(NSURL *dir, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:dir.path error:nil] ?: @[];
    NSMutableDictionary<NSString *, NSString *> *byLower = [NSMutableDictionary new];   // lowercase -> real name (regular files only)
    for (NSString *n in names) {
        BOOL isDir = NO;
        if ([n hasPrefix:@"."] || ![fm fileExistsAtPath:[dir.path stringByAppendingPathComponent:n] isDirectory:&isDir] || isDir) continue;
        byLower[n.lowercaseString] = n;
    }
    NSMutableArray<NSString *> *maps = [NSMutableArray new];
    for (NSString *lower in byLower)
        if ([lower hasSuffix:@".ff"] && [lower hasPrefix:@"zm_"]) [maps addObject:[lower stringByDeletingPathExtension]];
    if (maps.count == 0) return Fail(error, @"No Zombies map found: expected zm_<name>.ff in the chosen folder.");
    if (maps.count > 1) return Fail(error, @"This folder holds more than one map. Choose one map's folder.");
    NSString *map = maps.firstObject;
    if (!ValidMapName(map)) return Fail(error, @"The map name must be zm_ followed by lowercase letters, digits and underscores.");
    NSString *mainFF = byLower[[map stringByAppendingString:@".ff"]], *enFF = byLower[[@"en_" stringByAppendingString:[map stringByAppendingString:@".ff"]]],
             *iwd = byLower[[map stringByAppendingString:@".iwd"]];
    if (!enFF) return Fail(error, [NSString stringWithFormat:@"en_%@.ff is missing.", map]);
    if (![mainFF isEqual:mainFF.lowercaseString] || ![enFF isEqual:enFF.lowercaseString] || (iwd && ![iwd isEqual:iwd.lowercaseString]))
        return Fail(error, @"The map's file names must be lowercase.");
    if (!iwd) return Fail(error, [NSString stringWithFormat:@"%@.iwd is missing.", map]);
    static const char magic[8] = {'T','A','f','f','u','1','0','0'};
    for (NSString *ff in @[mainFF, enFF])
        if (!HasPrefix([dir URLByAppendingPathComponent:ff], magic, 8))
            return Fail(error, [NSString stringWithFormat:@"%@ is not a Black Ops II fastfile.", ff]);
    if (!HasPrefix([dir URLByAppendingPathComponent:iwd], "PK\x03\x04", 4))
        return Fail(error, [NSString stringWithFormat:@"%@ is not a valid archive.", iwd]);
    NSMutableArray<NSString *> *files = [NSMutableArray arrayWithObjects:mainFF, enFF, iwd, nil];
    NSUInteger ipaks = 0;
    NSMutableSet<NSString *> *sabl = [NSMutableSet new], *sabs = [NSMutableSet new];
    for (NSString *lower in [byLower.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *ext = lower.pathExtension;
        if ([ext isEqual:@"ipak"]) { ++ipaks; [files addObject:byLower[lower]]; }
        else if ([ext isEqual:@"sabl"]) { [sabl addObject:lower.stringByDeletingPathExtension]; [files addObject:byLower[lower]]; }
        else if ([ext isEqual:@"sabs"]) { [sabs addObject:lower.stringByDeletingPathExtension]; [files addObject:byLower[lower]]; }
    }
    if (!ipaks) return Fail(error, @"The map's .ipak file is missing.");
    if (!sabl.count || ![sabl isEqualToSet:sabs]) return Fail(error, @"The map's sound banks are missing or incomplete (each .sabl needs its .sabs).");
    NSString *version = byLower[@"version.json"];
    if (version) {
        NSFileHandle *handle = [NSFileHandle fileHandleForReadingFromURL:[dir URLByAppendingPathComponent:version] error:nil];
        NSData *json = [handle readDataUpToLength:65536 error:nil];
        [handle closeFile];
        id parsed = json.length && json.length < 65536 ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
        NSString *named = [parsed isKindOfClass:NSDictionary.class] ? parsed[@"map"] : nil;
        if ([named isKindOfClass:NSString.class] && ![named isEqual:map])
            return Fail(error, [NSString stringWithFormat:@"version.json names %@, but the files are for %@.", named, map]);
        [files addObject:version];
    }
    unsigned long long total = 0;
    for (NSString *f in files) {
        struct stat st;   // follows links
        if (stat([dir.path stringByAppendingPathComponent:f].fileSystemRepresentation, &st) || !S_ISREG(st.st_mode))
            return Fail(error, [NSString stringWithFormat:@"%@ must be a regular file.", f]);
        total += (unsigned long long)st.st_size;
    }
    if (total > kMaxPackage) return Fail(error, @"The map package is larger than 6 GB.");
    return @{@"name":map, @"files":files, @"size":@(total)};
}

static NSArray<NSURL *> *ChildDirectories(NSURL *dir) {
    NSMutableArray *out = [NSMutableArray new];
    if (!dir) return out;
    for (NSURL *child in [NSFileManager.defaultManager contentsOfDirectoryAtURL:dir includingPropertiesForKeys:@[NSURLIsDirectoryKey]
            options:NSDirectoryEnumerationSkipsHiddenFiles error:nil] ?: @[]) {
        NSNumber *isDir = nil;
        [child getResourceValue:&isDir forKey:NSURLIsDirectoryKey error:nil];
        if (isDir.boolValue && ![child.lastPathComponent isEqual:@"__MACOSX"]) [out addObject:child];
    }
    return out;
}

static BOOL HasMapFastfile(NSURL *dir) {
    for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir.path error:nil] ?: @[])
        if ([n.lowercaseString hasPrefix:@"zm_"] && [n.lowercaseString hasSuffix:@".ff"]) return YES;
    return NO;
}

// The folder the user picked, or a folder inside it (an unpacked ZIP is a folder holding a second folder), up to two levels deep.
static NSURL *FindPackageDirectory(NSURL *folder, NSError **error) {
    NSMutableArray<NSURL *> *found = [NSMutableArray new];
    if (HasMapFastfile(folder)) [found addObject:folder];
    else for (NSURL *child in ChildDirectories(folder)) {
        if (HasMapFastfile(child)) [found addObject:child];
        else for (NSURL *grandchild in ChildDirectories(child))
            if (HasMapFastfile(grandchild)) [found addObject:grandchild];
    }
    if (found.count == 1) return found.firstObject;
    if (found.count > 1) return Fail(error, @"That folder holds several maps. Choose one map's folder.");
    return Fail(error, @"No Zombies map found. Choose the folder (or ZIP) that holds zm_<name>.ff, en_zm_<name>.ff, zm_<name>.iwd, an .ipak and the sound banks.");
}

// ---- ZIP (read only: stored and deflated members, no ZIP64, no encryption) --------------------------------------------
static unsigned L16(const uint8_t *p) { return p[0] | ((unsigned)p[1] << 8); }
static uint32_t L32(const uint8_t *p) { return L16(p) | ((uint32_t)L16(p+2) << 16); }

static BOOL DeclassifiedFolder(NSURL *url) {
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSURL *root in @[url, [url URLByAppendingPathComponent:@"t6game"]]) {
        if ([fm fileExistsAtPath:[root URLByAppendingPathComponent:@"mods/dlc5/mod.ff"].path] &&
            [fm fileExistsAtPath:[root URLByAppendingPathComponent:@"usermaps/zm_prototype/zm_prototype.ff"].path] &&
            [fm fileExistsAtPath:[root URLByAppendingPathComponent:@"zone/all/dlczm0_load_zm.ff"].path]) return YES;
    }
    return NO;
}

static uint64_t L64(const uint8_t *p) { return L32(p) | ((uint64_t)L32(p + 4) << 32); }
static bool ZipPathEnds(const uint8_t *name, size_t length, const char *path) {
    size_t n = strlen(path);
    return length >= n && (length == n || name[length-n-1] == '/') && !memcmp(name + length-n, path, n);
}

// Both published ZIPs keep their complete central directory in the final 64 KiB.
// Inspect it without unpacking the 9 GB archive or enabling ZIP64 extraction.
static bool DeclassifiedZipTail(const uint8_t *b, size_t end, uint64_t tailStart) {
    const uint8_t *eocd = b + end;
    uint64_t entries = L16(eocd+10), size = L32(eocd+12), offset = L32(eocd+16);
    if (offset == UINT32_MAX || size == UINT32_MAX || entries == UINT16_MAX) {
        if (end < 76 || L32(eocd-20) != 0x07064b50) return false;
        uint64_t record = L64(eocd-12);
        if (record < tailStart || record-tailStart > end-76) return false;
        const uint8_t *z64 = b + (size_t)(record-tailStart);
        if (L32(z64) != 0x06064b50 || L64(z64+4) < 44) return false;
        entries = L64(z64+32); size = L64(z64+40); offset = L64(z64+48);
    }
    if (offset < tailStart || offset-tailStart > end || size > end-(offset-tailStart)) return false;
    size_t first = (size_t)(offset-tailStart), at = first, limit = first + (size_t)size;
    bool mod = false, map = false, frontend = false, inner = false, readme = false;
    for (uint64_t i = 0; i < entries; ++i) {
        if (limit-at < 46 || L32(b+at) != 0x02014b50) return false;
        const uint8_t *entry = b+at, *name = entry+46;
        size_t n = L16(entry+28), length = 46+n+L16(entry+30)+L16(entry+32);
        if (length > limit-at) return false;
        mod |= ZipPathEnds(name,n,"mods/dlc5/mod.ff");
        map |= ZipPathEnds(name,n,"usermaps/zm_prototype/zm_prototype.ff");
        frontend |= ZipPathEnds(name,n,"zone/all/dlczm0_load_zm.ff");
        inner |= ZipPathEnds(name,n,"DLC5_v2_Full.zip");
        readme |= ZipPathEnds(name,n,"README.txt");
        at += length;
    }
    if (mod && map && frontend) return true;
    if (!inner || !readme || entries != 2) return false;
    static const char project[] = "github.com/HolyJoey/BO2-Requiem-Zombies-Declassified";
    for (size_t i=0; i+sizeof(project)-1 <= first; ++i)
        if (b[i] == 'g' && !memcmp(b+i, project, sizeof(project)-1)) return true;
    return false;
}

typedef struct { char name[256]; uint32_t method, crc, comp, size, offset, flags; } ZipItem;

static NSArray<NSValue *> *ZipItems(FILE *f, NSError **error) {
    if (fseeko(f, 0, SEEK_END)) return Fail(error, @"Could not read the ZIP.");
    off_t total = ftello(f);
    if (total < 22) return Fail(error, @"This is not a ZIP file.");
    off_t tail = total < 65557 ? total : 65557;
    NSMutableData *t = [NSMutableData dataWithLength:(NSUInteger)tail];
    if (fseeko(f, total - tail, SEEK_SET) || fread(t.mutableBytes, 1, (size_t)tail, f) != (size_t)tail) return Fail(error, @"Could not read the ZIP.");
    const uint8_t *tb = t.bytes;
    long eocd = -1;
    for (long i = (long)tail - 22; i >= 0; --i) if (L32(tb + i) == 0x06054b50u) { eocd = i; break; }
    if (eocd < 0) return Fail(error, @"This is not a ZIP file.");
    if (DeclassifiedZipTail(tb, (size_t)eocd, (uint64_t)(total-tail))) return Fail(error, kDeclassifiedMessage);
    uint32_t count = L16(tb + eocd + 10), cdSize = L32(tb + eocd + 12), cdOff = L32(tb + eocd + 16);
    if (count == 0xFFFF || cdSize == 0xFFFFFFFFu || cdOff == 0xFFFFFFFFu)
        return Fail(error, @"ZIP64 archives are not supported. Unpack the ZIP in Files and choose the folder.");
    if ((uint64_t)cdOff + cdSize > (uint64_t)total || cdSize > (32u << 20)) return Fail(error, @"The ZIP is damaged.");
    NSMutableData *cd = [NSMutableData dataWithLength:cdSize];
    if (fseeko(f, cdOff, SEEK_SET) || (cdSize && fread(cd.mutableBytes, 1, cdSize, f) != cdSize)) return Fail(error, @"Could not read the ZIP.");
    const uint8_t *b = cd.bytes;
    NSMutableArray<NSValue *> *items = [NSMutableArray new];
    size_t at = 0;
    for (uint32_t i = 0; i < count; ++i) {
        if (at + 46 > cdSize) return Fail(error, @"The ZIP directory is incomplete.");
        const uint8_t *e = b + at;
        if (L32(e) != 0x02014b50u) return Fail(error, @"The ZIP directory is damaged.");
        unsigned n = L16(e + 28), x = L16(e + 30), c = L16(e + 32);
        if (at + 46 + n + x + c > cdSize) return Fail(error, @"The ZIP directory is incomplete.");
        ZipItem item = {0};
        if (n >= sizeof item.name || memchr(e + 46, 0, n)) return Fail(error, @"The ZIP has an unsupported file name. Unpack it and choose its folder.");
        item.flags = L16(e + 8); item.method = L16(e + 10); item.crc = L32(e + 16); item.comp = L32(e + 20); item.size = L32(e + 24);
        item.offset = L32(e + 42);
        memcpy(item.name, e + 46, n);
        [items addObject:[NSValue valueWithBytes:&item objCType:@encode(ZipItem)]];
        at += 46 + n + x + c;
    }
    return items;
}

// Streams one member to `sink` (return NO to stop). Checks the CRC.
static BOOL ZipStream(FILE *f, const ZipItem *item, BOOL (^sink)(const uint8_t *, size_t), NSError **error) {
    if (item->flags & 1) return FailNo(error, @"The ZIP is encrypted.");
    if (item->method != 0 && item->method != 8) return FailNo(error, @"The ZIP uses an unsupported compression method.");
    uint8_t h[30];
    if (fseeko(f, item->offset, SEEK_SET) || fread(h, 1, 30, f) != 30 || L32(h) != 0x04034b50u ||
        fseeko(f, L16(h + 26) + L16(h + 28), SEEK_CUR)) return FailNo(error, @"The ZIP is damaged.");
    uint8_t in[65536], out[65536];
    uint32_t remaining = item->comp, produced = 0;
    uLong crc = crc32(0, Z_NULL, 0);
    z_stream z; memset(&z, 0, sizeof z);
    if (item->method == 8 && inflateInit2(&z, -15) != Z_OK) return FailNo(error, @"Could not unpack the ZIP.");
    BOOL ok = YES, finished = item->method == 0;
    while (ok && (remaining || (item->method == 8 && !finished))) {
        if (item->method == 0) {
            size_t n = remaining < sizeof in ? remaining : sizeof in;
            if (fread(in, 1, n, f) != n) { ok = NO; break; }
            remaining -= (uint32_t)n; produced += (uint32_t)n; crc = crc32(crc, in, (uInt)n);
            if (!sink(in, n)) { ok = NO; break; }
            continue;
        }
        if (!z.avail_in && remaining) {
            size_t n = remaining < sizeof in ? remaining : sizeof in;
            if (!n || fread(in, 1, n, f) != n) { ok = NO; break; }
            remaining -= (uint32_t)n; z.next_in = in; z.avail_in = (uInt)n;
        }
        z.next_out = out; z.avail_out = sizeof out;
        int r = inflate(&z, Z_NO_FLUSH);
        size_t have = sizeof out - z.avail_out;
        if (have) { produced += (uint32_t)have; crc = crc32(crc, out, (uInt)have); if (!sink(out, have)) { ok = NO; break; } }
        if (r == Z_STREAM_END) { finished = YES; ok = !remaining && !z.avail_in; }
        else if (r != Z_OK) { ok = NO; break; }
    }
    if (item->method == 8) inflateEnd(&z);
    if (!ok || produced != item->size || (uint32_t)crc != item->crc) return FailNo(error, @"The ZIP is damaged (a file did not unpack correctly).");
    return YES;
}

static NSURL *ScriptStore(BOOL create, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *support = [fm URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask
                        appropriateForURL:nil create:create error:error];
    NSURL *root = [support URLByAppendingPathComponent:@"BO2ScriptMods" isDirectory:YES];
    if (create && root && ![fm createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:error]) return nil;
    return root;
}

static BOOL ScriptFileName(NSString *path) {
    NSString *ext = path.pathExtension.lowercaseString;
    return [ext isEqual:@"gsc"] || [ext isEqual:@"gsh"];
}

// Store complete archives off to the side until every selected source file has been validated.
// A Plutonium package keeps its scripts/ and maps/ namespaces. Loose packages use scripts/zm/.
static BOOL ImportScripts(NSURL *source, NSURL *stage, BOOL directory, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableDictionary<NSString *, id> *entries = [NSMutableDictionary dictionary];
    FILE *zip = NULL;
    if (directory) {
        __block NSError *walkError = nil;
        NSString *base = source.lastPathComponent.lowercaseString;
        BOOL selectedNamespace = [base isEqual:@"scripts"] || [base isEqual:@"maps"];
        NSArray *keys = @[NSURLIsSymbolicLinkKey, NSURLIsRegularFileKey];
        NSDirectoryEnumerator *walk = [fm enumeratorAtURL:source includingPropertiesForKeys:keys
            options:NSDirectoryEnumerationSkipsHiddenFiles errorHandler:^BOOL(NSURL *url, NSError *issue) { walkError = issue; return NO; }];
        for (NSURL *url in walk) {
            NSDictionary *attrs = [url resourceValuesForKeys:keys error:error];
            if (!attrs) return NO;
            if ([attrs[NSURLIsSymbolicLinkKey] boolValue]) { [walk skipDescendants]; continue; }
            if (![attrs[NSURLIsRegularFileKey] boolValue] || !ScriptFileName(url.lastPathComponent)) continue;
            NSString *relative = [url.path substringFromIndex:source.path.length + ([source.path hasSuffix:@"/"] ? 0 : 1)];
            if (selectedNamespace) relative = [base stringByAppendingPathComponent:relative];
            entries[relative] = url;
            if (entries.count > 1024) return FailNo(error, @"The mod contains more than 1024 scripts and headers.");
        }
        if (walkError) { if (error) *error = walkError; return NO; }
    } else if ([source.pathExtension.lowercaseString isEqual:@"zip"]) {
        zip = fopen(source.fileSystemRepresentation, "rb");
        if (!zip) return FailNo(error, @"Could not open the mod ZIP.");
        NSArray *items = ZipItems(zip, error);
        if (!items) { fclose(zip); return NO; }
        for (NSValue *value in items) {
            ZipItem item;
            [value getValue:&item];
            // PowerShell ZIPs use Windows separators; preserve the directories for script references.
            NSString *path = [[NSString stringWithUTF8String:item.name] stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
            if (!ScriptFileName(path) || [path hasPrefix:@"__MACOSX/"]) continue;
            if (entries[path] || entries.count >= 1024) {
                fclose(zip);
                return FailNo(error, @"The mod ZIP contains duplicate entries or more than 1024 scripts and headers.");
            }
            entries[path] = value;
        }
    } else if ([source.pathExtension.lowercaseString isEqual:@"gsc"]) {
        entries[source.lastPathComponent] = source;
    } else {
        return FailNo(error, @"Choose a .gsc file, a mod ZIP, or a folder containing scripts.");
    }

    BOOL ok = YES, hasScript = NO;
    NSMutableSet *written = [NSMutableSet set];
    NSArray *paths = [entries.allKeys sortedArrayUsingSelector:@selector(compare:)];
    NSArray *common = [paths.firstObject componentsSeparatedByString:@"/"];
    NSUInteger shared = common.count ? common.count - 1 : 0;
    for (NSString *path in paths) {
        NSArray *parts = [path componentsSeparatedByString:@"/"];
        shared = MIN(shared, parts.count - 1);
        for (NSUInteger i = 0; i < shared; ++i) if (![parts[i] isEqual:common[i]]) { shared = i; break; }
    }
    NSUInteger total = 0;
    for (NSString *path in paths) {
        NSArray *parts = [path.lowercaseString componentsSeparatedByString:@"/"];
        NSUInteger root = [parts indexOfObjectPassingTest:^BOOL(NSString *part, NSUInteger idx, BOOL *stop) {
            return [part isEqual:@"scripts"] || [part isEqual:@"maps"];
        }];
        BOOL invalid = [path containsString:@"\\"] || [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound;
        for (NSString *part in parts) invalid |= !part.length || [part hasPrefix:@"."];
        if (invalid) { ok = FailNo(error, @"The mod contains an invalid script path."); break; }
        NSUInteger start = root == NSNotFound ? (zip ? shared : 0) : root;
        NSString *relative = [[parts subarrayWithRange:NSMakeRange(start, parts.count - start)] componentsJoinedByString:@"/"];
        if (root == NSNotFound) relative = [@"scripts/zm" stringByAppendingPathComponent:relative];
        if ([written containsObject:relative]) { ok = FailNo(error, [NSString stringWithFormat:@"Two files use the same script path, %@.", relative]); break; }
        [written addObject:relative];
        NSURL *dst = [stage URLByAppendingPathComponent:relative];
        if (![fm createDirectoryAtURL:dst.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:error]) { ok = NO; break; }
        id entry = entries[path];
        ZipItem member = {0};
        unsigned long long size;
        if (zip) { [entry getValue:&member]; size = member.size; }
        else {
            NSNumber *bytes = nil;
            if (![entry getResourceValue:&bytes forKey:NSURLFileSizeKey error:error]) { ok = NO; break; }
            size = bytes.unsignedLongLongValue;
        }
        if (size > (8u << 20) || total + size > (64u << 20)) { ok = FailNo(error, @"A mod can contain up to 64 MB of source, with up to 8 MB per file."); break; }
        total += (NSUInteger)size;
        if (zip) {
            NSMutableData *data = [NSMutableData dataWithCapacity:(NSUInteger)size];
            ok = ZipStream(zip, &member, ^BOOL(const uint8_t *p, size_t n) {
                if (n > size - data.length) return NO;
                [data appendBytes:p length:n];
                return YES;
            }, error) && [data writeToURL:dst options:NSDataWritingWithoutOverwriting error:error];
        } else ok = [fm copyItemAtURL:entry toURL:dst error:error];
        if (!ok) break;
        hasScript |= [relative.pathExtension isEqual:@"gsc"];
    }
    if (zip) fclose(zip);
    return ok && (hasScript || FailNo(error, @"The selected mod contains no .gsc files."));
}

static BOOL ReportIncludesInstall(struct timespec written, struct timespec installed) {
    if (written.tv_sec == installed.tv_sec) return written.tv_nsec >= installed.tv_nsec;
    return written.tv_sec > installed.tv_sec;
}

@implementation BO2ScriptMod {
    NSURL *_folder;
    NSString *_lastRun;
}
- (NSString *)name { return _folder.lastPathComponent; }
- (NSString *)lastRun { return _lastRun; }
- (NSURL *)disabledMarker { return [_folder URLByAppendingPathComponent:@".disabled"]; }
- (BOOL)enabled { return ![NSFileManager.defaultManager fileExistsAtPath:self.disabledMarker.path]; }
- (BOOL)setEnabled:(BOOL)enabled error:(NSError **)error {
    if (enabled == self.enabled) return YES;
    if (enabled) return [NSFileManager.defaultManager removeItemAtURL:self.disabledMarker error:error];
    return [[NSData data] writeToURL:self.disabledMarker options:NSDataWritingAtomic error:error];
}
- (BOOL)removeWithError:(NSError **)error { return [NSFileManager.defaultManager removeItemAtURL:_folder error:error]; }
+ (instancetype)importFromURL:(NSURL *)url error:(NSError **)error {
    NSNumber *directory = nil, *symlink = nil;
    if (![url getResourceValue:&directory forKey:NSURLIsDirectoryKey error:error] ||
        ![url getResourceValue:&symlink forKey:NSURLIsSymbolicLinkKey error:error]) return nil;
    if (symlink.boolValue) return Fail(error, @"Choose the mod file or folder itself.");
    if (directory.boolValue && DeclassifiedFolder(url)) return Fail(error, kDeclassifiedMessage);
    NSString *name = directory.boolValue ? url.lastPathComponent : url.lastPathComponent.stringByDeletingPathExtension;
    if (!name.length || [name hasPrefix:@"."] || [name isEqual:@"*"] || [name containsString:@";"] ||
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound ||
        [name.lowercaseString hasPrefix:@"last-run.txt"]) return Fail(error, @"Rename the mod before importing it.");
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *store = ScriptStore(YES, error);
    if (!store) return nil;
    NSURL *installed = [store URLByAppendingPathComponent:name isDirectory:YES];
    if ([fm fileExistsAtPath:installed.path]) return Fail(error, @"A mod with this name is already installed. Remove it to import a new copy.");
    NSURL *stage = [store URLByAppendingPathComponent:[@".import-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    if (![fm createDirectoryAtURL:stage withIntermediateDirectories:NO attributes:nil error:error]) return nil;
    if (!ImportScripts(url, stage, directory.boolValue, error) || ![fm moveItemAtURL:stage toURL:installed error:error]) {
        [fm removeItemAtURL:stage error:nil];
        return nil;
    }
    BO2ScriptMod *mod = [self new];
    mod->_folder = installed;
    return mod;
}
+ (NSArray<BO2ScriptMod *> *)installedMods {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *store = ScriptStore(NO, nil);
    if (!store) return @[];
    NSArray *folders = [fm contentsOfDirectoryAtURL:store includingPropertiesForKeys:@[NSURLIsDirectoryKey, NSURLIsSymbolicLinkKey]
        options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
    NSURL *reportURL = [store URLByAppendingPathComponent:@"last-run.txt"];
    NSFileHandle *reportFile = [NSFileHandle fileHandleForReadingFromURL:reportURL error:nil];
    struct stat reportInfo = {0};
    NSString *report = nil;
    // The runtime replaces the report atomically. Read its timestamp and text from the same file.
    if (reportFile && fstat(reportFile.fileDescriptor, &reportInfo) == 0) {
        NSData *data = [reportFile readDataToEndOfFileAndReturnError:nil];
        if (data) report = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    }
    [reportFile closeFile];
    NSMutableDictionary<NSString *, NSMutableArray *> *statuses = [NSMutableDictionary dictionary];
    for (NSString *line in [report componentsSeparatedByString:@"\n"]) {
        NSArray *fields = [line componentsSeparatedByString:@"\t"];
        if (fields.count < 3) continue;
        NSMutableArray *rows = statuses[fields[0]];
        if (!rows) statuses[fields[0]] = rows = [NSMutableArray array];
        [rows addObject:[NSString stringWithFormat:@"%@ · %@", fields[1], fields[2]]];
    }
    NSMutableArray *mods = [NSMutableArray array];
    for (NSURL *url in folders) {
        NSDictionary *attrs = [url resourceValuesForKeys:@[NSURLIsDirectoryKey, NSURLIsSymbolicLinkKey] error:nil];
        if (![attrs[NSURLIsDirectoryKey] boolValue] || [attrs[NSURLIsSymbolicLinkKey] boolValue]) continue;
        BO2ScriptMod *mod = [self new];
        mod->_folder = url;
        NSArray *rows = statuses[mod.name];
        struct stat folderInfo;
        // A reinstall creates a new folder. Toggling the .disabled marker leaves its birth time intact.
        if (rows.count && lstat(url.fileSystemRepresentation, &folderInfo) == 0 &&
            ReportIncludesInstall(reportInfo.st_mtimespec, folderInfo.st_birthtimespec)) {
            mod->_lastRun = [rows componentsJoinedByString:@"\n"];
        }
        [mods addObject:mod];
    }
    return [mods sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]]];
}
+ (void)configureForLocalZombies:(BOOL)localZombies {
    NSString *root = nil, *enabled = nil;
    if (localZombies) {
#if TARGET_OS_SIMULATOR
        static NSString *testRoot, *testEnabled;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            if (getenv("BO2_SCRIPT_MODS")) testRoot = @(getenv("BO2_SCRIPT_MODS"));
            if (getenv("BO2_SCRIPT_MODS_ON")) testEnabled = @(getenv("BO2_SCRIPT_MODS_ON"));
        });
        root = testRoot; enabled = testEnabled;
#endif
        if (!root) {
            NSMutableArray *names = [NSMutableArray array];
            for (BO2ScriptMod *mod in self.installedMods) if (mod.enabled) [names addObject:mod.name];
            if (names.count) { root = ScriptStore(NO, nil).path; enabled = [names componentsJoinedByString:@";"]; }
        }
    }
    if (root.length && enabled.length) {
        setenv("BO2_SCRIPT_MODS", root.fileSystemRepresentation, 1);
        setenv("BO2_SCRIPT_MODS_ON", enabled.UTF8String, 1);
    } else {
        unsetenv("BO2_SCRIPT_MODS");
        unsetenv("BO2_SCRIPT_MODS_ON");
    }
}
@end

static BOOL MapCanContinue(NSProgress *progress, NSError **error) {
    if (!progress.cancelled) return YES;
    if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError
                                        userInfo:@{NSLocalizedDescriptionKey:@"Map import cancelled."}];
    return NO;
}

static BOOL MapIOError(NSError **error, int code, NSString *file) {
    if (error) {
        if (code == ENOSPC || code == EDQUOT)
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code
                userInfo:@{NSLocalizedDescriptionKey:@"Not enough free storage to import this map."}];
        else *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:@{NSFilePathErrorKey:file}];
    }
    return NO;
}

static BOOL PrepareMapCopy(NSURL *stage, uint64_t size, NSProgress *progress, NSError **error) {
    if (!MapCanContinue(progress, error)) return NO;
    NSNumber *free = nil;
    [stage getResourceValue:&free forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
    if (free && free.unsignedLongLongValue < size + (300ull << 20))
        return MapIOError(error, ENOSPC, stage.path);
    progress.completedUnitCount = 0;
    progress.totalUnitCount = (int64_t)size;
    return YES;
}

static BOOL WriteMapBytes(int fd, const uint8_t *p, size_t n, NSURL *file, NSProgress *progress, NSError **error) {
    if (n > (uint64_t)(progress.totalUnitCount - progress.completedUnitCount))
        return FailNo(error, @"A map file exceeds its reported size. Choose the original package again.");
    while (n) {
        if (!MapCanContinue(progress, error)) return NO;
        ssize_t wrote = write(fd, p, n);
        if (wrote < 0 && errno == EINTR) continue;
        if (wrote <= 0) return MapIOError(error, wrote < 0 ? errno : EIO, file.path);
        p += wrote;
        n -= (size_t)wrote;
        progress.completedUnitCount += wrote;
    }
    return YES;
}

static BOOL CopyMapFile(NSURL *source, NSURL *dest, NSProgress *progress, NSError **error) {
    if (!MapCanContinue(progress, error)) return NO;
    int input = open(source.fileSystemRepresentation, O_RDONLY | O_NONBLOCK);
    if (input < 0) return MapIOError(error, errno, source.path);
    struct stat st;
    if (fstat(input, &st) || !S_ISREG(st.st_mode)) {
        close(input);
        return FailNo(error, @"A selected map file is no longer a regular file.");
    }
    int output = open(dest.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY, 0600);
    BOOL ok = output >= 0;
    if (!ok) MapIOError(error, errno, dest.path);
    uint8_t buffer[65536];
    while (ok && (ok = MapCanContinue(progress, error))) {
        ssize_t count = read(input, buffer, sizeof buffer);
        if (count == 0) break;
        if (count < 0 && errno == EINTR) continue;
        ok = count < 0 ? MapIOError(error, errno, source.path) :
                         WriteMapBytes(output, buffer, (size_t)count, dest, progress, error);
    }
    if (output >= 0 && close(output) && ok) ok = MapIOError(error, errno, dest.path);
    close(input);
    return ok;
}

// Windows PowerShell's Compress-Archive writes backslashes in wrapped ZIPs.
// Map packages are flattened, so only the final component becomes an iOS filename.
static const char *MapZipLeaf(const char *path) {
    if (!strncmp(path, "__MACOSX", 8) && (path[8] == '/' || path[8] == '\\')) return "";
    const char *leaf = path;
    for (const char *p = path; *p; ++p)
        if (*p == '/' || *p == '\\') leaf = p + 1;
    return leaf;
}

static BOOL ExtractZip(NSURL *zip, NSURL *stage, NSProgress *progress, NSError **error) {
    FILE *f = fopen(zip.fileSystemRepresentation, "rb");
    if (!f) return MapIOError(error, errno, zip.path);
    @try {
        NSArray<NSValue *> *items = ZipItems(f, error);
        if (!items) return NO;
        NSMutableSet<NSString *> *seen = [NSMutableSet new];
        NSMutableArray<NSValue *> *members = [NSMutableArray new];
        uint64_t total = 0;
        for (NSValue *v in items) {
            if (!MapCanContinue(progress, error)) return NO;
            ZipItem item; [v getValue:&item];
            NSString *base = [NSString stringWithUTF8String:MapZipLeaf(item.name)];
            if (!AllowedMember(base)) continue;
            if ([seen containsObject:base.lowercaseString])
                return FailNo(error, [NSString stringWithFormat:@"The ZIP holds %@ more than once. It must hold one map.", base]);
            [seen addObject:base.lowercaseString];
            [members addObject:v];
            total += item.size;
            if (total > kMaxPackage) return FailNo(error, @"The map package is larger than 6 GB.");
        }
        if (!PrepareMapCopy(stage, total, progress, error)) return NO;
        for (NSValue *v in members) {
            if (!MapCanContinue(progress, error)) return NO;
            ZipItem item; [v getValue:&item];
            NSString *base = [NSString stringWithUTF8String:MapZipLeaf(item.name)];
            NSURL *dest = [stage URLByAppendingPathComponent:base];
            int fd = open(dest.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY, 0600);
            if (fd < 0) return MapIOError(error, errno, dest.path);
            __block NSError *writeError = nil;
            NSError *streamError = nil;
            BOOL ok = ZipStream(f, &item, ^BOOL(const uint8_t *bytes, size_t n) {
                return WriteMapBytes(fd, bytes, n, dest, progress, &writeError);
            }, &streamError);
            if (close(fd) && ok) return MapIOError(error, errno, dest.path);
            if (!ok) {
                if (error) *error = writeError ?: streamError;
                return NO;
            }
        }
        return YES;
    } @finally { fclose(f); }
}

// Both paths live in the same private store. EXCL creates a first install, and SWAP
// exchanges an existing nonempty directory in one filesystem operation.
static BOOL InstallMap(NSURL *stage, NSURL *dest, NSProgress *progress, NSError **error) {
    if (!MapCanContinue(progress, error)) return NO;
    const char *src = stage.fileSystemRepresentation, *dst = dest.fileSystemRepresentation;
    if (renamex_np(src, dst, RENAME_EXCL) == 0) return YES;
    if (errno == EEXIST && renamex_np(src, dst, RENAME_SWAP) == 0) return YES;
    return MapIOError(error, errno, dest.path);
}

// Cleanup can run when a second launcher scene opens during an import.
static NSMutableSet<NSString *> *ActiveMapStages(void) {
    static NSMutableSet *stages;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ stages = [NSMutableSet new]; });
    return stages;
}

// One member of a ZIP in memory (up to 32 MB), name compared case-insensitively.
static NSData *ZipMember(NSURL *zip, NSString *member) {
    FILE *f = fopen(zip.fileSystemRepresentation, "rb");
    if (!f) return nil;
    NSMutableData *data = nil;
    for (NSValue *v in ZipItems(f, NULL) ?: @[]) {
        ZipItem item; [v getValue:&item];
        if ([[NSString stringWithUTF8String:item.name].lowercaseString isEqual:member.lowercaseString] && item.size < (32u << 20)) {
            NSMutableData *buffer = [NSMutableData dataWithCapacity:item.size];
            if (ZipStream(f, &item, ^BOOL(const uint8_t *bytes, size_t n) { [buffer appendBytes:bytes length:n]; return YES; }, NULL)) data = buffer;
            break;
        }
    }
    fclose(f);
    return data;
}

// ---- the map ----------------------------------------------------------------------------------------------------------
@implementation BO2CustomMap {
    NSURL *_files;            // folder holding the map's files
    NSArray<NSString *> *_names;   // the files in it that belong to the map
    NSURL *_decoded;
    NSString *_location;
}
- (instancetype)initWithDirectory:(NSURL *)dir info:(NSDictionary *)info removable:(BOOL)removable {
    if ((self = [super init])) {
        _files = dir;
        _name = info[@"name"];
        _names = info[@"files"];
        _size = [info[@"size"] unsignedLongLongValue];
        _removable = removable;
        _title = [BO2CustomMap titleForMapName:_name];
    }
    return self;
}
+ (NSString *)titleForMapName:(NSString *)name {
    NSString *rest = [name hasPrefix:@"zm_"] ? [name substringFromIndex:3] : name;
    NSMutableArray *words = [NSMutableArray new];
    for (NSString *w in [rest componentsSeparatedByString:@"_"])
        if (w.length) [words addObject:[[[w substringToIndex:1] uppercaseString] stringByAppendingString:[w substringFromIndex:1]]];
    return words.count ? [words componentsJoinedByString:@" "] : name;
}
- (NSString *)labelSpec { return [NSString stringWithFormat:@"%@=%@", _name, _title]; }

+ (instancetype)mapFromFolder:(NSURL *)folder error:(NSError **)error { return [self importFromURL:folder error:error]; }

+ (instancetype)importFromURL:(NSURL *)url error:(NSError **)error {
    return [self importFromURL:url progress:nil error:error];
}

+ (instancetype)importFromURL:(NSURL *)url progress:(NSProgress *)progress error:(NSError **)error {
    progress = progress ?: [NSProgress discreteProgressWithTotalUnitCount:-1];
    if (!MapCanContinue(progress, error)) return nil;
    if (!url.isFileURL) return Fail(error, @"Choose a map folder or ZIP.");
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:url.path isDirectory:&isDir]) return Fail(error, @"The chosen item is not available.");
    if (isDir && DeclassifiedFolder(url)) return Fail(error, kDeclassifiedMessage);
    NSURL *store = StoreURL(YES);
    if (!store) return Fail(error, @"The app's storage is unavailable.");
    NSURL *stage = [store URLByAppendingPathComponent:[@".import-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    @synchronized (ActiveMapStages()) {
        if (![fm createDirectoryAtURL:stage withIntermediateDirectories:NO attributes:nil error:error]) return nil;
        [ActiveMapStages() addObject:stage.lastPathComponent];
    }
    @try {
        NSDictionary *sourceInfo = nil;
        if (isDir) {
            NSURL *dir = FindPackageDirectory(url, error);
            if (!dir) return nil;
            sourceInfo = InspectDirectory(dir, error);
            if (!sourceInfo || !PrepareMapCopy(stage, [sourceInfo[@"size"] unsignedLongLongValue], progress, error)) return nil;
            for (NSString *name in sourceInfo[@"files"])
                if (!CopyMapFile([dir URLByAppendingPathComponent:name], [stage URLByAppendingPathComponent:name], progress, error)) return nil;
        } else {
            if (![url.pathExtension.lowercaseString isEqual:@"zip"]) return Fail(error, @"Choose a map folder or a .zip file.");
            if (!ExtractZip(url, stage, progress, error)) return nil;
        }
        if (!MapCanContinue(progress, error)) return nil;
        NSDictionary *info = InspectDirectory(stage, error);
        if (!info) return nil;
        if (sourceInfo && ![sourceInfo isEqual:info])
            return Fail(error, @"The selected map changed while it was being imported. Choose the folder again.");
        NSString *name = info[@"name"];
        NSURL *dest = [store URLByAppendingPathComponent:name isDirectory:YES];
        @synchronized (ActiveMapStages()) {
            if (!InstallMap(stage, dest, progress, error)) return nil;
        }
        fprintf(stderr, "[custom-map] imported %s (%llu bytes) into %s\n", name.UTF8String, [info[@"size"] unsignedLongLongValue], dest.path.UTF8String);
        return [[self alloc] initWithDirectory:dest info:info removable:YES];
    } @finally {
        // After a swap, stage holds the old installation. After a failure, it holds only the partial copy.
        [fm removeItemAtURL:stage error:nil];
        @synchronized (ActiveMapStages()) { [ActiveMapStages() removeObject:stage.lastPathComponent]; }
    }
}

+ (NSArray<BO2CustomMap *> *)installedMapsWithBase:(NSURL *)base {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<BO2CustomMap *> *maps = [NSMutableArray new];
    NSMutableSet *have = [NSMutableSet new];
    NSURL *store = StoreURL(NO);
    for (NSURL *dir in ChildDirectories(store)) {
        NSDictionary *info = InspectDirectory(dir, NULL);
        if (!info || ![info[@"name"] isEqual:dir.lastPathComponent]) continue;
        [maps addObject:[[self alloc] initWithDirectory:dir info:info removable:YES]];
        [have addObject:info[@"name"]];
    }
    // Packages already sitting in the game files (usermaps/<map>/): listed, played, never deleted by the app.
    NSURL *usermaps = base ? [base URLByAppendingPathComponent:@"usermaps" isDirectory:YES] : nil;
    for (NSString *n in usermaps ? ([fm contentsOfDirectoryAtPath:usermaps.URLByResolvingSymlinksInPath.path error:nil] ?: @[]) : @[]) {
        if (![n hasPrefix:@"zm_"] || [have containsObject:n]) continue;
        NSURL *dir = [usermaps URLByAppendingPathComponent:n isDirectory:YES];
        NSDictionary *info = InspectDirectory(dir, NULL);
        if (!info || ![info[@"name"] isEqual:n]) continue;
        [maps addObject:[[self alloc] initWithDirectory:dir info:info removable:NO]];
    }
    [maps sortUsingComparator:^NSComparisonResult(BO2CustomMap *a, BO2CustomMap *b) { return [a.name compare:b.name]; }];
    return maps;
}

- (BOOL)removeWithError:(NSError **)error {
    NSURL *store = StoreURL(NO);
    NSString *expected = [store.URLByResolvingSymlinksInPath.path stringByAppendingPathComponent:_name];
    if (!_removable || ![_files.URLByResolvingSymlinksInPath.path isEqual:expected])
        return FailNo(error, @"This map is part of the game files and is not removed by the app.");
    @synchronized (ActiveMapStages()) { return [NSFileManager.defaultManager removeItemAtURL:_files error:error]; }
}

+ (void)removeStaleRoots {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *tmp = [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
    for (NSString *n in [fm contentsOfDirectoryAtPath:tmp.path error:nil] ?: @[])
        if ([n hasPrefix:@"BO2Root-"] || [n hasPrefix:@"BO2Import-"]) [fm removeItemAtURL:[tmp URLByAppendingPathComponent:n] error:nil];
    // A copy that was cut short by a kill leaves its staging folder in the store (never listed as a map).
    NSURL *store = StoreURL(NO);
    @synchronized (ActiveMapStages()) {
        for (NSString *n in store ? ([fm contentsOfDirectoryAtPath:store.path error:nil] ?: @[]) : @[])
            if ([n hasPrefix:@".import-"] && ![ActiveMapStages() containsObject:n])
                [fm removeItemAtURL:[store URLByAppendingPathComponent:n] error:nil];
    }
}

// ---- start --------------------------------------------------------------------------------------------------------------
// The start location (ui_zm_mapstartlocation) is the <loc> of the entity file's "zclassic_<loc>" script_string tokens
// (Hijacked: zclassic_hijacked); a map without them gets its own name without zm_.
- (NSString *)startLocation {
    @synchronized (self) {
        if (_location) return _location;
        NSString *fallback = [_name substringFromIndex:3];
        NSData *data = ZipMember([_files URLByAppendingPathComponent:[_name stringByAppendingString:@".iwd"]],
            [NSString stringWithFormat:@"maps/mp/%@.d3dbsp", _name]);
        NSString *text = data ? [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] : nil;
        NSMutableDictionary<NSString *, NSNumber *> *count = [NSMutableDictionary new];
        NSString *best = nil;
        if (text.length) {
            NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"\"script_string\"\\s+\"([^\"]*)\"" options:0 error:nil];
            for (NSTextCheckingResult *m in [re matchesInString:text options:0 range:NSMakeRange(0, text.length)])
                for (NSString *token in [[text substringWithRange:[m rangeAtIndex:1]] componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]) {
                    if (![token hasPrefix:@"zclassic_"] || [token hasPrefix:@"zclassic_perks_"] || token.length <= 9) continue;
                    NSString *loc = [token substringFromIndex:9];
                    count[loc] = @(count[loc].integerValue + 1);
                    if (!best || count[loc].integerValue > count[best].integerValue) best = loc;
                }
        }
        _location = best ?: fallback;
        fprintf(stderr, "[custom-map] %s start location '%s' (%s)\n", _name.UTF8String, _location.UTF8String, best ? "from the entity file" : "from the map name, untested");
        return _location;
    }
}
- (NSArray<NSString *> *)startCommands {
    return @[@"xstartlocalprivateparty", @"ui_zm_gamemodegroup zclassic", @"ui_gametype zclassic",
        [@"ui_zm_mapstartlocation " stringByAppendingString:self.startLocation], @"g_gametype zclassic",
        [@"map " stringByAppendingString:_name]];
}

// ---- game root --------------------------------------------------------------------------------------------------------
// Mirror the directories receiving additions. A base symlink never becomes a write destination. This keeps a normal local
// Zombies launch independent.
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
- (NSURL *)gameRootWithBase:(NSURL *)base error:(NSError **)error {
    if (!base.isFileURL) return Fail(error,@"The base game directory is unavailable.");
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *root = NewTemp(@"BO2Root-", error);
    if (!root) return nil;
    BOOL done = NO;
    @try {
        NSArray *paths = @[@"", @"zone", @"zone/all", @"zone/english", @"sound", @"main", @"usermaps", @"mods"];
        NSSet *branches = [NSSet setWithArray:paths];
        for (NSString *path in paths) {
            NSURL *dest = path.length ? [root URLByAppendingPathComponent:path] : root;
            NSURL *src = path.length ? [base URLByAppendingPathComponent:path] : base;
            if (path.length && ![fm createDirectoryAtURL:dest withIntermediateDirectories:NO attributes:nil error:error]) return nil;
            if (!Mirror(src,dest,path,branches,error)) return nil;
        }
        if (![fm createDirectoryAtURL:[root URLByAppendingPathComponent:@"players"] withIntermediateDirectories:NO attributes:nil error:error]) return nil;
        for (NSString *name in _names) {
            NSString *where = Destination(name);
            if (!where) continue;   // version.json: stays in the map folder
            NSURL *dest = [[root URLByAppendingPathComponent:where] URLByAppendingPathComponent:name];
            [fm removeItemAtURL:dest error:nil];   // a copy of this file already in the game folder is mirrored as a link; the imported one wins
            NSURL *source = [_files URLByAppendingPathComponent:name];
            if (![fm linkItemAtURL:source toURL:dest error:nil] &&   // hard link; a symbolic link where the volumes differ
                ![fm createSymbolicLinkAtURL:dest withDestinationURL:source error:error]) return nil;
            fprintf(stderr, "[custom-map] %s/%s <- %s\n", where.UTF8String, name.UTF8String, source.path.UTF8String);
        }
        for (NSString *where in @[@"usermaps", @"mods"]) {
            NSURL *link = [[root URLByAppendingPathComponent:where] URLByAppendingPathComponent:_name];
            [fm removeItemAtURL:link error:nil];   // a mirrored link of the same name
            if (![fm createSymbolicLinkAtURL:link withDestinationURL:_files error:error]) return nil;
        }
        done = YES;
        return root;
    } @finally {
        if (!done) [fm removeItemAtURL:root error:nil];
    }
}

// ---- old hand-registration runtime (not in the current Zombies framework) -------------------------------------------------
- (NSURL *)decodedZoneNamed:(NSString *)zone {
    if (![_name isEqual:@"zm_hijacked"] || (![zone isEqual:@"zm_hijacked"] && ![zone isEqual:@"en_zm_hijacked"])) return nil;
    @synchronized (self) {
        if (!_decoded) { _decoded = NewTemp(@"BO2Import-", NULL); if (!_decoded) return nil; }
        NSURL *dest = [_decoded URLByAppendingPathComponent:[zone stringByAppendingPathExtension:@"xfile"]];
        if (![NSFileManager.defaultManager fileExistsAtPath:dest.path]) {
            size_t size = [zone isEqual:@"zm_hijacked"] ? 429987952 : 6687;
            NSURL *source = [_files URLByAppendingPathComponent:[zone stringByAppendingPathExtension:@"ff"]];
            FILE *input = fopen(source.fileSystemRepresentation, "rb");
            FILE *output = input ? fopen(dest.fileSystemRepresentation, "wbx") : NULL;
            struct local_zone_stats stats = {0};
            BOOL complete = output && local_zone_decode(input, zone.UTF8String, output, size, &stats) == 0 && stats.decoded_bytes == size;
            if (output && fclose(output) != 0) complete = NO;
            if (input) fclose(input);
            if (!complete) { [NSFileManager.defaultManager removeItemAtURL:dest error:nil]; return nil; }
        }
        return dest;
    }
}
- (void)dealloc {
    if (_decoded) [NSFileManager.defaultManager removeItemAtURL:_decoded error:nil];
}
@end
