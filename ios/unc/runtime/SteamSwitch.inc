// Connecting to Steam in a running game. Included at the end of PlutoniumLAN.cpp (Multiplayer and Zombies).
// The launcher prepares the Steam session and asks for the switch here. The game thread then signs out of the built-in
// network with the retail logout, which also drops the loaded stats, so nothing from offline play can be saved to the
// account; changes the network; and lets the retail connection state machine sign in again.
#if BO2_PLUTONIUM_ZOMBIES
extern "C" void *sub_841be0(State*, uint32_t, void*);
extern "C" void *sub_870190(State*, uint32_t, void*);
static constexpr uint32_t kLiveLogout=0x841be0,kLiveAllowConnect=0x870190,kLiveState=0x2f4fff8,kStatsLoaded=0x2ebc97b,
    kEventLoopReturn=0x6d45ca;
#define BO2_LIVE_LOGOUT sub_841be0
#define BO2_LIVE_ALLOW_CONNECT sub_870190
#else
extern "C" void *sub_840db0(State*, uint32_t, void*);
extern "C" void *sub_871800(State*, uint32_t, void*);
static constexpr uint32_t kLiveLogout=0x840db0,kLiveAllowConnect=0x871800,kLiveState=0x2f51f78,kStatsLoaded=0x2ebe8fb,
    kEventLoopReturn=0x6d35fa;   // where the main event loop goes on after its Sys_GetPacket call
#define BO2_LIVE_LOGOUT sub_840db0
#define BO2_LIVE_ALLOW_CONNECT sub_871800
#endif
extern "C" bool bo2_dw_begin_native();
extern "C" bool bo2_dw_switchable();
extern "C" void bo2_dw_set_route_native(bool);
extern "C" void bo2_dw_stop_account_transport();
extern "C" void bo2_ios_clear_steam_provider(void);

#if !BO2_PLUTONIUM_ZOMBIES
// Offline class sets have a "needs saving" byte of their own (per controller, 0x284e0 apart). The upload of the class sets
// (mpClassSets, 0x865510) is reached from the stats save (0x869220) whenever that byte is set, and not every caller of the save
// looks at kStatsLoaded. Whatever the offline session left set must never reach the account: it is cleared right after the logout
// (the logout itself runs on the built-in network, where a save goes to the offline file), and the values are logged.
static constexpr uint32_t kClassDirty=0x2eda908,kClassLoaded=0x2ebe8fc,kClassStride=0x284e0;
static void steamSwitchClassSets(const char *when,bool clear){
    for(uint32_t c=0;c<4;++c){
        const uint8_t dirty=win32_mem_read8(kClassDirty+c*kClassStride),loaded=win32_mem_read8(kClassLoaded+c*kClassStride);
        if(c && !dirty)continue;
        fprintf(stderr,"[steam-switch] class sets, controller %u, %s: loaded=%d needs-saving=%d%s\n",c,when,loaded,dirty,clear&&dirty?" -> cleared":"");
        if(clear && dirty)win32_mem_write8(kClassDirty+c*kClassStride,0);
    }
}
#endif

static std::atomic<int> steamSwitch{0},steamSwitchResult{0};
// kind 1: to Steam, 2: back to the built-in network. False when this run cannot switch or a switch is waiting.
extern "C" bool bo2_steam_switch_request(int kind){
    if((kind!=1 && kind!=2) || !bo2_dw_switchable())return false;
    int idle=0;
    if(!steamSwitch.compare_exchange_strong(idle,-1))return false;
    steamSwitchResult=0;
    steamSwitch=kind;
    return true;
}
// Withdraws a request the game thread has not started.
extern "C" bool bo2_steam_switch_cancel(void){
    int kind=steamSwitch.load();
    return kind>0 && steamSwitch.compare_exchange_strong(kind,0);
}
// 0 waiting, 1 done, -1 refused.
extern "C" int bo2_steam_switch_result(void){return steamSwitchResult.load();}
extern "C" bool bo2_steam_switch_pending(void){return steamSwitch.load()!=0;}
// Low byte: the retail connection state (0 error, 10 connected, 12 connecting disabled). Bit 8: the stats have been read.
extern "C" uint32_t bo2_live_state(void){
    return win32_mem_read32(kLiveState)|(uint32_t(win32_mem_read8(kStatsLoaded)!=0)<<8);
}
// Runs a guest function that takes no arguments and returns nothing used here.
static void steamSwitchCall(State *s,void *mem,void *(*function)(State*,uint32_t,void*),uint32_t address){
    const State saved=*s;
    const uint32_t sp=((s->gpr.rsp.dword-128)&~15u)-4;
    win32_mem_write32(sp,0xdead0005);
    s->gpr.rsp.dword=sp;
    function(s,address,mem);
    *s=saved;
}
static void steamSwitchFrame(State *s,void *mem){
    // Once per client frame on the game thread, with no connection open.
    const int kind=steamSwitch.load();
    if(kind<=0 || win32_mem_read32(s->gpr.rsp.dword)!=kEventLoopReturn || configured ||
       bo2_unc_active() || bo2_unc_host_lan_active())return;
    int expected=kind;
    if(!steamSwitch.compare_exchange_strong(expected,-1))return;
    fprintf(stderr,"[steam-switch] kind=%d signing out, state=%x\n",kind,bo2_live_state());
#if !BO2_PLUTONIUM_ZOMBIES
    steamSwitchClassSets("before the logout",false);
#endif
    steamSwitchCall(s,mem,BO2_LIVE_LOGOUT,kLiveLogout);
#if !BO2_PLUTONIUM_ZOMBIES
    steamSwitchClassSets("after the logout",kind==1);
#endif
    // Offline stats still in memory would go to the account with the next save.
    bool ok=win32_mem_read8(kStatsLoaded)==0;
    if(!ok)fprintf(stderr,"[steam-switch] refused: stats still loaded\n");
    if(kind==1)ok=ok && bo2_dw_begin_native();
    else if(ok){
        bo2_dw_set_route_native(false);
        bo2_dw_stop_account_transport();
        bo2_ios_clear_steam_provider();
    }
    steamSwitchCall(s,mem,BO2_LIVE_ALLOW_CONNECT,kLiveAllowConnect);
    fprintf(stderr,"[steam-switch] kind=%d ok=%d, signing in, state=%x\n",kind,ok,bo2_live_state());
    steamSwitchResult=ok?1:-1;
    steamSwitch=0;
}
