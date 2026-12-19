#pragma once

// The display-rate request that follows device heat, Low Power Mode and the launcher's Performance Mode.
// Plain C so the rules can be tested anywhere; TouchOverlay.m feeds it the real readings,
// or the BO2_FPS_TEST_THERMAL / BO2_FPS_TEST_LOWPOWER overrides on a cool device.
//
//   nominal (0)                  selected target up to screen maximum
//   fair (1)                     40
//   serious (2), critical (3)    30
//   Low Power Mode               30
//   Performance Mode             40
//
// The lowest applicable value wins; a screen that cannot reach it keeps its own maximum. `reason` names the rule that
// decided, for the one [fps-link] line written when the cap changes.
static inline int BO2TargetFrameCap(int screenMaximum, long thermalState, int lowPower, int performanceMode, int target,
                              const char **reason) {
    int cap = screenMaximum > 1 ? screenMaximum : 1;
    const char *why = "screen";
    if (thermalState >= 3) {
        if (cap > 30) { cap = 30; why = "thermal-critical"; }
    } else if (thermalState == 2) {
        if (cap > 30) { cap = 30; why = "thermal-serious"; }
    } else if (thermalState == 1 && cap > 40) {
        cap = 40; why = "thermal-fair";
    }
    if (lowPower && cap > 30) { cap = 30; why = "low-power"; }
    if (performanceMode && cap > 40) { cap = 40; why = "performance-mode"; }
    if (target!=30 && target!=40 && target!=60 && target!=120) target=60;
    if (cap > target) { cap = target; why = "selected"; }
    if (reason) *reason = why;
    return cap;
}
static inline int BO2FrameCap(int maximum,long heat,int power,int performance,const char **reason){
    return BO2TargetFrameCap(maximum,heat,power,performance,60,reason);
}
