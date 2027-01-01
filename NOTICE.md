# Notice

videolib is Copyright (c) 2026 Bent Bracke and released under the MIT licence (see LICENSE).

## Original work

All source code, generators, tests and tools in this repository are original Ada 2022 written for videolib.
No third-party source code is included, vendored, translated or bound. Codec and container behaviour is
derived from the published specifications listed in docs/STANDARDS.md; those documents are referenced, not
copied or redistributed.

## Runtime dependencies

videolib links only the Ada runtime of GNAT and the owner's native Ada crates listed with their reviewed
revisions and licences in docs/DEPENDENCIES.md (imagelib, jpeglib, giflib, audiolib, zlib, textrender,
cryptolib; all MIT except textrender, "MIT OR Apache-2.0 WITH LLVM-exception").

## Test data

The pictures and signals of every fixture are generated deterministically by Ada code in tests/src/shared (MIT, as
the rest of the repository). The generated fixtures are written by that code too; the FFV1, interoperability and
audio samples (tests/fixtures/ffv1, tests/fixtures/interop) were encoded from them offline by FFmpeg 6.1.1 with the
Ada tools in tools/, which the tests and the library never do. tests/fixtures/MANIFEST.md records size, digest and
licence of each. No third-party media file is committed; the external conformance corpora are fetched at test time
(docs/TESTING.md).

## Patents and codec licensing

An MIT code licence does not settle patent or licensing obligations of a codec. Before a compressed codec
(in particular AVC/H.264, MPEG-2 video, HEVC) is released, its distribution review is recorded in
docs/CODEC_REVIEW.md, as docs/IMPLEMENTATION_PLAN.md §1.1 requires. Formats on which patents are or may be in force are left
out of the default build and come with no patent licence (`MEDIA_PATENTED_FORMATS=enabled` builds them in).
