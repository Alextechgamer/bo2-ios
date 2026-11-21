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

// A cancelled request never calls its completion. Main-thread start/cancel API.
@interface BO2UNCSession : NSObject
- (void)resolveServer:(NSString *)serverID mode:(NSString *)mode pin:(NSString *)pin
               relay:(BOOL)relay completion:(void (^)(BO2UNCRoute *,NSError *))completion;
- (void)cancel;
@end
