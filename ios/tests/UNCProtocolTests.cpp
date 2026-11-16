#include "UNCProtocol.h"
#include <cassert>
#include <cstdio>
using namespace bo2unc;
int main(){
    assert(listRequest("-","mp","own-id")=="T6IX1 list - * * mp own-id ios");
    assert(!listRequest("bad\ncookie","mp","own-id"));
    assert(joinRequest("cookie","ABC123",false,"own-id")=="T6IX1 join cookie ABC123 direct own-id");
    assert(joinRequest("cookie","ABC123",true,"own-id","1234")=="T6IX1 join cookie ABC123 relay own-id 1234");
    assert(!joinRequest("cookie","too-long-id",false,"own-id"));
    assert(!decode("T6IX1 "));assert(!decode(std::string(1401,'a')));
    assert(!decode(std::string("T6IX1 cookie a\0b",16)));
    assert(!decode("T6IX1 joinok  ABC123 0 1234 match direct"));
    auto reply=decode("T6IX1 joinok ABC123 0 28960 match direct\n\\mm\\mmrev\\");
    assert(reply);auto target=route(*reply,"ABC123","192.0.2.1");
    assert(target && target->ip=="192.0.2.1" && target->port==28960 && !target->relay && !target->lobby);
    assert(!route(*reply,"OTHER","192.0.2.1"));
    assert(!route(*decode("T6IX1 joinok ABC123 192.0.2.2 65536 match direct"),"ABC123","192.0.2.1"));
    assert(!route(*decode("T6IX1 joinok ABC123 192.0.2.2 28960 match direct\n\\mods\\mods\\1"),"ABC123","192.0.2.1"));
    assert(!route(*decode("T6IX1 joinok ABC123 192.0.2.2 28960 match direct\n\\mmrev\\1234"),"ABC123","192.0.2.1"));
    auto directory=decode("T6IX1 servers 1 1 1\nABC123 - \\hostname\\Test lobby\\protocol\\2091\\netfieldchk\\71093125\\mode\\mp\n");
    assert(directory);auto rows=page(*directory);
    assert(rows && rows->servers.size()==1 && rows->servers[0].info.at("hostname")=="Test lobby");
    assert(!page(*decode("T6IX1 servers 2 1 0\n")));
    assert(!page(*decode("T6IX1 servers 1 33 0\n")));
    assert(!page(*decode("T6IX1 servers 1 1 1\nABC123 - \\mode\\mp\\mode\\zm")));
    assert(page(*decode("T6IX1 servers 1 1 0\n")));
    puts("UNC wire codec: PASS");
}
