#import <Foundation/Foundation.h>

NSArray<NSDictionary *> *BO2UNCDecodeDirectory(NSData *data, NSError **error);
NSString *BO2UNCJoinUnavailableReason(NSDictionary *decodedServer);
BOOL BO2UNCPlayerNameValid(NSString *name);
// A private server's PIN is exactly four ASCII digits.
BOOL BO2UNCPinValid(NSString *pin);
// YES for a row the directory marks as locked: joining it needs a PIN.
BOOL BO2UNCServerNeedsPIN(NSDictionary *decodedServer);
BOOL BO2UNCHasMapFiles(NSURL *gameDirectory, NSString *mapName, NSString *mode);

// Main-thread API. Cancellation suppresses completion. No Steam/session dependency.
@interface BO2UNCDirectoryRequest : NSObject
- (void)start:(void (^)(NSArray<NSDictionary *> *, NSError *))completion;
- (void)cancel;
@end
