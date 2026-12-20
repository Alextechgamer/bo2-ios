#import <Foundation/Foundation.h>
#import "UNCDirectory.h"
#import "InstalledContent.h"
#include <assert.h>

@interface BO2UNCDirectoryRequest (Testing) <NSURLSessionDataDelegate>
@end

static NSData *JSON(id value) { return [NSJSONSerialization dataWithJSONObject:value options:0 error:nil]; }
int main(void) { @autoreleasepool {
    NSDictionary *row=@{@"id":@"abc123",@"hostname":@"Test lobby",@"mapname":@"mp_la",
        @"gametype":@"tdm",@"mode":@"mp",@"players":@2,@"max":@8,
        @"state":@"match",@"plat":@"android",@"lock":@0};
    NSError *error=nil;
    NSArray *decoded=BO2UNCDecodeDirectory(JSON(@[row]),&error);
    assert(decoded.count==1 && !error);
    assert([decoded[0][@"hostname"] isEqual:@"Test lobby"]);
    assert(!BO2UNCJoinUnavailableReason(decoded[0]));
    // A lobby can be joined; a state the app does not know, Project Kennel and a full lobby cannot.
    // Optional playlist and mod fields are kept when they are valid and absent otherwise.
    assert(!decoded[0][@"mm"] && !decoded[0][@"modded"]);
    NSMutableDictionary *withExtras=[row mutableCopy];withExtras[@"mm"]=@"party";withExtras[@"mod"]=@"somemod";
    NSDictionary *extras=BO2UNCDecodeDirectory(JSON(@[withExtras]),&error)[0];
    assert([extras[@"mm"] isEqual:@"party"] && [extras[@"modded"] boolValue]);
    withExtras[@"mm"]=@"not a playlist id!";[withExtras removeObjectForKey:@"mod"];withExtras[@"modded"]=@"1";
    extras=BO2UNCDecodeDirectory(JSON(@[withExtras]),&error)[0];
    assert(!extras[@"mm"] && [extras[@"modded"] boolValue]);
    NSMutableDictionary *inLobby=[decoded[0] mutableCopy];inLobby[@"state"]=@"lobby";
    assert(!BO2UNCJoinUnavailableReason(inLobby));
    for(NSString *kennel in @[@"k9",@"K9"]) {
        NSMutableDictionary *candidate=[inLobby mutableCopy];candidate[@"gametype"]=kennel;
        assert(BO2UNCJoinUnavailableReason(candidate));
        candidate[@"state"]=@"match";assert(BO2UNCJoinUnavailableReason(candidate));
    }
    NSMutableDictionary *notKennel=[inLobby mutableCopy];notKennel[@"gametype"]=@"k99";assert(!BO2UNCJoinUnavailableReason(notKennel));
    // No game type, or an empty one, cannot be shown to be free of Kennel: refused.
    [notKennel removeObjectForKey:@"gametype"];assert(BO2UNCJoinUnavailableReason(notKennel));
    notKennel[@"gametype"]=@"";assert(BO2UNCJoinUnavailableReason(notKennel));
    notKennel[@"gametype"]=@3;assert(BO2UNCJoinUnavailableReason(notKennel));
    for(NSDictionary *change in @[@{@"mode":@"zm"},@{@"state":@"loading"},@{@"players":@8},@{@"id":@"too-long-id"}]) {
        NSMutableDictionary *candidate=[decoded[0] mutableCopy];[candidate addEntriesFromDictionary:change];
        assert(BO2UNCJoinUnavailableReason(candidate));
    }
    // A locked row is joinable with a PIN, and every other refusal still applies to it.
    NSMutableDictionary *locked=[decoded[0] mutableCopy];locked[@"locked"]=@YES;
    assert(BO2UNCServerNeedsPIN(locked) && !BO2UNCServerNeedsPIN(decoded[0]) && !BO2UNCJoinUnavailableReason(locked));
    locked[@"state"]=@"lobby";assert(!BO2UNCJoinUnavailableReason(locked));
    for(NSDictionary *change in @[@{@"mode":@"zm"},@{@"state":@"loading"},@{@"players":@8},@{@"gametype":@"k9"},@{@"gametype":@"K9"},@{@"gametype":@""},@{@"id":@"too-long-id"}]) {
        NSMutableDictionary *candidate=[locked mutableCopy];[candidate addEntriesFromDictionary:change];
        assert(BO2UNCJoinUnavailableReason(candidate));
    }
    NSMutableDictionary *transitMatch=[locked mutableCopy];
    [transitMatch addEntriesFromDictionary:@{@"mode":@"zm",@"state":@"match",@"mapname":@"zm_transit",@"gametype":@"zstandard"}];
    assert(!BO2UNCJoinUnavailableReason(transitMatch));
    transitMatch[@"state"]=@"lobby"; assert(BO2UNCJoinUnavailableReason(transitMatch));
    NSMutableDictionary *wireLocked=[row mutableCopy];wireLocked[@"lock"]=@"1";
    NSArray *lockedRows=BO2UNCDecodeDirectory(JSON(@[wireLocked]),nil);
    assert(lockedRows.count==1 && BO2UNCServerNeedsPIN(lockedRows[0]) && !BO2UNCJoinUnavailableReason(lockedRows[0]));
    for(NSString *pin in @[@"0000",@"1234",@"9876"])assert(BO2UNCPinValid(pin));
    for(id pin in @[@"",@"1",@"123",@"12345",@"12a4",@"abcd",@" 123",@"123 ",@"12 4",@"-123",@"12\n4",@"\u0661\u0662\u0663\u0664",@"\uff11\uff12\uff13\uff14",@1234,NSNull.null])assert(!BO2UNCPinValid(pin));
    assert(!BO2UNCPinValid(nil));
    for(NSString *name in @[@"Alex-iOS",@"Good Name",@"a_b.1",@"1234567890123456"])assert(BO2UNCPlayerNameValid(name));
    for(NSString *name in @[@"",@"ab",@"Player",@"PLAYER",@"12345678901234567",@"a\"b",@"a\\b",@"a\nb",@"   "])assert(!BO2UNCPlayerNameValid(name));
    NSURL *assets=[[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSURL *zone=[assets URLByAppendingPathComponent:@"zone/all" isDirectory:YES];
    assert([NSFileManager.defaultManager createDirectoryAtURL:zone withIntermediateDirectories:YES attributes:nil error:nil]);
    assert(!BO2UNCHasMapFiles(assets,@"mp_hijacked",@"mp"));
    NSURL *map=[zone URLByAppendingPathComponent:@"mp_hijacked.ff"];
    assert([[NSData data] writeToURL:map atomically:YES]);assert(!BO2UNCHasMapFiles(assets,@"mp_hijacked",@"mp"));
    assert([[@"fixture" dataUsingEncoding:NSUTF8StringEncoding] writeToURL:map atomically:YES]);
    assert(BO2UNCHasMapFiles(assets,@"mp_hijacked",@"mp"));
    assert(!BO2UNCHasMapFiles(assets,@"../mp_hijacked",@"mp"));assert(!BO2UNCHasMapFiles(assets,@"mp_hijacked\nquit",@"mp"));
    assert(!BO2UNCHasMapFiles(assets,@"mp_skate",@"mp"));
    NSURL *transit=[zone URLByAppendingPathComponent:@"zm_transit.ff"];
    assert([[@"fixture" dataUsingEncoding:NSUTF8StringEncoding] writeToURL:transit atomically:YES]);
    assert(BO2UNCHasMapFiles(assets,@"zm_transit",@"zm"));
    assert(!BO2UNCHasMapFiles(assets,@"zm_transit",@"mp"));
    assert(!BO2UNCHasMapFiles(assets,@"mp_hijacked",@"zm"));
    assert(!BO2UNCHasMapFiles(assets,@"zm_transit",@"unknown"));
    assert(!BO2NuketownMPInstalled(assets.path,YES));
    NSURL *nuketown=[zone URLByAppendingPathComponent:@"mp_nuketown_2020.ff"];
    assert([[@"fixture" dataUsingEncoding:NSUTF8StringEncoding] writeToURL:nuketown atomically:YES]);
    assert(BO2NuketownMPInstalled(assets.path,YES));
    assert(!BO2NuketownMPInstalled(assets.path,NO));
    NSURL *localized=[assets URLByAppendingPathComponent:@"zone/french" isDirectory:YES];
    assert([NSFileManager.defaultManager createDirectoryAtURL:localized withIntermediateDirectories:YES attributes:nil error:nil]);
    assert([NSFileManager.defaultManager moveItemAtURL:nuketown toURL:[localized URLByAppendingPathComponent:nuketown.lastPathComponent] error:nil]);
    assert(BO2UNCHasMapFiles(assets,@"mp_nuketown_2020",@"mp") && BO2NuketownMPInstalled(assets.path,YES));
    assert(!BO2NuketownMPInstalled(assets.path,NO));
    // The app runs from a folder of links to the installed folders, and at launch from links to those links.
    NSURL *linked=[[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSURL *relinked=[[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
    for(NSURL *folder in @[linked,relinked])
        assert([NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil]);
    assert([NSFileManager.defaultManager createSymbolicLinkAtURL:[linked URLByAppendingPathComponent:@"zone"]
        withDestinationURL:[assets URLByAppendingPathComponent:@"zone"] error:nil]);
    assert([NSFileManager.defaultManager createSymbolicLinkAtURL:[relinked URLByAppendingPathComponent:@"zone"]
        withDestinationURL:[linked URLByAppendingPathComponent:@"zone"] error:nil]);
    for(NSURL *folder in @[linked,relinked]) {
        assert(BO2UNCHasMapFiles(folder,@"mp_hijacked",@"mp") && BO2NuketownMPInstalled(folder.path,YES));
        assert(!BO2UNCHasMapFiles(folder,@"mp_skate",@"mp"));
    }
    for(NSURL *folder in @[relinked,linked])assert([NSFileManager.defaultManager removeItemAtURL:folder error:nil]);
    assert([NSFileManager.defaultManager removeItemAtURL:assets error:nil]);
    NSMutableDictionary *wire=[row mutableCopy];wire[@"players"]=@"2";wire[@"max"]=@"8";wire[@"lock"]=@"0";
    assert(BO2UNCDecodeDirectory(JSON(@[wire]),nil).count==1);
    wire[@"lock"]=@""; // The public directory uses an empty string for unlocked servers.
    NSArray *unlocked=BO2UNCDecodeDirectory(JSON(@[wire]),nil);
    assert(unlocked.count==1 && ![unlocked[0][@"locked"] boolValue]);
    assert(BO2UNCDecodeDirectory(JSON(@[]),nil).count==0);
    assert(!BO2UNCDecodeDirectory(JSON(@{}),nil));
    assert(!BO2UNCDecodeDirectory([@"broken" dataUsingEncoding:NSUTF8StringEncoding],nil));
    assert(!BO2UNCDecodeDirectory([NSMutableData dataWithLength:1024*1024+1],nil));
    NSMutableArray *many=[NSMutableArray new]; for(int i=0;i<1001;i++)[many addObject:row];
    assert(!BO2UNCDecodeDirectory(JSON(many),nil));
    assert(BO2UNCDecodeDirectory(JSON(@[row,row]),nil).count==1);
    for(NSString *key in @[@"id",@"hostname",@"mode",@"players",@"max",@"lock"]) {
        NSMutableDictionary *bad=[row mutableCopy];bad[key]=NSNull.null;
        assert(BO2UNCDecodeDirectory(JSON(@[bad]),nil).count==0);
    }
    for(id value in @[@(-1),@1.5,@YES,@"two",@100000]) {
        NSMutableDictionary *bad=[row mutableCopy];bad[@"players"]=value;
        assert(BO2UNCDecodeDirectory(JSON(@[bad]),nil).count==0);
    }
    NSMutableDictionary *unknown=[row mutableCopy];unknown[@"plat"]=@"future-platform";
    assert(BO2UNCDecodeDirectory(JSON(@[unknown]),nil).count==1);
    NSMutableDictionary *oversized=[row mutableCopy];oversized[@"hostname"]=[@"x" stringByPaddingToLength:257 withString:@"x" startingAtIndex:0];
    assert(BO2UNCDecodeDirectory(JSON(@[oversized]),nil).count==0);
    // Drive delegate boundaries without contacting the network.
    BO2UNCDirectoryRequest *request=[BO2UNCDirectoryRequest new];
    NSURLSession *session=[NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
    [request setValue:session forKey:@"session"];
    [request setValue:[NSMutableData data] forKey:@"bytes"];
    NSURLSessionDataTask *task=[session dataTaskWithURL:[NSURL URLWithString:@"https://example.invalid/"]]; // Never resumed.
    __block int callbacks=0;
    [request setValue:[^(NSArray *rows,NSError *failure){assert(!rows && failure);callbacks++;} copy] forKey:@"completion"];
    [request URLSession:session dataTask:task didReceiveData:[NSMutableData dataWithLength:1024*1024]];
    assert(callbacks==0);
    [request URLSession:session dataTask:task didReceiveData:[NSData dataWithBytes:"x" length:1]];
    assert(callbacks==1);
    [request URLSession:session task:task didCompleteWithError:nil];
    assert(callbacks==1); // stale completion after size rejection
    session=[NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
    [request setValue:session forKey:@"session"];
    [request setValue:[^(NSArray *rows,NSError *failure){callbacks++;} copy] forKey:@"completion"];
    [request cancel];
    [request URLSession:session task:task didCompleteWithError:nil];
    assert(callbacks==1); // explicit cancellation never calls back
    puts("UNC directory validation: PASS");
} return 0; }
