with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;
with Videolib.Colour;
with Videolib.Frames;
with Videolib.Pixel_Formats;
with Videolib.Sources;
with Videolib.Tracks;
with Videolib.Internal.Sound_Streams;
with Videolib.Internal.Speaker_Layouts;
with Videolib.Internal.Video_Tags;
with Videolib.Internal.Packet_Bridge;
with Zlib;

package body Videolib.Internal.Containers.MP4 is

   use Ada.Strings.Unbounded;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Videolib.Tracks.Track_Kind;
   use Videolib.Diagnostics;

   type Integer_64 is range -2 ** 63 .. 2 ** 63 - 1;

   procedure Free_State is new Ada.Unchecked_Deallocation (Track_State, Track_Access);

   --  The memory charged for one track: its six table windows and bookkeeping.
   Track_Bytes : constant Byte_Count := 6 * Window_Bytes + 1024;

   --  The largest sample description read.
   Max_Entry_Bytes : constant := 65_536;

   --  Decode times are kept below this bound, so that offsets and edit shifts cannot overflow a tick.
   Time_Limit : constant Natural_64 := 2 ** 61;

   --  QuickTime sample entries, and the boxes in their wave atom, that name the WAVE formats of ADPCM.
   MS_ADPCM  : constant String := "ms" & Character'Val (0) & Character'Val (2);
   IMA_ADPCM : constant String := "ms" & Character'Val (0) & Character'Val (16#11#);

   --  An unbounded parent: the box extends to the end of an unsized source.
   Unbounded_End : constant Byte_Count := Byte_Count'Last;

   ---------------------------------------------------------------------------------------------------------
   --  Bytes

   --  Big-endian unsigned value of Count bytes of Data from First. Count is at most 8 and the value must be
   --  below 2 ** 63 (callers check the first byte of 8-byte values).
   function BE (Data : Byte_Array; First : Byte_Offset; Count : Positive) return Natural_64 is
      Value : Natural_64 := 0;
   begin
      for I in First .. First + Byte_Offset (Count) - 1 loop
         Value := Value * 256 + Natural_64 (Data (I));
      end loop;
      return Value;
   end BE;

   --  Two's-complement value of a 32-bit field.
   function Signed_32 (Value : Natural_64) return Integer_64 is
     (if Value >= 2 ** 31 then Integer_64 (Value) - 2 ** 32 else Integer_64 (Value));

   --  Two's-complement value of a 16-bit field.
   function Signed_16 (Value : Natural_64) return Integer_64 is
     (if Value >= 2 ** 15 then Integer_64 (Value) - 2 ** 16 else Integer_64 (Value));

   function Four_CC (Data : Byte_Array; First : Byte_Offset) return String is
      Text : String (1 .. 4);
   begin
      for I in Text'Range loop
         Text (I) := Character'Val (Data (First + Byte_Offset (I) - 1));
      end loop;
      return Text;
   end Four_CC;

   --  A box type made printable for diagnostics.
   function Printable (Kind : String) return String is
      Text : String := Kind;
   begin
      for C of Text loop
         if C not in ' ' .. '~' then
            C := '?';
         end if;
      end loop;
      return Text;
   end Printable;

   ---------------------------------------------------------------------------------------------------------
   --  Boxes

   --  A box: Start is its first byte, Data its payload, Finish one past its last byte.
   type Box is record
      Kind   : String (1 .. 4) := "    ";
      Start  : Byte_Count := 0;
      Data   : Byte_Count := 0;
      Finish : Byte_Count := 0;
      To_End : Boolean := False;
   end record;

   function Payload_Size (B : Box) return Byte_Count is (B.Finish - B.Data);

   --  Read the box header at Position inside a parent ending at Limit. End_Of_Stream when Position is the
   --  end of an unsized source.
   procedure Read_Header
     (Env      : in out Environment;
      Position : Byte_Count;
      Limit    : Byte_Count;
      B        : out Box;
      Status   : out Status_Code)
   is
      Head : Byte_Array (0 .. 31);
      Last : Byte_Offset;
      Size : Natural_64;
      Used : Byte_Count := 8;
   begin
      B := (others => <>);
      B.Start := Position;
      if Limit /= Unbounded_End and then Limit - Position < 8 then
         Add (Env.Diagnostics, Mp4_Bad_Box, Detail => "box header beyond its parent",
              Offset => Long_Long_Integer (Position));
         Status := Malformed;
         return;
      end if;
      declare
         Wanted : constant Byte_Offset :=
           (if Limit = Unbounded_End then 32 else Byte_Offset (Byte_Count'Min (32, Limit - Position)));
      begin
         Read_Available (Env, Position, Head (0 .. Wanted - 1), Last, Status);
      end;
      if Status /= Ok then
         return;
      elsif Last < 0 and then Limit = Unbounded_End then
         Status := End_Of_Stream;
         return;
      elsif Last < 7 then
         Add (Env.Diagnostics, Mp4_Bad_Box, Detail => "box header incomplete", Offset => Long_Long_Integer (Position));
         Status := Truncated;
         return;
      end if;
      B.Kind := Four_CC (Head, 4);
      Size := BE (Head, 0, 4);
      if Size = 1 then
         if Last < 15 then
            Add (Env.Diagnostics, Mp4_Bad_Box, Detail => "64-bit box size incomplete",
                 Offset => Long_Long_Integer (Position));
            Status := Truncated;
            return;
         elsif Head (8) >= 16#80# then
            Add (Env.Diagnostics, Mp4_Bad_Box, Detail => "64-bit box size out of range",
                 Offset => Long_Long_Integer (Position));
            Status := Malformed;
            return;
         end if;
         Size := BE (Head, 8, 8);
         Used := 16;
      end if;
      if B.Kind = "uuid" then
         Used := Used + 16;
         if Last < Byte_Offset (Used) - 1 then
            Add (Env.Diagnostics, Mp4_Bad_Box, Detail => "uuid box header incomplete",
                 Offset => Long_Long_Integer (Position));
            Status := Truncated;
            return;
         end if;
      end if;
      B.Data := Position + Used;
      if Size = 0 then
         --  The box extends to the end of its parent (the file at the top level).
         B.Finish := Limit;
         B.To_End := True;
      elsif Size < Natural_64 (Used) then
         Add (Env.Diagnostics, Mp4_Bad_Box, Detail => "box size" & Natural_64'Image (Size) & " below its header",
              Offset => Long_Long_Integer (Position));
         Status := Malformed;
         return;
      elsif Limit /= Unbounded_End and then Size > Natural_64 (Limit - Position) then
         Add (Env.Diagnostics, Mp4_Box_Overflow, Detail => "box " & Printable (B.Kind) & " beyond its parent",
              Offset => Long_Long_Integer (Position));
         Status := Malformed;
         return;
      elsif Natural_64 (Byte_Count'Last - Position) < Size then
         Add (Env.Diagnostics, Mp4_Box_Overflow, Detail => "box size out of range",
              Offset => Long_Long_Integer (Position));
         Status := Malformed;
         return;
      else
         B.Finish := Position + Byte_Count (Size);
      end if;
      Status := Ok;
   end Read_Header;

   --  Call Process for each child of Parent, at nesting Depth (the parent's depth plus one).
   procedure Children
     (Env     : in out Environment;
      Parent  : Box;
      Start   : Byte_Count;
      Depth   : Positive;
      Process : not null access procedure (Child : Box; Status : in out Status_Code);
      Status  : out Status_Code)
   is
      Position : Byte_Count := Start;
      Child    : Box;
   begin
      Status := Ok;
      if Depth > Env.Bounds.Max_Parse_Depth then
         Add (Env.Diagnostics, Depth_Limit, Detail => "box nesting beyond Max_Parse_Depth",
              Offset => Long_Long_Integer (Parent.Start));
         Status := Over_Limit;
         return;
      end if;
      while Position < Parent.Finish loop
         if Parent.Finish - Position < 8 then
            --  A QuickTime terminator: four zero bytes closing a container.
            declare
               Tail : Byte_Array (0 .. Byte_Offset (Parent.Finish - Position) - 1);
            begin
               Read_Exact (Env, Position, Tail, Status);
               if Status /= Ok then
                  return;
               elsif Tail'Length /= 4 or else (for some V of Tail => V /= 0) then
                  Add (Env.Diagnostics, Mp4_Bad_Box, Detail => "bytes after the last box of " & Printable (Parent.Kind),
                       Offset => Long_Long_Integer (Position));
                  Status := Malformed;
               end if;
               return;
            end;
         end if;
         Read_Header (Env, Position, Parent.Finish, Child, Status);
         if Status /= Ok then
            return;
         end if;
         Process (Child, Status);
         if Status /= Ok then
            return;
         end if;
         Work_Budget.Charge (Env.Work, 1, Status);
         if Status /= Ok then
            return;
         end if;
         Position := Child.Finish;
      end loop;
   end Children;

   ---------------------------------------------------------------------------------------------------------
   --  Tables

   function Table_Bytes (T : Table) return Byte_Count is
     (if T.Field_Bits > 0 then Byte_Count ((T.Count * Natural_64 (T.Field_Bits) + 7) / 8)
      else Byte_Count (T.Count) * Byte_Count (T.Entry_Bytes));

   --  Read Count (1 to 8) bytes at table byte position Position as a big-endian value.
   procedure Field
     (Env      : in out Environment;
      T        : in out Table;
      Position : Byte_Count;
      Count    : Positive;
      Value    : out Natural_64;
      Status   : out Status_Code)
   is
      Length : constant Byte_Count := Byte_Count (Count);
   begin
      Value := 0;
      if Position + Length > Table_Bytes (T) then
         raise Program_Error with "table field beyond its table";
      end if;
      if Position < T.Window_First or else Position + Length > T.Window_First + T.Window_Length then
         T.Window_First := Position;
         T.Window_Length := Byte_Count'Min (Window_Bytes, Table_Bytes (T) - Position);
         Read_Exact (Env, T.Offset + Position, T.Window (0 .. Byte_Offset (T.Window_Length) - 1), Status);
         if Status /= Ok then
            T.Window_Length := 0;
            if Status = End_Of_Stream then
               Status := Truncated;
            end if;
            return;
         end if;
      end if;
      declare
         First : constant Byte_Offset := Byte_Offset (Position - T.Window_First);
      begin
         if Count = 8 and then T.Window (First) >= 16#80# then
            Add (Env.Diagnostics, Mp4_Bad_Sample_Table, Detail => "64-bit table value out of range");
            Status := Malformed;
            return;
         end if;
         Value := BE (T.Window, First, Count);
      end;
      Status := Ok;
   end Field;

   --  Entry I (from 0), field at byte Within of an entry, Count bytes.
   procedure Entry_Field
     (Env    : in out Environment;
      T      : in out Table;
      I      : Natural_64;
      Within : Natural;
      Count  : Positive;
      Value  : out Natural_64;
      Status : out Status_Code) is
   begin
      Field (Env, T, Byte_Count (I) * Byte_Count (T.Entry_Bytes) + Byte_Count (Within), Count, Value, Status);
   end Entry_Field;

   procedure Sample_Size
     (Env    : in out Environment;
      S      : in out Track_State;
      Sample : Natural_64;
      Size   : out Natural_64;
      Status : out Status_Code)
   is
      V : Natural_64;
   begin
      Size := 0;
      if S.Sizes.Constant_Size > 0 then
         Size := S.Sizes.Constant_Size;
         Status := Ok;
         return;
      end if;
      case S.Sizes.Field_Bits is
         when 4 =>
            Field (Env, S.Sizes, Byte_Count (Sample / 2), 1, V, Status);
            Size := (if Sample mod 2 = 0 then V / 16 else V mod 16);
         when 8 =>
            Field (Env, S.Sizes, Byte_Count (Sample), 1, Size, Status);
         when 16 =>
            Field (Env, S.Sizes, Byte_Count (Sample) * 2, 2, Size, Status);
         when others =>
            Field (Env, S.Sizes, Byte_Count (Sample) * 4, 4, Size, Status);
      end case;
   end Sample_Size;

   procedure Chunk_Offset
     (Env    : in out Environment;
      S      : in out Track_State;
      Chunk  : Natural_64;
      Offset : out Byte_Count;
      Status : out Status_Code)
   is
      V : Natural_64;
   begin
      Offset := 0;
      Entry_Field (Env, S.Offsets, Chunk - 1, 0, S.Offsets.Entry_Bytes, V, Status);
      if Status = Ok then
         Offset := Byte_Count (V);
      end if;
   end Chunk_Offset;

   procedure Sync_Number
     (Env    : in out Environment;
      S      : in out Track_State;
      I      : Natural_64;
      Number : out Natural_64;
      Status : out Status_Code) is
   begin
      Entry_Field (Env, S.Stss, I, 0, 4, Number, Status);
   end Sync_Number;

   ---------------------------------------------------------------------------------------------------------
   --  Cursors

   procedure Load_Stts (Env : in out Environment; S : in out Track_State; C : in out Cursor; Status : out Status_Code)
   is
      Count, Delta_Value : Natural_64;
   begin
      Status := Ok;
      C.Stts_Left := 0;
      if S.Unit > 1 then
         --  Every frame lasts one unit (Validate): one run of packets.
         if C.Stts_Entry = 0 then
            C.Stts_Left := S.Samples;
            C.Stts_Delta := S.Unit;
         end if;
         return;
      end if;
      while C.Stts_Entry < S.Stts.Count loop
         Entry_Field (Env, S.Stts, C.Stts_Entry, 0, 4, Count, Status);
         if Status = Ok then
            Entry_Field (Env, S.Stts, C.Stts_Entry, 4, 4, Delta_Value, Status);
         end if;
         if Status /= Ok then
            return;
         end if;
         if Count > 0 then
            C.Stts_Left := Count;
            C.Stts_Delta := Delta_Value;
            return;
         end if;
         C.Stts_Entry := C.Stts_Entry + 1;
      end loop;
   end Load_Stts;

   procedure Load_Ctts (Env : in out Environment; S : in out Track_State; C : in out Cursor; Status : out Status_Code)
   is
      Count, Value : Natural_64;
   begin
      Status := Ok;
      C.Ctts_Left := 0;
      C.Ctts_Offset := 0;
      if not S.Ctts.Present then
         return;
      end if;
      while C.Ctts_Entry < S.Ctts.Count loop
         Entry_Field (Env, S.Ctts, C.Ctts_Entry, 0, 4, Count, Status);
         if Status = Ok then
            Entry_Field (Env, S.Ctts, C.Ctts_Entry, 4, 4, Value, Status);
         end if;
         if Status /= Ok then
            return;
         end if;
         if Count > 0 then
            C.Ctts_Left := Count;
            C.Ctts_Offset :=
              (if S.Ctts.Version = 1 or else S.Signed_Ctts then Tick (Signed_32 (Value)) else Tick (Value));
            return;
         end if;
         C.Ctts_Entry := C.Ctts_Entry + 1;
      end loop;
   end Load_Ctts;

   --  Load sample-to-chunk entry C.Stsc_Entry; Restart_Chunk moves the cursor to its first chunk.
   procedure Load_Stsc
     (Env           : in out Environment;
      S             : in out Track_State;
      C             : in out Cursor;
      Restart_Chunk : Boolean;
      Status        : out Status_Code)
   is
      First, Next : Natural_64;
   begin
      Entry_Field (Env, S.Stsc, C.Stsc_Entry, 0, 4, First, Status);
      if Status = Ok then
         Entry_Field (Env, S.Stsc, C.Stsc_Entry, 4, 4, C.Per_Chunk, Status);
         --  A last chunk with less than a packet comes after every sample counted: it only has to be passed.
         C.Per_Chunk := Natural_64'Max (1, C.Per_Chunk / S.Unit);
      end if;
      if Status = Ok then
         Entry_Field (Env, S.Stsc, C.Stsc_Entry, 8, 4, C.Description, Status);
      end if;
      if Status /= Ok then
         return;
      end if;
      if C.Stsc_Entry + 1 < S.Stsc.Count then
         Entry_Field (Env, S.Stsc, C.Stsc_Entry + 1, 0, 4, Next, Status);
         if Status /= Ok then
            return;
         end if;
         C.Next_First := Next;
      else
         C.Next_First := S.Chunks + 1;
      end if;
      if Restart_Chunk then
         C.Chunk := First;
      end if;
   end Load_Stsc;

   function Is_Sync_Table_Hit (Number : Natural_64; C : Cursor) return Boolean is (Number = C.Sample + 1);

   procedure Is_Sync
     (Env    : in out Environment;
      S      : in out Track_State;
      C      : Cursor;
      Sync   : out Boolean;
      Status : out Status_Code)
   is
      Number : Natural_64;
   begin
      Status := Ok;
      if not S.Stss.Present then
         Sync := True;
         return;
      end if;
      Sync := False;
      if C.Sync_Entry < S.Stss.Count then
         Sync_Number (Env, S, C.Sync_Entry, Number, Status);
         Sync := Status = Ok and then Is_Sync_Table_Hit (Number, C);
      end if;
   end Is_Sync;

   --  The cursor at sample 0.
   procedure Start (Env : in out Environment; S : in out Track_State; C : out Cursor; Status : out Status_Code) is
   begin
      C := (others => <>);
      Status := Ok;
      if S.Samples = 0 then
         return;
      end if;
      Load_Stts (Env, S, C, Status);
      if Status = Ok then
         Load_Ctts (Env, S, C, Status);
      end if;
      if Status = Ok then
         Load_Stsc (Env, S, C, True, Status);
      end if;
      if Status = Ok then
         Chunk_Offset (Env, S, C.Chunk, C.Offset, Status);
      end if;
   end Start;

   --  Add Amount to Offset, refusing a result beyond the offset range.
   procedure Advance_Offset
     (Env : in out Environment; Offset : in out Byte_Count; Amount : Natural_64; Status : in out Status_Code) is
   begin
      if Status /= Ok then
         return;
      elsif Natural_64 (Byte_Count'Last - Offset) < Amount then
         Add (Env.Diagnostics, Mp4_Bad_Sample_Table, Detail => "sample offset out of range");
         Status := Malformed;
      else
         Offset := Offset + Byte_Count (Amount);
      end if;
   end Advance_Offset;

   --  Move the cursor past its sample, of Size bytes.
   procedure Step
     (Env    : in out Environment;
      S      : in out Track_State;
      C      : in out Cursor;
      Size   : Natural_64;
      Status : out Status_Code)
   is
      Number : Natural_64;
   begin
      Status := Ok;
      if S.Stss.Present and then C.Sync_Entry < S.Stss.Count then
         Sync_Number (Env, S, C.Sync_Entry, Number, Status);
         if Status /= Ok then
            return;
         elsif Number = C.Sample + 1 then
            C.Sync_Entry := C.Sync_Entry + 1;
         end if;
      end if;
      C.Decode := C.Decode + Tick (C.Stts_Delta);
      C.Stts_Left := C.Stts_Left - 1;
      if C.Stts_Left = 0 then
         C.Stts_Entry := C.Stts_Entry + 1;
         Load_Stts (Env, S, C, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      if S.Ctts.Present then
         C.Ctts_Left := C.Ctts_Left - 1;
         if C.Ctts_Left = 0 then
            C.Ctts_Entry := C.Ctts_Entry + 1;
            Load_Ctts (Env, S, C, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
      end if;
      C.Sample := C.Sample + 1;
      if C.Sample = S.Samples then
         return;
      end if;
      C.In_Chunk := C.In_Chunk + 1;
      if C.In_Chunk < C.Per_Chunk then
         Advance_Offset (Env, C.Offset, Size, Status);
      else
         C.Chunk := C.Chunk + 1;
         C.In_Chunk := 0;
         if C.Chunk = C.Next_First then
            C.Stsc_Entry := C.Stsc_Entry + 1;
            Load_Stsc (Env, S, C, False, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
         Chunk_Offset (Env, S, C.Chunk, C.Offset, Status);
      end if;
   end Step;

   --  Move only the timing fields of C forward to sample Target (at or after C.Sample), by runs.
   procedure Advance_Time
     (Env    : in out Environment;
      S      : in out Track_State;
      C      : in out Cursor;
      Target : Natural_64;
      Status : out Status_Code)
   is
      Remaining : Natural_64 := Target - C.Sample;
   begin
      Status := Ok;
      while Remaining > 0 loop
         if Remaining < C.Stts_Left then
            C.Decode := C.Decode + Tick (Remaining * C.Stts_Delta);
            C.Stts_Left := C.Stts_Left - Remaining;
            exit;
         end if;
         C.Decode := C.Decode + Tick (C.Stts_Left * C.Stts_Delta);
         Remaining := Remaining - C.Stts_Left;
         C.Stts_Entry := C.Stts_Entry + 1;
         Load_Stts (Env, S, C, Status);
         if Status /= Ok then
            return;
         end if;
      end loop;
      if S.Ctts.Present then
         Remaining := Target - C.Sample;
         while Remaining > 0 loop
            if Remaining < C.Ctts_Left then
               C.Ctts_Left := C.Ctts_Left - Remaining;
               exit;
            end if;
            Remaining := Remaining - C.Ctts_Left;
            C.Ctts_Entry := C.Ctts_Entry + 1;
            Load_Ctts (Env, S, C, Status);
            if Status /= Ok then
               return;
            end if;
         end loop;
      end if;
      C.Sample := Target;
   end Advance_Time;

   --  The cursor at sample Target (below the sample count).
   procedure Position
     (Env    : in out Environment;
      S      : in out Track_State;
      C      : out Cursor;
      Target : Natural_64;
      Status : out Status_Code)
   is
      Remaining : Natural_64 := Target;
      Size      : Natural_64;
   begin
      Start (Env, S, C, Status);
      if Status /= Ok then
         return;
      end if;
      Advance_Time (Env, S, C, Target, Status);
      if Status /= Ok then
         return;
      end if;
      --  Chunks: whole runs of the sample-to-chunk table, then whole chunks of the run.
      loop
         declare
            Span  : constant Natural_64 := C.Next_First - C.Chunk;
            Whole : constant Natural_64 := Remaining / C.Per_Chunk;
         begin
            if Whole < Span then
               C.Chunk := C.Chunk + Whole;
               C.In_Chunk := Remaining mod C.Per_Chunk;
               exit;
            end if;
            Remaining := Remaining - Span * C.Per_Chunk;
            C.Stsc_Entry := C.Stsc_Entry + 1;
            Load_Stsc (Env, S, C, True, Status);
            if Status /= Ok then
               return;
            end if;
         end;
      end loop;
      Chunk_Offset (Env, S, C.Chunk, C.Offset, Status);
      if Status /= Ok then
         return;
      end if;
      if S.Sizes.Constant_Size > 0 then
         if C.In_Chunk > 0 and then S.Sizes.Constant_Size > Natural_64 (Byte_Count'Last) / C.In_Chunk then
            Status := Malformed;
            Add (Env.Diagnostics, Mp4_Bad_Sample_Table, Detail => "sample offset out of range");
            return;
         end if;
         Advance_Offset (Env, C.Offset, S.Sizes.Constant_Size * C.In_Chunk, Status);
      else
         for J in Target - C.In_Chunk .. Target - 1 loop
            Sample_Size (Env, S, J, Size, Status);
            Advance_Offset (Env, C.Offset, Size, Status);
            if Status = Ok then
               Work_Budget.Charge (Env.Work, 1, Status);
            end if;
            if Status /= Ok then
               return;
            end if;
         end loop;
      end if;
      --  The first sync table entry at or after the sample (entries are increasing).
      if S.Stss.Present then
         declare
            Low    : Natural_64 := 0;
            High   : Natural_64 := S.Stss.Count;
            Number : Natural_64;
         begin
            while Low < High loop
               declare
                  Middle : constant Natural_64 := Low + (High - Low) / 2;
               begin
                  Sync_Number (Env, S, Middle, Number, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  if Number < Target + 1 then
                     Low := Middle + 1;
                  else
                     High := Middle;
                  end if;
               end;
            end loop;
            C.Sync_Entry := Low;
         end;
      end if;
   end Position;

   function Presentation (S : Track_State; C : Cursor) return Tick is (C.Decode + C.Ctts_Offset + S.Shift);

   ---------------------------------------------------------------------------------------------------------
   --  Validation of a track's tables (run once at open, charged as work)

   procedure Validate
     (Env          : in out Environment;
      S            : in out Track_State;
      Descriptions : Natural_64;
      Duration     : out Natural_64;
      Single_Delta : out Natural_64;
      Status       : out Status_Code)
   is
      Total, Count, Value, Previous : Natural_64 := 0;
      Delta_Seen, Varied            : Boolean := False;
      --  The entries that the sample size table states.
      Stated                        : constant Natural_64 := S.Sizes.Count;

      procedure Bad (Detail : String) is
      begin
         Add (Env.Diagnostics, Mp4_Bad_Sample_Table, Detail => Detail, Track => S.Id);
         Status := Malformed;
      end Bad;
   begin
      Duration := 0;
      Single_Delta := 0;
      Status := Ok;
      if S.Samples = 0 then
         return;
      end if;
      if not S.Stts.Present or else not S.Stsc.Present or else not S.Offsets.Present then
         Bad ("sample table without stts, stsc or chunk offsets");
         return;
      end if;
      S.Chunks := S.Offsets.Count;

      --  Time-to-sample: the counts sum to the sample count; the total duration stays below Time_Limit.
      Total := 0;
      for N in 1 .. S.Stts.Count loop
         declare
            I : constant Natural_64 := N - 1;
         begin
            Entry_Field (Env, S.Stts, I, 0, 4, Count, Status);
            if Status = Ok then
               Entry_Field (Env, S.Stts, I, 4, 4, Value, Status);
            end if;
            if Status = Ok then
               Work_Budget.Charge (Env.Work, 1, Status);
            end if;
            if Status /= Ok then
               return;
            end if;
            if Count > Stated - Total then
               Bad ("time-to-sample counts exceed the sample count");
               return;
            elsif Value > 0 and then Count > (Time_Limit - Duration) / Value then
               Bad ("track duration out of range");
               return;
            end if;
            Total := Total + Count;
            Duration := Duration + Count * Value;
            if Count > 0 then
               if not Delta_Seen then
                  Single_Delta := Value;
                  Delta_Seen := True;
               elsif Single_Delta /= Value then
                  Varied := True;
               end if;
            end if;
         end;
      end loop;
      if Total /= Stated then
         Bad ("time-to-sample counts" & Natural_64'Image (Total) & " for" & Natural_64'Image (Stated)
              & " samples");
         return;
      end if;
      if Varied then
         Single_Delta := 0;
      end if;
      if S.Unit > 1 then
         if Single_Delta /= 1 or else S.Ctts.Present or else S.Stss.Present then
            Bad ("sound frames that are not one time unit each");
            return;
         end if;
         Duration := S.Samples * S.Unit;
      end if;

      if S.Ctts.Present then
         Total := 0;
         for I in 1 .. S.Ctts.Count loop
            Entry_Field (Env, S.Ctts, I - 1, 0, 4, Count, Status);
            if Status = Ok then
               Work_Budget.Charge (Env.Work, 1, Status);
            end if;
            if Status /= Ok then
               return;
            end if;
            if Count > S.Samples - Total then
               Bad ("composition offset counts exceed the sample count");
               return;
            end if;
            Total := Total + Count;
         end loop;
         if Total /= S.Samples then
            Bad ("composition offset counts differ from the sample count");
            return;
         end if;
      end if;

      --  Sample-to-chunk: from chunk 1, strictly increasing, inside the chunk table, covering every sample.
      if S.Stsc.Count = 0 or else S.Chunks = 0 then
         Bad ("samples without chunks");
         return;
      end if;
      Total := 0;
      Previous := 0;
      for N in 1 .. S.Stsc.Count loop
         declare
            I                       : constant Natural_64 := N - 1;
            First, Per, Description : Natural_64;
         begin
            Entry_Field (Env, S.Stsc, I, 0, 4, First, Status);
            if Status = Ok then
               Entry_Field (Env, S.Stsc, I, 4, 4, Per, Status);
            end if;
            if Status = Ok then
               Entry_Field (Env, S.Stsc, I, 8, 4, Description, Status);
            end if;
            if Status = Ok then
               Work_Budget.Charge (Env.Work, 1, Status);
            end if;
            if Status /= Ok then
               return;
            end if;
            if (I = 0 and then First /= 1) or else (I > 0 and then First <= Previous) or else First > S.Chunks then
               Bad ("sample-to-chunk first chunks out of order or range");
               return;
            elsif Per = 0 then
               Bad ("chunk without samples");
               return;
            elsif Per mod S.Unit /= 0 and then First < S.Chunks then
               --  Only the last chunk may end so: the packet cut short there is not played.
               Bad ("a chunk that ends inside a sound packet");
               return;
            elsif Description = 0 or else Description > Descriptions then
               Bad ("sample description index out of range");
               return;
            end if;
            if I > 0 and then Total < S.Samples then
               --  The previous entry spans First - Previous chunks.
               declare
                  Span : constant Natural_64 := First - Previous;
               begin
                  Total := (if Span > (S.Samples - Total) / S.Last_Per + 1 then S.Samples
                            else Natural_64'Min (S.Samples, Total + Span * S.Last_Per));
               end;
            end if;
            Previous := First;
            S.Last_Per := Per / S.Unit;
            if Description /= 1 then
               S.Other_Description := True;
            end if;
         end;
      end loop;
      if Total < S.Samples and then S.Last_Per > 0 then
         declare
            Span : constant Natural_64 := S.Chunks - Previous + 1;
         begin
            Total := (if Span > (S.Samples - Total) / S.Last_Per + 1 then S.Samples
                      else Natural_64'Min (S.Samples, Total + Span * S.Last_Per));
         end;
      end if;
      if Total < S.Samples then
         Bad ("chunks hold fewer samples than the sample count");
         return;
      end if;

      --  Sync samples: strictly increasing sample numbers.
      if S.Stss.Present then
         Previous := 0;
         for I in 1 .. S.Stss.Count loop
            Sync_Number (Env, S, I - 1, Value, Status);
            if Status = Ok then
               Work_Budget.Charge (Env.Work, 1, Status);
            end if;
            if Status /= Ok then
               return;
            end if;
            if Value <= Previous or else Value > S.Samples then
               Bad ("sync samples out of order or range");
               return;
            end if;
            Previous := Value;
         end loop;
      end if;
   end Validate;

   ---------------------------------------------------------------------------------------------------------
   --  Header boxes

   --  Read a whole small box payload.
   procedure Read_Body
     (Env    : in out Environment;
      B      : Box;
      Least  : Byte_Count;
      Data   : out Byte_Array;
      Status : out Status_Code) is
   begin
      if Payload_Size (B) < Least then
         Add (Env.Diagnostics, Mp4_Bad_Box, Detail => Printable (B.Kind) & " box too short",
              Offset => Long_Long_Integer (B.Start));
         Status := Malformed;
         return;
      end if;
      Read_Exact (Env, B.Data, Data, Status);
      if Status = End_Of_Stream then
         Status := Truncated;
      end if;
   end Read_Body;

   ---------------------------------------------------------------------------------------------------------
   --  Movie fragments

   --  Parse fragment K. Without Load, append its summaries (one per track) and advance every track's decode
   --  time and sample index (the open-time scan of a seekable source). With Load, append the samples of track
   --  Only (or of every usable track when Only is 0) to their Loaded lists.
   procedure Parse_Fragment
     (D      : in out MP4_Demuxer;
      Env    : in out Environment;
      K      : Positive;
      Load   : Boolean;
      Only   : Natural;
      Status : out Status_Code) is separate;

   --  Check the segment index box between First and Past against the fragment summaries, warning on any
   --  disagreement.
   procedure Verify_Index
     (D      : in out MP4_Demuxer;
      Env    : in out Environment;
      First  : Byte_Count;
      Past   : Byte_Count;
      Status : out Status_Code) is separate;

   --  Bytes charged per entry of the fragment and media lists.
   List_Entry_Bytes : constant Byte_Count := 32;

   --  Drop the loaded fragment samples of S.
   procedure Unload (D : in out MP4_Demuxer; S : in out Track_State) is
   begin
      S.Loaded.Clear;
      if S.Loaded_Bytes > 0 then
         Memory_Budget.Release (D.Account, S.Loaded_Bytes);
         S.Loaded_Bytes := 0;
      end if;
      S.Loaded_Next := 1;
   end Unload;

   --  Load the samples of track T in the fragment of summary M.
   procedure Load_Summary (D : in out MP4_Demuxer; Env : in out Environment; T : Positive; M : Summary;
                           Status : out Status_Code) is
      S : Track_State renames D.Tracks (T).all;
   begin
      Unload (D, S);
      S.Decode_End := M.First_Decode;
      S.Index_End := M.First_Index;
      Parse_Fragment (D, Env, M.Fragment, True, T, Status);
      S.Frag := M.Fragment;
      S.Frag_Done := False;
      if Status /= Ok then
         Unload (D, S);
      end if;
   end Load_Summary;

   --  Seekable sources: load the next fragment after S.Frag that holds samples of track T.
   procedure Advance_Track (D : in out MP4_Demuxer; Env : in out Environment; T : Positive;
                            Status : out Status_Code) is
      S : Track_State renames D.Tracks (T).all;
   begin
      Status := Ok;
      for I in D.Summaries.First_Index .. D.Summaries.Last_Index loop
         if D.Summaries (I).Track = T and then D.Summaries (I).Fragment > S.Frag then
            Load_Summary (D, Env, T, D.Summaries (I), Status);
            return;
         end if;
      end loop;
      Unload (D, S);
      S.Frag_Done := True;
   end Advance_Track;

   --  Record a top-level movie fragment or media data box.
   procedure Note_Box (D : in out MP4_Demuxer; Env : in out Environment; Top : Box; Status : out Status_Code) is
   begin
      Status := Ok;
      if Top.Kind /= "moof" and then Top.Kind /= "mdat" then
         return;
      elsif Natural_64 (D.Fragments.Length) + Natural_64 (D.Media.Length) >= Env.Bounds.Max_Index_Entries then
         Add (Env.Diagnostics, Index_Limit, Detail => "movie fragments beyond Max_Index_Entries",
              Offset => Long_Long_Integer (Top.Start));
         Status := Over_Limit;
         return;
      end if;
      Memory_Budget.Reserve (D.Account, List_Entry_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      D.Index_Charged := D.Index_Charged + List_Entry_Bytes;
      if Top.Kind = "mdat" then
         D.Media.Append (Extent'(First => Top.Data, Past => Top.Finish));
      else
         D.Fragments.Append (Fragment'(Start => Top.Start, Finish => Top.Finish));
      end if;
   end Note_Box;

   --  Forward-only sources: read the next top-level box header.
   procedure Scan_One (D : in out MP4_Demuxer; Env : in out Environment; Status : out Status_Code) is
      Top : Box;
   begin
      if D.Scan_Done then
         Status := Ok;
         return;
      end if;
      Read_Header (Env, D.Scan_Position, D.File_End, Top, Status);
      if Status = End_Of_Stream then
         D.Scan_Done := True;
         Status := Ok;
         return;
      elsif Status /= Ok then
         return;
      end if;
      if Top.Kind = "moov" then
         Add (Env.Diagnostics, Mp4_Bad_Box, Detail => "second movie box", Offset => Long_Long_Integer (Top.Start));
         Status := Malformed;
         return;
      end if;
      Note_Box (D, Env, Top, Status);
      if Status = Ok then
         Work_Budget.Charge (Env.Work, 1, Status);
      end if;
      if Status /= Ok then
         return;
      end if;
      if Top.To_End or else (D.File_End /= Unbounded_End and then Top.Finish >= D.File_End) then
         D.Scan_Done := True;
      else
         D.Scan_Position := Top.Finish;
      end if;
   end Scan_One;

   --  Whether Size bytes at Offset lie inside a media data box known so far.
   function Media_Holds (D : MP4_Demuxer; Offset : Byte_Count; Size : Natural_64) return Boolean is
     (for some M of D.Media =>
        Offset >= M.First and then Offset <= M.Past and then Size <= Natural_64 (M.Past - Offset));

   --  Forward-only sources: a sample of fragment K must follow the fragment, since the bytes before it are gone;
   --  read box headers until the media data holding it is known.
   procedure Ensure_Media
     (D : in out MP4_Demuxer; Env : in out Environment; K : Positive; Offset : Byte_Count; Size : Natural_64;
      Track : Track_Id; Status : out Status_Code) is
   begin
      Status := Ok;
      if Offset < D.Fragments (K).Finish then
         Add (Env.Diagnostics, Mp4_Fragmented,
              Detail => "fragment data before its movie fragment on a forward-only source",
              Offset => Long_Long_Integer (Offset), Track => Track);
         Status := Unsupported_Feature;
         return;
      end if;
      while not Media_Holds (D, Offset, Size) loop
         if D.Scan_Done or else D.Scan_Position > Offset then
            Add (Env.Diagnostics, Mp4_Sample_Outside_Mdat, Detail => "fragment sample outside the media data",
                 Offset => Long_Long_Integer (Offset), Track => Track);
            Status := Malformed;
            return;
         end if;
         Scan_One (D, Env, Status);
         if Status /= Ok then
            return;
         end if;
      end loop;
   end Ensure_Media;

   --  Forward-only sources: find and load the fragment after the last one loaded, for every track.
   procedure Load_Forward (D : in out MP4_Demuxer; Env : in out Environment; Found : out Boolean;
                           Status : out Status_Code) is
      Next : Positive := 1;
   begin
      Found := False;
      Status := Ok;
      for T of D.Tracks loop
         Next := Positive'Max (Next, T.Frag + 1);
      end loop;
      while Natural (D.Fragments.Length) < Next loop
         if D.Scan_Done then
            return;
         end if;
         Scan_One (D, Env, Status);
         if Status /= Ok then
            return;
         end if;
      end loop;
      for T of D.Tracks loop
         Unload (D, T.all);
         T.Frag := Next;
      end loop;
      Parse_Fragment (D, Env, Next, True, 0, Status);
      Found := Status = Ok;
   end Load_Forward;

   --  The orthogonal transform of a matrix (a, b, c, d in 16.16; u, v, w in 2.30), or Valid False.
   type Signs is record
      A, B, C, D : Integer_64 := 0;
   end record;

   Identity : constant Signs := (1, 0, 0, 1);

   procedure Read_Matrix (Data : Byte_Array; First : Byte_Offset; M : out Signs; Valid : out Boolean) is
      function Part (Index : Natural) return Integer_64 is
        (Signed_32 (BE (Data, First + Byte_Offset (Index * 4), 4)));
      function Unit (V : Integer_64; Value : out Integer_64) return Boolean is
      begin
         Value := (if V = 65_536 then 1 elsif V = -65_536 then -1 else 0);
         return V in -65_536 | 0 | 65_536;
      end Unit;
   begin
      M := Identity;
      Valid := Unit (Part (0), M.A) and then Unit (Part (1), M.B) and then Unit (Part (3), M.C)
        and then Unit (Part (4), M.D) and then Part (2) = 0 and then Part (5) = 0 and then Part (8) = 2 ** 30
        and then ((M.A /= 0 and then M.D /= 0 and then M.B = 0 and then M.C = 0)
                  or else (M.A = 0 and then M.D = 0 and then M.B /= 0 and then M.C /= 0));
      if not Valid then
         M := Identity;
      end if;
   end Read_Matrix;

   --  The whole part of a signed 16.16 number.
   function Shift_At (Data : Byte_Array; First : Byte_Offset) return Integer is
      Value : constant Natural_64 := BE (Data, First, 2);
   begin
      return Integer (Value) - (if Value >= 32_768 then 65_536 else 0);
   end Shift_At;

   function Product (T, M : Signs) return Signs is
     ((A => T.A * M.A + T.B * M.C, B => T.A * M.B + T.B * M.D,
       C => T.C * M.A + T.D * M.C, D => T.C * M.B + T.D * M.D));

   --  The display orientation of a transform: x' = a x + c y, y' = b x + d y with y downwards.
   function Orientation_Of (M : Signs) return Videolib.Frames.Orientation is
      use Videolib.Frames;
   begin
      if M = (1, 0, 0, 1) then
         return Upright;
      elsif M = (0, 1, -1, 0) then
         return Rotate_90;
      elsif M = (-1, 0, 0, -1) then
         return Rotate_180;
      elsif M = (0, -1, 1, 0) then
         return Rotate_270;
      elsif M = (-1, 0, 0, 1) then
         return Mirror;
      elsif M = (0, -1, -1, 0) then
         return Mirror_Rotate_90;
      elsif M = (1, 0, 0, -1) then
         return Mirror_Rotate_180;
      else
         return Mirror_Rotate_270;
      end if;
   end Orientation_Of;

   --  The integral value of an IEEE 754 binary64 sample rate, or 0.
   function Integral_Rate (Bits : Natural_64; Negative : Boolean) return Natural_64 is
      Exponent : constant Integer := Integer (Bits / 2 ** 52) - 1023;
      Mantissa : constant Natural_64 := Bits mod 2 ** 52 + 2 ** 52;
   begin
      if Negative or else Exponent not in 0 .. 30 then
         return 0;
      elsif Mantissa mod 2 ** (52 - Exponent) /= 0 then
         return 0;
      end if;
      return Mantissa / 2 ** (52 - Exponent);
   end Integral_Rate;

   ---------------------------------------------------------------------------------------------------------
   --  Track parsing state

   type Track_Parse is record
      Number         : Natural_64 := 0;
      Has_Tkhd       : Boolean := False;
      Has_Mdhd       : Boolean := False;
      Has_Hdlr       : Boolean := False;
      Has_Stsd       : Boolean := False;
      Enabled        : Boolean := True;
      Matrix         : Signs := Identity;
      Matrix_Valid   : Boolean := True;
      Shift_X        : Integer := 0;
      Shift_Y        : Integer := 0;
      Display_Width  : Natural_64 := 0;
      Display_Height : Natural_64 := 0;
      Scale          : Natural_64 := 0;
      Duration       : Natural_64 := 0;
      Duration_Known : Boolean := False;
      Language       : Unbounded_String;
      Handler        : String (1 .. 4) := "    ";
      Elst           : Table;
      Edits_Seen     : Boolean := False;
      External       : Boolean := False;
      Descriptions   : Natural_64 := 0;
      Sample_Entry   : Box;
      Stts_Seen      : Boolean := False;
      Duplicate      : Boolean := False;
      Malformed_Box  : Boolean := False;
   end record;

   --  A table from a full box: Count at payload byte Count_At, entries from Entries_At.
   procedure Read_Table
     (Env        : in out Environment;
      B          : Box;
      T          : out Table;
      Entry_Size : Natural;
      Count_At   : Byte_Count;
      Entries_At : Byte_Count;
      Status     : out Status_Code)
   is
      Head : Byte_Array (0 .. Byte_Offset (Entries_At) - 1);
   begin
      T := (others => <>);
      Read_Body (Env, B, Entries_At, Head, Status);
      if Status /= Ok then
         return;
      end if;
      T.Version := Natural (Head (0));
      T.Count := BE (Head, Byte_Offset (Count_At), 4);
      T.Entry_Bytes := Entry_Size;
      T.Offset := B.Data + Entries_At;
      if Entry_Size > 0 and then Natural_64 (Payload_Size (B) - Entries_At) / Natural_64 (Entry_Size) < T.Count then
         Add (Env.Diagnostics, Mp4_Bad_Sample_Table, Detail => B.Kind & " entries beyond the box",
              Offset => Long_Long_Integer (B.Start));
         Status := Malformed;
         return;
      end if;
      T.Present := True;
   end Read_Table;

   ---------------------------------------------------------------------------------------------------------
   --  Sample descriptions

   procedure Set_Private
     (Track : in out Videolib.Tracks.Track_Info;
      Data  : Byte_Array;
      First : Byte_Offset;
      Last  : Byte_Offset) is
   begin
      Track.Codec_Private.Clear;
      for I in First .. Last loop
         Track.Codec_Private.Append (Data (I));
      end loop;
   end Set_Private;

   --  The object type indication of an esds payload (from its version/flags), or 0.
   --  Setup_First .. Setup_Last is its decoder specific information, empty without one.
   function Object_Type
     (Data : Byte_Array; First, Last : Byte_Offset; Setup_First, Setup_Last : out Byte_Offset) return Natural
   is
      P : Byte_Offset := First + 4;

      --  Read a descriptor tag and length; False when they do not fit.
      function Descriptor (Tag : out Natural; Length : out Natural_64) return Boolean is
      begin
         Tag := 0;
         Length := 0;
         if P > Last then
            return False;
         end if;
         Tag := Natural (Data (P));
         P := P + 1;
         for K in 1 .. 4 loop
            if P > Last then
               return False;
            end if;
            Length := Length * 128 + Natural_64 (Data (P) mod 128);
            P := P + 1;
            exit when Data (P - 1) < 128;
         end loop;
         return True;
      end Descriptor;

      Tag    : Natural;
      Length : Natural_64;
      Kind   : Natural;
   begin
      Setup_First := 1;
      Setup_Last := 0;
      if not Descriptor (Tag, Length) or else Tag /= 3 or else P + 2 > Last then
         return 0;
      end if;
      declare
         Flags : constant Byte := Data (P + 2);
      begin
         P := P + 3;
         if Flags >= 128 then
            P := P + 2;
         end if;
         if (Flags / 64) mod 2 = 1 then
            if P > Last then
               return 0;
            end if;
            P := P + 1 + Byte_Offset (Data (P));
         end if;
         if (Flags / 32) mod 2 = 1 then
            P := P + 2;
         end if;
      end;
      if not Descriptor (Tag, Length) or else Tag /= 4 or else P > Last then
         return 0;
      end if;
      Kind := Natural (Data (P));
      --  The stream type, buffer size and two bit rates come before it.
      P := P + 13;
      if Descriptor (Tag, Length) and then Tag = 5 and then Length <= Natural_64 (Last - P + 1) then
         Setup_First := P;
         Setup_Last := P + Byte_Offset (Length) - 1;
      end if;
      return Kind;
   end Object_Type;

   --  Parse the first sample description of a track into Track (codec, sizes, colour, aspect) and S.
   procedure Parse_Entry
     (D      : MP4_Demuxer;
      Env    : in out Environment;
      P      : Track_Parse;
      Track  : in out Videolib.Tracks.Track_Info;
      S      : in out Track_State;
      Status : out Status_Code)
   is
      Length : constant Byte_Count := P.Sample_Entry.Finish - P.Sample_Entry.Start;
      Format : constant String := P.Sample_Entry.Kind;
   begin
      Status := Ok;
      Track.Codec_Tag := To_Unbounded_String (Printable (Format));
      if Length > Max_Entry_Bytes then
         Add (Env.Diagnostics, Metadata_Limit, Warning, "sample description larger than 64 KiB", Track => Track.Id);
         Track.Support := Over_Limit;
         return;
      elsif Length < 16 then
         Add (Env.Diagnostics, Mp4_Unsupported_Sample_Entry, Detail => "sample description too short",
              Track => Track.Id);
         Track.Support := Malformed;
         return;
      end if;
      declare
         Data      : Byte_Array (0 .. Byte_Offset (Length) - 1);
         Reference : Natural_64;
         Children  : Byte_Offset := 0;

         function Has (Count : Byte_Offset) return Boolean is (Data'Length >= Count);

         procedure Bad (Detail : String) is
         begin
            Add (Env.Diagnostics, Mp4_Unsupported_Sample_Entry, Detail => Detail, Track => Track.Id);
            Track.Support := Malformed;
         end Bad;

         --  The tables of ADPCM and old MPEG sound count single frames in files written by QuickTime, and packets in
         --  others: then the size of a sample is that of a packet, or each has its own.
         procedure Count_Packets (Version : Natural_64) is
            Frames : Natural_64 := 64;
            Bytes  : Natural_64 := 34 * Natural_64 (Track.Audio.Channels);
         begin
            if Format /= "ima4" then
               --  Files that are not QuickTime's may have the version without its fields.
               if Version /= 1 or else not Has (48) then
                  return;
               end if;
               Frames := BE (Data, 36, 4);
               Bytes := BE (Data, 44, 4);
            end if;
            if Frames > 1 and then Bytes > 0 and then S.Sizes.Constant_Size in 1 .. Bytes - 1 then
               S.Unit := Frames;
               S.Samples := S.Sizes.Count / Frames;
               S.Sizes.Constant_Size := Bytes;
               Track.Packet_Count := S.Samples;
            end if;
         end Count_Packets;

         --  Walk the child boxes from Children to the end; Inner gives the range of each.
         procedure Walk (From, To : Byte_Offset; Depth : Natural);

         procedure Child (Kind : String; First, Last : Byte_Offset; Depth : Natural) is
            V : Videolib.Tracks.Video_Description renames Track.Video;
         begin
            if Kind in "avcC" | "hvcC" | "av1C" | "vpcC" | "esds" | "dOps" | "dfLa" | "alac" | "dac3" | "dec3"
                      | "pcmC" | "enda"
              and then Track.Codec_Private.Is_Empty
            then
               Set_Private (Track, Data, First, Last);
            elsif Kind in "mvcC" | "svcC" and then Format in "avc1" | "avc3"
              and then not Track.Codec_Private.Is_Empty
            then
               --  The setup of the other views or higher layers stands behind that of the base, with its box, as in
               --  Matroska.
               for I in First - 8 .. Last loop
                  Track.Codec_Private.Append (Data (I));
               end loop;
            elsif Kind = "glbl" and then Format = "FFV1" and then Track.Codec_Private.Is_Empty then
               --  RFC 9043 section 4.3.3.2.
               Set_Private (Track, Data, First, Last);
            elsif Kind = "dvc1" and then Format = "vc-1" and then Track.Codec_Private.Is_Empty then
               --  SMPTE RP 2025 section 8: STRUCT_C, or the headers of the advanced profile after seven bytes.
               if First > Last then
                  Bad ("dvc1 too short");
                  return;
               elsif Data (First) / 16 = 12 then
                  if First + 7 <= Last then
                     Set_Private (Track, Data, First + 7, Last);
                  end if;
               elsif First + 4 <= Last then
                  Set_Private (Track, Data, First + 1, First + 4);
               end if;
            elsif Kind = Format and then Kind in MS_ADPCM | IMA_ADPCM and then Track.Codec_Private.Is_Empty then
               --  The WAVEFORMATEX, in the box named like the sample entry.
               Set_Private (Track, Data, First, Last);
            end if;
            if Kind = "avcC" or else Kind = "hvcC" then
               declare
                  At_Length : constant Byte_Offset := First + (if Kind = "avcC" then 4 else 21);
               begin
                  if At_Length > Last then
                     Bad (Kind & " too short");
                     return;
                  end if;
                  case Data (At_Length) mod 4 is
                     when 0 => S.Framing := Videolib.Packets.Length_Prefixed_1;
                     when 1 => S.Framing := Videolib.Packets.Length_Prefixed_2;
                     when 3 => S.Framing := Videolib.Packets.Length_Prefixed_4;
                     when others =>
                        Bad (Kind & " NAL length size 3");
                  end case;
               end;
            elsif Kind = "pasp" and then Last - First + 1 >= 8 then
               declare
                  H : constant Natural_64 := BE (Data, First, 4);
                  W : constant Natural_64 := BE (Data, First + 4, 4);
               begin
                  if H > 0 and then W > 0 then
                     V.Aspect_Known := True;
                     V.Sample_Aspect := (Positive_64 (H), Positive_64 (W));
                  end if;
               end;
            elsif Kind = "colr" and then Last - First + 1 >= 10 then
               declare
                  Kind_Of   : constant String := Four_CC (Data, First);
                  Primaries : constant Natural_64 := BE (Data, First + 4, 2);
                  Transfer  : constant Natural_64 := BE (Data, First + 6, 2);
                  Matrix    : constant Natural_64 := BE (Data, First + 8, 2);
               begin
                  if Kind_Of in "nclx" | "nclc" then
                     V.Colour.Primaries := Videolib.Colour.Primaries_From_Code (Natural (Primaries));
                     V.Colour.Primaries_Source := Videolib.Colour.From_Container;
                     V.Colour.Transfer := Videolib.Colour.Transfer_From_Code (Natural (Transfer));
                     V.Colour.Transfer_Source := Videolib.Colour.From_Container;
                     V.Colour.Matrix := Videolib.Colour.Matrix_From_Code (Natural (Matrix));
                     V.Colour.Matrix_Source := Videolib.Colour.From_Container;
                     if Kind_Of = "nclx" and then Last - First + 1 >= 11 then
                        V.Colour.Sample_Range :=
                          (if Data (First + 10) >= 128 then Videolib.Colour.Full_Range
                           else Videolib.Colour.Limited_Range);
                        V.Colour.Range_Source := Videolib.Colour.From_Container;
                     end if;
                  end if;
               end;
            elsif Kind = "vpcC" and then Last - First + 1 >= 10 and then Data (First) = 1 then
               --  VP codec configuration (version 1): profile, level, depth/chroma/range, then the H.273
               --  colour codes; 2 means unspecified.
               declare
                  Primaries : constant Natural := Natural (Data (First + 7));
                  Transfer  : constant Natural := Natural (Data (First + 8));
                  Matrix    : constant Natural := Natural (Data (First + 9));
               begin
                  if Primaries /= 2 then
                     V.Colour.Primaries := Videolib.Colour.Primaries_From_Code (Primaries);
                     V.Colour.Primaries_Source := Videolib.Colour.From_Container;
                  end if;
                  if Transfer /= 2 then
                     V.Colour.Transfer := Videolib.Colour.Transfer_From_Code (Transfer);
                     V.Colour.Transfer_Source := Videolib.Colour.From_Container;
                  end if;
                  if Matrix /= 2 then
                     V.Colour.Matrix := Videolib.Colour.Matrix_From_Code (Matrix);
                     V.Colour.Matrix_Source := Videolib.Colour.From_Container;
                  end if;
                  V.Colour.Sample_Range :=
                    (if Data (First + 6) mod 2 = 1 then Videolib.Colour.Full_Range else Videolib.Colour.Limited_Range);
                  V.Colour.Range_Source := Videolib.Colour.From_Container;
               end;
            elsif Kind = "mdcv" and then Last - First + 1 >= 24 then
               --  Mastering display (ISO/IEC 14496-12): green, blue, red and white, then the luminances.
               V.Light.Mastering :=
                 (Known   => True,
                  Green   => (Natural (BE (Data, First, 2)), Natural (BE (Data, First + 2, 2))),
                  Blue    => (Natural (BE (Data, First + 4, 2)), Natural (BE (Data, First + 6, 2))),
                  Red     => (Natural (BE (Data, First + 8, 2)), Natural (BE (Data, First + 10, 2))),
                  White   => (Natural (BE (Data, First + 12, 2)), Natural (BE (Data, First + 14, 2))),
                  Maximum => BE (Data, First + 16, 4),
                  Minimum => BE (Data, First + 20, 4));
            elsif Kind = "SmDm" and then Last - First + 1 >= 28 and then Data (First) = 0 then
               --  The same in the VP codec binding: red, green, blue and white in 0.16 fixed point, the highest
               --  luminance in 24.8 and the lowest in 18.14.
               declare
                  function Point (At_Byte : Byte_Offset) return Videolib.Colour.Chromaticity is
                    (X => Natural ((BE (Data, First + At_Byte, 2) * 50_000 + 32_768) / 65_536),
                     Y => Natural ((BE (Data, First + At_Byte + 2, 2) * 50_000 + 32_768) / 65_536));
               begin
                  V.Light.Mastering :=
                    (Known   => True,
                     Red     => Point (4),
                     Green   => Point (8),
                     Blue    => Point (12),
                     White   => Point (16),
                     Maximum => (BE (Data, First + 20, 4) * 10_000 + 128) / 256,
                     Minimum => (BE (Data, First + 24, 4) * 10_000 + 8_192) / 16_384);
               end;
            elsif Kind = "clli" and then Last - First + 1 >= 4 then
               V.Light.Content := (True, Natural (BE (Data, First, 2)), Natural (BE (Data, First + 2, 2)));
            elsif Kind = "CoLL" and then Last - First + 1 >= 8 and then Data (First) = 0 then
               V.Light.Content := (True, Natural (BE (Data, First + 4, 2)), Natural (BE (Data, First + 6, 2)));
            elsif Kind = "fiel" and then Last >= First then
               V.Scan := (if Data (First) = 2 then Videolib.Tracks.Interlaced
                          elsif Data (First) = 1 then Videolib.Tracks.Progressive else V.Scan);
               --  The second byte: 6 and 9 for the lower field displayed first (QuickTime File Format).
               V.Top_First := Data (First) /= 2 or else Last = First or else Data (First + 1) not in 6 | 9;
            elsif Kind in "chan" | "chnl" and then Track.Kind = Videolib.Tracks.Audio_Track
              and then not Track.Audio.Positions_Known
            then
               declare
                  Contents : Byte_Array renames Data (First .. Last);
               begin
                  if Kind = "chan" then
                     Videolib.Internal.Speaker_Layouts.Read_QuickTime
                       (Contents, Track.Audio.Channels, Track.Audio.Positions, Track.Audio.Positions_Known);
                  else
                     Videolib.Internal.Speaker_Layouts.Read_ISO
                       (Contents, Track.Audio.Channels, Track.Audio.Positions, Track.Audio.Positions_Known);
                  end if;
               end;
            elsif Kind = "sinf" then
               Track.Encrypted := True;
            elsif Kind = "wave" and then Depth = 0 then
               --  QuickTime sound: the decompression parameters hold the esds.
               Walk (First, Last + 1, Depth + 1);
            end if;
         end Child;

         procedure Walk (From, To : Byte_Offset; Depth : Natural) is
            Q : Byte_Offset := From;
         begin
            while Q < To and then Track.Support /= Malformed loop
               if To - Q < 8 then
                  if To - Q /= 4 or else (for some K in Q .. To - 1 => Data (K) /= 0) then
                     Bad ("bytes after the last sample description box");
                  end if;
                  return;
               end if;
               declare
                  Size : constant Natural_64 := BE (Data, Q, 4);
               begin
                  if Size < 8 or else Size > Natural_64 (To - Q) then
                     Bad ("sample description box size invalid");
                     return;
                  end if;
                  Child (Four_CC (Data, Q + 4), Q + 8, Q + Byte_Offset (Size) - 1, Depth);
                  Q := Q + Byte_Offset (Size);
               end;
            end loop;
         end Walk;
      begin
         Read_Exact (Env, P.Sample_Entry.Start, Data, Status);
         if Status /= Ok then
            if Status = End_Of_Stream then
               Status := Truncated;
            end if;
            return;
         end if;
         Reference := BE (Data, 14, 2);
         if Reference = 0 then
            Bad ("data reference index 0");
            return;
         end if;

         if Format in "encv" | "enca" | "enct" | "encs" then
            Track.Encrypted := True;
         end if;

         if Track.Kind = Videolib.Tracks.Video_Track then
            if not Has (86) then
               Bad ("visual sample description too short");
               return;
            end if;
            declare
               Width  : constant Natural_64 := BE (Data, 32, 2);
               Height : constant Natural_64 := BE (Data, 34, 2);
               Depth  : constant Natural_64 := BE (Data, 82, 2);
               Colour_Table : constant Integer_64 := Signed_16 (BE (Data, 84, 2));
            begin
               Children := 86;
               if Colour_Table = 0 and then Depth in 1 .. 8 then
                  --  A colour table follows: seed (4), flags (2), size (2), then size + 1 entries of 8 bytes.
                  if not Has (94) then
                     Bad ("colour table incomplete");
                     return;
                  end if;
                  Children := 94 + Byte_Offset (BE (Data, 92, 2) + 1) * 8;
                  if Children > Data'Length then
                     Bad ("colour table beyond the sample description");
                     return;
                  end if;
               end if;
               if Width = 0 or else Height = 0 then
                  Bad ("video sample description without a size");
                  return;
               end if;
               Track.Video.Size_Known := True;
               Track.Video.Coded_Width := Natural (Width);
               Track.Video.Coded_Height := Natural (Height);
               if Format in "avc1" | "avc3" then
                  Track.Codec := AVC;
               elsif Format = "vc-1" then
                  Track.Codec := VC1;
               elsif Format in "hvc1" | "hev1" then
                  Track.Codec := HEVC;
               elsif Format = "av01" then
                  Track.Codec := AV1;
               elsif Format = "vp08" then
                  Track.Codec := VP8;
               elsif Format = "vp09" then
                  Track.Codec := VP9;
               elsif Format = "jpeg" then
                  Track.Codec := MJPEG;
               elsif Format = "s263" then
                  --  3GPP TS 26.244; in capitals the code is Sorenson's.
                  Track.Codec := H263;
               elsif Format = "3IVD" then
                  Track.Codec := MS_MPEG4_V3;
               elsif Format = "mpeg" then
                  --  In capitals, as in AVI files, it may be either.
                  Track.Codec := MPEG1_Video;
               elsif Videolib.Internal.Video_Tags.Codec_Of (Format)
                 in MPEG1_Video | MPEG2_Video | MPEG4_Part2 | H263 | Sorenson_H263 | MS_MPEG4_V1 .. MS_MPEG4_V3 | FFV1
                   | VP3 | ProRes | VC3
               then
                  Track.Codec := Videolib.Internal.Video_Tags.Codec_Of (Format);
               elsif Format = "raw " then
                  Track.Codec := Raw_Video;
                  if Depth = 24 then
                     --  Packed R, G, B; each row starts on an even byte boundary (QTFF, uncompressed RGB).
                     Track.Video.Format_Known := True;
                     Track.Video.Native_Format := Videolib.Pixel_Formats.RGB_24;
                     Track.Video.Bit_Depth := 8;
                     Track.Video.Raw_Row_Alignment := 2;
                  else
                     Add (Env.Diagnostics, Mp4_Unsupported_Sample_Entry, Warning,
                          "uncompressed RGB of depth" & Natural_64'Image (Depth), Track => Track.Id);
                     Track.Support := Unsupported_Feature;
                  end if;
               elsif Format in "mjpa" | "mjpb" | "encv" | "resv" then
                  Track.Codec := (if Format = "encv" then Unknown_Codec else Other_Video);
               else
                  Track.Codec := Unknown_Codec;
               end if;
               if Track.Codec in MJPEG | Raw_Video then
                  Track.Video.Scan := Videolib.Tracks.Progressive;
               end if;
            end;
         elsif Track.Kind = Videolib.Tracks.Audio_Track then
            if not Has (36) then
               Bad ("sound sample description too short");
               return;
            end if;
            declare
               Version : constant Natural_64 := BE (Data, 16, 2);
               A       : Videolib.Tracks.Audio_Description renames Track.Audio;
            begin
               Children := 36;
               if D.Quick_Time and then Version = 1 then
                  Children := 52;
               elsif D.Quick_Time and then Version = 2 then
                  Children := 72;
               end if;
               if Children > Data'Length then
                  Bad ("sound sample description too short");
                  return;
               end if;
               if D.Quick_Time and then Version = 2 then
                  declare
                     Rate_Bits : constant Natural_64 := BE (Data, 41, 7) + Natural_64 (Data (40) mod 128) * 2 ** 56;
                     Rate      : constant Natural_64 := Integral_Rate (Rate_Bits, Data (40) >= 128);
                  begin
                     A.Channels_Known := True;
                     A.Channels := Natural (Natural_64'Min (BE (Data, 48, 4), 255));
                     A.Bits_Known := True;
                     A.Bits_Per_Sample := Natural (Natural_64'Min (BE (Data, 56, 4), 64));
                     --  lpcm: its formatSpecificFlags (byte order, float, signedness, packing) are the codec
                     --  configuration (QuickTime File Format, sound sample description version 2).
                     if Format = "lpcm" then
                        Set_Private (Track, Data, 60, 63);
                     end if;
                     if Rate > 0 then
                        A.Rate_Known := True;
                        A.Sample_Rate := Rate;
                     end if;
                  end;
               else
                  A.Channels_Known := True;
                  A.Channels := Natural (BE (Data, 24, 2));
                  A.Bits_Known := True;
                  A.Bits_Per_Sample := Natural (BE (Data, 26, 2));
                  if BE (Data, 32, 2) > 0 then
                     A.Rate_Known := True;
                     A.Sample_Rate := BE (Data, 32, 2);
                  end if;
               end if;
               if Format = "mp4a" then
                  Track.Codec := AAC;
               elsif Format = "Opus" then
                  Track.Codec := Opus;
               elsif Format = "fLaC" then
                  Track.Codec := FLAC;
               elsif Format = "ac-3" then
                  Track.Codec := AC3;
               elsif Format = "ec-3" then
                  Track.Codec := EAC3;
               elsif Format in "dtsc" | "dtsh" | "dtsl" | "dtse" then
                  Track.Codec := DTS;
               elsif Format = "mlpa" then
                  --  Its rate has all 32 bits, but some write it like others.
                  Track.Codec := TrueHD;
                  A.Sample_Rate := BE (Data, 32, 4);
                  if A.Sample_Rate >= 65_536 * 8_000 then
                     A.Sample_Rate := A.Sample_Rate / 65_536;
                  end if;
                  A.Rate_Known := A.Sample_Rate in 8_000 .. 768_000;
                  if not A.Rate_Known then
                     A.Sample_Rate := 0;
                  end if;
               elsif Format = "alac" then
                  Track.Codec := ALAC;
               elsif Format in ".mp3" | "ms" & Character'Val (0) & Character'Val (16#55#) then
                  Track.Codec := MP3;
                  Count_Packets (Version);
               elsif Format = ".mp2" then
                  Track.Codec := MP2;
                  Count_Packets (Version);
               elsif Format in "samr" | "sawb" then
                  --  One channel, although the entry says two (3GPP TS 26.244 section 6.5).
                  Track.Codec := (if Format = "samr" then AMR_NB else AMR_WB);
                  A.Channels := 1;
                  A.Rate_Known := True;
                  A.Sample_Rate := (if Format = "samr" then 8_000 else 16_000);
               elsif Format in "lpcm" | "sowt" | "twos" | "raw " | "in24" | "in32" | "fl32" | "fl64" | "ipcm" | "fpcm"
                             | "alaw" | "ulaw"
               then
                  Track.Codec := PCM_Audio;
               elsif Format = "ima4" or else Format in MS_ADPCM | IMA_ADPCM then
                  Track.Codec := ADPCM;
                  Count_Packets (Version);
               elsif Format = "enca" then
                  Track.Codec := Unknown_Codec;
               else
                  Track.Codec := Other_Audio;
               end if;
            end;
         elsif Track.Kind = Videolib.Tracks.Subtitle_Track then
            Track.Codec := (if Format in "tx3g" | "text" then Timed_Text elsif Format = "wvtt" then WebVTT
                            elsif Format = "stpp" then TTML_Subtitle
                            elsif Format in "c608" | "c708" then Closed_Captions else Other_Subtitle);
            Track.Subtitle.Styled := Track.Codec in Timed_Text | TTML_Subtitle | Closed_Captions;
            Track.Subtitle.Text := Track.Codec /= Other_Subtitle;
            Track.Support := (if Track.Subtitle.Text then Ok else Unsupported_Codec);
            Children := (if Format = "mp4s" then 16 else Data'Length);
            if Track.Subtitle.Text and then Data'Length > 16 then
               Set_Private (Track, Data, 16, Data'Last);
            end if;
         else
            Children := Data'Length;
         end if;

         if Track.Support /= Malformed then
            Walk (Children, Data'Length, 0);
         end if;
         if Track.Support = Malformed then
            return;
         end if;
         --  The object type of an MPEG-4 elementary stream refines the codec.
         if Format in "mp4v" | "mp4a" | "mp4s" and then not Track.Codec_Private.Is_Empty then
            declare
               Private_Bytes : Byte_Array (0 .. Byte_Offset (Track.Codec_Private.Length) - 1);
               OTI           : Natural;
               First, Last   : Byte_Offset;
            begin
               for I in Private_Bytes'Range loop
                  Private_Bytes (I) := Track.Codec_Private.Element (Natural (I));
               end loop;
               OTI := Object_Type (Private_Bytes, 0, Private_Bytes'Last, First, Last);
               case OTI is
                  when 16#20# => Track.Codec := MPEG4_Part2;
                  when 16#60# .. 16#65# => Track.Codec := MPEG2_Video;
                  when 16#6A# => Track.Codec := MPEG1_Video;
                  when 16#6C# => Track.Codec := MJPEG;
                  when 16#40# | 16#66# .. 16#68# => Track.Codec := AAC;
                  when 16#69# | 16#6B# => Track.Codec := MP3;
                  when 16#A9# .. 16#AB# => Track.Codec := DTS;
                  when 16#E0# =>
                     --  A number that programs which copy DVDs took for their subpictures.
                     if Track.Kind = Videolib.Tracks.Subtitle_Track then
                        Track.Codec := DVD_Subtitle;
                        Track.Support := Ok;
                        Set_Private (Track, Private_Bytes, First, Last);
                     end if;
                  when others => null;
               end case;
            end;
         end if;
      end;
   end Parse_Entry;

   ---------------------------------------------------------------------------------------------------------
   --  Open

   procedure Release_Tracks (D : in out MP4_Demuxer) is
   begin
      for T of D.Tracks loop
         Unload (D, T.all);
         Free_State (T);
      end loop;
      if D.Index_Charged > 0 then
         Memory_Budget.Release (D.Account, D.Index_Charged);
         D.Index_Charged := 0;
      end if;
      D.Fragments.Clear;
      D.Summaries.Clear;
      D.Fragmented := False;
      D.Bad_Fragment := 0;
      D.Bad_Status := Ok;
      D.Scan_Done := False;
      D.Scan_Position := 0;
      D.Tracks.Clear;
      if D.Charged > 0 then
         Memory_Budget.Release (D.Account, D.Charged);
         D.Charged := 0;
      end if;
      D.Media.Clear;
   end Release_Tracks;

   overriding procedure Open
     (D      : in out MP4_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      Seekable    : constant Boolean := Videolib.Sources.Can_Seek (Env.Source.all);
      Size_Known  : constant Boolean := Videolib.Sources.Size_Known (Env.Source.all);
      File_End    : constant Byte_Count :=
        (if Size_Known then Videolib.Sources.Size (Env.Source.all) else Unbounded_End);
      Top_Position : Byte_Count := 0;
      Top         : Box;
      Moov        : Box;
      Have_Moov   : Boolean := False;
      Have_Ftyp   : Boolean := False;
      Media_First : Boolean := False;
      Movie_Scale : Natural_64 := 0;
      Movie_Span  : Natural_64 := 0;
      Span_Known  : Boolean := False;
      Movie_Turn  : Signs := Identity;
      Have_Mvhd   : Boolean := False;
      --  The box with a compressed movie header.
      Packed      : Box;

      type Trex_Entry is record
         Id    : Natural_64 := 0;
         Value : Track_Defaults;
      end record;

      package Trex_Lists is new Ada.Containers.Vectors (Positive, Trex_Entry);

      Trexes        : Trex_Lists.Vector;
      Fragment_Span : Natural_64 := 0;
      Indexes       : Extent_Lists.Vector;

      procedure Fail (Code : Diagnostic_Code; Detail : String; Result : Status_Code; At_Offset : Byte_Count := 0) is
      begin
         Add (Env.Diagnostics, Code, Detail => Detail, Offset => Long_Long_Integer (At_Offset));
         Status := Result;
      end Fail;

      --  One trak box.
      procedure Parse_Trak (Trak : Box; Result : in out Status_Code) is
         P     : Track_Parse;
         S     : Track_Access;
         Track : Videolib.Tracks.Track_Info;

         procedure In_Stbl (B : Box; R : in out Status_Code) is
            T : Table;
         begin
            if B.Kind = "stsd" then
               if P.Has_Stsd then
                  P.Duplicate := True;
                  return;
               end if;
               P.Has_Stsd := True;
               declare
                  Head : Byte_Array (0 .. 7);
               begin
                  Read_Body (Env, B, 8, Head, R);
                  if R /= Ok then
                     return;
                  end if;
                  P.Descriptions := BE (Head, 4, 4);
                  if P.Descriptions > 0 then
                     if Payload_Size (B) < 16 then
                        Fail (Mp4_Bad_Box, "sample description table without an entry", Malformed, B.Start);
                        R := Malformed;
                        return;
                     end if;
                     Read_Header (Env, B.Data + 8, B.Finish, P.Sample_Entry, R);
                  end if;
               end;
            elsif B.Kind = "stts" then
               Read_Table (Env, B, T, 8, 4, 8, R);
               if R = Ok then
                  P.Stts_Seen := True;
                  S.Stts := T;
               end if;
            elsif B.Kind = "ctts" then
               Read_Table (Env, B, T, 8, 4, 8, R);
               if R = Ok then
                  S.Ctts := T;
               end if;
            elsif B.Kind = "stss" then
               Read_Table (Env, B, T, 4, 4, 8, R);
               if R = Ok then
                  S.Stss := T;
               end if;
            elsif B.Kind = "stsc" then
               Read_Table (Env, B, T, 12, 4, 8, R);
               if R = Ok then
                  S.Stsc := T;
               end if;
            elsif B.Kind = "stco" or else B.Kind = "co64" then
               Read_Table (Env, B, T, (if B.Kind = "stco" then 4 else 8), 4, 8, R);
               if R = Ok then
                  if S.Offsets.Present then
                     P.Duplicate := True;
                  end if;
                  S.Offsets := T;
               end if;
            elsif B.Kind = "stsz" or else B.Kind = "stz2" then
               declare
                  Head : Byte_Array (0 .. 11);
               begin
                  Read_Body (Env, B, 12, Head, R);
                  if R /= Ok then
                     return;
                  end if;
                  if S.Sizes.Present then
                     P.Duplicate := True;
                  end if;
                  T := (others => <>);
                  T.Present := True;
                  T.Count := BE (Head, 8, 4);
                  T.Offset := B.Data + 12;
                  if B.Kind = "stsz" then
                     T.Constant_Size := BE (Head, 4, 4);
                     T.Entry_Bytes := 4;
                     if T.Constant_Size = 0 and then Natural_64 (Payload_Size (B) - 12) / 4 < T.Count then
                        Fail (Mp4_Bad_Sample_Table, "stsz entries beyond the box", Malformed, B.Start);
                        R := Malformed;
                        return;
                     end if;
                  else
                     T.Field_Bits := Natural (Head (7));
                     if T.Field_Bits not in 4 | 8 | 16 then
                        Fail (Mp4_Bad_Sample_Table, "stz2 field size" & Natural'Image (T.Field_Bits), Malformed,
                              B.Start);
                        R := Malformed;
                        return;
                     elsif Table_Bytes (T) > Payload_Size (B) - 12 then
                        Fail (Mp4_Bad_Sample_Table, "stz2 entries beyond the box", Malformed, B.Start);
                        R := Malformed;
                        return;
                     end if;
                  end if;
                  S.Sizes := T;
               end;
            end if;
         end In_Stbl;

         procedure In_Dinf (B : Box; R : in out Status_Code) is
         begin
            if B.Kind /= "dref" then
               return;
            end if;
            declare
               Head  : Byte_Array (0 .. 7);
               Count : Natural_64;
               At_Entry : Byte_Count := B.Data + 8;
               E     : Box;
            begin
               Read_Body (Env, B, 8, Head, R);
               if R /= Ok then
                  return;
               end if;
               Count := BE (Head, 4, 4);
               for I in 1 .. Count loop
                  exit when At_Entry >= B.Finish;
                  Read_Header (Env, At_Entry, B.Finish, E, R);
                  if R /= Ok then
                     return;
                  end if;
                  declare
                     Flags : Byte_Array (0 .. 3);
                  begin
                     Read_Body (Env, E, 4, Flags, R);
                     if R /= Ok then
                        return;
                     end if;
                     --  Flag 1: the media data is in the same file.
                     if Flags (3) mod 2 = 0 then
                        P.External := True;
                     end if;
                  end;
                  At_Entry := E.Finish;
                  Work_Budget.Charge (Env.Work, 1, R);
                  if R /= Ok then
                     return;
                  end if;
               end loop;
            end;
         end In_Dinf;

         procedure In_Minf (B : Box; R : in out Status_Code) is
         begin
            if B.Kind = "stbl" then
               Children (Env, B, B.Data, 6, In_Stbl'Access, R);
            elsif B.Kind = "dinf" then
               Children (Env, B, B.Data, 6, In_Dinf'Access, R);
            end if;
         end In_Minf;

         procedure In_Mdia (B : Box; R : in out Status_Code) is
         begin
            if B.Kind = "mdhd" then
               declare
                  Data : Byte_Array (0 .. 33) := [others => 0];
                  Size : constant Byte_Count := Byte_Count'Min (34, Payload_Size (B));
               begin
                  Read_Body (Env, B, 24, Data (0 .. Byte_Offset (Size) - 1), R);
                  if R /= Ok then
                     return;
                  end if;
                  declare
                     V1       : constant Boolean := Data (0) = 1;
                     Language : constant Natural_64 := (if V1 then BE (Data, 32, 2) else BE (Data, 20, 2));
                     Code     : String (1 .. 3);
                  begin
                     if V1 and then Size < 34 then
                        Fail (Mp4_Bad_Box, "mdhd version 1 too short", Malformed, B.Start);
                        R := Malformed;
                        return;
                     end if;
                     P.Has_Mdhd := True;
                     P.Scale := (if V1 then BE (Data, 20, 4) else BE (Data, 12, 4));
                     if V1 then
                        if Data (24) < 16#80# then
                           P.Duration := BE (Data, 24, 8);
                           P.Duration_Known := P.Duration /= 2 ** 63 - 1;
                        end if;
                     else
                        P.Duration := BE (Data, 16, 4);
                        P.Duration_Known := P.Duration /= 16#FFFF_FFFF#;
                     end if;
                     --  ISO 639-2/T packed in three 5-bit values (offset 0x60); smaller values are QuickTime
                     --  Macintosh language codes, not kept.
                     if Language >= 16#400# and then Language < 16#8000# then
                        Code (1) := Character'Val (Natural ((Language / 1024) mod 32) + 16#60#);
                        Code (2) := Character'Val (Natural ((Language / 32) mod 32) + 16#60#);
                        Code (3) := Character'Val (Natural (Language mod 32) + 16#60#);
                        if (for all C of Code => C in 'a' .. 'z') then
                           P.Language := To_Unbounded_String (Code);
                        end if;
                     end if;
                  end;
               end;
            elsif B.Kind = "hdlr" then
               declare
                  Data : Byte_Array (0 .. 11);
               begin
                  Read_Body (Env, B, 12, Data, R);
                  if R /= Ok then
                     return;
                  end if;
                  P.Handler := Four_CC (Data, 8);
                  P.Has_Hdlr := True;
               end;
            elsif B.Kind = "minf" then
               Children (Env, B, B.Data, 5, In_Minf'Access, R);
            end if;
         end In_Mdia;

         procedure In_Edts (B : Box; R : in out Status_Code) is
         begin
            if B.Kind = "elst" then
               declare
                  Head : Byte_Array (0 .. 7);
               begin
                  Read_Body (Env, B, 8, Head, R);
                  if R /= Ok then
                     return;
                  end if;
                  Read_Table (Env, B, P.Elst, (if Head (0) = 1 then 20 else 12), 4, 8, R);
                  P.Edits_Seen := True;
               end;
            end if;
         end In_Edts;

         procedure In_Trak (B : Box; R : in out Status_Code) is
         begin
            if B.Kind = "tkhd" then
               declare
                  Data : Byte_Array (0 .. 95) := [others => 0];
                  Size : constant Byte_Count := Byte_Count'Min (96, Payload_Size (B));
               begin
                  Read_Body (Env, B, 84, Data (0 .. Byte_Offset (Size) - 1), R);
                  if R /= Ok then
                     return;
                  end if;
                  declare
                     V1 : constant Boolean := Data (0) = 1;
                     M  : constant Byte_Offset := (if V1 then 52 else 40);
                  begin
                     if V1 and then Size < 96 then
                        Fail (Mp4_Bad_Box, "tkhd version 1 too short", Malformed, B.Start);
                        R := Malformed;
                        return;
                     end if;
                     P.Has_Tkhd := True;
                     P.Enabled := Data (3) mod 2 = 1;
                     P.Number := (if V1 then BE (Data, 20, 4) else BE (Data, 12, 4));
                     Read_Matrix (Data, M, P.Matrix, P.Matrix_Valid);
                     P.Shift_X := Shift_At (Data, M + 24);
                     P.Shift_Y := Shift_At (Data, M + 28);
                     P.Display_Width := BE (Data, M + 36, 4) / 65_536;
                     P.Display_Height := BE (Data, M + 40, 4) / 65_536;
                  end;
               end;
            elsif B.Kind = "mdia" then
               Children (Env, B, B.Data, 4, In_Mdia'Access, R);
            elsif B.Kind = "edts" then
               Children (Env, B, B.Data, 4, In_Edts'Access, R);
            end if;
         end In_Trak;

         Duration_Value : Natural_64 := 0;
         Single_Delta   : Natural_64 := 0;
      begin
         if Natural (D.Tracks.Length) >= Env.Bounds.Max_Tracks then
            Add (Env.Diagnostics, Track_Limit, Warning, "tracks beyond Max_Tracks ignored");
            return;
         end if;
         Memory_Budget.Reserve (D.Account, Track_Bytes, Result);
         if Result /= Ok then
            return;
         end if;
         D.Charged := D.Charged + Track_Bytes;
         S := new Track_State;
         D.Tracks.Append (S);
         S.Id := Track_Id (D.Tracks.Length);
         S.Signed_Ctts := D.Quick_Time;
         Track.Id := S.Id;
         Children (Env, Trak, Trak.Data, 3, In_Trak'Access, Result);
         if Result /= Ok then
            return;
         end if;
         if not P.Has_Tkhd or else not P.Has_Mdhd or else not P.Has_Hdlr then
            Fail (Mp4_Bad_Box, "track without tkhd, mdhd or hdlr", Malformed, Trak.Start);
            Result := Malformed;
            return;
         end if;

         Track.Container_Number := P.Number;
         Track.Enabled := P.Enabled;
         Track.Default := P.Enabled;
         Track.Language := P.Language;
         Track.Support := Ok;
         if P.Handler = "vide" then
            Track.Kind := Videolib.Tracks.Video_Track;
         elsif P.Handler = "soun" then
            Track.Kind := Videolib.Tracks.Audio_Track;
         elsif P.Handler in "text" | "sbtl" | "subt" | "clcp" | "subp" then
            Track.Kind := Videolib.Tracks.Subtitle_Track;
            if P.Display_Width in 1 .. 65_535 and then P.Display_Height in 1 .. 65_535 then
               Track.Subtitle.Left := P.Shift_X;
               Track.Subtitle.Top := P.Shift_Y;
               Track.Subtitle.Width := Natural (P.Display_Width);
               Track.Subtitle.Height := Natural (P.Display_Height);
            end if;
         else
            Track.Kind := Videolib.Tracks.Other_Track;
            Track.Support := Unsupported_Codec;
         end if;
         if P.Scale = 0 then
            Add (Env.Diagnostics, Mp4_Bad_Box, Detail => "media time scale 0", Track => Track.Id);
            Track.Support := Malformed;
         else
            S.Base := Videolib.Timestamps.Make (1, Positive_64 (P.Scale));
            Track.Time_Base := S.Base;
         end if;

         S.Samples := (if S.Sizes.Present then S.Sizes.Count else 0);
         S.Number := P.Number;
         S.Descriptions := P.Descriptions;
         Track.Count_Known := True;
         Track.Packet_Count := S.Samples;

         if P.Duplicate then
            Add (Env.Diagnostics, Mp4_Bad_Sample_Table, Detail => "duplicate sample table box", Track => Track.Id);
            Track.Support := Malformed;
         end if;

         if Track.Support /= Malformed and then P.Descriptions = 0 and then S.Samples > 0 then
            Add (Env.Diagnostics, Mp4_Bad_Sample_Table, Detail => "samples without a sample description",
                 Track => Track.Id);
            Track.Support := Malformed;
         end if;
         if Track.Support /= Malformed and then P.Descriptions > 0 and then Track.Kind /= Videolib.Tracks.Other_Track
         then
            Parse_Entry (D, Env, P, Track, S.all, Result);
            if Result /= Ok then
               return;
            end if;
         end if;
         if Track.Support /= Malformed then
            Validate (Env, S.all, P.Descriptions, Duration_Value, Single_Delta, Result);
            S.Moov_Decode := Tick (Duration_Value);
            if Result = Malformed then
               Result := Ok;
               Track.Support := Malformed;
            elsif Result /= Ok then
               return;
            end if;
         end if;

         if Track.Support /= Malformed then
            if Track.Codec = Unknown_Codec and then Track.Support = Ok and then not Track.Encrypted then
               Add (Env.Diagnostics, Mp4_Unsupported_Sample_Entry, Warning,
                    "unknown sample description " & Printable (P.Sample_Entry.Kind), Track => Track.Id);
               Track.Support := Unsupported_Codec;
            end if;
            if S.Other_Description then
               Add (Env.Diagnostics, Mp4_Unsupported_Sample_Entry, Warning, "more than one sample description used",
                    Track => Track.Id);
               Track.Support := Unsupported_Feature;
            end if;
            if P.External then
               Add (Env.Diagnostics, Mp4_External_Reference, Warning, "media data in another file",
                    Track => Track.Id);
               Track.Support := Unsupported_Feature;
            end if;
            if Track.Encrypted then
               Add (Env.Diagnostics, Mp4_Protected, Warning, "protected sample description", Track => Track.Id);
               Track.Support := Protected_Content;
            end if;
            if not P.Matrix_Valid then
               Add (Env.Diagnostics, Mp4_Bad_Matrix, Warning, "track matrix is not an orthogonal unit transform",
                    Track => Track.Id);
            end if;
         end if;

         if Track.Kind = Videolib.Tracks.Video_Track then
            Track.Video.Display := Orientation_Of (Product (P.Matrix, Movie_Turn));
            if P.Display_Width > 0 and then P.Display_Height > 0 then
               Track.Video.Display_Known := True;
               Track.Video.Display_Width := Natural (Natural_64'Min (P.Display_Width, 65_535));
               Track.Video.Display_Height := Natural (Natural_64'Min (P.Display_Height, 65_535));
            end if;
            if Single_Delta > 0 and then P.Scale > 0 then
               Track.Video.Rate_Known := True;
               Track.Video.Frame_Rate := (Positive_64 (P.Scale), Positive_64 (Single_Delta));
            end if;
         end if;

         if Track.Kind = Videolib.Tracks.Audio_Track and then not Track.Audio.Rate_Known and then P.Scale >= 65_536 then
            --  A sample entry of the first version has no room for the rate; the time scale is then the same.
            Track.Audio.Rate_Known := True;
            Track.Audio.Sample_Rate := P.Scale;
         end if;

         if Track.Codec in AAC | AC3 | EAC3 | DTS | TrueHD | MP2 | MP3 | AMR_NB | AMR_WB and then P.Scale > 0 then
            declare
               --  The 16 bits of a sample entry leave out rates from 65536 Hz on; the time scale of such a track is its
               --  rate.
               Rate   : constant Natural_64 :=
                 (if Track.Audio.Rate_Known and then Track.Audio.Sample_Rate > 0 then Track.Audio.Sample_Rate
                  else P.Scale);
               Frames : constant Natural_64 :=
                 (case Track.Codec is
                     when AAC | DTS | TrueHD | AMR_NB | AMR_WB =>
                       Natural_64 (Audio_Lead.Packet_Samples (Track)) * Natural_64 (Audio_Lead.History (Track)),
                     when MP2 => 1_152,
                     when MP3 => 3 * 1_152,
                     when others => 1_536);
            begin
               S.Lead_In := Tick ((Frames * P.Scale + Rate - 1) / Rate);
               S.Seldom := Audio_Lead.Starts_Seldom (Track);
               if Track.Codec in MP2 | MP3 then
                  S.Lead := Audio_Lead.Lead_Of
                    (Track.Codec, Rate, Mono => Track.Audio.Channels_Known and then Track.Audio.Channels = 1);
               end if;
            end;
         end if;

         if Track.Support /= Malformed and then P.Scale > 0 then
            --  Edits: leading empty edits and one unit-rate media edit; anything else is refused.
            declare
               Empty    : Natural_64 := 0;
               Index    : Natural_64 := 0;
               Value    : Natural_64 := 0;
               Span     : Natural_64 := 0;
               Media_Start : Integer_64 := 0;
               Rate     : Natural_64 := 0;
               Wide     : constant Boolean := P.Elst.Entry_Bytes = 20;
               Supported : Boolean := True;
               Shifted  : Tick := 0;
               Edit_Span : Tick := 0;

               procedure Read_Edit (I : Natural_64; R : out Status_Code) is
               begin
                  if Wide then
                     Entry_Field (Env, P.Elst, I, 0, 8, Span, R);
                     if R = Ok then
                        Entry_Field (Env, P.Elst, I, 8, 4, Value, R);
                     end if;
                     if R = Ok then
                        declare
                           Low : Natural_64;
                        begin
                           Entry_Field (Env, P.Elst, I, 12, 4, Low, R);
                           --  A 64-bit signed media time: -1 is all ones.
                           if Value = 16#FFFF_FFFF# and then Low = 16#FFFF_FFFF# then
                              Media_Start := -1;
                           elsif Value >= 2 ** 31 then
                              Media_Start := -2;
                           else
                              Media_Start := Integer_64 (Value * 2 ** 32 + Low);
                           end if;
                        end;
                     end if;
                     if R = Ok then
                        Entry_Field (Env, P.Elst, I, 16, 4, Rate, R);
                     end if;
                  else
                     Entry_Field (Env, P.Elst, I, 0, 4, Span, R);
                     if R = Ok then
                        Entry_Field (Env, P.Elst, I, 4, 4, Value, R);
                        Media_Start := Signed_32 (Value);
                     end if;
                     if R = Ok then
                        Entry_Field (Env, P.Elst, I, 8, 4, Rate, R);
                     end if;
                  end if;
                  if R = Ok then
                     Work_Budget.Charge (Env.Work, 1, R);
                  end if;
               end Read_Edit;

               Movie_Base : Videolib.Timestamps.Time_Base;
               Edit_R     : Status_Code;
            begin
               if P.Edits_Seen and then P.Elst.Present and then P.Elst.Count > 0 then
                  Movie_Base := Videolib.Timestamps.Make (1, Positive_64 (Movie_Scale));
                  loop
                     Read_Edit (Index, Edit_R);
                     if Edit_R /= Ok then
                        Result := Edit_R;
                        return;
                     end if;
                     exit when Media_Start /= -1;
                     if Span > Time_Limit - Empty then
                        Supported := False;
                        exit;
                     end if;
                     Empty := Empty + Span;
                     Index := Index + 1;
                     if Index = P.Elst.Count then
                        Supported := False;
                        exit;
                     end if;
                  end loop;
                  if Supported then
                     if Media_Start < 0 or else Rate /= 16#0001_0000# or else Index + 1 /= P.Elst.Count
                       or else Natural_64 (Media_Start) > Time_Limit or else Span > Time_Limit
                     then
                        Supported := False;
                     end if;
                  end if;
                  if Supported then
                     Videolib.Timestamps.Rescale (Tick (Empty), Movie_Base, S.Base, Shifted, Edit_R);
                     if Edit_R = Ok then
                        Videolib.Timestamps.Rescale (Tick (Span), Movie_Base, S.Base, Edit_Span, Edit_R);
                     end if;
                     Supported := Edit_R = Ok and then Shifted < Tick (Time_Limit)
                       and then Edit_Span < Tick (Time_Limit);
                  end if;
                  if Supported then
                     S.Shift := Shifted - Tick (Media_Start);
                     Track.Start := Videolib.Timestamps.At_Tick (Shifted);
                     if Track.Kind = Videolib.Tracks.Audio_Track and then Media_Start > 0 then
                        S.Sound_Start := Shifted;
                     end if;
                     if Span > 0 then
                        Track.Duration := Videolib.Timestamps.At_Tick (Shifted + Edit_Span);
                        if Track.Kind = Videolib.Tracks.Audio_Track then
                           S.Sound_End := Shifted + Edit_Span;
                           --  The clock of the movie may be coarse: the rest of its last tick may have been cut off.
                           S.Sound_Slack := Tick (P.Scale / Natural_64'Max (Movie_Scale, 1));
                        end if;
                     elsif P.Duration_Known and then P.Duration <= Time_Limit then
                        Track.Duration := Videolib.Timestamps.At_Tick (Tick (P.Duration) + S.Shift);
                     end if;
                  else
                     Add (Env.Diagnostics, Mp4_Unsupported_Edit, Warning,
                          "edit list other than empty edits and one unit-rate media edit", Track => Track.Id);
                     Track.Support := Unsupported_Feature;
                  end if;
               elsif P.Duration_Known and then P.Duration > 0 and then P.Duration <= Time_Limit then
                  Track.Duration := Videolib.Timestamps.At_Tick (Tick (P.Duration));
               elsif Duration_Value > 0 then
                  Track.Duration := Videolib.Timestamps.At_Tick (Tick (Duration_Value));
               end if;
            end;
         end if;

         S.Active := Track.Support in Ok | Unsupported_Codec and then S.Samples > 0
           and then Track.Kind /= Videolib.Tracks.Other_Track;
         S.Usable := S.Active;
         if S.Active then
            declare
               C : Cursor;
            begin
               Position (Env, S.all, C, 0, Result);
               S.Next := C;
            end;
            if Result = Malformed then
               Result := Ok;
               Track.Support := Malformed;
               S.Active := False;
               S.Usable := False;
            elsif Result /= Ok then
               return;
            end if;
         end if;
         Info.Tracks.Append (Track);
      end Parse_Trak;

      procedure In_Mvex (B : Box; R : in out Status_Code) is
      begin
         if B.Kind = "trex" then
            declare
               Data : Byte_Array (0 .. 23);
               E    : Trex_Entry;
            begin
               Read_Body (Env, B, 24, Data, R);
               if R /= Ok then
                  return;
               end if;
               E.Id := BE (Data, 4, 4);
               E.Value := (Present => True, Description => BE (Data, 8, 4), Duration => BE (Data, 12, 4),
                           Size => BE (Data, 16, 4), Flags => BE (Data, 20, 4));
               if (for some T of Trexes => T.Id = E.Id) then
                  Fail (Mp4_Bad_Fragment, "two trex boxes for one track", Malformed, B.Start);
                  R := Malformed;
                  return;
               end if;
               Trexes.Append (E);
            end;
         elsif B.Kind = "mehd" then
            declare
               Data : Byte_Array (0 .. 11) := [others => 0];
            begin
               Read_Body (Env, B, 8, Data (0 .. 7), R);
               if R /= Ok then
                  return;
               end if;
               if Data (0) = 1 then
                  Read_Body (Env, B, 12, Data, R);
                  if R /= Ok then
                     return;
                  end if;
                  Fragment_Span := (if Data (4) < 16#80# then BE (Data, 4, 8) else 0);
               else
                  Fragment_Span := BE (Data, 4, 4);
               end if;
            end;
         end if;
      end In_Mvex;

      --  The parts of a compressed movie header (QuickTime File Format, "Compressed Movie Resources").
      procedure In_Cmov (B : Box; R : in out Status_Code) is
         use type Zlib.Status_Code;
         Head : Byte_Array (0 .. 3);
      begin
         if B.Kind = "dcom" then
            Read_Body (Env, B, 4, Head, R);
            if R = Ok and then Four_CC (Head, 0) /= "zlib" then
               Fail (Generic_Unsupported, "a movie header compressed as " & Printable (Four_CC (Head, 0)),
                     Unsupported_Feature, B.Start);
               R := Unsupported_Feature;
            end if;
         elsif B.Kind = "cmvd" then
            if not Env.Unpacked.Is_Null then
               Fail (Mp4_Bad_Box, "two compressed movie headers", Malformed, B.Start);
               R := Malformed;
               return;
            end if;
            Read_Body (Env, B, 5, Head, R);
            if R /= Ok then
               return;
            elsif Payload_Size (B) > Env.Bounds.Max_Metadata_Bytes then
               Fail (Metadata_Limit, "a compressed movie header larger than Max_Metadata_Bytes", Over_Limit, B.Start);
               R := Over_Limit;
               return;
            end if;
            declare
               type Byte_Access is access Byte_Array;
               type Coded_Access is access Zlib.Byte_Array;
               procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Byte_Access);
               procedure Free is new Ada.Unchecked_Deallocation (Zlib.Byte_Array, Coded_Access);
               Data   : Byte_Access := new Byte_Array (1 .. Byte_Offset (Payload_Size (B) - 4));
               Coded  : Coded_Access := new Zlib.Byte_Array (1 .. Data'Length);
               Code   : Zlib.Status_Code;
            begin
               Read_Exact (Env, B.Data + 4, Data.all, R);
               for I in Coded'Range loop
                  Coded (I) := Zlib.Byte (Data (Byte_Offset (I)));
               end loop;
               Free (Data);
               if R = Ok then
                  declare
                     Output : constant Zlib.Byte_Array :=
                       Zlib.Inflate_Limited (Coded.all, Zlib.Zlib_Header, Natural (Env.Bounds.Max_Metadata_Bytes),
                                             Code);
                  begin
                     if Code = Zlib.Insufficient_Memory then
                        Fail (Metadata_Limit, "a movie header larger than Max_Metadata_Bytes", Over_Limit, B.Start);
                        R := Over_Limit;
                     elsif Code /= Zlib.Ok or else Output'Length < 8 then
                        Fail (Mp4_Bad_Box, "a damaged compressed movie header", Malformed, B.Start);
                        R := Malformed;
                     else
                        Work_Budget.Charge (Env.Work, Output'Length, R);
                        if R = Ok then
                           Buffers.Allocate (Env.Unpacked, Env.Account, Byte_Count (Output'Length), R);
                        end if;
                        if R = Ok then
                           for I in Output'Range loop
                              Env.Unpacked.Data (Byte_Offset (I - Output'First + 1)) := Byte (Output (I));
                           end loop;
                        end if;
                     end if;
                  end;
               end if;
               Free (Coded);
            end;
         end if;
      end In_Cmov;

      --  The movie's title, tags and chapters: iTunes' list, QuickTime's texts and Nero's chapters. Nothing in here can
      --  keep a file from opening.
      procedure In_Udta (B : Box; R : in out Status_Code) is
         Copyright : constant Character := Character'Val (16#A9#);

         function Name_Of (Kind : String) return String is
           (if Kind = Copyright & "nam" then "title" elsif Kind = Copyright & "ART" then "artist"
            elsif Kind = Copyright & "alb" then "album" elsif Kind = Copyright & "cmt" then "comment"
            elsif Kind = Copyright & "day" then "date" elsif Kind = Copyright & "gen" then "genre"
            elsif Kind = Copyright & "wrt" then "composer" elsif Kind = Copyright & "too" then "encoder"
            elsif Kind = Copyright & "swr" then "encoder" elsif Kind = "aART" then "album_artist"
            elsif Kind = "cprt" or else Kind = Copyright & "cpy" then "copyright"
            elsif Kind = "desc" or else Kind = Copyright & "des" then "description"
            elsif Kind = "ldes" then "synopsis" elsif Kind = "tvsh" then "show" else "");

         type Byte_Access is access Byte_Array;
         procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Byte_Access);
         Data : Byte_Access;
         Good : Boolean := True;

         function Text (First, Last : Byte_Offset) return String is
            Stop   : constant Byte_Offset :=
              Byte_Offset'Min (Last, First + Byte_Offset (Env.Bounds.Max_Metadata_Field) - 1);
            Result : String (1 .. Natural (Byte_Offset'Max (Stop - First + 1, 0)));
         begin
            for K in Result'Range loop
               Result (K) := Character'Val (Data (First + Byte_Offset (K) - 1));
            end loop;
            return Clean_Text (Env, Result);
         end Text;

         procedure Add_Tag (Name, Value : String) is
         begin
            if Name /= "" and then Value /= "" then
               Info.Tags.Append
                 (Videolib.Metadata.Tag'(No_Track, To_Unbounded_String (Name), To_Unbounded_String (Value)));
               if Name = "title" and then Length (Info.Title) = 0 then
                  Info.Title := To_Unbounded_String (Value);
               end if;
            end if;
         end Add_Tag;

         --  Call Each for the boxes from First to Last.
         procedure Walk
           (First, Last : Byte_Offset; Each : not null access procedure (Kind : String; First, Last : Byte_Offset))
         is
            Pos  : Byte_Offset := First;
            Size : Natural_64;
         begin
            while Good and then Last - Pos >= 7 loop
               Size := BE (Data.all, Pos, 4);
               if Size < 8 or else Size > Natural_64 (Last - Pos + 1) then
                  --  QuickTime ends a list with four zero bytes.
                  Good := Size = 0;
                  return;
               end if;
               declare
                  Kind : String (1 .. 4);
               begin
                  for K in Kind'Range loop
                     Kind (K) := Character'Val (Data (Pos + 3 + Byte_Offset (K)));
                  end loop;
                  Each (Kind, Pos + 8, Pos + Byte_Offset (Size) - 1);
               end;
               Pos := Pos + Byte_Offset (Size);
            end loop;
         end Walk;

         --  One fact of iTunes' list.
         procedure In_List (Kind : String; First, Last : Byte_Offset) is
            Name  : Unbounded_String := To_Unbounded_String (Name_Of (Kind));
            Value : Unbounded_String;

            procedure In_Fact (Kind : String; First, Last : Byte_Offset) is
            begin
               if Kind = "name" and then Last - First >= 4 then
                  Name := To_Unbounded_String (Text (First + 4, Last));
               elsif Kind = "data" and then Last - First >= 7 and then BE (Data.all, First, 4) = 1
                 and then Length (Value) = 0
               then
                  Value := To_Unbounded_String (Text (First + 8, Last));
               end if;
            end In_Fact;
         begin
            Walk (First, Last, In_Fact'Access);
            Add_Tag (To_String (Name), To_String (Value));
         end In_List;

         procedure In_Meta (Kind : String; First, Last : Byte_Offset) is
         begin
            if Kind = "ilst" then
               Walk (First, Last, In_List'Access);
            end if;
         end In_Meta;

         --  Nero's list: a start in units of 100 ns and a title for each chapter.
         procedure Read_Chapters (First, Last : Byte_Offset) is
            Pos  : Byte_Offset := First + (if Data (First) = 1 then 9 else 5);
            Size : Byte_Offset;
            Item : Videolib.Metadata.Chapter;
         begin
            if Info.Chapters.Is_Empty and then Pos - 1 <= Last then
               for K in 1 .. Natural (Data (Pos - 1)) loop
                  Good := Last - Pos >= 8 and then Data (Pos) = 0;
                  exit when not Good;
                  Size := Byte_Offset (Data (Pos + 8));
                  Good := Last - Pos - 8 >= Size;
                  exit when not Good;
                  Item.Start := Videolib.Timestamps.At_Tick (Tick (BE (Data.all, Pos, 8)) * 100);
                  Item.Title := To_Unbounded_String (Text (Pos + 9, Pos + 8 + Size));
                  Info.Chapters.Append (Item);
                  Pos := Pos + 9 + Size;
               end loop;
            end if;
         end Read_Chapters;

         procedure In_Data (Kind : String; First, Last : Byte_Offset) is
         begin
            if Kind = "meta" and then Last - First >= 11 then
               --  ISO's box has a version and flags, QuickTime's has not.
               Walk (First + (if BE (Data.all, First, 4) = 0 then 4 else 0), Last, In_Meta'Access);
            elsif Kind = "chpl" and then Last - First >= 5 then
               Read_Chapters (First, Last);
            elsif Kind (Kind'First) = Copyright and then Last - First >= 4 then
               Add_Tag (Name_Of (Kind),
                        Text (First + 4, Byte_Offset'Min (Last, First + 3 + Byte_Offset (BE (Data.all, First, 2)))));
            end if;
         end In_Data;
      begin
         if Payload_Size (B) > Env.Bounds.Max_Metadata_Bytes then
            Add (Env.Diagnostics, Metadata_Limit, Warning, "movie tags beyond Max_Metadata_Bytes ignored");
            return;
         elsif Payload_Size (B) < 8 then
            return;
         end if;
         Data := new Byte_Array (0 .. Byte_Offset (Payload_Size (B)) - 1);
         Read_Exact (Env, B.Data, Data.all, R);
         if R = Ok then
            Work_Budget.Charge (Env.Work, Data'Length, R);
         end if;
         if R = Ok then
            Walk (Data'First, Data'Last, In_Data'Access);
            if not Good then
               Add (Env.Diagnostics, Mp4_Bad_Box, Warning, "damaged movie tags", Offset => Long_Long_Integer (B.Start));
            end if;
         end if;
         Free (Data);
      end In_Udta;

      procedure In_Moov (B : Box; R : in out Status_Code) is
      begin
         if B.Kind = "mvhd" then
            declare
               Data : Byte_Array (0 .. 87) := [others => 0];
               Size : constant Byte_Count := Byte_Count'Min (88, Payload_Size (B));
               V1   : Boolean;
               Valid : Boolean;
            begin
               Read_Body (Env, B, 76, Data (0 .. Byte_Offset (Size) - 1), R);
               if R /= Ok then
                  return;
               end if;
               V1 := Data (0) = 1;
               if V1 and then Size < 88 then
                  Fail (Mp4_Bad_Box, "mvhd version 1 too short", Malformed, B.Start);
                  R := Malformed;
                  return;
               end if;
               Have_Mvhd := True;
               Movie_Scale := (if V1 then BE (Data, 20, 4) else BE (Data, 12, 4));
               if V1 then
                  if Data (24) < 16#80# then
                     Movie_Span := BE (Data, 24, 8);
                     Span_Known := Movie_Span /= 2 ** 63 - 1 and then Movie_Span > 0;
                  end if;
               else
                  Movie_Span := BE (Data, 16, 4);
                  Span_Known := Movie_Span /= 16#FFFF_FFFF# and then Movie_Span > 0;
               end if;
               Read_Matrix (Data, (if V1 then 48 else 36), Movie_Turn, Valid);
               if not Valid then
                  Add (Env.Diagnostics, Mp4_Bad_Matrix, Warning, "movie matrix is not an orthogonal unit transform");
               end if;
               if Movie_Scale = 0 then
                  Fail (Mp4_Bad_Box, "movie time scale 0", Malformed, B.Start);
                  R := Malformed;
               end if;
            end;
         elsif B.Kind = "trak" then
            if not Have_Mvhd then
               Fail (Mp4_Bad_Box, "track before the movie header", Malformed, B.Start);
               R := Malformed;
               return;
            end if;
            Parse_Trak (B, R);
         elsif B.Kind = "mvex" then
            D.Fragmented := True;
            Children (Env, B, B.Data, 3, In_Mvex'Access, R);
         elsif B.Kind = "udta" then
            In_Udta (B, R);
         elsif B.Kind = "cmov" then
            if Packed.Kind = "cmov" then
               Fail (Mp4_Bad_Box, "a compressed movie header within another", Malformed, B.Start);
               R := Malformed;
            else
               Packed := B;
               Children (Env, B, B.Data, 3, In_Cmov'Access, R);
            end if;
         end if;
      end In_Moov;
      --  The fragments of a fragmented movie: defaults, the open-time scan of a seekable source, the segment
      --  indexes and each track's counts.
      procedure Open_Fragments (Result : out Status_Code) is
      begin
         Result := Ok;
         D.Seekable := Seekable;
         D.File_End := File_End;
         for E of Trexes loop
            for T of D.Tracks loop
               if T.Number = E.Id then
                  T.Defaults := E.Value;
               end if;
            end loop;
         end loop;
         for T of D.Tracks loop
            T.Decode_End := T.Moov_Decode;
            T.Index_End := T.Samples;
         end loop;
         if Seekable then
            for K in D.Fragments.First_Index .. D.Fragments.Last_Index loop
               Parse_Fragment (D, Env, K, False, 0, Result);
               if Result in Malformed | Truncated | Unsupported_Feature then
                  --  Delivery ends at the damaged or unsupported fragment with its status.
                  D.Bad_Fragment := K;
                  D.Bad_Status := Result;
                  while not D.Summaries.Is_Empty and then D.Summaries.Last_Element.Fragment = K loop
                     D.Summaries.Delete_Last;
                  end loop;
                  Result := Ok;
                  exit;
               elsif Result /= Ok then
                  return;
               end if;
            end loop;
            for I in Indexes.First_Index .. Indexes.Last_Index loop
               Verify_Index (D, Env, Indexes (I).First, Indexes (I).Past, Result);
               if Result /= Ok then
                  return;
               end if;
            end loop;
         end if;
         for I in 1 .. Natural (D.Tracks.Length) loop
            declare
               S     : Track_State renames D.Tracks (I).all;
               Track : Videolib.Tracks.Track_Info renames Info.Tracks (I);
            begin
               S.Total := S.Samples;
               for M of D.Summaries loop
                  if M.Track = I then
                     S.Total := S.Total + M.Count;
                  end if;
               end loop;
               if S.Issue /= Ok and then Track.Support in Ok | Unsupported_Codec then
                  Track.Support := S.Issue;
               end if;
               if Seekable then
                  Track.Packet_Count := S.Total;
                  Track.Count_Known := D.Bad_Fragment = 0;
                  if D.Bad_Fragment = 0 and then not Track.Duration.Known and then S.Total > S.Samples then
                     Track.Duration := Videolib.Timestamps.At_Tick (S.Decode_End + S.Shift);
                  end if;
               else
                  Track.Count_Known := False;
               end if;
               S.Usable := Track.Support in Ok | Unsupported_Codec and then Track.Kind /= Videolib.Tracks.Other_Track
                 and then (if Seekable then S.Total > 0 else S.Samples > 0 or else S.Defaults.Present);
               S.Active := S.Usable and then S.Next.Sample < S.Samples;
               S.Frag := 0;
               if Seekable and then S.Usable and then S.Samples = 0 then
                  Advance_Track (D, Env, I, Result);
                  if Result /= Ok then
                     return;
                  end if;
               end if;
            end;
         end loop;
         if not Info.Duration.Known and then Fragment_Span > 0 and then Fragment_Span <= Time_Limit then
            declare
               Value : Tick;
               R     : Status_Code;
            begin
               Videolib.Timestamps.Rescale
                 (Tick (Fragment_Span), Videolib.Timestamps.Make (1, Positive_64 (Movie_Scale)),
                  Videolib.Timestamps.Nanoseconds, Value, R);
               if R = Ok then
                  Info.Duration := Videolib.Timestamps.At_Tick (Value);
               end if;
            end;
         end if;
      end Open_Fragments;

      --  The sample entry of a DTS or TrueHD track often states a channel count that is not the stream's, and nothing
      --  audiolib could read instead: the first frame becomes the codec private data, when it is one, and tells the
      --  rate and channels.
      procedure Read_Sound_Headers (Result : out Status_Code) is
         Largest_Frame : constant := 65_536;
         Size   : Natural_64;
      begin
         Result := Ok;
         for I in 1 .. Natural (D.Tracks.Length) loop
            if Info.Tracks (I).Codec in DTS | TrueHD and then D.Tracks (I).Active
              and then D.Tracks (I).Next.Sample = 0
            then
               Sample_Size (Env, D.Tracks (I).all, 0, Size, Result);
               if Result = Ok and then Size > 0
                 and then Size <= Natural_64'Min (Largest_Frame, Natural_64 (Env.Bounds.Max_Metadata_Field))
                 and then Media_Holds (D, D.Tracks (I).Next.Offset, Size)
               then
                  declare
                     Frame          : Byte_Array (0 .. Byte_Offset (Size) - 1);
                     Rate, Channels : Natural;
                  begin
                     Read_Exact (Env, D.Tracks (I).Next.Offset, Frame, Result);
                     if Result = Ok then
                        Sound_Streams.Learn (Info.Tracks (I).Codec, Frame, Rate, Channels);
                        if Rate > 0 then
                           Set_Private (Info.Tracks (I), Frame, 0, Frame'Last);
                           Info.Tracks (I).Audio.Rate_Known := True;
                           Info.Tracks (I).Audio.Sample_Rate := Natural_64 (Rate);
                           Info.Tracks (I).Audio.Channels_Known := True;
                           Info.Tracks (I).Audio.Channels := Channels;
                        end if;
                     end if;
                  end;
               end if;
               if Result in Truncated | End_Of_Stream then
                  Result := Ok;  --  reading the packet will tell
               elsif Result /= Ok then
                  return;
               end if;
            end if;
         end loop;
      end Read_Sound_Headers;
   begin
      Info := (others => <>);
      Release_Tracks (D);
      D.Account := Env.Account;
      D.Quick_Time := False;
      Status := Ok;

      --  The top level: boxes up to the end of the file.
      loop
         exit when Size_Known and then Top_Position >= File_End;
         Read_Header (Env, Top_Position, File_End, Top, Status);
         if Status = End_Of_Stream then
            Status := Ok;
            exit;
         elsif Status /= Ok then
            return;
         end if;
         if Top.Kind = "ftyp" then
            if not Have_Ftyp and then Payload_Size (Top) >= 8 then
               declare
                  Data : Byte_Array (0 .. 3);
               begin
                  Read_Exact (Env, Top.Data, Data, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  Info.Brand := To_Unbounded_String (Printable (Four_CC (Data, 0)));
                  D.Quick_Time := Four_CC (Data, 0) = "qt  ";
               end;
            end if;
            Have_Ftyp := True;
         elsif Top.Kind = "moov" then
            if Have_Moov then
               Fail (Mp4_Bad_Box, "second movie box", Malformed, Top.Start);
               return;
            end if;
            Have_Moov := True;
            Moov := Top;
         elsif Top.Kind = "mdat" then
            if not Have_Moov then
               Media_First := True;
            end if;
            Note_Box (D, Env, Top, Status);
            if Status /= Ok then
               return;
            end if;
         elsif Top.Kind = "moof" then
            if not Have_Moov then
               Fail (Mp4_Bad_Fragment, "movie fragment before the movie box", Malformed, Top.Start);
               return;
            end if;
            Note_Box (D, Env, Top, Status);
            if Status /= Ok then
               return;
            end if;
         elsif Top.Kind = "sidx" then
            Indexes.Append (Extent'(First => Top.Start, Past => Top.Finish));
         end if;
         Work_Budget.Charge (Env.Work, 1, Status);
         if Status /= Ok then
            return;
         end if;
         if Top.To_End then
            D.Scan_Done := True;
            exit;
         end if;
         Top_Position := Top.Finish;
         D.Scan_Position := Top_Position;
         --  A forward-only source stops at the first media data or movie fragment after the movie box.
         exit when not Seekable and then Have_Moov and then (not D.Media.Is_Empty or else not D.Fragments.Is_Empty);
      end loop;
      if Seekable then
         D.Scan_Done := True;
      end if;

      if not Have_Moov then
         Fail (Mp4_Missing_Moov, "no movie box", (if Size_Known then Malformed else Truncated));
         return;
      elsif Media_First and then not Seekable then
         Fail (Mp4_Missing_Moov, "movie box after the media data needs a seekable source", Not_Seekable, Moov.Start);
         return;
      end if;
      if not Have_Ftyp then
         D.Quick_Time := True;
         Info.Brand := To_Unbounded_String ("qt  ");
      end if;

      Children (Env, Moov, Moov.Data, 2, In_Moov'Access, Status);
      if Status = Ok and then Packed.Kind = "cmov" then
         if Have_Mvhd or else Env.Unpacked.Is_Null then
            Fail (Mp4_Bad_Box, "a compressed movie header without its data or beside another", Malformed, Packed.Start);
         else
            Read_Header (Env, Unpacked_Base, Unpacked_Base + Env.Unpacked.Length, Moov, Status);
            if Status = Ok and then Moov.Kind /= "moov" then
               Fail (Mp4_Bad_Box, "a compressed movie header that holds no movie box", Malformed, Packed.Start);
            elsif Status = Ok then
               Children (Env, Moov, Moov.Data, 2, In_Moov'Access, Status);
            end if;
         end if;
      end if;
      if Status /= Ok then
         Release_Tracks (D);
         Info.Tracks.Clear;
         return;
      end if;
      if not Have_Mvhd then
         Fail (Mp4_Missing_Moov, "movie box without a movie header", Malformed, Moov.Start);
         Release_Tracks (D);
         Info.Tracks.Clear;
         return;
      end if;
      if not D.Fragments.Is_Empty and then not D.Fragmented then
         Fail (Mp4_Bad_Fragment, "movie fragments without a movie extends box (mvex)", Malformed,
               D.Fragments.First_Element.Start);
         Release_Tracks (D);
         Info.Tracks.Clear;
         return;
      end if;
      if D.Fragmented then
         Open_Fragments (Status);
         if Status /= Ok then
            Release_Tracks (D);
            Info.Tracks.Clear;
            return;
         end if;
      end if;
      if Seekable then
         Read_Sound_Headers (Status);
         if Status /= Ok then
            Release_Tracks (D);
            Info.Tracks.Clear;
            return;
         end if;
      end if;
      if Span_Known and then Movie_Span <= Time_Limit then
         declare
            Value : Tick;
            R     : Status_Code;
         begin
            Videolib.Timestamps.Rescale (Tick (Movie_Span), Videolib.Timestamps.Make (1, Positive_64 (Movie_Scale)),
                                         Videolib.Timestamps.Nanoseconds, Value, R);
            if R = Ok then
               Info.Duration := Videolib.Timestamps.At_Tick (Value);
            end if;
         end;
      end if;
      Info.Seekable := Seekable;
      Info.Size_Known := Size_Known;
      if Size_Known then
         Info.Size := File_End;
      end if;
      Status := Ok;
   end Open;

   ---------------------------------------------------------------------------------------------------------
   --  Packets

   --  Sound before the start of the edit is not heard. Before time 0 nothing is anyway.
   procedure Skip_Start
     (S : Track_State; Info : in out Videolib.Packets.Packet_Info; Status : out Status_Code) is
   begin
      Status := Ok;
      if S.Sound_Start > 0 and then Info.PTS.Value < S.Sound_Start then
         Videolib.Timestamps.Rescale
           (Tick'Max (Info.PTS.Value - S.Sound_Start, -Info.Duration.Value), S.Base, Videolib.Timestamps.Nanoseconds,
            Info.Discard_Padding, Status);
      end if;
   end Skip_Start;

   overriding procedure Next_Packet
     (D      : in out MP4_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      Chosen    : Natural := 0;
      From_Moov : Boolean := False;
      Best      : Byte_Count := 0;
      Size      : Natural_64;
      Sync      : Boolean;
      Storage   : Buffers.Shared_Buffer;
      Info      : Videolib.Packets.Packet_Info;
   begin
      Item := Videolib.Packets.Null_Packet;
      --  The sample with the lowest file offset among the tracks' next ones: from the sample tables, then from
      --  each track's loaded fragment.
      loop
         for I in 1 .. Natural (D.Tracks.Length) loop
            declare
               S : Track_State renames D.Tracks (I).all;
            begin
               if S.Active and then S.Next.Sample < S.Samples then
                  if Chosen = 0 or else S.Next.Offset < Best then
                     Chosen := I;
                     From_Moov := True;
                     Best := S.Next.Offset;
                  end if;
               elsif S.Usable and then S.Frag > 0 and then S.Loaded_Next <= Natural (S.Loaded.Length) then
                  if Chosen = 0 or else S.Loaded (S.Loaded_Next).Offset < Best then
                     Chosen := I;
                     From_Moov := False;
                     Best := S.Loaded (S.Loaded_Next).Offset;
                  end if;
               end if;
            end;
         end loop;
         exit when Chosen /= 0;
         if D.Bad_Fragment > 0 then
            Status := D.Bad_Status;
            return;
         elsif not D.Fragmented or else D.Seekable then
            Status := End_Of_Stream;
            return;
         end if;
         declare
            Found : Boolean;
         begin
            Load_Forward (D, Env, Found, Status);
            if Status /= Ok then
               if Status in Malformed | Truncated | Unsupported_Feature then
                  D.Bad_Fragment := Natural'Max (1, Natural (D.Fragments.Length));
                  D.Bad_Status := Status;
               end if;
               return;
            elsif not Found then
               Status := End_Of_Stream;
               return;
            end if;
         end;
      end loop;

      if not From_Moov then
         declare
            S : Track_State renames D.Tracks (Chosen).all;
            E : constant Fragment_Sample := S.Loaded (S.Loaded_Next);
         begin
            if not D.Seekable then
               Ensure_Media (D, Env, S.Frag, E.Offset, E.Size, S.Id, Status);
               if Status /= Ok then
                  if Status = Malformed then
                     D.Bad_Fragment := S.Frag;
                     D.Bad_Status := Status;
                  end if;
                  return;
               end if;
            end if;
            Read_Payload (Env, E.Offset, Byte_Count (E.Size), Storage, Status);
            if Status = End_Of_Stream then
               Status := Truncated;
            end if;
            if Status /= Ok then
               if Status = Truncated then
                  Add (Env.Diagnostics, Generic_Truncated, Detail => "sample data incomplete",
                       Offset => Long_Long_Integer (E.Offset), Track => S.Id);
               end if;
               return;
            end if;
            Info.Track := S.Id;
            Info.Time_Base := S.Base;
            Info.PTS := Videolib.Timestamps.At_Tick (E.Decode + E.CTS + S.Shift);
            Info.DTS := Videolib.Timestamps.At_Tick (E.Decode + S.Shift);
            Info.Duration := Videolib.Timestamps.At_Tick (Tick (E.Duration));
            Skip_Start (S, Info, Status);
            if Status /= Ok then
               return;
            end if;
            Info.Keyframe := E.Sync;
            Info.Random_Access := E.Sync;
            Info.Framing := S.Framing;
            Info.Offset_Known := True;
            Info.Source_Offset := E.Offset;
            Info.Index_Known := True;
            Info.Sample_Index := S.Loaded_First + Natural_64 (S.Loaded_Next - 1);
            S.Loaded_Next := S.Loaded_Next + 1;
            if S.Loaded_Next > Natural (S.Loaded.Length) and then D.Seekable then
               Advance_Track (D, Env, Chosen, Status);
               if Status /= Ok then
                  return;
               end if;
            end if;
            Work_Budget.Charge (Env.Work, 1, Status);
            if Status /= Ok then
               return;
            end if;
            Item := Packet_Bridge.Make (Info, Storage, 1, Byte_Offset (E.Size));
         end;
         return;
      end if;

      declare
         S : Track_State renames D.Tracks (Chosen).all;
         C : constant Cursor := S.Next;
      begin
         Sample_Size (Env, S, C.Sample, Size, Status);
         if Status = Ok then
            Is_Sync (Env, S, C, Sync, Status);
         end if;
         if Status /= Ok then
            return;
         end if;
         if not (for some E of D.Media =>
                   C.Offset >= E.First and then C.Offset <= E.Past and then Size <= Natural_64 (E.Past - C.Offset))
         then
            Add (Env.Diagnostics, Mp4_Sample_Outside_Mdat, Detail => "sample outside the media data",
                 Offset => Long_Long_Integer (C.Offset), Track => S.Id);
            Status := Malformed;
            return;
         end if;
         Read_Payload (Env, C.Offset, Byte_Count (Size), Storage, Status);
         if Status = End_Of_Stream then
            Status := Truncated;
         end if;
         if Status /= Ok then
            if Status = Truncated then
               Add (Env.Diagnostics, Generic_Truncated, Detail => "sample data incomplete",
                    Offset => Long_Long_Integer (C.Offset), Track => S.Id);
            end if;
            return;
         end if;
         Info.Track := S.Id;
         Info.Time_Base := S.Base;
         Info.PTS := Videolib.Timestamps.At_Tick (Presentation (S, C));
         Info.DTS := Videolib.Timestamps.At_Tick (C.Decode + S.Shift);
         Info.Duration := Videolib.Timestamps.At_Tick (Tick (C.Stts_Delta));
         Skip_Start (S, Info, Status);
         if Status /= Ok then
            return;
         end if;
         if S.Sound_End > 0 and then Info.PTS.Value + Tick (C.Stts_Delta) > S.Sound_End + S.Sound_Slack then
            --  What the edit list leaves out is not heard.
            Videolib.Timestamps.Rescale
              (Tick'Min (Info.PTS.Value + Tick (C.Stts_Delta) - S.Sound_End, Tick (C.Stts_Delta)), S.Base,
               Videolib.Timestamps.Nanoseconds, Info.Discard_Padding, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
         Info.Keyframe := Sync;
         Info.Random_Access := Sync;
         Info.Framing := S.Framing;
         Info.Offset_Known := True;
         Info.Source_Offset := C.Offset;
         Info.Index_Known := True;
         Info.Sample_Index := C.Sample;
         declare
            Moved : Cursor := S.Next;
         begin
            Step (Env, S, Moved, Size, Status);
            S.Next := Moved;
         end;
         if Status /= Ok then
            S.Active := False;
            return;
         end if;
         if D.Fragmented and then D.Seekable and then S.Next.Sample >= S.Samples and then S.Frag = 0 then
            Advance_Track (D, Env, Chosen, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
         Work_Budget.Charge (Env.Work, 1, Status);
         if Status /= Ok then
            return;
         end if;
         Item := Packet_Bridge.Make (Info, Storage, 1, Byte_Offset (Size));
      end;
   end Next_Packet;

   ---------------------------------------------------------------------------------------------------------
   --  Seeking

   --  The first sample of S whose decode time (with the edit shift) is at or after Target, or S.Samples.
   --  The packets before time 0 that a seek near the start of an MPEG audio track goes back over at most.
   Edge_Packets : constant := 16;

   procedure First_At
     (Env        : in out Environment;
      S          : in out Track_State;
      Target     : Tick;
      Found      : out Natural_64;
      Status     : out Status_Code;
      Containing : Boolean := False)
   is
      C : Cursor;
   begin
      Found := S.Samples;
      Start (Env, S, C, Status);
      if Status /= Ok then
         return;
      end if;
      while C.Sample < S.Samples loop
         declare
            Run_Start : constant Tick := C.Decode + S.Shift;
            Run_End   : constant Tick := Run_Start + Tick (C.Stts_Left * C.Stts_Delta);
         begin
            if Run_Start >= Target then
               Found := C.Sample;
               return;
            elsif C.Stts_Delta > 0 and then Run_End > Target then
               --  The sample that covers the target, or the first one that starts at or after it.
               declare
                  Round : constant Tick := (if Containing then 0 else Tick (C.Stts_Delta) - 1);
               begin
                  Found := C.Sample + Natural_64 ((Target - Run_Start + Round) / Tick (C.Stts_Delta));
               end;
               return;
            end if;
            Advance_Time (Env, S, C, C.Sample + C.Stts_Left, Status);
            if Status = Ok then
               Work_Budget.Charge (Env.Work, 1, Status);
            end if;
            if Status /= Ok then
               return;
            end if;
         end;
      end loop;
   end First_At;

   --  Whether decoding can start at the packet at Offset (Audio_Lead.Starts).
   procedure Look (Env : in out Environment; Offset : Byte_Count; Good : out Boolean; Status : out Status_Code) is
      Head : Byte_Array (0 .. 0);
   begin
      Good := False;
      Read_Exact (Env, Offset, Head, Status);
      if Status in Cancelled | Timed_Out then
         return;
      end if;
      --  A packet that cannot be read is no place to start at; reading it reports what is wrong.
      Good := Status = Ok and then Audio_Lead.Starts (Head (0));
      Work_Budget.Charge (Env.Work, 1, Status);
   end Look;

   --  Go from sample Found of the tables back to one that decoding can start at. There may be none within reach.
   procedure Back_To_Start
     (Env : in out Environment; O : in out Track_State; Found : in out Natural_64; Status : out Status_Code)
   is
      C    : Cursor;
      Good : Boolean;
   begin
      Status := Ok;
      for Steps in Natural_64 range 0 .. Natural_64'Min (Found, Audio_Lead.Max_History) loop
         Position (Env, O, C, Found - Steps, Status);
         if Status = Ok then
            Look (Env, C.Offset, Good, Status);
         end if;
         if Status /= Ok then
            return;
         elsif Good then
            Found := Found - Steps;
            return;
         end if;
      end loop;
   end Back_To_Start;

   --  The same for the next sample of the fragment loaded for track T, which was the one of summary Here, and into the
   --  fragments before it.
   procedure Back_In_Fragments
     (D      : in out MP4_Demuxer;
      Env    : in out Environment;
      T      : Positive;
      Here   : Positive;
      Status : out Status_Code)
   is
      O     : Track_State renames D.Tracks (T).all;
      Steps : Natural := 0;
      Good  : Boolean;
      At_Fragment : Positive := Here;
      Before      : Natural;
   begin
      Status := Ok;
      loop
         for K in reverse 1 .. Natural'Min (O.Loaded_Next, Natural (O.Loaded.Length)) loop
            Look (Env, O.Loaded (K).Offset, Good, Status);
            Steps := Steps + 1;
            if Status /= Ok then
               return;
            elsif Good then
               O.Loaded_Next := K;
               return;
            end if;
            exit when Steps > Audio_Lead.Max_History;
         end loop;
         Before := 0;
         for J in D.Summaries.First_Index .. At_Fragment - 1 loop
            if D.Summaries (J).Track = T then
               Before := J;
            end if;
         end loop;
         exit when Before = 0 or else Steps > Audio_Lead.Max_History;
         At_Fragment := Before;
         Load_Summary (D, Env, T, D.Summaries (Before), Status);
         if Status /= Ok then
            return;
         end if;
         O.Loaded_Next := Positive'Max (1, Natural (O.Loaded.Length));
      end loop;
   end Back_In_Fragments;

   overriding procedure Seek
     (D      : in out MP4_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code)
   is
      --  The chosen sync sample: in the sample tables (sample number) or in a fragment (summary, position).
      type Place is record
         Known   : Boolean := False;
         Time    : Tick := 0;
         In_Moov : Boolean := True;
         Sample  : Natural_64 := 0;
         Summary : Positive := 1;
         At_Pos  : Positive := 1;
      end record;

      Best, First : Place;
      Scan        : Cursor;
      Sample      : Natural_64;

      procedure Offer (P : Place) is
      begin
         if Choice = At_Or_Before then
            if P.Time <= Target and then (not Best.Known or else P.Time > Best.Time) then
               Best := P;
            end if;
         elsif P.Time >= Target and then (not Best.Known or else P.Time < Best.Time) then
            Best := P;
         end if;
      end Offer;
   begin
      Landed := Videolib.Timestamps.Unknown;
      if Track = No_Track or else Natural (Track) > Natural (D.Tracks.Length) then
         Status := Invalid_Argument;
         return;
      end if;
      declare
         T     : constant Positive := Positive (Track);
         S     : Track_State renames D.Tracks (T).all;
         Count : constant Natural_64 := (if S.Stss.Present then S.Stss.Count else S.Samples);
      begin
         if not S.Usable then
            Status := Invalid_Argument;
            return;
         end if;
         Status := Ok;
         --  Every sync sample of the sample tables, in decode order.
         if S.Samples > 0 and then Count > 0 then
            Start (Env, S, Scan, Status);
            if Status /= Ok then
               return;
            end if;
            for N in 1 .. Count loop
               if S.Stss.Present then
                  Sync_Number (Env, S, N - 1, Sample, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  Sample := Sample - 1;
               else
                  Sample := N - 1;
               end if;
               Advance_Time (Env, S, Scan, Sample, Status);
               if Status = Ok then
                  Work_Budget.Charge (Env.Work, 1, Status);
               end if;
               if Status /= Ok then
                  return;
               end if;
               declare
                  P : constant Place := (Known => True, Time => Presentation (S, Scan), In_Moov => True,
                                         Sample => Sample, others => <>);
               begin
                  if not First.Known then
                     First := P;
                  end if;
                  Offer (P);
               end;
            end loop;
         end if;
         --  The fragments: their summaries decide, and only a fragment whose sync samples straddle the target
         --  is parsed.
         for I in D.Summaries.First_Index .. D.Summaries.Last_Index loop
            declare
               M : constant Summary := D.Summaries (I);
            begin
               if M.Track = T and then M.Has_Sync then
                  if not First.Known then
                     First := (Known => True, Time => M.Min_Sync, In_Moov => False, Summary => I,
                               At_Pos => M.Min_Sync_At, others => <>);
                  end if;
                  if (Choice = At_Or_Before and then M.Max_Sync <= Target)
                    or else (Choice = At_Or_After and then M.Min_Sync >= Target)
                  then
                     Offer ((Known => True, In_Moov => False, Summary => I,
                             Time => (if Choice = At_Or_Before then M.Max_Sync else M.Min_Sync),
                             At_Pos => (if Choice = At_Or_Before then M.Max_Sync_At else M.Min_Sync_At),
                             others => <>));
                  elsif M.Min_Sync <= Target and then M.Max_Sync >= Target then
                     Load_Summary (D, Env, T, M, Status);
                     if Status /= Ok then
                        return;
                     end if;
                     for J in 1 .. Natural (S.Loaded.Length) loop
                        if S.Loaded (J).Sync then
                           Offer ((Known => True, In_Moov => False, Summary => I, At_Pos => J,
                                   Time => S.Loaded (J).Decode + S.Loaded (J).CTS + S.Shift, others => <>));
                        end if;
                     end loop;
                  end if;
               end if;
            end;
         end loop;
         if not Best.Known and then Choice = At_Or_Before and then First.Known then
            --  The target precedes every sync sample: start at the first one.
            Best := First;
         end if;
         if not Best.Known then
            Add (Env.Diagnostics, Seek_No_Sync_Point, Warning,
                 (if First.Known then "no sync sample at or after the target" else "track without sync samples"));
            Status := End_Of_Stream;
            return;
         end if;
         if Best.In_Moov then
            Position (Env, S, Scan, Best.Sample, Status);
            if Status /= Ok then
               return;
            end if;
            if Best = First then
               Best.Time := Presentation (S, Scan);
            end if;
            S.Next := Scan;
            S.Active := True;
            Unload (D, S);
            S.Frag := 0;
            S.Frag_Done := False;
         else
            S.Next.Sample := S.Samples;
            Load_Summary (D, Env, T, D.Summaries (Best.Summary), Status);
            if Status /= Ok then
               return;
            end if;
            S.Loaded_Next := Best.At_Pos;
         end if;
         Landed := Videolib.Timestamps.At_Tick (Best.Time);
      end;
      --  The other tracks continue from the sample that covers the landing time (an audio packet that is
      --  playing at it), or from the first one after it. AAC, AC-3 and MPEG
      --  audio start some packets earlier.
      for I in 1 .. Natural (D.Tracks.Length) loop
         if I /= Natural (Track) and then D.Tracks (I).Usable then
            declare
               O     : Track_State renames D.Tracks (I).all;
               Local : Tick;
               Found : Natural_64 := O.Samples;
            begin
               Videolib.Timestamps.Rescale (Best.Time, D.Tracks (Positive (Track)).Base, O.Base, Local, Status);
               if Status /= Ok then
                  Local := 0;
               end if;
               if O.Samples > 0 then
                  First_At
                    (Env, O, (if Audio_Lead.Needed (O.Lead) then Local else Local - O.Lead_In), Found, Status,
                     Containing => True);
                  if Status /= Ok then
                     return;
                  end if;
                  if Found < O.Samples then
                     declare
                        Lead     : Audio_Lead.Lead := O.Lead;
                        Size     : Natural_64;
                        After_0  : Natural_64;
                     begin
                        while Audio_Lead.Needed (Lead) and then Found > 0 loop
                           Found := Found - 1;
                           Sample_Size (Env, O, Found, Size, Status);
                           if Status = Ok then
                              Work_Budget.Charge (Env.Work, 1, Status);
                           end if;
                           if Status /= Ok then
                              return;
                           end if;
                           Audio_Lead.Take (Lead, Size);
                        end loop;
                        if Audio_Lead.Needed (O.Lead) and then Found in 1 .. Edge_Packets then
                           --  Audio_Decoder delivers what begins at or before time 0 as the start of the track, so
                           --  the few packets of an encoder's delay are given from the first one on.
                           First_At (Env, O, 1, After_0, Status);
                           if Status /= Ok then
                              return;
                           elsif Found < After_0 then
                              Found := 0;
                           end if;
                        end if;
                        if O.Seldom then
                           Back_To_Start (Env, O, Found, Status);
                           if Status /= Ok then
                              return;
                           end if;
                        end if;
                     end;
                  end if;
               end if;
               Local := Local - O.Lead_In;
               if Found < O.Samples then
                  declare
                     C : Cursor;
                  begin
                     Position (Env, O, C, Found, Status);
                     O.Next := C;
                  end;
                  if Status /= Ok then
                     return;
                  end if;
                  O.Active := True;
                  Unload (D, O);
                  O.Frag := 0;
                  O.Frag_Done := False;
               else
                  O.Next.Sample := O.Samples;
                  Unload (D, O);
                  O.Frag_Done := True;
                  for J in D.Summaries.First_Index .. D.Summaries.Last_Index loop
                     if D.Summaries (J).Track = I and then D.Summaries (J).Last_Decode + O.Shift >= Local then
                        Load_Summary (D, Env, I, D.Summaries (J), Status);
                        if Status /= Ok then
                           return;
                        end if;
                        for K in 1 .. Natural (O.Loaded.Length) loop
                           if O.Loaded (K).Decode + O.Shift >= Local then
                              --  The sample before it covers the landing time when it starts earlier.
                              O.Loaded_Next :=
                                (if K > 1 and then O.Loaded (K).Decode + O.Shift > Local then K - 1 else K);
                              exit;
                           end if;
                        end loop;
                        if O.Seldom then
                           Back_In_Fragments (D, Env, I, J, Status);
                           if Status /= Ok then
                              return;
                           end if;
                        end if;
                        exit;
                     end if;
                  end loop;
                  if O.Frag_Done then
                     O.Frag := Natural'Last;
                  end if;
               end if;
            end;
         end if;
      end loop;
      Status := Ok;
   end Seek;

   overriding procedure Close (D : in out MP4_Demuxer) is
   begin
      Release_Tracks (D);
   end Close;

end Videolib.Internal.Containers.MP4;
