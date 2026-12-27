# Quick start

## Add the dependency

```toml
[[depends-on]]
videolib = "*"
```

During development videolib and its owner crates are pinned by path (see the root `alire.toml`).

## Probe a file

```ada
Info   : Videolib.Metadata.Media_Info;
Status : Videolib.Status_Code;
...
Videolib.Formats.Probe_File ("clip.y4m", Info, Status);
--  Info.Container, Info.Tracks (each with Kind, Codec, Support, Video.Coded_Width, ...), Info.Diagnostics
```

Probing reads a bounded prefix and allocates no frame storage. `Status` is `Ok` only when the file has a playable
video track; otherwise it gives the reason (`Unsupported_Codec`, `Protected_Content`, ...), and the file does not open
for reading, playback or thumbnails either. In a file that opens, `Track_Info.Support` says the same of each track.
`Videolib.Formats.Supported_Extensions` lists the file types for a file dialog.

## Read and decode

See the program in the README, or `examples/src/inspect_video.adb`, which also handles back-pressure:

```ada
loop
   Videolib.Decoders.Submit (Decoder, Packet, Status);
   --  Receive every frame that is ready, then resubmit if the queue was full.
   loop
      Videolib.Decoders.Receive (Decoder, Frame, Receive_Status);
      exit when Receive_Status /= Ok;
      ...
   end loop;
   exit when Status /= Need_Output;
end loop;
```

At the end of the packets call `Drain` and receive until `End_Of_Stream`. A packet need not give a frame at once: AVC
frames leave in display order, and MJPEG decodes several pictures side by side. Pass `Workers => 1` to
`Decoders.Configure` to decode on the calling task alone.

## Use the planes

```ada
procedure Show (Data : Videolib.Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout) is
begin
   --  Row Y starts at Data'First + Y * Layout.Stride and holds Layout.Row_Bytes bytes.
   ...
end Show;
...
Videolib.Frames.Read_Plane (Frame, 1, Show'Access);
```

## Make a thumbnail

```ada
Videolib.Thumbnails.Extract_File
  ("film.mkv", (Policy => Videolib.Thumbnails.At_Fraction, Numerator => 1, Denominator => 10, others => <>),
   Image, Report, Status);
```

`Image` is an `Imagelib.Image` within 256 x 256. Without a known duration the status is `Timestamp_Unavailable`; ask
for `First_Frame` then.

## Bounds and cancellation

Pass `Videolib.Limits.Default_Limits`, or a tightened copy
(`(Videolib.Limits.Default_Limits with delta Max_Session_Memory => 64 * 2**20)`). A
`Videolib.Limits.New_Token` passed in `Reader_Options.Token` or to `Decoders.Configure` can be cancelled
from another task; the operation in progress then returns `Cancelled`.
