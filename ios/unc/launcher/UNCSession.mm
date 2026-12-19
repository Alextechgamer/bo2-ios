#import "UNCSession.h"
#import <TargetConditionals.h>
#if !TARGET_OS_OSX
#import "RunMemory.h"
#endif
#import <Security/Security.h>
// NSLog does not reach the saved run log on a phone, so these milestones are written to it as well.
#define UNCLog(...) do{NSLog(__VA_ARGS__);fprintf(stderr,"%s\n",[NSString stringWithFormat:__VA_ARGS__].UTF8String);}while(0)
#include "UNCProtocol.h"
#include "UNCPunch.h"
#include "UNCQuickJoin.h"
#include "UNCFlow.h"
#include <arpa/inet.h>
#include <netdb.h>
#include <poll.h>
#include <unistd.h>
#include <chrono>
#include <set>
#include <algorithm>
#include <dlfcn.h>
#include "../common/UNCJoin.h"
#include "UNCMatchHost.h"
#include "UNCNetInfo.h"
#include <ifaddrs.h>
#include <net/if.h>

NSString *BO2UNCValidatedHostName(NSString *name) {
    NSString *trimmed=[name stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" "]];
    if(!trimmed.length || trimmed.length>31)return nil;
    const char *bytes=trimmed.UTF8String;
    if(!bytes || !bo2unc::hostNameValid(std::string(bytes,[trimmed lengthOfBytesUsingEncoding:NSUTF8StringEncoding])))return nil;
    return trimmed;
}

NSString *BO2UNCHostValidationError(NSString *name,NSString *pin) {
    if(!BO2UNCValidatedHostName(name))
        return @"Use 1–31 printable ASCII characters. Leave out backslashes, double quotes and semicolons.";
    if(pin.length && (pin.length!=4 || !bo2unc::pinValid(pin.UTF8String?:"")))
        return @"Enter four digits from 0 to 9, or leave the PIN empty.";
    return nil;
}

@interface BO2UNCMatchPublisher ()
@property(atomic,copy,readwrite) NSString *status;
@end

