# Dependencies

Reviewed on 2026-12-25 for the 0.1.0-dev foundation; audiolib added and reviewed on 2026-12-26 (M22), its AAC decoder on 2026-12-27;
imagelib (enlarging read past its buffers, fixed), cryptolib (CMS and time-stamp units), jpeglib and giflib
(selectable library kind) reviewed again that day.
audiolib (encoders), textrender (glyph drawing), hostkit (launcher entries, name of the sound device) and cryptolib (PKCS #12) reviewed again
on 2026-12-30; hostkit again on 2027-01-01 (clipboard, held entries, regular files).
During development the owner's crates are pinned by path to sibling checkouts; the revisions below are the
reviewed ones. Publication needs released versions or pinned Git revisions in place of the path pins
(recorded in RELEASE_REPORT.md).

## Runtime closure (from `alr show --tree`)

| Crate | Version | Reviewed revision | Licence | Used for | Review |
|---|---|---|---|---|---|
| `gnat_native` | =15.2.1 | Alire toolchain | GPL-3.0 with GCC runtime exception | compiler and Ada runtime | toolchain |
| `imagelib` | 0.1.0-dev | b327a26d4fe10f7bb74295f3708f525a6e5b5c49 | MIT | RGBA image type, Scale/Fit at the presentation boundary (M8) | Ada only (`src/`); its Python files under `tests/` and `tools/` are development scripts of that repository, not built or linked |
| `jpeglib` | 0.1.0-dev | e66fcfc309d47e63cf882f4d2f4b338e8e54d6dd | MIT | MJPEG frames (M4) | Ada only; `config/*.h` are Alire-generated headers, not compiled |
| `giflib` | 0.1.0-dev | 5e32483138acb54cfe2c1e54c01e698ef38d8ff3 | MIT | GIF animation (M5) | Ada only |
| `audiolib` | 0.1.0-dev | a45935836988af88ef0bc4e04ee9f7c0dda63727 | MIT | built with the same `MEDIA_PATENTED_FORMATS` as videolib; encoding for `Videolib.Converting` (PCM, FLAC, ALAC, AAC-LC, Vorbis and Opus), and decoding: PCM, A-law, mu-law, ADPCM, FLAC, Vorbis, Opus, AAC (LC, Main, SSR, LTP, HE-AAC, HE-AAC v2 and xHE-AAC), AC-3, Enhanced AC-3, DTS and DTS-HD, Dolby TrueHD and MLP, ALAC, TTA, WavPack, Speex, AMR, Windows Media Audio, Nellymoser, Flash ADPCM, MP3, MP2, MP1 (M22; owner decision 2026-12-26) | Ada only, no dependency but the toolchain; its tools run FFmpeg only offline to make test oracles, never from the library |
| `zlib` | 0.1.0 | 46fb5585bfbdadaaf160a0ca68938e01b285f126 | MIT | direct since M31: zlib content compression of Matroska, progressive DVB objects | Ada only; imports only calls of the operating system in `src/platform` (`utimes`, `rename` and, on macOS, `clock_gettime_nsec_np`) and compiler intrinsics (no foreign source); its Perl and shell files under `tools/` are development scripts |
| `textrender` | 1.1.0 | c9b7cc165e5dfb0522cd8afe59c3c03d34c7ac68 | MIT OR Apache-2.0 WITH LLVM-exception | direct since M31: outlines and measures of fonts for drawing subtitles | Ada only; imports the operating system's file mapping calls (`open`, `lseek`, `mmap`, `munmap`, `close`) outside Windows; `tests/make_collection.py` is a development script of that repository |
| `cryptolib` | 0.1.0-dev | cce3c24dd3e338008980a5f8b7536d454eb57cc5 | MIT | transitive (zlib) | Ada only; imports `getrandom` of the operating system |
| `hostkit` | 0.2.0-dev | 8b18e4abecaf2fe00511fe66c674ebf63e11b977 | MIT | the system's sound output for `Videolib.Players`, through audiolib's `Playback`; used directly by `Sources.Open_File` to open only regular files (`Regular_Files`) | Ada only; loads the platform's sound library by name at run time (libpulse-simple on Linux, AudioToolbox on macOS) and imports winmm's waveOut calls on Windows; links none at build time |
| `httpclient` | 1.0.0 | f18937757194b441d92f50cdd2e4c609b57c0741 | MIT | direct since M34: HTTP and HTTPS for `Videolib.Network` | Ada, and two C files of its own (`src/c`, 120 lines): flushing a file on every system, and an empty place for QUIC. videolib calls neither |
| `ssllib` | 0.1.0-dev | d710181622c34124b637be6a44aa2d39bed3f57d | MIT | transitive (httpclient): TLS | Ada only |
| `truststores` | 0.1.0-dev | 90ce36a625ce8687685e0bf98ce279ee0f39c697 | MIT | transitive (ssllib): the certificates the system trusts | Ada only |

The two C files of httpclient are the only source in the closure that is not Ada; it is the owner's own. Building
therefore needs the C compiler that comes with GNAT. Other foreign symbols are the operating-system calls of zlib,
textrender, cryptolib, hostkit and httpclient, and those of GNAT's own socket library.

## Library kinds

videolib builds as `static` (the default), `static-pic` or `relocatable`. The whole closure must have the same
kind: set `VIDEOLIB_LIBRARY_KIND` and `AUDIOLIB_LIBRARY_KIND`, and `LIBRARY_TYPE` for the other crates. imagelib,
zlib, textrender and cryptolib use one build directory for every kind, so `check_all` builds the other kinds in a
relocated build tree (`gprbuild --relocate-build-tree`, under `obj/kinds/`).

httpclient is always static. The other kinds of videolib therefore need its objects compiled with `-fPIC`, and `relocatable`
also gprbuild's `--unchecked-shared-lib-imports`, which lets a shared library take in a static one:
`gprbuild … --unchecked-shared-lib-imports -cargs:Ada -fPIC -cargs:C -fPIC`. A program that uses httpclient itself next to
a shared videolib then holds it twice.

## Development only

| Crate | Version | Reviewed revision | Licence | Used for |
|---|---|---|---|---|
| `aunit` | ^26.0.0 | Alire index | GPL-3.0 with runtime exception | test framework (tests crate) |
| `project_tools` | 0.1.0 | e2e873676fca4be4dcd9b847a91af4e15c6ab2e7 | MIT | process, file and gcov helpers (tools crate) |
| GNATdoc, GNATprove | Alire | — | GPL-3.0 | documentation and proof |

## Not dependencies

No dependency on guikit, a11y, browse, files or model_runner, and none of its own on an audio output library: sound
is played by audiolib's `Playback` over hostkit (owner decision 2026-12-27). Since 2027-01-01 hostkit is a direct
dependency too, for the limit `Regular_Only`. The i18n
crate is not used: diagnostics are stable machine-readable codes that consumers localise.
