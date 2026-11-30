#!/usr/bin/env bash
#
# mayhem/build.sh — build makensis + GenPat fuzz targets and the test makensis.
#
# 1) makensis (upstream SCons, DEBUG=yes -> build/udebug) with $SANITIZER_FLAGS $DEBUG_FLAGS.
# 2) One file-input target per entry point: mayhem/nsis_fuzz/driver.cc + makensis's own objects,
#    with makenssi.o's main() renamed to makensis_main by objcopy (build plumbing; the code is
#    unchanged). GenPat (Contrib/VPatch, not built by SCons on Linux) is compiled the same way.
# 3) The test makensis with the project's normal flags (SCons DEBUG=no -> build/urelease).
# 0) $NSISDIR: the Win32 installer stubs, plugins, UIs and RegTool are cross-built from this
#    checkout by upstream's own SCons with mingw-w64 (x86 and amd64), and installed with this
#    checkout's Include/, Contrib data and language files into build/nsisdir.
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
: "${OBJCOPY:=objcopy}"
: "${STANDALONE_FUZZ_MAIN:=/opt/mayhem/StandaloneFuzzTargetMain.c}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

# Three UBSan checks are relaxed for the fuzz build; ASan and the rest of UBSan stay on and halting:
#  - null, object-size: upstream's FIELD_OFFSET (Source/Platform.h) is the `&((T*)0)->f` offsetof
#    idiom, used by IMAGE_FIRST_SECTION on every PE makensis reads (its own stubs and plugins at
#    start-up), so it fired on every input. A real NULL dereference still faults (ASan SEGV).
#  - alignment: makensis reads and writes packed Win32 PE/resource/icon structures and wchar_t
#    strings at byte offsets throughout (util.cpp, script.cpp, icon.cpp, BinInterop.cpp) — benign
#    on x86, and it fired on every seed of every target.
FUZZ_SAN="$SANITIZER_FLAGS"
[ -z "$FUZZ_SAN" ] || FUZZ_SAN="$FUZZ_SAN -fno-sanitize=null,object-size,alignment"

cd "$SRC"
OUT="$SRC/mayhem/out"
mkdir -p "$OUT"
SKIP="SKIPSTUBS=all SKIPPLUGINS=all SKIPUTILS=all SKIPMISC=all SKIPDOC=all NSIS_CONFIG_CONST_DATA_PATH=no STRIP=no"

# 0) $NSISDIR for both builds: build/nsisdir (gitignored), upstream's own `install` layout
#    (NSIS_CONFIG_CONST_DATA_PATH=no: Stubs/ Plugins/ Bin/ Contrib/ Include/ under PREFIX). The Win32
#    parts are built with the project's normal flags by the mingw-w64 cross compilers (apt); native
#    utils that need wxWidgets or a Win32 zlib, and the docs, are skipped (nothing here reads them).
D="$SRC/build/nsisdir"
rm -rf "$D"
W32_SKIP='SKIPUTILS=MakeLangId,Makensisw,NSIS Menu,SubStart,VPatch/Source/GenPat,zip2exe'
# shellcheck disable=SC2086
env -u CFLAGS -u CXXFLAGS -u LDFLAGS scons -j"$MAYHEM_JOBS" "$W32_SKIP" SKIPDOC=all \
  NSIS_CONFIG_CONST_DATA_PATH=no STRIP=no XGCC_W32_PREFIX=i686-w64-mingw32- PREFIX="$D" install
# shellcheck disable=SC2086
env -u CFLAGS -u CXXFLAGS -u LDFLAGS scons -j"$MAYHEM_JOBS" "$W32_SKIP" SKIPDOC=all \
  NSIS_CONFIG_CONST_DATA_PATH=no STRIP=no TARGET_ARCH=amd64 XGCC_W32_PREFIX=x86_64-w64-mingw32- \
  PREFIX="$D" install-stubs install-plugins install-utils

# 1) sanitized makensis
# shellcheck disable=SC2086
scons -j"$MAYHEM_JOBS" $SKIP DEBUG=yes CC="$CC" CXX="$CXX" \
  APPEND_CCFLAGS="-O1 $FUZZ_SAN $DEBUG_FLAGS" APPEND_LINKFLAGS="$FUZZ_SAN" \
  build/udebug/makensis/makensis

# 2) drivers
$CXX $FUZZ_SAN $DEBUG_FLAGS -c mayhem/lsan_off.cc -o "$OUT/lsan_off.o"
OBJDIR=build/udebug/makensis
mapfile -t MK_OBJS < <(find "$OBJDIR" -name '*.o' ! -name makenssi.o | sort)
"$OBJCOPY" --redefine-sym main=makensis_main "$OBJDIR/makenssi.o" "$OUT/makenssi_lib.o"

