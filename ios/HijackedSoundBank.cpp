#include "LocalZoneReader/HijackedEnglishBank.h"
#include "remill/Arch/X86/Runtime/State.h"
#include <CommonCrypto/CommonDigest.h>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <map>
#include "LocalZombiesScript.h"

extern "C" uint32_t win32_guest_alloc(uint32_t,uint32_t);
extern "C" uint32_t win32_mem_read32(uint32_t);
extern "C" uint8_t win32_mem_read8(uint32_t);
extern "C" void win32_mem_write32(uint32_t,uint32_t);
extern "C" void win32_mem_write8(uint32_t,uint8_t);
extern "C" void *sub_59a8e0(State*,uint32_t,void*);
extern "C" void *sub_59b040(State*,uint32_t,void*);
extern "C" void *sub_59aad0(State*,uint32_t,void*);
extern "C" void *sub_59aa10(State*,uint32_t,void*);
extern "C" void *sub_59aa90(State*,uint32_t,void*);
extern "C" void *sub_7e5500(State*,uint32_t,void*);

namespace {
bo2local::HijackedEnglishBank imported;
bool pending=false;
std::map<std::string,bo2local::Bytes> scripts;
bo2local::Bytes entityText;
bo2local::Bytes commonWorld;
bo2local::Bytes navigation;
bool patchBank(uint32_t slot) {
    if (!slot) return false;
    const auto bank=win32_mem_read32(slot);
    if (!bank) return false;
    const auto name=win32_mem_read32(bank);
    constexpr char anchor[]="zmb_patch.all";
    if (!name || name>UINT32_MAX-sizeof anchor) return false;
    for (unsigned i=0;i<sizeof anchor;++i)
        if (win32_mem_read8(name+i)!=static_cast<uint8_t>(anchor[i])) return false;
    return true;
}
}

extern "C" bool bo2_zm_prepare_hijacked_navigation(const uint8_t *data,size_t size) {
    // Only the independently verified guest-layout image of this map is supported.
    constexpr uint8_t expected[]={0xad,0x4a,0xed,0x2a,0x9e,0x0f,0x31,0xf0,0xa8,0x29,0x20,0x82,0x81,0xbb,0x25,0xe9,
                                  0xb7,0xb0,0x74,0x41,0xb3,0xeb,0xab,0xa8,0x96,0xe8,0x03,0x44,0xf5,0xee,0x1d,0xb6};
    uint8_t hash[CC_SHA256_DIGEST_LENGTH];
    if (!data || size!=230996 || !CC_SHA256(data,static_cast<CC_LONG>(size),hash) ||
        std::memcmp(hash,expected,sizeof hash)) return false;
    navigation.assign(data,data+size);
    return true;
}

static void registerNavigation(const State& entry,uint32_t argument,void *mem) {
    if (navigation.empty()) return;
    uint32_t size=bo2local::word(navigation,4), pointers=bo2local::word(navigation,8);
    uint32_t strings=bo2local::word(navigation,12);
    // A separate slot points to the aligned GameWorldMp. Scratch holds each name
    // only until the engine interns it, just as it does for the zone string table.
    uint32_t slot=win32_guest_alloc(16+size+256,16);
    if (!slot) { std::fprintf(stderr,"[local-zombies] navigation allocation failed\n"); return; }
    uint32_t base=slot+16, scratch=base+size;
    for (uint32_t i=0;i<size;++i) win32_mem_write8(base+i,navigation[16+i]);
    size_t cursor=16+size;
    for (uint32_t i=0;i<pointers;++i,cursor+=4) {
        uint32_t field=bo2local::word(navigation,cursor);
        win32_mem_write32(base+field,base+bo2local::word(navigation,16+field));
    }
    uint32_t savedSecond=win32_mem_read32(argument+4);
    for (uint32_t i=0;i<strings;++i) {
        uint32_t field=bo2local::word(navigation,cursor);
        uint16_t length=navigation[cursor+4] | (uint16_t(navigation[cursor+5])<<8);
        cursor+=6;
        for (uint16_t j=0;j<length;++j) win32_mem_write8(scratch+j,navigation[cursor+j]);
        win32_mem_write8(scratch+length,0);
        cursor+=length;
        State call=entry;
        win32_mem_write32(argument,scratch);
        win32_mem_write32(argument+4,4); // same string user as the stock zone loader
        sub_7e5500(&call,0x7e5500,mem);
        const uint32_t id=call.gpr.rax.dword;
        if (!id || id>UINT16_MAX) {
            win32_mem_write32(argument+4,savedSecond);
            std::fprintf(stderr,"[local-zombies] navigation string resolution failed\n");
            return;
        }
        win32_mem_write8(base+field,uint8_t(id));
        win32_mem_write8(base+field+1,uint8_t(id>>8));
    }
    win32_mem_write32(argument+4,savedSecond);
    win32_mem_write32(slot,base);
    win32_mem_write32(argument,slot);
    State call=entry;
    sub_59aa90(&call,0x59aa90,mem);
}