@implementation BO2UNCMatchPublisher {
    bo2unc::MatchHost _host;
    NSString *_joinNotice;
    dispatch_queue_t _worker;
    dispatch_source_t _timer;
    dispatch_source_t _readers[18];
    BOOL _workerClosed;
    void (*_detach)(void);
    BOOL _stopped;
}
- (void)startWithHandle:(void *)handle map:(NSString *)map mode:(NSString *)mode name:(NSString *)name pin:(NSString *)pin {
    [self startWithHandle:handle map:map mode:mode name:name pin:pin zombies:NO capacity:18 location:nil group:nil];
}
- (void)startWithHandle:(void *)handle map:(NSString *)map mode:(NSString *)mode name:(NSString *)name pin:(NSString *)pin
                zombies:(BOOL)zombies capacity:(NSUInteger)capacity location:(NSString *)location group:(NSString *)group {
    if(_stopped || _worker)return;
    NSString *validation=BO2UNCHostValidationError(name,pin);
    if(validation){self.status=validation;return;}
    NSString *displayName=[BO2UNCValidatedHostName(name) copy], *lobbyPIN=[pin copy];
    NSString *identity=BO2UNCInstallID();
    auto attach=(bool(*)(int,const BO2UNCHostPeer *,size_t))dlsym(handle,"bo2_unc_host_crossplay_start");
    auto detach=(void(*)(void))dlsym(handle,"bo2_unc_host_lan_stop");
    if(!identity){self.status=@"UNC player ID unavailable. Reopen the game.";fprintf(stderr,"[unc-host] identity unavailable\n");return;}
    if(!attach || !detach){self.status=@"Update the app to host crossplay.";fprintf(stderr,"[unc-host] crossplay transport unavailable\n");return;}
    self.status=@"Finding UNC directory…";
    _worker=dispatch_queue_create("org.bo2.unc.publish",DISPATCH_QUEUE_SERIAL);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        addrinfo hints{},*resolved=nullptr;
        hints.ai_family=AF_INET;hints.ai_socktype=SOCK_DGRAM;
        sockaddr_in index{};
        const char *host="connect.unc-bo2.fun", *port="20800";
#if TARGET_OS_SIMULATOR
        const char *live=getenv("BO2_UNC_LIVE_DIRECTORY");
        if(!live || strcmp(live,"1")){host="127.0.0.1";port="36291";}
#endif
        if(!getaddrinfo(host,port,&hints,&resolved) && resolved){
            index=*(sockaddr_in *)resolved->ai_addr;
            freeaddrinfo(resolved);
        }
        dispatch_async(dispatch_get_main_queue(),^{
            if(self->_stopped)return;
            if(!index.sin_port){self.status=@"Directory offline. Check your connection and recreate the lobby.";fprintf(stderr,"[unc-host] directory lookup failed\n");return;}
            bo2unc::HostLobby lobby{displayName.UTF8String,map.UTF8String?:"",mode.UTF8String?:"",zombies?"zm":"mp",
                zombies?(location.UTF8String?:""):"",identity.UTF8String,lobbyPIN.UTF8String?:"",zombies?(group.UTF8String?:""):""};
            lobby.players=1;lobby.capacity=(unsigned)capacity;lobby.protocol=bo2unc::kPartyNetcode;lobby.checksum=bo2unc::kHostNetFields;
            lobby.phase=bo2unc::HostPhase::Waiting;
            if(!self->_host.open(index,lobby,attach)){
                self.status=@"Could not open host. Leave and create the lobby again.";
                fprintf(stderr,"[unc-host] transport setup failed\n");return;
            }
            self->_detach=detach;
            self.status=@"Registering match…";
            fprintf(stderr,"[unc-host] registering protocol=%u netfields=%u\n",lobby.protocol,lobby.checksum);
            self->_timer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,self->_worker);
            __weak BO2UNCMatchPublisher *weak=self;
            const auto firstReplyDeadline=std::chrono::steady_clock::now()+std::chrono::seconds(10);
            __block bool awaitingFirstReply=true;
            void (^pump)(int)=^(int ready){
                BO2UNCMatchPublisher *owner=weak;
                if(!owner || owner->_workerClosed)return;
                using namespace std::chrono;
                auto now=duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count();
                auto &host=owner->_host;
                auto before=host.id();
                bool rejected=host.rejected();
                host.step(now,ready);
                if(const char *event=host.takeNotice()){
                    @synchronized(owner){owner->_joinNotice=[NSString stringWithUTF8String:event];}
                }
                if(before!=host.id() || rejected!=host.rejected()){
                    awaitingFirstReply=false;
                    owner.status=host.rejected()?@"UNC declined the listing. Try creating it again.":host.id().empty()?@"Reconnecting…":
                        [NSString stringWithFormat:@"Live · %s",host.id().c_str()];
                    fprintf(stderr,"[unc-host] %s\n",host.rejected()?"listing declined":host.id().empty()?"reconnecting":"listing confirmed");
                }else if(awaitingFirstReply && steady_clock::now()>=firstReplyDeadline){
                    awaitingFirstReply=false;
                    owner.status=@"No directory reply. Check your connection. Retrying…";
                    fprintf(stderr,"[unc-host] registration pending after 10 seconds\n");
                }
                if(host.closed()){
                    owner->_workerClosed=YES;
                    for(dispatch_source_t reader:owner->_readers)if(reader)dispatch_source_cancel(reader);
                    dispatch_source_cancel(owner->_timer);
                }
            };
            // Readiness wakes the serial worker immediately, including for the
            // first packet after an idle period. Keep a bounded timer fallback.
            BOOL complete=YES;
            for(int i=0;i<18;++i){
                int fd=self->_host.copySocket(i);
                if(fd<0){complete=NO;break;}
                dispatch_source_t reader=dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,fd,0,self->_worker);
                if(!reader){close(fd);complete=NO;break;}
                self->_readers[i]=reader;
                dispatch_source_set_event_handler(reader,^{pump(i);});
                dispatch_source_set_cancel_handler(reader,^{close(fd);});
            }
            for(dispatch_source_t reader:self->_readers)if(reader){
                if(!complete)dispatch_source_cancel(reader);
                dispatch_resume(reader);
            }
            dispatch_source_set_event_handler(self->_timer,^{pump(complete?-2:-1);});
            dispatch_source_set_timer(self->_timer,DISPATCH_TIME_NOW,(complete?100:5)*NSEC_PER_MSEC,NSEC_PER_MSEC);
            fprintf(stderr,"[unc-host] socket events=%d\n",complete);
            dispatch_resume(self->_timer);
        });
    });
}
- (void)updateMap:(NSString *)map mode:(NSString *)mode players:(NSUInteger)players starting:(BOOL)starting active:(BOOL)active {
    if(!_timer || _stopped)return;
    dispatch_async(_worker,^{
        self->_host.roster(map.UTF8String,mode.UTF8String,(unsigned)players,
            active?bo2unc::HostPhase::Playing:starting?bo2unc::HostPhase::Starting:bo2unc::HostPhase::Waiting);
    });
}
- (void)updateLocation:(NSString *)location group:(NSString *)group capacity:(NSUInteger)capacity {
    if(!_timer || _stopped)return;
    dispatch_async(_worker,^{
        self->_host.zombies(location.UTF8String?:"",group.UTF8String?:"",(unsigned)capacity);
    });
}
- (void)matchEnded {
    if(!_timer || _stopped)return;
    dispatch_async(_worker,^{self->_host.returning();});
}
- (NSString *)takeJoinNotice {
    @synchronized(self){NSString *event=_joinNotice;_joinNotice=nil;return event;}
}
- (void)stop {
    if(_stopped)return;
    _stopped=YES;
    if(_timer){
        dispatch_source_cancel(_timer);
        dispatch_sync(_worker,^{
            self->_workerClosed=YES;
            for(dispatch_source_t reader:self->_readers)if(reader)dispatch_source_cancel(reader);
            self->_host.stop();
        });
        _timer=nil;
    }
    if(_detach){_detach();_detach=nullptr;}
    self.status=@"Offline";
}
@end

