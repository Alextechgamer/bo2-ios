#import "UNCSession.h"
#import <TargetConditionals.h>
#include "UNCHostLAN.h"
#include <arpa/inet.h>
#include <cassert>
#include <dlfcn.h>
#include <netdb.h>
#include <string>
#include <unistd.h>

#if !TARGET_OS_SIMULATOR && !TARGET_OS_OSX
#error Build this test for iOS Simulator.
#endif

// Verify the directory chosen by the real publisher, then route even the
// production-selector test to the fixture's ephemeral loopback socket.
static std::string fixturePort;
static bool expectProduction,attached,detached;
extern "C" int getaddrinfo(const char *host,const char *service,const addrinfo *hints,addrinfo **result) {
    assert(std::string(host)==(expectProduction?"connect.unc-bo2.fun":"127.0.0.1"));
    assert(std::string(service)==(expectProduction?"20800":"36291"));
    auto resolve=(decltype(&getaddrinfo))dlsym(RTLD_NEXT,"getaddrinfo");
    assert(resolve);
    return resolve("127.0.0.1",fixturePort.c_str(),hints,result);
}

static int gameFD=-1;
extern "C" bool bo2_unc_host_crossplay_start(int fd,const BO2UNCHostPeer *,size_t count) {
    assert(fd>=0 && count==17 && !attached);
    gameFD=dup(fd);
    assert(gameFD>=0);
    attached=true;
    return true;
}
extern "C" void bo2_unc_host_lan_stop() {close(gameFD);detached=true;}

static void runLoop() {
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
}

static std::string receive(int fd,sockaddr_in &peer) {
    auto deadline=[NSDate dateWithTimeIntervalSinceNow:3];
    while(deadline.timeIntervalSinceNow>0){
        runLoop();
        char data[1400];
        socklen_t size=sizeof(peer);
        auto n=recvfrom(fd,data,sizeof(data),MSG_DONTWAIT,(sockaddr *)&peer,&size);
        if(n>0)return {data,size_t(n)};
    }
    assert(false && "No publisher packet received");
    return {};
}

int main(int argc,char **argv) {
    @autoreleasepool {
        expectProduction=argc==2 && std::string(argv[1])=="--live-selector";
        if(expectProduction)setenv("BO2_UNC_LIVE_DIRECTORY","1",1);
        else unsetenv("BO2_UNC_LIVE_DIRECTORY");
        assert(!BO2UNCValidatedHostName(nil) && !BO2UNCValidatedHostName(@"  "));
        assert(!BO2UNCValidatedHostName(@"bad\0suffix") && !BO2UNCValidatedHostName(@"lobby☃"));
        assert(!BO2UNCValidatedHostName(@"lobby\t") && !BO2UNCValidatedHostName(@"lobby;"));
        assert([BO2UNCValidatedHostName(@" Owner's Test Lobby ") isEqual:@"Owner's Test Lobby"]);
        for(NSString *bad in @[@"000",@"０１２３",@"01 3",@"01\0x"])
            assert(BO2UNCHostValidationError(@"Room",bad));

        int directory=socket(AF_INET,SOCK_DGRAM,0);
        sockaddr_in address{},peer{};
        address.sin_family=AF_INET;address.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
        socklen_t size=sizeof(address);
        assert(directory>=0 && bind(directory,(sockaddr *)&address,size)==0);
        assert(getsockname(directory,(sockaddr *)&address,&size)==0);
        fixturePort=std::to_string(ntohs(address.sin_port));

        BO2UNCMatchPublisher *publisher=[BO2UNCMatchPublisher new];
        void *handle=dlopen(nullptr,RTLD_NOW);
        assert(handle);
        NSString *pin=expectProduction?nil:@"0649";
        [publisher startWithHandle:handle map:@"mp_la" mode:@"tdm" name:@" Owner's Test Lobby " pin:pin];
        std::string fields=receive(directory,peer);
        assert(attached && fields.find("\\hostname\\Owner's Test Lobby\\")!=fields.npos);
        assert(fields.find("\\protocol\\2091\\netfieldchk\\71093125\\")!=fields.npos);
        assert(pin ? fields.find("\\pin\\0649")!=fields.npos : fields.find("\\pin\\")==fields.npos);
        auto reply=[&](const std::string &packet){
            assert(sendto(directory,packet.data(),packet.size(),0,(sockaddr *)&peer,sizeof(peer))==ssize_t(packet.size()));
        };
        reply("T6IX1 cookie fixturecookie");
        assert(receive(directory,peer).find("T6IX1 hb fixturecookie ")==0);
        reply("T6IX1 ok TEST123 10");
        NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:3];
        while(![publisher.status hasPrefix:@"Live"] && deadline.timeIntervalSinceNow>0)runLoop();
        assert([publisher.status isEqual:@"Live · TEST123"]);
        int remote=socket(AF_INET,SOCK_DGRAM,0);
        address.sin_port=0;
        assert(bind(remote,(sockaddr *)&address,sizeof address)==0);
        assert(getsockname(remote,(sockaddr *)&address,&size)==0);
        reply("T6IX1 punch 0 "+std::to_string(ntohs(address.sin_port))+" fixturecookie");
        sockaddr_in via{},endpoint{};
        assert(receive(remote,via).substr(0,8)=="T6PUNCH\2");
        const std::string frame("\x57\x04\x40" "a\x9e\xff",6);
        for(int i=0;i<20;i++){
            assert(sendto(remote,frame.data(),6,0,(sockaddr *)&via,sizeof via)==6);
            assert(receive(gameFD,endpoint)==frame);
            assert(sendto(gameFD,frame.data(),6,0,(sockaddr *)&endpoint,sizeof endpoint)==6);
            std::string back;
            do{back=receive(remote,via);}while(back.substr(0,8)=="T6PUNCH\2");
            assert(back==frame);
        }
        close(remote);
        [publisher stop];
        assert(detached && [publisher.status isEqual:@"Offline"]);
        assert(receive(directory,peer)=="T6IX1 bye fixturecookie");
        close(directory);
        puts("iOS simulator publisher PASS");
    }
}
