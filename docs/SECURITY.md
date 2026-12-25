# Security, resources and limits

Input bytes are untrusted, whatever their source; caller adapters are trusted code whose data is untrusted
(§6). videolib parses inert data only: no scripting, no external references, no attachment extraction, no
network or file access other than the source the caller opened.

## Limits

`Videolib.Limits.Limit_Set` holds every bound; `Default_Limits` are the values of §6, `Fuzz_Limits` the
fuzz profile, `Hard_Maxima` the largest values `Is_Valid` accepts. `Tighten` takes the field-wise minimum.
File content never raises a limit.

| Field | Default | Fuzz | Enforced by |
|---|---:|---:|---|
| `Max_Side` | 8192 | 1024 | demultiplexers at open, raw decoder at configure |
| `Max_Frame_Pixels` | 33,177,600 | 1,048,576 | same |
| `Max_Session_Memory` | 512 MiB | 64 MiB | the session account of every reader and decoder |
| `Max_Packet_Bytes` | 32 MiB | 8 MiB | `Containers.Read_Payload`, `Packets.Create` |
| `Max_Compressed_Queue_Bytes` | 32 MiB | 8 MiB | packet queues (M10) |
| `Max_Output_Queue_Frames` | 4 | 4 | decoder output queue (`Need_Output`) |
| `Max_Reference_Frames` | 16 | 16 | codecs with references (M11+) |
| `Max_Packet_Queue` | 64 | 64 | packet queues (M10) |
| `Max_Tracks` | 64 | 64 | demultiplexers |
| `Max_Metadata_Bytes`, `Max_Metadata_Field` | 4 MiB, 64 KiB | same | `Containers.Clean_Text` and metadata parsers |
| `Max_Parse_Depth` | 32 | 32 | nested containers (M4+) |
| `Max_Index_Entries` | 1,000,000 | same | every index (Y4M frame index now) |
| `Max_Probe_Read_Bytes` | 64 MiB | 16 MiB | added to the reader's work budget for opening |
| `Max_Seek_Scan_Bytes`, `Max_Seek_Scan_Packets` | 128 MiB, 8192 | 16 MiB, 8192 | packet scans while seeking without an index (M4+) |
| `Max_Workers`, `Max_Events` | 2, 256 | same | playback (M10) |
| `Max_Work_Units` | 250 million | 1 million | every operation's work budget |

## Memory accounting

Every allocation that depends on input is reserved on the session account before it is made and released
when the last handle to it goes: buffers are charged their length plus 64 bytes of overhead, index entries 8
bytes each. A failed reservation is `Over_Limit`; a failed allocation (`Storage_Error`, or a failure injected
by tests) rolls the reservation back and is `Out_Of_Memory`. `Accounting` of readers and decoders returns
live and peak charge.

## Work units

A work budget is charged before work is done and is never charged zero for a step that makes progress:

| Work | Units |
|---|---|
| Reading from a source through a demultiplexer | bytes read + 1 per read call |
| Raw decode | stored frame bytes |
| Index construction (Y4M) | the bytes of each `FRAME` line read |

A reader's budget, `Max_Probe_Read_Bytes + Max_Work_Units`, covers opening and is restarted for each
`Next_Packet` and each `Seek`; a decoder's, `Max_Work_Units`, is restarted for each `Submit` and `Drain`. So
long playback is not charged forever against one operation, while a single hostile operation is bounded.
Exhaustion is `Over_Limit` (diagnostic `Work_Limit`). Codec milestones add their units (symbols, blocks,
filter operations) to this table before they are implemented.

## Cancellation and deadlines

`Cancellation_Token` is a shared atomic flag; budgets check it on every charge, so cancellation is seen at
the next read or decode step. An optional monotonic deadline (`Work_Budget.Start`) is checked at most every
4096 charges. A caller adapter that never returns cannot be interrupted: adapters must cooperate.

## Validation rules

Every size and offset is checked before use with explicit arithmetic (`Videolib.Internal.Checked`, 256-bit
products for time); overflow is a status, never wrap-around. Text is validated UTF-8 (invalid sequences
replaced by U+FFFD), bounded and cut at character boundaries. Readers never return bytes they did not read:
a short source is `Truncated`, never zero-filled. Unknown optional syntax is skipped only with a validated
length; unsupported mandatory syntax is refused before any frame is marked decoded.

## Verification

Malformed and truncated cases of every format have named tests; `fuzz_video` mutates every fixture (bit
flips, boundary bytes, truncation, insertion, deletion, duplication, size-field corruption) under
`Fuzz_Limits` and fails on any exception or an input slower than 5 seconds; `check_all` runs it.
