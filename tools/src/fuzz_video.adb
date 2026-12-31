with Ada.Command_Line;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Real_Time;
with Ada.Streams;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Interfaces;
with Audiolib.Buffers;
with Imagelib;
with Videolib;
with Videolib.Audio;
with Videolib.Layers;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Readers;
with Videolib.Sources;
with Videolib.Subtitles;
with Videolib.Subtitles.Drawing;
with Videolib.Subtitles.Pictures;
with Videolib.Subtitles.Scripts;
with Videolib.Tracks;
with Videolib_Fixtures.Audio_Interop;
with Videolib_Fixtures.Catalogue;
with Videolib_Fixtures.Coded;
with Videolib_Fixtures.External;
with Videolib_Fixtures.FFV1;
with Videolib_Fixtures.Fonts;
with Videolib_Fixtures.Flash;
with Videolib_Fixtures.Interop;
with Videolib_Fixtures.Layers;
with Videolib_Fixtures.MP4.Fragments;
with Videolib_Fixtures.Ogg;
with Videolib_Fixtures.Subtitles;
with Videolib_Tool_Support;

--  Deterministic mutation fuzzing of every catalogue fixture, every committed FFV1 oracle file
--  (tests/fixtures/ffv1/), every interoperability sample (tests/fixtures/interop/), every file of
--  the later formats (tests/fixtures/coded/) and a fragmented MP4 file
--  (Videolib_Fixtures.MP4.Fragments.Example) through the reader and decoder under
--  Videolib.Limits.Fuzz_Limits. A run fails when any input raises an exception or takes longer than the
--  per-input time bound and three times as long as the undamaged file on the same machine; the failing input is
--  written to tests/fixtures/generated/ for reproduction.
--
--     alr --chdir=tools exec -- ./bin/fuzz_video [--iterations N] [--seed S] [--workers W]
--        [--vp9 DIRECTORY] [--windows DIRECTORY] [--production DIRECTORY] [--layers DIRECTORY]
--
--  With --workers, every decode runs with W decoding tasks (Videolib.Decoders.Configure), so the parallel paths
--  of VP8, VP9 and FFV1 see the mutated inputs; Fuzz_Limits allow up to three.
--
--  With --vp9, the seeds are instead the VP9 conformance streams of Videolib_Fixtures.External.VP9_Fuzz_Seeds
--  in DIRECTORY (the corpus fetch_vectors fills); a missing seed fails the run. --windows does
--  the same with the Windows Media files of Videolib_Fixtures.External.Windows_Fuzz_Seeds;
--  --production does it with the ProRes and MXF files of Studio_Fuzz_Seeds, and --layers with the H.264 streams of
--  several views of Videolib_Fixtures.Layers, all of which are decoded.
--
--  Mutations: bit flips, byte overwrites with boundary values, truncation, insertion, deletion, chunk
--  duplication and size-field corruption (32-bit words set to 0, 1, 2**31 and 2**32 - 1). Every input is also
--  parsed as SRT and WebVTT and its text subtitle tracks are loaded as cues; two text seeds (an SRT and a
--  WebVTT file with markup, overlaps and every block kind) are mutated the same way. Every input is also read
--  packet by packet from a forward-only source (movie fragments and forward-only container paths), and its
--  first two audio tracks are decoded through Videolib.Audio (audiolib); the audio interoperability samples
--  (tests/fixtures/interop/audio/) are seeds too.
procedure Fuzz_Video is
   use Interfaces;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Real_Time.Time_Span;
   use type Ada.Real_Time.Time;
   subtype Byte_Array is Videolib_Fixtures.Byte_Array;
   subtype Byte is Videolib_Fixtures.Byte;

   Iterations : Natural := 200;
   Seed       : Unsigned_64 := 16#5EED#;
   Workers    : Positive := 1;
   Bound      : constant Ada.Real_Time.Time_Span := Ada.Real_Time.Seconds (5);

   --  How often a slow input is timed.
   Attempts : constant := 3;
   Failures   : Natural := 0;
   Runs       : Natural := 0;

   function Next return Unsigned_64 is
   begin
      --  SplitMix64.
      Seed := Seed + 16#9E37_79B9_7F4A_7C15#;
      declare
         Z : Unsigned_64 := Seed;
      begin
         Z := (Z xor Shift_Right (Z, 30)) * 16#BF58_476D_1CE4_E5B9#;
         Z := (Z xor Shift_Right (Z, 27)) * 16#94D0_49BB_1331_11EB#;
         return Z xor Shift_Right (Z, 31);
      end;
   end Next;

   function Below (Limit : Positive) return Natural is (Natural (Next mod Unsigned_64 (Limit)));

   function Mutate (Data : Byte_Array) return Byte_Array is
      Length : constant Natural := Data'Length;
      At_Pos : constant Ada.Streams.Stream_Element_Offset :=
        Data'First + Ada.Streams.Stream_Element_Offset (if Length = 0 then 0 else Below (Length));
   begin
      if Length = 0 then
         --  An earlier truncation left nothing: grow one byte.
         return [1 => Byte (Below (256))];
      end if;
      case Below (7) is
         when 0 =>
            declare
               Result : Byte_Array := Data;
            begin
               for Flip in 1 .. 1 + Below (8) loop
                  declare
                     I : constant Ada.Streams.Stream_Element_Offset :=
                       Data'First + Ada.Streams.Stream_Element_Offset (Below (Length));
                  begin
                     Result (I) := Result (I) xor Byte (2 ** Below (8));
                  end;
               end loop;
               return Result;
            end;
         when 1 =>
            declare
               Result : Byte_Array := Data;
               Values : constant array (0 .. 5) of Byte := [0, 1, 16#7F#, 16#80#, 16#FE#, 16#FF#];
            begin
               Result (At_Pos) := Values (Below (6));
               return Result;
            end;
         when 2 =>
            return Data (Data'First .. At_Pos - 1);
         when 3 =>
            return Data (Data'First .. At_Pos) & Byte (Below (256)) & Data (At_Pos + 1 .. Data'Last);
         when 4 =>
            return Data (Data'First .. At_Pos - 1) & Data (At_Pos + 1 .. Data'Last);
         when 5 =>
            declare
               Span : constant Ada.Streams.Stream_Element_Offset :=
                 Ada.Streams.Stream_Element_Offset'Min (Data'Last - At_Pos + 1,
                                                        Ada.Streams.Stream_Element_Offset (1 + Below (64)));
            begin
               return Data (Data'First .. At_Pos + Span - 1) & Data (At_Pos .. Data'Last);
            end;
         when others =>
            declare
               Result : Byte_Array := Data;
               Words  : constant array (0 .. 3) of Unsigned_32 := [0, 1, 2 ** 31, Unsigned_32'Last];
               W      : constant Unsigned_32 := Words (Below (4));
            begin
               if At_Pos + 3 <= Data'Last then
                  for K in 0 .. 3 loop
                     Result (At_Pos + Ada.Streams.Stream_Element_Offset (K)) :=
                       Byte (Shift_Right (W, 8 * (3 - K)) and 16#FF#);
                  end loop;
               end if;
               return Result;
            end;
      end case;
   end Mutate;

   procedure Save (Name : String; Data : Byte_Array) is
      Dir : constant String := Videolib_Tool_Support.Root & "/tests/fixtures/generated";
   begin
      Ada.Directories.Create_Path (Dir);
      Videolib_Tool_Support.Write_Bytes (Dir & "/" & Name, Data);
      Ada.Text_IO.Put_Line ("  input saved as tests/fixtures/generated/" & Name);
   end Save;

   --  Parse an input as both subtitle formats under every policy, query it, and load the text subtitle tracks
   --  of a media input.
   procedure Exercise_Subtitles (Input : Byte_Array) is
      use Videolib.Subtitles;
      use type Videolib.Tracks.Track_Kind;
      use type Videolib.Tick;
      use type Videolib.Status_Code;
      Cues   : Cue_Track;
      Status : Videolib.Status_Code;
      Change : Videolib.Tick;
      Found  : Boolean;
      Reader : Videolib.Readers.Reader;
   begin
      for Format in Text_Format loop
         for Markup in Markup_Policy loop
            for Errors in Error_Policy loop
               Parse (Input, Format, Cues, Status, (Markup, Errors), Videolib.Limits.Fuzz_Limits);
               for Time in 0 .. 3 loop
                  declare
                     At_Time : constant Videolib.Tick := Videolib.Tick (Time) * 700_000_000;
                     Active_Count : constant Natural := Natural (Active (Cues, At_Time).Length);
                     pragma Unreferenced (Active_Count);
                  begin
                     Next_Change (Cues, At_Time, Change, Found);
                  end;
               end loop;
            end loop;
         end loop;
      end loop;
      Videolib.Readers.Open_Memory (Reader, Input, Videolib.Readers.Default_Options, Videolib.Limits.Fuzz_Limits,
                                    Status);
      if Status = Videolib.Ok then
         for T of Videolib.Readers.Inspect (Reader).Tracks loop
            if T.Kind = Videolib.Tracks.Subtitle_Track then
               Load_Memory (Input, T.Id, Cues, Status, (Strip_Markup, Skip_Cue), Videolib.Limits.Fuzz_Limits);
            end if;
         end loop;
      end if;
      Videolib.Readers.Close (Reader);
   end Exercise_Subtitles;

   --  The styled and picture subtitles of an input, as a file and as tracks, read and drawn.
   procedure Exercise_Drawing (Input : Byte_Array) is
      use type Videolib.Status_Code;
      use type Videolib.Tick;
      use type Videolib.Tracks.Track_Kind;
      package Scripts renames Videolib.Subtitles.Scripts;
      package Pictures renames Videolib.Subtitles.Pictures;
      Bounds  : constant Videolib.Limits.Limit_Set := Videolib.Limits.Fuzz_Limits;
      Painter : Videolib.Subtitles.Drawing.Painter;
      Script  : Scripts.Script;
      Shown   : Pictures.Picture_Track;
      Reader  : Videolib.Readers.Reader;
      Status  : Videolib.Status_Code;

      procedure Draw is
         Image : Imagelib.Image := Imagelib.Blank (160, 90);
         Drawn : Boolean;
      begin
         for Time in 1 .. 5 loop
            Painter.Draw (Videolib.Tick (Time) * 1_000_000_000 + 500_000_000, Image, Drawn, Status);
         end loop;
      end Draw;
   begin
      Painter.Add_Font (Videolib_Fixtures.Fonts.Font, Status);
      for Format in Scripts.Styled_Format loop
         Scripts.Parse (Input, Format, Script, Status, Bounds => Bounds);
         if Status = Videolib.Ok and then Scripts.Length (Script) > 0 then
            Painter.Use_Script (Script);
            Draw;
         end if;
      end loop;
      Pictures.Parse_SUP (Input, Shown, Status, Bounds => Bounds);
      if Status = Videolib.Ok and then Pictures.Length (Shown) > 0 then
         Painter.Use_Pictures (Shown);
         Draw;
      end if;
      Videolib.Readers.Open_Memory
        (Reader, Input, (Videolib.Readers.Default_Options with delta Require_Video => False), Bounds, Status);
      if Status = Videolib.Ok then
         for T of Videolib.Readers.Inspect (Reader).Tracks loop
            if T.Kind = Videolib.Tracks.Subtitle_Track then
               declare
                  Again : Videolib.Readers.Reader;
               begin
                  Videolib.Readers.Open_Memory
                    (Again, Input, (Videolib.Readers.Default_Options with delta Require_Video => False), Bounds,
                     Status);
                  if Status = Videolib.Ok then
                     Painter.Load_Track (Again, T.Id, Status, Bounds => Bounds);
                     if Status = Videolib.Ok then
                        Draw;
                     end if;
                  end if;
                  Videolib.Readers.Close (Again);
               end;
            end if;
         end loop;
      end if;
      Videolib.Readers.Close (Reader);
   end Exercise_Drawing;

   function Text_Seed (Text : String) return Byte_Array is
      Result : Byte_Array (1 .. Text'Length);
   begin
      for I in Text'Range loop
         Result (Ada.Streams.Stream_Element_Offset (I - Text'First + 1)) := Character'Pos (Text (I));
      end loop;
      return Result;
   end Text_Seed;

   LF : constant Character := ASCII.LF;

   SRT_Seed : constant String :=
     "1" & ASCII.CR & LF & "00:00:01,000 --> 00:00:02,500 X1:1" & ASCII.CR & LF & "<i>One</i> & two" & ASCII.CR & LF
     & ASCII.CR & LF & "2" & LF & "00:00:01.500 --> 00:00:04,000" & LF & "Over" & LF & "lap" & LF & LF
     & "00:00:05,000 --> 00:00:05,001" & LF & "<font color=""red"">x</font>" & LF;

   VTT_Seed : constant String :=
     "WEBVTT header" & LF & LF & "STYLE" & LF & "::cue { color: red }" & LF & LF & "REGION" & LF & "id:r" & LF & LF
     & "NOTE n" & LF & LF & "id1" & LF & "00:01.000 --> 00:02.000 align:start" & LF
     & "<v A>Hi</v> &amp; &#x263A; <00:01.500>later" & LF & "00:03.000 --> 00:04.000" & LF & "next" & LF & LF
     & "100:00:00.000 --> 100:00:01.000" & LF & "<c.x><b>y</b></c>" & LF;

   VP9_Directory     : Ada.Strings.Unbounded.Unbounded_String;
   Studio_Directory  : Ada.Strings.Unbounded.Unbounded_String;
   Windows_Directory : Ada.Strings.Unbounded.Unbounded_String;
   Layers_Directory  : Ada.Strings.Unbounded.Unbounded_String;

   --  What is decoded of streams with several views.
   Layers : Videolib.Layers.Layer_Choice;

   --  A forward-only adapter over an input, delivering at most 509 bytes a call.
   type Forward_Adapter (Length : Ada.Streams.Stream_Element_Offset) is limited
     new Videolib.Sources.Source_Adapter with record
      Data : Byte_Array (1 .. Length);
   end record;

   overriding procedure Read
     (Adapter : in out Forward_Adapter;
      Offset  : Videolib.Byte_Count;
      Buffer  : out Videolib.Byte_Array;
      Last    : out Videolib.Byte_Offset;
      Status  : out Videolib.Status_Code)
   is
      First : constant Ada.Streams.Stream_Element_Offset := Ada.Streams.Stream_Element_Offset (Offset) + 1;
   begin
      Status := Videolib.Ok;
      Last := Buffer'First - 1;
      if First > Adapter.Length then
         return;
      end if;
      declare
         Count : constant Ada.Streams.Stream_Element_Offset :=
           Ada.Streams.Stream_Element_Offset'Min
             (Ada.Streams.Stream_Element_Offset'Min (Buffer'Length, 509), Adapter.Length - First + 1);
      begin
         Buffer (Buffer'First .. Buffer'First + Count - 1) := Adapter.Data (First .. First + Count - 1);
         Last := Buffer'First + Count - 1;
      end;
   end Read;

   --  Read every packet of every track from a forward-only source.
   procedure Exercise_Forward (Input : Byte_Array) is
      use type Videolib.Status_Code;
      Adapter : aliased Forward_Adapter (Input'Length);
      Src     : aliased Videolib.Sources.Source;
      Reader  : Videolib.Readers.Reader;
      Tracks  : Videolib.Tracks.Track_Id_Vectors.Vector;
      Packet  : Videolib.Packets.Packet;
      Status  : Videolib.Status_Code;
   begin
      Adapter.Data := Input;
      Videolib.Sources.Open_Adapter (Src, Adapter'Access, (others => <>), Videolib.Limits.Fuzz_Limits, Status);
      if Status /= Videolib.Ok then
         return;
      end if;
      Videolib.Readers.Open (Reader, Src, Videolib.Readers.Default_Options, Videolib.Limits.Fuzz_Limits, Status);
      if Status = Videolib.Ok then
         for T of Videolib.Readers.Inspect (Reader).Tracks loop
            Tracks.Append (T.Id);
         end loop;
         Videolib.Readers.Select_Tracks (Reader, Tracks, Status);
         while Status = Videolib.Ok loop
            Videolib.Readers.Next_Packet (Reader, Packet, Status);
         end loop;
      end if;
      Videolib.Readers.Close (Reader);
      Videolib.Sources.Close (Src, Status);
   end Exercise_Forward;

   --  Decode the first two audio tracks through Videolib.Audio: configuration bytes, packets, codec delay and
   --  discard padding as the mutated container gives them.
   procedure Exercise_Audio (Input : Byte_Array) is
      use type Videolib.Status_Code;
      use type Videolib.Tracks.Track_Kind;
      Done : Natural := 0;
   begin
      declare
         Probe  : Videolib.Readers.Reader;
         Status : Videolib.Status_Code;
         Info   : Videolib.Metadata.Media_Info;
      begin
         Videolib.Readers.Open_Memory
           (Probe, Input, (Videolib.Readers.Default_Options with delta Include_Audio => True),
            Videolib.Limits.Fuzz_Limits, Status);
         if Status /= Videolib.Ok then
            return;
         end if;
         Info := Videolib.Readers.Inspect (Probe);
         Videolib.Readers.Close (Probe);
         for T of Info.Tracks loop
            exit when Done = 2;
            if T.Kind = Videolib.Tracks.Audio_Track then
               Done := Done + 1;
               declare
                  Reader  : Videolib.Readers.Reader;
                  Decoder : Videolib.Audio.Audio_Decoder;
                  Ids     : Videolib.Tracks.Track_Id_Vectors.Vector;
                  Packet  : Videolib.Packets.Packet;
                  Buffer  : Audiolib.Buffers.Buffer;
                  Start   : Videolib.Tick;
                  Decoded : Videolib.Status_Code;
               begin
                  Videolib.Readers.Open_Memory
                    (Reader, Input, (Videolib.Readers.Default_Options with delta Include_Audio => True),
                     Videolib.Limits.Fuzz_Limits, Status);
                  if Status = Videolib.Ok then
                     Ids.Append (T.Id);
                     Videolib.Readers.Select_Tracks (Reader, Ids, Status);
                  end if;
                  if Status = Videolib.Ok then
                     Decoder.Configure (T, Status);
                  end if;
                  while Status = Videolib.Ok loop
                     Videolib.Readers.Next_Packet (Reader, Packet, Status);
                     exit when Status /= Videolib.Ok;
                     Decoder.Decode (Packet, Buffer, Start, Decoded);
                     --  A damaged packet is skipped; the next one decodes on.
                     if Decoded not in Videolib.Ok | Videolib.Damage_Status then
                        exit;
                     end if;
                  end loop;
                  if Decoder.Is_Configured then
                     Decoder.Drain (Buffer, Start, Decoded);
                  end if;
                  Videolib.Readers.Close (Reader);
               end;
            end if;
         end loop;
      end;
   end Exercise_Audio;

   --  Mutate one seed Iterations times; every input must end without an exception within the time bound.
   procedure Fuzz_Seed (Label : String; Original : Byte_Array) is
      Allowed : Ada.Real_Time.Time_Span := Bound;
      Timed   : Boolean := False;

      --  Let inputs of this seed take three times as long as the undamaged file, when that is more: long files take
      --  their time on slow machines.
      procedure Time_Original is
         Start  : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
         Frames : Natural;
         Status : Videolib.Status_Code;
      begin
         Timed := True;
         Videolib_Tool_Support.Decode_All
           (Original, Videolib.Limits.Fuzz_Limits, Frames, Status, Exercise => True, Workers => Workers,
            Layers => Layers);
         Exercise_Subtitles (Original);
         Exercise_Drawing (Original);
         Exercise_Forward (Original);
         Exercise_Audio (Original);
         if 3 * (Ada.Real_Time.Clock - Start) > Allowed then
            Allowed := 3 * (Ada.Real_Time.Clock - Start);
         end if;
      end Time_Original;
   begin
      --  Written at once: the last name is the input that ended the program.
      Ada.Text_IO.Put_Line ("fuzz_video: " & Label);
      Ada.Text_IO.Flush;
      for Iteration in 1 .. Iterations loop
         declare
            Case_Seed : constant Unsigned_64 := Seed;
            Changed   : constant Byte_Array := Mutate (Mutate (Original));
            --  Pages of Ogg with a wrong checksum are left out whole: half of the time they get right ones.
            Input     : constant Byte_Array :=
              (if Iteration mod 2 = 0 then Videolib_Fixtures.Ogg.Resealed (Changed) else Changed);
            Frames    : Natural;
            Status    : Videolib.Status_Code;
            Start     : Ada.Real_Time.Time;
            Took      : Ada.Real_Time.Time_Span := Ada.Real_Time.Time_Span_Zero;
            Name      : constant String := "fuzz_" & Label & "_" & Videolib_Tool_Support.Hex (Case_Seed) & ".bin";

            --  When each of the first three passes ended, to say which one a slow input spent its time in.
            Ends : array (1 .. 3) of Ada.Real_Time.Time := [others => Ada.Real_Time.Clock];

            --  The milliseconds between two times.
            function Span (From, To : Ada.Real_Time.Time) return String is
              (Natural'Image (Natural (1_000 * Ada.Real_Time.To_Duration (To - From))));
         begin
            Runs := Runs + 1;
            begin
               --  A busy machine can hold any input up: only one that is slow each time counts.
               for Attempt in 1 .. Attempts loop
                  Start := Ada.Real_Time.Clock;
                  Videolib_Tool_Support.Decode_All
                    (Input, Videolib.Limits.Fuzz_Limits, Frames, Status, Exercise => True, Workers => Workers,
                     Layers => Layers);
                  Ends (1) := Ada.Real_Time.Clock;
                  Exercise_Subtitles (Input);
                  Exercise_Drawing (Input);
                  Ends (2) := Ada.Real_Time.Clock;
                  Exercise_Forward (Input);
                  Ends (3) := Ada.Real_Time.Clock;
                  Exercise_Audio (Input);
                  Took := Ada.Real_Time.Clock - Start;
                  if Took > Bound and then not Timed then
                     Time_Original;
                  end if;
                  exit when Took <= Allowed;
               end loop;
               if Took > Allowed then
                  Ada.Text_IO.Put_Line
                    ("SLOW " & Name & ": ms of video" & Span (Start, Ends (1)) & ", subtitles"
                     & Span (Ends (1), Ends (2)) & ", forward" & Span (Ends (2), Ends (3)) & ", audio"
                     & Span (Ends (3), Start + Took));
                  Ada.Text_IO.Flush;
                  Save (Name, Input);
                  Failures := Failures + 1;
               end if;
            exception
               when E : others =>
                  Ada.Text_IO.Put_Line ("RAISED " & Name & ": " & Ada.Exceptions.Exception_Information (E));
                  Save (Name, Input);
                  Failures := Failures + 1;
            end;
         end;
      end loop;
   end Fuzz_Seed;

   function Load (Path : String) return Byte_Array is
      File : Ada.Streams.Stream_IO.File_Type;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path);
      declare
         Result : Byte_Array (1 .. Ada.Streams.Stream_Element_Offset (Ada.Streams.Stream_IO.Size (File)));
         Last   : Ada.Streams.Stream_Element_Offset;
      begin
         Ada.Streams.Stream_IO.Read (File, Result, Last);
         Ada.Streams.Stream_IO.Close (File);
         return Result (1 .. Last);
      end;
   end Load;

   --  Mutate a file of a fetched corpus; a missing one is a failure.
   procedure Fuzz_File (Path : String) is
   begin
      if Ada.Directories.Exists (Path) then
         Fuzz_Seed (Ada.Directories.Base_Name (Path), Load (Path));
      else
         Ada.Text_IO.Put_Line ("MISSING " & Path);
         Failures := Failures + 1;
      end if;
   end Fuzz_File;

   procedure Report (What : String) is
   begin
      Ada.Text_IO.Put_Line ("fuzz_video:" & Runs'Image & " " & What & "," & Failures'Image & " failures");
      if Failures > 0 then
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end if;
   end Report;

   Index : Positive := 1;
   procedure Run_All is
   begin
      while Index <= Ada.Command_Line.Argument_Count loop
         if Ada.Command_Line.Argument (Index) = "--iterations" and then Index < Ada.Command_Line.Argument_Count then
            Iterations := Natural'Value (Ada.Command_Line.Argument (Index + 1));
            Index := Index + 2;
         elsif Ada.Command_Line.Argument (Index) = "--seed" and then Index < Ada.Command_Line.Argument_Count then
            Seed := Unsigned_64'Value (Ada.Command_Line.Argument (Index + 1));
            Index := Index + 2;
         elsif Ada.Command_Line.Argument (Index) = "--workers" and then Index < Ada.Command_Line.Argument_Count then
            Workers := Positive'Value (Ada.Command_Line.Argument (Index + 1));
            Index := Index + 2;
         elsif Ada.Command_Line.Argument (Index) = "--vp9" and then Index < Ada.Command_Line.Argument_Count then
            VP9_Directory := Ada.Strings.Unbounded.To_Unbounded_String (Ada.Command_Line.Argument (Index + 1));
            Index := Index + 2;
         elsif Ada.Command_Line.Argument (Index) = "--windows" and then Index < Ada.Command_Line.Argument_Count then
            Windows_Directory := Ada.Strings.Unbounded.To_Unbounded_String (Ada.Command_Line.Argument (Index + 1));
            Index := Index + 2;
         elsif Ada.Command_Line.Argument (Index) = "--production"
           and then Index < Ada.Command_Line.Argument_Count
         then
            Studio_Directory := Ada.Strings.Unbounded.To_Unbounded_String (Ada.Command_Line.Argument (Index + 1));
            Index := Index + 2;
         elsif Ada.Command_Line.Argument (Index) = "--layers" and then Index < Ada.Command_Line.Argument_Count then
            Layers_Directory := Ada.Strings.Unbounded.To_Unbounded_String (Ada.Command_Line.Argument (Index + 1));
            Layers.Views := Videolib.Layers.All_Views;
            Index := Index + 2;
         else
            Ada.Text_IO.Put_Line ("usage: fuzz_video [--iterations N] [--seed S] [--workers W] "
                                  & "[--vp9 DIRECTORY] [--windows DIRECTORY] [--production DIRECTORY] "
                                  & "[--layers DIRECTORY]");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;
      end loop;

      if Ada.Strings.Unbounded.Length (VP9_Directory) > 0 then
         for Seed_Name of Videolib_Fixtures.External.VP9_Fuzz_Seeds loop
            Fuzz_File (Ada.Strings.Unbounded.To_String (VP9_Directory) & "/" & Seed_Name.all);
         end loop;
         Report ("VP9 inputs");
         return;
      elsif Ada.Strings.Unbounded.Length (Windows_Directory) > 0 then
         for Seed_Name of Videolib_Fixtures.External.Windows_Fuzz_Seeds loop
            Fuzz_File (Ada.Strings.Unbounded.To_String (Windows_Directory) & "/" & Seed_Name.all);
         end loop;
         Report ("Windows Media inputs");
         return;
      elsif Ada.Strings.Unbounded.Length (Studio_Directory) > 0 then
         for Seed_Name of Videolib_Fixtures.External.Studio_Fuzz_Seeds loop
            Fuzz_File (Ada.Strings.Unbounded.To_String (Studio_Directory) & "/" & Seed_Name.all);
         end loop;
         Report ("production format inputs");
         return;
      elsif Ada.Strings.Unbounded.Length (Layers_Directory) > 0 then
         for Seed_Name of Videolib_Fixtures.Layers.Fuzz_Seeds loop
            Fuzz_File (Ada.Strings.Unbounded.To_String (Layers_Directory) & "/" & Seed_Name.all);
         end loop;
         for Seed_Name of Videolib_Fixtures.Layers.Scaled_Fuzz_Seeds loop
            Fuzz_File (Ada.Strings.Unbounded.To_String (Layers_Directory) & "/" & Seed_Name.all);
         end loop;
         Report ("inputs of several views");
         return;
      end if;
      for Fixture in 1 .. Videolib_Fixtures.Catalogue.Count loop
         Fuzz_Seed (Videolib_Fixtures.Catalogue.Name (Fixture), Videolib_Fixtures.Catalogue.Build (Fixture));
      end loop;
      --  Movie fragments: trex, tfhd, tfdt and trun fields, base offsets and the segment index.
      Fuzz_Seed ("fragmented_mp4", Videolib_Fixtures.MP4.Fragments.Example.File.To_Array);
      --  Flash Screen Video 2 with its palette and the pictures it goes on from; VP6 with every mode and table.
      Fuzz_Seed ("screen_video_2", Videolib_Fixtures.Flash.Screen_File);
      for Number in 101 .. 121 loop
         Fuzz_Seed ("vp6" & Integer'Image (-Number), Videolib_Fixtures.Flash.VP6_File (Number));
      end loop;
      --  The FFmpeg-written interoperability samples.
      for Item of Videolib_Fixtures.Interop.Cases loop
         declare
            Path : constant String :=
              Videolib_Tool_Support.Root & "/" & Videolib_Fixtures.Interop.Directory & "/" & Item.Name.all;
         begin
            if Ada.Directories.Exists (Path) then
               Fuzz_Seed (Ada.Directories.Base_Name (Item.Name.all), Load (Path));
            else
               Ada.Text_IO.Put_Line ("MISSING " & Path);
               Failures := Failures + 1;
            end if;
         end;
      end loop;
      --  The audio interoperability samples: Opus, Vorbis, FLAC and PCM tracks and their configuration bytes.
      for Item of Videolib_Fixtures.Audio_Interop.Cases loop
         declare
            Path : constant String :=
              Videolib_Tool_Support.Root & "/" & Videolib_Fixtures.Audio_Interop.Directory & "/" & Item.Name.all;
         begin
            if Ada.Directories.Exists (Path) then
               Fuzz_Seed (Ada.Directories.Base_Name (Item.Name.all), Load (Path));
            else
               Ada.Text_IO.Put_Line ("MISSING " & Path);
               Failures := Failures + 1;
            end if;
         end;
      end loop;
      --  The files of the formats added after the first release.
      for Item of Videolib_Fixtures.Coded.Cases loop
         declare
            Path : constant String :=
              Videolib_Tool_Support.Root & "/" & Videolib_Fixtures.Coded.Directory & "/" & Item.Name.all;
         begin
            if Ada.Directories.Exists (Path) then
               Fuzz_Seed (Ada.Directories.Base_Name (Item.Name.all), Load (Path));
            else
               Ada.Text_IO.Put_Line ("MISSING " & Path);
               Failures := Failures + 1;
            end if;
         end;
      end loop;
      --  Subtitle tracks, and scripts, captions and pictures as files of their own.
      for Item of Videolib_Fixtures.Subtitles.Cases loop
         declare
            Path : constant String :=
              Videolib_Tool_Support.Root & "/" & Videolib_Fixtures.Subtitles.Directory & "/" & Item.Name.all;
         begin
            if Ada.Directories.Extension (Path) = "png" then
               null;
            elsif Ada.Directories.Exists (Path) then
               Fuzz_Seed (Ada.Directories.Base_Name (Item.Name.all), Load (Path));
            else
               Ada.Text_IO.Put_Line ("MISSING " & Path);
               Failures := Failures + 1;
            end if;
         end;
      end loop;
      --  The FFV1 slices, symbols, contexts and configuration records of the offline oracle's files.
      for Item of Videolib_Fixtures.FFV1.Cases loop
         declare
            Path : constant String :=
              Videolib_Tool_Support.Root & "/" & Videolib_Fixtures.FFV1.Directory & "/" & Item.Name.all;
         begin
            if Ada.Directories.Exists (Path) then
               Fuzz_Seed (Ada.Directories.Base_Name (Item.Name.all), Load (Path));
            else
               Ada.Text_IO.Put_Line ("MISSING " & Path);
               Failures := Failures + 1;
            end if;
         end;
      end loop;
      for Which in 1 .. 5 loop
         declare
            Original : constant Byte_Array :=
              (case Which is
                  when 1      => Text_Seed (SRT_Seed),
                  when 2      => Text_Seed (VTT_Seed),
                  when 3      => Text_Seed (Videolib_Fixtures.Subtitles.Effects),
                  when 4      => Text_Seed (Videolib_Fixtures.Subtitles.Captions),
                  when others => Videolib_Fixtures.Subtitles.Blu_Ray);
         begin
            for Iteration in 1 .. Iterations loop
               declare
                  Case_Seed : constant Unsigned_64 := Seed;
                  Input     : constant Byte_Array := Mutate (Mutate (Original));
                  Start     : Ada.Real_Time.Time;
                  Name      : constant String :=
                    "fuzz_"
                    & (case Which is
                          when 1 => "srt", when 2 => "webvtt", when 3 => "ass", when 4 => "scc", when others => "sup")
                    & "_" & Videolib_Tool_Support.Hex (Case_Seed)
                    & ".txt";
               begin
                  Runs := Runs + 1;
                  begin
                     for Attempt in 1 .. Attempts loop
                        Start := Ada.Real_Time.Clock;
                        Exercise_Subtitles (Input);
                        Exercise_Drawing (Input);
                        exit when Ada.Real_Time.Clock - Start <= Bound;
                     end loop;
                     if Ada.Real_Time.Clock - Start > Bound then
                        Ada.Text_IO.Put_Line ("SLOW " & Name);
                        Save (Name, Input);
                        Failures := Failures + 1;
                     end if;
                  exception
                     when E : others =>
                        Ada.Text_IO.Put_Line ("RAISED " & Name & ": " & Ada.Exceptions.Exception_Information (E));
                        Save (Name, Input);
                        Failures := Failures + 1;
                  end;
               end;
            end loop;
         end;
      end loop;
      Ada.Text_IO.Put_Line ("fuzz_video:" & Runs'Image & " inputs," & Failures'Image & " failures");
      if Failures > 0 then
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end if;
   end Run_All;

   --  The inputs are held on the stack, more of them than the 2 MiB of a Windows main program.
   task Runner with Storage_Size => 64 * 1_024 * 1_024;

   task body Runner is
   begin
      Run_All;
   exception
      when Error : others =>
         Ada.Text_IO.Put_Line ("fuzz_video: " & Ada.Exceptions.Exception_Information (Error));
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end Runner;
begin
   null;
end Fuzz_Video;
