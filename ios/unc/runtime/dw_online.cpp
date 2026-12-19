#include "win32_shim.h"
#include "dw_guest_socket.h"
#include <set>
#include <thread>
#ifdef BO2_DW_ACCOUNT_SESSION
#include "SteamRuntimeProvider.h"
#endif

#include <chrono>
#include <cstdarg>
#include <map>

extern "C" uint32_t win32_shim_alloc(uint32_t size, uint32_t align);
#ifdef BO2_DW_ACCOUNT_SESSION
extern "C" bool bo2_dw_responder_name(uint32_t ip, char *out, size_t capacity);
extern "C" size_t bo2_dw_responder_addresses(uint32_t *out, size_t capacity);
#endif

namespace {
bo2::net::SocketTable sockets;
std::atomic<uint16_t> fixturePort{0};
#ifdef BO2_DW_ACCOUNT_SESSION
std::atomic<uint64_t> launchAccount{0};
#if defined(BO2_TARGET_MPS)
constexpr uint32_t gameApp = 202990;
#elif defined(BO2_TARGET_ZMS)
constexpr uint32_t gameApp = 212910;
#else
#error Native account transport requires an explicitly supported mode
#endif
uint64_t authorizedAccount() {
    const auto provider = bo2_ios_steam_provider_snapshot();
    if (!provider.context || !provider.isLoggedOn(provider.context) ||
        !provider.ownsApp(provider.context,gameApp) || provider.vacStatus(provider.context,gameApp)!=0) return 0;
    return provider.steamID(provider.context);
}
#endif


// A connection trace for the first minutes of a Steam session, in the run log (not once per ordinal). It records where the
// game dials, what name lookups answer, and how each stream socket's connect ends. No payloads, no account ids, no tickets.
namespace trace {
std::atomic<int64_t> until{0};
std::atomic<int> lines{0};
int64_t now() {
    using namespace std::chrono;
    return duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count();
}
int64_t started = 0;
bool on() { return now() < until.load() && lines.load() < 1200; }
void arm(int seconds) {
    started = now();
    until.store(started + seconds * 1000LL);
    lines.store(0);
}
std::string ip(uint32_t a) {
    char text[20];
    std::snprintf(text, sizeof text, "%u.%u.%u.%u", a >> 24, (a >> 16) & 255, (a >> 8) & 255, a & 255);
    return text;
}
std::string addr(bo2::net::Address a) { return ip(a.ip) + ":" + std::to_string(a.port); }
void say(const char *format, ...) __attribute__((format(printf, 1, 2)));
void say(const char *format, ...) {
    if (lines.fetch_add(1) >= 1200) return;
    char text[400];
    va_list list; va_start(list, format); std::vsnprintf(text, sizeof text, format, list); va_end(list);
    std::fprintf(stderr, "[bo2-net] +%lldms %s\n", (long long)(now() - started), text);
}
// Per stream socket: how many sends and receives were reported, and the last select picture.
struct StreamNote { int sends = 0, receives = 0, blocked = 0; int64_t lastSelect = 0; uint64_t picture = 0; };
std::mutex noteLock;
std::map<uint32_t, StreamNote> notes;
std::set<uint64_t> datagramDestinations, datagramSources;
}

#ifdef BO2_DW_ACCOUNT_SESSION
// A game that started on the built-in network looked its servers up there, once, and keeps those addresses (10.77.x.y).
// After the switch to Steam they are dialled on the native network, where nothing answers. The built-in network told us
// which name each of its addresses stands for (remaining_dlls_impl.cpp), so such an address is replaced by what the native
// network answers for that name. Datagram answers are shown to the game as coming from the address it dialled.
namespace translate {
struct Entry { std::vector<uint32_t> real; int64_t when = 0; bool pending = false; };
std::mutex lock;
std::map<uint32_t, Entry> table;
std::map<uint32_t, uint32_t> backwards;   // native address -> the built-in address the game dialled
// A name lookup can take seconds: the game's thread never waits for it on a datagram. The first datagram is lost (they
// are repeated); a stream connect resolves at once.
bo2::net::Address apply(bo2::net::Address peer, bool mayWait) {
    char name[256];
    if (!bo2_dw_responder_name(peer.ip, name, sizeof name)) return peer;
    const auto now = trace::now();
    std::unique_lock<std::mutex> guard(lock);
    auto &entry = table[peer.ip];
    if (!entry.real.empty() && now - entry.when < 300000) {
        const auto answer = entry.real[0];
        backwards[answer] = peer.ip;
        return {answer, peer.port};
    }
    if (mayWait) {
        guard.unlock();
        const auto ips = sockets.resolveIPv4(name);
        guard.lock();
        auto &fresh = table[peer.ip];
        if (!ips.empty()) { fresh.real = ips; fresh.when = now; backwards[ips[0]] = peer.ip; }
        if (trace::on())
            trace::say("built-in address %s (%s) -> %s", trace::ip(peer.ip).c_str(), name,
                       ips.empty() ? "no native answer" : trace::ip(ips[0]).c_str());
        return ips.empty() ? peer : bo2::net::Address{ips[0], peer.port};
    }
    if (!entry.pending && now - entry.when > 5000) {
        entry.pending = true;
        const std::string text = name;
        const uint32_t key = peer.ip;
        std::thread([text, key]() {
            const auto ips = sockets.resolveIPv4(text);
            std::lock_guard<std::mutex> inner(lock);
            auto &done = table[key];
            done.pending = false; done.when = trace::now();
            if (!ips.empty()) { done.real = ips; backwards[ips[0]] = key; }
            if (trace::on())
                trace::say("built-in address %s (%s) -> %s", trace::ip(key).c_str(), text.c_str(),
                           ips.empty() ? "no native answer" : trace::ip(ips[0]).c_str());
        }).detach();
    }
    return peer;
}
// At the switch: look every built-in address's name up on the native network in the background, so that the game's first
// connect finds the answer ready.
void warm() {
    uint32_t known[64];
    const size_t count = bo2_dw_responder_addresses(known, 64);
    for (size_t i = 0; i < count; ++i) {
        const uint32_t ip = known[i];
        std::thread([ip]() {
            char name[256];
            if (!bo2_dw_responder_name(ip, name, sizeof name)) return;
            const auto ips = sockets.resolveIPv4(name);
            std::lock_guard<std::mutex> inner(lock);
            auto &done = table[ip];
            done.when = trace::now();
            if (!ips.empty()) { done.real = ips; backwards[ips[0]] = ip; }
            if (trace::on())
                trace::say("built-in address %s (%s) -> %s", trace::ip(ip).c_str(), name,
                           ips.empty() ? "no native answer" : trace::ip(ips[0]).c_str());
        }).detach();
    }
}
bo2::net::Address undo(bo2::net::Address source) {
    std::lock_guard<std::mutex> guard(lock);
    const auto it = backwards.find(source.ip);
    return it == backwards.end() ? source : bo2::net::Address{it->second, source.port};
}
}
#endif

bo2::net::Address destination(bo2::net::Address peer, bool mayWait = true) {
    const auto port = fixturePort.load();
    if (port) return bo2::net::Address{INADDR_LOOPBACK, port};
#ifdef BO2_DW_ACCOUNT_SESSION
    return translate::apply(peer, mayWait);
#else
    return peer;
#endif
}

bool validBuffer(uint32_t address, uint32_t size) {
    return size == 0 || (address != 0 && size - 1 <= UINT32_MAX - address);
}

void writeAddress(uint32_t pointer, bo2::net::Address address) {
    for (unsigned i = 0; i < 16; ++i) win32_mem_write8(pointer + i, 0);
    win32_mem_write8(pointer, 2);
    win32_mem_write8(pointer + 2, address.port >> 8);
    win32_mem_write8(pointer + 3, address.port & 255);
    for (unsigned i = 0; i < 4; ++i)
        win32_mem_write8(pointer + 4 + i, address.ip >> (24 - 8 * i));
}

uint32_t transfer(State &state, bool sending, bool datagram = false) {
    const auto handle = win32_arg(state, 0);
    const auto address = win32_arg(state, 1);
    const auto length = win32_arg(state, 2);
    const auto flags = win32_arg(state, 3);
    if (length > INT_MAX || !validBuffer(address, length)) return bo2::net::fail(10014);
    // Preserve datagram boundaries. Fail an oversized allocation as WSAENOBUFS.
    if (length > 4 * 1024 * 1024) return bo2::net::fail(10055);
    const size_t count = length;
    const auto addressPointer = datagram ? win32_arg(state, 4) : 0;
    const auto addressLength = datagram ? win32_arg(state, 5) : 0;
    bo2::net::Address peer{};
    if (addressPointer && sending && !bo2::net::readGuestAddress(
            addressPointer, int32_t(addressLength), peer, win32_mem_read8))
        return UINT32_MAX;
    if (addressPointer && !sending && (!validBuffer(addressPointer, 16) ||
            !validBuffer(addressLength, 4) || int32_t(win32_mem_read32(addressLength)) < 16))
        return bo2::net::fail(10014);
    std::vector<uint8_t> buffer(count);
    if (sending) {
        for (size_t i = 0; i < count; ++i) buffer[i] = win32_mem_read8(address + i);
        if (addressPointer) return sockets.sendTo(handle, buffer.data(), count, flags, destination(peer, false));
        return sockets.send(handle, buffer.data(), count, flags);
    }
    const auto received = datagram ? sockets.recvFrom(handle, buffer.data(), count, flags, peer)
                                   : sockets.recv(handle, buffer.data(), count, flags);
    if (received >= 0 && addressPointer) {
#ifdef BO2_DW_ACCOUNT_SESSION
        if (!fixturePort.load()) peer = translate::undo(peer);
#endif
        writeAddress(addressPointer, peer);
        win32_mem_write32(addressLength, 16);
    }
    for (int64_t i = 0; i < received; ++i) win32_mem_write8(address + i, buffer[i]);
    return received;
}

uint32_t selectGuest(State &state) {
    std::vector<uint32_t> sets[3];
    uint32_t pointers[3];
    for (unsigned i = 0; i < 3; ++i) {
        pointers[i] = win32_arg(state, i + 1);
        if (!pointers[i]) continue;
        if (!validBuffer(pointers[i], 4)) return bo2::net::fail(10014);
        const auto count = win32_mem_read32(pointers[i]);
        if (count > 64) return bo2::net::fail(10022);
        if (!validBuffer(pointers[i], 4 + count * 4)) return bo2::net::fail(10014);
        for (unsigned j = 0; j < count; ++j)
            sets[i].push_back(win32_mem_read32(pointers[i] + 4 + 4 * j));
    }
    int timeout = -1;
    const auto duration = win32_arg(state, 4);
    if (duration) {
        if (!validBuffer(duration, 8)) return bo2::net::fail(10014);
        const int32_t seconds = win32_mem_read32(duration);
        const int32_t micros = win32_mem_read32(duration + 4);
        if (seconds < 0 || micros < 0 || micros >= 1000000) return bo2::net::fail(10022);
        timeout = int(std::min<int64_t>(INT_MAX, int64_t(seconds) * 1000 + (micros + 999) / 1000));
    }
    std::vector<uint32_t> asked[3] = {sets[0], sets[1], sets[2]};
    const int ready = sockets.select(sets[0], sets[1], sets[2], timeout);
    if (trace::on()) {
        // Stream sockets only, and only when the picture changes or every two seconds: one line per change.
        std::set<uint32_t> streams;
        for (auto &list : asked) for (auto id : list) if (sockets.info(id).type == 1) streams.insert(id);
        for (auto id : streams) {
            const auto info = sockets.info(id);
            auto in = [&](unsigned k, const std::vector<uint32_t> &v) { return std::find(v.begin(), v.end(), id) != v.end(); };
            unsigned want = 0, got = 0;
            for (unsigned k = 0; k < 3; ++k) {
                if (in(k, asked[k])) want |= 1u << k;
                if (ready >= 0 && in(k, sets[k])) got |= 1u << k;
            }
            const uint64_t picture = (uint64_t(want) << 40) | (uint64_t(got) << 36) | (uint64_t(info.connecting) << 35) |
                (uint64_t(info.failed) << 34) | (uint64_t(ready < 0) << 33) | (uint64_t(info.rawError & 0xffff) << 8) |
                unsigned(timeout < 0 ? 255 : timeout > 254 ? 254 : timeout);
            std::lock_guard<std::mutex> lock(trace::noteLock);
            auto &note = trace::notes[id];
            const auto now = trace::now();
            if (picture != note.picture || now - note.lastSelect >= 2000) {
                note.picture = picture; note.lastSelect = now;
                trace::say("select s=%u timeout=%dms asked(r/w/e)=%u%u%u ready=%d got(r/w/e)=%u%u%u connecting=%d failed=%d so_error=%d(wsa %d)",
                           id, timeout, want & 1, (want >> 1) & 1, (want >> 2) & 1, ready, got & 1, (got >> 1) & 1, (got >> 2) & 1,
                           int(info.connecting), int(info.failed), info.rawError, info.connectError);
            }
        }
    }
    if (ready < 0) return UINT32_MAX;
    for (unsigned i = 0; i < 3; ++i) {
        if (!pointers[i]) continue;
        win32_mem_write32(pointers[i], sets[i].size());
        for (unsigned j = 0; j < sets[i].size(); ++j)
            win32_mem_write32(pointers[i] + 4 + 4 * j, sets[i][j]);
    }
    return ready;
}

uint32_t resolveGuest(uint32_t namePointer) {
    if (!validBuffer(namePointer, 254)) { bo2::net::fail(10014); return 0; }
    std::string name;
    for (unsigned i = 0; i < 254; ++i) {
        char c = win32_mem_read8(namePointer + i);
        if (!c) break;
        name.push_back(c);
    }
    if (name.empty() || name.size() > 253) { bo2::net::fail(11001); return 0; }
    auto ips = fixturePort.load() ? std::vector<uint32_t>{INADDR_LOOPBACK} : sockets.resolveIPv4(name);
    if (trace::on() && fixturePort.load()) {
        const auto real = sockets.resolveIPv4(name);
        std::string list;
        for (size_t i = 0; i < real.size() && i < 4; ++i) list += (i ? "," : "") + trace::ip(real[i]);
        trace::say("gethostbyname %s: loopback fixture answers 127.0.0.1; the native network would answer %zu address(es) %s",
                   name.c_str(), real.size(), list.c_str());
    }
    if (trace::on()) {
        std::string list;
        for (size_t i = 0; i < ips.size() && i < 4; ++i) list += (i ? "," : "") + trace::ip(ips[i]);
        trace::say("gethostbyname %s -> %zu address(es) %s%s%s", name.c_str(), ips.size(), list.c_str(),
                   ips.empty() ? "wsa error " : "", ips.empty() ? std::to_string(sockets.lastError()).c_str() : "");
    }
    if (ips.empty()) return 0;
    // Winsock keeps one hostent per calling thread, valid until its next lookup.
    static thread_local uint32_t entry = 0;
    if (!entry) entry = win32_shim_alloc(416, 4);
    if (!validBuffer(entry, 416)) { bo2::net::fail(10055); return 0; }
    const auto list = entry + 20, addresses = entry + 88, text = entry + 152;
    win32_mem_write32(entry, text);
    win32_mem_write32(entry + 4, entry + 16);
    win32_mem_write32(entry + 8, 2 | (4u << 16));
    win32_mem_write32(entry + 12, list);
    win32_mem_write32(entry + 16, 0);
    for (unsigned i = 0; i < ips.size(); ++i) {
        win32_mem_write32(list + 4 * i, addresses + 4 * i);
        for (unsigned j = 0; j < 4; ++j)
            win32_mem_write8(addresses + 4 * i + j, ips[i] >> (24 - 8 * j));
    }
    win32_mem_write32(list + 4 * ips.size(), 0);
    for (unsigned i = 0; i <= name.size(); ++i) win32_mem_write8(text + i, name.c_str()[i]);
    return entry;
}
}

