# Writing files

videolib writes Matroska, WebM, MP4, QuickTime, AVI, MPEG transport stream, IVF, Y4M and GIF files from packets. Nothing is
decoded or encoded, so pictures and sound keep their quality; for that there is `Videolib.Converting` (ENCODING.md). Reading never writes: only `Videolib.Outputs`,
`Videolib.Writers` and `Videolib.Copying` do, when a program calls them.

| Package | Use |
|---|---|
| `Videolib.Copying` | bring a file into another container, cut parts out of it, join files, put tracks of several files together, add subtitles, chapters, tags and attachments |
| `Videolib.Writers` | write packets one by one, from a reader or from the program |
| `Videolib.Outputs` | where the bytes go: a file, memory, or a sink of the program |

```ada
Videolib.Copying.Copy_File ("film.mp4", "part.mkv", Report, Status,
                            First => Videolib.Timestamps.At_Tick (60_000_000_000),
                            Last  => Videolib.Timestamps.At_Tick (90_000_000_000));
```

`examples/copy_video TARGET SOURCE [FIRST LAST] [+ SOURCE [FIRST LAST]]...` copies, cuts and joins from the command line.

## What can be relied on

- A file is written under another name in the same folder and takes its place only when it is complete. After a failure, a full
  disk, a cancellation or an exception, a file that was there before is unchanged, and nothing half-written stays. A program
  that is killed may leave the file with the temporary name.
- `Copy_Report` names every track with what became of it. A track the container cannot store is left out and reported; when it
  was asked for by number, or when no track is left, the copy fails instead.
- A cut begins at the last picture at or before `First` that decoding can start at, and `Piece_Report.Start` says where that
  was. Sound begins with the picture. Joined pieces follow each other without a gap in the pictures; the sound at a joint is
  off by less than one of its packets.
- Pieces to be joined must have the same codecs and configurations, or the answer is `Unsupported_Feature`.
- Memory is bounded: `Max_Waiting` for packets that wait for those of another track, `Max_Packet` for one packet, and the
  tables of the file, which grow with the number of packets.

## What each container takes

| Container | Codecs left out, of those videolib reads | Good to know |
|---|---|---|
| Matroska | ADPCM of QuickTime and Flash video, Nellymoser | times are rounded to a millisecond |
| WebM | all but VP8, VP9, Vorbis, Opus and WebVTT | as Matroska |
| MP4 | Microsoft MPEG-4, Windows Media, ProRes, VC-3, Screen Video, Sorenson H.263, Theora, uncompressed pictures; Vorbis, Speex, TTA, WavPack, MLP, ADPCM, unsigned 8-bit PCM | three layouts, see below; at most 255 chapters |
| QuickTime | Windows Media, Screen Video, Theora, VP8, VP9, uncompressed YUV and gray; Vorbis, Speex, TTA, WavPack, MLP, Nellymoser, ADPCM of Flash video | not in fragments |
| AVI | Theora, VP6; Vorbis, Opus, FLAC, ALAC, TTA, WavPack, E-AC-3, TrueHD, MLP, Nellymoser, some kinds of PCM and ADPCM | OpenDML, beyond 4 GiB; pictures at a constant rate, dropped ones as empty chunks; the output must be able to change bytes |
| Transport stream | all but MPEG-1, MPEG-2, MPEG-4 Part 2, H.264, VC-1 Advanced; MP1 to MP3, AAC, AC-3, E-AC-3, DTS, TrueHD; Blu-ray and DVB subtitles | no titles, tags or chapters |
| IVF | all but VP8 and VP9, one track | |
| Y4M | all but progressive uncompressed pictures of 8 bits, one track | |
| GIF | all but GIF, one track | |

`Writers.Can_Store` answers for a track. MP4 and QuickTime files have their tables at the end (`Index_Last`), at the front
(`Index_First`, for files that are played while they are received; the output must be a file or memory), or, MP4 only, in pieces
(`Fragments`; for sinks that take bytes only once).

## Limits

- A track whose configuration changes on the way is refused.
- The second and later pieces of H.264 begin at an IDR picture, which may be much earlier than asked for; without one the copy
  is refused.
- AVI has no place for the exact beginning and end of sound: a few milliseconds of what an encoder adds may be heard. Pictures
  may start up to 0.2 seconds later, together with the sound. A hole of 40 ms or more in coded sound is refused.
- Transport streams and AVI cannot mark the sound that a decoder needs before it is heard. Fragmented MP4 does not keep how
  much of the last sound packet is silent.
- Where the source counts in milliseconds, the length of the sound may be off by one sample.
- After a cut, chapters may be off by a few pictures.
- Every view and layer of H.264 is copied. MP4, QuickTime and Matroska describe them in `mvcC` or `svcC`; Matroska's
  `StereoMode` is not written.
- Subtitles to add are SRT and WebVTT. A file with sound alone cannot be a source, since videolib does not open it.
- Turned and mirrored pictures stay so in Matroska, WebM, MP4 and QuickTime; the other containers cannot say it.

## Evidence

M35-01 writes each of 251 sample files into each container and compares pictures, times and sound with the original through
videolib itself; M35-02 covers cuts, joins, full and failing sinks, and cancellation. An independent reader was used by hand:
on 2026-12-30, FFmpeg 6.1.1 decoded the copies of 245 files in ten layouts. Pictures equalled those of the originals; where
the count differed, FFmpeg had lost the last picture of the original (three Xvid files in AVI). Differences in sound were
FFmpeg's own treatment of what is not to be heard at either end of a track. It has no name for Screen Video 2 in Matroska and
does not play that copy. Pictures turned and mirrored in all
eight ways were shown right from Matroska, WebM and MP4. Of 21 cuts and joins it decoded every picture in order, 40 ms apart, without an error, and the sound at
the joints was at most 13 ms from its place.
