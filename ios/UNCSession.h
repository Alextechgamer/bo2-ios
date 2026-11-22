#import <Foundation/Foundation.h>

// This install's UNC player id: 16 lowercase hex digits, random, kept in the app's private defaults, never logged.
// nil only when the system's secure random generator fails (no weaker fallback exists). Needs Security.framework.
#ifdef __cplusplus
extern "C" {
#endif
NSString *BO2UNCInstallID(void);
#ifdef __cplusplus
}
#endif

@interface BO2UNCRoute : NSObject
@property(nonatomic,readonly) int socketFD;
@property(nonatomic,readonly) NSString *host;
@property(nonatomic,readonly) uint16_t port;
@property(nonatomic,readonly) BOOL relay;
// YES when the host answered the NAT punch (direct routes only). An unanswered punch makes the route a candidate for
// the relay fallback.
@property(nonatomic,readonly) BOOL punchAcknowledged;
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
// The relay fallback of a direct match join: the same request, made on the route's own socket (descriptor, which this
// session takes over and closes) so the indexer sees the join's source address, with relay requested. A direct joinok
// is ignored, and no route is handed back with a socket: the transport keeps its own and is redirected to host:port.
// The PIN is sent again for a private server; a refusal is final (never asked again).
- (void)resolveServer:(NSString *)serverID mode:(NSString *)mode pin:(NSString *)pin
               relay:(BOOL)relay reuseSocket:(int)descriptor completion:(void (^)(BO2UNCRoute *,NSError *))completion;
- (void)cancel;
@end
