// File-input driver for makensis (and GenPat): one input file -> one run of the real CLI.
//
// makensis/GenPat are compiled unchanged with -Dmain=<tool>_main; this object supplies the real
// main(). Every run copies the input into a fresh scratch directory under a fixed name, makes that
// directory the cwd and $TMPDIR, and removes it at exit, so files an input writes (!appendfile,
// !writefile-style output, !packhdr, relative !delfile/!include targets) never reach a later run.
// For the "script" mode the copied input IS the .nsi script. For every other mode a fixed wrapper
// script (mayhem/nsis_fuzz/<mode>.nsi) that loads it is compiled, so the run reaches one file-format
// parser (icon, PE resources, plugin exports, NLF, version info, bitmap). Output goes to /dev/null.
//
// makensis's temp files use a hardcoded "/tmp/makensisXXXXXX" template (util.cpp
// create_tempfile_path, e.g. for !tempfile); mkstemp() is wrapped to record each one so it is
// removed at exit as well.
//
// system() is mocked (libc environment mock, not a change to makensis): scripts can run commands
// with !system/!execute/!makensis/!finalize, and a fuzzer-generated command line must neither
// touch the host nor make a result depend on anything but the input.
#include <errno.h>
#include <ftw.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <string>
#include <vector>

#ifndef FUZZ_TOOL_MAIN
#error "define FUZZ_TOOL_MAIN"
#endif
#ifndef FUZZ_MODE
#error "define FUZZ_MODE"
#endif

extern "C" int FUZZ_TOOL_MAIN(int argc, char **argv);  // the tool's main(), renamed by objcopy

// makensis replaces the unsized global operator new/delete (Source/util.cpp) but not the C++14
// sized deletes. The standard's default sized delete just calls the unsized one; ASan's runtime
// instead supplies its own sized delete, which then frees makensis's malloc() blocks and reports
// a false alloc-dealloc-mismatch on every run. Restore the standard default behavior.
void operator delete(void *p, size_t) noexcept { operator delete(p); }
void operator delete[](void *p, size_t) noexcept { operator delete[](p); }

extern "C" int system(const char *cmd) { return cmd ? 0 : 1; }

static int rm_cb(const char *p, const struct stat *, int, struct FTW *) { return remove(p); }

// Scratch dir and /tmp temp files of this run; removed at exit too, since both tools exit() on
// some errors.
static std::string g_dir;
static std::vector<std::string> g_tmpfiles;
extern "C" int mkstemp(char *tmpl) {
  int fd = mkostemp(tmpl, 0);
  if (fd != -1) g_tmpfiles.push_back(tmpl);
  return fd;
}
static void cleanup() {
  for (auto &f : g_tmpfiles) remove(f.c_str());
  g_tmpfiles.clear();
  if (!g_dir.empty()) {
    if (chdir("/") != 0) {}
    nftw(g_dir.c_str(), rm_cb, 8, FTW_DEPTH | FTW_PHYS);
  }
  g_dir.clear();
}

static bool copy_file(const char *from, const std::string &to) {
  FILE *in = fopen(from, "rb");
  if (!in) return false;
  FILE *out = fopen(to.c_str(), "wb");
  if (!out) { fclose(in); return false; }
  char buf[65536];
  size_t n;
  while ((n = fread(buf, 1, sizeof buf, in)) > 0) fwrite(buf, 1, n, out);
  fclose(in);
  fclose(out);
  return true;
}

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: %s <input file>\n", argv[0]);
    return 2;
  }
  setenv("NSISDIR", FUZZ_NSISDIR, 1);  // stubs/plugins/includes, laid out by build.sh
  const std::string mode = FUZZ_MODE;
  std::vector<std::string> args;

  const char *tmp = getenv("TMPDIR");
  std::string dir = std::string(tmp && *tmp ? tmp : "/tmp") + "/nsisfuzz.XXXXXX";
  if (!mkdtemp(&dir[0])) { perror("mkdtemp"); return 2; }
  g_dir = dir;
  atexit(cleanup);
  std::string in;
  if (mode == "script") {
    // -X after the script runs last, so the installer always goes to /dev/null.
    in = dir + "/" + FUZZ_INPUT_NAME;
    args = {"makensis", "-V1", "-NOCD", "-NOCONFIG", in, "-XOutFile /dev/null"};
  } else if (mode == "genpat") {
    in = dir + "/o.pat";
    args = {"GenPat", FUZZ_SCRIPTS "/genpat_src.bin", FUZZ_SCRIPTS "/genpat_tgt.bin", in};
  } else {
    std::string sub = dir + "/pd";
    mkdir(sub.c_str(), 0700);
    in = (mode == "plugin") ? sub + "/fz.dll" : dir + "/" + FUZZ_INPUT_NAME;
    args = {"makensis", "-V1", "-NOCD", "-NOCONFIG", "-DIN=" + in, "-DDIR=" + dir, "-DSCRIPTS=" FUZZ_SCRIPTS,
            std::string(FUZZ_SCRIPTS "/") + mode + ".nsi"};
  }
  if (!copy_file(argv[1], in)) { perror(argv[1]); return 2; }
  setenv("TMPDIR", dir.c_str(), 1);
  if (chdir(dir.c_str()) != 0) { perror("chdir"); return 2; }
  std::vector<char *> av;
  for (auto &a : args) av.push_back(&a[0]);
  av.push_back(nullptr);
  int rc = FUZZ_TOOL_MAIN((int)args.size(), av.data());
  cleanup();
  return rc;
}
