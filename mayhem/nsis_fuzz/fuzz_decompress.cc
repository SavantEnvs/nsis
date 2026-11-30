// libFuzzer harness over the installer stub's own decompressors (the EXEHEAD builds of
// Source/zlib/INFBLOCK.C inflate, Source/bzip2 decompress and Source/7zip/LZMADecode.c). Every
// NSIS installer runs one of these on its own (attacker-replaceable) data block; the stub is
// Win32-only, so this reaches the decoders the way upstream's own Source/Tests/decompress.cpp
// does: same headers, same defines, same init/decode calls.
// First input byte selects the codec (mod 3), the rest is the compressed stream.
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define EXEHEAD
#define NSIS_CONFIG_COMPRESSION_SUPPORT
#include "Platform.h"

extern "C" {
#define NSIS_COMPRESS_USE_BZIP2
#include "bzip2/bzlib.h"
#undef NSIS_COMPRESS_USE_BZIP2

#define NSIS_COMPRESS_USE_LZMA
#include "7zip/LZMADecode.h"
#undef NSIS_COMPRESS_USE_LZMA

#define NSIS_COMPRESS_USE_ZLIB
#include "zlib/ZLIB.H"
#undef NSIS_COMPRESS_USE_ZLIB
}

// Same loop as Source/Tests/compression.cpp decompress(): refill a 1 KiB output buffer while the
// decoder returns 0. A decoder that returns 0 with no input left and no output made is waiting
// for more input (end of this input), so stop there.
template <typename S, typename Init, typename Dec>
static void run(S *s, Init init, Dec dec, const uint8_t *data, size_t size) {
  init(s);
  s->next_in = (unsigned char *)data;
  s->avail_in = (unsigned)size;
  unsigned char out[1024];
  for (;;) {
    s->next_out = out;
    s->avail_out = sizeof out;
    unsigned in_before = s->avail_in;
    int ret = dec(s);
    if (ret != 0) break;
    if (s->avail_in == 0 && s->avail_out == sizeof out && in_before == 0) break;
  }
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
  if (size < 1) return 0;
  const uint8_t codec = data[0] % 3;
  data++, size--;
  if (codec == 0) {
    z_stream *s = (z_stream *)calloc(1, sizeof(z_stream));
    run(s, [](z_stream *z) { inflateReset(z); }, [](z_stream *z) { return inflate(z); }, data, size);
    free(s);
  } else if (codec == 1) {
    DState *s = (DState *)calloc(1, sizeof(DState));
    run(s, [](DState *d) { BZ2_bzDecompressInit(d); }, [](DState *d) { return BZ2_bzDecompress(d); }, data, size);
    free(s);
  } else {
    lzma_stream *s = (lzma_stream *)calloc(1, sizeof(lzma_stream));
    run(s, [](lzma_stream *l) { lzmaInit(l); }, [](lzma_stream *l) { return lzmaDecode(l); }, data, size);
    // the decoder keeps these two buffers across lzmaInit() for reuse; this input is done
    free(s->dictionary);
    free(s->dynamicData);
    free(s);
  }
  return 0;
}
