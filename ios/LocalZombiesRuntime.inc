// Compiled inside the existing Zombies ScriptParseTree asset adapter.
#include "LocalZombiesScript.h"
static bo2local::Bytes localPerk;
extern "C" __attribute__((visibility("default"),used)) bool bo2_zm_prepare_local_perk(const uint8_t *data,size_t size) {
    if(!data || size!=492 || !localPerk.empty())return false;
    bo2local::Bytes script(data,data+size);
    if(!bo2local::preparePerk(script))return false;
    localPerk.swap(script);
    return true;
}
static uint32_t localGuestBytes(const uint8_t *p,uint32_t size) {
    const uint32_t out=win32_guest_alloc(size,16);
    if(out)for(uint32_t i=0;i<size;++i)win32_mem_write8(out+i,p[i]);
    return out;
}
static uint32_t localPerkTree() {
    static uint32_t tree=0;
    if(tree)return tree;
    uint32_t name=localGuestBytes(reinterpret_cast<const uint8_t*>(bo2local::perkAsset),sizeof bo2local::perkAsset);
    uint32_t buffer=localGuestBytes(localPerk.data(),static_cast<uint32_t>(localPerk.size()));
    uint32_t header=win32_guest_alloc(12,4);
    if(!name || !buffer || !header)return 0;
    win32_mem_write32(header,name);win32_mem_write32(header+4,static_cast<uint32_t>(localPerk.size()));win32_mem_write32(header+8,buffer);
    fprintf(stderr,"[local-zombies] registered perk script\n");
    return tree=header;
}
static bool localAssetName(uint32_t p,const char *name){
    if(!p)return false;
    for(size_t i=0;;++i){
        if(win32_mem_read8(p+i)!=static_cast<uint8_t>(name[i]))return false;
        if(!name[i])return true;
    }
}

static uint32_t makeHijackedLabel(const char *key, const char *value) {
    // T6 LocalizeEntry contains guest pointers to the value and the key, in that order.
    const uint32_t keySize = static_cast<uint32_t>(strlen(key) + 1);
    const uint32_t valueSize = static_cast<uint32_t>(strlen(value) + 1);
    const uint32_t entry = win32_guest_alloc(8 + keySize + valueSize, 4);
    if (!entry) return 0;
    const uint32_t keyAddress = entry + 8;
    const uint32_t valueAddress = keyAddress + keySize;
    for (uint32_t i = 0; i < keySize; ++i) win32_mem_write8(keyAddress + i, key[i]);
    for (uint32_t i = 0; i < valueSize; ++i) win32_mem_write8(valueAddress + i, value[i]);
    win32_mem_write32(entry, valueAddress);
    win32_mem_write32(entry + 4, keyAddress);
    fprintf(stderr, "[local-zombies] supplied loading label %s\n", key);
    return entry;
}

