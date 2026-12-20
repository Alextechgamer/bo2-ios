#pragma once
#include <cstdint>
#include <cstring>
struct State { struct { union Reg { uint32_t dword; } rax,rsp; } gpr; };
extern uint8_t testMemory[65536];
inline uint8_t win32_mem_read8(uint32_t p){return testMemory[p];}
inline uint32_t win32_mem_read32(uint32_t p){uint32_t v;memcpy(&v,testMemory+p,4);return v;}
inline void win32_mem_write8(uint32_t p,uint8_t v){testMemory[p]=v;}
inline void win32_mem_write32(uint32_t p,uint32_t v){memcpy(testMemory+p,&v,4);}
inline uint32_t win32_arg(const State&s,unsigned n){return win32_mem_read32(s.gpr.rsp.dword+4+n*4);}
inline void win32_cdecl_ret(State&s){s.gpr.rsp.dword+=4;}
