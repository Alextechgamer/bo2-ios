// The runtime's ISteamApps::BIsDlcInstalled table and rule (runtime/win32/steam_dlc_table.h, added by
// ios/release-0.8.23.patch) and its agreement with the launcher's pack table (ios/InstalledContent.h).
// Build and run: sh ios/tests/run_steam_dlc_table_test.sh <conversion tree>. The first include is found through
// -I<conversion tree>/runtime/win32, so the tree must already carry the patch.
#include "steam_dlc_table.h"
#include "InstalledContent.h"
#include <cstdio>
#include <cstring>
#include <set>
#include <string>

static int pass_count, fail_count;
static void check(const char* name, bool ok) { (ok ? ++pass_count : ++fail_count); std::printf("%s %s\n", ok ? "PASS" : "FAIL", name); }

static bool answer(uint32_t id, bool owned, bool installed, const std::set<std::string>& here,
                   bool installedOnly = false, bool officialOnline = true) {
    bool pack = false;
    const bool files = steam_dlc_pack_files(id, pack, [&](const char* n) { return here.count(n) > 0; });
    return steam_dlc_rule(id, owned, installed, pack, files, installedOnly, officialOnline);
}

int main() {
    const std::set<std::string> none, pc_zm = {"dlczm0_load_zm.ff", "dlczm1_load_zm.ff", "dlczm2_load_zm.ff", "dlczm3_load_zm.ff", "dlczm4_load_zm.ff"};
    const std::set<std::string> pc_mp = {"dlc1_load_mp.ff", "dlc2_load_mp.ff", "dlc3_load_mp.ff", "dlc4_load_mp.ff", "dlc0_load_mp.ff"};
    const std::set<std::string> nt_mp = {"mp_nuketown_2020.ff"};
    const uint32_t zm[] = {219092u, 219096u, 219099u, 219102u, 219104u}, mp[] = {219097u, 219098u, 219101u, 219103u};
    bool ok = true;
    for (uint32_t id : zm) ok = ok && answer(id, true, false, pc_zm);
    check("a Zombies-only PC copy (dlczmN_load_zm.ff) unlocks its owned Zombies packs", ok);
    ok = true;
    for (uint32_t id : mp) ok = ok && !answer(id, true, false, pc_zm);
    check("Zombies files do not unlock the pack's MP id", ok);
    ok = true;
    for (uint32_t id : mp) ok = ok && answer(id, true, false, pc_mp);
    check("MP files unlock the MP ids", ok);
    ok = true;
    for (uint32_t id : zm) ok = ok && !answer(id, true, false, pc_mp);
    check("MP files do not unlock the Zombies ids", ok);
    check("the old name dlcN_load_zm.ff still counts", answer(219096u, true, false, {"dlc1_load_zm.ff"}));
    ok = true;
    for (uint32_t id : zm) ok = ok && !answer(id, false, false, pc_zm);
    check("official online: files without ownership: no", ok);
    ok = true;
    for (uint32_t id : mp) ok = ok && !answer(id, true, false, none);
    check("official online: owned without files: no", ok);
    check("official online: installed (receipt list) wins without files (today's rule)", answer(219097u, false, true, none));
    check("official online: Nuketown 2025 (219091) is never by ownership", !answer(219091u, true, false, nt_mp) && answer(219091u, true, true, none));
    check("an owned id that is not a pack follows ownership", answer(234770u, true, false, none));
    check("official online: BO2_DLC_INSTALLED_ONLY turns ownership off", !answer(219097u, true, false, pc_mp, true));
    ok = true;
    for (uint32_t id : mp) ok = ok && answer(id, false, false, pc_mp, false, false);
    for (uint32_t id : zm) ok = ok && answer(id, false, false, pc_zm, false, false);
    ok = ok && answer(219091u, false, false, nt_mp, false, false);
    check("offline/UNC: files unlock MP, ZM, and Nuketown 2025 without ownership", ok);
    ok = true;
    for (uint32_t id : mp) ok = ok && !answer(id, true, true, none, false, false);
    for (uint32_t id : zm) ok = ok && !answer(id, true, true, none, false, false);
    ok = ok && !answer(219091u, true, true, none, false, false);
    check("offline/UNC: missing files are never unlocked even if owned/installed", ok);
    ok = true;
    for (uint32_t id : mp) ok = ok && !answer(id, false, false, pc_zm, false, false);
    for (uint32_t id : zm) ok = ok && !answer(id, false, false, pc_mp, false, false);
    check("offline/UNC: mode isolation holds", ok);
    check("offline/UNC: BO2_DLC_INSTALLED_ONLY does not block file-present packs", answer(219097u, false, false, pc_mp, true, false));
    check("offline/UNC: non-pack id still follows ownership", answer(234770u, true, false, none, false, false) && !answer(234770u, false, false, none, false, false));
    bool pack = true;
    steam_dlc_pack_files(202990u, pack, [](const char*) { return true; });
    check("the base game is not a pack", !pack);
    // The launcher's table names the same files the runtime accepts (including Nuketown 2025 = 219091).
    ok = true;
    for (unsigned i = 0; i < kBO2DLCPackCount; ++i) {
        const BO2DLCPack& p = kBO2DLCPacks[i];
        const struct { unsigned app; const char* zone; const char* other; } parts[] = {{p.mpApp, p.mpZone, p.zmZone}, {p.zmApp, p.zmZone, p.mpZone}};
        for (const auto& part : parts) {
            if (!part.app || !part.zone) continue;
            bool isPack = false;
            const bool found = steam_dlc_pack_files(part.app, isPack, [&](const char* n) { return std::strcmp(n, part.zone) == 0; });
            if (!isPack || !found) { ok = false; std::printf("  launcher %s %u %s not in runtime table\n", p.name, part.app, part.zone); }
            const bool other = part.other && steam_dlc_pack_files(part.app, isPack, [&](const char* n) { return std::strcmp(n, part.other) == 0; });
            if (other) { ok = false; std::printf("  runtime %u also accepts the other mode's %s\n", part.app, part.other); }
        }
    }
    check("launcher pack table agrees with the runtime table, mode by mode", ok);
    // The launcher's zmOldZone is the file it requires under the older rule: those frameworks accepted dlcN_load_mp.ff or dlcN_load_zm.ff
    // for the Zombies id; the launcher counts only the MP file (conservative).
    ok = true;
    for (unsigned i = 0; i < kBO2DLCPackCount; ++i) {
        const BO2DLCPack& p = kBO2DLCPacks[i];
        if (!p.zmApp) continue;
        const unsigned n = p.zmApp == 219092u ? 0 : (unsigned)(&p - kBO2DLCPacks) + 1;
        char want[32]; std::snprintf(want, sizeof want, "dlc%u_load_mp.ff", n);
        if (!p.zmOldZone || std::strcmp(p.zmOldZone, want)) { ok = false; std::printf("  %s zmOldZone %s want %s\n", p.name, p.zmOldZone ? p.zmOldZone : "-", want); }
    }
    check("launcher zmOldZone names the old runtime's file", ok);
    // the launcher's zmAltZone is the runtime's other Zombies name for the same id, and only for that id.
    ok = true;
    for (unsigned i = 0; i < kBO2DLCPackCount; ++i) {
        const BO2DLCPack& p = kBO2DLCPacks[i];
        if (!p.zmApp) { if (p.zmAltZone) ok = false; continue; }
        bool isPack = false;
        const bool found = p.zmAltZone && steam_dlc_pack_files(p.zmApp, isPack, [&](const char* n) { return std::strcmp(n, p.zmAltZone) == 0; });
        const bool mp = p.zmAltZone && p.mpApp && steam_dlc_pack_files(p.mpApp, isPack, [&](const char* n) { return std::strcmp(n, p.zmAltZone) == 0; });
        if (!found || mp) { ok = false; std::printf("  %s zmAltZone %s\n", p.name, p.zmAltZone ? p.zmAltZone : "-"); }
    }
    // Every name the runtime accepts for a launcher id is one the launcher checks.
    for (const auto& k : kSteamDlcPackFiles)
        for (const char* n : k.names) {
            if (!n) continue;
            bool seen = false;
            for (unsigned i = 0; i < kBO2DLCPackCount; ++i) {
                const BO2DLCPack& p = kBO2DLCPacks[i];
                if (k.id == p.mpApp && p.mpZone && !std::strcmp(n, p.mpZone)) seen = true;
                if (k.id == p.zmApp && ((p.zmZone && !std::strcmp(n, p.zmZone)) || (p.zmAltZone && !std::strcmp(n, p.zmAltZone)))) seen = true;
            }
            if (!seen) { ok = false; std::printf("  runtime %u %s not checked by the launcher\n", k.id, n); }
        }
    check("launcher zmAltZone covers the runtime's old Zombies names", ok);
    std::printf("%d passed, %d failed\n", pass_count, fail_count);
    return fail_count ? 1 : 0;
}