extern "C" bool bo2_zm_prepare_hijacked_entities(const char *decodedZone,const uint8_t *text,size_t size) {
    if (!decodedZone || !text || size!=164966) return false;
    const uint8_t expected[]={0xa3,0x0f,0xe8,0x07,0xc7,0xf4,0xae,0x26,0xc6,0x95,0x1c,0x6c,0x43,0xc9,0xda,0x42,
                              0x7c,0xe9,0x2e,0xf3,0x8f,0xec,0x7f,0xaa,0xe2,0x63,0x15,0xe6,0x8b,0x55,0xce,0x18};
    uint8_t hash[CC_SHA256_DIGEST_LENGTH];
    if (!CC_SHA256(text,static_cast<CC_LONG>(size),hash) || std::memcmp(hash,expected,sizeof hash)) return false;
    // Verified serialized MapEnts in this pinned zone. Its three trigger arrays are empty.
    const uint32_t expectedHeader[]={0xa2fb9a95,UINT32_MAX,129525,0,0,0,0,0,0};
    uint32_t header[9];
    std::ifstream zone(decodedZone,std::ios::binary);
    zone.seekg(88937169);
    if (!zone.read(reinterpret_cast<char*>(header),sizeof header) ||
        std::memcmp(header,expectedHeader,sizeof header)) return false;
    // The pinned ComWorld contains its name, 22 primary lights, and a shared light definition name.
    bo2local::Bytes world(4367);
    zone.seekg(50291994);
    const uint8_t expectedWorld[]={0xb7,0xc1,0x4c,0x12,0xed,0xa0,0x80,0x13,0xa0,0xd8,0xb8,0xd6,0x70,0x83,0x49,0x42,
                                   0x1e,0x3a,0x31,0x1e,0x6c,0x13,0x52,0xbc,0xc3,0x9b,0x4c,0x5e,0x0c,0xfa,0x77,0xb7};
    if (!zone.read(reinterpret_cast<char*>(world.data()),world.size()) ||
        !CC_SHA256(world.data(),static_cast<CC_LONG>(world.size()),hash) ||
        std::memcmp(hash,expectedWorld,sizeof hash)) return false;
    commonWorld.swap(world);
    entityText.assign(text,text+size);
    entityText.push_back(0);
    return true;
}

