with Ada.Containers.Vectors;
with Ada.Real_Time;
with Ada.Streams;
with Interfaces;
with Imagelib;
with Videolib.Capabilities;
with Videolib.Decoders;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Rendering;
with Videolib.Timestamps;
with Videolib.Testing.Fake_Codecs;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.AVI;
with Videolib_Fixtures.AVI_Set;
with Videolib_Fixtures.GIF;
with Videolib_Fixtures.GIF_Set;
with Videolib_Fixtures.JPEG;
with Videolib_Fixtures.Matroska;
with Videolib_Fixtures.Matroska_Set;
with Videolib_Fixtures.VP8;

package body Videolib.Testing.Test_Playback is

   use Videolib.Testing.Support;
   use Videolib.Playback;
   use type Interfaces.Unsigned_64;
   use type Ada.Containers.Count_Type;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Videolib.Timestamps.Timestamp;
   use type Videolib.Capabilities.Support_Level;

   package Frames renames Videolib.Frames;
   package TS renames Videolib.Timestamps;
   package Readers renames Videolib.Readers;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M10 playback engine"));

   Ms : constant := 1_000_000;

   type Mode_List is array (Positive range <>) of Execution_Mode;
   Both_Modes : constant Mode_List := [Synchronous, Asynchronous];

   function Label (Mode : Execution_Mode) return String is
     (if Mode = Synchronous then "sync" else "async");

   ------------------------------------------------------------------------------------------------------------
   --  Traces

   function Hash (F : Frames.Frame) return Interfaces.Unsigned_64 is
      Result : Interfaces.Unsigned_64 := 16#CBF29CE484222325#;
      procedure Take (Data : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout) is
      begin
         for Row in 0 .. Layout.Height - 1 loop
            for I in 0 .. Layout.Row_Bytes - 1 loop
               Result := (Result xor Interfaces.Unsigned_64
                            (Data (Data'First + Byte_Offset (Byte_Count (Row) * Layout.Stride + I))))
                 * 16#100000001B3#;
            end loop;
         end loop;
      end Take;
   begin
      for P in 1 .. Videolib.Pixel_Formats.Plane_Count (Frames.Info (F).Layout.Format) loop
         Frames.Read_Plane (F, P, Take'Access);
      end loop;
      return Result;
   end Hash;

   function Render_Hash (F : Frames.Frame) return Interfaces.Unsigned_64 is
      Image  : Imagelib.Image;
      Report : Videolib.Rendering.Render_Report;
      S      : Status_Code;
      Result : Interfaces.Unsigned_64 := 16#CBF29CE484222325#;
   begin
      Videolib.Rendering.Render (F, Image, Report, S);
      Check_Status (S, Ok, "render");
      for B of Image.Pixels loop
         Result := (Result xor Interfaces.Unsigned_64 (B)) * 16#100000001B3#;
      end loop;
      return Result;
   end Render_Hash;

   function Time_Of (F : Frames.Frame) return Tick is
      Info   : constant Frames.Frame_Info := Frames.Info (F);
      Result : Tick;
      S      : Status_Code;
   begin
      TS.Rescale (Info.PTS.Value, Info.Time_Base, TS.Nanoseconds, Result, S);
      return Result;
   end Time_Of;

   --  One presented frame.
   type Shown is record
      Clock : Tick := 0;
      Time  : Tick := 0;
      Hash  : Interfaces.Unsigned_64 := 0;
   end record;

   package Shown_Vectors is new Ada.Containers.Vectors (Positive, Shown);
   package Event_Vectors is new Ada.Containers.Vectors (Positive, Event);

   --  Read every queued event.
   procedure Collect (S : in out Session; Events : in out Event_Vectors.Vector) is
      E  : Event;
      St : Status_Code;
   begin
      loop
         Next_Event (S, E, St);
         exit when St /= Ok;
         Events.Append (E);
      end loop;
   end Collect;

   function Count (Events : Event_Vectors.Vector; Kind : Event_Kind) return Natural is
      N : Natural := 0;
   begin
      for E of Events loop
         if E.Kind = Kind then
            N := N + 1;
         end if;
      end loop;
      return N;
   end Count;

   --  In asynchronous mode, wait (in real time) until the worker has something for Poll, so that a test sees
   --  the same decisions as in synchronous mode; the synchronous mode decodes inside Poll.
   procedure Settle (S : Session) is
      use type Ada.Real_Time.Time;
      Limit : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (10);
   begin
      if not Has_Worker (S) then
         return;
      end if;
      while Buffer_Depth (S) = 0 and then State (S) in Playing | Buffering loop
         if Ada.Real_Time.Clock > Limit then
            Check (False, "the worker produced nothing for 10 s");
            return;
         end if;
         delay 0.000_2;
      end loop;
   end Settle;

   --  Poll once at the clock's time, recording a presented frame.
   procedure Poll_Once
     (S      : in out Session;
      C      : Manual_Clock;
      Trace  : in out Shown_Vectors.Vector;
      Events : in out Event_Vectors.Vector;
      Status : out Status_Code)
   is
      F : Frames.Frame;
   begin
      Settle (S);
      Poll (S, F, Status);
      if Status = Ok then
         Trace.Append (Shown'(Clock => C.Now, Time => Time_Of (F), Hash => Hash (F)));
         Check (Frames.Is_Null (Current (S)) = False and then Position (S) = TS.At_Tick (Time_Of (F)),
                "the polled frame is the presented one");
      end if;
      Collect (S, Events);
   end Poll_Once;

   --  Advance the clock by Step until Until_Clock, polling after each step; stop at the end.
   procedure Run_Until
     (S           : in out Session;
      C           : in out Manual_Clock;
      Until_Clock : Tick;
      Trace       : in out Shown_Vectors.Vector;
      Events      : in out Event_Vectors.Vector;
      Step        : Tick := Ms)
   is
      Status : Status_Code;
   begin
      while C.Now < Until_Clock loop
         loop
            Poll_Once (S, C, Trace, Events, Status);
            exit when Status /= Ok;
         end loop;
         exit when Status not in Would_Block | Ok;
         Advance (C, Step);
      end loop;
   end Run_Until;

   ------------------------------------------------------------------------------------------------------------
   --  Fixtures and the linear oracle

   function Raw_Stream (Frames : Positive := 10) return Byte_Array is
     (Videolib_Fixtures.Y4M_Stream (16, 16, "420jpeg", 25, 1, Frames));

   function MJPEG_File return Byte_Array is
     (Videolib_Fixtures.AVI.Build_Bytes
        ([1 => Videolib_Fixtures.AVI_Set.MJPEG_Stream (16, 16)], Videolib_Fixtures.AVI_Set.Pictures (5),
         (Index => Videolib_Fixtures.AVI.Relative_Idx1, others => <>)));

   function GIF_File
     (Looping : Videolib_Fixtures.GIF.Loop_Mode := Videolib_Fixtures.GIF.No_Loop;
      Count   : Natural := 0;
      Zero    : Boolean := False) return Byte_Array
   is
      A : Videolib_Fixtures.GIF.Animation := Videolib_Fixtures.GIF_Set.Keyframe_Animation;
   begin
      A.Looping := Looping;
      A.Loop_Count := Count;
      if Zero then
         for I in A.Images.First_Index .. A.Images.Last_Index loop
            A.Images (I).Delay_CS := 0;
         end loop;
      end if;
      return Videolib_Fixtures.GIF.Encode (A);
   end GIF_File;

   --  Matroska with two raw I420 video tracks; track 2's pictures are those of frame K + 50.
   function Two_Tracks return Byte_Array is
      use Videolib_Fixtures.Matroska;
      use Videolib_Fixtures.Matroska_Set;
      function Entry_Of (Number : Positive) return Videolib_Fixtures.Builder is
        (Element (Track_Entry_Id,
                  UInt (Track_Number_Id, U64 (Number)) & UInt (Track_UID_Id, U64 (Number))
                  & UInt (Track_Type_Id, 1) & Str (Codec_Id_Id, "V_UNCOMPRESSED")
                  & Element (Video_Id, UInt (Pixel_Width_Id, Raw_Width) & UInt (Pixel_Height_Id, Raw_Height)
                             & Bin (Colour_Space_Id, [16#49#, 16#34#, 16#32#, 16#30#]))));
      Blocks : Videolib_Fixtures.Builder := UInt (Timestamp_Id, 0);
   begin
      for K in 0 .. 5 loop
         Blocks := Blocks & Simple (1, 40 * K, Raw_Picture (K)) & Simple (2, 40 * K, Raw_Picture (K + 50));
      end loop;
      return Videolib_Fixtures.To_Array
        (Wrap ("matroska", Basic_Info & Element (Tracks_Id, Entry_Of (1) & Entry_Of (2))
               & Element (Cluster_Id, Blocks)));
   end Two_Tracks;

   --  Every frame of the default (or given) video track, decoded directly.
   function Linear (Data : Byte_Array; Id : Track_Id := No_Track) return Shown_Vectors.Vector is
      R       : Readers.Reader;
      D       : Videolib.Decoders.Decoder;
      P       : Videolib.Packets.Packet;
      F       : Frames.Frame;
      S       : Status_Code;
      Found   : Boolean;
      Options : Readers.Reader_Options := Readers.Default_Options;
      Result  : Shown_Vectors.Vector;
      procedure Take is
      begin
         loop
            Videolib.Decoders.Receive (D, F, S);
            exit when S /= Ok;
            Result.Append (Shown'(Clock => 0, Time => Time_Of (F), Hash => Hash (F)));
         end loop;
      end Take;
   begin
      if Id /= No_Track then
         Options.Tracks.Append (Id);
      end if;
      Readers.Open_Memory (R, Data, Options, Videolib.Limits.Default_Limits, S);
      Videolib.Decoders.Configure
        (D, Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found),
         Readers.Container (R), Videolib.Limits.Default_Limits, S, Workers => 1);
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         if Videolib.Packets.Info (P).Track = Videolib.Decoders.Track (D) then
            Videolib.Decoders.Submit (D, P, S);
            Take;
         end if;
      end loop;
      Videolib.Decoders.Drain (D, S);
      Take;
      return Result;
   end Linear;

   procedure Open
     (S       : in out Session;
      Data    : Byte_Array;
      C       : in out Manual_Clock;
      Options : Session_Options;
      Label   : String)
   is
      Status : Status_Code;
   begin
      Open_Memory (S, Data, Status, Options, Time => C'Unchecked_Access);
      Check_Status (Status, Ok, Label & ": open");
   end Open;

   ------------------------------------------------------------------------------------------------------------
   --  M10-01

   procedure Variable_Rate (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Times : constant Videolib.Testing.Fake_Codecs.Millisecond_Array := [0, 40, 100, 110, 300, 340];
   begin
      Videolib.Testing.Fake_Codecs.Install;
      for Mode of Both_Modes loop
         declare
            S      : Session;
            C      : aliased Manual_Clock;
            Trace  : Shown_Vectors.Vector;
            Events : Event_Vectors.Vector;
            Status : Status_Code;
            Tag    : constant String := Label (Mode);
         begin
            C.Set (1_000 * Ms);
            Open (S, Videolib.Testing.Fake_Codecs.Timed_File (Times), C,
                  (Default_Options with delta Mode => Mode, Video => 1), Tag);
            Play (S, Status);
            Check_Status (Status, Ok, Tag & ": play");
            Run_Until (S, C, 2_000 * Ms, Trace, Events);
            Check (State (S) = Ended, Tag & ": ended");
            Check (Natural (Trace.Length) = Times'Length, Tag & ": every frame, the last one after the drain");
            for K in Times'Range loop
               exit when K > Natural (Trace.Length);
               --  Presented exactly when due on a 1 ms grid: never early, never a step late.
               Check (Trace (K).Time = Tick (Times (K)) * Ms and then Trace (K).Clock = (1_000 + Tick (Times (K))) * Ms,
                      Tag & ": frame" & K'Image & " at its time");
            end loop;
            Check (Count (Events, Opened) = 1 and then Count (Events, Stream_Ended) = 1
                   and then Count (Events, Clock_Discontinuity) = 0, Tag & ": events");
            Check (Events.Last_Element.Kind = State_Change and then Events.Last_Element.State = Ended,
                   Tag & ": ended last");
            declare
               F : Frames.Frame;
            begin
               Poll (S, F, Status);
               Check_Status (Status, End_Of_Stream, Tag & ": stays ended");
            end;
            Close (S);
         end;
      end loop;
      Videolib.Testing.Fake_Codecs.Uninstall;
   end Variable_Rate;

   procedure Gaps_And_Due_Times (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      S      : Session;
      C      : aliased Manual_Clock;
      Trace  : Shown_Vectors.Vector;
      Events : Event_Vectors.Vector;
      Status : Status_Code;
      F      : Frames.Frame;
   begin
      Videolib.Testing.Fake_Codecs.Install;
      Open (S, Videolib.Testing.Fake_Codecs.Timed_File ([0, 40, 100, 110, 300, 340]), C,
            (Default_Options with delta Video => 1), "gaps");
      Check (Next_Due (S) = TS.Unknown, "nothing due before Play");
      Poll (S, F, Status);
      Check_Status (Status, Would_Block, "ready: nothing presented");
      Play (S, Status);
      Run_Until (S, C, 111 * Ms, Trace, Events);
      Check (Position (S) = TS.At_Tick (110 * Ms), "at 110 ms");
      Check (Next_Due (S) = TS.At_Tick (300 * Ms), "the next frame is due at 300 ms");
      --  In the gap the last frame stays presented.
      for Step in 1 .. 20 loop
         C.Advance (9 * Ms);
         Poll (S, F, Status);
         Check (Status = Would_Block and then Position (S) = TS.At_Tick (110 * Ms) and then C.Now < 300 * Ms,
                "held through the gap");
      end loop;
      C.Set (299 * Ms + 999_999);
      Poll (S, F, Status);
      Check_Status (Status, Would_Block, "a nanosecond early is early");
      C.Set (300 * Ms);
      Poll (S, F, Status);
      Check (Status = Ok and then Time_Of (F) = 300 * Ms, "due at 300 ms");
      Close (S);
      Videolib.Testing.Fake_Codecs.Uninstall;
   end Gaps_And_Due_Times;

   procedure Rate_And_Pause (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Times : constant Videolib.Testing.Fake_Codecs.Millisecond_Array := [0, 40, 100, 110, 300, 340];
   begin
      Videolib.Testing.Fake_Codecs.Install;
      for Mode of Both_Modes loop
         declare
            S      : Session;
            C      : aliased Manual_Clock;
            Trace  : Shown_Vectors.Vector;
            Events : Event_Vectors.Vector;
            Status : Status_Code;
            Tag    : constant String := Label (Mode);
         begin
            Open (S, Videolib.Testing.Fake_Codecs.Timed_File (Times), C,
                  (Default_Options with delta Mode => Mode, Video => 1), Tag);
            Play (S, Status);
            Run_Until (S, C, 50 * Ms, Trace, Events);
            --  Twice as fast from 50 ms (media 50 ms): 100 ms is due at 75 ms, 110 ms at 80 ms.
            Set_Rate (S, 2, 1, Status);
            Check_Status (Status, Ok, Tag & ": rate 2");
            Run_Until (S, C, 90 * Ms, Trace, Events);
            Check (Natural (Trace.Length) = 4 and then Trace (3).Clock = 75 * Ms and then Trace (4).Clock = 80 * Ms,
                   Tag & ": frames at the doubled rate");
            --  Paused at 90 ms (media 130 ms): nothing moves until Play.
            Pause (S, Status);
            Check_Status (Status, Ok, Tag & ": pause");
            Run_Until (S, C, 500 * Ms, Trace, Events);
            Check (Natural (Trace.Length) = 4 and then State (S) = Paused, Tag & ": nothing while paused");
            Play (S, Status);
            Check_Status (Status, Ok, Tag & ": resume");
            --  Media 300 ms is 170 ms after 130 ms: 85 ms of clock at rate 2.
            Run_Until (S, C, 600 * Ms, Trace, Events);
            Check (Natural (Trace.Length) >= 5 and then Trace (5).Clock = 585 * Ms, Tag & ": re-anchored on resume");
            Set_Rate (S, 1, 4, Status);
            Check_Status (Status, Ok, Tag & ": a quarter");
            --  From 600 ms (media 300 + 15 x 2 = 330 ms) to 340 ms: 10 ms of media take 40 ms.
            Run_Until (S, C, 700 * Ms, Trace, Events);
            Check (Natural (Trace.Length) = 6 and then Trace (6).Clock = 640 * Ms, Tag & ": a quarter of the speed");
            Set_Rate (S, 5, 1, Status);
            Check_Status (Status, Invalid_Argument, Tag & ": above 4");
            Set_Rate (S, 1, 5, Status);
            Check_Status (Status, Invalid_Argument, Tag & ": below 1/4");
            Close (S);
         end;
      end loop;
      Videolib.Testing.Fake_Codecs.Uninstall;
   end Rate_And_Pause;

   procedure Discontinuities (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Videolib.Testing.Fake_Codecs.Install;
      for Mode of Both_Modes loop
         declare
            S      : Session;
            C      : aliased Manual_Clock;
            Trace  : Shown_Vectors.Vector;
            Events : Event_Vectors.Vector;
            Status : Status_Code;
            Tag    : constant String := Label (Mode);
            Back   : Tick;
         begin
            --  Presentation times that jump back after 80 ms.
            Open (S, Videolib.Testing.Fake_Codecs.Timed_File ([0, 40, 80, 20, 60, 100]), C,
                  (Default_Options with delta Mode => Mode, Video => 1), Tag);
            Play (S, Status);
            Run_Until (S, C, 81 * Ms, Trace, Events);
            Check (Natural (Trace.Length) = 4 and then Trace (4).Time = 20 * Ms and then Trace (4).Clock = 80 * Ms,
                   Tag & ": the jump back is shown at once");
            Check (Count (Events, Clock_Discontinuity) = 1, Tag & ": timeline discontinuity reported");
            Run_Until (S, C, 125 * Ms, Trace, Events);
            Check (Natural (Trace.Length) = 5 and then Trace (5).Clock = 120 * Ms, Tag & ": re-anchored at 20 ms");
            --  The clock goes back 1 s: playback continues from the media time reached.
            C.Set (C.Now - 1_000 * Ms);
            Back := C.Now;
            Run_Until (S, C, C.Now + 50 * Ms, Trace, Events);
            Check (Count (Events, Clock_Discontinuity) = 2, Tag & ": clock discontinuity reported");
            Check (Natural (Trace.Length) = 6 and then Trace (6).Time = 100 * Ms, Tag & ": continues");
            --  Media 64 ms was reached at clock 124 ms; 100 ms is due 36 ms after the clock went back.
            Check (Trace (6).Clock = Back + 36 * Ms, Tag & ": without waiting for the old clock");
            Close (S);
         end;
      end loop;
      Videolib.Testing.Fake_Codecs.Uninstall;
   end Discontinuities;

   procedure Untimed_Frames (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      S      : Session;
      C      : aliased Manual_Clock;
      Events : Event_Vectors.Vector;
      Status : Status_Code;
      F      : Frames.Frame;
      Data   : constant Byte_Array := Videolib.Testing.Fake_Codecs.Delayed_File ('U');
   begin
      Videolib.Testing.Fake_Codecs.Install;
      --  Without a fallback rate frames without times are not scheduled.
      Open (S, Data, C, (Default_Options with delta Video => 1), "untimed");
      Play (S, Status);
      Poll (S, F, Status);
      Check (Status = Timestamp_Unavailable and then State (S) = Paused, "no scheduling without times");
      Step_Forward (S, F, Status);
      Check (Status = Ok and then not Frames.Is_Null (F), "stepping still delivers them");
      Close (S);
      --  With a fallback rate of 10 frames per second they are, from the index.
      Open (S, Data, C, (Default_Options with delta Video => 1, Fallback_Rate_Numerator => 10), "fallback");
      C.Set (0);
      Play (S, Status);
      declare
         Clocks : Shown_Vectors.Vector;
      begin
         while C.Now <= 1_000 * Ms loop
            Poll (S, F, Status);
            if Status = Ok then
               Clocks.Append (Shown'(Clock => C.Now, Time => 0, Hash => 0));
            end if;
            exit when Status not in Ok | Would_Block;
            C.Advance (Ms);
         end loop;
         Check (Natural (Clocks.Length) = 8, "eight frames");
         for K in 1 .. Natural (Clocks.Length) loop
            Check (Clocks (K).Clock = Tick (K - 1) * 100 * Ms, "frame" & K'Image & " at the fallback rate");
         end loop;
      end;
      Collect (S, Events);
      Close (S);
      Videolib.Testing.Fake_Codecs.Uninstall;
   end Untimed_Frames;

   ------------------------------------------------------------------------------------------------------------
   --  M10-02

   procedure Seek_Generations (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data : constant Byte_Array := Raw_Stream (25);
      List : constant Shown_Vectors.Vector := Linear (Data);
   begin
      for Mode of Both_Modes loop
         declare
            S      : Session;
            C      : aliased Manual_Clock;
            Trace  : Shown_Vectors.Vector;
            Events : Event_Vectors.Vector;
            Status : Status_Code;
            F      : Frames.Frame;
            Tag    : constant String := Label (Mode);
            G      : Generation_Number;
         begin
            Open (S, Data, C, (Default_Options with delta Mode => Mode, Ahead_Frames => 6), Tag);
            Play (S, Status);
            Run_Until (S, C, 81 * Ms, Trace, Events);
            --  Let the worker fill its queue with frames of the current position, then seek back.
            delay 0.02;
            G := Generation (S);
            Seek (S, 40 * Ms, Readers.Exact_At_Or_After, F, Status);
            Check (Status = Ok and then Time_Of (F) = 40 * Ms and then Hash (F) = List (2).Hash, Tag & ": seek");
            Check (Generation (S) > G and then State (S) = Playing, Tag & ": new generation, still playing");
            Collect (S, Events);
            Check (Count (Events, Seek_Done) = 1, Tag & ": seek event");
            Trace.Clear;
            Run_Until (S, C, C.Now + 2_000 * Ms, Trace, Events);
            --  Only frames of the new position, in order: nothing queued before the seek is shown.
            Check (Natural (Trace.Length) = 23, Tag & ": frames after the seek" & Trace.Length'Image);
            for K in 1 .. Natural (Trace.Length) loop
               exit when K + 2 > Natural (List.Length);
               Check (Trace (K).Time = List (K + 2).Time and then Trace (K).Hash = List (K + 2).Hash,
                      Tag & ": frame" & K'Image & " after the seek");
            end loop;
            Check (State (S) = Ended, Tag & ": ended");
            --  A seek from Ended returns to Paused.
            Seek (S, 400 * Ms, Readers.Nearest_Frame, F, Status);
            Check (Status = Ok and then State (S) = Paused and then Position (S) = TS.At_Tick (400 * Ms),
                   Tag & ": seek after the end");
            Seek (S, 10_000 * Ms, Readers.Exact_At_Or_After, F, Status);
            Check (Status = End_Of_Stream and then State (S) = Ended, Tag & ": seek beyond the end");
            Close (S);
         end;
      end loop;
   end Seek_Generations;

   procedure Paused_Steps (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data : constant Byte_Array := GIF_File;
      List : constant Shown_Vectors.Vector := Linear (Data);
   begin
      for Mode of Both_Modes loop
         declare
            S      : Session;
            C      : aliased Manual_Clock;
            Trace  : Shown_Vectors.Vector;
            Events : Event_Vectors.Vector;
            Status : Status_Code;
            F      : Frames.Frame;
            Tag    : constant String := Label (Mode);
         begin
            Open (S, Data, C, (Default_Options with delta Mode => Mode), Tag);
            Step_Forward (S, F, Status);
            Check_Status (Status, Invalid_State, Tag & ": stepping needs Paused");
            Play (S, Status);
            Run_Until (S, C, List (3).Time + 1, Trace, Events);
            Pause (S, Status);
            Check (Position (S) = TS.At_Tick (List (3).Time), Tag & ": paused on frame 3");
            Step_Forward (S, F, Status);
            Check (Status = Ok and then Hash (F) = List (4).Hash, Tag & ": step forward");
            Step_Forward (S, F, Status);
            Check (Status = Ok and then Hash (F) = List (5).Hash, Tag & ": step forward again");
            --  Back across the sync point at frame 4 (index 3) to frame 3, which needs the replay from frame 1.
            Step_Backward (S, F, Status);
            Check (Status = Ok and then Hash (F) = List (4).Hash, Tag & ": step back");
            Step_Backward (S, F, Status);
            Check (Status = Ok and then Hash (F) = List (3).Hash and then Position (S) = TS.At_Tick (List (3).Time),
                   Tag & ": step back across the sync point");
            Step_Backward (S, F, Status);
            Step_Backward (S, F, Status);
            Check (Status = Ok and then Hash (F) = List (1).Hash, Tag & ": back to the first frame");
            Step_Backward (S, F, Status);
            Check (Status = End_Of_Stream and then Position (S) = TS.At_Tick (List (1).Time)
                   and then State (S) = Paused,
                   Tag & ": nothing before the first frame");
            Step_Forward (S, F, Status);
            Check (Status = Ok and then Hash (F) = List (2).Hash, Tag & ": forward after the refusal");
            for K in 3 .. Natural (List.Length) loop
               Step_Forward (S, F, Status);
            end loop;
            Step_Forward (S, F, Status);
            Check (Status = End_Of_Stream and then State (S) = Paused, Tag & ": step at the end");
            Close (S);
         end;
      end loop;
   end Paused_Steps;

   procedure Track_Switch (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data   : constant Byte_Array := Two_Tracks;
      First  : constant Shown_Vectors.Vector := Linear (Data, 1);
      Second : constant Shown_Vectors.Vector := Linear (Data, 2);
   begin
      for Mode of Both_Modes loop
         declare
            S      : Session;
            C      : aliased Manual_Clock;
            Trace  : Shown_Vectors.Vector;
            Events : Event_Vectors.Vector;
            Status : Status_Code;
            Tag    : constant String := Label (Mode);
         begin
            Open (S, Data, C, (Default_Options with delta Mode => Mode), Tag);
            Check (Video_Track (S) = 1, Tag & ": default track");
            Play (S, Status);
            Run_Until (S, C, 81 * Ms, Trace, Events);
            Check (Natural (Trace.Length) = 3 and then Trace (3).Hash = First (3).Hash, Tag & ": track 1");
            Select_Video (S, 2, Status);
            Check_Status (Status, Ok, Tag & ": switch");
            Collect (S, Events);
            Check (Count (Events, Track_Change) = 1 and then Video_Track (S) = 2, Tag & ": track change event");
            Check (Position (S) = TS.At_Tick (80 * Ms) and then Hash (Current (S)) = Second (3).Hash,
                   Tag & ": the new track at the same position");
            Trace.Clear;
            Run_Until (S, C, 400 * Ms, Trace, Events);
            Check (Natural (Trace.Length) = 3, Tag & ": the rest of track 2");
            for K in 1 .. Natural (Trace.Length) loop
               Check (Trace (K).Hash = Second (K + 3).Hash, Tag & ": track 2 frame" & K'Image);
            end loop;
            Select_Video (S, 3, Status);
            Check_Status (Status, Invalid_Argument, Tag & ": no track 3");
            Close (S);
         end;
      end loop;
   end Track_Switch;

   --  A variant of the codec that only the video data shows is refused by Open; anything else about the
   --  first frame, and later frames, is reported when its turn comes.
   procedure First_Frame_Check (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      Good : constant Byte_Array := Videolib_Fixtures.JPEG.Picture (16, 16, 0);

      type Picture_Kind is (Whole, Field, Damaged);
      type Picture_Kinds is array (Positive range <>) of Picture_Kind;

      function File (Pictures : Picture_Kinds) return Byte_Array is
         use Videolib_Fixtures.AVI;
         Chunks : Chunk_Vectors.Vector;
      begin
         for Kind of Pictures loop
            Chunks.Append
              (Chunk'(Stream => 0,
                      Data   => (case Kind is
                                    when Whole   => From (Good),
                                    when Field   => From (Videolib_Fixtures.JPEG.With_AVI1 (Good, 1)),
                                    when Damaged => From (Byte_Array'(1 .. 64 => 16#5A#))),
                      Key    => True));
         end loop;
         return Build_Bytes
           ([1 => Videolib_Fixtures.AVI_Set.MJPEG_Stream (16, 16)], Chunks, (Index => Relative_Idx1, others => <>));
      end File;

      --  VP8 whose first frame has a reserved bitstream version, after the IVF headers of 32 and 12 bytes.
      function Reserved_Version return Byte_Array is
         Result : Byte_Array := Videolib_Fixtures.VP8.IVF_File (Videolib_Fixtures.VP8.References, 16, 16);
         First  : constant Ada.Streams.Stream_Element_Offset := Result'First + 44;
      begin
         Result (First) := Result (First) or 2#1000#;
         return Result;
      end Reserved_Version;

      procedure Refused (Data : Byte_Array; Want : Status_Code; Options : Session_Options; Label : String) is
         S      : Session;
         C      : aliased Manual_Clock;
         Status : Status_Code;
         E      : Event;
         Live   : Byte_Count;
         Peak   : Byte_Count;
      begin
         Open_Memory (S, Data, Status, Options, Time => C'Unchecked_Access);
         Check_Status (Status, Want, Label & ": refused");
         Check (State (S) = Closed and then Tasks (S) = 0 and then not Has_Worker (S), Label & ": closed");
         Accounting (S, Live, Peak);
         Check (Live = 0, Label & ": nothing held");
         Next_Event (S, E, Status);
         Check_Status (Status, Would_Block, Label & ": no events");
         --  The same session opens other media.
         Open (S, File ([Whole]), C, Options, Label & ": again");
         Close (S);
      end Refused;

      --  Open succeeds, Before frames are presented, and then the session fails with Want.
      procedure Fails_Later
        (Data : Byte_Array; Before : Natural; Want : Status_Code; Options : Session_Options; Label : String)
      is
         S      : Session;
         C      : aliased Manual_Clock;
         Trace  : Shown_Vectors.Vector;
         Events : Event_Vectors.Vector;
         Status : Status_Code;
      begin
         Open (S, Data, C, Options, Label);
         Check (State (S) = Ready and then Frames.Is_Null (Current (S)) and then Counters (S).Decoded = 0,
                Label & ": ready, nothing presented");
         Play (S, Status);
         Run_Until (S, C, 1_000 * Ms, Trace, Events);
         Check (Natural (Trace.Length) = Before, Label & ": frames before the failure" & Trace.Length'Image);
         Check (State (S) = Failed, Label & ": failed");
         Check_Status (Failure (S), Want, Label & ": the reason");
         Close (S);
      end Fails_Later;
   begin
      for Mode of Both_Modes loop
         for Workers in 1 .. 3 loop
            declare
               Options : constant Session_Options :=
                 (Default_Options with delta Mode => Mode, Decode_Workers => Workers);
               Tag     : constant String := Label (Mode) & Workers'Image;
            begin
               Refused (File ([Field, Whole]), Unsupported_Feature, Options, Tag & " field first");
               Refused (Reserved_Version, Unsupported_Profile, Options, Tag & " VP8 version");
               Fails_Later (File ([Whole, Whole, Field]), 2, Unsupported_Feature, Options, Tag & " field third");
               Fails_Later (File ([Damaged, Field]), 0, Malformed, Options, Tag & " damaged first");
            end;
         end loop;
      end loop;
   end First_Frame_Check;

   --  The frame Open decoded is presented once, whatever is done before the first Poll.
   procedure Commands_Before_First_Poll (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      type Action is (Nothing, Stop_It, Other_Track, Refused_Track);
      Data   : constant Byte_Array := Two_Tracks;
      First  : constant Shown_Vectors.Vector := Linear (Data, 1);
      Second : constant Shown_Vectors.Vector := Linear (Data, 2);
   begin
      for Mode of Both_Modes loop
         for Act in Action loop
            declare
               S      : Session;
               C      : aliased Manual_Clock;
               Trace  : Shown_Vectors.Vector;
               Events : Event_Vectors.Vector;
               Status : Status_Code;
               Tag    : constant String := Label (Mode) & " " & Act'Image;
               Want   : constant Shown_Vectors.Vector := (if Act = Other_Track then Second else First);
            begin
               Open (S, Data, C, (Default_Options with delta Mode => Mode), Tag);
               case Act is
                  when Nothing =>
                     null;
                  when Stop_It =>
                     Stop (S, Status);
                     Check_Status (Status, Ok, Tag);
                  when Other_Track =>
                     Select_Video (S, 2, Status);
                     Check_Status (Status, Ok, Tag);
                     Check (Position (S) = TS.At_Tick (0) and then Hash (Current (S)) = Second (1).Hash,
                            Tag & ": the new track starts at its beginning");
                     Trace.Append (Second (1));
                  when Refused_Track =>
                     Select_Video (S, 3, Status);
                     Check_Status (Status, Invalid_Argument, Tag);
               end case;
               Play (S, Status);
               Check_Status (Status, Ok, Tag & ": play");
               Run_Until (S, C, 1_000 * Ms, Trace, Events);
               Check (State (S) = Ended and then Trace.Length = Want.Length, Tag & ": every frame once");
               for K in 1 .. Natural'Min (Natural (Trace.Length), Natural (Want.Length)) loop
                  Check (Trace (K).Hash = Want (K).Hash and then Trace (K).Time = Want (K).Time,
                         Tag & ": frame" & K'Image);
               end loop;
               if Act = Nothing then
                  Check (Counters (S).Decoded = Natural_64 (Want.Length), Tag & ": none decoded twice");
               end if;
               Close (S);
            end;
         end loop;
      end loop;
   end Commands_Before_First_Poll;

   procedure Looping (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Once : constant Natural := Natural (Linear (GIF_File).Length);

      procedure Run (Data : Byte_Array; Options : Session_Options; Shows, Loops : Natural; Tag : String) is
         S      : Session;
         C      : aliased Manual_Clock;
         Trace  : Shown_Vectors.Vector;
         Events : Event_Vectors.Vector;
         Status : Status_Code;
      begin
         Open (S, Data, C, Options, Tag);
         Play (S, Status);
         Run_Until (S, C, 60_000 * Ms, Trace, Events, Step => 10 * Ms);
         Check (State (S) = Ended, Tag & ": ended");
         Check (Natural (Trace.Length) = Shows, Tag & ": frames shown" & Trace.Length'Image);
         Check (Count (Events, Loop_Restart) = Loops and then Counters (S).Loops = Natural_64 (Loops),
                Tag & ": repetitions");
         Check (Count (Events, Clock_Discontinuity) = 0, Tag & ": a repetition is not a discontinuity");
         for K in 2 .. Natural (Trace.Length) loop
            Check (Trace (K).Clock >= Trace (K - 1).Clock, Tag & ": in clock order");
         end loop;
         Close (S);
      end Run;
   begin
      for Mode of Both_Modes loop
         declare
            Base : constant Session_Options := (Default_Options with delta Mode => Mode);
            Tag  : constant String := Label (Mode);
         begin
            Run (GIF_File (Videolib_Fixtures.GIF.Forever_Loop), Base, Once, 0, Tag & " no loop by default");
            Run (GIF_File, (Base with delta Looping => Loop_Times, Loop_Count => 2), 3 * Once, 2, Tag & " twice more");
            Run (GIF_File (Videolib_Fixtures.GIF.Count_Loop, 1), (Base with delta Looping => Loop_As_Signalled),
                 2 * Once, 1, Tag & " as signalled");
            Run (GIF_File (Videolib_Fixtures.GIF.Forever_Loop, Zero => True), (Base with delta Looping => Loop_Forever),
                 Once, 0, Tag & " zero duration never loops");
         end;
      end loop;
      --  Endless repetition, stopped by the caller.
      declare
         S      : Session;
         C      : aliased Manual_Clock;
         Trace  : Shown_Vectors.Vector;
         Events : Event_Vectors.Vector;
         Status : Status_Code;
      begin
         Open (S, GIF_File (Videolib_Fixtures.GIF.Forever_Loop), C,
               (Default_Options with delta Looping => Loop_As_Signalled), "forever");
         Play (S, Status);
         Run_Until (S, C, 5_000 * Ms, Trace, Events, Step => 10 * Ms);
         Check (Counters (S).Loops >= 3 and then State (S) = Playing, "endless as signalled");
         Stop (S, Status);
         Check (Status = Ok and then State (S) = Stopped, "stopped");
         Play (S, Status);
         Trace.Clear;
         Run_Until (S, C, C.Now + 1, Trace, Events);
         Check (Natural (Trace.Length) = 1 and then Trace (1).Time = 0, "play after stop starts at the first frame");
         Close (S);
      end;
   end Looping;

   ------------------------------------------------------------------------------------------------------------
   --  M10-03

   procedure Saturation (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data   : constant Byte_Array := Raw_Stream (30);
      List   : constant Shown_Vectors.Vector := Linear (Data);
      S      : Session;
      C      : aliased Manual_Clock;
      Trace  : Shown_Vectors.Vector;
      Events : Event_Vectors.Vector;
      Status : Status_Code;
   begin
      Open (S, Data, C, (Default_Options with delta Mode => Asynchronous, Ahead_Frames => 2), "saturation");
      Check (Has_Worker (S), "a worker");
      Play (S, Status);
      delay 0.05;
      Check (Buffer_Depth (S) <= 2, "the queue is bounded:" & Buffer_Depth (S)'Image);
      Check (Buffer_Depth (S) = 2, "and full");
      Run_Until (S, C, 2_000 * Ms, Trace, Events);
      Check (Natural (Trace.Length) = 30, "every frame through the bounded queue");
      for K in 1 .. Natural'Min (30, Natural (Trace.Length)) loop
         Check (Trace (K).Hash = List (K).Hash, "frame" & K'Image);
      end loop;
      Close (S);

      --  Without waiting for the worker, the clock runs on while it decodes: frames may come late (the
      --  timeline then resumes from them), never early, and never out of order.
      for Round in 1 .. 5 loop
         declare
            Late   : Session;
            Clock  : aliased Manual_Clock;
            F      : Frames.Frame;
            Shift  : Tick := 0;
            Shown  : Natural := 0;
         begin
            Open (Late, Data, Clock, (Default_Options with delta Mode => Asynchronous, Ahead_Frames => 1), "late");
            Play (Late, Status);
            while Clock.Now < 10_000 * Ms loop
               Poll (Late, F, Status);
               if Status = Ok then
                  Shown := Shown + 1;
                  Check (Time_Of (F) = List (Shown).Time, "in order");
                  Check (Clock.Now - Time_Of (F) >= Shift, "never earlier than its slot");
                  Shift := Clock.Now - Time_Of (F);
               elsif Status = Would_Block then
                  Clock.Advance (Ms / 4);
                  --  Give way, or a busy machine reaches the end of the clock before the worker ran.
                  delay 0.000_1;
               else
                  exit;
               end if;
            end loop;
            Check (Shown = 30 and then State (Late) = Ended, "every frame, late or not");
            Collect (Late, Events);
            Close (Late);
         end;
      end loop;
   end Saturation;

   --  A caller that stops its clock while the session is Buffering reaches the end, also when the worker reports
   --  the end of the stream only after the last frame was shown.
   procedure End_While_Buffering (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Ada.Real_Time.Time;
      Data : constant Byte_Array := Videolib_Fixtures.Y4M_Stream (4, 2, "420jpeg", 25, 1, 3);
   begin
      for Round in 1 .. 1_000 loop
         declare
            S        : Session;
            C        : aliased Manual_Clock;
            F        : Frames.Frame;
            Status   : Status_Code;
            Shown    : Natural := 0;
            Give_Up  : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (10);
            Hung     : Boolean := False;
         begin
            Open (S, Data, C, (Default_Options with delta Mode => Asynchronous), "end while buffering");
            Play (S, Status);
            loop
               Poll (S, F, Status);
               if Status = Ok then
                  Shown := Shown + 1;
               elsif Status /= Would_Block then
                  exit;
               elsif State (S) = Buffering then
                  Hung := Ada.Real_Time.Clock > Give_Up;
                  exit when Hung;
                  delay 0.0;
               else
                  C.Advance (20 * Ms);
               end if;
            end loop;
            Check (not Hung, "round" & Round'Image & ": Buffering for ever after" & Shown'Image & " frames");
            Check (Hung or else (Shown = 3 and then Status = End_Of_Stream and then State (S) = Ended),
                   "round" & Round'Image & ": every frame, then the end");
            Close (S);
            exit when Hung;
         end;
      end loop;
   end End_While_Buffering;

   procedure Timed_Close (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Ada.Real_Time.Time;
      use type Ada.Real_Time.Time_Span;
      Data : constant Byte_Array := Videolib_Fixtures.Y4M_Stream (320, 240, "420jpeg", 25, 1, 60);
   begin
      for Wait in 0 .. 3 loop
         declare
            S      : Session;
            C      : aliased Manual_Clock;
            Status : Status_Code;
            Start  : Ada.Real_Time.Time;
         begin
            Open (S, Data, C, (Default_Options with delta Mode => Asynchronous, Ahead_Frames => 8), "close");
            Play (S, Status);
            delay Duration (Wait) * 0.003;
            Start := Ada.Real_Time.Clock;
            Close (S);
            Check (Ada.Real_Time.Clock - Start < Ada.Real_Time.Milliseconds (1_000),
                   "close joins the worker promptly" & Wait'Image);
            Check (State (S) = Closed and then not Has_Worker (S), "closed");
            Close (S);
            Check (State (S) = Closed, "close is idempotent");
         end;
      end loop;
   end Timed_Close;

   procedure Thousand_Cycles (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data   : constant Byte_Array := Raw_Stream (4);
      Live, Peak : Byte_Count;
      Bad    : Natural := 0;
   begin
      for Cycle in 1 .. 1_000 loop
         declare
            S      : Session;
            C      : aliased Manual_Clock;
            Status : Status_Code;
            F      : Frames.Frame;
            Mode   : constant Execution_Mode := (if Cycle mod 2 = 0 then Synchronous else Asynchronous);
         begin
            Open_Memory (S, Data, Status, (Default_Options with delta Mode => Mode, Ahead_Frames => 2),
                         Time => C'Unchecked_Access);
            Play (S, Status);
            Settle (S);
            Poll (S, F, Status);
            if Status /= Ok or else Time_Of (F) /= 0 then
               Bad := Bad + 1;
            end if;
            Seek (S, Tick (Cycle mod 4) * 40 * Ms, Readers.Exact_At_Or_After, F, Status);
            if Status /= Ok or else Time_Of (F) /= Tick (Cycle mod 4) * 40 * Ms then
               Bad := Bad + 1;
            end if;
            Frames.Release (F);
            if Cycle mod 3 = 0 then
               Pause (S, Status);
            end if;
            Close (S);
            Accounting (S, Live, Peak);
            if Live /= 0 then
               Bad := Bad + 1;
            end if;
         end;
      end loop;
      Check (Bad = 0, "1000 open, play, seek, close cycles:" & Bad'Image & " faults");
   end Thousand_Cycles;

   procedure Retained_After_Close (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data : constant Byte_Array := Raw_Stream (6);
      List : constant Shown_Vectors.Vector := Linear (Data);
   begin
      for Mode of Both_Modes loop
         declare
            S      : Session;
            C      : aliased Manual_Clock;
            Status : Status_Code;
            Kept   : Frames.Frame;
            Live, Peak : Byte_Count;
         begin
            Open (S, Data, C, (Default_Options with delta Mode => Mode, Ahead_Frames => 4), Label (Mode));
            Play (S, Status);
            Settle (S);
            Poll (S, Kept, Status);
            Check (Status = Ok, Label (Mode) & ": a frame");
            Close (S);
            Accounting (S, Live, Peak);
            Check (Live > 0, Label (Mode) & ": the kept frame stays charged");
            Check (Hash (Kept) = List (1).Hash, Label (Mode) & ": and valid after Close");
            Frames.Release (Kept);
            Accounting (S, Live, Peak);
            Check (Live = 0, Label (Mode) & ": nothing charged once released");
         end;
      end loop;
   end Retained_After_Close;

   ------------------------------------------------------------------------------------------------------------
   --  M10-04

   --  A fixed script: play, seek, pause, steps, resume to the end. Returns the presented frames and events.
   procedure Script
     (Data    : Byte_Array;
      Mode    : Execution_Mode;
      Drop    : Drop_Policy;
      Step    : Tick;
      Trace   : out Shown_Vectors.Vector;
      Events  : out Event_Vectors.Vector;
      Stats   : out Statistics;
      Video   : Track_Id := No_Track)
   is
      S      : Session;
      C      : aliased Manual_Clock;
      Status : Status_Code;
      F      : Frames.Frame;

      procedure Record_Frame is
      begin
         if Status = Ok then
            Trace.Append (Shown'(Clock => C.Now, Time => Time_Of (F), Hash => Hash (F)));
         end if;
         Collect (S, Events);
      end Record_Frame;
   begin
      Trace.Clear;
      Events.Clear;
      Open (S, Data, C, (Default_Options with delta Mode => Mode, Drop => Drop, Video => Video), Label (Mode));
      Play (S, Status);
      Run_Until (S, C, 100 * Ms, Trace, Events, Step);
      Seek (S, 40 * Ms, Readers.Exact_At_Or_After, F, Status);
      Record_Frame;
      Run_Until (S, C, 150 * Ms, Trace, Events, Step);
      Pause (S, Status);
      Step_Forward (S, F, Status);
      Record_Frame;
      Step_Forward (S, F, Status);
      Record_Frame;
      Step_Backward (S, F, Status);
      Record_Frame;
      Play (S, Status);
      Run_Until (S, C, 10_000 * Ms, Trace, Events, Step);
      Stats := Counters (S);
      Close (S);
   end Script;

   procedure Same_In_Both_Modes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Compare (Data : Byte_Array; Tag : String; Video : Track_Id := No_Track) is
         Trace_1, Trace_2   : Shown_Vectors.Vector;
         Events_1, Events_2 : Event_Vectors.Vector;
         Stats_1, Stats_2   : Statistics;
      begin
         Script (Data, Synchronous, Show_Late, Ms, Trace_1, Events_1, Stats_1, Video);
         Script (Data, Asynchronous, Show_Late, Ms, Trace_2, Events_2, Stats_2, Video);
         Check (not Trace_1.Is_Empty and then Shown_Vectors."=" (Trace_1, Trace_2),
                Tag & ": the same frames, hashes and presentation clocks" & Trace_1.Length'Image
                & Trace_2.Length'Image);
         Check (Event_Vectors."=" (Events_1, Events_2), Tag & ": the same events" & Events_1.Length'Image
                & Events_2.Length'Image);
         Check (Stats_1 = Stats_2 and then Stats_1.Dropped = 0, Tag & ": the same counters, nothing dropped");
      end Compare;
   begin
      Compare (Raw_Stream (12), "y4m");
      Compare (GIF_File, "gif");
      Compare (MJPEG_File, "mjpeg");
      Videolib.Testing.Fake_Codecs.Install;
      Compare (Videolib.Testing.Fake_Codecs.Timed_File ([0, 40, 80, 120, 160, 200, 240, 280, 320]), "delayed", 1);
      Videolib.Testing.Fake_Codecs.Uninstall;
   end Same_In_Both_Modes;

   procedure Late_Drop (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data  : constant Byte_Array := Raw_Stream (25);
      List  : constant Shown_Vectors.Vector := Linear (Data);
   begin
      for Mode of Both_Modes loop
         declare
            Trace  : Shown_Vectors.Vector;
            Events : Event_Vectors.Vector;
            Stats  : Statistics;
            Tag    : constant String := Label (Mode);
            All_Shown : Shown_Vectors.Vector;
            Next      : Positive := 1;
         begin
            --  The clock jumps 100 ms at a time: frames 40 ms apart are late.
            Script (Data, Mode, Show_Late, 100 * Ms, All_Shown, Events, Stats);
            Check (Stats.Dropped = 0 and then Count (Events, Frame_Dropped) = 0, Tag & ": nothing dropped by default");
            Script (Data, Mode, Drop_Late, 100 * Ms, Trace, Events, Stats);
            Check (Stats.Dropped > 0 and then Count (Events, Frame_Dropped) > 0, Tag & ": late frames dropped");
            Check (Stats.Decoded >= Natural_64 (List.Length), Tag & ": every frame still decoded");
            Check (Natural (Trace.Length) < Natural (All_Shown.Length), Tag & ": fewer displays");
            --  What is shown is what Show_Late shows, in the same order, minus the drops.
            for E of Trace loop
               while Next <= Natural (All_Shown.Length)
                 and then (All_Shown (Next).Time /= E.Time or else All_Shown (Next).Hash /= E.Hash)
               loop
                  Next := Next + 1;
               end loop;
               Check (Next <= Natural (All_Shown.Length), Tag & ": shown in order");
               Next := Next + 1;
            end loop;
         end;
      end loop;
   end Late_Drop;

   ------------------------------------------------------------------------------------------------------------
   --  M10-05

   procedure End_To_End (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Play_Through (Data : Byte_Array; Tag : String) is
         R      : Readers.Reader;
         D      : Videolib.Decoders.Decoder;
         P      : Videolib.Packets.Packet;
         F      : Frames.Frame;
         St     : Status_Code;
         Found  : Boolean;
         Want   : Shown_Vectors.Vector;
         procedure Take is
         begin
            loop
               Videolib.Decoders.Receive (D, F, St);
               exit when St /= Ok;
               Want.Append (Shown'(Clock => 0, Time => Time_Of (F), Hash => Render_Hash (F)));
            end loop;
         end Take;
      begin
         Readers.Open_Memory (R, Data, Readers.Default_Options, Videolib.Limits.Default_Limits, St);
         Videolib.Decoders.Configure
           (D, Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found),
            Readers.Container (R), Videolib.Limits.Default_Limits, St, Workers => 1);
         loop
            Readers.Next_Packet (R, P, St);
            exit when St /= Ok;
            if Videolib.Packets.Info (P).Track = Videolib.Decoders.Track (D) then
               Videolib.Decoders.Submit (D, P, St);
               Take;
            end if;
         end loop;
         Videolib.Decoders.Drain (D, St);
         Take;
         for Mode of Both_Modes loop
            declare
               S      : Session;
               C      : aliased Manual_Clock;
               Status : Status_Code;
               Got    : Shown_Vectors.Vector;
               Events : Event_Vectors.Vector;
            begin
               Open (S, Data, C, (Default_Options with delta Mode => Mode), Tag);
               Play (S, Status);
               while C.Now < 30_000 * Ms loop
                  Settle (S);
                  Poll (S, F, Status);
                  if Status = Ok then
                     Got.Append (Shown'(Clock => C.Now, Time => Time_Of (F), Hash => Render_Hash (F)));
                  else
                     exit when Status /= Would_Block;
                     C.Advance (Ms);
                  end if;
               end loop;
               Collect (S, Events);
               Check (Status = End_Of_Stream, Tag & " " & Label (Mode) & ": played to the end");
               Check (Natural (Got.Length) = Natural (Want.Length), Tag & " " & Label (Mode) & ": every frame");
               for K in 1 .. Natural'Min (Natural (Got.Length), Natural (Want.Length)) loop
                  Check (Got (K).Time = Want (K).Time and then Got (K).Hash = Want (K).Hash
                         and then Got (K).Clock = Want (K).Time - Want (1).Time,
                         Tag & " " & Label (Mode) & ": rendered frame" & K'Image & " at its time");
               end loop;
               Close (S);
            end;
         end loop;
      end Play_Through;
   begin
      Play_Through (Raw_Stream, "y4m");
      Play_Through (Videolib_Fixtures.AVI_Set.RGB24_Bottom_Up, "avi raw");
      Play_Through (MJPEG_File, "avi mjpeg");
      Play_Through (GIF_File, "gif");
      Play_Through (Videolib_Fixtures.To_Array (Videolib_Fixtures.Matroska_Set.Raw_Laced.File), "matroska raw");
      Play_Through (Videolib_Fixtures.AVI_Set.MJPEG_With_Audio, "avi mjpeg with audio");
      --  Audio is reported as not decoded.
      declare
         S      : Session;
         Status : Status_Code;
         Events : Event_Vectors.Vector;
      begin
         Open_Memory (S, Videolib_Fixtures.AVI_Set.MJPEG_With_Audio, Status);
         Collect (S, Events);
         Check (Audio_Not_Decoded (S) and then Count (Events, Audio_Not_Decoded) = 1, "audio not decoded");
         Close (S);
      end;
      --  MP4 is claimed only with the codecs that are decoded (M7); AVC in MP4 when it is built in.
      Check (Videolib.Capabilities.Is_Supported (MP4, AVC) = Build_Options.Patented, "MP4 AVC claim");
      Check (Videolib.Capabilities.Feature_Support (Videolib.Capabilities.Synchronous_Playback)
             = Videolib.Capabilities.Verified, "synchronous playback");
      Check (Videolib.Capabilities.Feature_Support (Videolib.Capabilities.Asynchronous_Playback)
             = Videolib.Capabilities.Verified, "asynchronous playback");
      --  An input without a decodable video track is refused at Open.
      declare
         S      : Session;
         Status : Status_Code;
         --  An IVF file whose FourCC names no known codec.
         Data   : Byte_Array := Videolib_Fixtures.VP8.IVF_File (Videolib_Fixtures.VP8.Plain, 32, 16);
      begin
         Data (Data'First + 10) := Character'Pos ('X');
         Open_Memory (S, Data, Status);
         Check_Status (Status, Unsupported_Codec, "an unknown FourCC is not decodable");
         Check (State (S) = Closed, "nothing open");
      end;
   end End_To_End;

   procedure Wrong_States (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      S      : Session;
      C      : aliased Manual_Clock;
      Status : Status_Code;
      F      : Frames.Frame;
   begin
      Play (S, Status);
      Check_Status (Status, Invalid_State, "play when closed");
      Poll (S, F, Status);
      Check_Status (Status, Invalid_State, "poll when closed");
      Open (S, Raw_Stream, C, Default_Options, "states");
      Open_Memory (S, Raw_Stream, Status);
      Check_Status (Status, Invalid_State, "open twice");
      Pause (S, Status);
      Check_Status (Status, Invalid_State, "pause when ready");
      Step_Backward (S, F, Status);
      Check_Status (Status, Invalid_State, "step when ready");
      Play (S, Status);
      Play (S, Status);
      Check_Status (Status, Invalid_State, "play when playing");
      Close (S);
      Open_Memory (S, Raw_Stream, Status, (Default_Options with delta Looping => Loop_Times));
      Check_Status (Status, Invalid_Argument, "loop count zero");
      Open_Memory (S, Raw_Stream, Status, (Default_Options with delta Ahead_Frames => 65));
      Check_Status (Status, Invalid_Argument, "too many frames ahead");
      --  Essential events are not lost: with Max_Events 1 a command waits for the caller to read them.
      Open_Memory (S, Raw_Stream, Status, Bounds => (Videolib.Limits.Default_Limits with delta Max_Events => 1),
                   Time => C'Unchecked_Access);
      Play (S, Status);
      Check_Status (Status, Need_Output, "event queue full");
      declare
         Events : Event_Vectors.Vector;
      begin
         Collect (S, Events);
         Check (Natural (Events.Length) = 1 and then Events (1).Kind = Opened, "the queued event");
      end;
      Play (S, Status);
      Check_Status (Status, Ok, "play after reading events");
      Close (S);
   end Wrong_States;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Variable_Rate'Access, "M10-01 variable frame rate on a fake clock, drain at the end");
      Register_Routine (T, Gaps_And_Due_Times'Access, "M10-01 gaps hold the last frame; no early frame");
      Register_Routine (T, Rate_And_Pause'Access, "M10-01 rate changes, pause and resume");
      Register_Routine (T, Discontinuities'Access, "M10-01 timeline and clock discontinuities");
      Register_Routine (T, Untimed_Frames'Access, "M10-01 frames without times: no scheduling, or a fallback rate");
      Register_Routine (T, Seek_Generations'Access, "M10-02 seek, generations and no stale frames");
      Register_Routine (T, Paused_Steps'Access, "M10-02 paused steps in both directions");
      Register_Routine (T, Track_Switch'Access, "M10-02 video track switch at the current position");
      Register_Routine (T, First_Frame_Check'Access,
                        "M10-05 an unsupported variant seen only in the first frame is refused by Open");
      Register_Routine (T, Commands_Before_First_Poll'Access,
                        "M10-02 commands before the first Poll lose no frame");
      Register_Routine (T, Looping'Access, "M10-02 loop and no-loop, signalled repetition, zero duration");
      Register_Routine (T, Saturation'Access, "M10-03 bounded queue saturation");
      Register_Routine (T, End_While_Buffering'Access,
                        "M10-03 the end is reached when the clock stops while Buffering");
      Register_Routine (T, Timed_Close'Access, "M10-03 close cancels and joins the worker promptly");
      Register_Routine (T, Thousand_Cycles'Access, "M10-03 1000 open, seek and close cycles without leaks");
      Register_Routine (T, Retained_After_Close'Access, "M10-03 a caller keeps its frame after Close");
      Register_Routine (T, Same_In_Both_Modes'Access, "M10-04 identical frames and events in both modes");
      Register_Routine (T, Late_Drop'Access, "M10-04 late display drop only on request");
      Register_Routine (T, End_To_End'Access, "M10-05 raw, AVI MJPEG, GIF and Matroska played and rendered");
      Register_Routine (T, Wrong_States'Access, "M10-05 commands in wrong states and event backpressure");
   end Register_Tests;

end Videolib.Testing.Test_Playback;
