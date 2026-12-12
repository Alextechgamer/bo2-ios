#pragma once
#include <mach/mach.h>
#include <os/proc.h>
#include <stdio.h>

// Log memory pressure separately from allocation failures. A bad_alloc can
// also mean that a single request was unreasonable with memory still free.
static inline void BO2ReportMemory(void) {
    task_vm_info_data_t info={0};
    mach_msg_type_number_t count=TASK_VM_INFO_COUNT;
    if(task_info(mach_task_self(),TASK_VM_INFO,(task_info_t)&info,&count)==KERN_SUCCESS &&
       count>=TASK_VM_INFO_REV1_COUNT){
        fprintf(stderr,"[memory] footprint=%llu MiB available=%zu MiB\n",
                (unsigned long long)(info.phys_footprint>>20),os_proc_available_memory()>>20);
    }
}
#ifdef __cplusplus
#include <atomic>
#include <exception>
#include <cstdlib>
#include <execinfo.h>
#include <dlfcn.h>
#include <cstring>
extern "C" void BO2InstallTerminationLog(void) {
    static std::terminate_handler prior=nullptr;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        prior=std::set_terminate([]{
            static std::atomic_flag logging=ATOMIC_FLAG_INIT;
            if(!logging.test_and_set()){
                void *frames[48];
                int count=backtrace(frames,48);
                BO2ReportMemory();
                // Relative offsets survive ASLR. No paths, network addresses or game payloads.
                for(int i=0;i<count;++i){
                    Dl_info image{};
                    if(!dladdr(frames[i],&image) || !image.dli_fname || !image.dli_fbase)continue;
                    const char *last=strrchr(image.dli_fname,'/');
                    fprintf(stderr,"[terminate] %d %s+0x%llx\n",i,last?last+1:image.dli_fname,
                            (unsigned long long)((uintptr_t)frames[i]-(uintptr_t)image.dli_fbase));
                }
                fflush(stderr);
            }
            if(prior)prior();
            std::abort();
        });
    });
}
#else
void BO2InstallTerminationLog(void);
#endif
