#include "LocalZoneReader/HijackedEnglishBank.h"
#include "remill/Arch/X86/Runtime/State.h"
#include <CommonCrypto/CommonDigest.h>
#include <cstdio>

extern "C" uint32_t win32_guest_alloc(uint32_t,uint32_t);
extern "C" uint32_t win32_mem_read32(uint32_t);
extern "C" uint8_t win32_mem_read8(uint32_t);
extern "C" void win32_mem_write32(uint32_t,uint32_t);
extern "C" void win32_mem_write8(uint32_t,uint8_t);
extern "C" void *sub_59a8e0(State*,uint32_t,void*);

namespace {
bo2local::HijackedEnglishBank imported;
bool pending=false;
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
    sub_59a8e0(&custom,pc,mem);
    win32_mem_write32(argument,returnedArgument);
    std::fprintf(stderr,"[local-zombies] English soundbank registration returned\n");
    return result;
}
