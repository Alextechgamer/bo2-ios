#pragma once
#include <cstdint>
#include <cstring>
#include <vector>

namespace bo2local {
using Bytes=std::vector<uint8_t>;
constexpr char perkPath[]="scripts/bo2local/perk_limit";
constexpr char perkAsset[]="scripts/bo2local/perk_limit.gsc";
inline uint32_t word(const Bytes &b,size_t i){uint32_t x;std::memcpy(&x,b.data()+i,4);return x;}
inline void putWord(Bytes &b,size_t i,uint32_t x){std::memcpy(b.data()+i,&x,4);}
inline bool t6Script(const Bytes &b) {
    const uint8_t magic[]={0x80,'G','S','C',13,10,0,6};
    return b.size()>=64 && b.size()<=8*1024*1024 && !std::memcmp(b.data(),magic,8);
}
// T6 includes are offsets to zero-terminated, extensionless script paths.
// Copy the small include table to the end so every original code/table offset stays valid.
inline bool includePerk(Bytes &b) {
    if(!t6Script(b))return false;
    const size_t old=word(b,12),count=b[60];
    if(count==255 || old>b.size() || count*4>b.size()-old)return false;
    Bytes table;
    for(size_t i=0;i<count;++i){
        const size_t name=word(b,old+i*4);
        if(name>=b.size() || !std::memchr(b.data()+name,0,b.size()-name))return false;
        if(!std::strcmp(reinterpret_cast<const char*>(b.data()+name),perkPath))return false;
    }
    table.assign(b.begin()+old,b.begin()+old+count*4);
    const uint32_t name=static_cast<uint32_t>(b.size());
    b.insert(b.end(),perkPath,perkPath+sizeof perkPath);
    const uint32_t includes=static_cast<uint32_t>(b.size());
    b.insert(b.end(),table.begin(),table.end());
    b.resize(b.size()+4);putWord(b,b.size()-4,name);
    putWord(b,12,includes);b[60]=static_cast<uint8_t>(count+1);
    return true;
}
// The launcher authenticates this specific 492-byte mod before passing it here.
// Its original init export takes no parameters. T6 uses flag 2 for autoexec.
inline bool preparePerk(Bytes &b) {
    if(!t6Script(b) || b.size()!=492 || word(b,28)!=342 || b[52]!=3 ||
       b[53]!=0 || std::memcmp(b.data()+83,"init",5) || b[352]!=0 || b[353]!=0)return false;
    const uint16_t name=static_cast<uint16_t>(b.size());
    b.insert(b.end(),perkAsset,perkAsset+sizeof perkAsset);
    std::memcpy(b.data()+48,&name,2);
    b[353]=2;
    return true;
}
}
