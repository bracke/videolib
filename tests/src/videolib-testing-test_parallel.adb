with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Real_Time;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with GNAT.MD5;
with Jpeglib.Encoding;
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
with Videolib.Seeking;
with Videolib.Tracks;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.AVI;
with Videolib_Fixtures.External;
with Videolib_Fixtures.FFV1;
with Videolib_Fixtures.JPEG;
with Videolib_Machine_Load;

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
   function Decode
     (Data : Byte_Array; Workers : Positive; Bounds : Videolib.Limits.Limit_Set := Test_Parallel.Bounds) return Outcome
   is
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
            --  superblock rows high for the loop filter, and every invalid stream.
            if (Starts (File, "vp90-2-08-tile") or else Starts (File, "vp91-2") or else Starts (File, "vp92-2")
                or else Starts (File, "vp93-2")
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
      Check (Most_Parallel > 1, "VP8 rows ran in parallel (peak" & Most_Parallel'Image & ")");
   end VP8_Parallel;

   --  Work limits stop every worker count at the same frame with the same status and diagnostics; a cancellation
   --  from another task ends the decode soon, and nothing stays charged.
   procedure Limited_Work (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Limits_On (Data : Byte_Array; Label : String) is
         Units   : Natural_64 := 1_000;
         Refused : Natural := 0;
         Served  : Natural := 0;
         Whole   : constant Natural := Decode (Data, 1).Frames;
      begin
         while Units < 40_000_000 loop
            declare
               Capped  : constant Videolib.Limits.Limit_Set := (Bounds with delta Max_Work_Units => Units);
               Serial  : constant Outcome := Decode (Data, 1, Capped);
            begin
               for Workers in 2 .. Many loop
                  declare
                     Other : constant Outcome := Decode (Data, Workers, Capped);
                  begin
                     Check (Other.Trace = Serial.Trace and then Other.Retained = 0,
                            Label & " with" & Units'Image & " work units," & Workers'Image & " workers:" & ASCII.LF
                            & To_String (Other.Trace) & "serial:" & ASCII.LF & To_String (Serial.Trace));
                  end;
               end loop;
               if Serial.Frames = Whole then
                  Served := Served + 1;
               else
                  Refused := Refused + 1;
               end if;
            end;
            Units := Units + Units / 4;
         end loop;
         Check (Refused > 5 and then Served > 5, Label & ": refused" & Refused'Image & ", served" & Served'Image);
      end Limits_On;

      procedure Cancel_On (Data : Byte_Array; Label : String) is
         Cancelled_Runs : Natural := 0;
      begin
         for Round in 1 .. 30 loop
            declare
               Token : constant Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
               R     : Readers.Reader;
               D     : Decoders.Decoder;
               P     : Videolib.Packets.Packet;
               F     : Frames.Frame;
               S     : Status_Code;
               Found : Boolean;
               Live, Peak : Byte_Count;

               task Canceller;
               task body Canceller is
               begin
                  delay Duration (Round) * 0.000_7;
                  Videolib.Limits.Cancel (Token);
               end Canceller;
            begin
               Readers.Open_Memory (R, Data, Readers.Default_Options, Bounds, S);
               Check_Status (S, Ok, Label & ": open");
               Decoders.Configure
                 (D, Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found),
                  Readers.Container (R), Bounds, S, Token, Workers => Many);
               while S = Ok loop
                  Readers.Next_Packet (R, P, S);
                  exit when S /= Ok;
                  Decoders.Submit (D, P, S);
                  exit when S /= Ok;
                  loop
                     Decoders.Receive (D, F, S);
                     exit when S /= Ok;
                     Frames.Release (F);
                  end loop;
                  S := (if S = Need_Input then Ok else S);
               end loop;
               Check (S in Cancelled | End_Of_Stream, Label & ": cancelled or done: " & Status_Image (S));
               if S = Cancelled then
                  Cancelled_Runs := Cancelled_Runs + 1;
               end if;
               P := Videolib.Packets.Null_Packet;
               Decoders.Close (D);
               Decoders.Accounting (D, Live, Peak);
               Check (Live = 0, Label & ": nothing stays charged:" & Live'Image);
               Readers.Close (R);
            end;
         end loop;
         Check (Cancelled_Runs > 0, Label & ": some decodes were cancelled");
      end Cancel_On;
   begin
      if not Require (VP8_Corpus, External.VP8_Files) or else not Require (VP9_Corpus, External.VP9_Files) then
         return;
      end if;
      declare
         VP8 : constant Byte_Array := Load (VP8_Corpus & "/vp80-05-sharpness-1428.ivf");
         VP9 : constant Byte_Array := Load (VP9_Corpus & "/vp90-2-08-tile-4x4.webm");
      begin
         Limits_On (VP8, "VP8");
         if Build_Options.Patented then
            Limits_On (VP9, "VP9");
         end if;
         Cancel_On (VP8, "VP8");
         if Build_Options.Patented then
            Cancel_On (VP9, "VP9");
         end if;
      end;
   end Limited_Work;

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

   ------------------------------------------------------------------------------------------------------------
   --  MJPEG: pictures side by side.

   type Position_List is array (Positive range <>) of Positive;

   package AVI renames Videolib_Fixtures.AVI;
   package JPEG renames Videolib_Fixtures.JPEG;

   JPEG_Width  : constant := 320;
   JPEG_Height : constant := 240;

   --  What the pictures of a test stream are, in turn.
   --  @enum Good A 4:2:0 picture.
   --  @enum Other_Format A 4:4:4 picture.
   --  @enum Cut A 4:2:0 picture that ends in its scan.
   --  @enum Other_Cut A 4:4:4 picture that ends in its scan: the format is refused before the damage is met.
   --  @enum Other_Size A picture of another size.
   --  @enum Garbage No picture.
   type Content is (Good, Other_Format, Cut, Other_Cut, Other_Size, Garbage);

   --  An MJPEG AVI file with Count pictures, all Good but number Odd_At (from 1; 0 for none), which is Odd.
   function MJPEG_File (Count : Positive; Odd_At : Natural := 0; Odd : Content := Good) return Byte_Array is
      Chunks : AVI.Chunk_Vectors.Vector;

      function Payload (Kind : Content; Frame : Natural) return Byte_Array is
      begin
         case Kind is
            when Good =>
               return JPEG.Picture (JPEG_Width, JPEG_Height, Frame);
            when Other_Format =>
               return JPEG.Picture (JPEG_Width, JPEG_Height, Frame,
                                    Subsampling => Jpeglib.Encoding.Subsampling_444);
            when Cut | Other_Cut =>
               declare
                  Whole : constant Byte_Array := Payload ((if Kind = Cut then Good else Other_Format), Frame);
               begin
                  return Whole (Whole'First .. Whole'Last - Whole'Length / 4);
               end;
            when Other_Size =>
               return JPEG.Picture (JPEG_Width / 2, JPEG_Height, Frame);
            when Garbage =>
               return [1 .. 40 => 16#5A#];
         end case;
      end Payload;
   begin
      for N in 1 .. Count loop
         Chunks.Append
           (AVI.Chunk'(Stream => 0,
                       Data   => AVI.From (Payload ((if N = Odd_At then Odd else Good), N - 1)),
                       Key    => True));
      end loop;
      return AVI.Build_Bytes
        ([1 => (Compression => "MJPG", Width => JPEG_Width, Height => JPEG_Height, others => <>)], Chunks,
         (Index => AVI.Relative_Idx1, others => <>));
   end MJPEG_File;

   --  The lines of a trace that do not depend on when a frame or a failure is reported: the configuration, the
   --  frames, and the final status with its diagnostics.
   function Essence (Trace : Unbounded_String) return String is
      Text   : constant String := To_String (Trace);
      Result : Unbounded_String;
      From   : Positive := Text'First;
   begin
      for K in Text'Range loop
         if Text (K) = ASCII.LF then
            declare
               Line : constant String := Text (From .. K);
            begin
               if Starts (Line, "frame ") or else Starts (Line, "failure ") or else Starts (Line, "configure ")
                 or else Starts (Line, "open ")
               then
                  Append (Result, Line);
               end if;
            end;
            From := K + 1;
         end if;
      end loop;
      return To_String (Result);
   end Essence;

   --  Decode an MJPEG file serially and with 2 to Many workers; the frames, the failure after them and its
   --  diagnostics must be the same. Returns the serial decode.
   function Compare_Delayed
     (Data : Byte_Array; Label : String; Limits : Videolib.Limits.Limit_Set := Bounds) return Outcome
   is
      Serial : constant Outcome := Decode (Data, 1, Limits);
   begin
      Check (Serial.Retained = 0 and then Serial.Helpers = 0, Label & ": the serial decode");
      for Workers in 2 .. Many loop
         declare
            Other : constant Outcome := Decode (Data, Workers, Limits);
         begin
            Check (Essence (Other.Trace) = Essence (Serial.Trace),
                   Label & ":" & Workers'Image & " workers differ from the serial decode:" & ASCII.LF
                   & Essence (Other.Trace) & "serial:" & ASCII.LF & Essence (Serial.Trace));
            Check (Other.Retained = 0, Label & ":" & Workers'Image & " workers release their memory");
            Check (Other.Helpers = Workers - 1, Label & ": helper tasks for" & Workers'Image & " workers");
            Check (Other.Peak <= Workers, Label & ": at most one picture per task");
            Most_Parallel := Natural'Max (Most_Parallel, Other.Peak);
         end;
      end loop;
      return Serial;
   end Compare_Delayed;

   procedure MJPEG_Parallel (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Count : constant := 14;
      Whole : constant Byte_Array := MJPEG_File (Count);
      Seen  : Outcome;
   begin
      Most_Parallel := 0;
      Seen := Compare_Delayed (Whole, "MJPEG");
      Check (Seen.Frames = Count, "every picture decodes:" & Seen.Frames'Image);
      Check (Most_Parallel > 1, "MJPEG pictures ran in parallel (peak" & Most_Parallel'Image & ")");
      for Few in 1 .. 4 loop
         Seen := Compare_Delayed (MJPEG_File (Few), "MJPEG," & Few'Image & " pictures");
         Check (Seen.Frames = Few, "a short stream is drained");
      end loop;
      --  An odd picture stops the stream after the pictures before it, wherever it is.
      for Odd in Content range Other_Format .. Garbage loop
         for Place of Position_List'[1, 2, 3, 6, Count] loop
            Seen := Compare_Delayed (MJPEG_File (Count, Place, Odd), "MJPEG " & Odd'Image & Place'Image);
            Check (Seen.Frames = (if Place = 1 and then Odd = Other_Format then 1 else Place - 1),
                   Odd'Image & Place'Image & ": frames before it:" & Seen.Frames'Image);
         end loop;
      end loop;
      for K in 1 .. 12 loop
         declare
            Damaged : Byte_Array := Whole;
            At_Byte : constant Byte_Offset := Whole'First + Whole'Length * Byte_Offset (K) / 13;
         begin
            Damaged (At_Byte) := 16#FF#;
            Damaged (At_Byte + 1) := 16#D9#;
            Seen := Compare_Delayed (Damaged, "MJPEG damaged at" & At_Byte'Image);
         end;
      end loop;
   end MJPEG_Parallel;

   --  With less memory than the pictures of every worker can need, fewer are decoded at a time, down to one,
   --  and the results stay those of the serial decode.
   procedure MJPEG_Memory (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data   : constant Byte_Array := MJPEG_File (8);
      Seen   : Outcome;
      Served : Natural := 0;
   begin
      for Quarters in 6 .. 56 loop
         --  From too little for one picture to more than enough for Many.
         Seen := Compare_Delayed
           (Data, "MJPEG in" & Quarters'Image & " quarters of a megabyte",
            (Bounds with delta Max_Session_Memory => Byte_Count (Quarters) * 262_144));
         if Seen.Frames = 8 then
            Served := Served + 1;
         end if;
      end loop;
      Check (Served in 20 .. 50, "both refused and served:" & Served'Image);
   end MJPEG_Memory;

   --  Reset, Close and cancellation with pictures under way; seeking and playback with helpers.
   procedure MJPEG_Interrupted (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Count : constant := 14;
      Data  : constant Byte_Array := MJPEG_File (Count);
      R     : Readers.Reader;
      D     : Decoders.Decoder;
      P     : Videolib.Packets.Packet;
      F     : Frames.Frame;
      S     : Status_Code;
      Found : Boolean;
      Live, Peak : Byte_Count;
      Token : constant Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;

      procedure Feed (Pictures : Positive; Received : out Natural) is
      begin
         Received := 0;
         for K in 1 .. Pictures loop
            Readers.Next_Packet (R, P, S);
            Check_Status (S, Ok, "packet");
            Decoders.Submit (D, P, S);
            Check_Status (S, Ok, "submit");
            loop
               Decoders.Receive (D, F, S);
               exit when S /= Ok;
               Received := Received + 1;
               Frames.Release (F);
            end loop;
         end loop;
      end Feed;

      Got : Natural;
   begin
      Readers.Open_Memory (R, Data, Readers.Default_Options, Bounds, S);
      Check_Status (S, Ok, "open");
      declare
         Track : constant Videolib.Tracks.Track_Info :=
           Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
      begin
         Decoders.Configure (D, Track, Readers.Container (R), Bounds, S, Token, Workers => Many);
      end;
      Check_Status (S, Ok, "configure");
      Feed (Many - 1, Got);
      Check (Got = 0, "the first Workers - 1 pictures are under way:" & Got'Image);
      Feed (3, Got);
      Check (Got = 3, "then each packet gives a frame:" & Got'Image);
      Decoders.Catch_Up (D, S);
      Check_Status (S, Ok, "catch up");
      Check (Decoders.Queued (D) = Many - 1, "every picture under way is done:" & Decoders.Queued (D)'Image);
      Got := 0;
      loop
         Decoders.Receive (D, F, S);
         exit when S /= Ok;
         Got := Got + 1;
         Frames.Release (F);
      end loop;
      Check (S = Need_Input and then Got = Many - 1, "their frames, and the input goes on:" & Got'Image);
      Decoders.Catch_Up (D, S);
      Check (S = Ok and then Decoders.Queued (D) = 0, "nothing more to catch up with");
      Feed (1, Got);
      Check (Got = 0, "decoding ahead again");
      Decoders.Reset (D, S);
      Check_Status (S, Ok, "reset with pictures under way");
      Decoders.Accounting (D, Live, Peak);
      P := Videolib.Packets.Null_Packet;
      Check (Live = 0, "Reset releases the pictures under way:" & Live'Image);
      Feed (Many, Got);
      Check (Got = 1, "from the start again after Reset:" & Got'Image);
      Videolib.Limits.Cancel (Token);
      Readers.Next_Packet (R, P, S);
      Decoders.Submit (D, P, S);
      Check_Status (S, Cancelled, "cancelled with pictures under way");
      Decoders.Catch_Up (D, S);
      Check_Status (S, Invalid_State, "a failed decoder does not catch up");
      Decoders.Close (D);
      Decoders.Accounting (D, Live, Peak);
      Check (Live = 0 and then Decoders.Helper_Tasks (D) = 0, "Close releases everything:" & Live'Image);
      Readers.Close (R);

      --  Seeking to every frame, and playing to the end of a stream that breaks: as with one worker.
      declare
         Broken : constant Byte_Array := MJPEG_File (Count, Count - 1, Cut);

         function Visit (Workers : Positive) return String is
            Result  : Unbounded_String;
            Nav     : Videolib.Seeking.Navigator;
            Reader  : Readers.Reader;
            Decoder : Decoders.Decoder;
            Placed  : Readers.Seek_Result;
            Status  : Status_Code;
            Frame   : Frames.Frame;

            procedure Note is
            begin
               Append (Result, Status_Image (Status) & " " & (if Status = Ok then Frame_Digest (Frame) else "")
                       & ASCII.LF);
            end Note;
         begin
            Readers.Open_Memory (Reader, Broken, Readers.Default_Options, Bounds, Status);
            Decoders.Configure
              (Decoder, Videolib.Metadata.Find_Track (Readers.Inspect (Reader), Readers.Selected_Video (Reader), Found),
               Readers.Container (Reader), Bounds, Status, Workers => Workers);
            for K in reverse 0 .. 7 loop
               Videolib.Seeking.Seek_Frame
                 (Nav, Reader, Decoder, Tick (K) * 40_000_000, Readers.Exact_At_Or_After, Frame, Placed, Status,
                  Bounds);
               Note;
            end loop;
            loop
               Videolib.Seeking.Step_Forward (Nav, Reader, Decoder, Frame, Status, Bounds);
               Note;
               exit when Status /= Ok;
            end loop;
            Frames.Release (Frame);
            Decoders.Close (Decoder);
            Readers.Close (Reader);
            return To_String (Result);
         end Visit;

         Serial : constant String := Visit (1);
      begin
         Check (Ada.Strings.Fixed.Count (Serial, "ok ") = 8 + Count - 3,
                "seeks and steps before the damage: " & Serial);
         for Workers in 2 .. Many loop
            Check (Visit (Workers) = Serial,
                   "seeks and steps with" & Workers'Image & " workers: " & Visit (Workers) & "serial: " & Serial);
         end loop;
      end;
   end MJPEG_Interrupted;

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
         Decoders.Configure (D, Track, Readers.Container (R), Videolib.Limits.Default_Limits, S);
         Check_Status (S, Ok, "the default workers within the default limits");
         Check (Decoders.Helper_Tasks (D) = 3, "four workers by default");
         Decoders.Close (D);
         Decoders.Configure (D, Track, Readers.Container (R), Videolib.Limits.Default_Limits, S, Workers => 5);
         Check_Status (S, Ok, "the default limits allow four helpers");
         Check (Decoders.Helper_Tasks (D) = 4, "four helpers run");
         Decoders.Close (D);
         Decoders.Configure (D, Track, Readers.Container (R), Videolib.Limits.Default_Limits, S, Workers => 6);
         Check_Status (S, Over_Limit, "the default limits refuse a fifth helper");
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
         --  The default options decode with four tasks, within the default limits in both modes.
         for Mode in Playback.Execution_Mode loop
            Playback.Open_Memory (Session, Data, S, (Playback.Default_Options with delta Mode => Mode));
            Check_Status (S, Ok, "default options, " & Mode'Image);
            Check (Playback.Tasks (Session) = (if Playback."=" (Mode, Playback.Asynchronous) then 4 else 3),
                   "the default tasks, " & Mode'Image & ":" & Playback.Tasks (Session)'Image);
            Playback.Close (Session);
         end loop;
      end;
   end Worker_Bounds;

   ------------------------------------------------------------------------------------------------------------
   --  M18-02

   --  Play a VP9 tile stream, or one of VP8 in a build without VP9, three times in a row asynchronously with
   --  decoder helpers, on a clock that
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
      if not (if Build_Options.Patented then Require (VP9_Corpus, External.VP9_Files)
              else Require (VP8_Corpus, External.VP8_Files))
      then
         return;
      end if;
      Clock.Set (1_000 * Ms);
      Playback.Open_Memory
        (Session,
         Load ((if Build_Options.Patented then VP9_Corpus & "/vp90-2-08-tile-4x4.webm"
                else VP8_Corpus & "/vp80-05-sharpness-1428.ivf")), S,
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

   procedure Machine_Load (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package Load renames Videolib_Machine_Load;
      type Texts is array (Positive range <>) of Unbounded_String;

      --  A program's line with a name of blanks and brackets; it used User and System ticks.
      function Program (User, System : String) return String is
        ("4711 (a (b) c) S 1 4711 4711 0 -1 4194304 120 7 8 9 " & User & " " & System & " 500 600 20 0 1 0 195217145");

      Before : constant Load.Snapshot := Load.Parse ("cpu  1000 100 200 5000 300 10 20 30 40 0", Program ("50", "10"));
      --  400 ticks later on 4 processors: 250 busy, of them 100 of the program.
      After  : constant Load.Snapshot := Load.Parse ("cpu  1100 150 260 5100 350 20 40 40 90 0", Program ("120", "40"));

      function Near (Left, Right : Long_Float) return Boolean is (abs (Left - Right) < 1.0E-9);
   begin
      Check (Load.Is_Known (Before) and then Load.Is_Known (After), "the lines are read");
      Check (Near (Load.Used_By_Others (Before, After, 4), 1.5), "one and a half processors:"
             & Load.Used_By_Others (Before, After, 4)'Image);
      Check (Load.Used_By_Others (Before, Before, 4) = 0.0, "no time has passed");
      Check (Load.Used_By_Others (After, Before, 4) = 0.0, "time does not run back");
      --  The kernel counts the program and the machine at different moments: never less than nothing.
      Check (Load.Used_By_Others
               (Before, Load.Parse ("cpu  1010 100 200 5090 300 10 20 30 40 0", Program ("80", "10")), 4) = 0.0,
             "the program alone");
      for Line of Texts'[To_Unbounded_String (""), To_Unbounded_String ("cpu0 1 2 3 4 5 6 7 8"),
                         To_Unbounded_String ("cpu  1 2 3 4 5 6 7"), To_Unbounded_String ("cpu  1 2 x 4 5 6 7 8"),
                         To_Unbounded_String ("cpu  1 2 3 4 5 6 7 99999999999999999999")]
      loop
         Check (not Load.Is_Known (Load.Parse (To_String (Line), Program ("1", "1"))), "refused: " & To_String (Line));
      end loop;
      Check (not Load.Is_Known (Load.Parse ("cpu  1 2 3 4 5 6 7 8", "")), "no line of the program");
      Check (not Load.Is_Known (Load.Parse ("cpu  1 2 3 4 5 6 7 8", "1 (a) S 1 2")), "a short line of the program");
      Check (Load.Used_By_Others (Load.Parse ("", ""), After, 4) = 0.0, "nothing is known");
   end Machine_Load;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      if Build_Options.Patented then
         Register_Routine (T, VP9_Parallel'Access,
                           "M18-01 VP9 tile columns and loop-filter rows match the serial decode");
      end if;
      Register_Routine (T, Machine_Load'Access, "M18-03 the load of other programs is told from that of a benchmark");
      Register_Routine (T, VP8_Parallel'Access, "M18-01 VP8 row wavefront matches the serial decode");
      Register_Routine (T, Limited_Work'Access,
                        "M18-01 VP8 and VP9 rows under work limits and cancellation");
      Register_Routine (T, FFV1_Parallel'Access, "M18-01 FFV1 slices match the serial decode");
      Register_Routine (T, MJPEG_Parallel'Access, "M18-01 MJPEG pictures side by side match the serial decode");
      Register_Routine (T, MJPEG_Memory'Access, "M18-01 MJPEG pictures side by side within any memory limit");
      Register_Routine (T, MJPEG_Interrupted'Access,
                        "M18-01 MJPEG pictures under way: reset, close, cancellation, seeking");
      Register_Routine (T, Worker_Bounds'Access, "M18-01 worker bound, helper tasks and joining");
      Register_Routine (T, Sustained_Playback'Access,
                        "M18-02 sustained playback: bounded memory and queues, nothing retained");
   end Register_Tests;

end Videolib.Testing.Test_Parallel;
