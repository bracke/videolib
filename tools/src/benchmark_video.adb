with Ada.Calendar.Formatting;
with Ada.Command_Line;
with Ada.Containers.Generic_Array_Sort;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Real_Time;
with Ada.Streams;
with Ada.Strings.Fixed;
with Ada.Strings.Maps;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with GNAT.Compiler_Version;
with System.Multiprocessors;
with Project_Tools.Files;
with Project_Tools.Processes;
with Videolib;
with Videolib.Card_Rendering;
with Videolib.Cards;
with Videolib.Decoders;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Rendering;
with Videolib.Tracks;
with Videolib_Benchmark_Cases;
with Videolib_Machine_Load;
with Videolib_Tool_Support;

--  M18-03: measure the benchmark datasets (Videolib_Benchmark_Cases, made by make_benchmark_samples) and record
--  the medians in docs/BENCHMARKS.md.
--
--     alr --chdir=tools exec -- ./bin/benchmark_video [--runs N] [--warmup N] [--workers 1,2,8] [--case TEXT]
--                                                     [--json PATH] [--write] [--quiet HOURS]
--     alr --chdir=tools exec -- ./bin/benchmark_video --check-record
--     alr --chdir=tools exec -- ./bin/benchmark_video --file PATH [WORKERS] [--card]
--
--  For every case and worker count it measures, each over --runs runs after --warmup runs: demultiplexing
--  (reading every packet), decoding (from packets already read) and rendering (straight RGBA of every
--  frame) separately; end-to-end playback (an asynchronous session on a manual clock, rendering every frame
--  presented) with its first-frame latency, queue peak and memory peak; an exact seek to two thirds of the
--  stream; and real-time playback on the system clock at the stream's rate (and at twice it for 1080p, the
--  1080p60 target), counting the frames dropped. The table reports medians. Each target row compares the best
--  worker count's medians with the target and marks a miss. --write regenerates docs/BENCHMARKS.md (it
--  requires the release build and at least five runs); --check-record verifies the committed record (the
--  check_all lane). --quiet measures only while other programs leave the machine alone: it waits until they do,
--  repeats every run that they disturbed, and gives up after HOURS without writing anything (Linux).
--  --file decodes one file once, for profiling; with --card the graphics card decodes and renders (Videolib.Cards),
--  and it fails without one.
procedure Benchmark_Video is
   use Ada.Strings.Unbounded;
   use type Ada.Real_Time.Time;
   use type Videolib.Status_Code;
   use type Videolib.Byte_Count;
   use type Videolib.Tick;
   use type Ada.Streams.Stream_Element_Offset;
   package Cases renames Videolib_Benchmark_Cases;
   package Readers renames Videolib.Readers;
   package Decoders renames Videolib.Decoders;
   package Frames renames Videolib.Frames;
   package Playback renames Videolib.Playback;
   package Rendering renames Videolib.Rendering;
   use type Cases.Resolution;

   --  Whether the graphics card decodes and renders (--file with --card).
   On_Card       : Boolean := False;
   Card_Renderer : Videolib.Card_Rendering.Renderer;

   Root      : constant String := Videolib_Tool_Support.Root;
   Data_Dir  : constant String := Root & "/" & Cases.Directory;
   Record_MD : constant String := Root & "/docs/BENCHMARKS.md";
   Most_Workers : constant := 8;

   --  The limits of every measurement: the defaults, with room for the worker counts and the largest packets.
   Bounds : constant Videolib.Limits.Limit_Set :=
     (Videolib.Limits.Default_Limits with delta Max_Workers => Most_Workers, Max_Session_Memory => 1_024 * 1_048_576);

   Ms : constant := 1_000_000;

   ------------------------------------------------------------------------------------------------------------
   --  Arguments

   function Value_Of (Name : String; Default : String) return String is
   begin
      for K in 1 .. Ada.Command_Line.Argument_Count - 1 loop
         if Ada.Command_Line.Argument (K) = Name then
            return Ada.Command_Line.Argument (K + 1);
         end if;
      end loop;
      return Default;
   end Value_Of;

   Runs     : constant Positive := Positive'Value (Value_Of ("--runs", "5"));
   Warmup   : constant Natural := Natural'Value (Value_Of ("--warmup", "1"));
   Only     : constant String := Value_Of ("--case", "");
   Workers_Text : constant String := Value_Of ("--workers", "1,2,8");
   JSON_Path : constant String := Value_Of ("--json", "");
   Write    : constant Boolean := Project_Tools.Processes.Has_Argument ("--write");

   type Worker_List is array (Positive range <>) of Positive;

   function Parse_Workers (Text : String) return Worker_List is
      Comma : constant Natural := Ada.Strings.Fixed.Index (Text, ",");
   begin
      if Comma = 0 then
         return [1 => Positive'Value (Text)];
      end if;
      return Positive'Value (Text (Text'First .. Comma - 1)) & Parse_Workers (Text (Comma + 1 .. Text'Last));
   end Parse_Workers;

   Worker_Counts : constant Worker_List := Parse_Workers (Workers_Text);

   ------------------------------------------------------------------------------------------------------------
   --  Formatting

   function Image (N : Long_Long_Integer) return String renames Videolib_Tool_Support.Image;
   function Image (N : Integer) return String is (Image (Long_Long_Integer (N)));

   --  Value with Decimals digits after the point.
   function Fixed (Value : Long_Float; Decimals : Natural) return String is
      Scale   : constant Long_Float := 10.0 ** Decimals;
      Scaled  : constant Long_Long_Integer := Long_Long_Integer (Long_Float'Rounding (abs Value * Scale));
      Whole   : constant String := Image (Scaled / Long_Long_Integer (Scale));
      Part    : constant String := Image (Scaled mod Long_Long_Integer (Scale));
      Padded  : constant String := [1 .. Decimals - Natural'Min (Decimals, Part'Length) => '0'] & Part;
   begin
      return (if Value < 0.0 then "-" else "") & Whole & (if Decimals = 0 then "" else "." & Padded);
   end Fixed;

   function Milliseconds (Value : Duration) return String is (Fixed (Long_Float (Value) * 1_000.0, 1));

   function Rate (Count : Natural; Spent : Duration) return Long_Float is
     (if Spent <= 0.0 then 0.0 else Long_Float (Count) / Long_Float (Spent));

   ------------------------------------------------------------------------------------------------------------
   --  Medians

   type Samples is array (Positive range <>) of Duration;
   procedure Sort is new Ada.Containers.Generic_Array_Sort (Positive, Duration, Samples);

   function Median (Values : Samples) return Duration is
      Sorted : Samples := Values;
      Middle : constant Positive := Sorted'First + Sorted'Length / 2;
   begin
      Sort (Sorted);
      return (if Sorted'Length mod 2 = 1 then Sorted (Middle) else (Sorted (Middle - 1) + Sorted (Middle)) / 2);
   end Median;

   type Counts is array (Positive range <>) of Natural;

   function Median (Values : Counts) return Natural is
      As_Time : Samples (Values'Range);
   begin
      for K in Values'Range loop
         As_Time (K) := Duration (Values (K));
      end loop;
      return Natural (Median (As_Time));
   end Median;

   function Since (Start : Ada.Real_Time.Time) return Duration is
     (Ada.Real_Time.To_Duration (Ada.Real_Time.Clock - Start));

   ------------------------------------------------------------------------------------------------------------
   --  The measurements of one run

   package Packet_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Packets.Packet, Videolib.Packets."=");

   type Byte_Access is access Videolib.Byte_Array;

   --  The render target, grown as needed.
   Canvas : Byte_Access := new Videolib.Byte_Array (1 .. 1_920 * 1_080 * 4);

   Failure : Unbounded_String;

   procedure Fail (Text : String) is
   begin
      if Failure = Null_Unbounded_String then
         Failure := To_Unbounded_String (Text);
      end if;
   end Fail;

   --  Render a frame to straight RGBA; the time spent is added to Spent.
   procedure Render (F : Frames.Frame; Spent : in out Duration) is
      Start  : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
      W, H   : Natural;
      S      : Videolib.Status_Code;
      Report : Rendering.Render_Report;
   begin
      Rendering.Output_Size (Frames.Info (F), Rendering.Default_Options, W, H, S);
      if S /= Videolib.Ok then
         Fail ("render size: " & Videolib.Status_Image (S));
         return;
      end if;
      if Canvas'Length < Videolib.Byte_Count (W) * Videolib.Byte_Count (H) * 4 then
         Canvas := new Videolib.Byte_Array (1 .. Ada.Streams.Stream_Element_Offset (W * H * 4));
      end if;
      if On_Card then
         Videolib.Card_Rendering.Render_To
           (Card_Renderer, F, Canvas (1 .. Ada.Streams.Stream_Element_Offset (W * H * 4)),
            Videolib.Byte_Count (W * 4), Report, S, Bounds => Bounds);
      else
         Rendering.Render_To
           (F, Canvas (1 .. Ada.Streams.Stream_Element_Offset (W * H * 4)), Videolib.Byte_Count (W * 4), Report, S,
            Bounds => Bounds);
      end if;
      if S /= Videolib.Ok then
         Fail ("render: " & Videolib.Status_Image (S));
      end if;
      Spent := Spent + Since (Start);
   end Render;

   --  Open a reader on Path, failing the measurement when it does not open.
   procedure Open (R : in out Readers.Reader; Path : String; Ok : out Boolean) is
      S : Videolib.Status_Code;
   begin
      Readers.Open_File (R, Path, Readers.Default_Options, Bounds, S);
      Ok := S = Videolib.Ok;
      if not Ok then
         Fail ("open: " & Videolib.Status_Image (S));
      end if;
   end Open;

   --  Read every packet; returns the time, and the packets in Into when it is not null.
   function Demux (Path : String; Into : access Packet_Vectors.Vector := null) return Duration is
      Start : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
      R     : Readers.Reader;
      P     : Videolib.Packets.Packet;
      S     : Videolib.Status_Code;
      Ok    : Boolean;
   begin
      Open (R, Path, Ok);
      if Ok then
         loop
            Readers.Next_Packet (R, P, S);
            exit when S /= Videolib.Ok;
            if Into /= null then
               Into.Append (P);
            end if;
         end loop;
         if S /= Videolib.End_Of_Stream then
            Fail ("read: " & Videolib.Status_Image (S));
         end if;
      end if;
      Readers.Close (R);
      return Since (Start);
   end Demux;

   type Decode_Result is record
      Decode, Render : Duration := 0.0;
      Frames         : Natural := 0;
      Parts          : Natural := 0;
      Memory         : Videolib.Byte_Count := 0;
   end record;

   --  Decode the packets with Workers, rendering every frame; decoding time excludes rendering.
   function Decode
     (Packets : Packet_Vectors.Vector;
      Track   : Videolib.Tracks.Track_Info;
      Kind    : Videolib.Container_Kind;
      Workers : Positive) return Decode_Result
   is
      Start  : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
      D      : Decoders.Decoder;
      F      : Frames.Frame;
      S      : Videolib.Status_Code;
      Result : Decode_Result;
      Total  : Duration;

      procedure Take is
      begin
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Videolib.Ok;
            Result.Frames := Result.Frames + 1;
            Render (F, Result.Render);
            Frames.Release (F);
         end loop;
      end Take;
   begin
      Decoders.Configure
        (D, Track, Kind, Bounds, S, Workers => Workers,
         Card => (if On_Card then Videolib.Cards.Require else Videolib.Cards.Off));
      if S /= Videolib.Ok then
         Fail ("configure: " & Videolib.Status_Image (S));
         return Result;
      end if;
      for P of Packets loop
         Decoders.Submit (D, P, S);
         if S /= Videolib.Ok then
            Fail ("submit: " & Videolib.Status_Image (S));
            exit;
         end if;
         Take;
      end loop;
      Decoders.Drain (D, S);
      Take;
      Total := Since (Start);
      Result.Decode := Total - Result.Render;
      Result.Parts := Decoders.Peak_Parallel_Parts (D);
      declare
         Live : Videolib.Byte_Count;
      begin
         Decoders.Accounting (D, Live, Result.Memory);
      end;
      Decoders.Close (D);
      return Result;
   end Decode;

   type Playback_Result is record
      Total, First : Duration := 0.0;
      Frames       : Natural := 0;
      Queue        : Natural := 0;
      Memory       : Videolib.Byte_Count := 0;
      Dropped      : Natural := 0;
      --  How much longer than the stream's own duration (at the speed) presenting took, from the first frame
      --  to the last: a session that cannot keep up buffers, holding its media time, instead of dropping.
      Late         : Duration := 0.0;
   end record;

   procedure Drain_Events (Session : in out Playback.Session) is
      E : Playback.Event;
      S : Videolib.Status_Code;
   begin
      loop
         Playback.Next_Event (Session, E, S);
         exit when S /= Videolib.Ok;
      end loop;
   end Drain_Events;

   --  Play the whole file asynchronously with Workers decoding tasks, rendering every frame presented. On the
   --  manual clock (Real_Time False) the clock moves on whenever nothing is due, so the run measures the
   --  pipeline's throughput; on the system clock at Speed times the stream's rate, it counts the late frames
   --  dropped.
   function Play (Path : String; Workers : Positive; Real_Time : Boolean; Speed : Positive := 1)
      return Playback_Result
   is
      Start   : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
      Limit   : constant Ada.Real_Time.Time := Start + Ada.Real_Time.Seconds (300);
      Clock   : aliased Playback.Manual_Clock;
      Session : Playback.Session;
      F       : Frames.Frame;
      S       : Videolib.Status_Code;
      Result  : Playback_Result;
      Ignored : Duration := 0.0;
      Last_Frame : Duration := 0.0;
   begin
      Clock.Set (1_000 * Ms);
      Playback.Open_File
        (Session, Path, S,
         (Playback.Default_Options with delta Mode => Playback.Asynchronous, Decode_Workers => Workers,
          Drop => (if Real_Time then Playback.Drop_Late else Playback.Show_Late)),
         Bounds, (if Real_Time then null else Clock'Unchecked_Access));
      if S /= Videolib.Ok then
         Fail ("playback open: " & Videolib.Status_Image (S));
         return Result;
      end if;
      if Speed > 1 then
         Playback.Set_Rate (Session, Speed, 1, S);
      end if;
      Playback.Play (Session, S);
      loop
         Playback.Poll (Session, F, S);
         Drain_Events (Session);
         if S = Videolib.Ok then
            if Result.Frames = 0 then
               Result.First := Since (Start);
            end if;
            Last_Frame := Since (Start);
            Result.Frames := Result.Frames + 1;
            Render (F, Ignored);
            Frames.Release (F);
         end if;
         Result.Queue := Natural'Max (Result.Queue, Playback.Buffer_Depth (Session));
         exit when S not in Videolib.Ok | Videolib.Would_Block | Videolib.Need_Output;
         if Ada.Real_Time.Clock > Limit then
            Fail ("playback did not end within 300 s");
            exit;
         end if;
         if S = Videolib.Would_Block then
            if Real_Time or else Playback.Buffer_Depth (Session) = 0 then
               delay 0.000_1;
            else
               Clock.Advance (5 * Ms);
            end if;
         end if;
      end loop;
      if S /= Videolib.End_Of_Stream then
         Fail ("playback: " & Videolib.Status_Image (S));
      end if;
      Result.Total := Since (Start);
      Result.Dropped := Natural (Playback.Counters (Session).Dropped);
      if Real_Time and then Result.Frames > 1 then
         declare
            Nominal : constant Duration :=
              Duration (Result.Frames - 1) / Duration (Cases.Rate * Speed);
         begin
            Result.Late := Duration'Max (0.0, Last_Frame - Result.First - Nominal);
         end;
      end if;
      declare
         Live : Videolib.Byte_Count;
      begin
         Playback.Accounting (Session, Live, Result.Memory);
      end;
      Playback.Close (Session);
      return Result;
   end Play;

   --  An exact seek to two thirds of the stream in a fresh session: the time of the Seek call.
   function Seek (Path : String; Workers : Positive) return Duration is
      Clock   : aliased Playback.Manual_Clock;
      Session : Playback.Session;
      F       : Frames.Frame;
      S       : Videolib.Status_Code;
      Spent   : Duration := 0.0;
   begin
      Playback.Open_File
        (Session, Path, S, (Playback.Default_Options with delta Decode_Workers => Workers), Bounds,
         Clock'Unchecked_Access);
      if S /= Videolib.Ok then
         Fail ("seek open: " & Videolib.Status_Image (S));
         return 0.0;
      end if;
      declare
         Start : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
      begin
         Playback.Seek (Session, Videolib.Tick (Cases.Frames * 2 / 3) * Videolib.Tick (1_000 * Ms / Cases.Rate),
                        Readers.Exact_At_Or_After, F, S);
         Spent := Since (Start);
      end;
      if S /= Videolib.Ok then
         Fail ("seek: " & Videolib.Status_Image (S));
      end if;
      Playback.Close (Session);
      return Spent;
   end Seek;

   ------------------------------------------------------------------------------------------------------------
   --  Other programs

   Watched : constant Boolean := Project_Tools.Processes.Has_Argument ("--quiet");
   Hours   : constant Natural := (if Watched then Natural'Value (Value_Of ("--quiet", "")) else 0);

   --  The processors that other programs may keep busy: before a run, for Quiet_Steps steps on end, and in any
   --  step of a run.
   Most_Before  : constant Long_Float := 1.2;
   Most_During  : constant Long_Float := 2.5;
   Quiet_Steps  : constant := 6;
   Load_Step    : constant Duration := 5.0;
   --  Less than this says little: a run ends between two steps.
   Least_Step   : constant Duration := 1.0;

   Watch_Start : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
   Gave_Up     : Boolean := False;
   Disturbed   : Natural := 0;       --  runs that were repeated
   Peak_Others : Long_Float := 0.0;  --  in the runs that count

   function Processors return Positive is (Positive (System.Multiprocessors.Number_Of_CPUs));

   procedure Say (Text : String) is
   begin
      Ada.Text_IO.Put_Line (Text);
      Ada.Text_IO.Flush;
   end Say;

   --  Wait until other programs are quiet; sets Gave_Up when the hours are over.
   procedure Wait_For_Quiet is
      Before, After : Videolib_Machine_Load.Snapshot;
      Quiet         : Natural := 0;
   begin
      while Quiet < Quiet_Steps loop
         if Since (Watch_Start) > Duration (Hours) * 3_600.0 then
            Gave_Up := True;
            return;
         end if;
         Before := Videolib_Machine_Load.Now;
         delay Load_Step;
         After := Videolib_Machine_Load.Now;
         Quiet :=
           (if Videolib_Machine_Load.Used_By_Others (Before, After, Processors) <= Most_Before then Quiet + 1 else 0);
      end loop;
   end Wait_For_Quiet;

   --  Do Work and tell the most that other programs used in a step of it; 0.0 when nobody watches.
   generic
      with procedure Work;
   procedure Watch (Others_Used : out Long_Float);

   procedure Watch (Others_Used : out Long_Float) is
      task Watcher is
         entry Stop (Most : out Long_Float);
      end Watcher;

      task body Watcher is
         Before  : Videolib_Machine_Load.Snapshot := Videolib_Machine_Load.Now;
         Began   : Ada.Real_Time.Time := Ada.Real_Time.Clock;
         Highest : Long_Float := 0.0;
         Steps   : Natural := 0;

         procedure Look is
            After : constant Videolib_Machine_Load.Snapshot := Videolib_Machine_Load.Now;
         begin
            Highest := Long_Float'Max
              (Highest, Videolib_Machine_Load.Used_By_Others (Before, After, Processors));
            Before := After;
            Began := Ada.Real_Time.Clock;
            Steps := Steps + 1;
         end Look;

         Done : Boolean := False;
      begin
         while not Done loop
            select
               accept Stop (Most : out Long_Float) do
                  if Steps = 0 or else Since (Began) >= Least_Step then
                     Look;
                  end if;
                  Most := Highest;
               end Stop;
               Done := True;
            or
               delay Load_Step;
               Look;
            end select;
         end loop;
      end Watcher;
   begin
      Work;
      Watcher.Stop (Others_Used);
   exception
      when others =>
         Watcher.Stop (Others_Used);
         raise;
   end Watch;

   ------------------------------------------------------------------------------------------------------------
   --  One case and worker count

   type Measurement is record
      Index         : Positive := 1;
      Workers       : Positive := 1;
      Frames        : Natural := 0;
      Bytes         : Videolib.Byte_Count := 0;
      Demux         : Duration := 0.0;
      Decode        : Duration := 0.0;
      Render        : Duration := 0.0;
      End_To_End    : Duration := 0.0;
      First         : Duration := 0.0;
      Seek          : Duration := 0.0;
      Dropped       : Natural := 0;
      Dropped_Twice : Natural := 0;
      Late          : Duration := 0.0;
      Late_Twice    : Duration := 0.0;
      Queue         : Natural := 0;
      Memory        : Videolib.Byte_Count := 0;
      Parts         : Natural := 0;
      Failure       : Unbounded_String;
   end record;

   function Measure (Index : Positive; Workers : Positive) return Measurement is
      Item    : constant Cases.Case_Info := Cases.Cases (Index);
      Path    : constant String := Data_Dir & "/" & Item.Name.all;
      Result  : Measurement := (Index => Index, Workers => Workers, others => <>);
      Packets : aliased Packet_Vectors.Vector;
      Track   : Videolib.Tracks.Track_Info;
      Kind    : Videolib.Container_Kind;
      Demux_T, Decode_T, Render_T, Play_T, First_T, Seek_T : Samples (1 .. Runs);
      Dropped, Dropped_Twice : Counts (1 .. Runs) := [others => 0];
      Late_T, Late_Twice_T : Samples (1 .. Runs) := [others => 0.0];
      Twice   : constant Boolean := Item.Size = Cases.P1080;

      --  One run; its numbers count when Run is at least 1.
      procedure Do_Run (Run : Integer) is
         D_Time : constant Duration := Demux (Path);
         Coded  : constant Decode_Result := Decode (Packets, Track, Kind, Workers);
         Played : constant Playback_Result := Play (Path, Workers, Real_Time => False);
         Moved  : constant Duration := Seek (Path, Workers);
         Live   : constant Playback_Result := Play (Path, Workers, Real_Time => True);
         Fast   : constant Playback_Result :=
           (if Twice then Play (Path, Workers, Real_Time => True, Speed => 2) else (others => <>));
      begin
         if Run >= 1 then
            Demux_T (Run) := D_Time;
            Decode_T (Run) := Coded.Decode;
            Render_T (Run) := Coded.Render;
            Play_T (Run) := Played.Total;
            First_T (Run) := Played.First;
            Seek_T (Run) := Moved;
            Dropped (Run) := Live.Dropped;
            Dropped_Twice (Run) := Fast.Dropped;
            Late_T (Run) := Live.Late;
            Late_Twice_T (Run) := Fast.Late;
            Result.Frames := Coded.Frames;
            Result.Queue := Natural'Max (Result.Queue, Played.Queue);
            Result.Memory :=
              Videolib.Byte_Count'Max (Result.Memory, Videolib.Byte_Count'Max (Coded.Memory, Played.Memory));
            Result.Parts := Natural'Max (Result.Parts, Coded.Parts);
            if Played.Frames /= Coded.Frames then
               Fail ("playback presented" & Played.Frames'Image & " of" & Coded.Frames'Image & " frames");
            end if;
         end if;
      end Do_Run;

      --  Do a run until other programs do not disturb it. After waiting the machine is warmed up again.
      procedure Do_Quiet_Run (Run : Integer) is
         procedure Work is
         begin
            Do_Run (Run);
         end Work;
         procedure Watched_Run is new Watch (Work);
         Used : Long_Float;
      begin
         loop
            Watched_Run (Used);
            exit when Failure /= Null_Unbounded_String;
            if Used <= Most_During then
               Peak_Others := Long_Float'Max (Peak_Others, Used);
               exit;
            end if;
            Disturbed := Disturbed + 1;
            Say ("  run" & Run'Image & " is repeated: other programs used " & Fixed (Used, 1) & " processors");
            Wait_For_Quiet;
            exit when Gave_Up;
            for Again in 1 .. Warmup loop
               Do_Run (0);
            end loop;
         end loop;
      end Do_Quiet_Run;
   begin
      Failure := Null_Unbounded_String;
      Result.Bytes := Videolib.Byte_Count (Ada.Directories.Size (Path));
      declare
         R     : Readers.Reader;
         Ok    : Boolean;
         Found : Boolean;
      begin
         Open (R, Path, Ok);
         if Ok then
            Track := Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
            Kind := Readers.Container (R);
         end if;
         Readers.Close (R);
      end;
      declare
         Ignored : constant Duration := Demux (Path, Packets'Access);
      begin
         null;
      end;
      for Run in 1 - Warmup .. Runs loop
         exit when Failure /= Null_Unbounded_String or else Gave_Up;
         if Watched and then Run >= 1 then
            Do_Quiet_Run (Run);
         else
            Do_Run (Run);
         end if;
      end loop;
      Result.Failure := Failure;
      if Failure = Null_Unbounded_String and then not Gave_Up then
         Result.Demux := Median (Demux_T);
         Result.Decode := Median (Decode_T);
         Result.Render := Median (Render_T);
         Result.End_To_End := Median (Play_T);
         Result.First := Median (First_T);
         Result.Seek := Median (Seek_T);
         Result.Dropped := Median (Dropped);
         Result.Dropped_Twice := Median (Dropped_Twice);
         Result.Late := Median (Late_T);
         Result.Late_Twice := Median (Late_Twice_T);
      end if;
      return Result;
   end Measure;

   ------------------------------------------------------------------------------------------------------------
   --  The machine

   --  The first line of a file, or "" when it cannot be read.
   function First_Line (Path : String) return String is
      File : Ada.Text_IO.File_Type;
   begin
      Ada.Text_IO.Open (File, Ada.Text_IO.In_File, Path);
      declare
         Line : constant String := Ada.Text_IO.Get_Line (File);
      begin
         Ada.Text_IO.Close (File);
         return Line;
      end;
   exception
      when others =>
         if Ada.Text_IO.Is_Open (File) then
            Ada.Text_IO.Close (File);
         end if;
         return "";
   end First_Line;

   Blanks : constant Ada.Strings.Maps.Character_Set := Ada.Strings.Maps.To_Set (" " & ASCII.HT & '"');

   --  The value of the first line of Path that starts with Key, after the separator.
   function Field (Path, Key : String; Separator : Character) return String is
      File : Ada.Text_IO.File_Type;
   begin
      Ada.Text_IO.Open (File, Ada.Text_IO.In_File, Path);
      while not Ada.Text_IO.End_Of_File (File) loop
         declare
            Line : constant String := Ada.Text_IO.Get_Line (File);
            At_Separator : constant Natural := Ada.Strings.Fixed.Index (Line, [Separator]);
         begin
            if At_Separator > 0 and then Ada.Strings.Fixed.Head (Line, Key'Length) = Key then
               Ada.Text_IO.Close (File);
               return Ada.Strings.Fixed.Trim (Line (At_Separator + 1 .. Line'Last), Blanks, Blanks);
            end if;
         end;
      end loop;
      Ada.Text_IO.Close (File);
      return "";
   exception
      when others =>
         if Ada.Text_IO.Is_Open (File) then
            Ada.Text_IO.Close (File);
         end if;
         return "";
   end Field;

   function Or_Unknown (Text : String) return String is (if Text = "" then "unknown" else Text);

   function Build_Mode return String is
     (if Ada.Environment_Variables.Exists ("VIDEOLIB_BUILD_MODE") then Ada.Environment_Variables.Value
        ("VIDEOLIB_BUILD_MODE") else "validation");

   --  The compiler switches recorded for a library unit of the build mode.
   function Library_Switches return String is
      ALI    : constant String := Root & "/obj/" & Build_Mode & "/static/videolib-internal-codecs-vp9.ali";
      Result : Unbounded_String;
      File   : Ada.Text_IO.File_Type;
   begin
      Ada.Text_IO.Open (File, Ada.Text_IO.In_File, ALI);
      while not Ada.Text_IO.End_Of_File (File) loop
         declare
            Line : constant String := Ada.Text_IO.Get_Line (File);
         begin
            if Ada.Strings.Fixed.Head (Line, 2) = "A " then
               Append (Result, (if Result = Null_Unbounded_String then "" else " ")
                       & Line (Line'First + 2 .. Line'Last));
            end if;
         end;
      end loop;
      Ada.Text_IO.Close (File);
      return To_String (Result);
   exception
      when others =>
         return "";
   end Library_Switches;

   function Power_State return String is
      AC : constant String := First_Line ("/sys/class/power_supply/ACAD/online");
      AC0 : constant String := First_Line ("/sys/class/power_supply/AC/online");
      Online : constant String := (if AC /= "" then AC else AC0);
   begin
      return "mains " & (if Online = "1" then "connected" elsif Online = "0" then "disconnected" else "unknown")
        & ", platform profile " & Or_Unknown (First_Line ("/sys/firmware/acpi/platform_profile"))
        & ", governor " & Or_Unknown (First_Line ("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"))
        & ", energy preference "
        & Or_Unknown (First_Line ("/sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference"));
   end Power_State;

   package Compiler is new GNAT.Compiler_Version;

   ------------------------------------------------------------------------------------------------------------
   --  Targets

   --  Plan M18 task 5: 480p30 minimum practical, 720p30 desired, 1080p30 primary, 1080p60 optimized.
   type Target_Kind is (Minimum_480p30, Desired_720p30, Primary_1080p30, Optimized_1080p60);

   function Target_Label (Kind : Target_Kind) return String is
     (case Kind is
         when Minimum_480p30 => "480p30 minimum", when Desired_720p30 => "720p30 desired",
         when Primary_1080p30 => "1080p30 primary", when Optimized_1080p60 => "1080p60 optimized");

   function Target_Rate (Kind : Target_Kind) return Natural is (if Kind = Optimized_1080p60 then 60 else 30);

   function Applies (Kind : Target_Kind; Size : Cases.Resolution) return Boolean is
     (case Kind is
         when Minimum_480p30 => Size = Cases.P480, when Desired_720p30 => Size = Cases.P720,
         when Primary_1080p30 | Optimized_1080p60 => Size = Cases.P1080);

   --  A target is met when decoding alone and the whole pipeline both reach its rate and real-time playback at
   --  its rate drops no frame and ends at most one frame period late (Late_Ms).
   function Met (Decode_Rate, Play_Rate : Long_Float; Dropped : Natural; Late_Ms : Long_Float; Wanted : Natural)
      return Boolean
   is (Decode_Rate >= Long_Float (Wanted) and then Play_Rate >= Long_Float (Wanted) and then Dropped = 0
       and then Late_Ms <= 1_000.0 / Long_Float (Wanted));

   function Verdict (Is_Met : Boolean) return String is (if Is_Met then "met" else "**MISSED**");

   ------------------------------------------------------------------------------------------------------------
   --  The record

   package Measurement_Vectors is new Ada.Containers.Vectors (Positive, Measurement);

   function Item_Of (M : Measurement) return Cases.Case_Info is (Cases.Cases (M.Index));

   function Decode_Rate (M : Measurement) return Long_Float is (Rate (M.Frames, M.Decode));
   function Play_Rate (M : Measurement) return Long_Float is (Rate (M.Frames, M.End_To_End));

   function Content_Label (Content : Cases.Content_Kind) return String is
     (case Content is when Cases.Synthetic => "synthetic", when Cases.Noisy => "noisy");

   function MiB (Value : Videolib.Byte_Count) return String is
     (Fixed (Long_Float (Value) / 1_048_576.0, 1));

   function Load_Average return String is (Or_Unknown (First_Line ("/proc/loadavg")));

   function Markdown
     (Results : Measurement_Vectors.Vector; Started : Ada.Calendar.Time; Load_Before : String) return String
   is
      Doc : Unbounded_String;

      procedure Line (Text : String := "") is
      begin
         Append (Doc, Text & ASCII.LF);
      end Line;
   begin
      Line ("# Benchmarks");
      Line;
      Line ("Milestone M18 (docs/IMPLEMENTATION_PLAN.md) measures the library on reproducible datasets. This file is");
      Line ("written by `tools/bin/benchmark_video --write`; `benchmark_video --check-record` (check_all lane M18-03)");
      Line ("verifies it: at least five runs, every dataset present with its pinned SHA-256, and every target verdict");
      Line ("consistent with the medians.");
      Line;
      Line ("## Datasets");
      Line;
      Line ("`tools/bin/make_benchmark_samples` writes the datasets to `tests/fixtures/benchmark/` (not committed:");
      Line ("349 MiB). Its pictures are computed by `Videolib_Benchmark_Cases` (smooth moving gradients and a moving");
      Line ("block; the noisy content adds pseudo-random noise of amplitude 32 to every sample). The raw files are");
      Line ("written in Ada; the coded files are encoded offline by FFmpeg 6.1.1 with single-threaded bit-exact");
      Line ("settings (the offline oracle of owner decision 2026-12-25, docs/TESTING.md). Regenerating them with the");
      Line ("same FFmpeg and libvpx reproduces every digest; `make_benchmark_samples --require` checks them. Every");
      Line ("dataset has " & Image (Integer (Cases.Frames)) & " frames at " & Image (Integer (Cases.Rate))
            & " frames per second.");
      Line;
      Line ("| Dataset | Coding | Content | Size | Bytes | SHA-256 |");
      Line ("|---|---|---|---|---|---|");
      for Item of Cases.Cases loop
         Line ("| `" & Item.Name.all & "` | " & Cases.Codec_Label (Item.Codec) & " | " & Content_Label (Item.Content)
               & " | " & Image (Cases.Width (Item.Size)) & "x" & Image (Cases.Height (Item.Size)) & " | "
               & Image (Long_Long_Integer (Ada.Directories.Size (Data_Dir & "/" & Item.Name.all))) & " | `"
               & Item.Digest.all & "` |");
      end loop;
      Line;
      Line ("## Method");
      Line;
      Line ("For each dataset and worker count (1 for decoders without a parallel path), after the warm-up runs, each");
      Line ("run measures:");
      Line;
      Line ("- **demux**: open the file and read every packet;");
      Line ("- **decode**: decode every packet already read (rendering excluded), in frames per second;");
      Line ("- **render**: render every decoded frame to straight RGBA at its display size, per frame;");
      Line ("- **end-to-end**: an asynchronous playback session on a manual clock that moves on whenever nothing is");
      Line ("  due, rendering every frame presented, from opening the file to the end (frames per second), with the");
      Line ("  latency to the first frame, the deepest frame queue and the session's memory peak;");
      Line ("- **seek**: an exact seek to frame 20 in a fresh session;");
      Line ("- **dropped** and **late**: real-time playback on the system clock at the stream's rate (and, for 1080p,");
      Line ("  at twice it for the 1080p60 target), dropping late frames: the frames dropped, and how much longer");
      Line ("  than the stream's duration presenting took from the first frame to the last (a session that cannot");
      Line ("  keep up buffers, holding its media time, rather than dropping).");
      Line;
      Line ("The tables report the median of the runs. A target is met when decoding and end-to-end playback both");
      Line ("reach its rate and real-time playback at that rate drops no frame and ends at most one frame period");
      Line ("late, at the best worker count. Missed");
      Line ("targets are marked **MISSED**; they are reviewed by the owner and are never met by disabling checks");
      Line ("(plan M18 task 5). Every build keeps assertions, range, validity and overflow checks on.");
      Line;
      Line ("## Record");
      Line;
      Line ("- Date: " & Ada.Calendar.Formatting.Image (Started) & " UTC");
      Line ("- Machine: " & Or_Unknown (Field ("/proc/cpuinfo", "model name", ':')) & ", "
            & Image (Long_Long_Integer (System.Multiprocessors.Number_Of_CPUs)) & " logical CPUs, "
            & Or_Unknown (Field ("/proc/meminfo", "MemTotal", ':')) & " memory");
      Line ("- Operating system: " & Or_Unknown (Field ("/etc/os-release", "PRETTY_NAME", '=')) & ", kernel "
            & Or_Unknown (First_Line ("/proc/sys/kernel/osrelease")));
      Line ("- Power: " & Power_State);
      Line ("- Load average: " & Load_Before & " before, " & Load_Average & " after");
      Line ("- Compiler: " & Compiler.Version);
      Line ("- Build: " & Build_Mode & " (library switches: " & Or_Unknown (Library_Switches) & ")");
      Line ("- Runs per measurement: " & Image (Runs) & " (warm-up " & Image (Warmup) & ")");
      Line ("- Other programs: "
            & (if Watched
               then "every run was watched in steps of 5 s; those in which they used more than "
                    & Fixed (Most_During, 1) & " processors were repeated (" & Image (Disturbed)
                    & "); at most " & Fixed (Peak_Others, 1) & " in the runs that count"
               else "not watched"));
      Line ("- Worker counts: " & Workers_Text);
      Line ("- Limits: defaults with Max_Workers " & Image (Bounds.Max_Workers) & " and Max_Session_Memory "
            & MiB (Bounds.Max_Session_Memory) & " MiB");
      Line;
      Line ("## Results");
      Line;
      Line ("| Dataset | Workers | Demux ms | Decode fps | Render ms/frame | End-to-end fps | First frame ms | "
            & "Seek ms | Dropped 1x | Late 1x ms | Dropped 2x | Late 2x ms | Queue peak | Memory peak MiB | "
            & "Parallel parts |");
      Line ("|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|");
      for M of Results loop
         if M.Failure /= Null_Unbounded_String then
            Line ("| " & Item_Of (M).Name.all & " | " & Image (M.Workers) & " | failed: " & To_String (M.Failure)
                  & " | | | | | | | | | | | | |");
         else
            Line ("| " & Item_Of (M).Name.all & " | " & Image (M.Workers) & " | " & Milliseconds (M.Demux) & " | "
                  & Fixed (Decode_Rate (M), 1) & " | "
                  & Milliseconds (M.Render / (if M.Frames = 0 then 1 else M.Frames)) & " | "
                  & Fixed (Play_Rate (M), 1) & " | " & Milliseconds (M.First) & " | " & Milliseconds (M.Seek)
                  & " | " & Image (M.Dropped) & " | " & Milliseconds (M.Late)
                  & " | "
                  & (if Item_Of (M).Size = Cases.P1080
                     then Image (M.Dropped_Twice) & " | " & Milliseconds (M.Late_Twice) else "- | -")
                  & " | " & Image (M.Queue)
                  & " | " & MiB (M.Memory) & " | " & Image (M.Parts) & " |");
         end if;
      end loop;
      Line;
      Line ("## Targets");
      Line;
      Line ("| Dataset | Target | Rate | Workers | Decode fps | End-to-end fps | Dropped | Late ms | Verdict |");
      Line ("|---|---|---|---|---|---|---|---|---|");
      for Item of Cases.Cases loop
         for Kind in Target_Kind loop
            if Applies (Kind, Item.Size) then
               declare
                  Best  : Natural := 0;
                  Found : Boolean := False;
               begin
                  for K in 1 .. Natural (Results.Length) loop
                     if Item_Of (Results (K)).Name.all = Item.Name.all
                       and then Results (K).Failure = Null_Unbounded_String
                       and then (not Found or else Play_Rate (Results (K)) > Play_Rate (Results (Best)))
                     then
                        Best := K;
                        Found := True;
                     end if;
                  end loop;
                  if not Found then
                     Line ("| " & Item.Name.all & " | " & Target_Label (Kind) & " | " & Image (Target_Rate (Kind))
                           & " | - | - | - | - | - | **MISSED** |");
                  else
                     declare
                        M       : constant Measurement := Results (Best);
                        Dropped : constant Natural :=
                          (if Kind = Optimized_1080p60 then M.Dropped_Twice else M.Dropped);
                        Late    : constant String :=
                          Milliseconds (if Kind = Optimized_1080p60 then M.Late_Twice else M.Late);
                        --  The verdict is taken from the numbers as printed, so that the record checks itself.
                        Decoded : constant String := Fixed (Decode_Rate (M), 2);
                        Played  : constant String := Fixed (Play_Rate (M), 2);
                     begin
                        Line ("| " & Item.Name.all & " | " & Target_Label (Kind) & " | " & Image (Target_Rate (Kind))
                              & " | " & Image (M.Workers) & " | " & Decoded & " | " & Played & " | "
                              & Image (Dropped) & " | " & Late & " | "
                              & Verdict (Met (Long_Float'Value (Decoded), Long_Float'Value (Played), Dropped,
                                              Long_Float'Value (Late), Target_Rate (Kind))) & " |");
                     end;
                  end if;
               end;
            end if;
         end loop;
      end loop;
      return To_String (Doc);
   end Markdown;

   function JSON (Results : Measurement_Vectors.Vector) return String is
      Doc   : Unbounded_String := To_Unbounded_String ("[" & ASCII.LF);
      First : Boolean := True;
   begin
      for M of Results loop
         Append (Doc, (if First then "" else "," & ASCII.LF) & "  {""dataset"": """ & Item_Of (M).Name.all
                 & """, ""workers"": " & Image (M.Workers) & ", ""frames"": " & Image (M.Frames)
                 & ", ""bytes"": " & Image (Long_Long_Integer (M.Bytes)) & ", ""runs"": " & Image (Runs)
                 & ", ""demux_ms"": " & Milliseconds (M.Demux) & ", ""decode_fps"": " & Fixed (Decode_Rate (M), 2)
                 & ", ""render_ms"": " & Milliseconds (M.Render) & ", ""end_to_end_fps"": "
                 & Fixed (Play_Rate (M), 2) & ", ""first_frame_ms"": " & Milliseconds (M.First)
                 & ", ""seek_ms"": " & Milliseconds (M.Seek) & ", ""dropped"": " & Image (M.Dropped)
                 & ", ""dropped_twice"": " & Image (M.Dropped_Twice) & ", ""late_ms"": " & Milliseconds (M.Late)
                 & ", ""late_twice_ms"": " & Milliseconds (M.Late_Twice) & ", ""queue_peak"": " & Image (M.Queue)
                 & ", ""memory_peak"": " & Image (Long_Long_Integer (M.Memory)) & ", ""parallel_parts"": "
                 & Image (M.Parts) & ", ""failure"": """ & To_String (M.Failure) & """}");
         First := False;
      end loop;
      Append (Doc, ASCII.LF & "]" & ASCII.LF);
      return To_String (Doc);
   end JSON;

   procedure Write_Text (Path, Text : String) is
      File : Ada.Text_IO.File_Type;
   begin
      Ada.Text_IO.Create (File, Ada.Text_IO.Out_File, Path);
      Ada.Text_IO.Put (File, Text);
      Ada.Text_IO.Close (File);
   end Write_Text;

   ------------------------------------------------------------------------------------------------------------
   --  --check-record

   --  The cells of a Markdown table row, trimmed; empty when Line is not a row.
   package Cell_Vectors is new Ada.Containers.Vectors (Positive, Unbounded_String);

   function Cells (Line : String) return Cell_Vectors.Vector is
      Result : Cell_Vectors.Vector;
      From   : Positive;
   begin
      if Line'Length < 2 or else Line (Line'First) /= '|' then
         return Result;
      end if;
      From := Line'First + 1;
      for K in Line'First + 1 .. Line'Last loop
         if Line (K) = '|' then
            Result.Append (To_Unbounded_String (Ada.Strings.Fixed.Trim (Line (From .. K - 1), Ada.Strings.Both)));
            From := K + 1;
         end if;
      end loop;
      return Result;
   end Cells;

   function Number (Text : Unbounded_String) return Long_Float is
     (Long_Float'Value (To_String (Text)));

   function Check_Record return Natural is
      Text     : constant String := Project_Tools.Files.Read_Raw_File (Record_MD);
      Problems : Natural := 0;
      Targets  : Natural := 0;
      From     : Positive := Text'First;

      procedure Problem (Message : String) is
      begin
         Ada.Text_IO.Put_Line ("benchmark record: " & Message);
         Problems := Problems + 1;
      end Problem;

      function Has (Pattern : String) return Boolean is (Ada.Strings.Fixed.Index (Text, Pattern) > 0);
   begin
      declare
         Runs_At : constant Natural := Ada.Strings.Fixed.Index (Text, "- Runs per measurement: ");
      begin
         if Runs_At = 0 then
            Problem ("no run count");
         else
            declare
               Start : constant Positive := Runs_At + 24;
               Stop  : constant Natural := Ada.Strings.Fixed.Index (Text (Start .. Text'Last), " ");
            begin
               if Stop = 0 or else Natural'Value (Text (Start .. Stop - 1)) < 5 then
                  Problem ("fewer than five runs per measurement");
               end if;
            end;
         end if;
      end;
      for Key of Cell_Vectors.Vector'[To_Unbounded_String ("- Machine: "), To_Unbounded_String ("- Power: "),
                                      To_Unbounded_String ("- Compiler: "), To_Unbounded_String ("- Build: release"),
                                      To_Unbounded_String ("- Operating system: ")]
      loop
         if not Has (To_String (Key)) then
            Problem ("missing """ & To_String (Key) & """");
         end if;
      end loop;
      for Item of Cases.Cases loop
         if not Has ("| `" & Item.Name.all & "` |") or else not Has ("`" & Item.Digest.all & "`") then
            Problem (Item.Name.all & ": no dataset row with its pinned digest");
         end if;
         if not Has (ASCII.LF & "| " & Item.Name.all & " | ") then
            Problem (Item.Name.all & ": no result row");
         end if;
      end loop;
      --  Every target row: the verdict follows from its numbers.
      while From <= Text'Last loop
         declare
            Stop : Natural := Ada.Strings.Fixed.Index (Text (From .. Text'Last), [ASCII.LF]);
         begin
            if Stop = 0 then
               Stop := Text'Last + 1;
            end if;
            declare
               Row : constant Cell_Vectors.Vector := Cells (Text (From .. Stop - 1));
            begin
               if Natural (Row.Length) = 9 and then Ada.Strings.Fixed.Index (To_String (Row (2)), "p") > 0
                 and then To_String (Row (9)) /= "Verdict" and then To_String (Row (1)) /= "---"
               then
                  Targets := Targets + 1;
                  declare
                     Wanted  : constant Natural := Natural'Value (To_String (Row (3)));
                     Claimed : constant String := To_String (Row (9));
                  begin
                     if To_String (Row (4)) = "-" then
                        if Claimed /= "**MISSED**" then
                           Problem (To_String (Row (1)) & " " & To_String (Row (2)) & ": failed but not marked missed");
                        end if;
                     elsif Claimed /= Verdict (Met (Number (Row (5)), Number (Row (6)),
                                                    Natural'Value (To_String (Row (7))), Number (Row (8)), Wanted))
                     then
                        Problem (To_String (Row (1)) & " " & To_String (Row (2)) & ": verdict " & Claimed
                                 & " does not follow from the medians");
                     end if;
                  end;
               end if;
            end;
            From := Stop + 1;
         end;
      end loop;
      declare
         Expected : Natural := 0;
      begin
         for Item of Cases.Cases loop
            for Kind in Target_Kind loop
               if Applies (Kind, Item.Size) then
                  Expected := Expected + 1;
               end if;
            end loop;
         end loop;
         if Targets /= Expected then
            Problem ("target rows:" & Targets'Image & ", expected" & Expected'Image);
         end if;
      end;
      return Problems;
   exception
      when others =>
         Ada.Text_IO.Put_Line ("benchmark record: docs/BENCHMARKS.md is missing or malformed");
         return Problems + 1;
   end Check_Record;

   ------------------------------------------------------------------------------------------------------------

   procedure Decode_One_File (Path : String; Workers : Positive) is
      S       : Videolib.Status_Code;
      Packets : aliased Packet_Vectors.Vector;
      R       : Readers.Reader;
      Ok      : Boolean;
      Found   : Boolean;
      Track   : Videolib.Tracks.Track_Info;
      Kind    : Videolib.Container_Kind;
   begin
      On_Card := Project_Tools.Processes.Has_Argument ("--card");
      if On_Card then
         Videolib.Card_Rendering.Open (Card_Renderer, S, Videolib.Cards.Require, Bounds);
         if S /= Videolib.Ok then
            Fail (Videolib.Card_Rendering.Reason (Card_Renderer));
         end if;
      end if;
      Open (R, Path, Ok);
      if not Ok then
         Ada.Text_IO.Put_Line (To_String (Failure));
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
      Track := Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
      Kind := Readers.Container (R);
      Readers.Close (R);
      declare
         Read_Time : constant Duration := Demux (Path, Packets'Access);
         Coded     : constant Decode_Result := Decode (Packets, Track, Kind, Workers);
      begin
         Ada.Text_IO.Put_Line
           (Image (Coded.Frames) & " frames, demux " & Milliseconds (Read_Time) & " ms, decode "
            & Milliseconds (Coded.Decode) & " ms, render " & Milliseconds (Coded.Render) & " ms, parts"
            & Coded.Parts'Image & (if Failure = Null_Unbounded_String then "" else ", " & To_String (Failure)));
      end;
   end Decode_One_File;

   Results     : Measurement_Vectors.Vector;
   Started     : constant Ada.Calendar.Time := Ada.Calendar.Clock;
   Load_Before : constant String := Load_Average;
   Failed      : Boolean := False;
begin
   if Root = "" then
      Ada.Text_IO.Put_Line ("benchmark_video: run inside the videolib repository");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   if Ada.Command_Line.Argument_Count >= 2 and then Ada.Command_Line.Argument (1) = "--file" then
      Decode_One_File
        (Ada.Command_Line.Argument (2),
         (if Ada.Command_Line.Argument_Count >= 3 and then Ada.Command_Line.Argument (3) /= "--card"
          then Positive'Value (Ada.Command_Line.Argument (3)) else 1));
      return;
   end if;
   if Project_Tools.Processes.Has_Argument ("--check-record") then
      if Check_Record > 0 then
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end if;
      return;
   end if;
   if Write and then (Runs < 5 or else Build_Mode /= "release" or else Only /= "") then
      Ada.Text_IO.Put_Line ("benchmark_video: --write needs at least five runs, all datasets and the release build"
                            & " (VIDEOLIB_BUILD_MODE=release)");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   for Count of Worker_Counts loop
      if Count > Most_Workers + 1 then
         Ada.Text_IO.Put_Line ("benchmark_video: at most" & Natural'Image (Most_Workers + 1) & " workers");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
   end loop;
   if Watched then
      if Hours = 0 or else not Videolib_Machine_Load.Is_Known (Videolib_Machine_Load.Now) then
         Ada.Text_IO.Put_Line ("benchmark_video: --quiet needs a number of hours, and Linux");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
      Say ("waiting until other programs are quiet");
      Wait_For_Quiet;
   end if;
   for Index in Cases.Cases'Range loop
      exit when Gave_Up;
      declare
         Item : constant Cases.Case_Info := Cases.Cases (Index);
      begin
         if Only = "" or else Ada.Strings.Fixed.Index (Item.Name.all, Only) > 0 then
            if not Ada.Directories.Exists (Data_Dir & "/" & Item.Name.all) then
               Ada.Text_IO.Put_Line ("benchmark_video: missing " & Item.Name.all & " (run make_benchmark_samples)");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            for Count of Worker_Counts loop
               if Count = 1 or else Cases.Parallel (Item.Codec) then
                  declare
                     M : constant Measurement := Measure (Index, Count);
                  begin
                     exit when Gave_Up;
                     Say
                       (Item.Name.all & " workers" & Count'Image & ": decode " & Fixed (Decode_Rate (M), 1)
                        & " fps, end-to-end " & Fixed (Play_Rate (M), 1) & " fps, dropped" & M.Dropped'Image
                        & (if M.Failure = Null_Unbounded_String then "" else ", failed: " & To_String (M.Failure)));
                     Failed := Failed or else M.Failure /= Null_Unbounded_String;
                     Results.Append (M);
                  end;
               end if;
            end loop;
         end if;
      end;
   end loop;
   if Gave_Up then
      Say ("benchmark_video: other programs were not quiet for long enough within" & Hours'Image
           & " h; nothing is written");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   declare
      Doc : constant String := Markdown (Results, Started, Load_Before);
   begin
      if Write then
         Write_Text (Record_MD, Doc);
      else
         Ada.Text_IO.Put (Doc);
      end if;
   end;
   if JSON_Path /= "" then
      Write_Text (JSON_Path, JSON (Results));
   end if;
   if Failed then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Benchmark_Video;
