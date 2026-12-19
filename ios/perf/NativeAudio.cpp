// Guest ABI adapters for the user's native Multiplayer mixer and resamplers.
#include "win32_shim.h"
#include <cstdint>
#include <cstring>

extern "C" {
void snd_lerp4_mix(float*, float*, const float*, float*, float*, uint32_t);
uint32_t SND_ResampleStereoLinear(void*, const int16_t*, float, float*, float*, uint32_t,
                                int16_t*, int16_t*, int16_t*, float*, float*, float*, float*);
void snd_stream_resample_mono(void*, const int16_t*, float, float*, float*, uint32_t,
                             int16_t*, int16_t*, int16_t*, float*, float*, float*, float*);
}

namespace {
template <class T> T* guestPointer(State& state, unsigned index) {
    return reinterpret_cast<T*>(win32_guest_ptr(win32_arg(state, index)));
}

float guestFloat(State& state, unsigned index) {
    const uint32_t bits = win32_arg(state, index);
    float value;
    memcpy(&value, &bits, sizeof(value));
    return value;
}

template <class Function> auto resample(State& state, Function function) {
    return function(guestPointer<void>(state, 0), guestPointer<const int16_t>(state, 1),
                    guestFloat(state, 2), guestPointer<float>(state, 3), guestPointer<float>(state, 4),
                    win32_arg(state, 5), guestPointer<int16_t>(state, 6), guestPointer<int16_t>(state, 7),
                    guestPointer<int16_t>(state, 8), guestPointer<float>(state, 9), guestPointer<float>(state, 10),
                    guestPointer<float>(state, 11), guestPointer<float>(state, 12));
}
}

extern "C" void* bo2_hs_snd_lerp4_mix(State* state, uint32_t, void* memory) {
    const uint32_t count = win32_arg(*state, 5);
    const uint32_t end = win32_arg(*state, 4) + 16 * (count >> 2);
    snd_lerp4_mix(guestPointer<float>(*state, 0), guestPointer<float>(*state, 1),
                  guestPointer<const float>(*state, 2), guestPointer<float>(*state, 3),
                  guestPointer<float>(*state, 4), count);
    state->gpr.rax.dword = end;
    win32_cdecl_ret(*state);
    return memory;
}

extern "C" void* bo2_hs_snd_resample_stereo(State* state, uint32_t, void* memory) {
    state->gpr.rax.dword = resample(*state, SND_ResampleStereoLinear);
    win32_cdecl_ret(*state);
    return memory;
}

extern "C" void* bo2_hs_snd_resample_mono(State* state, uint32_t, void* memory) {
    resample(*state, snd_stream_resample_mono);
    win32_cdecl_ret(*state);
    return memory;
}
