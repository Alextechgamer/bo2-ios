#import "LocalContent.h"
#import <CommonCrypto/CommonDigest.h>
#include <string.h>

static id Refuse(NSError **error, NSString *why) {
    if(error)*error=[NSError errorWithDomain:@"BO2LocalContent" code:1 userInfo:@{NSLocalizedDescriptionKey:why}];
    return nil;
}

static NSArray *Rules(NSURL *url,NSError **error) {
    NSString *text=[NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:error];
    if(!text)return nil;
    NSDictionary *limits=@{@"hardcoreMode":@[@0,@1],@"friendlyfiretype":@[@0,@3],
        @"playerHealthRegenTime":@[@0,@60],@"playerMaxHealth":@[@1,@200],@"allowKillcam":@[@0,@1]};
    NSMutableArray *result=[NSMutableArray new];
    NSCharacterSet *spaces=NSCharacterSet.whitespaceCharacterSet;
    for(NSString *raw in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *line=[[raw componentsSeparatedByString:@"//"].firstObject stringByTrimmingCharactersInSet:spaces];
        if(!line.length)continue;
        NSMutableArray *parts=[NSMutableArray new];
        for(NSString *part in [line componentsSeparatedByCharactersInSet:spaces])if(part.length)[parts addObject:part];
        if(parts.count!=3 || ![parts[0] isEqual:@"gts"] || !limits[parts[1]])
            return Refuse(error,@"rules.cfg accepts gts commands for hardcoreMode, friendlyfiretype, playerHealthRegenTime, playerMaxHealth and allowKillcam.");
        NSString *value=parts[2];
        NSArray *range=limits[parts[1]];
        NSInteger number=value.integerValue;
        if(![[NSString stringWithFormat:@"%ld",(long)number] isEqual:value] ||
           number<[range[0] integerValue] || number>[range[1] integerValue] || result.count>=64)
            return Refuse(error,@"rules.cfg has an unsupported value or more than 64 commands.");
        [result addObject:[parts componentsJoinedByString:@" "]];
    }
    return result.count?result:Refuse(error,@"rules.cfg has no gameplay settings.");
}

