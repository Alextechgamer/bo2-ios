#!/usr/bin/env python3
"""Translate ahead of time the code blocks the game would otherwise run through the Unicorn interpreter.

  interp_lift.py <root> <mps|zms> <address list> <work folder>

Idea and tool: adrbn/bo2-mac (commits a578881 and e360a0f, tools/steam/interp_lift.sh), adapted to this build folder.
The address lists (ios/interp_vas_<mode>.txt) are plain code addresses of the game executable, collected from play
sessions; nothing is copied from the game. Each address is lifted on its own from YOUR unpacked executable with the
conversion tree's tools/lift_extra.py, compiled for the phone and joined into one object that link_mode.py adds to the
framework. An address the folded objects already define is left to them. A call to a function the framework lacks goes
through the runtime's dispatcher (translated if it is, interpreter if not); an address that fails to lift stays
interpreted. Nothing in <root>/conversion is changed.

Writes <work>/interp-lifted-<mode>.o and <work>/interp_lifted_vas.inc (BO2_EXTRA_LIFTED lines that win32_runtime.cpp reads
twice under -DBO2_INTERP_LIFTED, as it does for its own extra_lifted_vas files).
"""
import glob
import os
import re
import subprocess
import sys

root, mode, vafile, work = os.path.abspath(sys.argv[1]), sys.argv[2], sys.argv[3], os.path.abspath(sys.argv[4])
tc = root + "/tc"
llvm = tc + "/llvm@17/bin"
os.makedirs(work, exist_ok=True)
env = dict(os.environ, BO2_TOOLCHAIN=tc, BO2_TARGET=mode, LLVM17=tc + "/llvm@17", BOOT_WORKDIR=work,
           REMILL_SEMANTICS_DIR=tc + "/remill/build/lib/Arch/X86/Runtime", LIFT_PISTE_ENTIERE="1",
           BO2_INLINE_FLAGS="1", BO2_INLINE_TRIV="1", BO2_INLINE_READS="1", BO2_INLINE_WRITES="1")

vas = []
for line in open(vafile):
    m = re.match(r"\s*(?:0[xX])?([0-9a-fA-F]+)\s*(?:#.*)?$", line)
    if m:
        vas.append(m.group(1).lower().lstrip("0") or "0")
vas = sorted(set(vas), key=lambda v: int(v, 16))

# Symbols the framework already defines: the folded slices and the stub object of this mode.
objs = sorted(glob.glob(f"{root}/conversion/boot_cache/{mode}/batch_*.ios.o")) + [f"{root}/conversion/boot_cache/{mode}/stubs.ios.o"]
have = set()
for i in range(0, len(objs), 60):
    out = subprocess.run([llvm + "/llvm-nm", "--defined-only", "-g", "-j"] + objs[i:i + 60], capture_output=True, text=True).stdout
    have |= {l[5:] for l in out.split() if l.startswith("_sub_")}
todo = [v for v in vas if v not in have]
print(f"{mode}: {len(vas)} addresses listed, {len(vas) - len(todo)} already defined, {len(todo)} to translate", flush=True)
if not todo:
    sys.exit(0)

# One process for the lift: lift_extra changes folder and imports the conversion tree's boot module.
code = ("import sys; root=sys.argv[1]; sys.path[:0]=[root+'/conversion/tools', root+'/tc/python']; "
        "import boot_ios_private as boot; sys.modules['boot']=boot; import lift_extra; lift_extra.WORKDIR=sys.argv[2]; "
        "d=lift_extra.lift(sys.argv[3:], patch_thunks=True); "
        "open(sys.argv[2]+'/lifted.txt','w').write(''.join(f'{v:x}\\n' for v,_ in d))")
r = subprocess.run([sys.executable, "-c", code, root, work] + todo, env=env, capture_output=True, text=True, cwd=root + "/conversion")
open(work + "/lift.log", "w").write(r.stdout + r.stderr)
lifted_file = work + "/lifted.txt"
lifted = [l.strip() for l in open(lifted_file)] if os.path.exists(lifted_file) else []
if not lifted:
    sys.exit("interp_lift: nothing was translated, see " + work + "/lift.log")

parts = []
for v in lifted:
    o = f"{work}/{v}.o"
    subprocess.run(["xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios16.0", "-Wno-override-module", "-O2", "-c", "-x", "ir",
                    f"{work}/func_{v}.bc.fixed", "-o", o], check=True)
    parts.append(o)
und = set()
for i in range(0, len(parts), 60):
    und |= {l[5:] for l in subprocess.run([llvm + "/llvm-nm", "-u", "-j"] + parts[i:i + 60], capture_output=True, text=True).stdout.split()
            if l.startswith("_sub_")}
calls = sorted(und - have - set(lifted))
with open(work + "/calls.cpp", "w") as f:
    f.write('#include <cstdint>\nstruct State; extern "C" void* __remill_function_call(State&, uint32_t, void*);\n')
    for v in calls:
        f.write(f'extern "C" [[gnu::weak]] void* sub_{v}(State* s, uint32_t pc, void* m) {{ return __remill_function_call(*s, pc, m); }}\n')
subprocess.run(["xcrun", "--sdk", "iphoneos", "clang++", "-target", "arm64-apple-ios16.0", "-c", "-O2", "-std=c++17",
                "-fno-optimize-sibling-calls", work + "/calls.cpp", "-o", work + "/calls.o"], check=True)
final = f"{work}/interp-lifted-{mode}.o"
subprocess.run(["xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios16.0", "-r", "-nostdlib", "-o", final] + parts + [work + "/calls.o"],
               check=True)
with open(work + "/interp_lifted_vas.inc", "w") as f:
    f.write(f"// {mode}: addresses translated ahead of time by ios/interp_lift.py (generated)\n")
    for v in sorted(lifted, key=lambda x: int(x, 16)):
        f.write(f"BO2_EXTRA_LIFTED({v})\n")
missed = " ".join(sorted(set(todo) - set(lifted))) or "none"
print(f"{mode}: {len(lifted)}/{len(todo)} translated and joined ({len(calls)} callees through the dispatcher); not translated: {missed}", flush=True)