// Only call this adapter after selecting native routing for the whole session.
extern "C" bool bo2_dw_set_loopback_fixture(uint16_t port) {
    uint16_t unset = 0;
    return port && fixturePort.compare_exchange_strong(unset, port);
}
#ifdef BO2_DW_ACCOUNT_SESSION
extern "C" bool bo2_dw_enable_account_transport() {
    const auto account=authorizedAccount();
    if (!account) return false;
    sockets.resume();
    launchAccount.store(account);
    trace::arm(240);
    trace::say("trace armed for the Steam session, loopback fixture %s", fixturePort.load() ? "ON (test only)" : "off");
    return true;
}
// Which network the guest's sockets use in a game that started without Steam (see remaining_dlls_impl.cpp).
static std::atomic<bool> routeNative{false};
extern "C" bool bo2_dw_route_native() { return routeNative.load(); }
extern "C" void bo2_dw_set_route_native(bool on) {
    routeNative.store(on);
    if (on) {
        trace::arm(240); trace::say("sockets now use the native network");
#ifdef BO2_DW_ACCOUNT_SESSION
        translate::warm();
#endif
    }
}
extern "C" bool bo2_dw_adopt_datagram(uint32_t id,uint32_t ip,uint16_t port) {
    return sockets.adoptDatagram(id,{ip,port});
}
extern "C" void bo2_dw_stop_account_transport() {
    if (launchAccount.exchange(0)) std::fprintf(stderr,"[bo2-network] account transport stopped\n");
    sockets.stop();
}
#endif

