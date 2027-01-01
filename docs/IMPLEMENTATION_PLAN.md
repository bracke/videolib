# videolib — Technical specification and phased implementation plan

**Version:** 1.0 specification  
**Date:** 2026-12-24  
**Status:** Implementation baseline; no implementation or release evidence is asserted.  
**Crate:** videolib  
**Language:** Ada 2022  
**License:** MIT (proposed, consistent with the owner’s libraries)

## 1. Purpose and permanent rules

Implement a portable, read-only library for reading, inspecting, demultiplexing, decoding and presenting video. It is the video counterpart of imagelib. It shall be usable from a file manager, browser, video player, headless analysis tool or test harness with no application-specific behavior in the library.

The requirements in this document are normative unless explicitly labeled an example, target or deferred item. The project is new; no compatibility with an earlier implementation is required.

### 1.1 Non-negotiable implementation rules

- All project-owned executable code, generators, development tooling, tests and examples shall be Ada 2022. Declarative Alire, GPR, CI YAML and documentation are permitted.
- Use only the Ada standard runtime and the owner's explicitly approved native Ada runtime crates. No third-party codec source, vendored code, translations of existing implementations, foreign bindings, dynamic codec plugins, platform media decoders, subprocess decoders, or external executables at runtime.
- AUnit, GNAT, Alire, GNATdoc, GNATprove and the owner's quality tools are permitted development tools, not runtime dependencies. External encoders/decoders are **not** required or permitted in the default repository gates. Any later exception for independent offline reference-oracle generation needs explicit owner approval, must be test-only, and must be documented. Published test data and expected samples may be used only with verified redistribution rights; no executable code is imported.
- Derive codec behavior independently from normative specifications and mathematical definitions. Retain source edition, normative clause, implementation mapping and fixture provenance, but do not copy source code. Review distribution and patent/licensing obligations before a codec is publicly released; no assumption that a specification's availability or an MIT code license resolves those obligations.
- Follow conventional Ada naming; no reserved-word identifiers; at most 120 characters per line. GNATdoc leading comments on every public API; describe ownership, bounds, exceptions, state and timing as well as parameters. Zero GNATdoc and validation-build warnings.
- Correctness and security precede speed. Checks, contracts, assertions and overflow checks remain enabled in every verified build. No broad exception handlers that turn programming defects into successful decoding.
- Use Ada tasking only for library concurrency, with bounded queues and explicit cooperative cancellation. No forced task abort as a normal shutdown mechanism.
- Avoid duplicated functionality across the owner's crates; improvements to existing libraries require approval and are implemented upstream, not copied into videolib.
- No active content, scripting, DRM, remote resource retrieval or automatic attachment extraction. Parse data as inert data. No implicit network I/O or launching applications.
- All support claims must be derived from passing conformance evidence. A parsed container is not necessarily a playable video; a recognized codec is not necessarily a supported codec.
- Linux, Windows and macOS are intended supported systems. A platform is not advertised as supported without passing the platform gates.

### 1.2 Confirmed inputs and decisions adopted for planning

The owner explicitly requires videolib, similarity to imagelib, consistency with existing projects, all-Ada implementation and no third-party code. The preceding design proposes read-only software playback, MIT, reuse of the owner's libraries, audio decoding outside videolib, and a broad staged codec roadmap. This specification adopts those decisions. Device audio output and native windows are not part of this crate. A separate audiolib may be planned in future but no such crate needs to exist to implement videolib. Video with an unsupported or unselected audio track remains playable in explicitly video-only mode; the API exposes that audio is not being decoded. Never silently imply synchronized audible playback.

## 2. Research baseline and dependency boundaries

Repository evidence examined in the design conversation:

| Repository | Verified relevant behavior | Consequence |
|---|---|---|
| https://github.com/bracke/imagelib | README, alire.toml, imagelib.gpr, src/imagelib.ads: byte input, Detect, Extent, Decode, Limits, Outcome, Image, Scale, Fit, straight RGBA | Match public conventions and use Image at presentation boundary. |
| https://github.com/bracke/jpeglib | README describes native JPEG and raw components, baseline/progressive, bounded paths | Reuse for MJPEG; prove exact AVI variant support before claiming it. |
| https://github.com/bracke/Giflib | README describes incremental GIF and composed RGBA animation, disposal and loop metadata | Reuse animation decode, not imagelib's first-frame GIF path. |
| https://github.com/bracke/pdflib | README and AGENTS.md describe read-only, status/diagnostics, phase tests, Ada tooling, proof and support matrix | Adopt verification structure and security policy. |
| https://github.com/bracke/project_tools | README describes helper crate and test/tool/release structure | Use the shared helpers; project-specific policy stays local. |
| https://github.com/bracke/guikit | README states Vulkan/GLFW backend | Consumer only, not a core dependency. |

These observations are from repository default-branch files read during design, not evidence that every future integration compiles. M0 shall pin reviewed commit IDs and read actual public APIs and dependency closure. Do not invent upstream API calls or manually change dependency files in other repositories.

### 2.1 Dependency inventory

| Dependency | Role | Decision |
|---|---|---|
| imagelib | Public compatibility, RGBA conversion target, Scale/Fit, optional thumbnail image encoding by caller | Runtime dependency; audit its complete transitive closure and confirm native Ada only. |
| jpeglib | MJPEG frame decoder and header inspection | Runtime when MJPEG is present; pin approved compatible version. |
| giflib | GIF animation source and disposal | Runtime when GIF is present; pin approved compatible version. |
| zlib | Only actual container compression requiring Deflate, if implemented | Do not add a direct dependency prematurely; existing transitive dependency acceptable once audited. |
| cryptolib | Checksums if existing interfaces match, test hashing where useful | Conditional; simple format-specific CRC may live in native code only if no suitable shared routine. |
| i18n/messages | Localized application diagnostics | Evaluate at M0; stable machine-readable diagnostic IDs required regardless. No global locale in codec internals. |
| textrender | Optional text rasterization for future explicit subtitle rendering | Direct since M31, for drawing subtitles. |
| project_tools | Checkers, process/filesystem test helpers, reproducible tooling | Development crate only. |
| AUnit | Unit and integration testing | Test crate only. |
| ada_quality | Standard cross-project measurement | Release evidence; no runtime linkage. |