// The player id of this install: 16 lowercase hex digits from the system's secure generator, kept in the app's own
// defaults (its sandbox), not derived from any device or account identifier, and never logged. A stored value that is
// not exactly that (the 32-digit id older builds made, or anything a launch argument put there) is replaced by a new one.
// There is no weaker fallback: if the generator fails there is no id, and the request is not made.
NSString *BO2UNCInstallID(void) {
    static NSString *const key=@"BO2UNCInstallID";
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    NSString *stored=[defaults objectForKey:key];
    if([stored isKindOfClass:NSString.class] && bo2unc::installIdValid(stored.UTF8String?:""))return stored;
    unsigned char bytes[8];
    if(SecRandomCopyBytes(kSecRandomDefault,sizeof bytes,bytes)!=errSecSuccess)return nil;
    NSString *fresh=[NSString stringWithUTF8String:bo2unc::installIdFromBytes(bytes).c_str()];
    [defaults setObject:fresh forKey:key];
    [defaults removeObjectForKey:@"BO2UNCIdentity"];   // the previous, longer id is not carried over
    return fresh;
}
// What the phone logs about the way out, to tell Wi-Fi from cellular or a VPN when a punch fails: the interface the
// system picks toward the directory and the kind of address it holds. A connected UDP socket sends nothing. No address,
// no port and no id go to the log.
static NSString *UNCNetworkSummary(const sockaddr_in &toward) {
    int probe=::socket(AF_INET,SOCK_DGRAM,0);
    if(probe<0)return @"unknown";
    sockaddr_in local{};socklen_t length=sizeof(local);
    const bool known=!::connect(probe,reinterpret_cast<const sockaddr *>(&toward),sizeof(toward)) &&
                     !getsockname(probe,reinterpret_cast<sockaddr *>(&local),&length);
    close(probe);
    if(!known)return @"no route";
    char name[IFNAMSIZ]="";
    ifaddrs *list=nullptr;
    if(!getifaddrs(&list)) {
        for(ifaddrs *item=list;item;item=item->ifa_next)
            if(item->ifa_addr && item->ifa_addr->sa_family==AF_INET &&
               reinterpret_cast<sockaddr_in *>(item->ifa_addr)->sin_addr.s_addr==local.sin_addr.s_addr){snprintf(name,sizeof name,"%s",item->ifa_name);break;}
        freeifaddrs(list);
    }
    return [NSString stringWithFormat:@"%s (%s), address %s",bo2unc::interfaceKind(name),name[0]?name:"-",
            bo2unc::addressClassName(bo2unc::addressClass(ntohl(local.sin_addr.s_addr)))];
}
@interface BO2UNCRoute ()
@property(nonatomic,readwrite) int socketFD;
@property(nonatomic,readwrite,copy) NSString *host;
@property(nonatomic,readwrite) uint16_t port;
@property(nonatomic,readwrite) BOOL relay;
@property(nonatomic,readwrite) BOOL punchAcknowledged;
@property(nonatomic,readwrite) BOOL lobby;
@property(nonatomic,readwrite,copy) NSDictionary<NSString *,NSString *> *serverInfo;
@end
@implementation BO2UNCRoute
- (instancetype)init {if((self=[super init]))_socketFD=-1;return self;}
- (void)dealloc {if(_socketFD>=0)close(_socketFD);}
@end
@interface BO2UNCSession ()
@property(atomic) BOOL cancelled;
@property(nonatomic) BOOL started;
@property(nonatomic) BOOL finished;
@end
@implementation BO2UNCSession
- (void)cancel {self.cancelled=YES;}
- (void)resolveServer:(NSString *)serverID mode:(NSString *)mode pin:(NSString *)pin
               relay:(BOOL)relay completion:(void (^)(BO2UNCRoute *,NSError *))completion {
    [self resolveServer:serverID mode:mode pin:pin relay:relay reuseSocket:-1 completion:completion];
}
- (void)resolveServer:(NSString *)serverID mode:(NSString *)mode pin:(NSString *)pin
               relay:(BOOL)relay reuseSocket:(int)reused completion:(void (^)(BO2UNCRoute *,NSError *))completion {
    NSAssert(NSThread.isMainThread,@"Main thread required");
    NSAssert(!self.started,@"Each UNC request is single use");self.started=YES;
    // A descriptor handed in is owned from here on: the request below closes it, on every path.
    __block int inherited=reused;
    const BOOL onRouteSocket=reused>=0;
    auto requestDeadline=std::chrono::steady_clock::now()+std::chrono::seconds(10);
    // Bound the user-visible request even when the system DNS resolver stalls.
    // getaddrinfo itself is not interruptible; its worker drops late results.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        if(self.finished || self.cancelled)return;
        self.finished=YES;self.cancelled=YES;
        completion(nil,[NSError errorWithDomain:@"BO2UNC" code:3 userInfo:@{NSLocalizedDescriptionKey:@"UNC connection timed out. Refresh and retry."}]);
    });
    NSString *identity=BO2UNCInstallID();
    if(!identity){self.finished=YES;completion(nil,[NSError errorWithDomain:@"BO2UNC" code:2 userInfo:@{NSLocalizedDescriptionKey:@"Could not create this install's UNC player id."}]);return;}
    std::string idValue=serverID.UTF8String?:"",modeValue=mode.UTF8String?:"",pinValue=pin.UTF8String?:"",uid=identity.UTF8String;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        @autoreleasepool {
        BO2UNCRoute *result=nil;NSString *failure=@"UNC did not return a route. Try refreshing the server list.";
        NSInteger failureCode=2;
        struct Socket {int fd=-1;~Socket(){if(fd>=0)close(fd);}} socket;
        socket.fd=inherited;inherited=-1;
        BOOL acknowledged=NO;
        auto run=[&] {
            if(!bo2unc::listRequest("-",modeValue,uid) || !bo2unc::joinRequest("-",idValue,relay,uid,pinValue)) {failure=@"Invalid UNC server selection.";return;}
            addrinfo hints{};hints.ai_family=AF_INET;hints.ai_socktype=SOCK_DGRAM;addrinfo *resolved=nullptr;
            int dns=getaddrinfo("connect.unc-bo2.fun","20800",&hints,&resolved);
            if(dns || !resolved){failure=@"Could not resolve the UNC directory.";return;}
            sockaddr_in indexer=*reinterpret_cast<sockaddr_in *>(resolved->ai_addr);freeaddrinfo(resolved);
            if(self.cancelled)return;
            if(!onRouteSocket) {
                socket.fd=::socket(AF_INET,SOCK_DGRAM,0);if(socket.fd<0){failure=@"Could not open the UNC connection.";return;}
                sockaddr_in local{};local.sin_family=AF_INET;local.sin_len=sizeof(local);
                if(bind(socket.fd,(sockaddr*)&local,sizeof(local))){failure=@"Could not bind the UNC connection.";return;}
            }
            char indexerText[INET_ADDRSTRLEN];inet_ntop(AF_INET,&indexer.sin_addr,indexerText,sizeof(indexerText));
            if(!onRouteSocket)UNCLog(@"[unc-session] network: %@",UNCNetworkSummary(indexer));
            using Clock=std::chrono::steady_clock;
            auto deadline=requestDeadline,next=Clock::now();
            std::string cookie="-";std::optional<bo2unc::Server> selected;std::set<unsigned> pages;unsigned total=0,sends=0,challenges=0;
            bool playlistVerified=false;std::optional<bo2unc::Playlist> verifiedPlaylist;
            // The PIN goes out only with the join request, as the reference client sends it: whenever one was given.
            std::string joinPin;
            std::string nonce=[[[NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""] substringToIndex:23] UTF8String];
            while(!self.cancelled && Clock::now()<deadline) {
                const bool pinJoin=!joinPin.empty() && playlistVerified;
                if(Clock::now()>=next && sends<(pinJoin?2u:8u)) {
                    auto request=!selected?bo2unc::listRequest(cookie,modeValue,uid):
                        !playlistVerified?bo2unc::playlistRequest(cookie,nonce):bo2unc::joinRequest(cookie,idValue,relay,uid,joinPin);
                    if(!request)return;
                    if(sendto(socket.fd,request->data(),request->size(),0,(sockaddr*)&indexer,sizeof(indexer))!=ssize_t(request->size())){failure=@"Could not send the UNC request.";return;}
                    // Every PIN sent counts as an attempt at the indexer. A join with a PIN is sent once and re-sent at most
                    // once, 3 s later, for a lost packet (the reference client sends up to 4 times, 1 s apart).
                    ++sends;next=Clock::now()+std::chrono::milliseconds(pinJoin?3000:900);
                }
                pollfd pending{socket.fd,POLLIN,0};if(poll(&pending,1,100)<=0)continue;
                char bytes[1401];sockaddr_in sender{};socklen_t length=sizeof(sender);
                ssize_t n=recvfrom(socket.fd,bytes,sizeof(bytes),0,(sockaddr*)&sender,&length);
                if(n<=0 || sender.sin_family!=AF_INET || sender.sin_addr.s_addr!=indexer.sin_addr.s_addr || sender.sin_port!=indexer.sin_port)continue;
                // A refusal is parsed from the raw bytes: its text can be longer than decode() accepts.
                if(auto refused=bo2unc::refusal(std::string(bytes,size_t(n)))) {
                    failure=[NSString stringWithUTF8String:bo2unc::refusalMessage(*refused,joinPin).c_str()];
                    failureCode=refused->pin==bo2unc::PinRefusal::Required?NSInteger(BO2UNCErrorPINRequired):
                        refused->pin==bo2unc::PinRefusal::Wrong?NSInteger(BO2UNCErrorPINWrong):
                        refused->pin==bo2unc::PinRefusal::Locked?NSInteger(BO2UNCErrorPINLocked):
                        refused->code=="rate"?NSInteger(BO2UNCErrorRateLimited):NSInteger(2);
                    // Only the code goes to the log, never a PIN. Nothing is resent after a refusal.
                    static const std::set<std::string> known{"locked","badpin","pinlock","noserver","rate","norelay"};
                    UNCLog(@"[unc-session] indexer refused the request: %s",known.count(refused->code)?refused->code.c_str():"other");
                    return;
                }
                auto packet=bo2unc::decode(std::string(bytes,size_t(n)));if(!packet)continue;
                const auto &fields=packet->fields;
                if(fields[0]=="cookie" && fields.size()==2 && ++challenges<=3 && bo2unc::listRequest(fields[1],modeValue,uid)) {
                    cookie=fields[1];next=Clock::now();UNCLog(@"[unc-session] directory cookie received");continue;
                }
                if(!selected) {
                    auto page=bo2unc::page(*packet);if(!page)continue;
                    if(total && total!=page->total){failure=@"UNC directory changed during the request. Refresh and retry.";return;}
                    total=page->total;pages.insert(page->number);
                    for(const auto &server:page->servers)if(server.id==idValue)selected=server;
                    if(selected) {
                        auto &info=selected->info;
                        if(info["mode"]!=modeValue || info["protocol"]!="2091" ||
                           (info["state"]!="match" && info["state"]!="lobby") ||
                           !info["mod"].empty() || info["modded"]=="1") {
                            failure=@"This UNC server needs mod or protocol support that is not available yet.";return;
                        }
                        // Content this app lacks (Project Kennel) is refused before any route is requested.
                        if(auto kennel=bo2unc::kennelListingRefusal(info)){failure=[NSString stringWithUTF8String:kennel->c_str()];return;}
                        // A private server: the join needs its PIN. Every refusal above ran first, so a server that
                        // cannot be joined anyway never asks for one.
                        const bool locked=info["lock"]=="1";
                        if(locked && pinValue.empty()) {
                            bo2unc::Refusal need{"locked","",bo2unc::PinRefusal::Required};
                            failure=[NSString stringWithUTF8String:bo2unc::refusalMessage(need).c_str()];failureCode=BO2UNCErrorPINRequired;
                            UNCLog(@"[unc-session] the server is private and no PIN was given");return;
                        }
                        joinPin=pinValue;
                        // Listing retries must not consume the subsequent join budget.
                        sends=0;next=Clock::now();UNCLog(@"[unc-session] selected server metadata received");
                        playlistVerified=info["mm"].empty();
                    } else if(pages.size()==total){failure=@"The selected UNC server is no longer listed.";return;}
                    continue;
                }
                if(!playlistVerified) {
                    auto &info=selected->info;
                    auto profile=bo2unc::playlist(*packet,nonce,info["mmrev"]);
                    if(!profile || profile->id!=info["mm"])continue;
                    // A playlist that lists k9 is refused whole: a client cannot decline one mode of it.
                    if(auto kennel=bo2unc::kennelRefusal(info,&*profile)){failure=[NSString stringWithUTF8String:kennel->c_str()];return;}
                    // A lobby's map and game type are whatever its host last picked; only a running match must match its playlist.
                    if(info["state"]=="match")
                        if(auto membership=bo2unc::playlistMembershipRefusal(info,*profile)){failure=[NSString stringWithUTF8String:membership->c_str()];return;}
                    verifiedPlaylist=*profile;playlistVerified=true;sends=0;next=Clock::now();
                    UNCLog(@"[unc-session] match playlist revision verified");continue;
                }
                auto route=bo2unc::route(*packet,idValue,indexerText);if(!route)continue;
                // The relay fallback only takes a relay answer to its own request: a direct joinok (a late copy of the
                // first request's answer, which shares this socket) changes nothing.
                if(relay && onRouteSocket && !route->relay)continue;
                if(route->info["mods"]=="1") {
                    failure=@"This UNC route needs mod support that is not available yet.";return;
                }
                if(route->info["mm"]!=selected->info["mm"] || route->info["mmrev"]!=selected->info["mmrev"]) {
                    failure=@"The UNC server's playlist changed during the request. Refresh and retry.";return;
                }
                // The row's state chose the playlist check above and the joinok's flag chooses the join path: they must agree.
                if(auto stale=bo2unc::routeRefusal(selected->info["state"],*route)){failure=[NSString stringWithUTF8String:stale->c_str()];return;}
                // A match join never runs without its playlist membership check, whatever the row said.
                if(!route->lobby && verifiedPlaylist)
                    if(auto membership=bo2unc::playlistMembershipRefusal(selected->info,*verifiedPlaylist)){failure=[NSString stringWithUTF8String:membership->c_str()];return;}
                // The joinok carries the authoritative playlist; the game type only comes with the row.
                bo2unc::Info decided=selected->info;
                for(const auto &item:route->info)if(!item.second.empty())decided[item.first]=item.second;
                if(auto kennel=bo2unc::kennelRefusal(decided,verifiedPlaylist?&*verifiedPlaylist:nullptr)){
                    failure=[NSString stringWithUTF8String:kennel->c_str()];return;
                }
                // The indexer's own address (joinok address 0) or an explicit relay endpoint; never one a relay cannot be at.
                if(route->relay && !bo2unc::relayAnswer(*route)){failure=@"The UNC relay answer was not usable. Try again later.";return;}
                {
                    // What the directory said about this join and the row it came from, so a phone log shows which
                    // path (lobby or match, direct or relay) and which host fields the join was decided on.
                    auto field=[&](const char *key){auto it=selected->info.find(key);return it==selected->info.end()||it->second.empty()?std::string("-"):it->second.substr(0,16);};
                    UNCLog(@"[unc-session] joinok: %s, %s, port %u; row: state=%s phase=%s players=%s/%s mode=%s plat=%s nat=%s lock=%s",
                           route->lobby?"lobby":"match",route->relay?"relay":"direct",unsigned(route->port),field("state").c_str(),
                           field("phase").c_str(),field("players").c_str(),field("max").c_str(),field("mode").c_str(),
                           field("plat").c_str(),field("nat").c_str(),field("lock").c_str());
                }
                if(!route->relay) {
                    sockaddr_in peer{};peer.sin_family=AF_INET;peer.sin_port=htons(route->port);
                    if(inet_pton(AF_INET,route->ip.c_str(),&peer.sin_addr)!=1)return;
                    std::optional<double> directRTT;
                    bo2unc::PunchStats punchStats;
                    acknowledged=bo2unc::punch(socket.fd,peer,deadline,[&]{return bool(self.cancelled);},directRTT,&punchStats);
                    // Counts only. "same address other port" is what a symmetric NAT on the host's side looks like; nothing
                    // at all from the host means its punch never came or never got through.
                    UNCLog(@"[unc-session] punch: sent %u, from host %u (its punch %u, other %u), same address other port %u%@, other address %u, first reply %d ms, ack %d ms, window %d ms",
                           punchStats.sent,punchStats.fromPeer,punchStats.peerPunches,punchStats.peerOther,punchStats.sameAddressOtherPort,
                           punchStats.portDelta?[NSString stringWithFormat:@" (first one %+d from the listed port)",punchStats.portDelta]:@"",
                           punchStats.otherAddress,punchStats.firstPeerMs,punchStats.ackMs,punchStats.windowMs);
                    if(directRTT)UNCLog(@"[unc-session] NAT punch acknowledged, direct host RTT %.2f ms",*directRTT);
                    else UNCLog(@"[unc-session] NAT punch %@",acknowledged?@"acknowledged after retry (RTT unavailable)":@"sent without acknowledgement");
                    if(self.cancelled || Clock::now()>=deadline)return;
                }
                NSMutableDictionary *metadata=[NSMutableDictionary new];
                for(const auto &item:selected->info) {
                    NSString *key=[[NSString alloc] initWithBytes:item.first.data() length:item.first.size() encoding:NSUTF8StringEncoding];
                    NSString *value=[[NSString alloc] initWithBytes:item.second.data() length:item.second.size() encoding:NSUTF8StringEncoding];
                    if(key && value)metadata[key]=value;
                }
                result=[BO2UNCRoute new];result.host=[NSString stringWithUTF8String:route->ip.c_str()];result.port=route->port;result.relay=route->relay;result.lobby=route->lobby;
                result.punchAcknowledged=acknowledged;
                // On the route's own socket the transport keeps its descriptor: this one is closed with the request.
                result.serverInfo=metadata;if(!onRouteSocket){result.socketFD=socket.fd;socket.fd=-1;}
                UNCLog(@"[unc-session] %@ route ready",result.relay?@"relay":@"direct");return;
            }
        };
        run();
        NSError *error=result?nil:[NSError errorWithDomain:@"BO2UNC" code:failureCode userInfo:@{NSLocalizedDescriptionKey:failure}];
        dispatch_async(dispatch_get_main_queue(),^{if(!self.cancelled && !self.finished){self.finished=YES;completion(result,error);}});
        }
    });
}
@end

