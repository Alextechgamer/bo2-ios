#include "LocalZoneReader/HijackedEnglishBank.h"
#include "LocalZoneReader/HijackedAssets.h"
#include "remill/Arch/X86/Runtime/State.h"
#include <CommonCrypto/CommonDigest.h>
#include <atomic>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <map>
#include <set>
#include "LocalZombiesScript.h"

extern "C" uint32_t win32_guest_alloc(uint32_t,uint32_t);
extern "C" uint8_t *win32_guest_ptr(uint32_t);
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
extern "C" void *sub_597b40(State*,uint32_t,void*);
extern "C" void *sub_59a7e0(State*,uint32_t,void*);
extern "C" void *sub_59a820(State*,uint32_t,void*);
extern "C" void *sub_59a9d0(State*,uint32_t,void*);
extern "C" void *sub_59ab50(State*,uint32_t,void*);
extern "C" void *sub_59ae30(State*,uint32_t,void*);
extern "C" void *sub_59a6e0(State*,uint32_t,void*);
extern "C" void *sub_59a860(State*,uint32_t,void*);
extern "C" void *sub_59a8a0(State*,uint32_t,void*);
extern "C" void *sub_440660(State*,uint32_t,void*);
extern "C" void *sub_43f2f0(State*,uint32_t,void*);
extern "C" void *sub_43f2c0(State*,uint32_t,void*);
extern "C" void *sub_426320(State*,uint32_t,void*);
extern "C" void *sub_4262d0(State*,uint32_t,void*);
extern "C" void *sub_4263d0(State*,uint32_t,void*);
extern "C" void *sub_598a30(State*,uint32_t,void*);
extern "C" void *sub_8a2240(State*,uint32_t,void*);
extern "C" void *sub_761070(State*,uint32_t,void*);
extern "C" void *sub_7610b0(State*,uint32_t,void*);

