with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Real_Time;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with GNAT.MD5;
with Videolib.Capabilities;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Tracks;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.External;
with Videolib_Fixtures.FFV1;

--  M18: the parallel paths give the serial results, the worker bound holds, and sustained playback keeps its
--  memory and queues bounded.
package body Videolib.Testing.Test_Parallel is

   use Videolib.Testing.Support;
   use Ada.Strings.Unbounded;
   use type Ada.Streams.Stream_Element;
   use type Videolib.Capabilities.Support_Level;
   use type Ada.Streams.Stream_Element_Offset;

   package Readers renames Videolib.Readers;
   package Decoders renames Videolib.Decoders;
   package Frames renames Videolib.Frames;
   package Diag renames Videolib.Diagnostics;
   package External renames Videolib_Fixtures.External;
   package Oracle renames Videolib_Fixtures.FFV1;
   package Playback renames Videolib.Playback;

   function Name (T : Test) return AUnit.Message_String is
     (AUnit.Format ("M18 performance, concurrency and memory"));

   --  The worker counts compared with the serial path: two, and the largest the tests configure.
   Many : constant := 4;

   Bounds : constant Videolib.Limits.Limit_Set :=
     (Videolib.Limits.Default_Limits with delta Max_Workers => Many, Max_Side => 32_768);

   function Image (N : Long_Long_Integer) return String is (Ada.Strings.Fixed.Trim (N'Image, Ada.Strings.Left));

   function Starts (Text, Prefix : String) return Boolean is
     (Ada.Strings.Fixed.Head (Text, Prefix'Length) = Prefix);

   function Ends (Text, Suffix : String) return Boolean is
     (Text'Length >= Suffix'Length and then Ada.Strings.Fixed.Tail (Text, Suffix'Length) = Suffix);

   function Load (File_Path : String) return Byte_Array is
      File : Ada.Streams.Stream_IO.File_Type;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, File_Path);
      declare
         Size   : constant Byte_Offset := Byte_Offset (Ada.Streams.Stream_IO.Size (File));
         Result : Byte_Array (1 .. Size);
         Last   : Byte_Offset;
      begin
         Ada.Streams.Stream_IO.Read (File, Result, Last);
         Ada.Streams.Stream_IO.Close (File);
         return Result (1 .. Last);
      end;
   end Load;

   function Corpus (Variable, Directory : String) return String is
     (if Ada.Environment_Variables.Exists (Variable) then Ada.Environment_Variables.Value (Variable)
      else "fixtures/external/" & Directory);

   function VP8_Corpus return String is (Corpus ("VIDEOLIB_VP8_VECTORS", External.VP8_Directory));
   function VP9_Corpus return String is (Corpus ("VIDEOLIB_VP9_VECTORS", External.VP9_Directory));

   --  Fail unless the pinned corpus is present; True when the caller may use it.
   function Require (Directory : String; Files : External.Corpus_Files) return Boolean is
   begin
      if not Ada.Directories.Exists (Directory) then
         Check (False, "conformance corpus missing at " & Directory & " (run fetch_vectors)");
         return False;
      end if;
      declare
         Bad : constant String := External.Mismatches (Directory, Files);
      begin
         Check (Bad = "", "corpus differs from the pinned list: " & Bad);
         return Bad = "";
      end;
   end Require;

   --  MD5 of every plane of a frame, rows without padding.
   function Frame_Digest (F : Frames.Frame) return String is
      Context : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
      Layout  : constant Videolib.Pixel_Formats.Frame_Layout := Frames.Info (F).Layout;

      procedure Add_Plane (Data : Byte_Array; Plane : Videolib.Pixel_Formats.Plane_Layout) is
      begin
         for Row in 0 .. Plane.Height - 1 loop
            declare
               From : constant Byte_Offset := Data'First + Byte_Offset (Byte_Count (Row) * Plane.Stride);
            begin
               GNAT.MD5.Update (Context, Data (From .. From + Byte_Offset (Plane.Row_Bytes) - 1));
            end;
         end loop;
      end Add_Plane;
   begin
      for P in 1 .. Videolib.Pixel_Formats.Plane_Count (Layout.Format) loop
         Frames.Read_Plane (F, P, Add_Plane'Access);
      end loop;
      return GNAT.MD5.Digest (Context);
   end Frame_Digest;

   function Diagnostics_Image (List : Diag.Diagnostic_List) return String is
      Result : Unbounded_String;
   begin
      for K in 1 .. List.Count loop
         Append (Result, " [" & Diag.Code_Image (List.Items (K).Code) & " " & Diag.Detail_Text (List.Items (K)) & "]");
      end loop;
      return To_String (Result) & " dropped " & Image (Long_Long_Integer (List.Dropped));
   end Diagnostics_Image;

   --  What a decode with Workers tasks observed.
   type Outcome is record
      Trace    : Unbounded_String;
      Frames   : Natural := 0;
      Helpers  : Natural := 0;
      Peak     : Natural := 0;
      Retained : Byte_Count := 0;
   end record;

   --  Decode Data with Workers and record, in order, every frame (digest, layout, time, key flag), every
   --  status that is not Ok, the decoder's failure and its diagnostics. After Close, nothing may stay charged
   --  and no helper may run.
   function Decode (Data : Byte_Array; Workers : Positive) return Outcome is
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      P      : Videolib.Packets.Packet;
      F      : Frames.Frame;
      S      : Status_Code;
      Result : Outcome;
      Found  : Boolean;
      Track  : Videolib.Tracks.Track_Info;

      procedure Note (Text : String) is
      begin
         Append (Result.Trace, Text & ASCII.LF);
      end Note;

      procedure Take is
      begin
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
            Result.Frames := Result.Frames + 1;
            declare
               Info : constant Frames.Frame_Info := Frames.Info (F);
            begin
               Note ("frame " & Frame_Digest (F) & " " & Info.Layout.Format'Image & " "
                     & Image (Long_Long_Integer (Info.Visible_Width)) & "x"
                     & Image (Long_Long_Integer (Info.Visible_Height)) & " pts "
                     & (if Info.PTS.Known then Image (Long_Long_Integer (Info.PTS.Value)) else "unknown")
                     & (if Info.Keyframe then " key" else ""));
            end;
            Frames.Release (F);
         end loop;
         if S /= Would_Block then
            Note ("receive " & Status_Image (S));
         end if;
      end Take;
   begin
      Readers.Open_Memory (R, Data, Readers.Default_Options, Bounds, S);
      if S /= Ok then
         Note ("open " & Status_Image (S));
         return Result;
      end if;
      Track := Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
      Decoders.Configure (D, Track, Readers.Container (R), Bounds, S, Workers => Workers);
      Note ("configure " & Status_Image (S));
      if S = Ok then
         Result.Helpers := Decoders.Helper_Tasks (D);
         loop
            Readers.Next_Packet (R, P, S);
            if S /= Ok then
               Note ("read " & Status_Image (S));
               exit;
            end if;
            Decoders.Submit (D, P, S);
            if S /= Ok then
               Note ("submit " & Status_Image (S));
            end if;
            Take;
            exit when Decoders.Failure (D) /= Ok;
         end loop;
         Decoders.Drain (D, S);
         Note ("drain " & Status_Image (S));
         Take;
         Note ("failure " & Status_Image (Decoders.Failure (D)) & Diagnostics_Image (Decoders.Diagnostics (D)));
         Result.Peak := Decoders.Peak_Parallel_Parts (D);
      end if;
      Decoders.Close (D);
      declare
         Live, Peak : Byte_Count;
      begin
         Decoders.Accounting (D, Live, Peak);
         Result.Retained := Live;
      end;
      Check (Decoders.Helper_Tasks (D) = 0, "Close joins the helper tasks");
      Readers.Close (R);
      return Result;
   end Decode;

   --  The largest Peak_Parallel_Parts seen by Compare.
   Most_Parallel : Natural := 0;

   --  Decode Data serially, with two and with Many workers; every observation must be the serial one.
   --  Returns the frames decoded.
   function Compare (Data : Byte_Array; Label : String; Parallel : Boolean := True) return Natural is
      Serial : constant Outcome := Decode (Data, 1);
   begin
      Check (Serial.Retained = 0, Label & ": serial decode releases its memory");
      Check (Serial.Helpers = 0 and then Serial.Peak = 0, Label & ": one worker starts no helper");
      for Workers in Positive range 2 .. Many loop
         if Workers in 2 | Many then
            declare
               Other : constant Outcome := Decode (Data, Workers);
            begin
               Check (Other.Trace = Serial.Trace,
                      Label & ":" & Workers'Image & " workers differ from the serial decode:" & ASCII.LF
                      & To_String (Other.Trace) & "serial:" & ASCII.LF & To_String (Serial.Trace));
               Check (Other.Retained = 0, Label & ":" & Workers'Image & " workers release their memory");
               if Starts (To_String (Serial.Trace), "configure ok") then
                  Check (Other.Helpers = (if Parallel then Workers - 1 else 0),
                         Label & ": helper tasks for" & Workers'Image & " workers");
               end if;
               Check (Other.Peak <= Workers, Label & ": at most one part per task");
               Most_Parallel := Natural'Max (Most_Parallel, Other.Peak);
            end;
         end if;
      end loop;
      return Serial.Frames;
   end Compare;

   --  Copies of Data with a byte at evenly spread positions after the first eighth changed: damaged
   --  packets must fail, or decode, the same way on every path.
   procedure Compare_Damaged (Data : Byte_Array; Label : String; Copies : Positive) is
      Start : constant Byte_Offset := Data'First + Data'Length / 8;
   begin
      for K in 1 .. Copies loop
         declare
            Damaged : Byte_Array := Data;
            At_Byte : constant Byte_Offset :=
              Start + Byte_Offset ((Long_Long_Integer (Data'Last - Start) * Long_Long_Integer (K)) /
                                   Long_Long_Integer (Copies + 1));
            Ignored : Natural;
         begin
            Damaged (At_Byte) := Damaged (At_Byte) xor 16#5A#;
            Ignored := Compare (Damaged, Label & " damaged at" & At_Byte'Image);
         end;
      end loop;
   end Compare_Damaged;

   ------------------------------------------------------------------------------------------------------------
   --  M18-01

   procedure VP9_Parallel (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Streams, Pictures : Natural := 0;
   begin
      if not Require (VP9_Corpus, External.VP9_Files) then
         return;
      end if;
      Most_Parallel := 0;
      for F of External.VP9_Files loop
         declare
            File : constant String := F.Name.all;
         begin
            --  The tile vectors (1 to 8 tile columns, 1 to 4 tile rows, 1440 to 1920 wide), streams many
            --  superblock rows high for the loop filter's phases, and every invalid stream.
            if (Starts (File, "vp90-2-08-tile") or else Starts (File, "vp91-2-04-yuv444")
                or else Starts (File, "vp90-2-05-resize.ivf") or else Starts (File, "invalid-"))
              and then (Ends (File, ".webm") or else Ends (File, ".ivf"))
            then
               Pictures := Pictures + Compare (Load (VP9_Corpus & "/" & File), File);
               Streams := Streams + 1;
            end if;
         end;
      end loop;
      Compare_Damaged (Load (VP9_Corpus & "/vp90-2-08-tile-4x4.webm"), "vp90-2-08-tile-4x4.webm", 6);
      Compare_Damaged (Load (VP9_Corpus & "/vp90-2-08-tile_1x8.webm"), "vp90-2-08-tile_1x8.webm", 6);
      Check (Streams >= 25 and then Pictures >= 200, "VP9 streams compared:" & Streams'Image & Pictures'Image);
      Check (Most_Parallel > 1, "VP9 tiles ran in parallel (peak" & Most_Parallel'Image & ")");
   end VP9_Parallel;

   procedure VP8_Parallel (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Streams, Pictures : Natural := 0;
   begin
      if not Require (VP8_Corpus, External.VP8_Files) then
         return;
      end if;
      Most_Parallel := 0;
      for F of External.VP8_Files loop
         if Ends (F.Name.all, ".ivf") then
            Pictures := Pictures + Compare (Load (VP8_Corpus & "/" & F.Name.all), F.Name.all);
            Streams := Streams + 1;
         end if;
      end loop;
      Compare_Damaged (Load (VP8_Corpus & "/vp80-00-comprehensive-001.ivf"), "vp80-00-comprehensive-001.ivf", 8);
      Compare_Damaged (Load (VP8_Corpus & "/vp80-05-sharpness-1428.ivf"), "vp80-05-sharpness-1428.ivf", 8);
      Check (Streams >= 61 and then Pictures >= 1_000, "VP8 streams compared:" & Streams'Image & Pictures'Image);
      Check (Most_Parallel > 1, "VP8 loop filter rows ran in parallel (peak" & Most_Parallel'Image & ")");
   end VP8_Parallel;

   procedure FFV1_Parallel (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Pictures : Natural := 0;
   begin
      Most_Parallel := 0;
      for C of Oracle.Cases loop
         declare
            Data : constant Byte_Array := Load ("fixtures/ffv1/" & C.Name.all);
         begin
            Pictures := Pictures + Compare (Data, C.Name.all);
            if C.Slices > 1 then
               Compare_Damaged (Data, C.Name.all, 4);
            end if;
         end;
      end loop;
      Check (Pictures >= 40, "FFV1 pictures compared:" & Pictures'Image);
      Check (Most_Parallel > 1, "FFV1 slices ran in parallel (peak" & Most_Parallel'Image & ")");
   end FFV1_Parallel;

   procedure Worker_Bounds (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Raw : constant Byte_Array := Videolib_Fixtures.Y4M_Stream (16, 16, "420jpeg", 25, 1, 4);
      R   : Readers.Reader;
      D   : Decoders.Decoder;
      S   : Status_Code;
      Found : Boolean;
   begin
      Check (Videolib.Capabilities.Feature_Support (Videolib.Capabilities.Parallel_Decoding)
             = Videolib.Capabilities.Verified, "parallel decoding advertised");
      --  A codec without a parallel path starts no helper at any worker count, and decodes the same.
      declare
         Ignored : constant Natural := Compare (Raw, "raw Y4M", Parallel => False);
      begin
         null;
      end;
      --  Workers - 1 helpers beyond Max_Workers are refused before anything starts.
      Readers.Open_Memory (R, Load ("fixtures/ffv1/" & Oracle.Cases (Oracle.Cases'First).Name.all),
                           Readers.Default_Options, Bounds, S);
      Check_Status (S, Ok, "open an FFV1 file");
      declare
         Track : constant Videolib.Tracks.Track_Info :=
           Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
      begin
         Decoders.Configure (D, Track, Readers.Container (R), Bounds, S, Workers => Many + 2);
         Check_Status (S, Over_Limit, "more helpers than Max_Workers");
         Check (Decoders.Helper_Tasks (D) = 0, "no helper after the refusal");
         Decoders.Configure (D, Track, Readers.Container (R), Bounds, S, Workers => Many + 1);
         Check_Status (S, Ok, "Max_Workers helpers");
         Check (Decoders.Helper_Tasks (D) = Many, "Workers - 1 helpers");
         Decoders.Close (D);
         Check (Decoders.Helper_Tasks (D) = 0, "Close joins them");
         Decoders.Configure (D, Track, Readers.Container (R), Videolib.Limits.Default_Limits, S, Workers => 3);
         Check_Status (S, Ok, "the default limits allow two helpers");
         Decoders.Close (D);
         Decoders.Configure (D, Track, Readers.Container (R), (Bounds with delta Max_Workers => 1), S,
                             Workers => 3);
         Check_Status (S, Over_Limit, "Max_Workers 1 allows one helper");
         Decoders.Close (D);
      end;
      Readers.Close (R);
      --  A playback session counts its worker and the decoder's helpers against the same bound.
      declare
         Session : Playback.Session;
         Data    : constant Byte_Array := Load ("fixtures/ffv1/" & Oracle.Cases (Oracle.Cases'First).Name.all);
      begin
         Playback.Open_Memory
           (Session, Data, S, (Playback.Default_Options with delta Mode => Playback.Asynchronous,
                               Decode_Workers => Many + 1), Bounds);
         Check_Status (S, Over_Limit, "asynchronous worker plus Max_Workers helpers");
         Check (Playback.Tasks (Session) = 0, "nothing runs after the refusal");
         Playback.Open_Memory
           (Session, Data, S, (Playback.Default_Options with delta Mode => Playback.Asynchronous,
                               Decode_Workers => Many), Bounds);
         Check_Status (S, Ok, "asynchronous worker plus Max_Workers - 1 helpers");
         Check (Playback.Tasks (Session) = Many, "the session's tasks");
         Playback.Close (Session);
         Check (Playback.Tasks (Session) = 0, "Close joins every task");
         Playback.Open_Memory
           (Session, Data, S, (Playback.Default_Options with delta Decode_Workers => Many + 1), Bounds);
         Check_Status (S, Ok, "synchronous: Max_Workers helpers");
         Check (Playback.Tasks (Session) = Many, "the decoder's helpers");
         Playback.Close (Session);
      end;
   end Worker_Bounds;

   ------------------------------------------------------------------------------------------------------------
   --  M18-02

   --  Play a VP9 tile stream three times in a row asynchronously with decoder helpers, on a clock that
   --  stalls now and then, so that the queue fills to its bound. The charge must stop growing after the first
   --  pass, the queue never exceeds Ahead_Frames, and closing leaves nothing charged.
   procedure Sustained_Playback (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Ada.Real_Time.Time;
      Ms      : constant := 1_000_000;
      Ahead   : constant := 2;
      --  Buffer_Depth counts the worker's queue and the two frames the session holds itself (the next one to
      --  present and the one after it, which fixes its duration).
      Most_Held : constant := Ahead + 2;
      Passes  : constant := 3;
      Session : Playback.Session;
      Clock   : aliased Playback.Manual_Clock;
      F       : Frames.Frame;
      S       : Status_Code;
      Live, Peak, Frame_Bytes : Byte_Count := 0;
      Pass_Peak : array (0 .. Passes) of Byte_Count := [others => 0];
      Deepest : Natural := 0;
      Stalls  : Natural := 0;
      Limit   : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (120);
   begin
      if not Require (VP9_Corpus, External.VP9_Files) then
         return;
      end if;
      Clock.Set (1_000 * Ms);
      Playback.Open_Memory
        (Session, Load (VP9_Corpus & "/vp90-2-08-tile-4x4.webm"), S,
         (Playback.Default_Options with delta Mode => Playback.Asynchronous, Looping => Playback.Loop_Times,
          Loop_Count => Passes - 1, Ahead_Frames => Ahead, Decode_Workers => Many),
         Bounds, Clock'Unchecked_Access);
      Check_Status (S, Ok, "open");
      if S /= Ok then
         return;
      end if;
      Check (Playback.Tasks (Session) = Many, "worker and helpers");
      Playback.Play (Session, S);
      Check_Status (S, Ok, "play");
      loop
         exit when Ada.Real_Time.Clock > Limit;
         Playback.Poll (Session, F, S);
         declare
            E       : Playback.Event;
            Ignored : Status_Code;
         begin
            loop
               Playback.Next_Event (Session, E, Ignored);
               exit when Ignored /= Ok;
            end loop;
         end;
         if S = Ok then
            Frame_Bytes := Byte_Count'Max (Frame_Bytes, Frames.Storage_Bytes (F));
            Frames.Release (F);
         end if;
         exit when S not in Ok | Would_Block | Need_Output;
         Deepest := Natural'Max (Deepest, Playback.Buffer_Depth (Session));
         Playback.Accounting (Session, Live, Peak);
         declare
            Pass : constant Natural := Natural'Min (Natural (Playback.Counters (Session).Loops), Passes);
         begin
            Pass_Peak (Pass) := Byte_Count'Max (Pass_Peak (Pass), Live);
         end;
         if S = Would_Block then
            if Playback.Buffer_Depth (Session) = 0 then
               --  The worker is behind: wait for it in real time.
               delay 0.000_5;
            elsif Natural (Playback.Counters (Session).Presented) mod 7 = 3 and then Stalls < 40 then
               --  A stalled presentation: the worker must stop at the queue bound.
               Stalls := Stalls + 1;
               delay 0.02;
               Check (Playback.Buffer_Depth (Session) <= Most_Held,
                      "queue at most Ahead_Frames while stalled:" & Playback.Buffer_Depth (Session)'Image);
               Clock.Advance (Ms);
            else
               Clock.Advance (Ms);
            end if;
         end if;
      end loop;
      Check_Status (S, End_Of_Stream, "the passes end");
      Check (Playback.Failure (Session) = Ok, "no failure");
      Check (Natural (Playback.Counters (Session).Loops) = Passes - 1, "every pass played");
      Check (Playback.Counters (Session).Decoded = Playback.Counters (Session).Presented
             + Playback.Counters (Session).Dropped, "every decoded frame presented or dropped");
      Check (Deepest <= Most_Held, "queue depth" & Deepest'Image & " within Ahead_Frames");
      Check (Deepest >= Ahead, "the stalls filled the queue:" & Deepest'Image);
      Check (Peak <= Bounds.Max_Session_Memory, "peak within Max_Session_Memory");
      Check (Pass_Peak (0) > 0 and then Frame_Bytes > 0, "memory is accounted");
      for Pass in 1 .. Passes - 1 loop
         --  Later passes hold what the first one held; the asynchronous worker may be one frame further ahead.
         Check (Pass_Peak (Pass) <= Pass_Peak (0) + Frame_Bytes,
                "pass" & Pass'Image & " live" & Pass_Peak (Pass)'Image & " beyond the first pass"
                & Pass_Peak (0)'Image);
      end loop;
      Playback.Close (Session);
      Playback.Accounting (Session, Live, Peak);
      Check (Live = 0, "nothing charged after Close:" & Live'Image);
      Check (Playback.Tasks (Session) = 0, "every task joined");
   end Sustained_Playback;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, VP9_Parallel'Access,
                        "M18-01 VP9 tile columns and loop-filter phases match the serial decode");
      Register_Routine (T, VP8_Parallel'Access, "M18-01 VP8 loop-filter wavefront matches the serial decode");
      Register_Routine (T, FFV1_Parallel'Access, "M18-01 FFV1 slices match the serial decode");
      Register_Routine (T, Worker_Bounds'Access, "M18-01 worker bound, helper tasks and joining");
      Register_Routine (T, Sustained_Playback'Access,
                        "M18-02 sustained playback: bounded memory and queues, nothing retained");
   end Register_Tests;

end Videolib.Testing.Test_Parallel;
