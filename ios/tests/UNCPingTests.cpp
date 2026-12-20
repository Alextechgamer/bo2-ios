#include "../UNCPing.h"
#include <cassert>
#include <cstring>
#include <string>

int main() {
    bo2unc::PingStats s;
    char line[256];
    const int64_t t=1000000000;
    // No line before a full window, and the first call only starts the window.
    assert(!s.report(t,line,sizeof line));
    assert(!s.report(t+4999999,line,sizeof line));
    // A probe is due at once, then not again inside the window.
    assert(s.probeDue(t));
    assert(!s.probeDue(t+1000000));
    const uint32_t nonce=s.nonce();
    s.probeReply(nonce+1,t+10000);            // a stale or foreign nonce is ignored
    s.probeReply(nonce,t+42000);              // 42 ms on the wire
    s.probeReply(nonce,t+90000);              // a duplicate reply does not change it
    // Two datagrams: 3 ms and 9 ms in the socket, 50 ms apart; the game answers 20 ms after reading the first.
    s.poll(t+100000);
    s.received(t+97000,t+100000);
    s.poll(t+160000);
    s.received(t+147000,t+156000);
    s.sent(t+120000+0);                       // answers the first read (unanswered since t+100000)
    s.sent(t+130000);                         // nothing unanswered: counted as sent only
    assert(s.report(t+5000000,line,sizeof line));
    const std::string text=line;
    assert(text.find("rtt=42.0 probes=1/1")!=std::string::npos);
    assert(text.find("queue avg=6.0 max=9.0")!=std::string::npos);
    assert(text.find("turn avg=20.0 max=20.0")!=std::string::npos);
    assert(text.find("pollgap=60.0")!=std::string::npos);
    assert(text.find("hostgap=50.0")!=std::string::npos);
    assert(text.find("recv=2 sent=2")!=std::string::npos);
    // The next window starts empty: an unanswered probe reads as none, and a new probe is due.
    assert(s.probeDue(t+5000000));
    assert(s.report(t+10000000,line,sizeof line));
    assert(std::string(line).find("rtt=none probes=0/1")!=std::string::npos);
    assert(std::string(line).find("recv=0 sent=0")!=std::string::npos);
    // A reply that arrives before its send time on a skewed clock never goes negative.
    assert(s.probeDue(t+10000000));
    s.probeReply(s.nonce(),t+9000000);
    assert(s.report(t+15000000,line,sizeof line));
    assert(std::string(line).find("rtt=0.0 probes=1/1")!=std::string::npos);
    s.reset();
    assert(!s.report(t,line,sizeof line));
    puts("UNCPingTests PASS");
}