@implementation BO2LocalContent {
    NSURL *_mapFile;
    NSURL *_snapshotFolder;
}
- (BOOL)usesZombies { return _zombiesMap!=nil || _zombiesPerk!=nil; }
+ (instancetype)zombiesMap:(id<BO2LocalZombiesMap>)map withPerk:(BO2LocalContent *)perk {
    if(!map || (perk && !perk.zombiesPerk))return nil;
    BO2LocalContent *pack=[self new];
    pack->_zombiesMap=map;
    pack->_zombiesPerk=[perk.zombiesPerk copy];
    return pack;
}
+ (instancetype)readZombiesScript:(NSURL *)file error:(NSError **)error {
    NSDictionary *attrs=[NSFileManager.defaultManager attributesOfItemAtPath:file.path error:error];
    if(![attrs[NSFileType] isEqual:NSFileTypeRegular] || [attrs[NSFileSize] unsignedLongLongValue]!=492)
        return Refuse(error,@"This Zombies loader supports the Perk Limit Removed T6 script. Other scripts and usermap archives need their own loader.");
    NSData *data=[NSData dataWithContentsOfURL:file options:0 error:error];
    if(!data)return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes,(CC_LONG)data.length,digest);
    const unsigned char expected[]={0xaf,0xb1,0x3c,0x96,0x41,0xb3,0x82,0xf6,0xe7,0x98,0xb1,0xca,0xe6,0x6a,0x03,0x62,
        0xc3,0x22,0x52,0x12,0x5b,0x65,0xf0,0x54,0x91,0xd9,0xaa,0xd4,0x67,0xbf,0x0f,0xec};
    if(data.length!=492 || memcmp(digest,expected,sizeof expected))return Refuse(error,@"This script differs from the supported Perk Limit Removed version.");
    BO2LocalContent *pack=[self new];
    pack->_zombiesPerk=data;
    return pack;
}
+ (instancetype)readFolder:(NSURL *)folder error:(NSError **)error {
    NSFileManager *fm=NSFileManager.defaultManager;
    if(![[fm attributesOfItemAtPath:folder.path error:error][NSFileType] isEqual:NSFileTypeDirectory])
        return Refuse(error,@"Select an extracted custom Multiplayer folder.");
    NSArray *entries=[fm contentsOfDirectoryAtURL:folder includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:error];
    if(!entries)return nil;
    BO2LocalContent *pack=[self new];
    for(NSURL *file in entries) {
        NSDictionary *attr=[fm attributesOfItemAtPath:file.path error:error];
        if(![attr[NSFileType] isEqual:NSFileTypeRegular])
            return Refuse(error,@"Select a flat folder containing only rules.cfg and/or one self-contained Multiplayer map fastfile.");
        NSString *name=file.lastPathComponent;
        if([name isEqual:@"rules.cfg"]) {
            if([attr[NSFileSize] unsignedLongLongValue]>16384)return Refuse(error,@"rules.cfg exceeds 16 KiB.");
            pack->_rules=[Rules(file,error) copy];
            if(!pack->_rules)return nil;
            continue;
        }
        NSString *map=file.URLByDeletingPathExtension.lastPathComponent;
        NSCharacterSet *invalid=[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789_"].invertedSet;
        if(pack->_mapFile || ![file.pathExtension isEqual:@"ff"] || ![map hasPrefix:@"mp_"] || map.length<=3 ||
           map.length>31 || [map rangeOfCharacterFromSet:invalid].location!=NSNotFound)
            return Refuse(error,@"This package needs a different loader. Choose rules.cfg and/or one retail-compatible mp_*.ff map.");
        NSFileHandle *handle=[NSFileHandle fileHandleForReadingFromURL:file error:error];
        if(!handle)return nil;
        NSData *header=[handle readDataUpToLength:56 error:error];
        [handle closeAndReturnError:nil];
        const unsigned char *p=header.bytes;
        if(header.length!=56 || [attr[NSFileSize] unsignedLongLongValue]<=312 ||
           (memcmp(p,"TAff0100",8) && memcmp(p,"TAffu100",8)) ||
           memcmp(p+8,"\x93\x00\x00\x00",4) || memcmp(p+12,"PHEEBs71",8))
            return Refuse(error,@"The map needs a version 147 T6 PC retail fastfile with an authentication header. Headerless mod-tool fastfiles require a different loader.");
        char zoneName[32]={0};
        memcpy(zoneName,map.UTF8String,map.length);
        if(memcmp(p+24,zoneName,sizeof zoneName))return Refuse(error,@"The fastfile's internal zone name differs from its filename.");
        pack->_mapFile=file;
        pack->_mapName=[map copy];
    }
    if(!pack->_mapFile && !pack->_rules)return Refuse(error,@"The folder is empty. Choose rules.cfg and/or one self-contained mp_*.ff map.");
    if(pack->_mapFile) {
        // Keep a private import after the selected Files provider releases access.
        NSURL *dir=[[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
        if(![fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:error])return nil;
        NSURL *copy=[dir URLByAppendingPathComponent:pack->_mapFile.lastPathComponent];
        if(![fm copyItemAtURL:pack->_mapFile toURL:copy error:error]){[fm removeItemAtURL:dir error:nil];return nil;}
        pack->_mapFile=copy;
        pack->_snapshotFolder=dir;
    }
    return pack;
}
- (void)dealloc {
    if(_snapshotFolder)[NSFileManager.defaultManager removeItemAtURL:_snapshotFolder error:nil];
}

// Mirror only the directory levels needed to add a file. The base assets
// retain their original names and content. This run has its own writable players folder.
static BOOL LinkChildren(NSURL *src,NSURL *dst,NSString *skip,NSError **error) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSArray *children=[fm contentsOfDirectoryAtURL:src.URLByResolvingSymlinksInPath includingPropertiesForKeys:nil options:0 error:error];
    if(!children)return NO;
    for(NSURL *child in children) {
        NSString *name=child.lastPathComponent;
        if([name caseInsensitiveCompare:skip]==NSOrderedSame)continue;
        if(![fm createSymbolicLinkAtURL:[dst URLByAppendingPathComponent:name] withDestinationURL:child error:error])return NO;
    }
    return YES;
}

- (NSURL *)gameRootWithBase:(NSURL *)base error:(NSError **)error {
    if(_zombiesMap)return [_zombiesMap gameRootWithBase:base error:error];
    NSFileManager *fm=NSFileManager.defaultManager;
    NSURL *root=[[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSURL *zone=[root URLByAppendingPathComponent:@"zone"],*all=[zone URLByAppendingPathComponent:@"all"];
    NSURL *originalZone=[[base URLByAppendingPathComponent:@"zone"] URLByResolvingSymlinksInPath];
    NSURL *originalAll=[originalZone URLByAppendingPathComponent:@"all"];
    if(![fm createDirectoryAtURL:all withIntermediateDirectories:YES attributes:nil error:error])return nil;
    BOOL done=NO;
    @try {
        if(![fm createDirectoryAtURL:[root URLByAppendingPathComponent:@"players"] withIntermediateDirectories:YES attributes:nil error:error])return nil;
        NSArray *baseFiles=[fm contentsOfDirectoryAtURL:base includingPropertiesForKeys:nil options:0 error:error];
        if(!baseFiles)return nil;
        for(NSURL *child in baseFiles) {
            NSString *name=child.lastPathComponent;
            if([@[@"players",@"zone"] containsObject:name.lowercaseString])continue;
            if(![fm createSymbolicLinkAtURL:[root URLByAppendingPathComponent:name] withDestinationURL:child error:error])return nil;
        }
        if(!LinkChildren(originalZone,zone,@"all",error) || !LinkChildren(originalAll,all,@"",error))return nil;
        if(_mapFile) {
            NSURL *destination=[all URLByAppendingPathComponent:_mapFile.lastPathComponent];
            if([fm fileExistsAtPath:destination.path])return Refuse(error,@"A base-game map already uses this name. Select a uniquely named custom map.");
            if(![fm linkItemAtURL:_mapFile toURL:destination error:error])return nil;
        }
        done=YES;
        return root;
    } @finally {
        if(!done)[fm removeItemAtURL:root error:nil];
    }
}
@end
