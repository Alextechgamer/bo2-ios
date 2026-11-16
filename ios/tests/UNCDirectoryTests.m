#import <Foundation/Foundation.h>
#import "UNCDirectory.h"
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
    for(NSDictionary *change in @[@{@"mode":@"zm"},@{@"state":@"lobby"},@{@"locked":@YES},@{@"players":@8},@{@"id":@"too-long-id"}]) {
        NSMutableDictionary *candidate=[decoded[0] mutableCopy];[candidate addEntriesFromDictionary:change];
        assert(BO2UNCJoinUnavailableReason(candidate));
    }
    for(NSString *name in @[@"Alex-iOS",@"Good Name",@"a_b.1",@"1234567890123456"])assert(BO2UNCPlayerNameValid(name));
    for(NSString *name in @[@"",@"ab",@"Player",@"PLAYER",@"12345678901234567",@"a\"b",@"a\\b",@"a\nb",@"   "])assert(!BO2UNCPlayerNameValid(name));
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
