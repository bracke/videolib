with Ada.Unchecked_Deallocation;
with Videolib.Internal.Filter_Rows;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Picture_Filters;
with Videolib.Internal.Picture_Kernels;
with Videolib.Internal.Picture_Tones;
with Videolib.Pixel_Formats;

package body Videolib.Filters is

   package Frames renames Videolib.Frames;
   package Pictures renames Videolib.Internal.Picture_Filters;
   package TS renames Videolib.Timestamps;
   package Worker_Pools renames Videolib.Internal.Worker_Pools;
   package Work_Budget renames Videolib.Internal.Work_Budget;

   use type Videolib.Pixel_Formats.Pixel_Format;
   use type Worker_Pools.Pool_Access;

   procedure Free is new Ada.Unchecked_Deallocation (Worker_Pools.Pool, Worker_Pools.Pool_Access);

   ---------------------------------------------------------------------------------------------------------------
   --  Settings.

   function Check (Item : Filter; Bounds : Videolib.Limits.Limit_Set) return Status_Code is
   begin
      case Item.Kind is
         when Crop | Scale =>
            return (if Item.Width > Bounds.Max_Side or else Item.Height > Bounds.Max_Side
                      or else Positive_64 (Item.Width) * Positive_64 (Item.Height) > Bounds.Max_Frame_Pixels
                    then Over_Limit else Ok);
         when Overlay =>
            if Frames.Is_Null (Item.Picture)
              or else Frames.Info (Item.Picture).Layout.Format /= Videolib.Pixel_Formats.RGBA_32
            then
               return Invalid_Argument;
            end if;
            return (if Frames.Info (Item.Picture).Visible_Width > Bounds.Max_Side
                      or else Frames.Info (Item.Picture).Visible_Height > Bounds.Max_Side
                    then Over_Limit else Ok);
         when Fade =>
            return (if Item.Length > 0 then Ok else Invalid_Argument);
         when others =>
            return Ok;
      end case;
   end Check;

   procedure Configure
     (Item    : in out Chain;
      Filters : Filter_List;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token;
      Workers : Positive := 4) is
   begin
      Close (Item);
      if not Videolib.Limits.Is_Valid (Bounds) or else Natural (Filters.Length) > Max_Filters then
         Status := Invalid_Argument;
         return;
      elsif Workers - 1 > Bounds.Max_Workers then
         Status := Over_Limit;
         return;
      end if;
      for F of Filters loop
         Status := Check (F, Bounds);
         if Status /= Ok then
            return;
         end if;
      end loop;
      Item.Filters := Filters;
      Item.Bounds := Bounds;
      Item.Account := Videolib.Internal.Memory_Budget.Create (Bounds.Max_Session_Memory);
      Item.Work := Work_Budget.Start (Bounds.Max_Work_Units, Token);
      if Workers > 1 and then not Filters.Is_Empty then
         Item.Pool := new Worker_Pools.Pool;
         Worker_Pools.Start (Item.Pool.all, Workers - 1);
      end if;
      Item.Ready := True;
      Status := Ok;
   end Configure;

   ---------------------------------------------------------------------------------------------------------------
   --  Times.

   --  A frame that shares the samples of another and is told of differently.
   function Told (Item : Frames.Frame; Info : Frames.Frame_Info) return Frames.Frame is
   begin
      return Copy : Frames.Frame := Item do
         Videolib.Internal.Frame_Bridge.Update (Copy, Info);
      end return;
   end Told;

   --  Give Info the part of a span that begins at First in the base of Info: from Index / Parts of it to
   --  (Index + 1) / Parts. Nothing changes when the times are not known or have no room for the finer base.
   procedure Take_Part (Info : in out Frames.Frame_Info; First, Length : TS.Timestamp; Index, Parts : Natural) is
      Room : constant := 2 ** 56;
   begin
      if First.Known and then Length.Known and then First.Value in -Room .. Room and then Length.Value in 0 .. Room
        and then Info.Time_Base.Denominator <= Room
      then
         Info.PTS := TS.At_Tick (First.Value * Tick (Parts) + Length.Value * Tick (Index));
         Info.Duration := Length;
         Info.Time_Base := TS.Make (Info.Time_Base.Numerator, Info.Time_Base.Denominator * Positive_64 (Parts));
      end if;
   end Take_Part;

   --  The presentation time in nanoseconds.
   procedure Time_Of (Item : Frames.Frame; Time : out Tick; Status : out Status_Code) is
      Info : constant Frames.Frame_Info := Frames.Info (Item);
   begin
      Time := 0;
      if Info.PTS.Known then
         TS.To_Nanoseconds (Info.PTS.Value, Info.Time_Base, Time, Status);
      else
         Status := Timestamp_Unavailable;
      end if;
   end Time_Of;

   ---------------------------------------------------------------------------------------------------------------
   --  The filters at work. Each takes a frame and hands its results to the filter after it.

   procedure Feed (Item : in out Chain; Index : Positive; Frame : Frames.Frame; Status : in out Status_Code);

   --  Run a filter that makes one frame of one frame, and hand on the result.
   generic
      with procedure Apply
        (Space : in out Videolib.Internal.Filter_Rows.Workspace; Result : out Frames.Frame; Status : out Status_Code);
   procedure Make_One (Item : in out Chain; Index : Positive; Status : in out Status_Code);

   procedure Make_One (Item : in out Chain; Index : Positive; Status : in out Status_Code) is
      Space  : Videolib.Internal.Filter_Rows.Workspace := (Item.Account, Item.Work, Item.Pool);
      Result : Frames.Frame;
   begin
      Apply (Space, Result, Status);
      Item.Work := Space.Work;
      if Status = Ok then
         Feed (Item, Index + 1, Result, Status);
      end if;
   end Make_One;

   --  Deinterlace one frame with what is known of its neighbours.
   procedure Deinterlace_One
     (Item          : in out Chain;
      Index         : Positive;
      Before, Frame : Frames.Frame;
      After         : Frames.Frame;
      Status        : in out Status_Code)
   is
      Settings : constant Filter := Item.Filters (Index);
      Info     : constant Frames.Frame_Info := Frames.Info (Frame);
      Both     : constant Boolean :=
        Settings.Rate = Field_Rate and then Settings.Method /= Blend and then Info.PTS.Known
        and then Info.Duration.Known and then Info.Duration.Value > 0;

      procedure One_Picture (Second : Boolean) is
         procedure Apply
           (Space  : in out Videolib.Internal.Filter_Rows.Workspace;
            Result : out Frames.Frame;
            Status : out Status_Code);
         procedure Apply
           (Space  : in out Videolib.Internal.Filter_Rows.Workspace;
            Result : out Frames.Frame;
            Status : out Status_Code)
         is
            Made : Frames.Frame_Info;
         begin
            Pictures.Deinterlace
              (Before, Frame, After, Info.Top_First /= Second, Settings.Method, Space, Result, Status);
            if Status = Ok and then Both then
               Made := Frames.Info (Result);
               Take_Part (Made, Info.PTS, Info.Duration, (if Second then 1 else 0), 2);
               Made.Keyframe := Info.Keyframe and then not Second;
               Result := Told (Result, Made);
            end if;
         end Apply;
         procedure Run is new Make_One (Apply);
      begin
         Run (Item, Index, Status);
      end One_Picture;
   begin
      if not Info.Interlaced then
         Feed (Item, Index + 1, Frame, Status);
         return;
      end if;
      One_Picture (Second => False);
      if Both and then Status = Ok then
         One_Picture (Second => True);
      end if;
   end Deinterlace_One;

   procedure Feed_Deinterlace
     (Item : in out Chain; Index : Positive; Frame : Frames.Frame; Status : in out Status_Code)
   is
      Memory : Filter_Memory renames Item.Memories (Index);
      Nobody : constant Frames.Frame := Frames.Null_Frame;
   begin
      if Item.Filters (Index).Method /= Adaptive then
         Deinterlace_One (Item, Index, Nobody, Frame, Nobody, Status);
         return;
      end if;
      if not Memory.Waiting.Is_Empty then
         declare
            Held : constant Frames.Frame := Memory.Waiting.First_Element;
         begin
            Memory.Waiting.Clear;
            Deinterlace_One (Item, Index, Memory.Before, Held, Frame, Status);
            Memory.Before := Held;
         end;
      end if;
      if Status /= Ok then
         return;
      elsif Frames.Info (Frame).Interlaced then
         Memory.Waiting.Append (Frame);
      else
         Memory.Before := Frame;
         Feed (Item, Index + 1, Frame, Status);
      end if;
   end Feed_Deinterlace;

   --  Hand on the oldest frame that waits in Restore_Film.
   procedure Pass_First (Item : in out Chain; Index : Positive; Status : in out Status_Code) is
      Memory : Filter_Memory renames Item.Memories (Index);
      Held   : constant Frames.Frame := Memory.Waiting.First_Element;
   begin
      Memory.Waiting.Delete_First;
      Memory.Changes (1 .. 4) := Memory.Changes (2 .. 5);
      Memory.Before := Held;
      Feed (Item, Index + 1, Held, Status);
   end Pass_First;

   --  Film in 60 fields: of four pictures A, B, C and D the five frames hold the fields AA, BB, BC, CD and DD, the
   --  first field of the third frame repeats that of the second, and the second field of the fifth that of the
   --  fourth.
   function Is_Film (Memory : Filter_Memory) return Boolean is
      Top_First : constant Boolean := Frames.Info (Memory.Waiting.First_Element).Top_First;

      function First_Field (Frame : Positive) return Natural_64 is
        (if Top_First then Memory.Changes (Frame).Upper else Memory.Changes (Frame).Lower);
      function Second_Field (Frame : Positive) return Natural_64 is
        (if Top_First then Memory.Changes (Frame).Lower else Memory.Changes (Frame).Upper);

      --  Whether the first is a repeated field and the other is not: a third of its change at most, and that is
      --  half a code at least.
      function Repeats (One, Other : Natural_64) return Boolean is (Other >= 128 and then 3 * One <= Other);
      --  Once film was found, still scenes, where everything repeats, belong to it: a quarter of a code at most.
      function Agrees (One, Other : Natural_64) return Boolean is (One <= 64 or else 3 * One <= Other);
   begin
      if (for some F of Memory.Waiting => Frames.Info (F).Top_First /= Top_First) then
         return False;
      elsif Memory.Locked then
         return Agrees (First_Field (3), Second_Field (3)) and then Agrees (Second_Field (5), First_Field (5));
      end if;
      return Repeats (First_Field (3), Second_Field (3)) and then Repeats (Second_Field (5), First_Field (5))
        and then (for all I in 2 .. 5 =>
                    (I = 3 or else not Repeats (First_Field (I), Second_Field (I)))
                    and then (I = 5 or else not Repeats (Second_Field (I), First_Field (I))));
   end Is_Film;

   --  Make four pictures of the five frames waiting.
   procedure Give_Film (Item : in out Chain; Index : Positive; Status : in out Status_Code) is
      Memory : Filter_Memory renames Item.Memories (Index);
      Five   : array (1 .. 5) of Frames.Frame;
      Next   : Natural := 0;
      First  : TS.Timestamp := TS.Unknown;
      Length : TS.Timestamp := TS.Unknown;

      procedure Give (Picture : Frames.Frame; Number : Natural) is
         Info : Frames.Frame_Info := Frames.Info (Picture);
      begin
         if Status = Ok then
            Info.Interlaced := False;
            Info.Top_First := True;
            Take_Part (Info, First, Length, Number, 4);
            Feed (Item, Index + 1, Told (Picture, Info), Status);
         end if;
      end Give;
   begin
      for F of Memory.Waiting loop
         Next := Next + 1;
         Five (Next) := F;
      end loop;
      Memory.Waiting.Clear;
      Memory.Before := Five (5);
      declare
         use type TS.Time_Base;
         From : constant Frames.Frame_Info := Frames.Info (Five (1));
         To   : constant Frames.Frame_Info := Frames.Info (Five (5));
         Room : constant := 2 ** 60;
      begin
         if From.PTS.Known and then To.PTS.Known and then To.Duration.Known and then From.Time_Base = To.Time_Base
           and then From.PTS.Value in -Room .. Room and then To.PTS.Value in From.PTS.Value .. Room
           and then To.Duration.Value in 0 .. Room
         then
            First := From.PTS;
            Length := TS.At_Tick (To.PTS.Value - From.PTS.Value + To.Duration.Value);
         end if;
      end;
      Give (Five (1), 0);
      Give (Five (2), 1);
      if Status = Ok then
         declare
            Top_First : constant Boolean := Frames.Info (Five (3)).Top_First;
            Space     : Videolib.Internal.Filter_Rows.Workspace := (Item.Account, Item.Work, Item.Pool);
            Third     : Frames.Frame;
         begin
            --  The second field of the third frame and the first field of the fourth.
            Pictures.Weave
              (Upper  => (if Top_First then Five (4) else Five (3)),
               Lower  => (if Top_First then Five (3) else Five (4)),
               Space  => Space,
               Result => Third,
               Status => Status);
            Item.Work := Space.Work;
            if Status = Ok then
               Give (Third, 2);
            end if;
         end;
      end if;
      Give (Five (5), 3);
   end Give_Film;

   procedure Feed_Film
     (Item : in out Chain; Index : Positive; Frame : Frames.Frame; Status : in out Status_Code)
   is
      Memory : Filter_Memory renames Item.Memories (Index);
      Last   : constant Frames.Frame :=
        (if Memory.Waiting.Is_Empty then Memory.Before else Memory.Waiting.Last_Element);
      Change : Field_Changes := (others => Natural_64'Last / 4);
   begin
      if not Frames.Info (Frame).Interlaced
        or else (not Frames.Is_Null (Last) and then not Pictures.Alike (Last, Frame))
      then
         --  Nothing before it belongs together with it.
         while Status = Ok and then not Memory.Waiting.Is_Empty loop
            Pass_First (Item, Index, Status);
         end loop;
         Memory.Locked := False;
         if Status = Ok and then not Frames.Info (Frame).Interlaced then
            Memory.Before := Frames.Null_Frame;
            Feed (Item, Index + 1, Frame, Status);
            return;
         end if;
      elsif not Frames.Is_Null (Last) then
         Work_Budget.Charge
           (Item.Work, Natural_64 (Frames.Info (Frame).Visible_Width) * Natural_64 (Frames.Info (Frame).Visible_Height),
            Status);
         if Status = Ok then
            Pictures.Compare_Fields (Last, Frame, Change.Upper, Change.Lower);
         end if;
      end if;
      if Status /= Ok then
         return;
      end if;
      Memory.Waiting.Append (Frame);
      Memory.Changes (Positive (Memory.Waiting.Length)) := Change;
      if Natural (Memory.Waiting.Length) = 5 then
         if Is_Film (Memory) then
            Memory.Locked := True;
            Give_Film (Item, Index, Status);
         else
            Memory.Locked := False;
            Pass_First (Item, Index, Status);
         end if;
      end if;
   end Feed_Film;

   --  The time of a frame of Change_Rate, in nanoseconds.
   procedure Rate_Time
     (Settings : Filter; Origin : Tick; Number : Natural_64; Time : out Tick; Status : out Status_Code)
   is
      Along : Tick;
   begin
      Time := 0;
      TS.Rescale (Tick (Number), TS.Make (Positive_64 (Settings.Seconds), Positive_64 (Settings.Frames_Per)),
                  TS.Nanoseconds, Along, Status);
      if Status = Ok then
         TS.Add (Origin, Along, Time, Status);
      end if;
   end Rate_Time;

   --  Repeat the frame that Change_Rate holds until a time.
   procedure Give_Until (Item : in out Chain; Index : Positive; Stop : Tick; Status : in out Status_Code) is
      Memory     : Filter_Memory renames Item.Memories (Index);
      Settings   : constant Filter := Item.Filters (Index);
      Info       : Frames.Frame_Info := Frames.Info (Memory.Before);
      Time, Next : Tick;
   begin
      loop
         Rate_Time (Settings, Memory.Origin.Value, Memory.Next_Index, Time, Status);
         exit when Status /= Ok or else Time >= Stop;
         Rate_Time (Settings, Memory.Origin.Value, Memory.Next_Index + 1, Next, Status);
         exit when Status /= Ok;
         Work_Budget.Charge (Item.Work, 1_000, Status);
         exit when Status /= Ok;
         Info.PTS := TS.At_Tick (Time);
         Info.Duration := TS.At_Tick (Next - Time);
         Info.Time_Base := TS.Nanoseconds;
         Memory.Next_Index := Memory.Next_Index + 1;
         Feed (Item, Index + 1, Told (Memory.Before, Info), Status);
         exit when Status /= Ok;
         Info.Keyframe := False;
      end loop;
   end Give_Until;

   procedure Feed_Rate
     (Item : in out Chain; Index : Positive; Frame : Frames.Frame; Status : in out Status_Code)
   is
      Memory : Filter_Memory renames Item.Memories (Index);
      Time   : Tick;
   begin
      Time_Of (Frame, Time, Status);
      if Status /= Ok then
         return;
      elsif Frames.Is_Null (Memory.Before) then
         Memory.Origin := TS.At_Tick (Time);
         Memory.Next_Index := 0;
      else
         Give_Until (Item, Index, Time, Status);
      end if;
      Memory.Before := Frame;
   end Feed_Rate;

   procedure Feed_Fade
     (Item : in out Chain; Index : Positive; Frame : Frames.Frame; Status : in out Status_Code)
   is
      Settings : constant Filter := Item.Filters (Index);
      Time     : Tick;
      Since    : Tick;
      Level    : Share;
   begin
      Time_Of (Frame, Time, Status);
      if Status /= Ok then
         return;
      end if;
      if Time <= Settings.Start then
         Level := 0;
      else
         TS.Subtract (Time, Settings.Start, Since, Status);
         Level :=
           (if Status /= Ok or else Since >= Settings.Length then 256
            else Share (Long_Float'Floor (256.0 * Long_Float (Since) / Long_Float (Settings.Length) + 0.5)));
         Status := Ok;
      end if;
      if Settings.Direction = Fade_Out then
         Level := 256 - Level;
      end if;
      if Level = 256 then
         Feed (Item, Index + 1, Frame, Status);
         return;
      end if;
      declare
         procedure Apply
           (Space  : in out Videolib.Internal.Filter_Rows.Workspace;
            Result : out Frames.Frame;
            Status : out Status_Code);
         procedure Apply
           (Space  : in out Videolib.Internal.Filter_Rows.Workspace;
            Result : out Frames.Frame;
            Status : out Status_Code) is
         begin
            Videolib.Internal.Picture_Tones.Fade (Frame, Level, Space, Result, Status);
         end Apply;
         procedure Run is new Make_One (Apply);
      begin
         Run (Item, Index, Status);
      end;
   end Feed_Fade;

   --  Whether a filter would give the frame as it is.
   function Idle (Settings : Filter; Info : Frames.Frame_Info) return Boolean is
     (case Settings.Kind is
         when Crop => Settings.Left = 0 and then Settings.Top = 0 and then Settings.Width = Info.Visible_Width
                      and then Settings.Height = Info.Visible_Height,
         when Scale => Settings.Width = Info.Visible_Width and then Settings.Height = Info.Visible_Height,
         when Adjust => Settings.Brightness = 0 and then Settings.Contrast = 256 and then Settings.Saturation = 256
                        and then Settings.Gamma = 256,
         when Sharpen => Settings.Amount = 0,
         when Denoise => Settings.Strength = 0,
         when Overlay => Settings.Opacity = 0,
         when others => False);

   procedure Feed (Item : in out Chain; Index : Positive; Frame : Frames.Frame; Status : in out Status_Code) is
   begin
      if Index > Natural (Item.Filters.Length) then
         Item.Results.Append (Frame);
         return;
      end if;
      declare
         Settings : constant Filter := Item.Filters (Index);

         procedure Apply
           (Space  : in out Videolib.Internal.Filter_Rows.Workspace;
            Result : out Frames.Frame;
            Status : out Status_Code);
         procedure Apply
           (Space  : in out Videolib.Internal.Filter_Rows.Workspace;
            Result : out Frames.Frame;
            Status : out Status_Code)
         is
            package Kernels renames Videolib.Internal.Picture_Kernels;
            package Tones renames Videolib.Internal.Picture_Tones;
         begin
            case Settings.Kind is
               when Crop =>
                  Pictures.Crop (Frame, Settings.Left, Settings.Top, Settings.Width, Settings.Height, Space, Result,
                                 Status);
               when Scale =>
                  Kernels.Scale (Frame, Settings.Width, Settings.Height, Settings.Kernel, Space, Result, Status);
               when Rotate =>
                  Pictures.Rotate (Frame, Settings.By, Space, Result, Status);
               when Mirror =>
                  Pictures.Mirror (Frame, Settings.Axis, Space, Result, Status);
               when Adjust =>
                  Tones.Adjust (Frame, Settings.Brightness, Settings.Contrast, Settings.Saturation, Settings.Gamma,
                                Space, Result, Status);
               when Sharpen =>
                  Kernels.Sharpen (Frame, Settings.Radius, Settings.Amount, Space, Result, Status);
               when Blur =>
                  Kernels.Blur (Frame, Settings.Radius, Space, Result, Status);
               when Denoise =>
                  Pictures.Denoise (Item.Memories (Index).Before, Frame, Settings.Strength, Space, Result, Status);
                  Item.Memories (Index).Before := Frame;
               when Overlay =>
                  Tones.Overlay (Frame, Settings.Picture, Settings.X, Settings.Y, Settings.Opacity, Space, Result,
                                 Status);
               when Deinterlace | Restore_Film | Fade | Change_Rate =>
                  raise Program_Error with "a filter of several frames";
            end case;
         end Apply;
         procedure Run is new Make_One (Apply);
      begin
         case Settings.Kind is
            when Deinterlace =>
               Feed_Deinterlace (Item, Index, Frame, Status);
            when Restore_Film =>
               Feed_Film (Item, Index, Frame, Status);
            when Fade =>
               Feed_Fade (Item, Index, Frame, Status);
            when Change_Rate =>
               Feed_Rate (Item, Index, Frame, Status);
            when others =>
               if Idle (Settings, Frames.Info (Frame)) then
                  Feed (Item, Index + 1, Frame, Status);
               else
                  Run (Item, Index, Status);
               end if;
         end case;
      end;
   end Feed;

   --  Give what a filter holds back.
   procedure Flush (Item : in out Chain; Index : Positive; Status : in out Status_Code) is
      Memory : Filter_Memory renames Item.Memories (Index);
   begin
      case Item.Filters (Index).Kind is
         when Deinterlace =>
            if not Memory.Waiting.Is_Empty then
               declare
                  Held : constant Frames.Frame := Memory.Waiting.First_Element;
               begin
                  Memory.Waiting.Clear;
                  Deinterlace_One (Item, Index, Memory.Before, Held, Frames.Null_Frame, Status);
               end;
            end if;
         when Restore_Film =>
            while Status = Ok and then not Memory.Waiting.Is_Empty loop
               Pass_First (Item, Index, Status);
            end loop;
         when Change_Rate =>
            if not Frames.Is_Null (Memory.Before) then
               declare
                  Info       : constant Frames.Frame_Info := Frames.Info (Memory.Before);
                  Time, Stop : Tick;
               begin
                  Time_Of (Memory.Before, Time, Status);
                  if Status = Ok then
                     --  The last frame is shown for its duration; not known, it is given once if its time was not
                     --  reached before.
                     Stop := Time;
                     if Info.Duration.Known then
                        TS.To_Nanoseconds (Info.Duration.Value, Info.Time_Base, Stop, Status);
                        if Status = Ok then
                           TS.Add (Time, Stop, Stop, Status);
                        end if;
                     end if;
                     if Status = Ok then
                        Give_Until (Item, Index, (if Stop > Time then Stop else Time + 1), Status);
                     end if;
                  end if;
               end;
            end if;
         when others =>
            null;
      end case;
   end Flush;

   ---------------------------------------------------------------------------------------------------------------
   --  Taking and giving.

   procedure Fail (Item : in out Chain; Status : Status_Code) is
   begin
      if Status /= Ok then
         Item.Failed_With := Status;
      end if;
   end Fail;

   procedure Push (Item : in out Chain; Frame : Videolib.Frames.Frame; Status : out Status_Code) is
   begin
      if not Item.Ready or else Item.Finished or else Item.Failed_With /= Ok then
         Status := Invalid_State;
      elsif Frames.Is_Null (Frame) then
         Status := Invalid_Argument;
      elsif not Item.Results.Is_Empty then
         Status := Need_Output;
      else
         Status := Ok;
         Work_Budget.Restart (Item.Work);
         Feed (Item, 1, Frame, Status);
         Fail (Item, Status);
      end if;
   end Push;

   procedure Pull (Item : in out Chain; Frame : out Videolib.Frames.Frame; Status : out Status_Code) is
   begin
      Frame := Frames.Null_Frame;
      if not Item.Ready then
         Status := Invalid_State;
      elsif not Item.Results.Is_Empty then
         Frame := Item.Results.First_Element;
         Item.Results.Delete_First;
         Status := Ok;
      elsif Item.Failed_With /= Ok then
         Status := Item.Failed_With;
      else
         Status := (if Item.Finished then End_Of_Stream else Need_Input);
      end if;
   end Pull;

   procedure Finish (Item : in out Chain; Status : out Status_Code) is
   begin
      if not Item.Ready or else Item.Failed_With /= Ok then
         Status := Invalid_State;
         return;
      end if;
      Status := Ok;
      if not Item.Finished then
         Item.Finished := True;
         Work_Budget.Restart (Item.Work);
         for Index in 1 .. Natural (Item.Filters.Length) loop
            Flush (Item, Index, Status);
            exit when Status /= Ok;
         end loop;
         Fail (Item, Status);
      end if;
   end Finish;

   procedure Reset (Item : in out Chain) is
   begin
      for Memory of Item.Memories loop
         Memory.Before := Frames.Null_Frame;
         Memory.Waiting.Clear;
         Memory.Changes := [others => <>];
         Memory.Locked := False;
         Memory.Next_Index := 0;
         Memory.Origin := TS.Unknown;
      end loop;
      Item.Results.Clear;
      Item.Finished := False;
      Item.Failed_With := Ok;
   end Reset;

   procedure Close (Item : in out Chain) is
   begin
      Reset (Item);
      Item.Filters.Clear;
      if Item.Pool /= null then
         Worker_Pools.Stop (Item.Pool.all);
         Free (Item.Pool);
      end if;
      Item.Ready := False;
   end Close;

   function Is_Configured (Item : Chain) return Boolean is (Item.Ready);

   procedure Accounting (Item : Chain; Live : out Byte_Count; Peak : out Byte_Count) is
   begin
      Live := (if Item.Ready then Item.Account.Live else 0);
      Peak := (if Item.Ready then Item.Account.Peak else 0);
   end Accounting;

   overriding procedure Finalize (Item : in out Chain) is
   begin
      Close (Item);
   end Finalize;

end Videolib.Filters;
