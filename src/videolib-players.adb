with Ada.Real_Time;
with Ada.Unchecked_Deallocation;
with Audiolib;
with Audiolib.Buffers;
with Audiolib.Descriptions;
with Audiolib.Playback;
with Videolib.Audio;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Seeking;
with Videolib.Timestamps;

package body Videolib.Players is

   use Ada.Strings.Unbounded;
   use type Ada.Real_Time.Time;
   use type Ada.Real_Time.Time_Span;
   use type Audiolib.Status_Code;
   use type Audiolib.Frame_Count;
   use type Videolib.Playback.Event_Kind;

   type Order is (None, Pause_Order, Resume_Order, Seek_Order, Stop_Order);

   --  What the caller and the playing task share.
   protected type Control is
      procedure Give (Value : Order; Target : Tick := 0);
      procedure Take (Value : out Order; Target : out Tick);
      procedure Set (Value : Player_State; Why : Status_Code := Ok);
      procedure Set_Position (Where : Tick; Heard : Boolean);
      procedure Publish (Frame : Videolib.Frames.Frame);
      function Get_State return Player_State;
      function Get_Position return Tick;
      function Get_Heard return Boolean;
      function Get_Serial return Natural;
      function Get_Failure return Status_Code;
      procedure Get_Frame (Frame : out Videolib.Frames.Frame);
   private
      Pending : Order := None;
      Wanted  : Tick := 0;
      Current : Player_State := Idle;
      Where_Now : Tick := 0;
      Heard_Now : Boolean := False;
      Shown   : Videolib.Frames.Frame;
      Count   : Natural := 0;
      Why_Not : Status_Code := Ok;
   end Control;

   type Data_Access is access Byte_Array;
   type Feed_Access is access all Videolib.Feeds.Packet_Feed'Class;

   --  How a playing task starts.
   type Start_Request is record
      Data   : Data_Access;
      Packets : Feed_Access := null;
      Path   : Ada.Strings.Unbounded.Unbounded_String;
      Name   : Ada.Strings.Unbounded.Unbounded_String;
      Sound  : Boolean := True;
      Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Filters : Videolib.Filters.Filter_List;
      Card   : Videolib.Cards.Card_Use := Videolib.Cards.Off;
   end record;

   task type Runner (Link : not null access Control) is
      entry Begin_Play (Request : Start_Request);
      entry Opened (Status : out Status_Code);
   end Runner;

   protected body Control is

      procedure Give (Value : Order; Target : Tick := 0) is
      begin
         if Pending /= Stop_Order then
            Pending := Value;
            Wanted := Target;
         end if;
      end Give;

      procedure Take (Value : out Order; Target : out Tick) is
      begin
         Value := Pending;
         Target := Wanted;
         Pending := None;
      end Take;

      procedure Set (Value : Player_State; Why : Status_Code := Ok) is
      begin
         Current := Value;
         Why_Not := Why;
      end Set;

      procedure Set_Position (Where : Tick; Heard : Boolean) is
      begin
         Where_Now := Where;
         Heard_Now := Heard;
      end Set_Position;

      procedure Publish (Frame : Videolib.Frames.Frame) is
      begin
         Shown := Frame;
         Count := (if Count = Natural'Last then 0 else Count + 1);
      end Publish;

      function Get_State return Player_State is (Current);

      function Get_Position return Tick is (Where_Now);

      function Get_Heard return Boolean is (Heard_Now);

      function Get_Serial return Natural is (Count);

      function Get_Failure return Status_Code is (Why_Not);

      procedure Get_Frame (Frame : out Videolib.Frames.Frame) is
      begin
         Frame := Shown;
      end Get_Frame;

   end Control;

   --  The clock the session runs on: the playing task moves it on by the sound heard while sound is heard,
   --  else by elapsed time, and never back.
   type Task_Clock is limited new Videolib.Playback.Clock with record
      Value : Tick := 0 with Atomic;
   end record;

   overriding function Now (Item : Task_Clock) return Tick is (Item.Value);

   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Data_Access);

   --  How long the clock waits for sound that is queued but not heard: once some was heard, and before.
   Most_Standstill : constant Ada.Real_Time.Time_Span := Ada.Real_Time.Milliseconds (50);
   Most_Start      : constant Ada.Real_Time.Time_Span := Ada.Real_Time.Milliseconds (1_000);

   task body Runner is
      Time    : aliased Task_Clock;
      Choices : Videolib.Playback.Session_Options := Videolib.Playback.Default_Options;
      Session : Videolib.Playback.Session;
      Sound   : Audiolib.Playback.Output;
      Samples : Audiolib.Buffers.Buffer;
      Mine    : Start_Request;
      Status  : Status_Code := Ok;
      Current : Player_State := Playing;
      Request : Order;
      Target  : Tick;
      Frame   : Videolib.Frames.Frame;
      --  The sound is wanted, an audio track is delivered, and every sample of it has been queued.
      Wanted, Delivered, Sound_Done : Boolean := False;
      Video_Done : Boolean := False;
      --  Since the output last started afresh: the media time of its first sample, and the output's count of
      --  written frames then. Fresh until the first samples after a flush.
      Fresh : Boolean := True;
      Run_Media : Tick := 0;
      Run_Base : Audiolib.Frame_Count := 0;
      --  For the clock: the frames heard and the time at its last step.
      Last_Heard : Audiolib.Frame_Count := 0;
      Last_Time : Ada.Real_Time.Time := Ada.Real_Time.Clock;
      --  When the frames heard last moved on.
      Heard_Moved : Ada.Real_Time.Time := Ada.Real_Time.Clock;

      --  Whether the sound is being heard now.
      function Hearing return Boolean is (Delivered and then Sound.Is_Open and then not Fresh);

      --  Nanoseconds of Frames at the output's rate.
      function Span (Frames : Audiolib.Frame_Count) return Tick is
        (Tick (Long_Long_Integer (Frames) * 1_000_000_000 / Long_Long_Integer (Sound.Sample_Rate)));

      --  The time of the picture shown.
      function Shown_At return Tick is
        (declare Shown : constant Videolib.Timestamps.Timestamp := Videolib.Playback.Position (Session);
         begin (if Shown.Known then Shown.Value else 0));

      --  Where the sound heard is, while it is heard, or the picture shown when that is later; else the picture.
      function Where return Tick is
        (if Hearing then Tick'Max (Run_Media + Span (Sound.Heard - Run_Base), Shown_At) else Shown_At);

      procedure Change (Value : Player_State; Why : Status_Code := Ok) is
      begin
         Current := Value;
         Link.Set (Value, Why);
      end Change;

      --  The sound is not heard from now on.
      procedure Silence is
         Ignored : Status_Code;
      begin
         if Delivered then
            Videolib.Playback.Select_Audio (Session, No_Track, Ignored);
         end if;
         Delivered := False;
         Wanted := False;
         Sound.Close;
      end Silence;

      --  What was queued is dropped; the next samples start a new run.
      procedure Drop_Queued is
      begin
         if Sound.Is_Open then
            Sound.Flush;
         end if;
         Fresh := True;
         Sound_Done := False;
      end Drop_Queued;

      --  Move the clock on: by the sound heard while it is heard, else by elapsed time; only while playing. A host
      --  may count its own delay as not yet heard once nothing is left to play, so hearing that has stood still
      --  for a twentieth of a second hands over to elapsed time. Until the first of a run is heard the pictures wait
      --  for it, a second at most: a host may take that long to start, and they would be ahead of the sound for good.
      procedure Step_Clock is
         Now : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
         Heard : constant Audiolib.Frame_Count := (if Sound.Is_Open then Sound.Heard else 0);
      begin
         if Heard /= Last_Heard then
            Heard_Moved := Now;
         end if;
         if Current = Playing then
            if Hearing and then Heard > Last_Heard then
               Time.Value := Time.Value + Span (Heard - Last_Heard);
            elsif Hearing and then Sound.Written > Heard
              and then Now - Heard_Moved < (if Heard > Run_Base then Most_Standstill else Most_Start)
            then
               null;
            elsif Now > Last_Time then
               Time.Value := Time.Value + Tick (Ada.Real_Time.To_Duration (Now - Last_Time) * 1_000_000_000);
            end if;
         end if;
         Last_Heard := Heard;
         Last_Time := Now;
      end Step_Clock;

      --  Write the samples, opening the output for their format first.
      procedure Queue (Start : Tick) is
         Format : constant Audiolib.Descriptions.Description := Videolib.Playback.Audio_Format (Session);
         Result : Audiolib.Status_Code := Audiolib.Ok;
         Begins : constant Boolean := Fresh;
      begin
         if not Sound.Is_Open then
            Sound.Open (Format.Sample_Rate, Format.Channels, To_String (Mine.Name), Result);
            Last_Heard := 0;
         end if;
         if Result = Audiolib.Ok then
            if Fresh then
               Run_Media := Start;
               Run_Base := Sound.Written;
               Fresh := False;
            end if;
            Sound.Write (Samples, Result);
            if Begins then
               --  Opening the output and handing it the first samples is no time played.
               Last_Time := Ada.Real_Time.Clock;
               Heard_Moved := Last_Time;
            end if;
         end if;
         if Result /= Audiolib.Ok then
            --  No sound output, or it failed: the video goes on silently.
            Silence;
         end if;
      end Queue;

      --  Keep a twentieth of a second of sound queued: well under what the host holds, so writing never waits and
      --  an order is obeyed at once.
      procedure Feed is
         Start : Tick;
         Gen : Generation_Number;
         Got : Status_Code;
      begin
         while Delivered and then not Sound_Done
           and then (not Sound.Is_Open
                     or else Sound.Written - Sound.Heard < Audiolib.Frame_Count (Sound.Sample_Rate / 20))
         loop
            Videolib.Playback.Next_Audio_Samples (Session, Samples, Start, Gen, Got);
            case Got is
               when Ok =>
                  Queue (Start);
               when Would_Block =>
                  exit;
               when End_Of_Stream =>
                  Sound_Done := True;
               when Malformed | Truncated | Integrity_Error =>
                  null;
               when others =>
                  Silence;
            end case;
         end loop;
      end Feed;

      --  Read the session's events: choose the first audio track, drop sound the session voided.
      procedure Read_Events is
         Event : Videolib.Playback.Event;
         Got : Status_Code;
         Chosen : Status_Code;
      begin
         loop
            Videolib.Playback.Next_Event (Session, Event, Got);
            exit when Got /= Ok;
            case Event.Kind is
               when Videolib.Playback.Audio_Not_Decoded =>
                  if Wanted and then not Delivered and then Audiolib.Playback.Output_Available then
                     Videolib.Playback.Select_Audio (Session, Event.Track, Chosen);
                     Delivered := Chosen = Ok;
                     Fresh := True;
                  end if;
               when Videolib.Playback.Audio_Flush =>
                  Drop_Queued;
               when others =>
                  null;
            end case;
         end loop;
      end Read_Events;

      --  Go on from a time: the session is moved there and the sound restarts with it.
      procedure Restart_At (Position : Tick) is
         Moved : Status_Code;
         Found : Videolib.Frames.Frame;
      begin
         Drop_Queued;
         Link.Set_Position (Position, False);
         Videolib.Playback.Seek (Session, Position, Videolib.Readers.Previous_Sync, Found, Moved);
         Video_Done := Moved = End_Of_Stream;
         if Moved = Ok then
            Link.Publish (Found);
         end if;
         Read_Events;
      end Restart_At;

      procedure Obey is
         Result : Status_Code;
      begin
         case Request is
            when Pause_Order =>
               if Current = Playing then
                  Target := Where;
                  Videolib.Playback.Pause (Session, Result);
                  Drop_Queued;
                  Run_Media := Target;
                  Change (Paused);
                  Link.Set_Position (Target, False);
               end if;
            when Resume_Order =>
               if Current = Paused then
                  Restart_At (Link.Get_Position);
               elsif Current = Ended then
                  Restart_At (0);
               end if;
               if Current in Paused | Ended then
                  Videolib.Playback.Play (Session, Result);
                  Change (Playing);
               end if;
            when Seek_Order =>
               if Current in Playing | Paused | Ended then
                  Restart_At (Target);
                  if Current = Playing then
                     Videolib.Playback.Play (Session, Result);
                  else
                     Change (Paused);
                     Link.Set_Position (Target, False);
                  end if;
               end if;
            when None | Stop_Order =>
               null;
         end case;
      end Obey;

      --  One step while playing: sound fed, clock moved on, the picture that became due published.
      procedure Play_Step is
         Got : Status_Code;
      begin
         --  The picture first: opening the sound output may take a while.
         if not Video_Done then
            Videolib.Playback.Poll (Session, Frame, Got);
            case Got is
               when Ok =>
                  Link.Publish (Frame);
               when End_Of_Stream =>
                  Video_Done := True;
               when Would_Block | Need_Output | Timestamp_Unavailable =>
                  null;
               when others =>
                  Change (Failed, Got);
            end case;
         end if;
         Feed;
         Read_Events;
         if Video_Done and then (not Hearing or else Sound_Done) then
            if Hearing then
               --  The last of the sound, and the device's own delay.
               declare
                  Ignored : Audiolib.Status_Code;
               begin
                  Sound.Drain (Ignored);
               end;
            end if;
            Change (Ended);
         end if;
      end Play_Step;
   begin
      select
         accept Begin_Play (Request : Start_Request) do
            Mine := Request;
         end Begin_Play;
      or
         terminate;
      end select;
      --  The sound output takes channels without their positions, so what it gets is stereo.
      Choices.Filters := Mine.Filters;
      Choices.Card := Mine.Card;
      Choices.Audio_Output := Videolib.Audio.Stereo_Mix;
      if Mine.Packets /= null then
         Videolib.Playback.Open_Feed
           (Session, Mine.Packets.all, Status, Options => Choices, Bounds => Mine.Bounds,
            Time => Time'Unchecked_Access);
      elsif Mine.Data = null then
         Videolib.Playback.Open_File
           (Session, To_String (Mine.Path), Status, Options => Choices,
            Bounds => Mine.Bounds, Time => Time'Unchecked_Access);
      else
         Videolib.Playback.Open_Memory (Session, Mine.Data.all, Status,
                                        Options => Choices, Bounds => Mine.Bounds,
                                        Time => Time'Unchecked_Access);
      end if;
      Free (Mine.Data);
      Wanted := Mine.Sound;
      if Status = Ok then
         Read_Events;
         Videolib.Playback.Play (Session, Status);
      end if;
      --  Playing before the caller hears that the video opened, so it never sees Idle.
      if Status = Ok then
         Change (Playing);
      end if;
      accept Opened (Status : out Status_Code) do
         Status := Runner.Status;
      end Opened;
      if Status /= Ok then
         Link.Set (Idle, Status);
      else
         Last_Time := Ada.Real_Time.Clock;
         loop
            Link.Take (Request, Target);
            exit when Request = Stop_Order;
            --  Every turn, so a pause is never counted as time played.
            Step_Clock;
            Obey;
            if Current = Playing then
               Play_Step;
               Link.Set_Position (Where, Hearing);
            end if;
            delay (if Current = Playing then 0.005 else 0.02);
         end loop;
      end if;
      Sound.Close;
      Videolib.Playback.Close (Session);
   exception
      when others =>  --  AQ: audited exception boundary. A player that fails says so and never ends the program.
         Sound.Close;
         Link.Set (Failed, Io_Error);
   end Runner;

   procedure Free_Control is new Ada.Unchecked_Deallocation (Control, Control_Access);
   procedure Free_Runner is new Ada.Unchecked_Deallocation (Runner, Runner_Access);

   --  How long stopping waits for the playing task, before and after aborting it.
   Most_Stop_Wait : constant Duration := 5.0;

   --  What reading the subtitles has come to.
   protected type Outcome is
      procedure Set (Value : Subtitle_State; Why : Status_Code);
      function State return Subtitle_State;
      function Failure return Status_Code;
   private
      Now     : Subtitle_State := Loading;
      Why_Not : Status_Code := Ok;
   end Outcome;

   protected body Outcome is

      procedure Set (Value : Subtitle_State; Why : Status_Code) is
      begin
         Now := Value;
         Why_Not := Why;
      end Set;

      function State return Subtitle_State is (Now);

      function Failure return Status_Code is (Why_Not);

   end Outcome;

   task type Subtitle_Reader (Work : not null access Subtitle_Work) is
      entry Begin_Reading (Path : String; Track : Track_Id; Service : Positive; Bounds : Videolib.Limits.Limit_Set);
   end Subtitle_Reader;
   type Reader_Access is access Subtitle_Reader;

   --  The painter belongs to the reading task until the state is no longer Loading.
   type Subtitle_Work is limited record
      Painter : Videolib.Subtitles.Drawing.Painter;
      Result  : Outcome;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
      Reader  : Reader_Access;
   end record;

   task body Subtitle_Reader is
      File   : Unbounded_String;
      Wanted : Track_Id := No_Track;
      Which  : Positive := 1;
      Limits : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Status : Status_Code;
   begin
      select
         accept Begin_Reading
           (Path : String; Track : Track_Id; Service : Positive; Bounds : Videolib.Limits.Limit_Set)
         do
            File := To_Unbounded_String (Path);
            Wanted := Track;
            Which := Service;
            Limits := Bounds;
         end Begin_Reading;
      or
         terminate;
      end select;
      Work.Painter.Load_File (To_String (File), Wanted, Status, Which, Limits, Work.Token);
      if Status = Ok then
         Work.Painter.Add_System_Fonts;
      end if;
      Work.Result.Set ((if Status = Ok then Shown else Unavailable), Status);
   exception
      when others =>  --  AQ: audited exception boundary. Subtitles that cannot be read never end the program.
         Work.Result.Set (Unavailable, Io_Error);
   end Subtitle_Reader;

   procedure Free_Work is new Ada.Unchecked_Deallocation (Subtitle_Work, Subtitle_Access);
   procedure Free_Reader is new Ada.Unchecked_Deallocation (Subtitle_Reader, Reader_Access);

   procedure Hide_Subtitles (Item : in out Player) is
      Ended : Boolean := True;
   begin
      if Item.Words = null then
         return;
      end if;
      Item.Words.Token.Cancel;
      if Item.Words.Reader /= null then
         for Step in 1 .. Natural (Most_Stop_Wait / 0.002) loop
            exit when Item.Words.Reader'Terminated;
            delay 0.002;
         end loop;
         Ended := Item.Words.Reader'Terminated;
         if Ended then
            Free_Reader (Item.Words.Reader);
         end if;
      end if;
      if Ended then
         Free_Work (Item.Words);
      else
         --  Never freed while the task may still use it.
         Item.Words := null;
      end if;
   end Hide_Subtitles;

   procedure Show_Subtitles
     (Item : in out Player; Track : Track_Id; Status : out Status_Code; Service : Positive := 1) is
   begin
      if Item.Worker = null or else Length (Item.Path) = 0 then
         Status := Invalid_State;
         return;
      end if;
      Hide_Subtitles (Item);
      Item.Words := new Subtitle_Work;
      Item.Words.Reader := new Subtitle_Reader (Item.Words);
      Item.Words.Reader.Begin_Reading (To_String (Item.Path), Track, Service, Item.Bounds);
      Status := Ok;
   end Show_Subtitles;

   procedure Show_Subtitles (Item : in out Player; Source : Videolib.Subtitles.Scripts.Script) is
   begin
      if Item.Worker /= null then
         Hide_Subtitles (Item);
         Item.Words := new Subtitle_Work;
         Item.Words.Painter.Use_Script (Source);
         Item.Words.Painter.Add_System_Fonts;
         Item.Words.Result.Set (Shown, Ok);
      end if;
   end Show_Subtitles;

   procedure Show_Subtitles (Item : in out Player; Source : Videolib.Subtitles.Pictures.Picture_Track) is
   begin
      if Item.Worker /= null then
         Hide_Subtitles (Item);
         Item.Words := new Subtitle_Work;
         Item.Words.Painter.Use_Pictures (Source);
         Item.Words.Result.Set (Shown, Ok);
      end if;
   end Show_Subtitles;

   function Subtitles (Item : Player) return Subtitle_State is
     (if Item.Words = null then Hidden else Item.Words.Result.State);

   function Subtitle_Failure (Item : Player) return Status_Code is
     (if Item.Words = null then Ok else Item.Words.Result.Failure);

   procedure Draw_Subtitles
     (Item    : in out Player;
      Picture : in out Imagelib.Image;
      Drawn   : out Boolean;
      Status  : out Status_Code;
      Options : Videolib.Subtitles.Drawing.Drawing_Options := Videolib.Subtitles.Drawing.Default_Options)
   is
      Frame : Videolib.Frames.Frame;
      Time  : Videolib.Timestamps.Timestamp;
      Way   : Videolib.Subtitles.Drawing.Drawing_Options := Options;
   begin
      Drawn := False;
      Status := Ok;
      if Subtitles (Item) /= Shown then
         return;
      end if;
      Current_Frame (Item, Frame);
      if Videolib.Frames.Is_Null (Frame) then
         return;
      end if;
      Time := Videolib.Seeking.Frame_Time (Frame);
      if not Time.Known then
         return;
      end if;
      if Way.Video_Height = 0 then
         declare
            Info : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Frame);
         begin
            Way.Video_Height :=
              (if Videolib.Frames.Swaps_Axes (Info.Display) then Info.Visible_Width else Info.Visible_Height);
         end;
      end if;
      Item.Words.Painter.Draw (Time.Value, Picture, Drawn, Status, Way);
   end Draw_Subtitles;

   procedure Stop (Item : in out Player) is
   begin
      Hide_Subtitles (Item);
      Item.Path := Null_Unbounded_String;
      if Item.Worker /= null then
         Item.Link.Give (Stop_Order);
         --  The task ends at its next step. One stuck in a decoder or the host is aborted, so it never holds up
         --  the program.
         for Step in 1 .. Natural (Most_Stop_Wait / 0.002) loop
            exit when Item.Worker'Terminated;
            delay 0.002;
         end loop;
         if not Item.Worker'Terminated then
            abort Item.Worker.all;
            for Step in 1 .. Natural (Most_Stop_Wait / 0.002) loop
               exit when Item.Worker'Terminated;
               delay 0.002;
            end loop;
         end if;
         if Item.Worker'Terminated then
            Free_Runner (Item.Worker);
         else
            --  Never freed while the task may still use them.
            Item.Worker := null;
            Item.Link := null;
         end if;
      end if;
      Free_Control (Item.Link);
   end Stop;

   --  Starts the task and waits until it has opened the video.
   procedure Start (Item : in out Player; Request : Start_Request; Status : out Status_Code) is
   begin
      Stop (Item);
      Item.Link := new Control;
      Item.Worker := new Runner (Item.Link);
      Item.Worker.Begin_Play (Request);
      Item.Worker.Opened (Status);
      if Status /= Ok then
         Stop (Item);
      end if;
   end Start;

   procedure Play_Memory
     (Item       : in out Player;
      Data       : Byte_Array;
      Status     : out Status_Code;
      Sound      : Boolean := True;
      Name_Shown : String := "videolib";
      Bounds     : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Filters    : Videolib.Filters.Filter_List := Videolib.Filters.Deinterlaced;
      Card       : Videolib.Cards.Card_Use := Videolib.Cards.Off)
   is
   begin
      Start (Item, (Data => new Byte_Array'(Data), Packets => null, Path => Null_Unbounded_String,
                    Name => To_Unbounded_String (Name_Shown), Sound => Sound, Bounds => Bounds,
                    Filters => Filters, Card => Card), Status);
   end Play_Memory;

   procedure Play_Feed
     (Item       : in out Player;
      Feed       : aliased in out Videolib.Feeds.Packet_Feed'Class;
      Status     : out Status_Code;
      Sound      : Boolean := True;
      Name_Shown : String := "videolib";
      Bounds     : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Filters    : Videolib.Filters.Filter_List := Videolib.Filters.Deinterlaced;
      Card       : Videolib.Cards.Card_Use := Videolib.Cards.Off)
   is
   begin
      Start (Item, (Data => null, Packets => Feed'Unchecked_Access, Path => Null_Unbounded_String,
                    Name => To_Unbounded_String (Name_Shown), Sound => Sound, Bounds => Bounds,
                    Filters => Filters, Card => Card), Status);
   end Play_Feed;

   procedure Play_File
     (Item       : in out Player;
      Path       : String;
      Status     : out Status_Code;
      Sound      : Boolean := True;
      Name_Shown : String := "videolib";
      Bounds     : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Filters    : Videolib.Filters.Filter_List := Videolib.Filters.Deinterlaced;
      Card       : Videolib.Cards.Card_Use := Videolib.Cards.Off)
   is
   begin
      Start (Item, (Data => null, Packets => null, Path => To_Unbounded_String (Path),
                    Name => To_Unbounded_String (Name_Shown), Sound => Sound, Bounds => Bounds,
                    Filters => Filters, Card => Card), Status);
      if Status = Ok then
         Item.Path := To_Unbounded_String (Path);
         Item.Bounds := Bounds;
      end if;
   end Play_File;

   procedure Pause (Item : in out Player) is
   begin
      if Item.Link /= null then
         Item.Link.Give (Pause_Order);
      end if;
   end Pause;

   procedure Resume (Item : in out Player) is
   begin
      if Item.Link /= null then
         Item.Link.Give (Resume_Order);
      end if;
   end Resume;

   procedure Seek (Item : in out Player; Position : Tick) is
   begin
      if Item.Link /= null then
         Item.Link.Give (Seek_Order, Position);
      end if;
   end Seek;

   function State (Item : Player) return Player_State is
     (if Item.Link = null then Idle else Item.Link.Get_State);

   function Position (Item : Player) return Tick is
     (if Item.Link = null then 0 else Item.Link.Get_Position);

   function Sound_Heard (Item : Player) return Boolean is
     (Item.Link /= null and then Item.Link.Get_Heard);

   function Serial (Item : Player) return Natural is
     (if Item.Link = null then 0 else Item.Link.Get_Serial);

   procedure Current_Frame (Item : Player; Frame : out Videolib.Frames.Frame) is
   begin
      if Item.Link /= null then
         Item.Link.Get_Frame (Frame);
      end if;
   end Current_Frame;

   function Failure (Item : Player) return Status_Code is
     (if Item.Link = null then Ok else Item.Link.Get_Failure);

   overriding procedure Finalize (Item : in out Player) is
   begin
      Stop (Item);
   end Finalize;

end Videolib.Players;