// ---- Quick Join and join supervision ----
static bo2unc::QuickRow QuickRowFrom(NSDictionary *row,bool refused) {
    bo2unc::QuickRow r;
    auto text=[&](NSString *key){id v=row[key];return [v isKindOfClass:NSString.class]?std::string([(NSString *)v UTF8String]?:""):std::string();};
    r.id=text(@"id");r.hostname=text(@"hostname");r.mode=text(@"mode");r.mapname=text(@"mapname");
    r.gametype=text(@"gametype");r.state=text(@"state");r.mm=text(@"mm");
    r.players=int([row[@"players"] integerValue]);r.max=int([row[@"max"] integerValue]);
    r.locked=[row[@"locked"] boolValue];r.modded=[row[@"modded"] boolValue];r.refused=refused;
    return r;
}
static std::vector<bo2unc::QuickRow> QuickRows(NSArray<NSDictionary *> *rows,NSString *(^refusal)(NSDictionary *)) {
    std::vector<bo2unc::QuickRow> result;
    for(NSDictionary *row in rows)result.push_back(QuickRowFrom(row,refusal && refusal(row)!=nil));
    return result;
}
NSArray<NSDictionary<NSString *,NSString *> *> *BO2UNCFindModes(NSArray<NSDictionary *> *rows) {
    NSMutableArray *result=[NSMutableArray new];
    for(const auto &mode:bo2unc::findModes(QuickRows(rows,nil)))
        [result addObject:@{@"key":[NSString stringWithUTF8String:mode.key.c_str()],@"name":[NSString stringWithUTF8String:mode.name.c_str()]}];
    return result;
}
NSArray<NSDictionary *> *BO2UNCQuickJoinOrder(NSArray<NSDictionary *> *rows,NSString *modeKey,BOOL allowLobbies,NSString *(^refusal)(NSDictionary *row)) {
    const auto quick=QuickRows(rows,refusal);
    const std::string key=modeKey.UTF8String?:"";
    auto modes=bo2unc::findModes(quick);
    modes.push_back({"popular","Multiplayer",{}});
    for(const auto &mode:modes) {
        if(mode.key!=key)continue;
        NSMutableArray *ordered=[NSMutableArray new];
        for(const auto &chosen:bo2unc::quickJoinCandidates(quick,mode,allowLobbies))
            for(NSDictionary *row in rows)
                if([row[@"id"] isEqual:[NSString stringWithUTF8String:chosen.id.c_str()]]){[ordered addObject:row];break;}
        return ordered;
    }
    return @[];
}
NSUInteger BO2UNCQuickJoinAttempts(void){return bo2unc::kQuickJoinAttempts;}
static bo2unc::FindMode NamedMode(NSString *name){return bo2unc::FindMode{"",name.UTF8String?:"",{}};}
NSString *BO2UNCQuickJoinNoServers(NSString *modeName){return [NSString stringWithUTF8String:bo2unc::noServersMessage(NamedMode(modeName)).c_str()];}
NSString *BO2UNCQuickJoinSearching(NSString *modeName,NSUInteger attempt){
    return [NSString stringWithUTF8String:bo2unc::searchingMessage(NamedMode(modeName),attempt,bo2unc::kQuickJoinAttempts).c_str()];
}
NSString *BO2UNCQuickJoinGaveUp(NSString *modeName,NSUInteger attempts){return [NSString stringWithUTF8String:bo2unc::gaveUpMessage(NamedMode(modeName),attempts).c_str()];}

