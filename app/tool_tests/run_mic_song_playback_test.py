#!/usr/bin/env python3
"""Build/run the device-free production Song playback regression on macOS."""
import argparse
import platform
from pathlib import Path
import subprocess
import tempfile
import hashlib

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--build-dir", type=Path)
parser.add_argument("--case", choices=["all", "manual", "song", "loop", "startup", "state",
    "capacity", "concurrent", "mixed", "tails", "mixer", "song-mixer", "graph", "controls", "released",
    "stopped", "fade", "restart", "cell-commands"], default="all")
parser.add_argument("--test", choices=["mic_song_playback_test", "section_navigation_stress_test", "section_resize_native_test", "offline_render_test"],
                    default="mic_song_playback_test")
parser.add_argument("--sanitize", choices=["none", "address", "thread"], default="none")
args = parser.parse_args()
if platform.system() != "Darwin":
    parser.error("this host build currently requires macOS/Xcode")
if args.test == "mic_song_playback_test" and args.case not in ("all", "manual"):
    parser.error("the mic playback test supports only all/manual cases")
if args.test == "offline_render_test" and args.case != "all":
    parser.error("the offline render test supports only the all case")
if args.test == "section_navigation_stress_test" and args.case == "manual":
    parser.error("use all or a named stress case")
app = Path(__file__).resolve().parents[1]
fork = app / "native/sunvox_lib"
build = args.build_dir or Path(tempfile.mkdtemp(prefix="hp-song-playback-build."))
build.mkdir(parents=True, exist_ok=True)
build = build.resolve()
# The production callback's boundary hooks are mobile-only. Enable those exact
# blocks in this host object without changing the vendored source or platform.
callback = fork / "lib_sunvox/sunvox_engine_audio_callback.cpp"
host_callback = build / callback.name
text = callback.read_text().replace(
    "#if defined(OS_IOS) || defined(OS_ANDROID)", "#if 1 // mobile hooks in host regression")
if not host_callback.exists() or host_callback.read_text() != text:
    host_callback.write_text(text)
makefile = (fork / "sunvox_lib/make/Makefile").read_text()
makefile = makefile.replace("ROOT = ../../", f"ROOT = {fork}/")
makefile = makefile.replace("../main/sunvox_lib.cpp", str(fork / "sunvox_lib/main/sunvox_lib.cpp"))
makefile += f"\nsunvox_engine_audio_callback.o: {host_callback}\n"
makefile += f"\t$(CXX) $(FINAL_CFLAGS) -c {host_callback} -o $@\n"
if not (build / "Makefile").exists() or (build / "Makefile").read_text() != makefile:
    (build / "Makefile").write_text(makefile)
with (build / "engine-build.log").open("w") as log:
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    layout = hashlib.sha256((fork / "lib_sunvox/sunvox_engine.h").read_bytes() + args.sanitize.encode()).hexdigest()
    stamp = build / ".engine-layout.sha256"
    if not stamp.exists() or stamp.read_text() != layout:
        subprocess.run(["make", "clean"], cwd=build, stdout=log, stderr=subprocess.STDOUT, check=True)
    instrument = [] if args.sanitize == "none" else [f"-fsanitize={args.sanitize}", "-fno-omit-frame-pointer"]
    make_args = ["make", "-j8", "TARGET_OS=macos", f"TARGET_ARCH={platform.machine()}",
                    f"MACOS_SDK={sdk}", "MAKE_STATIC_LIB=true", "LIBTOOL=xcrun libtool",
                    "LIBTOOL_FLAGS=-static"]
    if instrument: make_args.append("CFLAGS=-g " + " ".join(instrument))
    subprocess.run(make_args, cwd=build,
                   stdout=log, stderr=subprocess.STDOUT, check=True)
    stamp.write_text(layout)
binary = build / args.test.replace("_", "-")
command = ["clang++", "-std=c++17", "-O1", "-g", "-DNATIVE_LOG_LEVEL=0"] + instrument + [
           "-I" + str(fork / "sunvox_lib/headers"), "-x", "objective-c++",
           str(app / "tool_tests" / (args.test + ".cpp")),
           str(app / "native/table.mm"), str(app / "native/sample_bank.mm"),
           "-x", "none", str(build / "sunvox.a"), "-Wl,-dead_strip",
           "-Wl,-undefined,dynamic_lookup", "-framework", "Foundation", "-framework",
           "AudioToolbox", "-framework", "CoreAudio", "-framework", "Accelerate",
           "-o", str(binary)]
if args.test == "section_resize_native_test":
    command.insert(command.index("-x", command.index(str(app / "native/sample_bank.mm"))),
                   str(app / "native/undo_redo.mm"))
if args.test == "offline_render_test":
    encoder = build / "offline_miniaudio.o"
    subprocess.run(["clang++", "-std=c++17", "-O1", *instrument, "-DMA_NO_DEVICE_IO",
                    "-DMA_NO_RESOURCE_MANAGER", "-DMA_NO_ENGINE", "-x", "objective-c++",
                    "-c", str(app / "native/miniaudio_impl.mm"), "-o", str(encoder)], check=True)
    command.insert(command.index(str(build / "sunvox.a")), str(encoder))
subprocess.run(command, check=True)
print(f"Build artifacts: {build}", flush=True)
subprocess.run([str(binary)] + ([] if args.case == "all" else [args.case]), check=True)
