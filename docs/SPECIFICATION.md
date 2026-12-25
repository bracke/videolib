# Specification

The normative specification of videolib is **docs/IMPLEMENTATION_PLAN.md**, sections 1–8 and 10–14 (the
requirements), with section 9 giving the milestone order and acceptance criteria. That document is kept as
adopted on 2026-12-24 and is not edited to match the code; this file records the decisions taken where the
specification leaves a choice, and every clarification made while implementing it. A decision here never
widens a requirement.

## Decisions and clarifications

| Topic | Specification | Decision |
|---|---|---|
| Rounding of rescaled time | §5.7: exact rational arithmetic | `Videolib.Timestamps.Rescale` floors by default (`Toward_Negative`); `Toward_Positive` and `Nearest_Half_Down` (ties to the earlier tick) are selectable. Intermediates are 128-bit, products 256-bit; a result that does not fit `Tick` is `Over_Limit`, never wrapped. |
| Normalised timeline | §5.7 | Nanoseconds (`Videolib.Timestamps.Nanoseconds`); seek targets and seek results are in nanoseconds, packet and frame timestamps in their track's time base. |
| Y4M high bit depth | §3.2 lists 8-bit modes only | `C420p10` and every other unlisted chroma mode is refused with `Unsupported_Profile` and diagnostic `Y4M_Unsupported_Chroma`, at open, before any allocation. |
| Y4M interlacing | §3.2 progressive only | A header `It`, `Ib` or `Im`, or a frame parameter `I` other than `p`, is `Unsupported_Feature` (`Y4M_Interlaced`). `Ip` and `I?` are accepted as progressive. |
| Y4M frame count | not stated in the format | The format records no frame count; `Track_Info.Count_Known` is False. |
| Y4M seeking | §5.7 | Every Y4M frame is a sync point. The reader builds a frame-offset index lazily by reading only the 6-byte-or-longer `FRAME` lines; the index is charged 8 bytes per entry and bounded by `Max_Index_Entries`. |
| Odd-width YUY2 | §3.3 raw formats | A raw YUY2 track of odd width is `Malformed` (the format cannot represent it). |
| Raw payload size | §3.3 | A raw packet must be exactly the stored frame size, padding of the last row included; any other size is `Malformed` (`Raw_Size_Mismatch`). |
| Decoded frame stride | §5.6 | Decoded frames have rows aligned to 16 bytes; layouts are always reported, never assumed. |
| Reader reuse | §5.3 | `Open` requires a closed reader (`Invalid_State` otherwise); `Close` is idempotent. A failed `Open` leaves the reader closed. |
| Generation | §5.7, §5.9 | A reader's generation increases on `Open`, `Seek` and `Select_Tracks`; a decoder's on `Reset`. Frames carry the decoder generation. |
| Forward-only sources | §5.2 | Adapters without seeking keep a 64 KiB look-back window; reads before the window are `Not_Seekable`, never fabricated. |
| Support vocabulary | §12 | `Planned`, `Implemented_Unverified`, `Verified`, `Unsupported`; only `Verified` is advertised. |