static void registerCommonWorld(const State& entry,uint32_t argument,void *mem) {
    if (commonWorld.empty()) return;
    constexpr uint32_t nameSize=sizeof("maps/mp/zm_hijacked.d3dbsp"), recordSize=196;
    constexpr uint32_t nameOffset=4+16, lightsOffset=(nameOffset+nameSize+3)&~3u;
    constexpr uint32_t lightCount=22, definitionOffset=lightsOffset+lightCount*recordSize;
    const uint32_t slot=win32_guest_alloc(definitionOffset+sizeof("white_light"),16);
    if (!slot) { std::fprintf(stderr,"[local-zombies] common world allocation failed\n"); return; }
    // Only the guest light array requires padding. Serialized strings have no padding.
    for (size_t i=0;i<nameSize;++i) win32_mem_write8(slot+nameOffset+i,commonWorld[16+i]);
    for (size_t i=16+nameSize;i<commonWorld.size();++i)
        win32_mem_write8(slot+lightsOffset+i-(16+nameSize),commonWorld[i]);
    win32_mem_write32(slot,slot+4);
    win32_mem_write32(slot+4,slot+nameOffset);
    win32_mem_write32(slot+8,bo2local::word(commonWorld,4));
    win32_mem_write32(slot+12,lightCount);
    win32_mem_write32(slot+16,slot+lightsOffset);
    // Two null defNames, one inline string, then nineteen references to that same string.
    for (uint32_t i=0;i<lightCount;++i)
        win32_mem_write32(slot+lightsOffset+i*recordSize+192,i<2?0:slot+definitionOffset);
    State call=entry;
    win32_mem_write32(argument,slot);
    sub_59aa10(&call,0x59aa10,mem);
}

static void registerMapEntities(const State& entry,uint32_t argument,void *mem) {
    if (entityText.empty()) return;
    constexpr char name[]="maps/mp/zm_hijacked.d3dbsp";
    constexpr uint32_t nameOffset=4+36, textOffset=nameOffset+sizeof name;
    uint32_t slot=win32_guest_alloc(textOffset+uint32_t(entityText.size()),16);
    if (!slot) { std::fprintf(stderr,"[local-zombies] map entity allocation failed\n"); return; }
    uint32_t header=slot+4;
    win32_mem_write32(slot,header);
    win32_mem_write32(header,slot+nameOffset);
    win32_mem_write32(header+4,slot+textOffset);
    win32_mem_write32(header+8,uint32_t(entityText.size()));
    for (uint32_t i=12;i<36;i+=4) win32_mem_write32(header+i,0);
    for (size_t i=0;i<sizeof name;++i) win32_mem_write8(slot+nameOffset+i,name[i]);
    for (size_t i=0;i<entityText.size();++i) win32_mem_write8(slot+textOffset+i,entityText[i]);
    State call=entry;
    win32_mem_write32(argument,slot);
    sub_59aad0(&call,0x59aad0,mem);
}

// The caller supplies the signed application resource directory only for an
// imported local Hijacked session. Publish the set after all 24 validate.
extern "C" bool bo2_zm_prepare_hijacked_scripts(const char *root) {
    if (!root) return false;
    namespace fs=std::filesystem;
    std::error_code error;
    std::map<std::string,bo2local::Bytes> ready;
    fs::recursive_directory_iterator it(root,error), end;
    for (; !error && it!=end; it.increment(error)) {
        if (!it->is_regular_file(error)) continue;
        auto path=it->path();
        if (path.extension()!=".gsc") continue;
        auto name=path.lexically_relative(root).generic_string();
        auto size=it->file_size(error);
        if (error || ready.size()>=24 || size<64 || size>1024*1024) return false;
        bo2local::Bytes bytes(size);
        std::ifstream in(path,std::ios::binary);
        if (!in.read(reinterpret_cast<char*>(bytes.data()),size) || !bo2local::t6Script(bytes)) return false;
        size_t offset=bytes[48] | (unsigned(bytes[49])<<8);
        if (offset>=size || name.size()+1>size-offset ||
            std::memcmp(bytes.data()+offset,name.c_str(),name.size()+1)) return false;
        ready.emplace(name,std::move(bytes));
    }
    if (error || ready.size()!=24 || !ready.count("maps/mp/zm_hijacked.gsc")) return false;
    scripts.swap(ready);
    return true;
}

