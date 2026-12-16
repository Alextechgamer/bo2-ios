#pragma once

// A reload gets priority over stick-generated sprint, including a stick
// pushed forward after the tap. Leave both movement axes untouched.
static inline int BO2StickSprint(int automatic, int held, double tilt, double forward) {
    if (!automatic) return 0;
    return held ? tilt > .75 && forward > .5 : tilt > .90 && forward > .7;
}

static inline unsigned BO2ReloadButtons(unsigned buttons, int reload, double now, double *resume) {
    if (reload) *resume = now + 4.0;
    if (buttons & 0x8000u) *resume = 0; // switching cancels the reload
    if (reload || now < *resume) buttons &= ~0x40u;
    return buttons;
}
