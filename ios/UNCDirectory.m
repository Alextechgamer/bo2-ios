#import "UNCDirectory.h"
#import "InstalledContent.h"
#include <math.h>

static const NSUInteger MaxBytes=1024*1024;
static NSError *Failure(NSString *message) {
    return [NSError errorWithDomain:@"BO2UNC" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}
static BOOL Text(id value, NSUInteger maximum) {
    return [value isKindOfClass:NSString.class] && [value length]>0 && [value length]<=maximum &&
        [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location==NSNotFound;
}
static BOOL Count(id value, NSInteger maximum) {
    if ([value isKindOfClass:NSString.class]) {
        if (![value length] || [value length]>4 ||
            [value rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet]].location!=NSNotFound) return NO;
        return [value integerValue]<=maximum;
    }
    if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID()) return NO;
    double n=[value doubleValue];return isfinite(n) && n>=0 && n<=maximum && floor(n)==n;
}
BOOL BO2UNCPlayerNameValid(NSString *name) {
    NSString *trimmed=[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSCharacterSet *allowed=[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 _-."];
    return name.length>=3 && name.length<=16 && [name isEqual:trimmed] &&
        ![name.lowercaseString isEqual:@"player"] &&
        [name rangeOfCharacterFromSet:allowed.invertedSet].location==NSNotFound;
}
BOOL BO2UNCPinValid(NSString *pin) {
    // Exactly four ASCII digits, as the indexer takes them. decimalDigitCharacterSet would also admit other scripts' digits.
    if(![pin isKindOfClass:NSString.class] || pin.length!=4)return NO;
    for(NSUInteger i=0;i<4;i++){unichar c=[pin characterAtIndex:i];if(c<'0' || c>'9')return NO;}
    return YES;
}
BOOL BO2UNCServerNeedsPIN(NSDictionary *server) {return [server[@"locked"] boolValue];}
NSString *BO2UNCJoinUnavailableReason(NSDictionary *server) {
    NSString *identifier=server[@"id"];
    NSCharacterSet *allowed=[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"];
    if(!Text(identifier,7) || [identifier rangeOfCharacterFromSet:allowed.invertedSet].location!=NSNotFound)
        return @"This server identifier is not supported.";
    BOOL zombies = [server[@"mode"] isEqual:@"zm"];
    if (!zombies && ![server[@"mode"] isEqual:@"mp"]) return @"Unknown game mode.";
    if (zombies && [server[@"state"] isEqual:@"lobby"]) return @"Choose a Zombies match already in progress.";
    if (zombies && ![server[@"mapname"] hasPrefix:@"zm_"]) return @"This server did not report a Zombies map.";
    if(![server[@"state"] isEqual:@"match"] && ![server[@"state"] isEqual:@"lobby"])return @"This server is in a state this app cannot join yet.";
    // Project Kennel (k9) needs content this app does not have. The session also checks the host's playlist.
    // A row carries no playlist id, so a missing game type cannot be vouched for by one: refuse it.
    id gametype=server[@"gametype"];
    if(![gametype isKindOfClass:NSString.class] || ![(NSString *)gametype length])
        return @"This server did not report its game type, so this app cannot tell whether it needs game content it does not have.";
    if([(NSString *)gametype caseInsensitiveCompare:@"k9"]==NSOrderedSame)
        return @"This server is playing Project Kennel (k9), which needs game content this app does not have yet.";
    // A private (locked) server is joinable: the player is asked for its PIN, see BO2UNCPinValid.
    if([server[@"players"] integerValue]>=[server[@"max"] integerValue])return @"This server is full. Refresh to check for a free slot.";
    return nil;
}
BOOL BO2UNCHasMapFiles(NSURL *gameDirectory, NSString *mapName, NSString *mode) {
    return gameDirectory.isFileURL && BO2MapFilePresent(gameDirectory.path,mapName,mode);
}
NSArray<NSDictionary *> *BO2UNCDecodeDirectory(NSData *data, NSError **error) {
    if (error) *error=nil;
    if (data.length>MaxBytes) { if(error)*error=Failure(@"Server list is too large.");return nil; }
    id root=[NSJSONSerialization JSONObjectWithData:data options:0 error:error];
    if (![root isKindOfClass:NSArray.class] || [root count]>1000) {
        if(error)*error=Failure(@"Server list has an unsupported format.");return nil;
    }
    NSMutableArray *rows=[NSMutableArray new];NSMutableSet *ids=[NSMutableSet new];
    for(id raw in root) {
        if (![raw isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *r=raw;
        if (!Text(r[@"id"],64) || !Text(r[@"hostname"],256) ||
            ![@[@"mp",@"zm"] containsObject:r[@"mode"]?:@""] ||
            !Text(r[@"mapname"],128) || !Text(r[@"gametype"],64) ||
            !Text(r[@"plat"],64) || !Text(r[@"state"],32) ||
            !Count(r[@"players"],1024) || !Count(r[@"max"],1024) ||
            [r[@"max"] integerValue]<1 || [r[@"players"] integerValue]>[r[@"max"] integerValue]) continue;
        id lock=r[@"lock"];
        BOOL locked=[lock isEqual:@"1"] || (Count(lock,1) && [lock integerValue]==1);
        if (!locked && ![lock isEqual:@""] && ![lock isEqual:@"0"] && !(Count(lock,1) && [lock integerValue]==0)) continue;
        if ([ids containsObject:r[@"id"]]) continue;
        [ids addObject:r[@"id"]];
        NSMutableDictionary *row=[NSMutableDictionary new];
        for(NSString *key in @[@"id",@"hostname",@"mode",@"mapname",@"gametype",@"plat",@"state",@"players",@"max"])
            row[key]=[r[key] copy];
        row[@"players"]=@([r[@"players"] integerValue]);row[@"max"]=@([r[@"max"] integerValue]);
        row[@"locked"]=@(locked);
        // Optional fields the list may carry. A playlist id lets Find Match leave Party Modes out; a mod marks a server this
        // app cannot join. Anything else about them is ignored (the join's own checks decide again from the indexer's data).
        if (Text(r[@"mm"],15)) row[@"mm"]=[r[@"mm"] copy];
        id mod=r[@"mod"],modded=r[@"modded"];
        BOOL isModded=(Text(mod,64) && ![mod isEqual:@"0"]) || [modded isEqual:@"1"] || [modded isEqual:@YES] || [modded isEqual:@1];
        if (isModded) row[@"modded"]=@YES;
        [rows addObject:[row copy]];
    }
    if ([root count] && !rows.count) {if(error)*error=Failure(@"No supported records in the server list.");return nil;}
    return [rows copy];
}

@interface BO2UNCDirectoryRequest () <NSURLSessionDataDelegate>
@property(nonatomic,strong) NSURLSession *session;
@property(nonatomic,strong) NSMutableData *bytes;
@property(nonatomic,copy) void (^completion)(NSArray *, NSError *);
@end
@implementation BO2UNCDirectoryRequest
- (void)start:(void (^)(NSArray<NSDictionary *> *, NSError *))completion {
    NSAssert(NSThread.isMainThread,@"Main thread required");
    [self cancel];self.completion=completion;self.bytes=[NSMutableData new];
    NSURLSessionConfiguration *config=NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.timeoutIntervalForRequest=10;config.timeoutIntervalForResource=10;
    config.requestCachePolicy=NSURLRequestReloadIgnoringLocalCacheData;
    config.URLCache=nil;config.HTTPCookieStorage=nil;
    self.session=[NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:NSOperationQueue.mainQueue];
    [[self.session dataTaskWithURL:[NSURL URLWithString:@"https://unc-bo2.fun/api/servers"]] resume];
}
- (void)cancel {
    NSAssert(NSThread.isMainThread,@"Main thread required");
    self.completion=nil;[self.session invalidateAndCancel];self.session=nil;self.bytes=nil;
}
- (void)finish:(NSArray *)rows error:(NSError *)error {
    void (^completion)(NSArray *,NSError *)=self.completion;
    [self cancel];if(completion)completion(rows,error);
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
 willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *))completionHandler {
    // Do not redirect directory traffic to an unrelated service.
    completionHandler(nil);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
 didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    if(session!=self.session) {completionHandler(NSURLSessionResponseCancel);return;}
    BOOL valid=[response isKindOfClass:NSHTTPURLResponse.class] && [(NSHTTPURLResponse *)response statusCode]==200;
    if(!valid || response.expectedContentLength>(int64_t)MaxBytes) {
        completionHandler(NSURLSessionResponseCancel);[self finish:nil error:Failure(@"UNC server list is unavailable.")];return;
    }
    completionHandler(NSURLSessionResponseAllow);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    if(session!=self.session)return;
    if(data.length>MaxBytes-self.bytes.length) {[self finish:nil error:Failure(@"Server list is too large.")];return;}
    [self.bytes appendData:data];
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if(session!=self.session)return;
    NSArray *rows=nil;if(!error)rows=BO2UNCDecodeDirectory(self.bytes,&error);
    [self finish:rows error:error];
}
@end
