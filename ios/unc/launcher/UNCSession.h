#import <Foundation/Foundation.h>

// This install's UNC player id: 16 lowercase hex digits, random, kept in the app's private defaults, never logged.
// nil only when the system's secure random generator fails (no weaker fallback exists). Needs Security.framework.
#ifdef __cplusplus
extern "C" {
#endif
NSString *BO2UNCInstallID(void);
// Trim outer spaces and check the UNC hostname grammar. A nil result means the name is invalid.
NSString *BO2UNCValidatedHostName(NSString *name);
// nil when both fields can be published. An empty or nil PIN selects a public lobby.
NSString *BO2UNCHostValidationError(NSString *name,NSString *pin);
#ifdef __cplusplus
}
#endif

// One foreground, stock Multiplayer match. Main thread owns start and stop.
@interface BO2UNCMatchPublisher : NSObject
- (NSString *)takeJoinNotice;
@property(atomic,copy,readonly) NSString *status;
- (void)startWithHandle:(void *)handle map:(NSString *)map mode:(NSString *)mode name:(NSString *)name pin:(NSString *)pin;
// Zombies: map zm_*, mode = the gametype (zclassic, zgrief...), 4 places (8 in grief), start location and mode group as the
// lobby's dvars hold them. The Multiplayer call above is this with zombies NO, 18 places.
- (void)startWithHandle:(void *)handle map:(NSString *)map mode:(NSString *)mode name:(NSString *)name pin:(NSString *)pin
                zombies:(BOOL)zombies capacity:(NSUInteger)capacity location:(NSString *)location group:(NSString *)group;
- (void)updateLocation:(NSString *)location group:(NSString *)group capacity:(NSUInteger)capacity;
- (void)updateMap:(NSString *)map mode:(NSString *)mode players:(NSUInteger)players starting:(BOOL)starting active:(BOOL)active;
/// The match ended and the party is going back to its lobby. The connection to the guests stays open.
- (void)matchEnded;
- (void)stop;
@end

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
    BO2UNCErrorRateLimited=7,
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

// ---- Quick Join and join supervision (the logic lives in UNCQuickJoin.h and UNCFlow.h, which have unit tests) ----
// Rows are the decoded directory rows (UNCDirectory.m). refusal returns the reason a row may not be joined at all (the
// existing gates and the installed-map check) or nil; a refused row is never offered.
#ifdef __cplusplus
extern "C" {
#endif
// The modes to offer: dictionaries with "key" and "name". Team Deathmatch, Free-for-All and Objective first, then any
// other plain mode present in the rows. Never Party Modes or Zombies.
NSArray<NSDictionary<NSString *,NSString *> *> *BO2UNCFindModes(NSArray<NSDictionary *> *rows);
// The rows to try, in order, for one mode key: a running match before a lobby, most players first, none that is
// private, modded, full, refused, the wrong mode or a lobby when lobbies are not enabled. The caller stops after
// BO2UNCQuickJoinAttempts() tries in all.
NSArray<NSDictionary *> *BO2UNCQuickJoinOrder(NSArray<NSDictionary *> *rows,NSString *modeKey,BOOL allowLobbies,NSString *(^refusal)(NSDictionary *row));
NSUInteger BO2UNCQuickJoinAttempts(void);
NSString *BO2UNCQuickJoinNoServers(NSString *modeName);
NSString *BO2UNCQuickJoinSearching(NSString *modeName,NSUInteger attempt);
NSString *BO2UNCQuickJoinGaveUp(NSString *modeName,NSUInteger attempts);

// The client connection state word as a phase: 0 unknown, 1 at the menu, 2 connecting or loading, 3 in the match.
typedef NS_ENUM(NSInteger,BO2UNCPhase){BO2UNCPhaseUnknown=0,BO2UNCPhaseMenu=1,BO2UNCPhaseConnecting=2,BO2UNCPhaseActive=3};
BO2UNCPhase BO2UNCClientPhase(uint32_t state);

// YES when a session that dropped to the menu may be rejoined on its own. Every argument is a fact the launcher knows;
// unknown facts make the answer NO. why names the deciding fact (no PIN or address in it) for the run log.
BOOL BO2UNCShouldRejoin(BOOL deliberate,BOOL reachedActive,int64_t activeMs,NSString *reasonText,uint32_t caller,
                        NSSet<NSNumber *> *consoleLeaveCallers,NSSet<NSNumber *> *serverDrivenCallers,
                        BOOL hostHeard,int32_t hostQuietMs,BOOL returnToLobby,BOOL *lobbyOnly,NSString **why);
#ifdef __cplusplus
}
#endif

// Whether the transport's route is open (bo2_unc_active): -1 unknown (the runtime lacks the export), 0 closed, 1 open.
// The route closing is how a session end is told, independent of what the client state values mean.
// A started join: 0 waiting, 1 joined (the client is in the match), 2 failed (reason says why).
@interface BO2UNCJoinWatch : NSObject
@property(nonatomic,readonly) BOOL active;
@property(nonatomic,readonly,copy) NSString *reason;
- (void)beginAt:(int64_t)milliseconds;
- (void)cancel;
- (NSInteger)tickPhase:(BO2UNCPhase)phase at:(int64_t)milliseconds routeOpen:(NSInteger)route;
@end
// Leaving the current server first: 0 waiting, 1 back at the menu, 2 gave up waiting.
@interface BO2UNCLeaveWatch : NSObject
- (void)beginAt:(int64_t)milliseconds;
- (NSInteger)tickPhase:(BO2UNCPhase)phase at:(int64_t)milliseconds routeOpen:(NSInteger)route;
@end
// An established match: the milliseconds it lasted once the client is back at the menu, otherwise -1.
@interface BO2UNCMatchWatch : NSObject
@property(nonatomic,readonly) BOOL watching;
- (void)beginAt:(int64_t)milliseconds;
- (void)stop;
- (int64_t)tickPhase:(BO2UNCPhase)phase at:(int64_t)milliseconds routeOpen:(NSInteger)route;
@end
// The bounded wait for the same server after a match. The list is read from the public HTTPS directory by the caller
// and described by the row (nil when not listed), whether lobby joining is enabled, and a hard refusal text (nil when
// none). Steps: 0 keep waiting, 1 make the one join attempt, 2 give up (reason says why).
@interface BO2UNCRejoinPlan : NSObject
@property(nonatomic,readonly) BOOL over;
@property(nonatomic,readonly,copy) NSString *reason;
- (instancetype)initAt:(int64_t)milliseconds lobbyOnly:(BOOL)lobbyOnly;
- (void)cancel;
- (BOOL)dueAt:(int64_t)milliseconds;
- (NSInteger)stepForRow:(NSDictionary *)rowOrNil lobbiesAllowed:(BOOL)lobbies hardRefusal:(NSString *)refusal at:(int64_t)milliseconds;
- (NSInteger)stepForFailedListAt:(int64_t)milliseconds;
@end
