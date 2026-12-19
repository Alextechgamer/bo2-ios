#pragma once
// GRIEF-100: the Zombies mode group and lobby size, as the stock game and the Android guest have them.
// Plain C so FullGame.m (Objective-C) and the C++ tests include the same code.
//
// Mode group (ui_zm_gamemodegroup, an enum: zclassic = 0, zsurvival = 1, zencounter = 2):
//   zclassic -> zclassic, zstandard -> zsurvival, every other mode (zgrief, zcleansed = Turned) -> zencounter.
//   Android: NetDirect_SetLobbyDvars (t6zm_guest.elf 0x10ec880) and CL_MapCmd_ModeGroup (0x10171d8) use exactly this
//   mapping; so does the PC UNC client (net_direct_client.cpp NetDirect_SetLobbyDvars).
// Lobby size (what the Android listing carries as \max\ = party_maxplayers): 8 for zgrief, 4 for zclassic and zstandard.
//   Observed in the live Android directory (unc-research/servers.json). Turned (zcleansed) has no live sample: UNKNOWN,
//   kept at 4 until a real Turned lobby is seen. (Do not key it on the group: t6zm.exe 0x556792 is the com_maxclients
//   reset, and party_maxplayers comes from the stock Lua's CoD.Zombie.GameTypeGroups[mode].maxPlayers, per gametype.)
#include <string.h>

static inline const char *BO2UNCZombiesGroup(const char *mode) {
    if (!mode || !mode[0]) return "";
    if (!strcmp(mode, "zclassic")) return "zclassic";
    if (!strcmp(mode, "zstandard")) return "zsurvival";
    return "zencounter";
}

static inline unsigned BO2UNCZombiesCapacity(const char *mode) {
    return mode && !strcmp(mode, "zgrief") ? 8u : 4u;
}
