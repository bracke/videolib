# Codec distribution review

The MIT licence of this repository covers its source code. It grants no licence to patents that others may hold on
a compression format, and an independent implementation does not avoid them. IMPLEMENTATION_PLAN.md §1.1 asks for a
review of such codecs before a release. **This page is not legal advice**, and its patent statements come from public
secondary sources that have not been checked against the patent owners' lists.

## Formats left out of the default build

By owner decision of 2027-01-01 every format on which patents are, or may be, in force, seen from Europe, is part of videolib and
audiolib only when they are built with `MEDIA_PATENTED_FORMATS=enabled`; the default is `disabled`. The default build contains no decoder
and no encoder of them. It recognises such files, reads their headers, and refuses them with `Unsupported_Codec`; a file whose pictures it
can decode plays without the sound it cannot. Packets are handed on beside a playable track and can be copied.

What was found on 2027-01-01 by a short search of public secondary sources (wikis, forums, patent pools' pages):

| Format | Finding |
|---|---|
| H.264 (AVC), decoding and encoding | Europe: reported as expired in January 2025; United States: until about November 2027 |
| 3D and scalable H.264 | the extensions are younger than the base profiles; patents must be expected |
| VP9, decoding and encoding | a format of about 2013; Google licenses its own patents only, others claim rights |
| xHE-AAC | a format of 2012 with a licensing programme; patents must be expected |
| AAC and HE-AAC, decoding and encoding | sources disagree (2028 for AAC-LC and 2031 for its extensions, or expired); nothing definite for Europe |
| DTS-HD, DTS Express | reported as expired in Europe; United States until about February 2027. The DTS core is in every build |
| VC-1 (Windows Media Video 9) | a patent pool still exists; sources disagree on how many patents are active |
| Opus, decoding and encoding | meant to be free to use; a patent pool has claimed rights |
| Dolby TrueHD, ProRes, DNxHD and DNxHR, Windows Media Audio Pro, Lossless and Voice, AMR-WB | no reliable dates found |

To build with them, set the variable in the `alire.toml` of the program that uses videolib (videolib and audiolib read the same one):

```toml
[gpr-set-externals]
MEDIA_PATENTED_FORMATS = "enabled"
```

or for one build: `alr build -- -XMEDIA_PATENTED_FORMATS=enabled`.
An environment variable of that name does the same for everything that is built on a computer. `Videolib.Capabilities.Patented_Formats` tells an application which build
it has, and `Is_Patented_Format` which codecs depend on it: `Binding_Support (MP4, AVC)` is `Verified` with them and `Optional` without.
Whoever ships or uses a build that contains them has to settle the patent position for their countries. Leaving a format out does not mean
that the ones in the default build have been checked; the sections below say what is known.

## AVC / H.264

| Question | Record |
|---|---|
| Source of the code | Written in Ada for this project from Rec. ITU-T H.264 (08/2024). No existing implementation was copied, translated or linked |
| In the default build | **No**, see above |
| Patent licence included | **None** |
| Europe | A community list (Wikimedia, "Have the patents for H.264 MPEG-4 AVC expired yet?") gives January 2025 for the last European patents. To be confirmed for each country against the patent pool's list |
| United States | The same kind of source names patents active until at least the end of 2027 |
| Elsewhere | Not reviewed; Brazil and Malaysia were listed as having active patents |
| Test data | The conformance streams are fetched at test time and never redistributed (TESTING.md). The four committed samples are this project's own pictures, encoded offline |
| Owner's approval for distribution | **Open** |

The decoding of several views and of layers (M39) was written from Annexes F and G of the same Recommendation. Patents on these
extensions are younger than those on the base profiles; when they end was not reviewed.

The encoder (M37) was written from the same Recommendation. It uses no tool that the decoder does not: CABAC, B pictures and
8x8 transforms, which the Main and High profiles add to Baseline. The terms of encoders have been others than those of decoders: the
pool's licence counted encoded streams that are sold as well as programs. Methods of deciding what to encode (motion search,
rate control) are not part of the standard, so the pool's list does not cover patents on them; none was searched for.

## VP8 and VP9