static void registerScripts(const State& entry, uint32_t argument, void *mem) {
    if (scripts.empty()) return;
    auto aligned=[](size_t size){return (uint32_t(size)+15)&~15u;};
    uint32_t total=0;
    for (const auto& [name,bytes]:scripts) total+=aligned(17+name.size())+aligned(bytes.size());
    uint32_t base=win32_guest_alloc(total,16);
    if (!base) { std::fprintf(stderr,"[local-zombies] script allocation failed\n"); return; }
    for (const auto& [name,bytes]:scripts) {
        // Slot, twelve-byte ScriptParseTree and its independent name precede the aligned bytecode.
        uint32_t offset=aligned(17+name.size());
        win32_mem_write32(base,base+4);
        win32_mem_write32(base+4,base+16);
        win32_mem_write32(base+8,uint32_t(bytes.size()));
        win32_mem_write32(base+12,base+offset);
        for (size_t i=0;i<=name.size();++i) win32_mem_write8(base+16+i,name.c_str()[i]);
        for (size_t i=0;i<bytes.size();++i) win32_mem_write8(base+offset+i,bytes[i]);
        State call=entry;
        win32_mem_write32(argument,base);
        sub_59b040(&call,0x59b040,mem);
        base+=offset+aligned(bytes.size());
    }
}

// Called by the launcher before the game starts, with the decoded English
// zone owned by its hash-verified local map import.
extern "C" bool bo2_zm_prepare_hijacked_bank(const uint8_t *bytes,size_t size) {
    if (!bytes || size!=6687 || pending) return false;
    static constexpr uint8_t expected[CC_SHA256_DIGEST_LENGTH]={
        0x8f,0x6c,0x9b,0xaf,0x07,0x65,0x92,0x1f,0xaa,0x9d,0x72,0x63,0x80,0x71,0x0f,0x6c,
        0x9b,0x66,0xc7,0x67,0x65,0x1d,0x35,0x9f,0x0e,0xd3,0xcf,0x43,0xdd,0x03,0x0a,0x23};
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    if (!CC_SHA256(bytes,static_cast<CC_LONG>(size),digest) || std::memcmp(digest,expected,sizeof digest)) return false;
    pending=bo2local::HijackedEnglishBank::create({bytes,bytes+size},imported);
    return pending;
}

// The engine gives both banks the lifetime of the Zombies patch zone. Each
// uses the stock registration and audio initialization on the DB worker.
extern "C" void *bo2_register_zm_soundbank(State *state,uint32_t pc,void *mem) {
    if (!pending) return sub_59a8e0(state,pc,mem);
    const uint32_t argument=state->gpr.rsp.dword+4;
    const uint32_t originalSlot=win32_mem_read32(argument);
    if (!patchBank(originalSlot)) return sub_59a8e0(state,pc,mem);
    pending=false;
    State custom=*state;
    void *result=sub_59a8e0(state,pc,mem);
    const uint32_t returnedArgument=win32_mem_read32(argument);
    const uint32_t storage=win32_guest_alloc(static_cast<uint32_t>(imported.size()+4),16);
    std::vector<uint8_t> image;
    if (!storage || !imported.materialize(storage+4,image)) {
        std::fprintf(stderr,"[local-zombies] English soundbank allocation failed\n");
        return result;
    }
    win32_mem_write32(storage,storage+4);
    for(size_t i=0;i<image.size();++i) win32_mem_write8(storage+4+static_cast<uint32_t>(i),image[i]);
    win32_mem_write32(argument,storage);
    State scriptEntry=custom;
    sub_59a8e0(&custom,pc,mem);
    registerScripts(scriptEntry,argument,mem);
    registerMapEntities(scriptEntry,argument,mem);
    registerCommonWorld(scriptEntry,argument,mem);
    registerNavigation(scriptEntry,argument,mem);
    win32_mem_write32(argument,returnedArgument);
    std::fprintf(stderr,"[local-zombies] English soundbank registration returned\n");
    return result;
}
