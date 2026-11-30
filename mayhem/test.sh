#!/usr/bin/env bash
#
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass.
#
# Upstream's script tests (SConstruct `test-scripts`): compile every Examples/*.nsi and
# Source/Tests/*.nsi with the normally-built makensis and require success — here also that the
# installer written is a PE with the NSIS header signature. Plus known-answer checks of the
# preprocessor (!define /math, /intfmt, !searchparse, !if) and of rejected syntax. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}


MK="$SRC/build/urelease/makensis/makensis"
[ -x "$MK" ] || { echo "missing $MK — build.sh must build it" >&2; emit_ctrf makensis-scripts 0 1; exit 1; }
export NSISDIR="$SRC/build/nsisdir"   # laid out by build.sh
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS $1"; }
bad() { fail=$((fail+1)); echo "FAIL $1"; [ -f "$W/log" ] && tail -5 "$W/log"; }

# 1) upstream test scripts: compile; output must be an NSIS installer (MZ + NullsoftInst)
for nsi in Examples/*.nsi Source/Tests/*.nsi; do
  case "$nsi" in Examples/AppGen.nsi|Examples/makensis.nsi) continue ;; esac
  rm -f "$W/out.exe"
  if [ "$nsi" = Source/Tests/preprocessor.nsi ]; then
    # a pure preprocessor self-test (asserts via !error); it writes no installer
    if "$MK" -V4 -NOCONFIG "$nsi" > "$W/log" 2>&1 && grep -q 'Completed tests' "$W/log"; then ok "$nsi"; else bad "$nsi"; fi
    continue
  fi
  if "$MK" -V2 -NOCONFIG "$nsi" "-XOutFile $W/out.exe" > "$W/log" 2>&1 \
     && [ "$(head -c 2 "$W/out.exe" 2>/dev/null)" = "MZ" ] && grep -aq NullsoftInst "$W/out.exe"; then
    ok "$nsi"
  else
    bad "$nsi"
  fi
done

# 2) preprocessor known answers
cat > "$W/pp.nsi" <<'NSI'
Unicode true
OutFile "pp.exe"
!define /math A 6 * 7
!define /math B 0x10 << 2
!define /intfmt H "%04X" 48879
!searchparse "makensis version 3.11 build" "version " MAJ "." MIN " build"
!if ${A} > 40
!define CMP big
!else
!define CMP small
!endif
!echo "R:${A}:${B}:${H}:${MAJ}:${MIN}:${CMP}"
Section
SectionEnd
NSI
if (cd "$W" && "$MK" -V4 -NOCONFIG pp.nsi > "$W/log" 2>&1) && grep -q 'R:42:64:BEEF:3:11:big' "$W/log"; then
  ok preprocessor-known-answer
else
  bad preprocessor-known-answer
fi

# 3) an invalid command is rejected with a diagnostic and a non-zero exit
printf 'OutFile "x.exe"\nNoSuchCommand foo\nSection\nSectionEnd\n' > "$W/bad.nsi"
if (cd "$W" && ! "$MK" -V2 -NOCONFIG bad.nsi > "$W/log" 2>&1) && grep -q 'Invalid command: "NoSuchCommand"' "$W/log"; then
  ok invalid-command-rejected
else
  bad invalid-command-rejected
fi

emit_ctrf makensis-scripts "$pass" "$fail"