| Question | Record |
|---|---|
| Source of the code | Written in Ada for this project from RFC 6386 and the VP9 specification 0.7. No existing implementation was copied, translated or linked |
| In the default build | VP8. VP9 is not, see above |
| Patent licence | Google grants anyone who implements the "WebM Specifications" a royalty-free licence to the patents it owns or can license that such an implementation necessarily infringes (webmproject.org/license/bitstream, read 2026-12-30). It says "make, use, sell", and does not tell encoders from decoders. It ends for whoever sues over an implementation of these specifications |
| What it leaves open | It is Google's alone: nobody else's patents are licensed. Its text names neither VP8 nor VP9 but "the WebM codecs" |
| Owner's approval for distribution | **Open** |

## AAC (LC, Main, SSR, LTP, HE-AAC, HE-AAC v2 and xHE-AAC)

| Question | Record |
|---|---|
| Source of the code | audiolib, written in Ada; the 3GPP TS 26.410 source was read as the specification, and FAAD2 (GPL) and FFmpeg (LGPL) for what it lacks (owner decisions 2026-12-27); none was copied or committed. Whether its copyright notice restricts such use has not been reviewed |
| In the default build | **No**, see above |
| Patent licence included | **None** |
| Patents | Secondary sources disagree: some describe those on AAC-LC as expired in the United States, a forum estimate expects the last in 2028, and Via LA's licence pool still lists AAC-LC. Nothing definite was found for Europe. Not checked for any country. The Main, SSR and LTP profiles were not looked up separately |
| Encoding | AAC-LC only, by audiolib (its M26), written from the standard's description of the stream; the choices of an encoder are not part of it, and patents on them were not searched for. `Videolib.Converting` uses it for MP4, QuickTime, MPEG-TS and AVI unless told otherwise |
| HE-AAC | Decoded by audiolib (its M15), written from the 3GPP source, FFmpeg and FAAD2, read and not copied (owner decision 2026-12-28); its patents have not been examined |
| xHE-AAC | Decoded by audiolib (its M21), written from ISO's freely available conformance material, FFmpeg and Fraunhofer's published decoder, read and not copied (owner decision 2026-12-28), and compared with ISO's reference waveforms. A format of 2012 with a licensing programme: patents in force must be expected; they have not been examined |
| Test data | Seven committed samples of this project's own signal, encoded offline; ISO's conformance streams are fetched by audiolib's tests |
| Owner's approval for distribution | **Open** |

## AC-3 and Enhanced AC-3

| Question | Record |
|---|---|
| Source of the code | audiolib, written in Ada from the public specification ETSI TS 102 366 |
| In the default build | **Yes**, with no option to leave them out |
| Patent licence included | **None** |
| Patents | Secondary sources describe those on AC-3 as expired in March 2017, and the last known United States patent on Enhanced AC-3 as expired in January 2026. Not checked for any country |
| Names | "Dolby" and "Dolby Digital" are trademarks; videolib does not use them |
| Test data | Six committed samples of this project's own signal, encoded offline; published streams are fetched by audiolib's tests |
| Owner's approval for distribution | **Open** |

## ALAC

| Question | Record |
|---|---|
| Source of the code | audiolib, written in Ada; Apple's published source (Apache License 2.0) was read as the specification (owner decision 2026-12-27) and neither copied nor committed |
| In the default build | **Yes**, with no option to leave it out |
| Patent licence included | **None** |
| Patents | The licence of Apple's source includes a patent licence for that source; whether it extends to an independent implementation is not established. Not checked for any country |
| Test data | Three committed samples of this project's own signal, encoded offline |
| Owner's approval for distribution | **Open** |

## MP3, MP2 and MP1 (MPEG audio)

| Question | Record |
|---|---|
| Source of the code | audiolib, written in Ada; minimp3 (CC0 1.0) was read as the description of the format, because ISO/IEC 11172-3 and 13818-3 are not freely available, and neither copied nor committed |
| In the default build | **Yes**, with no option to leave it out |
| Patent licence included | **None** |
| Patents | The known patents on MP3 are generally considered expired since 2017; MP2 and MP1 are older. This is from secondary sources and was not checked for any country |
| Test data | Five committed samples of this project's own signal, encoded offline by LAME and FFmpeg |
| Owner's approval for distribution | **Open** |

## DTS and DTS-HD

