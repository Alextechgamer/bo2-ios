// Graphics menu adapter shared by stock, LAN, and UNC builds.
#include "win32_shim.h"
#include <atomic>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <strings.h>

extern "C" void *pluto_original_lua_read(State*, uint32_t, void*);

#include "GfxPerfChunks.inc"

extern "C" void bo2_cmd_queue(const char*);
extern "C" uint32_t win32_shim_alloc(uint32_t,uint32_t);

namespace {
void returns(State& s, uint32_t result) { s.gpr.rax.dword = result; win32_cdecl_ret(s); }

std::atomic<int> gfxPerfValue{0};      // what the menu shows: 0 off, 1 on
std::atomic<int> gfxPerfPending{-1};   // chosen in the menu and not yet taken by the host
uint32_t gfxOptionsAlias=0,gfxOptionsChunk=0,gfxStubRecord=0;
std::mutex gfxPerfMutex;

void gfxPerfPush(){
    char command[48];
    snprintf(command,sizeof command,"set bo2_performance_mode %d",gfxPerfValue.load());
    bo2_cmd_queue(command);
}

// require("T6.BO2StockOptionsSettings"), require("T6.BO2PerfModeOn") and require("T6.BO2PerfModeOff"). The leaf is compared
// because the engine tries ui_mp/, ui_zm/ and ui/ in turn. True when the lookup was answered.
bool gfxPerfLookup(State *s){
    const char *name=(const char*)win32_guest_ptr(win32_arg(*s,0));
    const char *leaf=name?strrchr(name,'/'):nullptr;
    if(!leaf)return false;
    ++leaf;
    std::lock_guard<std::mutex> guard(gfxPerfMutex);
    if(!strcasecmp(leaf,"bo2stockoptionssettings.lua")){
        if(!gfxOptionsAlias)return false;
        returns(*s,gfxOptionsAlias);return true;
    }
    int value=-1;
    if(!strcasecmp(leaf,"bo2perfmodeon.lua"))value=1;
    else if(!strcasecmp(leaf,"bo2perfmodeoff.lua"))value=0;
    if(value<0)return false;
    if(!gfxStubRecord){
        static const char label[]="ui/t6/bo2perfstub.lua";
        const uint32_t size=uint32_t(sizeof kGfxPerfStub);
        gfxStubRecord=win32_shim_alloc(12+size+uint32_t(sizeof label),4);
        if(!gfxStubRecord)return false;
        const uint32_t data=gfxStubRecord+12,text=data+size;
        memcpy(win32_guest_ptr(data),kGfxPerfStub,size);
        memcpy(win32_guest_ptr(text),label,sizeof label);
        win32_mem_write32(gfxStubRecord,text);
        win32_mem_write32(gfxStubRecord+4,size);
        win32_mem_write32(gfxStubRecord+8,data);
    }
    gfxPerfValue=value;
    gfxPerfPending=value;
    fprintf(stderr,"[perf-menu] Graphics row chose Performance Mode %s\n",value?"on":"off");
    returns(*s,gfxStubRecord);return true;
}

// lua_read(record, ...) : the stock options file is replaced by the wrapper chunk, the stub is served as it is. True when
// answered; *result is what the hook returns.
bool gfxPerfRead(State *s,uint32_t pc,void *mem,void **result){
    const uint32_t raw=win32_arg(*s,1),sizeOut=win32_arg(*s,2);
    if(!raw || !sizeOut)return false;
    const char *name=(const char*)win32_guest_ptr(win32_mem_read32(raw));
    if(!name)return false;
    if(!strcmp(name,"ui/t6/bo2perfstub.lua")){
        win32_mem_write32(sizeOut,win32_mem_read32(raw+4));
        returns(*s,win32_mem_read32(raw+8));*result=mem;return true;
    }
    if(raw==gfxOptionsAlias || strcasecmp(name,"ui/t6/menus/optionssettings.lua"))return false;
    {
        std::lock_guard<std::mutex> guard(gfxPerfMutex);
        if(!gfxOptionsAlias){
            const uint32_t size=uint32_t(sizeof kGfxPerfOptions);
            const uint32_t block=win32_shim_alloc(12+size,4);
            if(!block)return false;
            memcpy(win32_guest_ptr(block+12),kGfxPerfOptions,size);
            gfxOptionsChunk=block+12;
            gfxOptionsAlias=block;
        }
        // The alias is a copy of the stock record: same label, size and data, a different address (so it is its own module).
        memcpy(win32_guest_ptr(gfxOptionsAlias),win32_guest_ptr(raw),12);
    }
    gfxPerfPush();
    fprintf(stderr,"[perf-menu] options menu chunk served (Performance Mode row, value %d)\n",gfxPerfValue.load());
    void *served=pluto_original_lua_read(s,pc,mem);
    if(s->gpr.rax.dword){
        s->gpr.rax.dword=gfxOptionsChunk;
        win32_mem_write32(sizeOut,uint32_t(sizeof kGfxPerfOptions));
    }
    *result=served;
    return true;
}
}

// The host (TouchOverlay.m) sets the saved default, and takes a change made in the menu (-1: none since the last call).
extern "C" void bo2_perf_mode_set(int on){
    gfxPerfValue=on?1:0;
    gfxPerfPush();
}
extern "C" int bo2_perf_mode_take(){return gfxPerfPending.exchange(-1);}

extern "C" bool bo2_perf_menu_lookup(State* state) { return gfxPerfLookup(state); }
extern "C" bool bo2_perf_menu_read(State* state, uint32_t pc, void* memory, void** result) {
    return gfxPerfRead(state, pc, memory, result);
}

#ifdef BO2_PERF_MENU_STANDALONE
extern "C" void* pluto_original_lua_lookup(State*, uint32_t, void*);
extern "C" void* bo2_pluto_lua_lookup(State* state, uint32_t pc, void* memory) {
    if (bo2_perf_menu_lookup(state)) return memory;
    return pluto_original_lua_lookup(state, pc, memory);
}
extern "C" void* bo2_pluto_lua_read(State* state, uint32_t pc, void* memory) {
    void* result;
    if (bo2_perf_menu_read(state, pc, memory, &result)) return result;
    return pluto_original_lua_read(state, pc, memory);
}
#endif
