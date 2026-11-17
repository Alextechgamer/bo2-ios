#import <Foundation/Foundation.h>

NSArray<NSDictionary *> *BO2UNCDecodeDirectory(NSData *data, NSError **error);
NSString *BO2UNCJoinUnavailableReason(NSDictionary *decodedServer);
BOOL BO2UNCPlayerNameValid(NSString *name);
BOOL BO2UNCHasMapFiles(NSURL *gameDirectory, NSString *mapName);

// Main-thread API. Cancellation suppresses completion. No Steam/session dependency.
@interface BO2UNCDirectoryRequest : NSObject
- (void)start:(void (^)(NSArray<NSDictionary *> *, NSError *))completion;
- (void)cancel;
@end