| Question | Record |
|---|---|
| Source of the code | audiolib, written in Ada from ETSI TS 102 114 V1.6.1. Two tables of numbers that the specification leaves out, the prediction coefficients and the high frequency vectors, were copied from FFmpeg's `libavcodec/dcadata.c` (commit bce9601c), which is under the **LGPL 2.1 or later**; the owner allowed this on 2026-12-27 and confirmed on 2027-01-02 that it is settled. The extensions (M32) are written from the same specification; what it leaves open in lossless streams and DTS Express was settled by reading FFmpeg's decoder under the owner decision of 2026-12-28 (audiolib's docs/STANDARDS.md). No code was copied. Whether such tables are protected, and what the LGPL would then ask of a distribution, has not been examined |
| What is decoded | The core, DTS-ES, DTS 96/24, DTS-HD High Resolution and Master Audio (lossless), and DTS Express. The objects of DTS:X are passed over; its channels play |
| In the default build | The core with DTS-ES and DTS 96/24. DTS-HD and DTS Express are not, see above |
| Patent licence included | **None** |
| Patents | Not checked for any country. The core was published in the 1990s; **its extensions, now decoded too, are newer (DTS-HD: 2004 and later), so patents on them may still be in force**. "DTS" is a trademark |
| Test data | Committed samples of this project's own signal, encoded offline, and of DTS Express frames from audiolib's generator; the tests here and audiolib's fetch published streams, which are not redistributed |
| Owner's approval for distribution | **Open** |

## Dolby TrueHD and MLP

| Question | Finding |
|---|---|
| Source of the code | audiolib, written in Ada. No complete description of the formats is freely available: they were learnt from FFmpeg's decoder (LGPL), whose source the owner allowed to be read on 2026-12-28. No code was copied; numbers that belong to the format, such as its table of noise, were taken over (audiolib's docs/STANDARDS.md) |
| What is decoded | Every channel of up to three substreams, bit for bit. The sound objects of Dolby Atmos and the settings for dynamic range and dialogue level are passed over |
| In the default build | MLP. TrueHD is not, see above |
| Patents | Not checked for any country. MLP was published in 1999, **TrueHD in 2005, so patents on it may still be in force**. "Dolby", "TrueHD" and "Atmos" are trademarks |
| Test data | Committed samples of this project's own signal, encoded offline by FFmpeg; the tests fetch two published streams, which are not redistributed |

## ADPCM (Microsoft and IMA)

| Question | Record |
|---|---|
| Source of the code | audiolib, written in Ada from the published format descriptions of Microsoft, the IMA and Apple |
| In the default build | **Yes**, with no option to leave it out |
| Patent licence included | **None** |
| Patents | The formats date from about 1992, so patents on them should have expired; this was not checked for any country |
| Test data | Eight committed samples of this project's own signal, encoded offline |
| Owner's approval for distribution | **Open** |

## MPEG-1 and MPEG-2 video

| Question | Record |
|---|---|
| Source of the code | videolib, written in Ada from ITU-T H.262 (02/2000), its code tables included. The sample heights of MPEG-1's aspect codes were read in FFmpeg's source (LGPL 2.1 or later, owner decision 2026-12-28); no code was copied |
| In the default build | **Yes**, with no option to leave it out |
| Patent licence included | **None** |
| Patents | The formats date from 1992 and 1995, and the patent pool for MPEG-2 has said that its last patents outside Malaysia and the Philippines ran out in 2018. This was not checked for any country |
| Test data | Nine committed files of this project's own pictures, encoded offline by FFmpeg; five published streams are fetched and not redistributed |
| Owner's approval for distribution | **Open** |

## MPEG-4 Part 2, H.263 and Microsoft MPEG-4

| Question | Record |
|---|---|
| Source of the code | videolib, written in Ada: H.263 from ITU-T H.263 (01/2005); the others after reading FFmpeg's source, which is under the **LGPL 2.1 or later** (owner decision 2026-12-28), because no specification is freely available. No code was copied. The numbers of the code tables, which define the formats, were taken from that source; whether such tables are protected has not been examined |
| In the default build | **Yes**, with no option to leave it out |
| Patent licence included | **None** |
| Patents | H.263 dates from 1996 and MPEG-4 Part 2 from 1999 to 2001, so patents of twenty years have mostly run out. Not checked for any country against the patent pool's list |
| Test data | 30 committed files of this project's own pictures, encoded offline by FFmpeg and Xvid; six published files are fetched and not redistributed |
| Owner's approval for distribution | **Open** |

## Theora, VP3, VP6 and Screen Video