No dependencies on guikit, hostkit, a11y, browse, files or model_runner in core. **Owner decision 2026-12-26:** the core depends on audiolib (the owner's native Ada audio crate) and decodes audio tracks through it (M22); audiolib has no dependency of its own and no foreign code. Sound output stays outside the library: the consumer owns the device. A native presentation consumer uses the RGBA or native-plane interface. If an owner's crate transitively introduces foreign codec code, cannot be audited or cannot compile for a target, block integration and propose an upstream change or an explicitly approved alternate native boundary. Do not claim compliance by inspecting only direct dependencies.

### 2.2 Standards register

Use the following authoritative starting points. Pin exact editions, amendments, errata, clause numbers and any purchased documents in docs/STANDARDS.md at the milestone where required. Links are references to specifications, not permission to copy code or redistribute standards.

- EBML: RFC 8794, https://www.rfc-editor.org/rfc/rfc8794
- Matroska: RFC 9559, https://www.rfc-editor.org/rfc/rfc9559 ; codec mappings: https://www.matroska.org/technical/codec_specs.html
- WebM container: https://www.webmproject.org/code/specs/container/
- AVI RIFF reference: https://learn.microsoft.com/en-us/windows/win32/directshow/avi-riff-file-reference ; OpenDML AVI 1.02 specification to be acquired and recorded.
- ISO BMFF: ISO/IEC 14496-12 (2026 edition catalog: https://www.iso.org/obp/ui/); MP4: ISO/IEC 14496-14; AVC carriage: ISO/IEC 14496-15:2024, https://www.iso.org/standard/89118.html .
- QuickTime File Format: https://developer.apple.com/documentation/quicktime-file-format
- JPEG: ITU-T T.81; GIF87a/GIF89a specifications, plus owner's native decoder contracts.
- FFV1 v0/1/3: RFC 9043, https://www.rfc-editor.org/rfc/rfc9043
- VP8: RFC 6386, https://www.rfc-editor.org/rfc/rfc6386
- VP9: WebM codec specification and bitstream/decoding process, https://www.webmproject.org/vp9/
- AVC: ITU-T H.264, https://www.itu.int/ITU-T/recommendations/rec.aspx?rec=H.264
- MPEG-1/2 video: ISO/IEC 11172-2; ITU-T H.262 / ISO/IEC 13818-2.
- Deferred HEVC: ITU-T H.265, https://www.itu.int/ITU-T/recommendations/rec.aspx?rec=H.265
- Deferred AV1: https://aomedia.org/specifications/av1/
- Colorimetry: ITU-R BT.601, BT.709, BT.2020; relevant sample location and codec/container color metadata clauses.
- WebVTT and SRT: https://www.w3.org/TR/webvtt1/ and documented plain-text SRT conventions (not a single normative standard).
- IVF and YUV4MPEG2: record exact documented layouts and supported conventions (including timestamp rate, byte order and chroma siting) before implementation.

A definitive conformance corpus and authorized access to necessary specification clauses are milestone entry requirements. Unknown requirements are blockers, not permission to approximate a decoder. MPEG and AVC/HEVC releases specifically need a documented distribution review.

## 3. Product and release boundaries

### 3.1 Delivery stages

- M0–M3: foundation with raw video decode.
- M4–M10: internally usable alpha: independent intra-frame video, file inspection, thumbnail extraction, seeking and playback. No claim of general MP4 playback.
- M11–M13, M15, M16: compressed video expansion and subtitle/audio synchronization interfaces.
- M17–M19: compatibility, optimization and quality closure; first broad public release candidate (0.1.0). All required profiles below and all release evidence must pass. If distribution rights or conformance cannot be established, the release is blocked; owner approval is required to reduce the promised scope.
- M20–M21: separately versioned HEVC and AV1 extensions; not blockers for 0.1.0.
- M14 and M23–M39: extensions after 0.1.0 by owner decision 2026-12-28 (§9, after M22).
- M40: the formats that patents may cover leave the default build, by owner decision 2027-01-01. Wherever this plan requires one of them, it means a build that has them.

### 3.2 Required container coverage by M19

The columns are specific contractual subsets, not statements of present implementation.

| Container | Required subset | Decodable video in that subset |
|---|---|---|
| YUV4MPEG2 | Progressive 8-bit C420jpeg/mpeg2/paldv, C422, C444, Cmono; fixed rate, FRAME header handling per documented subset | Raw planar |
| IVF | DKIF v0, VP80/VP90, validated per-frame size and 64-bit timestamp, unknown count accepted per spec | VP8, VP9 profile 0 |
| RIFF AVI | AVI 1.0 hdrl/strl/movi/rec/idx1; OpenDML AVIX and standard/super indexes, bounded index fallback | DIB 24/32-bit BI_RGB, YUY2, MJPG (baseline or supported progressive JPEG variants) |
| GIF | GIF87a/89a, all giflib-supported animation disposal, palettes, transparency and loops | Composited RGBA |
| Matroska | EBML, versions 1–4 read subset, segment/cluster/block groups, all four lacing modes, cues, track defaults, duration, attachments/tags/chapters as inert metadata, supported compression mapping | Native VP8/VP9, FFV1 v3, AVC subset, MPEG-1/2 where mapping validated, MJPEG |
| WebM | WebM DocType and codec mapping restrictions; common Matroska core, no blanket acceptance of invalid WebM combinations | VP8, VP9 profile 0 |
| MP4/M4V | Non-fragmented self-contained files, video and audio tracks, sample tables, composition offsets, sync samples, limited edit lists; local fragmented MP4 by M17 | AVC avc1/avc3 within supported config, MJPEG only for explicitly tested sample entries |
| MOV | QuickTime atom structure, compatible self-contained sample tables, supported transformations and limited edits | AVC and supported MJPEG entries |

MP4 tail moov requires a seekable input, or bounded explicitly authorized spooling by caller outside library. M17 supports fragmented MP4 with self-contained offsets, per-sample timing and random access only where an index or safe bounded scan exists; no DASH/HLS manifest handling. Unknown, unsupported and protected tracks are reported distinctly. Arbitrary external dref, external URLs, complex edit rates, alpha layering, multiple sample descriptions with unimplemented switches, encrypted samples, Matroska content encryption, ordered chapters, complex menus and linked segments are excluded. AVI ambiguous indexes are rejected or verified through bounded scan, never guessed.

Ogg, Theora, MPEG transport/program streams, ASF/WMV, RealMedia and other QuickTime-specific codecs are not part of the first release; M24, M28, M29 and M30 add most of them. Detecting these as known-but-unsupported is optional and must not advertise playback. Animated APNG/WebP and MJ2/JPEG 2000 video are deferred pending validated upstream animation/sample APIs.

### 3.3 Codec subset and binding matrix

| Codec | Required 0.1 subset | Explicit unsupported boundary |
|---|---|---|
| Raw | RGB/BGR 24, opaque RGBX/BGRX32 for declared padding layouts, RGBA/BGRA for declared alpha, Gray8, I420/YV12, planar 4:2:2/4:4:4, YUY2 | Unlisted packing, unsupported Bayer/float/HDR representations |
| MJPEG | 8-bit baseline Huffman, gray and YCbCr/RGB, progressive JPEG where owner decoder supports; AVI omitted default Huffman tables only for recognized documented MJPG convention | Unspecified field-packed variants, unsupported lossless/arithmetic/JPEG2000 mappings; never guess missing tables |
| GIF | giflib animation subset, composited straight RGBA | Scripting, external content, invalid extension execution |
| FFV1 | Version 3, 8-bit YCbCr 4:2:0/4:2:2/4:4:4, gray, RGB without alpha; Golomb-Rice and both specified range-coder modes, slices and CRC when signaled | v0/v1, v2, >8-bit, alpha, other unsupported parameter sets; reject before decode |
| VP8 | Version 0 bitstream, key/inter frames, 8-bit 4:2:0 progressive, all mandatory frame reconstruction tools | Other bitstream versions until conformance established; alpha side streams |
| AVC/H.264 | Constrained Baseline, Main and High **restricted subset**, and by owner decision 2026-12-27 interlaced coding, 9 and 10 bits, gray and 4:2:2 (High 10, High 4:2:2), FMO/ASO, redundant and SP slices, and by owner decision 2026-12-28 4:4:4 with common or separate planes, up to 14 bits, lossless coding, data partitioning and SI slices, level up to 4.1 subject to resource limits; I/P/B, CAVLC/CABAC, multiple slices, 4x4/8x8, IDR, DPB, POC, weighted prediction and deblock | SVC/MVC, unsupported extensions; report precise restrictions rather than full-profile conformance |
| MPEG-1 video (M14, after 0.1) | Progressive I/P/B, 8-bit 4:2:0, common sequence and picture headers, matrices, slices, motion and VLC | Other stream types, unsupported extensions |
| MPEG-2 video (M14, after 0.1) | Main and 4:2:2 Profile, progressive and interlaced, I/P/B, field and frame pictures, repetition/timing | Scalable profiles, unsupported extension tools |
| VP9 | Profile 0 8-bit 4:2:0, key/inter/intra-only, reference refresh, hidden/visible frames, show_existing_frame, tile parsing, segmentation, transforms, loop filter, superframes | Profiles 1–3, high depth, alpha and unsupported bindings |

All syntax that can affect reconstruction must either be implemented and tested or rejected before any affected frame is marked decoded. A recognized 8-bit profile with unsupported tools is still unsupported. Interlace metadata can be inspected but interlaced compressed streams are initially refused. Support for 10/12-bit sample buffers and high-depth conversion is foundational, not proof of high-depth codec support. HDR transfer metadata is preserved; requesting SDR conversion of unsupported HDR transfer returns Unsupported_Feature, not a falsely correct image.

Codec/container combinations not expressly validated in docs/FORMAT_SUPPORT.md are not guaranteed. Elementary-stream AVC Annex B can be decoded through packet API with caller-supplied timestamps; elementary byte-stream probing, raw AVC frame rate synthesis and arbitrary raw MPEG input are not public file-format guarantees.

### 3.4 Non-goals

Of the first release: encoding, muxing, transcoding, network protocols, hardware decoding, complex subtitle styling, and audio codecs beyond audiolib's. Owner decision 2026-12-28 plans these afterwards: M31 to M38, in crates of their own where they need a network, a driver or write access, so that the core stays read-only and pure Ada.

Permanently: DRM, interactive video editing, capture, platform window output, general image editing, dynamic plugins, streaming servers, live broadcast error concealment and AI inference.

## 4. Architecture and repository layout

One runtime crate with static, static-pic and relocatable GPR options consistent with imagelib. Separate development crates; no executable depends on tool code from the runtime. Compile Ada 2022, strict GPR switches consistent with approved toolchain; use reviewed versions rather than guessing e.g. GNAT pin. Linux/macOS/Windows have identical media semantics.

    videolib/
      alire.toml
      videolib.gpr
      README.md
      LICENSE
      NOTICE.md
      AGENTS.md
      CHANGELOG.md
      src/
      tests/
        alire.toml
        videolib_tests.gpr
        src/
        fixtures/MANIFEST.md
      tools/
        alire.toml
        videolib_tools.gpr
        src/
      public_api_smoke/
      examples/
      docs/
        SPECIFICATION.md
        IMPLEMENTATION_PLAN.md
        ARCHITECTURE.md
        API.md
        QUICKSTART.md
        FORMAT_SUPPORT.md
        STANDARDS.md
        DEPENDENCIES.md
        SECURITY.md
        ERRORS.md
        CONFORMANCE.md
        TESTING.md
        SPARK.md
        BENCHMARKS.md
        ROADMAP.md
        RELEASE_REPORT.md
        public_docs.gpr
      .github/workflows/

The core layering is:

    Sources -> checked readers -> container demux -> typed packets
    Packets -> codec configuration -> codec decoder -> native frames
    Native frames -> conversion/rendering -> Imagelib.Image / caller sink
    Reader + Decoder + queues + clock -> Playback
    Metadata / thumbnails / capabilities -> public facades over same core

Demuxers know container structure and timestamp mapping, not reconstruction; decoders know elementary syntax, reference pictures and output order, not file layout. Format detection and capabilities are distinct. Playback never calls a window system.

### 4.1 Public packages

| Package | Contract |
|---|---|
| Videolib | Common scalar types, status codes, byte aliases, identifiers, convenience facade |
| Videolib.Limits | Resource, work, queue and timeout policy |
| Videolib.Diagnostics | Bounded error locations and stable diagnostic codes |
| Videolib.Sources | Bounded read/seek abstraction, memory/file adapters |
| Videolib.Formats | Signature-based Detect, Probe, container identity |
| Videolib.Metadata | Container/track metadata, duration, chapter/tag descriptors |
| Videolib.Tracks | Track IDs and kind, video/audio/subtitle descriptors |
| Videolib.Timestamps | Rational time bases, checked rescaling, presentation timeline |
| Videolib.Packets | Owned compressed bytes, PTS/DTS/duration and flags |
| Videolib.Frames | Native frame descriptors, scoped read-only plane views, ownership |
| Videolib.Pixel_Formats | Packing, planes, stride, bit depth, subsampling, sample location |
| Videolib.Readers | Open, Close, Inspect, Next_Packet, Seek_Packet, track selection |
| Videolib.Decoders | Open/configure, Submit, Receive, Drain, Reset, Close |
| Videolib.Seeking | Exact/nearest synchronization point and seek-result descriptions |
| Videolib.Colour | Color metadata, matrices, range conversion |
| Videolib.Rendering | Frame-to-image, crop, rotate, scaled RGBA |
| Videolib.Thumbnails | Decode target time and return image with actual timestamp |
| Videolib.Playback | Session lifecycle, clock, command processing, events and frames |
| Videolib.Subtitles | Inert plain-text timed cues |
| Videolib.Capabilities | Container/codec/profile/feature query and availability |

Private children under Videolib.Internal: Checked, Byte_Readers, Bit_Readers, Memory_Budget, Work_Budget, Indexes, Containers.{AVI,MP4,Matroska,EBML,IVF,Y4M,GIF}, Codecs.{Raw,MJPEG,GIF,FFV1,VP8,AVC,MPEG1,MPEG2,VP9}, Entropy, Transforms, Prediction, Motion, Filters, Frame_Pool, Workers. Shared primitives must be justified by equivalent normative arithmetic; do not merge codec-specific rounding, entropy state or filters just because they have similar names.

## 5. Data and API contracts

Names below form the intended API baseline. The M0 API ADR may refine types to compile with actual Ada dependencies; semantics, statuses and ownership are mandatory. Pseudocode signatures are not compilable package specifications and do not claim upstream APIs exist.

### 5.1 Common types and status

Use Ada.Streams.Stream_Element and Stream_Element_Array (same byte convention as imagelib). Use 64-bit checked offsets/counts, signed 64-bit ticks with an explicit Known flag, positive rational time bases expressed in seconds per tick (numerator/denominator constrained and reduced), stable Track_Id values scoped to a reader generation. Never overload zero with unknown. Geometry uses validated positive sizes. Channel layout and metadata unknown values are explicit rather than defaulting to plausible values.

Define Status_Code:
- Ok, End_Of_Stream, Need_Input, Need_Output, Would_Block (control flow, not malformed).
- Unknown_Format, Unsupported_Container, Unsupported_Codec, Unsupported_Profile, Unsupported_Feature, Protected_Content.
- Malformed, Truncated, Integrity_Error, Over_Limit, Out_Of_Memory, Unreadable, Io_Error.
- Not_Seekable, Timestamp_Unavailable, Invalid_Argument, Invalid_State, Cancelled, Timed_Out.

Every fallible public operation yields status and, when applicable, bounded diagnostic. Invalid input never raises an unhandled Ada exception; Storage_Error at public allocation boundaries maps to Out_Of_Memory and cleanup. Unexpected programmer exceptions are not mislabeled as malformed; surface to developer, with safe cleanup and failing test. No partial unverified frame or success result on failure. Distinguish missing bytes in final input (Truncated) from partial live input (Need_Input). EOF after successful drain is stable. A diagnostics record contains message ID, severity, optional verified source offset, track, codec, frame/sample index, parser context and bounded UTF-8 detail. No raw bytes or unbounded user metadata in logs. Provide Status_Image for stable development strings and consumer-side localization.

### 5.2 Source abstraction

Limited controlled source handles with read-only operations:

- Open_File(Path, Bounds, Source, Status); use binary mode and caller-authorized path.
- Open_Memory(Data, Bounds, Source, Status); copy into charged storage or use a scoped callback/explicit lifetime lease, never dangling access.
- Open_Source(Adapter, Capabilities, Bounds, Source, Status); application-provided callbacks only when caller explicitly invokes this operation; reject reentrant use of same handle. Adapter returns independent statuses and actual read count; library never calls network APIs.
- Read_At / Read_Sequential, Get_Size, Can_Seek, Close. A seekable source supports absolute offsets; nonseekable source cannot emulate random seek without explicit external caller buffering.
- Partial reads are legal; exact-read loop detects zero-progress and stops under work limits. EOF is not an implicit zero-filled buffer. Never read beyond nested declared extent or source size (if known). Read and seek budgets count actual attempted work.
- Streaming Reader is incremental over supplied bytes or pull adapters; only declared supported sequential bindings operate without seek (raw Y4M, IVF, GIF if adapter supports, Matroska sequential clusters, suitable local fragmented MP4). Metadata requiring later bytes may be unknown. Non-fragmented MP4 with inaccessible moov/required offsets returns Not_Seekable or Need_Input, not uncontrolled spooling.
- Reader owns file/memory adapters it creates. Borrowed adapters remain caller-owned; reader releases its lease on Close. Source Close with live lease fails Invalid_State. No callbacks under locks. Each handle is single-caller except documented Playback API.

### 5.3 Probe, open and inspection

Detect is bounded, extension-independent and does not decode payload. Recognition requires format-specific signature with length/structure checks sufficient to avoid coincidental matches. Examples: RIFF + AVI form, EBML DocType after valid header, MP4 plausible box and allowed brand or validated QuickTime structure, GIF signature, DKIF, YUV4MPEG2. Insufficient bytes produce Need_Input, not Unknown_Format until decision possible. Extension may be returned as caller hint only.

Probe provides Container_Kind, descriptors, known/unknown duration, seekability, track IDs, codec config summary, coded/display dimensions, nominal frame rate if present, PTS time basis, color fields, audio layout/rate/channels where parsed, subtitle type, metadata and diagnostics. Inspect never promises decoder availability or allocates frame pools. Metadata strings are bounded and validated UTF-8 (replace or reject per field policy, retain diagnostic); no unbounded nested structures, external fetch or executable link handling.

Readers.Open accepts a source or file/memory convenience overload, options including selected track IDs, and limits. State Closed -> Open -> Ended/Failed -> Closed. Close is idempotent and releases handles, packet/index storage and leases. Seekable reader may leave Ended via valid seek. Reopen advances generation, invalidating borrowed descriptors. Open failure yields Closed, no leaked handle. Selecting unavailable track returns error, no implicit replacement. Track defaults: pick first playable enabled default video track, otherwise first playable enabled video track; explicit user track selection wins; unsupported tracks are still inspectable beside a playable video track. **Owner decision 2026-12-27:** media without a playable enabled video track do not open; Open returns the reason. Do not silently skip a selected unsupported primary track.

### 5.4 Packet contract

Packets are owned limited handles or charged immutable leases, with Track_Id, codec/config generation, PTS, DTS, duration (all may be unknown), keyframe/random-access flags and side-data (bounded). Payload excludes container framing but includes codec-native data needed by decoder. Preserve length-prefixed vs Annex B designation; never reinterpret an arbitrary byte sequence heuristically. Packet time base and association with sample/offset are retained. For demux Next_Packet, order is container/decode order, not display order; interleaved audio/subtitle packets retain independent timestamps. A packet payload may contain multiple codec output pictures; support only specified packing and correctly mark each output's time using the codec/binding contract. A packet is either fully delivered or not delivered; Need_Output does not consume it.

### 5.5 Decoder contract

A decoder is a limited stateful handle bound to a video codec config and track. It accepts packets in decode order and delivers frames in presentation order, including correct delayed frames after Drain.

Proposed operations:

    Configure (Decoder, Configuration, Bounds, Status)
    Submit (Decoder, Packet, Status)
    Receive (Decoder, Frame, Status)
    Drain (Decoder, Status)
    Reset (Decoder, Configuration, Status)
    Close (Decoder)

States: Unconfigured -> Ready -> Decoding -> Draining -> Ended; any fatal input/limit/IO failure -> Failed. Reset clears entropy/prediction/dependency state, delayed output, and increments generation. Submit after Drain is Invalid_State until Reset. Drain is idempotent once begun, may require Receive until no queued outputs, and must deliver all normative visible delayed frames. Submit success consumes packet; Need_Output means no consumption. Receive success delivers one complete frame, Need_Input means more bytes/packets required, End_Of_Stream only after drain is complete. Invisible/reference-only pictures update state without becoming display frames. A missing reference or unsupported parameter switch fails deterministically; never synthesize replacement frames. On a fatal error, session does not emit later frames until reset. Already returned owned frames remain valid.

Configuration changes are handled only at a documented decoder-safe boundary with new validated format, budget and reference reset when required. Reconfiguration produces Format_Changed event before new-format frame delivery. Unsupported mid-stream changes are explicit errors. Track configuration is never blindly trusted after sample-level changes.

### 5.6 Frames, ownership and interoperability

A Frame records coded geometry, visible crop, display geometry/aspect, sample depth, color metadata, native format, plane dimensions/strides/offsets, PTS/duration, generation and output sequence number. Native format representation supports separate Y/U/V, packed RGB, and little-endian 16-bit storage for up to 12-bit samples, validated layout. Planes cannot overlap unless explicitly defined packing; use checked offset + (height-1)*stride + row_size and bounds before access. No exposed writable references to decoder reference surfaces.

Use limited controlled immutable Frame handles with explicit Retain/Release (or equivalent controlled ownership), and access through scoped read-only views. Decoder pool keeps references until no decoder/caller lease remains. Memory charge lives with actual shared allocation; no duplicate charge for references and no zero charge for copied RGBA. A public Copy_To caller-buffer operation validates stride/size before writing. Retained caller frames are charged, and exhausted budget leads to Need_Output/Over_Limit rather than unbounded allocation. Close does not invalidate owned frames; their budget context persists until final release. Closing a playback session never waits for caller-owned frames. Document single-thread access to handles; synchronized retention is permitted only via documented thread-safe functions.

Rendering produces top-left row-major straight-alpha RGBA, no row padding, compatible with Imagelib.Image. Default opaque alpha=255 except declared alpha. Use source crop and display orientation, metadata-preserving conversion, optional fitting with explicit Upscale. Raw native output avoids image allocation. Thumbnail returns actual frame PTS and a status if timestamp unknown. Capture of a frame is not video encoding.

### 5.7 Time, indexing and seeking

Keep original packet time base; convert to normalized media timeline by exact rational arithmetic with checked intermediate operations, cancellation of common factors or wider proven arithmetic. No Float clocks and no cumulative rounded frame-duration drift. Signed PTS/DTS are legal; unknown timestamps and unknown durations remain unknown. Decode order is based on codec/container order; output order follows presentation semantics, including B pictures, VPx hidden frames and equal PTS stable ordering. Never sort compressed input by PTS.

Normalize movie/track start offsets and supported MP4 empty/media edits (unit rate; no dwell or unsupported edits), preserve gaps, sample durations and variable frame rate. A nominal FPS is informative only; derive timestamps only from normative fixed-rate mapping with documented provenance, never silently assume 30 fps. Timestamp conflicts yield diagnostics or Malformed according to normative rules. Need_Input persists on a streaming source until explicit end-of-input. Drain after reader EOF.

Seek modes: Previous_Sync, Next_Sync, Exact_At_Or_After and optional Nearest_Frame (ties earlier). Reader validates indexed offsets and only returns usable random access points; a container key flag is not sufficient if codec config or reference independence is missing. For exact seek, reset decoder/packet queues, locate previous usable random access point, decode preroll in decode order, discard frames earlier than requested, and return first visible mapped frame at or after request (or End_Of_Stream). Bound scans and preroll by bytes, packets, work and cancellation. If no key index, build bounded lazy index; do not load all offsets by default. Backward step re-seeks and decodes in bounded history if necessary; no fake backward decoding. Return requested and actual time, exactness and status. Invalid or unseekable request must not corrupt current session; a failed seek after consumption is explicit Failed/Position_Unknown requiring reset or reopen. Never emit stale generation frames after successful seek.

For non-monotonic timestamps, use validated index/order and normative reorder window, not unlimited reorder sorting. Unknown PTS prevents exact time seek; frame-index access only when a reliable complete index exists. On forward-only input, backward seeks are unsupported.

### 5.8 Audio and subtitles

Expose track config (codec id, language, channel count, sample rate, codec private, delay/padding where bound), timed audio packet delivery on explicit selection and stable external clock/sink interfaces. No audio codec decode, device access or audio synthesis. Default playback is video-only; expose Audio_Not_Decoded event/flag when an audio track is present. If an external audio consumer is attached by caller, it receives packets and reports monotonic media position and discontinuity via explicit interface. Pause/seek/rate changes produce a flush/generation event; external consumer acknowledges generation before its clock is used. On unavailable/stalled external clock use explicit caller policy: pause/buffer or revert to video-only monotonic clock with diagnostic, never silently desynchronize. No separate audio crate required for tests; Ada fake sinks validate timing.

Subtitles: Matroska S_TEXT/UTF8 and S_TEXT/WEBVTT within documented plain-text subset; standalone local SRT/WebVTT supplied by caller; bounded UTF-8 text, start/end timestamps, language, cue identifiers and line breaks. Cues are inert; no HTML execution, scripts or external font/URL loading. Styling and bitmap tracks reported unsupported, not rendered approximately without an explicit consumer policy. Overlapping cues returned in stable order. Active cues query uses normalized media time. On seek/track switch, recompute cues and discard stale generation. Public output is text cues; optional application renders them using its own GUI.

### 5.9 Playback contract

Playback session contains one reader and selected decoder, queue state, scheduler and monotonic clock. Synchronous Poll/Tick interface works without tasks and is the reference behavior. Optional async mode owns bounded reader/decoder Ada worker(s); protected queue operations transfer handles and never perform I/O or user callbacks.

States: Closed, Ready, Playing, Paused, Buffering, Seeking, Stopped, Ended, Failed. Open -> Ready; Play -> Playing; Pause freezes media position; Resume anchors new monotonic start; Stop resets to start if seekable, otherwise explicit Stopped with reopen required; Seek enters Seeking and resumes prior play/pause state on success; EOF drains before Ended; failures publish Failed with cause; Close cancels/joins and releases internal resources. Commands in wrong state return Invalid_State. Set_Rate accepts positive rational within 1/4 to 4x; no reverse playback, no audio rate conversion in library. Step_Forward while paused returns one visible frame; Step_Backward uses bounded seek/history. Loop is only on explicit policy, requires seekable input, resets generation and clock, no infinite loop on zero-duration stream. GIF repetition metadata is exposed; playback default honors finite loop only if selected by caller, not automatically.

Scheduler uses monotonic Ada.Real_Time through injectable clock; fake deterministic clock for tests. PTS due = anchor clock + (media PTS - anchor media)/rate. Frame duration from normative timestamps; gaps hold last frame rather than stretching compressed data; if timing unavailable, no real-time scheduling unless caller explicitly supplies a rate override. Frame selection does not drop required reference decoding; optional display-only late-drop policy (default off) emits dropped count and reason. Never emit a future frame early. Playback returns current frame, position, state, buffer depth, counters and events. Events: opened, state changed, format changed, seek completed, decoder error, progress, track changed, audio not decoded, clock discontinuity, frame dropped, ended. Coalesce only replaceable progress; essential event pressure returns explicit status/backpressure. No user callback under lock; drain events via poll (or dispatch on caller thread). No hidden GUI operations.

Cancellation is generation-aware. Worker commands serialize open/seek/track switch; seek bumps generation before clearing queues; stale workers results discarded, released and never displayed. Close signals cancellation, wakes all blocked queues, joins workers, closes owned sources. Adapter contract must cooperate with cancellation/deadline; do not promise finite close for a caller-supplied callback that never returns. No unbounded task creation: at most configured worker count, reference baseline 1 reader + 1 decoder. Thread-safe operations only documented control queue, frame/event acquisition and cancellation; otherwise one controlling thread.

## 6. Resource and security model

Every session has a shared allocation/work budget covering sources, compressed payload, parsed metadata/index, entropy tables, decoded/reference surfaces, RGBA conversions, queued outputs and worker scratch (including upstream allocations accounted by validated upper bounds or actual allocation adapters). Budget reserve before allocate; checked release on all exit paths. If upstream library cannot establish sufficient budget guarantees for its call, block the integration or secure an upstream change. File length is not memory budget; larger files read incrementally. Limits never increase in response to file content. Defaults below are proposed initial policy values and may be tightened based on test evidence, but any change must be documented and reviewed.

| Limit | Default |
|---|---:|
| Source side | 8192 pixels |
| Source pixels / frame | 33,177,600 (8K UHD count) |
| Total live charged memory / session | 512 MiB |
| Compressed packet | 32 MiB |
| Total compressed queue | 32 MiB |
| Decoded output queue | 4 frames, additionally budgeted |
| Reference storage | 16 pictures or smaller codec-specific limit |
| Packet queue count | 64 |
| Tracks | 64 |
| Metadata bytes | 4 MiB |
| Single metadata field | 64 KiB |
| Container parse depth | 32 |
| Table/index entries | 1,000,000 combined |
| Open/probe read budget | 64 MiB (seekable random reads charged) |
| Seek scan | 128 MiB / 8192 packets, whichever hits first |
| Decoder workers | 2 total (reader + decoder) |
| Event queue | 256 |
| Per-operation work | 250 million declared work units |
| Fuzz profile | 64 MiB live memory, 1024x1024, 1 million work units |

Max packet, queue and DPB are simultaneous independent bounds; 8K geometry allowance does not guarantee enough memory for an 8K reference set. Support profiles may specify smaller reference or geometry bounds and report Over_Limit when permitted resource policy is exhausted. A session must allow caller to tighten budgets; any increase validated against scalar/implementation hard maxima. Total input scan and cumulative decode budget can be configured by consumer; naturally incremental long playback must not count forever against a per-operation budget. Expose accounting snapshots and max-water marks for tests.

Work units: read bytes (one unit/byte or documented chunk-cost definition, never zero), parsed elements/table entries, bit/symbol iterations, decoded blocks, motion sample/filter operations, output bytes; define conservative per-unit charging in docs/SECURITY.md before implementation, including failing paths, loops and skipped data. Count or conservatively precharge before expensive operations. Deadline optional and monotonic; default no global wall-clock timeout for slow machines, work limit always active. Cancellation check at read boundaries, per syntax loop, tile/slice/row, queue waits and at most 4096 bounded primitive iterations. An individual upstream call must support an appropriate bound/cancellation policy; document if call is bounded but not immediately cancellable. Repeated polls with no progress must yield Would_Block not spin.

Validate every nested size, extended size, signed conversion, arithmetic shift, VLC length, slice boundary, lacing sum, sample offset, stride and reference index before use. Reject arithmetic overflow rather than wrap except deliberate modular arithmetic mandated by codec. Limit parser recursion; prefer iterative stacks. Checksums verified where normative; do not claim transport authentication. Reject unsupported mandatory/essential flags. Unknown optional elements may be skipped only with validated lengths and normative semantics. No external path from media opened, no attachment written, no code executed. No automatic corrupt frame concealment; preserve prior successfully returned immutable frames. Public statuses distinguish corruption, unsupported features and limit/time cancellation.

Threat model includes malicious local/memory/network-adapter bytes, sparse files, hostile compression, cyclic index references, integer overflow, pathological entropy streams, oversized DPB, endless unknown-sized boxes, invalid UTF-8, concurrent Close/Seek, stale frames and control flooding. Debug and release must enforce same status semantics. User-supplied adapters are trusted code but their data is untrusted; document reentrancy and lifetime.

## 7. Color, rendering and precision

Color descriptor holds range, matrix, primaries, transfer, chroma siting, bit depth and source of metadata, all with Unknown values. Apply normative precedence of codec and container metadata per binding; contradictory explicit metadata is reported, not silently overridden. Known RGB uses identity. For unspecified YCbCr, document explicit fallback (limited range, BT.601 for SD <=576 lines, BT.709 otherwise, caller override; mark assumed). Do not apply a fallback if source explicitly specifies an unsupported matrix/transfer. Separate YCbCr conversion from transfer/gamut conversion: SDR output uses documented sRGB-compatible path and flags unsupported primaries/HDR where conversion needed. Native planes remain accessible. Define exact integer reference conversion, chroma interpolation and rounding/clamp rules with known grids; preserve full/limited ranges. Test matrix vectors and saturation edges, different strides and odd sizes with no out-of-range chroma accesses. HDR tone mapping and interlaced deinterlacing are deferred; raw interlaced metadata is not evidence of proper display.

Geometry: crop coded padding before rotation; normalize default orthogonal orientation metadata (0/90/180/270 and supported mirrors) with checked dimensions; reject arbitrary matrix render rather than silently ignore. Apply sample aspect ratio; choose output bounds (Max_Side or rectangular target) with deterministic integer rounding. If no scaling, still correct SAR output when requested; native geometry retained. Reuse imagelib.Scale/Fit where appropriate after validating output budget and exact semantics. Do not upscale unless caller asks. Every rendering path deterministic for same input/options; compare native planes before color conversion in codec tests. Thumbnail selection shares decoder and seeking, not a separate shortcut decoder.

## 8. Implementation discipline and tests

All task names must contain stable milestone and acceptance IDs. Tests in Videolib.Testing.* may use internal packages without exporting internals from production API. Use external public_api_smoke crate to ensure consumers need only public APIs. Ada tooling commands are specified in section 11. Fixture manifest records filename, SHA-256, source/creator, license/permission, exact spec edition, codec profile, expected statuses, dimensions, timestamps, visible frame order, normative expected plane hashes, oracle provenance, generated-vs-published distinction. Generated fixtures use original Ada writers for narrowly controlled bitstreams, raw patterns and container boxes. These writers are test tools only, never a production encoding API. Published independent conformance vectors provide evidence separate from implementation; generated round-trips alone are insufficient, particularly for AVC/VPx/FFV1.

Test classes:
- Unit: checked arithmetic, readers, byte/bit alignment, expiration, entropy, transforms, color conversion, timestamps, state transitions.
- Container: sample extraction and exact offset/length/config/time on golden files, malformed nested sizes, lacing, index offsets, unknown options, streaming partial input.
- Decoder: known normative vectors per feature; compare every visible native plane and output count/order. Lossless codecs exact; normative reconstructed samples for lossy codecs exact where normative; MPEG IDCT allowed tolerance only when specification and independent oracle document it, with named per-vector thresholds; no generic "looks correct" measure. JPEG tolerances follow verified jpeglib contract, with fixture expected values.
- Integration: all required container/codec binding pairs, variable rate, reordered frames, delayed drain, midstream changes, unsupported tracks, seeking, thumbnails, playback.
- Negative: truncation at boundaries, overflow, oversized headers, reserved flags, invalid references, corrupted checksums, invalid/unsupported distinction and no partial valid frame.
- Concurrency: deterministic fake source, fake clock, queue saturation, cancellation/seek/close race, generation and retained-frame safety.
- Platform: Linux/Windows/macOS validation and release builds, byte-order-independent output, path Unicode, source handle behavior.
- Tooling: mutation of source/manifest/status claims detects violations; no forbidden runtime dependency/subprocess; check provenance and acceptance mappings.
- Coverage: at least 90% line coverage, report instrumented denominator, exclusions and per-package hot spots. Exclude only generated tables or approved uninstrumentable code with reason; never hide codec branches. GNATprove check all enabled units, prove safety of selected pure units with no unreviewed obligations.
- Fuzz: deterministic Ada mutations, size/length/offset changes, bit flips, truncation, duplicate indices, random invalid syntax, full open-demux-decode-seek-render. Default 10,000 seeded cases per required parser/codec family in focused CI with bounded time/work. Release: at least 100,000 per family, reproducible corpus/minimized crashes, no hangs, unexpected exceptions, invalid memory accounting or unsafe output. Record seed and progress. Run constrained short inputs for coverage, plus separately measured valid long-stream stress.
- Stress: two-hour timestamp simulation (fake clock, VFR and rate changes), 30-minute real decode loop of bounded fixture set, 1,000 open/close/seek cycles, repeated retain/release/backpressure, zero live internal accounted bytes after Close except explicitly retained frames.

Format support documentation must list container, binding, codec, restricted profile, bit depth, subsampling, feature, issue/blocker, milestone, test ID and status. Values: planned, implemented-unverified, verified, unsupported. Only verified is advertised by exported Capabilities and README. Build configurations may only advertise features actually available. Tests compare capability outputs to matrix; no hardcoded all-supported flags.

## 9. Milestone implementation instructions

Implement in order; one milestone is accepted only when all its dependencies and acceptance tests pass, evidence is saved in docs/ROADMAP.md and docs/FORMAT_SUPPORT.md, and current-tree check_all passes. A future codec can be developed on a branch in isolation but must not be advertised before its dependencies and full acceptance. The production library must always build after each accepted milestone. Each listed task is decomposable into small spec-workflow tasks: goal, entry files, requirements, non-goals, test IDs, dependency gates and verification commands. Do not start a child task that assumes a missing interface.

### M0 — Repository, standards and rules

**Depends:** none. **Entry:** root manifests, docs/, AGENTS.md, tests/, tools/, public_api_smoke/.

Tasks:
1. Initialize Alire crate, GPR, MIT/NOTICE, root README; select reviewed GNAT version and static/static-pic/relocatable options. Create child crate layouts.
2. Review exact imagelib, jpeglib, giflib and project_tools APIs and dependency closure; record commit hashes, pin immutable Git revisions for development, publication blockers separately. Verify all transitive implementation language and link dependencies. Review required standards access and approved fixture licenses.
3. Create normative docs from this specification, public package map, status vocabulary, tasks index, format matrix initially planned, ADRs for ownership/time/limits and first-release scope.
4. Configure AUnit, tools check_all, public API smoke, docs GNATdoc, CI validation and proof skeleton. Implement checks of source extensions, line length, public docs, manifests, forbidden dependencies and truthful support. No Python/shell scripts or third-party source.
5. Establish deterministic fixture manifest schema and Ada verification tool. Record initial quality measurement procedure and release distinction.

Acceptance:
- M0-01: clean checkout builds library, tests, tools, smoke, examples using pinned versions; all test failures nonzero.
- M0-02: tooling mutation rejects forbidden foreign source, missing acceptance ID, unsupported claim, and missing fixture license.
- M0-03: matrix contains no unimplemented advertised support; docs generated with zero warnings.
- M0-04: dependencies and full closure reviewed; unresolved access/license blockers recorded, not waived.

### M1 — Common types, sources, diagnostics and resource policy

**Depends:** M0. **Entry:** videolib.ads, sources/limits/diagnostics/timestamps and internal checked readers/budgets.

Tasks:
1. Implement byte aliases, IDs, status/diagnostic bounded storage, immutable options, checked arithmetic helpers and exact rational scaling (negative and unknown values).
2. Implement synchronized budget reservation with allocation rollback, retained budget context, work accounting and cancellation/deadline tokens.
3. Implement file/memory/adapter sources, short read handling, 64-bit seek, known/unknown size, owner/borrower lifecycle.
4. Implement bounded byte readers for endian sizes, subranges, checked nested offsets, validated text.
5. Establish SPARK units for checked geometry/arithmetic, byte ranges, rescaling and budget transition helpers.

Acceptance:
- M1-01: exact rational conversions for 1/90000, 1/1000, 1001/30000, negative/unknown and near-overflow values; no cumulative drift in long synthetic stream.
- M1-02: seekable, short-read, EOF, forward-only, failing and cancelling Ada mock sources; no zero-fill, leak or spin.
- M1-03: allocation/work cap and cancellation tests with rollback, Out_Of_Memory injection, no unbounded diagnostics.
- M1-04: proof scope and invariants pass; non-raising malformed-input boundary tests.

### M2 — Bitstream, frame and packet foundations

**Depends:** M1. **Entry:** packets, frames, pixel_formats, internal bit_readers, frame_pool, decoders interface.

Tasks:
1. Implement MSB/LSB bit readers with bit limits, signed fields, aligned reads, Exp-Golomb checked prefix and bounded generic VLC primitives. Keep codec-specific entropy engines for later.
2. Define immutable packet metadata and ref-counted/controlled packet/frame storage with explicit caps and scoped view callbacks.
3. Implement checked plane geometry for full/odd dimensions and supported native formats, 16-bit sample storage, packed stride and caller-buffer checks.
4. Implement decoder state machine and test-only fake codec with delayed output; generation and reference pool checks.

Acceptance:
- M2-01: bit ordering and all boundary lengths verified against hand-authored vectors; truncated codewords and max-length values fail deterministically.
- M2-02: geometry, packed and planar stride, 1x1/odd sizes, integer maxima and aliasing tests; no out-of-bounds.
- M2-03: caller holds frame through decoder Close, releases later; memory charge exact, bounded exhaustion and no stale view.
- M2-04: Submit/Receive/Drain/Reset state and no-consume-on-backpressure verified; hidden/delayed fake frames not duplicated.

### M3 — YUV4MPEG2 and uncompressed media

**Depends:** M2. **Entry:** formats/readers/tracks, containers.y4m, codecs.raw, fixture generator.

Tasks:
1. Implement bounded Detect/Probe and Reader facade; Y4M header, width/height/rate/aspect/chroma, FRAME records and forward-only operation.
2. Implement native raw planar/packed decode, strict payload sizes, padding, orientation as specified; separate raw packet entry for all listed raw formats.
3. Implement deterministic raw fixtures: numbered color bars, moving block, odd grids and padded DIB-style rows in original Ada.
4. Provide first headless example that reads packets and native frames, prints bounded metadata/status.

Acceptance:
- M3-01: every declared Y4M chroma mode, rate, partial read and mixed metadata; unsupported interlace/high-depth header explicit.
- M3-02: exact native samples for each raw format, packed stride, odd width where format allows, padding rules; incorrect length rejected.
- M3-03: known/unknown frame counts and EOF/drain; no frame fabricated from truncated payload.
- M3-04: Probe does not allocate frame pool; format capability truth and source budget verified.

### M4 — AVI and MJPEG

**Depends:** M3, reviewed jpeglib contract. **Entry:** containers.avi, codecs.mjpeg, tracks, index helpers.

Tasks:
1. Parse RIFF chunks and padding, hdrl/avih, strl/strh/strf, LIST movi/rec, audio metadata and stream association; validate all chunk sizes against enclosing RIFF extent.
2. Implement idx1 and OpenDML AVIX standard/super indexes with verified offset interpretation, cycle prevention and bounded fallback scan.
3. Bind DIB raw and YUY2 to Raw, MJPG to jpeglib. Investigate default Huffman tables and JPEG frame conventions from documented mappings; implement only verified forms with strict bounded parser and actual upstream API. Explicitly refuse unsupported field pairs.
4. Map stream rate/scale, start and sample order to rational timestamps and sync flags. Evaluate packet limits and upstream memory accounting/cancellation.
5. Generate independent hand-authored AVI tables and use licensed known JPEG samples; avoid adding copied JPEG implementation.

Acceptance:
- M4-01: raw AVI and MJPEG samples, including odd RIFF padding, top-down/bottom-up DIB and multiple tracks, yield expected pixels/times.
- M4-02: idx1 and OpenDML correct offsets and malformed/cyclic indexes; fallback bounded and verified.
- M4-03: baseline/progressive supported JPEG fixtures, recognized omitted-table variant or explicit unsupported, truncated frames and unsupported fields.
- M4-04: large sparse/segmented AVI (logical >4 GiB using test adapter), offset-safe access and limits, no whole-file allocation.

### M5 — GIF animation integration

**Depends:** M3, reviewed giflib contract. **Entry:** containers.gif, codecs.gif, reader metadata, animated fixture tests.

Tasks:
1. Integrate giflib incremental decode with canvas, global/local palettes, interlace, transparency, disposal, delays and loop metadata. Use an adapter maintaining giflib's actual ownership/streaming contract.
2. Expose one video track and composed immutable frames with centisecond timing; preserve zero delays and expose explicit caller policy for scheduling them (no undocumented browser-style clamping). Bounds apply to full canvas and retained disposal state.
3. Provide bounded rewind-and-decode on seekable source, cancellation and reset. Nonseekable backward seek returns Not_Seekable.
4. Preserve plain extension metadata only when bounded; never execute application extensions.

Acceptance:
- M5-01: pixel exact for local/global palette, interlace, transparency and disposal 0–3 animations.
- M5-02: zero/nonzero delays, finite/infinite loop metadata, no stale canvas on reset, explicit no-progress loop protection.
- M5-03: truncated LZW, oversized canvas, extension flood and cancellation; no uncontrolled giflib allocation.
- M5-04: source seeking replays expected composed frames; final frame and EOF correct.

### M6 — EBML, Matroska and WebM

**Depends:** M3, M4 metadata/index primitives. **Entry:** containers.ebml, containers.matroska, formats, readers.

Tasks:
1. Implement checked EBML ID/size VINT readers, signed values, validated element hierarchy, unknown-size policy limited to normative allowed master levels, iterative nesting and skip.
2. Parse EBML header/DocType/read version, Segment Info, Tracks, Video/Audio, private data, tags/chapters/attachment metadata, SeekHead and Cues (no fetching or extraction).
3. Parse Cluster/SimpleBlock/BlockGroup, relative signed timestamps, BlockDuration, ReferenceBlock, DefaultDuration, all lacing (none, Xiph, fixed and EBML); check sums and lace counts, derive timestamps only from normative mapping.
4. Implement cue index verification and seekable bounded fallback; sequential cluster reader. Supported content compression mapping limited to explicitly tested native header stripping; any additional compression is deferred until an ADR and conformance tests.
5. Enforce WebM restrictions and codec map; report recognized unsupported codec IDs. Map AVC config, VPx, FFV1, MPEG and MJPEG binding metadata without claiming decode before codec milestone.

Acceptance:
- M6-01: valid EBML boundaries and unknown-size cluster/segment, reject invalid VINTs, nesting and essential fields.
- M6-02: all lacing modes, signed relative time, variable duration, multiple tracks, metadata bounds; packet bytes/count/times exact.
- M6-03: cues/SeekHead offset validation, cyclic/index bomb tests, nonseekable sequential read.
- M6-04: correct WebM vs Matroska differentiation, unsupported compression/encryption/mappings explicit.

### M7 — ISO BMFF/MP4 and QuickTime

**Depends:** M3, M6 common index/time/metadata. **Entry:** containers.mp4, containers QuickTime handling, bindings/AVC config.

Tasks:
1. Implement bounded size32/size64/end-of-parent boxes, ftyp/moov/mdat, mvhd/trak/tkhd/mdia/mdhd/hdlr/minf/stbl and validated nested bounds; support moov before or after mdat on seekable input.
2. Implement stsd, stts, ctts v0/v1, stsc, stsz/stz2, stco/co64, stss and sample-table expansion via lazy run iteration; validate cross-counts, no whole-table unbounded expansion, offsets within authorized mdat extents.
3. Support self-contained dref and selected unit-rate edits (empty and media intervals), track rotation/mirror matrices and sample aspect. Reject complex edit rates, external dref, unsupported sample descriptions or protection.
4. Parse AVC sample entry and avcC, NAL length field, track config; preserve avc1 vs avc3; constrained supported MJPEG sample entries; parse audio/subtitle descriptors where defined.
5. Add QuickTime-compatible atom subset; explicitly distinguish unimplemented MOV variants. Fragmented files are recognized unsupported until M17.

Acceptance:
- M7-01: independent hand-constructed MP4 sample tables, tail/head moov, stz2/co64, exact packets, signed ctts and correct PTS/DTS.
- M7-02: empty/media edit and VFR timeline, orientation/aspect, multiple tracks, unknown duration.
- M7-03: malformed size/offset/count and overlapping/outside mdat, external dref/protected content rejected; lazy indexes bounded.
- M7-04: validated MOV sample entry fixtures and avcC/config representation; capabilities report container-vs-codec accurately.

### M8 — Frame conversion and rendering

**Depends:** M2, M3. **Entry:** colour, rendering, pixel_formats; imagelib integration.

Tasks:
1. Implement color descriptor and source priority, integer conversion for BT.601/709/2020 nonconstant luminance, full/limited ranges, gray and RGB paths, chroma siting/interpolation and depth normalization.
2. Implement crop, orthogonal rotation/mirror, SAR-corrected fit, no-upscale policy and bounded imagelib.Image conversion; check budget before invoking imagelib.Scale.
3. Native frame views and Copy_To output strides; HDR, unsupported explicit matrix and interlace policy.
4. Provide render example producing RGBA and optional caller-side PNG via imagelib if approved API supports.

Acceptance:
- M8-01: reference conversion vectors for matrices/ranges, chroma siting, 8/10/12 storage, edge clamps, odd dimensions; deterministic rounding.
- M8-02: cropped/rotated/mirrored/SAR output exact dimensions and pixels, scale/fit and no-upscale behavior.
- M8-03: straight RGBA, alpha and row layout compatible with actual Imagelib.Image, no hidden GPU or third-party path.
- M8-04: invalid layout, unsupported HDR/interlace and render budget/cancel tests.

### M9 — Indexing, seek, thumbnails

**Depends:** M4–M8. **Entry:** seeking, thumbnails, readers, decoder reset, index utilities.

Tasks:
1. Shared bounded lazy index abstraction with validated sync points and source offsets. Implement per-container index mapping and fallback.
2. Implement precise request/actual seek semantics, reset and preroll, EOF behavior, generation.
3. Implement exact thumbnail operation by time and representative thumbnail policy chosen by caller (default first verified frame; no content heuristics). Return actual time, status and image.
4. Implement forward/backward frame step helper and known/unknown position behavior. Reuse decoder facade and Frame ownership.

Acceptance:
- M9-01: raw/MJPEG/GIF seek targets between frames, before first, beyond end, malformed/missing index and nonseekable rejection.
- M9-02: timestamp-correct thumbnail with expected pixels and scaling; unknown timestamp explicit.
- M9-03: bounded preroll/cancellation and state after failed seek; no stale frames or hidden full-file read.
- M9-04: repeated seek/close and retained-frame memory accounting verified; delayed-frame case covered via fake decoder and later real codecs.

### M10 — Playback engine and internal alpha

**Depends:** M9. **Entry:** playback, internal workers/event queue, examples/playback.

Tasks:
1. Synchronous session state machine, fake-clock reference scheduler, rate control, frame due times, commands and events.
2. Implement bounded protected queues and cooperative task workers, generation cancellation, stale-frame rejection and backpressure. No callbacks under locks.
3. Add selected-video track switching and metadata; expose video-only indication for audio-containing files.
4. Implement paused step, stop/restart, explicit looping, buffering and optional late display drop. Keep synchronous path as reference.
5. Integrate with headless example showing frames and time without GUI or external processes.

Acceptance:
- M10-01: fake-clock VFR, rate change, pause/resume, discontinuity, gaps, EOS drain and no early frame.
- M10-02: seek/track switch, old generation rejection, paused step both directions and loop/no-loop behavior.
- M10-03: concurrent queue saturation, timed cancellation/close, 1000 cycles, caller retains frame after Close; no deadlocks/leaks.
- M10-04: sync/async native frame hashes and order identical unless explicitly permitted display drop; events correct.
- M10-05: alpha read/render raw, AVI MJPEG and GIF end-to-end, no misrepresentation of compressed MP4 capabilities.

### M11 — FFV1 version 3

**Depends:** M2, M6, M8, M10. **Entry:** codecs.ffv1, entropy.range and rice modules, conformance fixtures.

Tasks:
1. Implement configuration record, version/micro-version, coded parameters, plane/slice geometry, quantization tables and validation; reject unsupported version/depth/chroma/alpha.
2. Implement normative Golomb-Rice and both range coder modes (default/custom transitions), context initialization/update, bounded symbol decoding.
3. Reconstruct samples with specified prediction and modular arithmetic; RGB transform and YCbCr handling; implement normative slice independence/state and keyframe resets.
4. Validate slice footer/size and CRC when present, no frame delivery on failed slice. Integrate Matroska FFV1 mapping and reset/seek.

Acceptance:
- M11-01: independent documented fixtures for each required sample layout and entropy mode, exact native samples.
- M11-02: multiple slices, context resets/key and dependent state cases, CRC and malformed footer rejection.
- M11-03: Matroska FFV1 seek and full playback hashes; invalid parameters/unsupported version and depth explicit.
- M11-04: work bounds and fuzz of context/symbol/slice dimensions; capability only verified subset.

### M12 — VP8

**Depends:** M2, M6, M8, M10. **Entry:** codecs.vp8, containers.ivf, VP8 probability tables from specification.

Tasks:
1. Add IVF demux and validated 64-bit rate/scale/timestamps. Implement VP8 frame tag, key header, partition sizes, bool decoder and probability updates.
2. Implement macroblock modes, token partitions, segmentation, quantization, coefficient decoding, integer transforms, intra prediction with edge rules.
3. Implement inter prediction, normative subpixel filtering, motion vector derivation, last/golden/alt reference refresh and copy semantics, skip flags, hidden frames.
4. Implement loop filter and crop; reset on keyframes, verify config/dimension changes. Integrate IVF, Matroska and WebM.

Acceptance:
- M12-01: RFC test/independent conformance vectors covering key/inter, partitions, probability updates, all required prediction/transform paths; exact native output.
- M12-02: golden/alt refresh, hidden frames, segmentation/filter, dimension change and reference errors.
- M12-03: IVF and WebM/Matroska packet times and exact seeking; partial input and unsupported version tests.
- M12-04: malformed entropy and motion/partition bounds, fuzz, cancellation; no unsupported syntax claims.

### M13 — AVC/H.264 (major codec milestone)

> Owner decision 2026-12-27: implemented. Owner decision 2027-01-01: only in builds with `MEDIA_PATENTED_FORMATS=enabled` (M40).
> The same day the owner extended the subset below to interlaced coding and 10 bits; gray and 4:2:2 video came with it
> (docs/SPECIFICATION.md). Where a task or acceptance text says progressive 8-bit 4:2:0, or rejects interlaced coding,
> slice groups, slice order, redundant slices or SP slices, M13-08 to M13-10 take precedence.

**Depends:** M2, M6–M10. **Entry:** codecs.avc and private NAL, parameter, slice, entropy, motion, DPB modules.

Split into independently tested work items before integration:
1. NAL parsing: Annex B start codes and length-prefixed samples, emulation-prevention validation, RBSP trailing bits, access unit boundary handling, SPS/PPS lifecycle and VUI; inspect unsupported profiles/levels/chroma/depth and flags before affected output. Parse needed SEI timing inertly.
2. CAVLC: coeff_token, level runs, total zeros, run_before, signed Exp-Golomb and bounded residual reconstruction; implement Constrained Baseline subset with I/P, intra and inter prediction, inverse quantization/4x4 inverse transform, motion compensation (luma quarter-pel, chroma interpolation), clipping and deblocking.
3. Slice/picture assembly: multiple non-overlapping slices with validated macroblock order, full coverage, slice boundary rules and reference list construction. Reject FMO/ASO, redundant slice and unsupported interlace/data partition cases. Handle crop and SPS changes safely.
4. Picture management: frame_num and gaps per supported rules, POC types 0/1/2, IDR reset, decoded picture buffer limits, short-/long-term references and memory management operations, reference list reordering, normative output bumping, no stale pictures after drain/reset. Explicitly test open GOP and reject unsafe random-access points.
5. Main subset: implement B slice prediction modes (direct spatial/temporal, list0/list1/bi), weighted prediction, CABAC context initialization, renormalization, bypass/terminate, syntax element routines and hard per-loop bounds.
6. High subset: 8x8 transform and prediction, scaling matrices, transform bypass only if within supported documented tools (otherwise reject), chroma DC/AC and high-profile syntax checks. Make every accepted flag reconstruction-complete; unsupported legal tools listed precisely in matrix.
7. Binding: avc1/avc3, avcC length size and SPS/PPS changes, Matroska AVC private configuration, elementary packet API with explicit framing. Ensure packet PTS association to reordered output; no assumption one NAL = one picture. Supported compliance only restricted progressive 8-bit 4:2:0 and up to level 4.1.
8. Seek/flush: IDR and proven supported recovery points, preroll and delayed frames, reset without reference leaks; timestamp/clock integration. Close all distribution review blockers before publication.

Acceptance:
- M13-01: NAL framing/escaping/SPS/PPS/VUI and invalid header corpus, exact profile restrictions.
- M13-02: Constrained Baseline CAVLC I/P, multiple slices, intra/inter, motion and filter vector native plane hashes.
- M13-03: Main CABAC I/P/B, direct/weighted prediction, context paths and exact reconstructed frames.
- M13-04: High 8x8/scaling matrices, all claimed flags and reference correctness; unsupported flags rejected, profile qualification explicit.
- M13-05: POC types, long-term refs, list reordering, IDR, DPB bumping, B-picture PTS order and delayed EOF drain; no duplicate/lost visible frames.
- M13-06: MP4/MOV and Matroska AVC, both framing forms, config changes, signed ctts, seek across GOP and exact timestamps.
- M13-07: independent conformance streams for every claimed category, malformed CABAC/CAVLC and DPB bombs, deterministic fuzz, cancellation and memory bounds. No claim of full H.264 profile compliance.
- M13-08: field pictures, frame and field pictures mixed, and macroblock-adaptive frames: independent conformance streams exact; field pairs in one packet or two; files, seeks and thumbnails.
- M13-09: 9 and 10 bits, 4:2:2 and gray: independent conformance streams exact; files, seeks and thumbnails.
- M13-10: slice groups of every map type, slices in any order and SP slices: independent conformance streams exact; redundant slices skipped.
- M13-11: 4:4:4 with common and separate planes, RGB, 11 to 14 bits, luma and chroma of different depths, lossless coding: committed streams of independent encoders exact; files, seeks, thumbnails and drawing.
- M13-12: data partitions, SI and switching SP slices: committed streams of the ITU's encoder exact; a lost partition is reported.

### M14 — MPEG-1 and MPEG-2 video

**Depends:** M2, M6, M8–M10. **Entry:** codecs.mpeg1/mpeg2, shared syntax only where standard behavior identical. Dropped by owner decision 2026-12-25, planned again by owner decision 2026-12-28, now with interlaced video and 4:2:2, because DVDs and television recordings need them.

Tasks:
1. Implement start-code scanning, sequence/GOP/picture/slice headers, extension handling, frame-rate and aspect rules, matrices and VLC decoding.
2. Implement reconstructed I/P/B pictures, inverse quantization, IDCT with specified error criteria, motion prediction/half-sample interpolation, mismatch control per standard, skipped macroblocks and clipping.
3. Implement field pictures and frame pictures of interlaced sequences (field and dual-prime prediction, field DCT, alternate scan) and the 4:2:2 Profile. Frames are delivered like interlaced AVC.
4. Implement sequence/picture timing and display reorder, reference frame lifetime, repetition mapping.
5. Bind Matroska, AVI and QuickTime mappings and the elementary packet interface; transport and program streams come with M24.

Acceptance:
- M14-01: MPEG-1 independent I/P/B bitstreams, exact/tolerance-documented samples and reorder.
- M14-02: MPEG-2 Main and 4:2:2 Profile, progressive and interlaced: matrices, extensions, repetition and motion, supported reference tolerance.
- M14-03: bindings, timestamps and reset/drain/seek; scalable tools refused explicitly.
- M14-04: truncated VLC/start code, invalid address/motion, resource/fuzz tests.

### M15 — VP9 profile 0

**Depends:** M12, M6, M8–M10. **Entry:** codecs.vp9, IVF/WebM/Matroska bindings.

Tasks:
1. Parse superframe index and compressed/uncompressed headers, profile, frame size/color, show-existing/reference slots, context and tile bounds. Validate partition/superframe lengths and reject high-depth profiles.
2. Implement boolean syntax, probability contexts, segmentation and partition trees, block modes, scan orders, transforms (4x4 through 32x32 and normative transform types), coefficient decode.
3. Implement intra and inter prediction, compound/scale/motion rules, interpolation filters, reference refresh, hidden frames, show_existing_frame with correct output ownership.
4. Implement loop filter, context refresh/reset, tile independence as specified, dimension change, native output. Integrate IVF and WebM/MKV; timeline binding may require individual subframe time association.
5. Assemble independent conformance coverage across partition, transform, segmentation, reference, superframe and tile cases.

Acceptance:
- M15-01: profile 0 key/inter/intra-only, transforms, segmentation and filter vectors exact.
- M15-02: multiple reference slots, compound prediction, scaled references, hidden frames and show-existing ownership/timing.
- M15-03: multiple tiles and superframes, malformed index, unsupported profile/depth and reset.
- M15-04: IVF/WebM/Matroska full playback and seek, golden hashes, resource/fuzz gates.

### M16 — Subtitle and audio integration boundaries

**Depends:** M6, M7, M10. **Entry:** subtitles, tracks, packets, playback clock/consumer interface.

Tasks:
1. Implement bounded SRT and WebVTT UTF-8 cue parsing from caller-authorized source, timestamp parsing and Matroska mapped text cues; preserve supported identifiers/times and reject unsupported markup policy consistently.
2. Implement cue lookup/active overlap order, subtitle selection, seek and discontinuity generation.
3. Finalize audio track descriptors and explicit packet sink with caller-controlled clock, flush/rate notifications and fallback policy; no audio decoder/device.
4. Document consumption by future audio library and applications; fake audio consumer and fake-clock tests only.

Acceptance:
- M16-01: overlapping cues, Unicode, invalid times, UTF-8/length bounds, markup inert and no resource accesses.
- M16-02: active cue state at seek, track change and discontinuity; unsupported bitmap/styled tracks.
- M16-03: selected audio packets with exact timestamps/private config, fake clock drift/discontinuity, seek flush generations and fallback modes.
- M16-04: default video-only mode for audio-containing media explicitly reported; no audio runtime or device link. (Owner decision 2026-12-26: audio decoding through audiolib is added by M22; the default stays video-only and no device is linked.)

### M17 — Fragmented MP4 and compatibility closure

**Depends:** M7, M9–M16. **Entry:** containers.mp4, indexes, integration fixture corpus and docs/FORMAT_SUPPORT.md.

Tasks:
1. Implement self-contained fMP4 init/moov/mvex/trex, moof/traf/tfhd/tfdt/trun, default inheritance, flags, signed composition offsets, base-data-offset/data-offset rules, verified mdat association and per-track times; reject external or protected samples.
2. Add sequential suitable fragments without requiring whole-file buffer; safe local seek using sidx or bounded fragment scan only when documented random-access semantics are proven.
3. Complete required AVI OpenDML, MOV and Matroska codec bindings, container metadata/track selection and exact matrix coverage; inspect real-world independently licensed fixtures, log unsupported features rather than broadening silently.
4. Cross-file corruption cases, unknown essential sample groups, mixed sample description policy and unsupported boundaries. Ogg/TS/ASF remain deferred.

Acceptance:
- M17-01: fMP4 default inheritance, multiple runs/tracks, signed composition offset, exact packet positions and decode time.
- M17-02: forward-only fragments, missing init/defaults, invalid mdat/overflows, encryption/unsupported flags explicit.
- M17-03: verified sidx or bounded scan seek and AVC reordered playback across fragments.
- M17-04: each required container/codec binding represented by approved independent sample; no missing feature tests, matrix reconciled with capabilities.

### M18 — Performance, concurrency and memory optimization

**Depends:** M17. **Entry:** frame_pool, native render, worker dispatch, codec hot paths, tools/benchmark_video.

Tasks:
1. Baseline optimized and validation profiles on owner hardware (Ryzen 7 7840U / 32 GiB), record GNAT, OS, profile, CPU/power state, fixture hash, resolution/codec, thread count and limits; measure decode, demux, render and playback separately.
2. Profile using approved Ada tooling; optimize avoidable copies, stride/row traversal, buffer reuse and allocation frequency, fixed-point computations and GNAT auto-vectorization.
3. Parallelize only codec-independent slices/tiles/rows with proven dependency boundaries; preserve entropy/reference order. A session-wide worker budget covers added jobs; no task per frame/block. Serial decoder remains reference path.
4. Re-run all golden vectors before/after optimization; assertions/range/overflow checks remain on. Measure throughput, first-frame latency, seek latency, queue peaks, live/peak memory, dropped frames.
5. Benchmark targets: minimum practical 480p30, desired 720p30, primary 1080p30, optimized 1080p60; 4K30/60 later. Record achieved results per codec/profile, never generalize a single easy fixture. For release require reproducible measurements and no unexplained regression >10% versus M18 accepted baseline on same machine/fixture/config; missed experiential targets are documented and owner-reviewed, not fixed by disabling checks.

Acceptance:
- M18-01: serial/parallel native planes and timings identical; 1/2/configured worker modes bounded.
- M18-02: memory accounting and queue pressure under sustained playback; zero internal retained bytes after close.
- M18-03: publish reproducible benchmark datasets and medians of >=5 runs, separate decode/end-to-end; missed target visible.
- M18-04: full conformance and negative suite unchanged after optimizations; no checks removed, no race introduced.

### M19 — Release qualification

**Depends:** M0–M13, M15–M18, M22. **Entry:** tools/check_all, docs/release/quality, CI, packaging.

Tasks:
1. Reconcile all acceptance IDs, tests and matrix; validate clean checkout without sibling-path assumptions using immutable dependencies. Prepare Alire metadata, published dependency plan, README examples, license and data notices.
2. Run full validation, release builds, AUnit, smoke, examples, GNATdoc, GNATprove, coverage, deterministic fuzz, independent conformance and stress suite on required OSs. Record separate platform scope and evidence.
3. Obtain ada_quality report and close blocking findings; verify ≥90% coverage and no undocumented proof exclusion. Run actual release gate against optimized binaries with enabled checks.
4. Review codec distribution obligations, third-party data permissions, dependency publication/Alire portability and all unresolved limitations. Do not publish if blockers remain.
5. Archive release evidence, checksums and immutable revision; mark only verified profile capabilities. Owner approves publication. Do not automatically create/push/tag remote repositories.

Acceptance:
- M19-01: Linux/Windows/macOS clean checkout build/test evidence, release/validation and consumer smoke.
- M19-02: all M0–M13, M15–M18 and M22 required IDs green, fixture provenance and matrix/capabilities exact, no unsupported claim.
- M19-03: coverage >=90%, proof and hygiene gates, actual ada_quality measurement and blocking findings closed.
- M19-04: extended fuzz/stress, independent vectors, benchmark record and no unexplained regression.
- M19-05: dependency/codec/data distribution blockers closed and owner approval; otherwise explicitly not release-ready.

### M20 — HEVC/H.265 extension (post-0.1)

**Depends:** M19 or approved separate release branch. **Entry:** new private HEVC decoder, ISO BMFF and Matroska binding extension.

Target: Main 8-bit 4:2:0 progressive first, then Main 10 10-bit 4:2:0 only after high-depth conformance. Do not claim other profiles. Before work, pin standard edition, conformance vectors, exact accepted level/flags and legal distribution review. No extension changes original release guarantee.

Tasks: NAL/VPS/SPS/PPS and hvcC/Matroska mapping, CTU/CU/TU tree, CABAC, intra/inter/merge/AMVP and interpolation, transforms/quantization, DPB/POC/random access including supported IRAP restrictions, deblock/SAO, output ordering, tiles/WPP only when implemented/tested; no unimplemented flags accepted. Keep codec-specific context separate from AVC; reuse only proven shared helpers. Full reset/seek and native rendering integration.

Acceptance:
- M20-01: profile/feature detection, exact config and invalid syntax handling.
- M20-02: per-tool independent Main vectors, normative native planes and output order.
- M20-03: Main10 vectors only if added, color and output precision verified.
- M20-04: MP4/MKV bindings, seek/drain, fuzz/budgets and distribution gates.

### M21 — AV1 extension (post-0.1)

**Depends:** M19; independent of M20 except shared verified improvements. **Entry:** new private AV1 codec, IVF/WebM/MKV and approved MP4 bindings.

Target: Main profile 8-bit 4:2:0 initial subset, with 10-bit added only on verified conformance. Freeze normative OBU/binding/profile acceptance matrix before coding; no broad claim. Tools not yet supported (e.g. film grain or super-resolution) must produce explicit unsupported if required to reconstruct/present output, rather than silently omit.

Tasks: OBU temporal/frame assembly, sequence/frame headers, bounded symbol decoder/CDF updates, block partitions, prediction/compound/motion, inverse transform and quantization, reference management/show_existing, loop filters/CDEF/restoration, super-resolution and film grain only once normative implementation tested, tile assembly, visible output scheduling and metadata. Add container mapping and validation of AV1 configuration. Document feature restrictions, independent bitstreams and resource limits.

Acceptance:
- M21-01: OBU bounds, config/metadata and unsupported feature validation.
- M21-02: independent vectors covering each claimed decode tool, exact native output with tool-specific normative rules.
- M21-03: hidden/show-existing, reference changes, tiles, temporal units, seek/drain and bindings.
- M21-04: high-depth and film grain/super-resolution only advertised if independently verified; extended fuzz, proof, benchmarks, distribution review.

M20/M21 are roadmap-level extension gates; each will require an expanded codec-specific implementation specification with normative clause mapping before active development. They are intentionally not blocking the first release.

### M22 — Audio decoding through audiolib

**Depends:** M16, M17; audiolib M0–M5 (owner decision 2026-12-26), and its M6 for AAC-LC and M7 to M9 for AC-3, Enhanced AC-3, Opus in MP4 and ALAC and M10 for MP3 and MP2 (2026-12-27), M12 for ADPCM and M13 for DTS. **Entry:** Videolib.Audio, playback audio path, containers' audio configuration, tools/make_audio_samples.

Tasks:
1. Depend on audiolib in the core (path pin to the owner's crate, published version for release). Map every audio track to audiolib's container identifiers: Matroska CodecID and CodecPrivate; ISO BMFF and QuickTime sample entries with dfLa, dOps, pcmC, enda and version 2 lpcm flags; the whole AVI WAVEFORMATEX. Refuse codecs audiolib does not decode (HE-AAC, TrueHD and others) with Unsupported_Codec. (Owner decision 2026-12-27: AAC-LC is decoded, by audiolib M6, and so are AC-3, Enhanced AC-3, Opus in MP4 and ALAC, by its M7 to M9; MP3 and MP2 follow by its M10, except in AVI.)
2. Place decoded samples on the media timeline: first sample at PTS less CodecDelay; samples before time 0 decoded but not returned; Matroska DiscardPadding (signed, front or end) parsed into the packet and applied. Report the media time of each buffer's first sample.
3. Playback: decode the delivered audio track on request (Next_Audio_Samples), reset the decoder at Audio_Flush and keep it across Audio_Timing; the consumer reports the clock as before. Seeking starts the other tracks at the sample that covers the landing time, so the audio that plays there is delivered.
4. Independent samples: FFmpeg-written files per audio binding (offline oracle of owner decision 2026-12-25), exact for PCM and FLAC, libopus and libvorbis output within 2**-14 for Opus and Vorbis; fuzz the audio path; advertise exactly the verified bindings.

Acceptance:
- M22-01: every audio binding's independent sample decodes to its oracle with the oracle's length, its first sample at the expected time and its packets contiguous.
- M22-02: CodecDelay and DiscardPadding at the front and the end trim and place samples exactly; an unrepresentable DiscardPadding is Malformed.
- M22-03: playback gives the reader path's samples in both execution modes; a seek flushes, the decoder restarts and the following samples lie at their media time.
- M22-04: unsupported codecs and non-audio tracks refused; the capability table lists exactly the bindings with samples; the audio path fuzzed without failures.

### Extension milestones M23 to M39 (after 0.1)

**Owner decision 2026-12-28:** plan what FFmpeg, GStreamer and libVLC offer and videolib lacks, as compared feature by feature that day, except HEVC and AV1, and decode on the graphics card with Vulkan. HEVC and AV1 stay the separate milestones M20 and M21. M14 and the milestones below follow the first release and do not block it. Each is released on its own, with the rules of §1.1, the security model of §6 and the acceptance form of §12, and adds its fuzz lane, capability rows, conformance record and, for a codec, its distribution review.

Entry condition of every codec milestone: the specification and independent streams are at hand and recorded in STANDARDS.md and CONFORMANCE.md. Where a format has no complete public specification, the milestone names it, and the owner decides before the work starts whether the source of an existing decoder may be read. Nothing is approximated.

Suggested order, the most useful for people's own files first: M23, M14, M24, M25, M26, M33, M31, M32, M27, M28, M29, M30, M34, M35, M36, M37, M38, M39. M38 needs M37; M29 needs M23's shared tools; the others are independent once their dependencies are complete.

### M23 — MPEG-4 Part 2 (Xvid, DivX) and H.263

**Depends:** M4, M6, M7, M9. **Entry:** codecs.mpeg4, bindings in AVI, Matroska, MP4 and QuickTime.

Tasks:
1. Simple and Advanced Simple Profile: I, P, B and S(GMC) pictures, quarter-sample motion, both quantization methods, AC/DC prediction, data partitioning and reversible VLC, resync markers, interlaced tools.
2. H.263 baseline and the annexes that files use, Sorenson H.263 for FLV (M28) included.
3. AVI practice: packed B pictures and their placeholder frames, FourCC variants (`XVID`, `DIVX`, `DX50`, `FMP4`), the user-data marks of encoders whose known errors change the reconstruction.
4. DivX 3 (`DIV3`, Microsoft MPEG-4 v3) and its older versions: no public specification; written after reading FFmpeg's source (owner decision 2026-12-28).

Acceptance:
- M23-01: Simple and Advanced Simple conformance streams exact within the standard's IDCT tolerance.
- M23-02: Xvid- and DivX-made AVI files with packed B pictures: every picture once, in order, at its time.
- M23-03: H.263 streams; bindings, seeks, thumbnails and playback.
- M23-04: damaged headers and VLC, resource bounds, fuzz.

### M24 — MPEG transport and program streams

**Depends:** M9, M14; decodes M13 and audio tracks. **Entry:** containers.mpeg_ts, containers.mpeg_ps.

Tasks:
1. Transport streams of 188, 192 (M2TS) and 204 bytes: synchronization, PAT/PMT and their changes, PES, continuity, PCR and 33-bit timestamp wrap, discontinuities.
2. Program streams and VOB files: packs, system headers, PES, private streams (AC-3, DTS, LPCM, subpictures).
3. Streams of AVC, MPEG-1/2, MPEG audio, AAC in ADTS and LATM, AC-3 and DTS; the choice of a program where there are several.
4. Seeking without an index by a bounded search over timestamps; duration from both ends of the file.
5. Raw elementary streams of AVC and MPEG-1/2 video as files. Scrambled packets are reported, never decoded.

Acceptance:
- M24-01: independent recordings and disc files: tracks, times across a wrap, pictures and sound exact.
- M24-02: seek and duration without an index, bounded reads proved by counters.
- M24-03: lost packets, broken continuity, changing tables: status and recovery at the next access point.
- M24-04: fuzz, budgets, scrambled streams refused.

### M25 — VP9 profiles 1 to 3 and HDR rendering

**Depends:** M8, M15. **Entry:** codecs.vp9, colour, rendering.

Tasks:
1. VP9 at 10 and 12 bits (profiles 2 and 3) and in 4:2:2, 4:4:0, 4:4:4 and RGB (profiles 1 and 3), with a 4:4:0 pixel format.
2. PQ (SMPTE ST 2084) and HLG (BT.2100) transfer, mastering and content light metadata of MP4, Matroska and AVC SEI.
3. Rendering of HDR to SDR by a documented tone curve with stated precision, and to 16-bit RGBA without one.

Acceptance:
- M25-01: libvpx's vp91, vp92 and vp93 vectors decode to their digests, on every worker count.
- M25-02: tone mapping equals an independently computed reference within the stated error; no HDR frame is rendered as SDR silently.
- M25-03: bindings, metadata, thumbnails and playback of 10-bit files.

### M26 — Deinterlacing and picture filters

**Depends:** M8, M10. **Entry:** new public package Videolib.Filters.

Tasks:
1. Deinterlacers: one field with interpolation, blending, and one that adapts to motion using neighbouring frames; at frame rate or field rate, with times for the added pictures. Playback, rendering and thumbnails can choose one; interlaced video is deinterlaced by default in `Players` and thumbnails.
2. Filters over native frames: crop, scale (bilinear, bicubic, Lanczos), rotate and mirror, brightness, contrast, saturation, gamma, sharpen, blur, denoise, overlay of an image, fade, frame-rate change.
3. A bounded chain of filters with budgets, cancellation and results independent of the worker count.
4. Inverse telecine for film in 60-field video.

Acceptance:
- M26-01: every filter equals its closed-form definition on generated pictures.
- M26-02: deinterlaced motion shows no combing on generated moving pictures; still pictures stay unchanged with the adaptive one.
- M26-03: chains keep times, budgets and cancellation, on every worker count; playback and thumbnails use them.

### M27 — FFV1 completed

**Depends:** M11. **Entry:** codecs.ffv1.

Tasks: versions 0 and 1, 9 to 16 bits, alpha, every chroma subsampling, bindings in AVI, MP4 and QuickTime; version 4 when it is published as a standard. Alpha is delivered and rendered.

Acceptance:
- M27-01: independent streams of versions 0, 1 and 3 at each depth, subsampling and with alpha exact.
- M27-02: bindings, seeks, damaged slices and headers, fuzz.

### M28 — Ogg, Theora and FLV

**Depends:** M9, M23 (Sorenson H.263), audiolib's Ogg reader as the model. **Entry:** containers.ogg, containers.flv, codecs.theora.

Tasks:
1. Ogg for video: pages, multiplexed and chained streams, granule positions, Skeleton, seeking by bisection.
2. Theora I: all frame types, 4:2:0, 4:2:2 and 4:4:4, setup header tables, loop filter.
3. FLV: tags, script data as inert metadata, AVC, Sorenson H.263, and its audio codecs. VP6 has no complete public specification and was learnt from FFmpeg's source (owner decision 2026-12-28); Screen Video is described in Adobe's SWF specification.

Acceptance:
- M28-01: Xiph's Theora test vectors exact, with Vorbis and Opus sound in Ogg.
- M28-02: FLV files with AVC and H.263: pictures, sound, times, seeks.
- M28-03: damaged pages and tags, budgets, fuzz.

### M29 — ASF (WMV, WMA) and VC-1

**Depends:** M9, M23 (shared transform and motion tools only where the standard's behaviour is identical). **Entry:** containers.asf, codecs.vc1.

Tasks:
1. ASF: header objects, data packets, payload parsing, index objects, extended stream properties. Protected files are refused.
2. VC-1 (SMPTE ST 421) Simple, Main and Advanced Profile, interlaced included, which is WMV 9; also in Matroska, AVI and transport streams.
3. WMV 7 and 8 and Windows Media Audio, which have no public specification and were learnt from FFmpeg's source (owner decision 2026-12-28).

Acceptance:
- M29-01: VC-1 conformance streams of every claimed profile exact.
- M29-02: ASF files: tracks, times, seeks, thumbnails; protected and undecodable ones refused with the reason.
- M29-03: damaged packets and headers, budgets, fuzz.

### M30 — ProRes and other production codecs

**Depends:** M7, M8. **Entry:** codecs.prores, QuickTime, MP4 and Matroska bindings.

Tasks: Apple ProRes 422 (Proxy, LT, 422, HQ), 4444 and 4444 XQ from SMPTE RDD 36: 10 and 12 bits, interlaced, alpha, slices in parallel. Then DNxHD and DNxHR (SMPTE ST 2019-1), and MXF as their container.

Acceptance:
- M30-01: ProRes streams of every profile within the tolerance of RDD 36, alpha exact.
- M30-02: DNxHD and DNxHR streams within the standard's tolerance; MXF tracks, times and seeks.
- M30-03: bindings, damage, budgets, fuzz.

### M31 — Styled and picture subtitles

**Depends:** M16, M24 (DVD and broadcast sources); textrender for text. **Entry:** Videolib.Subtitles, new package Videolib.Subtitles.Drawing.

Tasks:
1. ASS and SSA: styles, positions, margins, layers, karaoke, animation, fonts attached to Matroska files (parsed under limits); the documented tags drawn through textrender.
2. MP4 timed text (`tx3g`, `wvtt`), WebVTT with its settings drawn, TTML's text profile, CEA-608/708 captions carried in video.
3. Picture subtitles: PGS (Blu-ray), VobSub (DVD), DVB (ETSI EN 300 743).
4. Drawing of the cues at a time onto an RGBA picture, off by default in thumbnails and selectable in playback.

Acceptance:
- M31-01: each format's cues, times, positions and styles from independent files.
- M31-02: picture subtitles exact to their coded pixels and palette; drawn text placed within a stated tolerance.
- M31-03: hostile fonts, sizes and palettes bounded; fuzz.

### M32 — The remaining audio formats

**Depends:** M22; the decoders are milestones of audiolib. **Entry:** audiolib, Videolib.Audio, the containers' audio configuration.

Tasks:
1. HE-AAC and HE-AAC v2: spectral band replication and parametric stereo, signalled explicitly or not. (Left out of audiolib by the owner's request of 2026-12-27, planned by the decision of 2026-12-28.) xHE-AAC after them.
2. DTS-HD High Resolution and Master Audio, DTS Express, DTS-ES and DTS 96/24 beyond the core (ETSI TS 102 114).
3. Dolby TrueHD and MLP. Dolby publishes the bitstream syntax but not a complete decoder description: owner's decision on a source.
4. Speex, WavPack, TTA, AIFF, RF64 and other uncompressed layouts, AMR; Windows Media Audio with M29.
5. More than one audio track mixed is not planned; channel layouts and downmix to stereo are.

Acceptance:
- M32-01: each codec's independent streams exact or within its standard's tolerance, in every binding.
- M32-02: lossless codecs bit-exact; streams with a core play the full quality.
- M32-03: seeks, trims, damage, fuzz; downmix equals its published matrix.

### M33 — Decoding on the graphics card with Vulkan

**Depends:** M10, M13, M15, M18. **Entry:** a build option of videolib; the interface that a decoder on a device implements.

Part of videolib behind a build option (`VIDEOLIB_VULKAN`), as H.264 is: a program needs no other crate, a build without the option holds no code for it, and without a driver or a suitable card everything decodes as before. **Owner decision 2026-12-28:** an exception to the rules on platform decoders and foreign bindings (§1.1), for the system's Vulkan library alone, for decoding and for encoding (M38). Every codec keeps its decoder in Ada. The driver is loaded by name at run time, as model_runner's Vulkan device already does from Ada, with no C code and no link dependency.

Tasks:
1. Load Vulkan, choose a device and a video decode queue; ask for the profiles, sizes, depths and reference counts of `VK_KHR_video_queue` and `VK_KHR_video_decode_queue`. Never set or require a driver's debugging switch.
2. H.264 with `VK_KHR_video_decode_h264`: parameter sets, slices, references and output order come from videolib's own AVC parser. Then VP9 with `VK_KHR_video_decode_vp9` where the driver has it. HEVC and AV1 only when M20 and M21 provide their parsers.
3. Fall back to the software decoder for anything the card refuses (4:4:4, high depths, interlaced streams, sizes) and when the device is lost, at the next picture that can start a decode, with a diagnostic.
4. Frames either copied to memory as ordinary frames or kept on the card as a Vulkan image with its semaphore, so that guikit can draw them without a copy.
5. Conversion, scaling and the tone mapping of M25 in compute shaders. The SPIR-V is written by an Ada generator and committed with it.
6. Selection by the application: `Off` (default), `Prefer`, `Require`. `Capabilities` reports the card's formats apart from the software ones.
7. Input checked by videolib's parser before the driver sees it; memory on the card counted against the session's limits.

Platforms: Linux and Windows with AMD, Intel and NVIDIA drivers. macOS has no Vulkan video decoding; there the software decoder is used.

Known at planning (2026-12-28): the development machine's Radeon 780M (RADV, Mesa 26.1.6) offers decoding of H.264, H.265 and AV1 only when started with `RADV_PERFTEST=video_decode`, and no VP9. CI has no graphics card, so M33-01 runs on machines that have one and is recorded with card and driver; CI tests loading, refusal and fallback.

Acceptance:
- M33-01: the ITU-T conformance streams the card accepts decode to the same pictures as the software decoder, bit for bit; card and driver recorded.
- M33-02: without a driver, a card, a queue or a profile, and after a lost device, the video plays by the software decoder; `Require` refuses with the reason.
- M33-03: seeks, resets, parameter set changes, several sessions at once and limits on card memory; validation layers report nothing.
- M33-04: images shared with a drawing consumer are never reused while in use; shaders equal the software conversion within a stated error.
- M33-05: measured speed and processor load against the software decoder at 1080p and 2160p.

### M34 — Video over the network

**Depends:** M7, M17, M24. **Entry:** part of videolib, on the owner's httpclient and ssllib. **Owner decision 2026-12-30:** no crate of its own. A program that uses none of the packages under `Videolib.Network` never opens a connection.

Tasks:
1. A source for HTTP and HTTPS files with range requests, a bounded cache, time limits and resumption.
2. HLS (RFC 8216): playlists, live and recorded, variants, fragmented MP4 and transport segments, discontinuities, AES-128 of whole segments. DASH (ISO/IEC 23009-1): static and dynamic manifests, templates, timelines.
3. Choice of quality by measured throughput and buffer, switching at segment starts; buffering state and events for playback.
4. RTSP and RTP: AVC, MPEG video and audio payloads, over UDP and TCP, with reordering and loss.
5. Every address comes from the caller or from a manifest the caller opened, within the caller's rules on hosts and protocols. DRM stays excluded.

Acceptance:
- M34-01: files, HLS and DASH from a local test server written in Ada: pictures and sound as from the file, seeks included.
- M34-02: slow, broken and hostile servers, endless playlists, redirects to forbidden hosts: status, limits, no hang.
- M34-03: live streams play for an hour within fixed memory; RTSP with lost and reordered packets.

### M35 — Writing files without encoding

**Depends:** M7, M17, M24. **Entry:** part of videolib (owner decision 2026-12-30); reading never writes.

Tasks:
1. Writers for Matroska, WebM, MP4 (plain, movie box first, fragmented), QuickTime, AVI (OpenDML), transport streams, IVF and Y4M, from packets with their configuration.
2. Copying tracks from one container to another, cutting at access points, joining files with the same configuration, adding and removing tracks, subtitles, chapters and tags.
3. Output to files, memory or a caller's sink; a file is replaced only when complete.

Acceptance:
- M35-01: every written file reads back with the same packets and times in videolib and in independent readers (offline oracle).
- M35-02: cuts and joins play without a gap in times; full disks, failing sinks and cancellation leave no half-written target.

### M36 — Lossless and picture-by-picture encoders

**Depends:** M35, M27. **Entry:** the writers of M35, in videolib.

Tasks: an encoder interface with frames in and packets out; raw video, FFV1, Motion JPEG through jpeglib, GIF through giflib; PCM, FLAC and ALAC sound through encoders in audiolib.

Acceptance:
- M36-01: lossless codecs give back the source exactly, in videolib and in an independent decoder.
- M36-02: Motion JPEG and GIF reach stated qualities; results do not depend on the worker count.

### M37 — Lossy video and audio encoders

**Depends:** M35, M36, M13, M15. **Entry:** videolib and audiolib.

Tasks:
1. H.264 (Baseline, Main, High): intra and inter modes, motion search, CAVLC and CABAC, B pictures, constant quality and bit rate, presets of speed.
2. VP8 and VP9 with the same controls. MPEG-2 and MPEG-4 Part 2 only if the owner asks for them.
3. Opus, Vorbis and AAC-LC sound.
4. Converting a whole file: decoder, filters (M26), encoder and writer in one bounded, cancellable run with progress.
5. A distribution review for encoders of its own, since patent terms for encoders differ from those for decoders.

Acceptance:
- M37-01: every stream decodes in independent decoders to the encoder's own reconstruction.
- M37-02: quality at given sizes measured against x264 and libvpx and recorded, whatever the result; bit rate held within its stated bounds.
- M37-03: conversion of long files in fixed memory; cancellation; same output for the same settings.

### M38 — Encoding on the graphics card

**Depends:** M33, M37. **Entry:** the build option of M33.

Tasks: H.264 with `VK_KHR_video_encode_h264` behind M36's interface, frames from memory or already on the card, and the software encoder when the card cannot.

Acceptance:
- M38-01: streams decode in independent decoders; times, order and bit rate as asked.
- M38-02: fallback, lost device, several sessions, limits on card memory.

### M39 — Scalable and 3D H.264

**Depends:** M13. **Entry:** codecs.avc.

Tasks: Multiview High and Stereo High (Annex H; Annex G since 2024) with both views delivered, then the scalable profiles (Annex G; Annex F since 2024): spatial, quality and temporal layers. Until then the base view or layer is decoded, as today.

Acceptance:
- M39-01: the ITU-T conformance streams of the multiview profiles exact, both views paired and timed.
- M39-02: the ITU-T conformance streams of the scalable profiles exact at every layer.
- M39-03: seeks, damaged and missing layers, limits, fuzz.

### M40 — Formats that patents may cover

**Depends:** M13, M15, M22, M29, M30, M32, M33, M37–M39; audiolib's M27. **Entry:** videolib.gpr, src/patented, src/patented_off.

Tasks: H.264 with its views and layers, VP9, VC-1, ProRes, DNxHD and DNxHR, AAC in every form, Opus, DTS-HD and DTS Express, Dolby TrueHD, AMR wideband, Windows Media Audio Pro, Lossless and Voice, and coding pictures on the graphics card are part of the library only when it is built with `MEDIA_PATENTED_FORMATS=enabled`; the default is `disabled` (owner decision 2027-01-01). Their code is in `src/patented`; `src/patented_off` holds packages of the same names that refuse. audiolib reads the same variable.

Acceptance:
- M40-01: both builds compile without warnings and pass their tests. Without the formats, media whose pictures need them are recognised and refused.
- M40-02: without them a file whose sound alone needs one plays its pictures; `Capabilities`, the lists of file types and the encoders tell what the build has.
- M40-03: conversions choose codecs that the build has, and a container without one is refused.

## 10. Dependency graph and integration acceptance

M0 -> M1 -> M2 -> M3; M4, M5 and M8 can develop after M3; M6 depends on metadata/index infrastructure from M4; M7 on M6 common time/index; M9 requires M4–M8, M10 requires M9. M11/M12/M13 may be independently developed after their stated dependencies; M15 depends on M12, M16 on playback/containers. M17 joins M11–M13, M15 and M16; M18 -> M19; M22 follows M16 and M17 (with audiolib) and precedes M19. M20 and M21 follow M19 independently, and so do M14 and M23 to M40, whose own dependencies are listed with them.

Consumer contract examples (pseudocode; public smoke shall replace these with actual compiling Ada examples):

    Open source; inspect metadata; select supported video track
    Configure decoder with track configuration
    Loop:
        Receive all available frames
        Next_Packet from selected track
        Submit packet (retry after Receive on Need_Output)
        On source End_Of_Stream, Drain then Receive until EOS
        Report all unexpected statuses and close handles
    Release each frame when done (Retain only when needed)

File-manager thumbnail:
    Open read-only file; probe; choose video track; seek bounded target
    Decode required preroll; render Max_Side=256 without upscale
    Return Imagelib.Image and actual timestamp; release source
    If unsupported, application uses its own generic thumbnail

GUI player:
    Open playback session; caller supplies clock/rate and frame consumer
    Play; Poll events; acquire newest due immutable frame
    Draw using application-specific guikit backend; release frame
    On seek/track change flush displayed generation
    Close session before GUI destruction

Browse:
    Caller-authorized bounded byte adapter; videolib never makes HTTP requests
    Select format and codec using Capabilities; supply bytes incrementally
    Keep browser policy for network, autoplay, permission and scheduling
    Explicitly report unsupported codecs/features and video-only behavior

Model runner / analysis:
    Use synchronous reader and native/RGBA frame extraction, skip GUI
    Batch requested timestamps through bounded index and decoder reuse
    No model or inference dependency in videolib

Public API smoke M19 shall compile and run actual Ada counterparts of these headless contracts (fake frame sink for GUI examples). No requirement to modify existing applications as part of this project. Any actual integration in files/browse/guikit/model_runner is a separately approved consumer task.

## 11. Build, tooling and release verification

M0 sets command paths based on actual Alire version and project conventions. Target commands, using repository root unless explicitly changed:

    alr build --validation
    alr test
    alr --chdir=tests build
    alr --chdir=tests exec -- ./bin/videolib_tests
    alr --chdir=public_api_smoke build
    alr --chdir=public_api_smoke exec -- ./bin/videolib_public_api_smoke
    alr --chdir=examples build
    alr --chdir=tools build
    alr --chdir=tools exec -- ./bin/check_all
    alr exec -- gnatdoc -P docs/public_docs.gpr --style leading --generate public --backend html --warnings -O obj/docs/html
    alr exec -- gnatprove -P videolib.gpr --mode=check --level=0

Paths use platform-specific executable suffix when required; Ada tooling resolves this. The project's check_all shall execute or verify:
- Validation builds of production and development crates; release binaries built separately with checks enabled.
- Alire manifest and portable immutable dependency closure; no foreign bindings, forbidden language/tool or subprocess runtime.
- AUnit suite and public API smoke/examples with nonzero error propagation.
- Source/line-length, GNATdoc, acceptance/test ID, format support matrix, dependency and provenance checks.
- Proof legality and proof mode for scoped units. On owner's machine use limited jobs and memory according to documented pdflib convention (no unrestricted -j0 proof); e.g. -j4, memory-capped environment where available. Non-Linux uses equivalent approved resource limit.
- Deterministic unit/conformance corpus, fuzz, stress and performance gates (separate all/release scopes; complete release gate required for M19).
- Coverage >=90% and ada_quality current measurement evidence at release.
- Release report generation with actual commands, test counts, case hashes, failures, timestamps, git revision, versions, platform, seeds and approved exceptions. No stale evidence reused after changed code.

Development commands planned (actual CLI documented at M0):
- generate_fixtures: deterministic original Ada fixture writers, no external code.
- check_fixtures: validate manifest/license/hash and expected output consistency.
- check_support: compare docs/FORMAT_SUPPORT.md with test evidence and Capabilities.
- fuzz_video: explicit family, seed, case count, resource profile; reproduce/minimize failing input with Ada tooling.
- benchmark_video: fixture, repetitions, warmup, codec/profile, mode, workers, output JSON/text.
- check_coverage: parse approved tool output, compute denominator and enforce policy.
- check_all: fast/current-tree, all, release; don't mark fast gate equivalent to complete release gate.

Test tooling may use project_tools for process invocation of approved GNAT/Alire/AUnit/check executables; runtime must never spawn processes. Tool-generated reports may be JSON or Markdown; all project-owned generation logic Ada. CI YAML invokes these tools; no project-owned Python or shell script.

## 12. Acceptance traceability and task format

Each work item is an actionable specification-driven task. Store tasks in the owner's harness's selected project template structure when available; do not invent a second incompatible workflow system. Maintain a simple docs/ROADMAP.md cross-reference if the harness layout is absent. Example task:

    ID: M7-T02
    Goal: Validate and lazily traverse MP4 sample tables.
    Depends on: M7-T01, M1 checked readers, M6 index infrastructure.
    Entry files: src/videolib-internal-containers-mp4*.ad?,
                 tests/src/videolib-testing-mp4*.ad?
    Requirements: checked stts/ctts/stsc/stsz/stz2/stco/co64/stss;
                  exact PTS/DTS and offsets; bounded allocation.
    Out of scope: fragmented MP4, AVC reconstruction, external dref.
    Acceptance tests: M7-01, M7-03.
    Commands: alr build --validation; alr test; check_all fast.
    Completion evidence: sample counts, known offsets and timestamps,
                         memory bounds, negative fixtures, test output.
    Exit: no unresolved blockers; matrix and docs updated.

For each milestone, the implementation agent must:
1. Read applicable standards and source interfaces; record unknowns.
2. Define entry files, small tasks and tests with milestone IDs.
3. Implement minimal complete native functionality; add negative tests concurrently.
4. Run targeted AUnit, validation, proof for changed pure units and applicable tooling.
5. Update support table, docs and evidence.
6. Run current-tree check_all; report exact commands/status and residual limitations.
7. Mark complete only if all required tests and dependency gates pass.

An implementation agent may not weaken requirements, fake test runs, replace expected values with library-produced output, hardcode fixture-specific decoding, skip unsupported syntax silently, assert false completeness, import third-party code or bypass quality gates. If necessary external standards, independent corpus or upstream capability is absent, create a blocker with proposed action and request the owner's decision. A failure is an actionable task, not a reason to create a substitute project.

## 13. Risks, exclusions and decision gates

| Risk | Mitigation / required decision |
|---|---|
| Codec complexity and size | Restricted profile coverage, implement by subtool with independent vectors, release gates per milestone. |
| No third-party code | Strict runtime closure; original Ada generators, independent licensed data; any external oracle exception requires owner approval. |
| Missing standard access | Before each codec, obtain exact clauses and conformance data or mark blocked. |
| Patent/distribution obligations | Record review by qualified owner-advised source before codec publication; no assumption based on source license. |
| Upstream budget/cancellation gaps | Prove wrapper bounds or request upstream change, block unsupported binding meanwhile. |
| Pixel representations differ | Native frames plus Imagelib.Image bridge; tests compare native reconstructions. |
| Timestamp irregularities | Exact rational mapping, explicit unknowns, decode/presentation separation and generation-aware seek. |
| Slow CPU decode | Measure and optimize without weakening checks; document actual per-codec targets. |
| Audio expectation mismatch | Explicit video-only mode, audio packet/clock interface, future separate audio library. |
| GUI/backend dependency creep | No GUI or OS codec calls in core; application-owned rendering. |
| Platform differences | Cross-platform actual gates and no claim without evidence. |
| Extensions that need a driver, a network or write access | The graphics card: a build option (M33, M38; owner decision 2026-12-28). Network and writing: packages of videolib that nothing else in it calls (M34 to M37; owner decision 2026-12-30). Each exception to §1.1 is decided by the owner before the work starts and covers nothing else. |
| Formats without a public specification (DivX 3, VP6, WMV 7/8, WMA, parts of TrueHD) | Owner decision 2026-12-28: the source of open decoders may be read where no specification is freely available; no code is copied, and each use is recorded in STANDARDS.md. |
| Later codec scope | M20 and M21 require separate concrete subtool plans, not proof of implemented functionality. |

## 14. Definition of done

The initial videolib release is ready only when the acceptance of M0–M13, M15–M19 and M22 and the full release gate pass, every promised binding/profile has independent conformance evidence and all runtime dependencies are approved native Ada. The library must expose correctly timed immutable frames in native and RGBA form, reliably inspect and seek local multimedia, generate thumbnails, offer bounded deterministic playback with optional Ada tasks and report malformed/unsupported/limited/cancelled input without false success. Audio decoding, HEVC, AV1, arbitrary network protocols, external media frameworks and other deferred items are not hidden prerequisites.

No code is supplied by this document. It is the technical specification and executable-work roadmap for a new repository. All milestone statuses begin as planned; no compile, test, conformance, performance, licensing or release evidence has yet been obtained for videolib itself.
