# API overview

Every public declaration carries a GNATdoc comment; `alr exec -- gnatdoc -P docs/public_docs.gpr --style
leading --generate public --backend html -O obj/docs/html` renders them. This page gives the contracts that
span packages.

## Statuses

Operations report a `Videolib.Status_Code` through an `out` parameter and do not raise for bad input.
`Control_Status` values (`Ok`, `End_Of_Stream`, `Need_Input`, `Need_Output`, `Would_Block`) describe progress;
`Unsupported_Status` values say what is not supported; `Damage_Status` values say the input is damaged;
the rest are limits, I/O, state and cancellation. ERRORS.md lists all of them and all diagnostic codes.
Exceptions signal programming errors (a violated precondition), never media problems.

## Ownership

- A `Source` opened by the caller stays the caller's; a reader opened on it holds a lease, and `Close` of
  the source is `Invalid_State` while leased. `Open_File`/`Open_Memory` of a reader own their source.
- An adapter must outlive the source it is opened on and must not call back into it (that is refused with
  `Invalid_State`).
- `Packet` and `Frame` are reference-counted: assignment shares, `Release` drops one reference, the last
  reference frees the storage and returns its memory charge. They remain valid after the reader, decoder
  and source are closed.

## Reading

`Videolib.Readers.Open*` detects the container, opens it within `Max_Probe_Read_Bytes`, and selects by
default the first supported video track (audio and subtitles only when `Reader_Options` asks).
`Next_Packet` returns packets of selected tracks in file order, `End_Of_Stream` at the end (stable), or a
failure after which the reader is `Failed`. `Seek` takes nanoseconds and lands on a sync point
(`Previous_Sync`/`Next_Sync`).

Readers never repeat an animation: after the last frame they return `End_Of_Stream`. The repetition a GIF
signals is reported in `Media_Info.Repetition` (kind and stored count, unchanged); `Repetition.Progresses` is
False when the animation's total duration is zero, and a caller that repeats must not loop it. Zero frame
durations (GIF delays of 0) are delivered as zero; how long to show such a frame is the caller's policy, and the
library applies none.

## Decoding

`Videolib.Decoders.Configure` takes a `Track_Info` (from `Readers.Inspect`) and the container kind.
`Submit` decodes one packet in decode order (`Need_Output` when the output queue is full — receive, then
resubmit the same packet); `Receive` returns frames in presentation order (`Need_Input` when none is ready);
`Drain` flushes delayed frames, after which `Receive` ends with `End_Of_Stream`; `Reset` discards state and
starts a new generation; a fatal error leaves the decoder `Failed` until `Reset`.

## Frames

`Videolib.Frames.Info` gives the layout (`Videolib.Pixel_Formats.Frame_Layout`: format, depth, planes with
width, height, row bytes, stride and offset), visible size, sample aspect, colour description, timestamps,
generation and sequence. `Read_Plane` passes a read-only view of one plane; `Copy_Plane` copies into caller
storage with a caller stride; `Sample` reads one sample (16-bit formats little-endian). `Interlaced` says
the picture holds two interleaved fields, as signalled; videolib never deinterlaces.

## Rendering

`Videolib.Rendering.Render` turns a frame into an `Imagelib.Image` (R, G, B, A bytes, straight alpha,
top-left row-major, no row padding); `Render_To` writes the same rows into caller storage at a caller
stride, after checking the storage before doing any work; `Output_Size` predicts the size. The steps are
fixed: visible rectangle, colour conversion (frame metadata, overridden by `Render_Options.Colour`, then the
documented fallback), chroma interpolation at the signalled siting (`Linear_Chroma`) or replication
(`Nearest_Chroma`), display orientation (`Orient`), sample aspect on the width (`Correct_Aspect`), then the
output size of `Mode` (`Display_Size`, `Fit_Within` a box, enlarging only with `Upscale`, or `Exact_Size`)
made by `Imagelib.Scale`. The report gives the size, the colour description used and the diagnostics. HDR
transfers and interlaced pictures are refused unless `Allow_HDR` or `Interleaved_Fields` asks otherwise;
primaries are reported, never converted.
