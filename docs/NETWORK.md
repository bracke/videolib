# Video over the network

The packages under `Videolib.Network` play video from HTTP and HTTPS servers and from cameras (M34). Nothing else in videolib
opens a connection.

| Package | What for | Give it to |
|---|---|---|
| `Files` | one file over HTTP or HTTPS, read in ranges | `Sources.Open_Adapter`, then `Readers.Open` or `Playback.Open_Source` |
| `Streams` | HTTP Live Streaming (`.m3u8`) and MPEG-DASH (`.mpd`), recorded and live | `Players.Play_Feed`, `Playback.Open_Feed`, `Readers.Open_Feed` |
| `RTSP_Streams` | cameras and servers that speak RTSP | the same |
| `Rules` | which addresses are allowed, and the limits of every transfer | every `Open` |

```ada
Stream : aliased Videolib.Network.Streams.Stream;
Player : Videolib.Players.Player;
…
Stream.Open ("https://example.org/film/master.m3u8", (others => <>), Status);
if Status = Ok then
   Videolib.Players.Play_Feed (Player, Stream, Status);
end if;
```

`examples/play_stream ADDRESS` does this without a window. A program that opens addresses it does not know should read the
part on the network in [SECURITY.md](SECURITY.md).

## What works

- **Files:** ranges, a bounded cache, going on after a broken connection, and a check that the file did not change. A
  server without ranges is read once from the start, without seeking.
- **HLS** (RFC 8216, versions to 13): master and media playlists; transport streams, fragmented MP4 and plain sound
  files; byte ranges; sound in playlists of its own; discontinuities; AES-128 of whole segments; recorded, growing
  and live playlists.
- **DASH:** static and dynamic manifests; `SegmentTemplate` with durations and timelines, `SegmentList`, `SegmentBase`;
  several periods; fragmented MP4 and WebM.
- **Quality** follows the measured throughput and what is loaded ahead, between bounds the program sets, or is chosen with
  `Choose`. It changes at the start of a segment.
- **RTSP** (RFC 2326): H.264, MPEG-1, MPEG-2 and MPEG-4 Part 2; AAC, MPEG audio and G.711; over the connection itself or
  UDP, with lost and reordered packets; passwords by digest; pausing and seeking in recordings.

`State` and `Take_Event` tell how a stream is doing: waiting, the throughput, the quality, segments that were missed.

## What does not

- Streams under a protection system (DRM, SAMPLE-AES) are refused with `Protected_Content`; streams of sound only are refused.
- HEVC and AV1 are not decoded; a stream that offers H.264 or VP9 as well plays with those.
- Subtitles inside a stream or in renditions of their own are not shown by a player's `Show_Subtitles`.
- One sound language is chosen when a stream is opened (`Language`).
- A download is not given up halfway for a lower quality.
- DASH: `xlink` other than one that resolves to nothing, dependent representations and unknown essential properties are
  refused or left out; only the first `BaseURL` is used; qualities in different adaptation sets are not offered as
  alternatives of each other; WebM files in one piece need an index range. Manifests must be UTF-8 without a document
  type.
- RTSP: no encryption (`rtsps`), multicast, transport streams in RTP, interleaved modes of H.264 and AAC, or media from
  another machine than the server. H.264 that never sends a key picture or a recovery point cannot start.
  Nothing tells where the key pictures are, so a seek may land on an earlier one than the last before the target.

## Shared libraries

httpclient can be built as a static library only. A program that builds videolib as a shared library (`relocatable`) therefore
has to give gprbuild `--unchecked-shared-lib-imports` and compile everything with `-fPIC`
([DEPENDENCIES.md](DEPENDENCIES.md)).

## Evidence

Tests against servers written in Ada in `tests/src` (HTTP and RTSP): the pictures and sound of files, HLS, DASH and RTSP equal
those of the same file, seeks included (M34-01); slow, broken, silent and hostile servers end in a status within the
limits (M34-02); an hour of a live stream runs in fixed memory at many times its speed (M34-03). The segments and RTP packets
were made by FFmpeg. By hand, on 2026-12-30, `play_stream` played H.264 with AAC and MPEG-4 with MP3 from VLC's RTSP
server, and HLS and DASH from Python's web server. HTTPS rests on the tests of httpclient and ssllib.