// DECL-2: generic loading labels.  A custom Zombies map ships its two loading-screen strings in a mod load zone this
// runtime never loads (Declassified: mods/dlc5/mod_load.ff), so the loading renderer asks for localize entries that no
// loaded zone has and the map zone is never queued.  BO2_LOCAL_LABELS="zm_prototype=Nacht der Untoten;zm_x=Title X"
// (map=Title pairs separated by ';') supplies, per map, the same two entries Hijacked gets from the built-in answer:
//   ZMUI_ZCLASSIC_<map>_CAPS = upper-cased title   and   <map> = title.
// Unset: nothing is answered and nothing is logged.  With BO2_LOG_LABELS=1: every type-24 lookup that nobody answered
// is logged once ("[local-labels] unanswered type-24 lookup"), so the keys the engine really asks for are visible.
// IMPORT-2: the app sets BO2_LOCAL_LABELS="<map>=<Title>" for every imported Zombies map (Hijacked included).
static std::string localLabelName(uint32_t name) {
    std::string out;
    if (!name) return out;
    for (uint32_t i = 0; i < 160; ++i) {
        const uint8_t c = win32_mem_read8(name + i);
        if (!c) return out;
        out.push_back(static_cast<char>(c));
    }
    return std::string();   // longer than any key we care about: never answered
}
static std::map<std::string, std::string> &localLabelTable() {
    static std::map<std::string, std::string> table;
    static bool parsed = false;
    if (parsed) return table;
    parsed = true;
    const char *spec = getenv("BO2_LOCAL_LABELS");
    if (!spec) return table;
    const std::string all(spec);
    size_t at = 0;
    while (at <= all.size()) {
        size_t end = all.find(';', at);
        if (end == std::string::npos) end = all.size();
        const std::string item = all.substr(at, end - at);
        at = end + 1;
        const size_t eq = item.find('=');
        if (eq == std::string::npos || eq == 0 || eq + 1 >= item.size()) continue;
        const std::string map = item.substr(0, eq), title = item.substr(eq + 1);
        std::string caps = title;
        for (char &c : caps) if (c >= 'a' && c <= 'z') c = static_cast<char>(c - 'a' + 'A');
        table["ZMUI_ZCLASSIC_" + map + "_CAPS"] = caps;
        table[map] = title;
    }
    return table;
}
static void localLabelNote(uint32_t name) {
    static const bool wanted = [] {
        // IMPORT-2: the host sets BO2_LOCAL_LABELS for every imported map, so only BO2_LOG_LABELS=1 asks for the log now.
        const char *b = getenv("BO2_LOG_LABELS");
        return b && !strcmp(b, "1");
    }();
    if (!wanted) return;
    static std::map<std::string, int> seen;
    const std::string key = localLabelName(name);
    if (key.empty() || seen.size() >= 600 || !seen.emplace(key, 1).second) return;
    fprintf(stderr, "[local-labels] unanswered type-24 lookup: %s\n", key.c_str());
}
static uint32_t localHijackedLabel(uint32_t name) {
    // The loading renderer asks for both labels before the map zone can be queued.
    const char *flag = getenv("BO2_LOCAL_ZM_HIJACKED");
    if (flag && strcmp(flag, "1") == 0) {
        if (localAssetName(name, "ZMUI_ZCLASSIC_zm_hijacked_CAPS")) {
            static const uint32_t title = makeHijackedLabel("ZMUI_ZCLASSIC_zm_hijacked_CAPS", "HIJACKED");
            return title;
        }
        if (localAssetName(name, "zm_hijacked")) {
            static const uint32_t map = makeHijackedLabel("zm_hijacked", "Hijacked");
            return map;
        }
    }
    auto &table = localLabelTable();
    if (!table.empty()) {
        const std::string key = localLabelName(name);
        const auto hit = key.empty() ? table.end() : table.find(key);
        if (hit != table.end()) {
            static std::map<std::string, uint32_t> made;   // one guest entry per key (the engine keeps the pointer)
            uint32_t &entry = made[hit->first];
            if (!entry) entry = makeHijackedLabel(hit->first.c_str(), hit->second.c_str());
            return entry;
        }
    }
    localLabelNote(name);
    return 0;
}
static void localIncludeInRules(uint32_t header) {
    if(localPerk.empty() || !header)return;
    const uint32_t size=win32_mem_read32(header+4),buf=win32_mem_read32(header+8);
    if(!buf || size<64 || size>8*1024*1024)return;
    static uint32_t lastBuffer=0;
    if(buf==lastBuffer)return;
    bo2local::Bytes bytes(size);
    for(uint32_t i=0;i<size;++i)bytes[i]=win32_mem_read8(buf+i);
    if(!bo2local::includePerk(bytes))return;
    const uint32_t out=localGuestBytes(bytes.data(),static_cast<uint32_t>(bytes.size()));
    if(!out)return;
    win32_mem_write32(header+4,static_cast<uint32_t>(bytes.size()));win32_mem_write32(header+8,out);
    lastBuffer=out;
    fprintf(stderr,"[local-zombies] added perk include to local Zombies rules\n");
}