| Question | Record |
|---|---|
| Source of the code | Written in Ada for this project. Theora follows Xiph's specification and Screen Video Adobe's. VP6 and the frame header of VP3 have no public specification: FFmpeg's source, which is under the **LGPL 2.1 or later**, was read by owner decision of 2026-12-28. No code was copied. The number tables of VP6, which define the format, were taken from that source; whether such tables are protected has not been examined |
| In the default build | **Yes**, with no option to leave them out |
| Patent licence included | **None**. On2 granted the public a royalty-free licence for the patents on VP3, which Theora is made of; its text has not been reviewed here |
| Patents | VP6 dates from 2003 and Screen Video from 2003 and 2005. Not reviewed for any country |
| Test data | Committed files of this project's own pictures, encoded offline by FFmpeg; Xiph's Theora test files and the files of other programs are fetched and not redistributed |
| Owner's approval for distribution | **Open** |

## VC-1, Windows Media Video 7 and 8, Windows Media Audio

| Question | Record |
|---|---|
| Source of the code | Written in Ada for this project. VC-1 follows SMPTE ST 421:2013. Windows Media Video 7 and 8, Windows Media Audio and what files of early Windows Media Video 9 encoders do otherwise have no public specification: FFmpeg's source, which is under the **LGPL 2.1 or later**, was read by owner decision of 2026-12-28. No code was copied. The number tables of these formats, which define them, were taken from that source; whether such tables are protected has not been examined. Windows Media Audio is part of audiolib |
| In the default build | Windows Media Video 7 and 8 and Windows Media Audio 1 and 2. VC-1 and Windows Media Audio Pro, Lossless and Voice are not, see above |
| Patent licence included | **None** |
| Patents | VC-1 was licensed as a pool (MPEG LA, since 2023 Via LA) with patents of many holders. Which are still in force, and those on the other formats, have not been reviewed for any country |
| Where the pictures differ from FFmpeg's | Main profile streams, by up to 25 of 255 at single samples of block edges, because videolib filters the edges as ST 421 §8.6 says and FFmpeg passes some over; pictures of half the resolution, which FFmpeg does not enlarge. Simple and Advanced profile streams are equal |
| Test data | Committed files of this project's own pictures and sound, encoded offline by FFmpeg, which has no VC-1 encoder; the VC-1 streams and the files of other programs are fetched and not redistributed |
| Owner's approval for distribution | **Open** |

## ProRes, DNxHD and DNxHR, MXF

| Question | Record |
|---|---|
| Source of the code | Written in Ada for this project from documents that SMPTE offers free of charge: RDD 36 (ProRes), ST 2019-1 (VC-3, which DNxHD and DNxHR are) and the MXF family. No other decoder's source was read for them; the number tables are those of the documents |
| In the default build | MXF. ProRes, DNxHD and DNxHR are not, see above |
| Patent licence included | **None** |
| Patents and names | Not reviewed for any country. Apple licenses ProRes to makers of products and asks for its approval; "ProRes" is a trademark of Apple, "DNxHD" and "DNxHR" are trademarks of Avid |
| Where the pictures differ from FFmpeg's | VC-3 by up to 8 of 255 at 8 bits and 22 of 1023 at 10 bits at single samples, because videolib scales the coefficients as formula 8.1 of ST 2019-1 says and FFmpeg adds a quarter of a step. ProRes by at most 1 of 1023, or 4 where a file uses levels below 4 |
| A contradiction in the standard | The weights of compression ID 1271 stand in Annex D of ST 2019-1 under a title that does not match; those of ID 1241 are used |
| Test data | Committed files of this project's own pictures, encoded offline by FFmpeg; 27 files of other programs are fetched and not redistributed |
| Owner's approval for distribution | **Open** |

## Subtitles

| Question | Record |
|---|---|
| Source of the code | Written in Ada for this project. Blu-ray, DVD and VobSub subtitles have no public specification: FFmpeg's decoders were read to learn the form of the data, by owner permission of 2026-12-28, and nothing was copied or translated. The others follow the documents named in STANDARDS.md |
| Fonts | None is shipped. The font of the tests is generated by this project |
| Patents | Not reviewed |
| Test data | 16 committed files of this project's own texts and pictures, written offline by FFmpeg and libass |
| Owner's approval for distribution | **Open** |

## Other codecs

The reviews of MJPEG, VP8, VP9, FFV1, GIF and the other audio codecs are not recorded yet; they are part of M19. HEVC and
AV1 are not implemented, and HEVC needs its own patent review before work on it starts.
