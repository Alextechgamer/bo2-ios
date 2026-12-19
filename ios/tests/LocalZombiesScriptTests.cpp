#include "../LocalZombiesScript.h"
#include <cassert>
#include <fstream>
#include <iterator>

int main(int argc,char **argv) {
    using namespace bo2local;
    Bytes base(100);
    const uint8_t prefix[]={0x80,'G','S','C',13,10,0,6};
    std::memcpy(base.data(),prefix,sizeof prefix);
    std::memcpy(base.data()+64,"original",9);
    base[60]=1;putWord(base,12,80);putWord(base,80,64);
    auto changed=base;
    assert(includePerk(changed) && changed[60]==2);
    auto table=word(changed,12);
    assert(word(changed,table)==64 && !std::strcmp(reinterpret_cast<char*>(changed.data()+word(changed,table+4)),perkPath));
    for(size_t i=0;i<base.size();++i)if(i<12 || (i>=16 && i!=60))assert(changed[i]==base[i]);
    assert(!includePerk(changed));
    putWord(base,12,99);assert(!includePerk(base));
    Bytes empty;assert(!includePerk(empty) && !preparePerk(empty));
    if(argc==2){
        std::ifstream f(argv[1],std::ios::binary);
        Bytes original{std::istreambuf_iterator<char>(f),std::istreambuf_iterator<char>()};
        auto addon=original;assert(preparePerk(addon));
        assert(addon[353]==2 && addon[352]==0);
        for(size_t i=0;i<original.size();++i)if(i!=48 && i!=49 && i!=353)assert(original[i]==addon[i]);
    }
    std::puts("Local Zombies additive script tables: PASS");
}
