private with Videolib.Internal.Shared_Objects;

package Videolib.Limits is

   --  @summary
   --  Resource, work, queue and time policy, and cooperative cancellation.
   --  @description
   --  A Limit_Set bounds what one session (a reader, decoder, playback session or thumbnail request) may
   --  cost. Limits never grow in response to file content. A caller may tighten any limit; Tighten combines
   --  two sets field by field, and Is_Valid checks a set against the implementation's hard maxima, so a set
   --  cannot be widened past what the implementation is designed for.
   --
   --  Work units are documented in docs/SECURITY.md: one unit per byte read, per parsed element or table
   --  entry, per entropy symbol, per decoded block and per output byte; failing and skipped paths are charged
   --  too. The work limit is always active; a wall-clock deadline is optional.
   --
   --  A Cancellation_Token is a shared flag. Copies of a token designate the same flag, so a caller keeps one
   --  copy and passes another to an operation; Cancel on any copy is seen by all, from any task. Long
   --  operations check it at read boundaries, per syntax loop, per row, slice or tile, at queue waits and at
   --  least every 4096 bounded primitive iterations.

   --  The policy for one session.
   --  @field Max_Side The longest coded side a frame may declare, in pixels.
   --  @field Max_Frame_Pixels The most pixels a frame may declare.
   --  @field Max_Session_Memory The most bytes live at once, charged before allocation: payloads, indexes,
   --  metadata, entropy tables, decoded and reference surfaces, RGBA conversions, queued outputs and scratch.
   --  @field Max_Packet_Bytes The largest compressed packet.
   --  @field Max_Compressed_Queue_Bytes The most compressed bytes queued at once.
   --  @field Max_Output_Queue_Frames The most decoded frames queued for output.
   --  @field Max_Reference_Frames The most reference pictures a decoder keeps.
   --  @field Max_Packet_Queue The most packets queued at once.
   --  @field Max_Tracks The most tracks a container may declare.
   --  @field Max_Metadata_Bytes The most metadata bytes kept (tags, chapters, names).
   --  @field Max_Metadata_Field The longest single metadata field kept; longer ones are truncated.
   --  @field Max_Parse_Depth The deepest container nesting accepted.
   --  @field Max_Index_Entries The most index and sample-table entries, all tracks combined.
   --  @field Max_Probe_Read_Bytes The most bytes Open and Probe may read (random reads are charged).
   --  @field Max_Seek_Scan_Bytes The most bytes one seek may scan without an index.
   --  @field Max_Seek_Scan_Packets The most packets one seek may scan or pre-roll.
   --  @field Max_Workers The most tasks the library runs for one decoder or playback session besides the
   --  caller's: a session's asynchronous worker and a decoder's helper tasks (Workers - 1) together.
   --  @field Max_Events The most queued playback events.
   --  @field Max_Work_Units The most work units one operation may charge.
   --  @field Max_Subtitle_Bytes The largest subtitle file or subtitle track text parsed at once.
   --  @field Max_Picture_Subtitle_Bytes The largest file or track of picture subtitles decoded at once.
   --  @field Max_Font_Bytes The most bytes of fonts that one source of subtitles may bring along.
   --  @field Max_Cues The most cues one subtitle track may hold.
   --  @field Max_Cue_Bytes The longest cue text, identifier or settings list, in bytes.
   --  @field Regular_Only Require an opened regular file with no final symbolic link for path inputs.
   type Limit_Set is record
      Regular_Only               : Boolean := False;
      Max_Side                   : Positive := 8_192;
      Max_Frame_Pixels           : Positive_64 := 33_177_600;
      Max_Session_Memory         : Byte_Count := 512 * 1024 * 1024;
      Max_Packet_Bytes           : Byte_Count := 32 * 1024 * 1024;
      Max_Compressed_Queue_Bytes : Byte_Count := 32 * 1024 * 1024;
      Max_Output_Queue_Frames    : Positive := 4;
      Max_Reference_Frames       : Positive := 16;
      Max_Packet_Queue           : Positive := 64;
      Max_Tracks                 : Positive := 64;
      Max_Metadata_Bytes         : Byte_Count := 4 * 1024 * 1024;
      Max_Metadata_Field         : Byte_Count := 64 * 1024;
      Max_Parse_Depth            : Positive := 32;
      Max_Index_Entries          : Natural_64 := 1_000_000;
      Max_Probe_Read_Bytes       : Byte_Count := 64 * 1024 * 1024;
      Max_Seek_Scan_Bytes        : Byte_Count := 128 * 1024 * 1024;
      Max_Seek_Scan_Packets      : Natural_64 := 8_192;
      Max_Workers                : Positive := 4;
      Max_Events                 : Positive := 256;
      Max_Work_Units             : Natural_64 := 250_000_000;
      Max_Subtitle_Bytes         : Byte_Count := 16 * 1024 * 1024;
      Max_Picture_Subtitle_Bytes : Byte_Count := 256 * 1024 * 1024;
      Max_Font_Bytes             : Byte_Count := 128 * 1024 * 1024;
      Max_Cues                   : Positive := 100_000;
      Max_Cue_Bytes              : Byte_Count := 16 * 1024;
   end record;

   --  The default policy (plan section 6).
   Default_Limits : constant Limit_Set := (others => <>);

   --  The fuzzing profile: 64 MiB live memory, 1024 x 1024 frames, one million work units.
   Fuzz_Limits : constant Limit_Set :=
     (Default_Limits with delta
        Max_Side           => 1_024,
        Max_Frame_Pixels   => 1_048_576,
        Max_Session_Memory => 64 * 1024 * 1024,
        Max_Packet_Bytes   => 8 * 1024 * 1024,
        Max_Compressed_Queue_Bytes => 8 * 1024 * 1024,
        Max_Probe_Read_Bytes => 16 * 1024 * 1024,
        Max_Seek_Scan_Bytes => 16 * 1024 * 1024,
        Max_Work_Units     => 1_000_000,
        Max_Subtitle_Bytes => 1024 * 1024,
        Max_Picture_Subtitle_Bytes => 8 * 1024 * 1024,
        Max_Font_Bytes     => 8 * 1024 * 1024,
        Max_Cues           => 10_000);

   --  The implementation's hard maxima: no limit may be raised beyond these.
   Hard_Maxima : constant Limit_Set :=
     (Regular_Only               => False,
      Max_Side                   => 65_535,
      Max_Frame_Pixels           => 2 ** 31 - 1,
      Max_Session_Memory         => 2 ** 40,
      Max_Packet_Bytes           => 2 ** 30,
      Max_Compressed_Queue_Bytes => 2 ** 31,
      Max_Output_Queue_Frames    => 64,
      Max_Reference_Frames       => 32,
      Max_Packet_Queue           => 4_096,
      Max_Tracks                 => 1_024,
      Max_Metadata_Bytes         => 2 ** 28,
      Max_Metadata_Field         => 2 ** 24,
      Max_Parse_Depth            => 64,
      Max_Index_Entries          => 2 ** 32,
      Max_Probe_Read_Bytes       => 2 ** 34,
      Max_Seek_Scan_Bytes        => 2 ** 36,
      Max_Seek_Scan_Packets      => 2 ** 24,
      Max_Workers                => 8,
      Max_Events                 => 65_536,
      Max_Work_Units             => 2 ** 50,
      Max_Subtitle_Bytes         => 2 ** 30,
      Max_Picture_Subtitle_Bytes => 2 ** 32,
      Max_Font_Bytes             => 2 ** 30,
      Max_Cues                   => 10_000_000,
      Max_Cue_Bytes              => 2 ** 24);

   --  Whether every field of a set is within the hard maxima.
   --  @param Set The limits.
   --  @return True when the set is usable.
   function Is_Valid (Set : Limit_Set) return Boolean;

   --  The field-by-field minimum of two sets: a caller tightens Current with Requested.
   --  @param Current The limits in force.
   --  @param Requested The caller's limits.
   --  @return Each field the smaller of the two.
   function Tighten (Current, Requested : Limit_Set) return Limit_Set;

   --  A shared cooperative cancellation flag.
   type Cancellation_Token is tagged private;

   --  A new token, not cancelled, separate from every other token.
   --  @return The token.
   function New_Token return Cancellation_Token;

   --  Set the flag. Safe from any task; idempotent.
   --  @param Token The token; a token never created by New_Token is ignored.
   procedure Cancel (Token : Cancellation_Token);

   --  Whether the flag is set.
   --  @param Token The token.
   --  @return True after Cancel; False for a token never created by New_Token.
   function Is_Cancelled (Token : Cancellation_Token) return Boolean;

   --  Whether the token was created by New_Token.
   --  @param Token The token.
   --  @return True when it designates a flag.
   function Is_Active (Token : Cancellation_Token) return Boolean;

   --  A token designating no flag: never cancelled.
   --  @return The null token.
   function No_Token return Cancellation_Token;

private
   type Flag_Cell is record
      Set : Boolean := False with Atomic;
   end record;

   package Flags is new Videolib.Internal.Shared_Objects (Flag_Cell);

   type Cancellation_Token is tagged record
      Flag : Flags.Handle;
   end record;
end Videolib.Limits;