namespace {
bo2local::HijackedEnglishBank imported;
bool pending=false;
std::atomic<const char*> mapStatus{nullptr};
std::map<std::string,bo2local::Bytes> scripts;
bo2local::Bytes entityText;
bo2local::Bytes commonWorld;
bo2local::Bytes navigation;
bo2local::HijackedAssets mapAssets;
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

// Null while loading, empty when ready, otherwise a permanent error message.
extern "C" const char *bo2_zm_hijacked_status() { return mapStatus.load(); }

extern "C" bool bo2_zm_prepare_hijacked_assets(const uint8_t *data,size_t size) {
    constexpr uint8_t expected[] = {0x36,0x7d,0x46,0x96,0x7b,0xb4,0x86,0x99,0xcd,0x5b,0xc0,0x0c,0x84,0x39,0xa6,0x70,
                                    0x7e,0xc1,0xfb,0xeb,0x90,0xa2,0xef,0x9e,0x87,0x35,0x8d,0xff,0xc6,0xe2,0x23,0x91};
    uint8_t hash[CC_SHA256_DIGEST_LENGTH];
    return data && size==87109398 && CC_SHA256(data,static_cast<CC_LONG>(size),hash)
        && !std::memcmp(hash,expected,sizeof hash) && mapAssets.load(data,size);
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

static const char *registerNavigation(const State& entry,uint32_t argument,void *mem) {
    if (navigation.empty()) return "Missing Hijacked navigation.";
    uint32_t size=bo2local::word(navigation,4), pointers=bo2local::word(navigation,8);
    uint32_t strings=bo2local::word(navigation,12);
    // A separate slot points to the aligned GameWorldMp. Scratch holds each name
    // only until the engine interns it, just as it does for the zone string table.
    uint32_t slot=win32_guest_alloc(16+size+256,16);
    if (!slot) { std::fprintf(stderr,"[local-zombies] navigation allocation failed\n"); return "Insufficient memory for Hijacked navigation."; }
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
            return "Could not load Hijacked navigation strings.";
        }
        win32_mem_write8(base+field,uint8_t(id));
        win32_mem_write8(base+field+1,uint8_t(id>>8));
    }
    win32_mem_write32(argument+4,savedSecond);
    win32_mem_write32(slot,base);
    win32_mem_write32(argument,slot);
    State call=entry;
    sub_59aa90(&call,0x59aa90,mem);
    return win32_mem_read32(slot) ? nullptr : "Could not register Hijacked navigation.";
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

static const char *registerCommonWorld(const State& entry,uint32_t argument,void *mem) {
    if (commonWorld.empty()) return "Missing Hijacked world lighting.";
    constexpr uint32_t nameSize=sizeof("maps/mp/zm_hijacked.d3dbsp"), recordSize=196;
    constexpr uint32_t nameOffset=4+16, lightsOffset=(nameOffset+nameSize+3)&~3u;
    constexpr uint32_t lightCount=22, definitionOffset=lightsOffset+lightCount*recordSize;
    const uint32_t slot=win32_guest_alloc(definitionOffset+sizeof("white_light"),16);
    if (!slot) { std::fprintf(stderr,"[local-zombies] common world allocation failed\n"); return "Insufficient memory for Hijacked world lighting."; }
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
    return win32_mem_read32(slot) ? nullptr : "Could not register Hijacked world lighting.";
}

static const char *registerMapEntities(const State& entry,uint32_t argument,void *mem) {
    if (entityText.empty()) return "Missing Hijacked spawn entities.";
    constexpr char name[]="maps/mp/zm_hijacked.d3dbsp";
    constexpr uint32_t nameOffset=4+36, textOffset=nameOffset+sizeof name;
    uint32_t slot=win32_guest_alloc(textOffset+uint32_t(entityText.size()),16);
    if (!slot) { std::fprintf(stderr,"[local-zombies] map entity allocation failed\n"); return "Insufficient memory for Hijacked spawn entities."; }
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
    return win32_mem_read32(slot) ? nullptr : "Could not register Hijacked spawn entities.";
}

// Bind on the DB worker after MapEnts registration. The stock lookup at
// 597b40 takes the type in EDI and the name on the stack. Its caller at
// 598100 brackets it with DB critical section 0x43.
static const char *bindMapAssets(const State& entry,uint32_t argument,void *mem) {
    if (!mapAssets.imageSize()) return "Missing Hijacked map assets.";
    const uint32_t base=win32_guest_alloc(static_cast<uint32_t>(mapAssets.imageSize()),128);
    const uint32_t scratch=win32_guest_alloc(512,16);
    if (!base || !scratch) {
        std::fprintf(stderr,"[local-zombies] map asset allocation failed\n");
        return "Insufficient memory for Hijacked map assets.";
    }
    auto copyName=[&](const char *name) {
        const size_t size=std::strlen(name)+1;
        if (size>256) return false;
        std::memcpy(win32_guest_ptr(scratch),name,size);
        return true;
    };
    auto lookup=[&](uint32_t type,const char *name)->uint32_t {
        if (!copyName(name)) return 0;
        State call=entry;
        win32_mem_write32(argument,0x43);
        sub_761070(&call,0x761070,mem);
        call=entry;
        call.gpr.rdi.dword=type;
        win32_mem_write32(argument,scratch);
        sub_597b40(&call,0x597b40,mem);
        const uint32_t record=call.gpr.rax.dword;
        // A zone-zero placeholder has no loaded asset to bind.
        const uint32_t header=record && win32_mem_read8(record+8) ? win32_mem_read32(record+4) : 0;
        call=entry;
        win32_mem_write32(argument,0x43);
        sub_7610b0(&call,0x7610b0,mem);
        if (!header) std::fprintf(stderr,"[local-zombies] missing database asset %u %s\n",type,name);
        return header;
    };
    auto intern=[&](const char *name)->uint32_t {
        if (!copyName(name)) return 0;
        State call=entry;
        win32_mem_write32(argument,scratch);
        win32_mem_write32(argument+4,4);
        sub_7e5500(&call,0x7e5500,mem);
        return call.gpr.rax.dword;
    };
    const auto first=win32_mem_read32(argument), second=win32_mem_read32(argument+4);
    std::vector<uint8_t> image;
    const bool bound=mapAssets.takeMaterialized(base,lookup,intern,image);
    win32_mem_write32(argument,first);
    win32_mem_write32(argument+4,second);
    if (!bound) {
        std::fprintf(stderr,"[local-zombies] map asset binding failed\n");
        return "Could not resolve Hijacked map dependencies.";
    }
    // Stock zone metadata ("ipak_read") normally selects the archive. Our
    // imported assets enter with patch_zm, which does not list this map pack.
    // Use the same all-language directory builder and IPAK add routine.
    const uint32_t directory=scratch+256;
    const auto third=win32_mem_read32(argument+8), fourth=win32_mem_read32(argument+12);
    copyName("mpz_hijacked");
    State archiveCall=entry;
    win32_mem_write32(argument,scratch);
    win32_mem_write32(argument+4,256);
    win32_mem_write32(argument+8,directory);
    win32_mem_write32(argument+12,0);
    sub_598a30(&archiveCall,0x598a30,mem);
    win32_mem_write32(argument+8,third);
    win32_mem_write32(argument+12,fourth);
    archiveCall=entry;
    win32_mem_write32(argument,scratch);
    win32_mem_write32(argument+4,directory);
    sub_8a2240(&archiveCall,0x8a2240,mem);
    win32_mem_write32(argument,first);
    win32_mem_write32(argument+4,second);
    if (static_cast<int32_t>(archiveCall.gpr.rax.dword)<0) {
        std::fprintf(stderr,"[local-zombies] could not mount mpz_hijacked.ipak\n");
        return "Could not open the Hijacked texture archive.";
    }
    std::memcpy(win32_guest_ptr(base),image.data(),image.size());
    std::set<uint32_t> thermalOwners;
    for (const auto& [key,offset]:mapAssets.roots)
        if (key.first==6 && bo2local::word(image,offset+108)) thermalOwners.insert(offset);
    std::vector<uint8_t>().swap(image);
    // Each stock registrar writes the canonical header back into its input slot.
    // Patch each group of dependencies before an owner's header is copied into its pool.
    using Registrar=void *(*)(State*,uint32_t,void*);
    auto drawBuffer=[&](Registrar create,uint32_t pc,uint32_t slot,uint32_t data,uint32_t count) {
        State call=entry;
        win32_mem_write32(argument,slot);
        win32_mem_write32(argument+4,data);
        win32_mem_write32(argument+8,count);
        create(&call,pc,mem);
        win32_mem_write32(argument,first);
        win32_mem_write32(argument+4,second);
        win32_mem_write32(argument+8,third);
    };
    auto vertexBuffer=[&](uint32_t slot,uint32_t data,uint32_t bytes) {
        drawBuffer(sub_43f2f0,0x43f2f0,slot,data,bytes);
    };
    auto indexBuffer=[&](uint32_t slot,uint32_t data,uint32_t indices) {
        drawBuffer(sub_43f2c0,0x43f2c0,slot,data,indices);
    };
    struct Group { uint32_t type,pc; Registrar add; bool thermalOwner=false; };
    const Group groups[]={
        {1,0x59a6e0,sub_59a6e0}, {7,0x59a860,sub_59a860}, {8,0x59a8a0,sub_59a8a0},
        {6,0x59a820,sub_59a820}, {6,0x59a820,sub_59a820,true},
        {5,0x59a7e0,sub_59a7e0}, {33,0x59ae30,sub_59ae30},
        {12,0x59a9d0,sub_59a9d0}, {17,0x59ab50,sub_59ab50}
    };
    size_t total=0;
    std::set<uint32_t> initializedTechniques, initializedShaderObjects;
    auto initializePassObject=[&](uint32_t object,Registrar create,uint32_t pc,uint32_t arg0,uint32_t arg1) {
        if (!object || !initializedShaderObjects.insert(object).second) return;
        State call=entry;
        win32_mem_write32(argument,arg0);
        win32_mem_write32(argument+4,arg1);
        create(&call,pc,mem);
        win32_mem_write32(argument,first);
        win32_mem_write32(argument+4,second);
    };
    for (const Group& group:groups) {
        std::map<bo2local::HijackedAssets::Key,uint32_t> registered;
        for (const auto& [key,offset]:mapAssets.roots) {
            if (key.first!=group.type) continue;
            // The pinned map has one material that uses a second, independent thermal material.
            if (key.first==6 && (thermalOwners.count(offset)!=0)!=group.thermalOwner) continue;
            State call=entry;
            const uint32_t root=base+offset;
            if (key.first==7) {
                for (unsigned slot=0;slot<36;++slot) {
                    const uint32_t technique=win32_mem_read32(root+8+4*slot);
                    if (!technique || !initializedTechniques.insert(technique).second) continue;
                    const unsigned passes=win32_mem_read32(technique+4)>>16;
                    for (unsigned i=0;i<passes;++i) {
                        const uint32_t pass=technique+8+24*i;
                        const uint32_t vertex=win32_mem_read32(pass+4),pixel=win32_mem_read32(pass+8);
                        // Load_MaterialPass creates the vertex shader first so its
                        // signature is available when the engine builds the input layout.
                        initializePassObject(vertex,sub_426320,0x426320,vertex+8,vertex);
                        initializePassObject(win32_mem_read32(pass),sub_4263d0,0x4263d0,pass,pass);
                        initializePassObject(pixel,sub_4262d0,0x4262d0,pixel+8,pixel);
                    }
                }
            }
            if (key.first==5) {
                // Stock XSurface loader at 584c84/584d58, for the 32-byte packed vertex format.
                const uint32_t surfaces=win32_mem_read32(root+32);
                for (unsigned i=0;i<win32_mem_read8(root+6);++i) {
                    const uint32_t surface=surfaces+80*i;
                    const uint32_t counts=win32_mem_read32(surface+4);
                    vertexBuffer(surface+36,win32_mem_read32(surface+32),(counts&0xffff)*32);
                    indexBuffer(surface+44,win32_mem_read32(surface+12),(counts>>16)*3);
                }
            }
            if (key.first==17) {
                const uint32_t draw=root+396;
                vertexBuffer(draw+40,win32_mem_read32(draw+36),win32_mem_read32(draw+32));
                vertexBuffer(draw+52,win32_mem_read32(draw+48),win32_mem_read32(draw+44));
                indexBuffer(draw+64,win32_mem_read32(draw+60),win32_mem_read32(draw+56));
                const uint32_t placements=win32_mem_read32(root+876);
                const uint32_t count=win32_mem_read32(root+784);
                for (uint32_t i=0;i<count;++i) {
                    for (unsigned j=0;j<4;++j) {
                        const uint32_t light=placements+152*i+104+12*j;
                        vertexBuffer(light+4,win32_mem_read32(light),(win32_mem_read32(light+8)&0xffff)*4);
                    }
                }
            }
            if (key.first==8) {
                // Stock Load_GfxTexture calls 440660(&image->texture, image)
                // after reading the load definition and before pooling the image.
                // GfxImage starts with its texture union, so both addresses coincide.
                win32_mem_write32(argument,base+offset);
                win32_mem_write32(argument+4,base+offset);
                sub_440660(&call,0x440660,mem);
                win32_mem_write32(argument+4,second);
                call=entry;
            }
            win32_mem_write32(scratch,base+offset);
            win32_mem_write32(argument,scratch);
            group.add(&call,group.pc,mem);
            win32_mem_write32(argument,first);
            const uint32_t header=win32_mem_read32(scratch);
            if (!header) {
                std::fprintf(stderr,"[local-zombies] registration failed for %u %s\n",key.first,key.second.c_str());
                return "Could not register a Hijacked map asset.";
            }
            registered.emplace(key,header);
        }
        mapAssets.rebind(registered,[&](uint32_t field,uint32_t header){
            win32_mem_write32(base+field,header);
        });
        total+=registered.size();
    }
    std::fprintf(stderr,"[local-zombies] registered %zu of %zu map asset roots\n",total,mapAssets.roots.size());
    return nullptr;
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

static const char *registerScripts(const State& entry, uint32_t argument, void *mem) {
    if (scripts.empty()) return "Missing Hijacked gameplay scripts.";
    auto aligned=[](size_t size){return (uint32_t(size)+15)&~15u;};
    uint32_t total=0;
    for (const auto& [name,bytes]:scripts) total+=aligned(17+name.size())+aligned(bytes.size());
    uint32_t base=win32_guest_alloc(total,16);
    if (!base) { std::fprintf(stderr,"[local-zombies] script allocation failed\n"); return "Insufficient memory for Hijacked gameplay scripts."; }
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
        if (!win32_mem_read32(base)) return "Could not register a Hijacked gameplay script.";
        base+=offset+aligned(bytes.size());
    }
    return nullptr;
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
        mapStatus.store("Could not load the Hijacked soundbank.");
        return result;
    }
    win32_mem_write32(storage,storage+4);
    for(size_t i=0;i<image.size();++i) win32_mem_write8(storage+4+static_cast<uint32_t>(i),image[i]);
    win32_mem_write32(argument,storage);
    State scriptEntry=custom;
    sub_59a8e0(&custom,pc,mem);
    const char *failure=win32_mem_read32(storage) ? nullptr : "Could not register the Hijacked soundbank.";
    if (!failure) failure=registerScripts(scriptEntry,argument,mem);
    if (!failure) failure=registerMapEntities(scriptEntry,argument,mem);
    if (!failure) failure=registerCommonWorld(scriptEntry,argument,mem);
    if (!failure) failure=registerNavigation(scriptEntry,argument,mem);
    if (!failure) failure=bindMapAssets(scriptEntry,argument,mem);
    mapAssets={};
    if (failure) std::fprintf(stderr,"[local-zombies] %s\n",failure);
    mapStatus.store(failure ? failure : "");
    win32_mem_write32(argument,returnedArgument);
    std::fprintf(stderr,"[local-zombies] English soundbank registration returned\n");
    return result;
}
