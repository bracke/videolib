# Codec distribution review

The MIT licence of this repository covers its source code. It grants no licence to patents that others may hold on
a compression format, and an independent implementation does not avoid them. IMPLEMENTATION_PLAN.md §1.1 asks for a
review of such codecs before a release. **This page is not legal advice**, and its patent statements come from public
secondary sources that have not been checked against the patent owners' lists.

## AVC / H.264

| Question | Record |
|---|---|
| Source of the code | Written in Ada for this project from Rec. ITU-T H.264 (08/2024). No existing implementation was copied, translated or linked |
| In the default build | **Yes**, by owner decision 2026-12-27. The build option `VIDEOLIB_AVC=disabled` leaves the decoder's sources out; AVC media are then refused with `Unsupported_Codec` |
| Patent licence included | **None** |
| Europe | A community list (Wikimedia, "Have the patents for H.264 MPEG-4 AVC expired yet?") gives January 2025 for the last European patents. To be confirmed for each country against the patent pool's list |
| United States | The same kind of source names patents active until at least the end of 2027 |
| Elsewhere | Not reviewed; Brazil and Malaysia were listed as having active patents |
| Test data | The conformance streams are fetched at test time and never redistributed (TESTING.md). The four committed samples are this project's own pictures, encoded offline |
| Owner's approval for distribution | **Open** |

Whoever ships or uses a build that contains the decoder has to settle the patent position for their countries.

To leave it out, build with `-XVIDEOLIB_AVC=disabled`, or set it in the `alire.toml` of the crate that uses videolib:

```toml
[gpr-set-externals]
VIDEOLIB_AVC = "disabled"
```

`Videolib.Capabilities.Binding_Support (MP4, AVC)` tells an application which build it has: `Verified` with the
decoder, `Optional` without.

## AAC-LC

| Question | Record |
|---|---|
| Source of the code | audiolib, written in Ada; the 3GPP TS 26.410 source was read as the specification (owner decision 2026-12-27) and neither copied nor committed. Whether its copyright notice restricts such use has not been reviewed |
| In the default build | **Yes**, with no option to leave it out |
| Patent licence included | **None** |
| Patents | Secondary sources describe those on AAC-LC as expired in the United States; nothing definite was found for Europe. Not checked for any country |
| HE-AAC | Not implemented |
| Test data | Three committed samples of this project's own signal, encoded offline; ISO's conformance streams are fetched by audiolib's tests |
| Owner's approval for distribution | **Open** |

## Other codecs

The reviews of MJPEG, VP8, VP9, FFV1, GIF and the other audio codecs are not recorded yet; they are part of M19. HEVC and
AV1 are not implemented, and HEVC needs its own patent review before work on it starts.
