# Dependencies

Reviewed on 2026-12-25 for the 0.1.0-dev foundation. During development the owner's crates are pinned by
path to sibling checkouts; the revisions below are the reviewed ones. Publication needs released versions
or pinned Git revisions in place of the path pins (recorded in RELEASE_REPORT.md).

## Runtime closure (from `alr show --tree`)

| Crate | Version | Reviewed revision | Licence | Used for | Review |
|---|---|---|---|---|---|
| `gnat_native` | =15.2.1 | Alire toolchain | GPL-3.0 with GCC runtime exception | compiler and Ada runtime | toolchain |
| `imagelib` | 0.1.0-dev | 2593e255a4e527fd4eb313e59b2bd2bf12a30ab6 | MIT | RGBA image type, Scale/Fit at the presentation boundary (M8) | Ada only (`src/`); its Python files under `tests/` and `tools/` are development scripts of that repository, not built or linked |
| `jpeglib` | 0.1.0-dev | 12ce7f18d1fde1ee1394dff018c80ec7745809cf | MIT | MJPEG frames (M4) | Ada only; `config/*.h` are Alire-generated headers, not compiled |
| `giflib` | 0.1.0-dev | 7dd79761a619c719c89c622e2d913cd95ddd8231 | MIT | GIF animation (M5) | Ada only |
| `zlib` | 0.1.0 | c6cee13f1ee50335819f40b6e2936dfaaa3d07c3 | MIT | transitive (imagelib); Matroska zlib content compression if implemented | Ada only; imports the C library calls `utimes` and `rename` of the operating system in `src/platform/posix` (no foreign source) |
| `textrender` | 1.1.0 | 3db6a70dff43a1fabcf95c437deeb0f76f0e1dc7 | MIT OR Apache-2.0 WITH LLVM-exception | transitive (imagelib); not used directly | Ada only; `tests/make_collection.py` is a development script of that repository |
| `cryptolib` | 0.1.0-dev | d87521b88c241c11c4dd235b97652283b66e8727 | MIT | transitive (zlib) | Ada only; imports `getrandom` of the operating system |

No crate of the closure contains or links foreign source code. The only foreign symbols are operating-system
library calls of zlib and cryptolib named above.

## Known integration limits

- jpeglib and giflib build only static libraries (`for Library_Kind use "static"`), so videolib's
  `static-pic` and `relocatable` kinds cannot be built until those crates select their kind from an
  external as imagelib, zlib, textrender and cryptolib do (`LIBRARY_TYPE`). Recorded in ROADMAP.md.

## Development only

| Crate | Version | Reviewed revision | Licence | Used for |
|---|---|---|---|---|
| `aunit` | ^26.0.0 | Alire index | GPL-3.0 with runtime exception | test framework (tests crate) |
| `project_tools` | 0.1.0 | e10adc26e2ef1ece624a9341f837e29567a21b72 | MIT | process, file and gcov helpers (tools crate) |
| GNATdoc, GNATprove | Alire | — | GPL-3.0 | documentation and proof |

## Not dependencies

No dependency on guikit, hostkit, a11y, browse, files, model_runner or an audio library (§2.1). The i18n
crate is not used: diagnostics are stable machine-readable codes that consumers localise.
