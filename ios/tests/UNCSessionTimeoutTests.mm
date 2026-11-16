#import "UNCSession.h"
#include <netdb.h>
#include <cassert>
#include <cstdio>

// Override DNS only in this standalone test executable. No network traffic.
static dispatch_semaphore_t releaseDNS;
extern "C" int getaddrinfo(const char *,const char *,const addrinfo *,addrinfo **result) {
    dispatch_semaphore_wait(releaseDNS,DISPATCH_TIME_FOREVER);
    *result=nullptr;return EAI_FAIL;
}
int main() {
    @autoreleasepool {
        releaseDNS=dispatch_semaphore_create(0);
        BO2UNCSession *timed=[BO2UNCSession new],*cancelled=[BO2UNCSession new];
        __block unsigned completions=0;
        [timed resolveServer:@"ABC123" mode:@"mp" pin:nil relay:NO completion:^(BO2UNCRoute *route,NSError *error){
            assert(!route && [error.domain isEqual:@"BO2UNC"] && error.code==3);
            ++completions;
            // Let both blocked DNS workers finish after the timeout callback.
            dispatch_semaphore_signal(releaseDNS);dispatch_semaphore_signal(releaseDNS);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{
                assert(completions==1);puts("UNC session DNS timeout and cancellation: PASS");exit(0);
            });
        }];
        [cancelled resolveServer:@"ABC123" mode:@"mp" pin:nil relay:NO completion:^(BO2UNCRoute *,NSError *){assert(false && "Cancelled request completed");}];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[cancelled cancel];});
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,15*NSEC_PER_SEC),dispatch_get_main_queue(),^{assert(false && "DNS timeout never completed");exit(1);});
        dispatch_main();
    }
}