// The caller supplies the actual imported function's stdcall parameter count.
void bo2_dw_online_call(State &state, unsigned ordinal, unsigned argumentCount) {
    using namespace bo2::net;
#ifdef BO2_DW_ACCOUNT_SESSION
    const auto account=launchAccount.load();
    if (!account || authorizedAccount()!=account) {
        {
            static std::atomic<int> refused{0};
            if (refused.fetch_add(1) < 12)
                std::fprintf(stderr,"[bo2-net] ordinal=%u refused: %s\n",ordinal,
                             !account ? "no account transport is enabled" : "the Steam session no longer matches the account");
        }
        bo2_dw_stop_account_transport();
        fail(10050);
        state.gpr.rax.dword = ordinal==52 ? 0u : ordinal==111 ? 10050u : UINT32_MAX;
        win32_stdcall_ret(state,argumentCount);
        return;
    }
#endif
    uint32_t result;
    const bool tracing = trace::on();
    switch (ordinal) {
    case 2:
    case 4: {
        Address peer{};
        if (!readGuestAddress(win32_arg(state, 1), int32_t(win32_arg(state, 2)), peer, win32_mem_read8))
            result = UINT32_MAX;
        else if (ordinal == 2) {
            const auto bound = fixturePort.load() ? Address{INADDR_LOOPBACK, 0} : peer;
            result = sockets.bind(win32_arg(state, 0), bound);
            if (tracing) trace::say("bind s=%u %s asked=%s -> %d", win32_arg(state, 0),
                                    sockets.info(win32_arg(state, 0)).type == 1 ? "stream" : "datagram",
                                    trace::addr(peer).c_str(), int(result));
        } else {
            const auto actual = destination(peer);
            result = sockets.connect(win32_arg(state, 0), actual);
            if (tracing) {
                const bool rewritten = actual.ip != peer.ip || actual.port != peer.port;
                trace::say("connect s=%u game asked %s%s%s -> result %d wsa %d", win32_arg(state, 0), trace::addr(peer).c_str(),
                           rewritten ? ", sent to " : "", rewritten ? trace::addr(actual).c_str() : "",
                           int(result), result == UINT32_MAX ? sockets.lastError() : 0);
            }
        }
        break;
    }
    case 3: {
        const auto handle = win32_arg(state, 0);
        const auto info = tracing ? sockets.info(handle) : bo2::net::SocketTable::Info{};
        result = sockets.close(handle);
        if (tracing && info.known && info.type == 1) {
            trace::say("close s=%u stream connecting=%d failed=%d so_error=%d", handle, int(info.connecting), int(info.failed), info.rawError);
            std::lock_guard<std::mutex> lock(trace::noteLock);
            trace::notes.erase(handle);
        }
        break;
    }
    case 6: {
        const auto pointer = win32_arg(state, 1), length = win32_arg(state, 2);
        Address bound{};
        if (!validBuffer(length, 4) || !validBuffer(pointer, 16) || int32_t(win32_mem_read32(length)) < 16)
            result = fail(10014);
        else if (sockets.localAddress(win32_arg(state, 0), bound) < 0) result = UINT32_MAX;
        else { writeAddress(pointer, bound); win32_mem_write32(length, 16); result = 0; }
        break;
    }
    case 12: {
        const auto pointer = win32_arg(state, 2);
        if (win32_arg(state, 1) != 0x8004667e) result = fail(10045);
        else if (!validBuffer(pointer, 4)) result = fail(10014);
        else result = sockets.nonblocking(win32_arg(state, 0), win32_mem_read32(pointer) != 0);
        break;
    }
    case 16:
    case 19: {
        const auto handle = win32_arg(state, 0), length = win32_arg(state, 2);
        result = transfer(state, ordinal == 19);
        if (tracing) {
            std::lock_guard<std::mutex> lock(trace::noteLock);
            auto &note = trace::notes[handle];
            int &count = ordinal == 19 ? note.sends : note.receives;
            const bool wouldBlock = result == UINT32_MAX && sockets.lastError() == 10035;
            if (wouldBlock ? note.blocked++ < 3 : count++ < 12)
                trace::say("%s s=%u asked %u bytes -> %d%s", ordinal == 19 ? "send" : "recv", handle, length, int(result),
                           result == UINT32_MAX ? (" wsa " + std::to_string(sockets.lastError())).c_str() : "");
        }
        break;
    }
    case 17: result = transfer(state, false, true); break;
    case 18: result = selectGuest(state); break;
    case 20: {
        const auto handle = win32_arg(state, 0), pointer = win32_arg(state, 4);
        Address peer{};
        const bool known = pointer && readGuestAddress(pointer, int32_t(win32_arg(state, 5)), peer, win32_mem_read8);
        result = transfer(state, true, true);
        if (tracing && known) {
            const uint64_t key = uint64_t(peer.ip) << 16 | peer.port;
            std::lock_guard<std::mutex> lock(trace::noteLock);
            if (trace::datagramDestinations.size() < 32 && trace::datagramDestinations.insert(key).second)
                trace::say("sendto s=%u first datagram to %s (%d)", handle, trace::addr(peer).c_str(), int(result));
        }
        break;
    }
    case 21: {
        const auto value = win32_arg(state, 3);
        if (int32_t(win32_arg(state, 4)) < 4 || !validBuffer(value, 4)) result = fail(10014);
        else result = sockets.setOption(win32_arg(state, 0), win32_arg(state, 1),
                                        win32_arg(state, 2), win32_mem_read32(value));
        break;
    }
    case 22: result = sockets.shutdown(win32_arg(state, 0), win32_arg(state, 1)); break;
    case 23: result = sockets.socket(win32_arg(state, 0), win32_arg(state, 1), win32_arg(state, 2)); break;
    case 52: result = resolveGuest(win32_arg(state, 0)); break;
    case 111: result = sockets.lastError(); break;
    case 112: socketLastError = win32_arg(state, 0); result = 0; break;
    default: result = fail(10045); break;
    }
    // Capture one result per operation and outcome. Payloads and account
    // identifiers never enter the transport log.
    static std::atomic<bool> reported[113][2]{};
    const bool failed = ordinal==52 ? result==0 : result==UINT32_MAX;
    if (ordinal < 113 && !reported[ordinal][failed].exchange(true))
        std::fprintf(stderr,"[bo2-network] ordinal=%u failed=%d error=%d\n",
                     ordinal, int(failed), failed ? sockets.lastError() : 0);
    state.gpr.rax.dword = result;
    win32_stdcall_ret(state, argumentCount);
}