BO2UNCPhase BO2UNCClientPhase(uint32_t state) {
    switch(bo2unc::clientPhase(state)) {
    case bo2unc::ClientPhase::Menu:return BO2UNCPhaseMenu;
    case bo2unc::ClientPhase::Connecting:return BO2UNCPhaseConnecting;
    case bo2unc::ClientPhase::Active:return BO2UNCPhaseActive;
    default:return BO2UNCPhaseUnknown;
    }
}
static bo2unc::RouteState CppRoute(NSInteger r){return r<0?bo2unc::RouteState::Unknown:r?bo2unc::RouteState::Open:bo2unc::RouteState::Closed;}
static bo2unc::ClientPhase CppPhase(BO2UNCPhase p) {
    return p==BO2UNCPhaseMenu?bo2unc::ClientPhase::Menu:p==BO2UNCPhaseConnecting?bo2unc::ClientPhase::Connecting:
           p==BO2UNCPhaseActive?bo2unc::ClientPhase::Active:bo2unc::ClientPhase::Unknown;
}
BOOL BO2UNCShouldRejoin(BOOL deliberate,BOOL reachedActive,int64_t activeMs,NSString *reasonText,uint32_t caller,
                        NSSet<NSNumber *> *consoleLeaveCallers,NSSet<NSNumber *> *serverDrivenCallers,
                        BOOL hostHeard,int32_t hostQuietMs,BOOL returnToLobby,BOOL *lobbyOnly,NSString **why) {
    bo2unc::CallerTable table;
    for(NSNumber *n in consoleLeaveCallers)table.consoleLeave.insert(n.unsignedIntValue);
    for(NSNumber *n in serverDrivenCallers)table.serverDriven.insert(n.unsignedIntValue);
    bo2unc::DropFacts facts;
    facts.deliberate=deliberate;facts.reachedActive=reachedActive;facts.activeMs=activeMs;facts.returnToLobby=returnToLobby;
    facts.reason=bo2unc::classifyReasonText(reasonText.UTF8String?:"");
    facts.origin=bo2unc::classifyCaller(table,caller);
    facts.hostHeard=hostHeard;facts.hostQuietMs=hostQuietMs;
    const bo2unc::Verdict verdict=bo2unc::rejoinVerdict(facts);
    static const char *names[]={"server ended session","deliberate leave","never joined","match too short","kicked","host lost","player left","unsure","waiting for same lobby"};
    if(lobbyOnly)*lobbyOnly=verdict==bo2unc::Verdict::WaitForLobby;
    if(why)*why=[NSString stringWithUTF8String:names[int(verdict)]];
    return bo2unc::mayRejoin(verdict);
}