drv() { # <target> <mode> <input file name> <tool main> <objects...>
  local target="$1" mode="$2" name="$3" toolmain="$4"; shift 4
  $CXX $FUZZ_SAN $DEBUG_FLAGS -O1 \
    -DFUZZ_MODE="\"$mode\"" -DFUZZ_INPUT_NAME="\"$name\"" -DFUZZ_TOOL_MAIN="$toolmain" \
    -DFUZZ_SCRIPTS="\"$SRC/mayhem/nsis_fuzz\"" -DFUZZ_NSISDIR="\"$D\"" \
    -c mayhem/nsis_fuzz/driver.cc -o "$OUT/driver_$target.o"
  $CXX $FUZZ_SAN $DEBUG_FLAGS "$OUT/driver_$target.o" "$@" "$OUT/lsan_off.o" \
    -lz -lpthread -o "$OUT/$target"
}
for t in script:in.nsi icon:in.ico changeui:in.exe plugin:fz.dll nlf:in.nlf version:in.dll bitmap:in.bmp text:in.txt; do
  mode="${t%%:*}"
  drv "makensis_$mode" "$mode" "${t#*:}" makensis_main "$OUT/makenssi_lib.o" "${MK_OBJS[@]}"
done

GP=Contrib/VPatch/Source/GenPat
GP_OBJS=()
for f in "$GP"/*.cpp "$GP"/md5.c; do
  b=$(basename "$f"); o="$OUT/genpat_${b%.*}.o"
  case "$f" in *.c) $CC $FUZZ_SAN $DEBUG_FLAGS -O1 -c "$f" -o "$o" ;;
               *)   $CXX $FUZZ_SAN $DEBUG_FLAGS -O1 -c "$f" -o "$o" ;; esac
  GP_OBJS+=("$o")
done
"$OBJCOPY" --redefine-sym main=genpat_main "$OUT/genpat_main.o" "$OUT/genpat_main_lib.o"
GP_LINK=()
for o in "${GP_OBJS[@]}"; do [ "$o" = "$OUT/genpat_main.o" ] || GP_LINK+=("$o"); done
drv genpat genpat o.pat genpat_main "$OUT/genpat_main_lib.o" "${GP_LINK[@]}"

# Installer-stub decompressors (libFuzzer): the EXEHEAD builds of the zlib/bzip2/LZMA decoders,
# compiled as upstream's Source/Tests/SConscript compiles them for its decompress tests.
DC_I="-ISource -Ibuild/udebug/config -DNSISCALL= -DCOMPRESS_MF_BT"
DC_F="$FUZZ_SAN $DEBUG_FLAGS -O1 -fsanitize=fuzzer-no-link"
DC_OBJS=()
for f in zlib/INFBLOCK.C bzip2/bzlib.c bzip2/decompress.c; do
  o="$OUT/dc_$(basename "${f%.*}").o"
  $CC $DC_F -x c $DC_I -DEXEHEAD -DNSIS_COMPRESS_USE_ZLIB -c "Source/$f" -o "$o"; DC_OBJS+=("$o")
done
for f in 7zip/LZMADecode.c bzip2/huffman.c; do
  o="$OUT/dc_$(basename "${f%.*}").o"
  $CC $DC_F $DC_I -c "Source/$f" -o "$o"; DC_OBJS+=("$o")
done
$CXX $DC_F $DC_I -c mayhem/nsis_fuzz/fuzz_decompress.cc -o "$OUT/fuzz_decompress.o"
$CC $FUZZ_SAN $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$OUT/standalone_main.o"
$CXX $FUZZ_SAN $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$OUT/fuzz_decompress.o" "${DC_OBJS[@]}" "$OUT/lsan_off.o" \
  -o "$OUT/fuzz_decompress"
$CXX $FUZZ_SAN $DEBUG_FLAGS "$OUT/standalone_main.o" "$OUT/fuzz_decompress.o" "${DC_OBJS[@]}" "$OUT/lsan_off.o" \
  -o "$OUT/fuzz_decompress-standalone"

# 3) test makensis, normal flags
# shellcheck disable=SC2086
env -u CFLAGS -u CXXFLAGS -u LDFLAGS scons -j"$MAYHEM_JOBS" $SKIP DEBUG=no CC="$CC" CXX="$CXX" \
  APPEND_CCFLAGS="$COVERAGE_FLAGS" APPEND_LINKFLAGS="$COVERAGE_FLAGS" \
  build/urelease/makensis/makensis
