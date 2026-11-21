#import <Foundation/Foundation.h>

@interface BO2UNCRoute : NSObject
@property(nonatomic,readonly) int socketFD;
@property(nonatomic,readonly) NSString *host;
@property(nonatomic,readonly) uint16_t port;
@property(nonatomic,readonly) BOOL relay;
// YES when the host is in its lobby: join the party, not a running match.
@property(nonatomic,readonly) BOOL lobby;
@property(nonatomic,readonly) NSDictionary<NSString *,NSString *> *serverInfo;
@end

// Error codes in the "BO2UNC" domain that the launcher acts on. The error text never contains the PIN.
// PINRequired: the server is private and no PIN was given (locked). PINWrong: the PIN was refused (badpin);
// the launcher may ask again. PINLocked: too many wrong PINs (pinlock); the launcher must not retry.
typedef NS_ENUM(NSInteger,BO2UNCErrorCode) {
    BO2UNCErrorPINRequired=4,
    BO2UNCErrorPINWrong=5,
    BO2UNCErrorPINLocked=6,
};

// A cancelled request never calls its completion. Main-thread start/cancel API.
// resolveServer's pin is nil or the 4-digit PIN of a private server. It is used for this one request only:
// held in memory, sent with the join, never stored or logged.
@interface BO2UNCSession : NSObject
- (void)resolveServer:(NSString *)serverID mode:(NSString *)mode pin:(NSString *)pin
               relay:(BOOL)relay completion:(void (^)(BO2UNCRoute *,NSError *))completion;
- (void)cancel;
@end