@implementation BO2UNCJoinWatch {bo2unc::JoinWatch _watch;}
- (BOOL)active{return _watch.active();}
- (NSString *)reason{return [NSString stringWithUTF8String:_watch.reason().c_str()];}
- (void)beginAt:(int64_t)ms{_watch.begin(ms);}
- (void)cancel{_watch.cancel();}
- (NSInteger)tickPhase:(BO2UNCPhase)phase at:(int64_t)ms routeOpen:(NSInteger)route{return NSInteger(_watch.tick(CppPhase(phase),ms,CppRoute(route)));}
@end
@implementation BO2UNCLeaveWatch {bo2unc::LeaveWatch _watch;}
- (void)beginAt:(int64_t)ms{_watch.begin(ms);}
- (NSInteger)tickPhase:(BO2UNCPhase)phase at:(int64_t)ms routeOpen:(NSInteger)route{return NSInteger(_watch.tick(CppPhase(phase),ms,CppRoute(route)));}
@end
@implementation BO2UNCMatchWatch {bo2unc::MatchWatch _watch;}
- (BOOL)watching{return _watch.watching();}
- (void)beginAt:(int64_t)ms{_watch.begin(ms);}
- (void)stop{_watch.stop();}
- (int64_t)tickPhase:(BO2UNCPhase)phase at:(int64_t)ms routeOpen:(NSInteger)route{auto d=_watch.tick(CppPhase(phase),ms,CppRoute(route));return d?*d:-1;}
@end
@implementation BO2UNCRejoinPlan {bo2unc::RejoinPlan _plan;}
- (instancetype)initAt:(int64_t)ms lobbyOnly:(BOOL)lobbyOnly{if((self=[super init]))_plan=bo2unc::RejoinPlan(ms,lobbyOnly);return self;}
- (BOOL)over{return _plan.over();}
- (NSString *)reason{return [NSString stringWithUTF8String:_plan.reason().c_str()];}
- (void)cancel{_plan.cancel();}
- (BOOL)dueAt:(int64_t)ms{return _plan.due(ms);}
- (NSInteger)stepForRow:(NSDictionary *)row lobbiesAllowed:(BOOL)lobbies hardRefusal:(NSString *)refusal at:(int64_t)ms {
    bo2unc::ListSight sight;
    sight.listed=row!=nil;sight.lobbiesAllowed=lobbies;
    if(row) {
        sight.state=std::string([row[@"state"] UTF8String]?:"");
        sight.full=[row[@"players"] integerValue]>=[row[@"max"] integerValue];
        sight.hardRefusal=std::string(refusal.UTF8String?:"");
    }
    return NSInteger(_plan.onList(sight,ms));
}
- (NSInteger)stepForFailedListAt:(int64_t)ms{return NSInteger(_plan.onListFailed(ms));}
@end
