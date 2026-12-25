with Ada.Exceptions;
with Ada.Real_Time;
with Ada.Unchecked_Deallocation;
with Videolib.Capabilities;
with Videolib.Pixel_Formats;
with Videolib.Tracks;

package body Videolib.Playback is

   use type Videolib.Tracks.Track_Kind;
   use type Videolib.Metadata.Repetition_Kind;
   use type Videolib.Seeking.Position_State;
   use type Videolib.Pixel_Formats.Pixel_Format;

   package TS renames Videolib.Timestamps;
   package Frames renames Videolib.Frames;
   package Nav renames Videolib.Seeking;

   Billion : constant := 1_000_000_000;

   Max_Ahead : constant := 64;

   type Item_Array is array (1 .. Max_Ahead) of Queue_Item;

   --  Commands carried out by the worker.
   type Command_Kind is (No_Command, Seek_Command, Step_Back_Command, Select_Command,
                         Shutdown_Command);

   --  A command. Resume_To is the presented position: where a track switch continues and, with Resume (the
   --  asynchronous mode), where production continues after a refusal. To_Start seeks to the first frame.
   type Command is record
      Kind      : Command_Kind := No_Command;
      Target    : Tick := 0;
      Mode      : Videolib.Readers.Seek_Mode := Videolib.Readers.Exact_At_Or_After;
      Track     : Track_Id := No_Track;
      Gen       : Generation_Number := 0;
      Resume    : Boolean := False;
      Resume_To : Videolib.Timestamps.Timestamp;
      To_Start  : Boolean := False;
   end record;

   type Reply is record
      Status : Status_Code := Ok;
      Frame  : Videolib.Frames.Frame;
   end record;

   --  Everything the caller and the worker share.
   protected type Exchange is
      --  Caller side.
      procedure Start (Capacity : Positive);
      procedure Reposition (New_Gen : Generation_Number; Item : Command);
      entry Wait_Reply (Result : out Reply);
      procedure Take (Item : out Queue_Item; Got : out Boolean);
      entry Wait_Item (Item : out Queue_Item; Got : out Boolean);
      procedure Flush (New_Gen : Generation_Number);
      function Depth return Natural;
      procedure Shutdown;
      entry Wait_Exited;
      procedure Check_Crash;
      --  Worker side.
      entry Next_Work (Item : out Command);
      procedure Put (Item : Queue_Item; Accepted : out Boolean);
      procedure Answer (Result : Reply);
      procedure Exited;
      procedure Crash (Occurrence : Ada.Exceptions.Exception_Occurrence);
   private
      Items       : Item_Array;
      First       : Positive := 1;
      Count       : Natural := 0;
      Capacity    : Positive := 3;
      Gen         : Generation_Number := 0;
      Pending     : Command;
      Has_Command : Boolean := False;
      Answer_Box  : Reply;
      Has_Answer  : Boolean := False;
      Producing   : Boolean := True;
      Finished    : Boolean := False;
      Stopping    : Boolean := False;
      Gone        : Boolean := False;
      Crashed     : Boolean := False;
      Saved       : Ada.Exceptions.Exception_Occurrence;
   end Exchange;

   type Session_Access is access all Session;

   task type Worker (Owner : not null Session_Access);



   ------------------------------------------------------------------------------------------------------------
   --  Clocks

   overriding function Now (Item : System_Clock) return Tick is
      pragma Unreferenced (Item);
      use Ada.Real_Time;
      Seconds : Seconds_Count;
      Rest    : Time_Span;
   begin
      Split (Ada.Real_Time.Clock, Seconds, Rest);
      return Tick (Seconds) * Billion + Tick (To_Duration (Rest) * Billion);
   end Now;

   overriding function Now (Item : Manual_Clock) return Tick is (Item.Value);

   procedure Set (Item : in out Manual_Clock; Value : Tick) is
   begin
      Item.Value := Value;
   end Set;

   procedure Advance (Item : in out Manual_Clock; By : Tick) is
   begin
      Item.Value := Item.Value + By;
   end Advance;

   ------------------------------------------------------------------------------------------------------------
   --  The exchange between the caller and the worker

   protected body Exchange is

      procedure Start (Capacity : Positive) is
      begin
         for I in Items'Range loop
            Items (I) := (others => <>);
         end loop;
         First := 1;
         Count := 0;
         Exchange.Capacity := Positive'Min (Start.Capacity, Max_Ahead);
         Gen := 0;
         Pending := (others => <>);
         Has_Command := False;
         Answer_Box := (others => <>);
         Has_Answer := False;
         Producing := True;
         Finished := False;
         Stopping := False;
         Gone := False;
         Crashed := False;
      end Start;

      procedure Reposition (New_Gen : Generation_Number; Item : Command) is
      begin
         --  One protected action: the worker cannot produce for the new generation before it takes the
         --  command, so nothing from the old position is ever tagged with the new generation.
         Flush (New_Gen);
         Pending := Item;
         Has_Command := True;
         Has_Answer := False;
      end Reposition;

      entry Wait_Reply (Result : out Reply) when Has_Answer or else Gone is
      begin
         if Has_Answer then
            Result := Answer_Box;
            Answer_Box := (others => <>);
            Has_Answer := False;
         else
            Result := (Status => Invalid_State, Frame => <>);
         end if;
      end Wait_Reply;

      procedure Pop (Item : out Queue_Item; Got : out Boolean) is
      begin
         if Count = 0 then
            Item := (others => <>);
            Got := False;
            return;
         end if;
         Item := Items (First);
         Items (First) := (others => <>);
         First := (if First = Max_Ahead then 1 else First + 1);
         Count := Count - 1;
         Got := True;
      end Pop;

      procedure Take (Item : out Queue_Item; Got : out Boolean) is
      begin
         Pop (Item, Got);
      end Take;

      entry Wait_Item (Item : out Queue_Item; Got : out Boolean) when Count > 0 or else not Producing or else Gone is
      begin
         Pop (Item, Got);
      end Wait_Item;

      procedure Flush (New_Gen : Generation_Number) is
      begin
         for I in Items'Range loop
            Items (I) := (others => <>);
         end loop;
         First := 1;
         Count := 0;
         Gen := New_Gen;
         Producing := True;
      end Flush;

      function Depth return Natural is (Count);

      procedure Shutdown is
      begin
         Stopping := True;
         Flush (Gen + 1);
      end Shutdown;

      entry Wait_Exited when Gone is
      begin
         null;
      end Wait_Exited;

      procedure Check_Crash is
      begin
         if Crashed then
            Crashed := False;
            Ada.Exceptions.Reraise_Occurrence (Saved);
         end if;
      end Check_Crash;

      entry Next_Work (Item : out Command)
        when Stopping or else Has_Command or else (Producing and then Count < Capacity) is
      begin
         if Stopping then
            Item := (Kind => Shutdown_Command, others => <>);
         elsif Has_Command then
            Item := Pending;
            Has_Command := False;
         else
            Item := (Kind => No_Command, Gen => Gen, others => <>);
         end if;
      end Next_Work;

      procedure Put (Item : Queue_Item; Accepted : out Boolean) is
      begin
         Accepted := not Stopping and then Item.Gen = Gen and then Count < Capacity;
         if Accepted then
            Items ((First - 1 + Count) mod Max_Ahead + 1) := Item;
            Count := Count + 1;
            if Item.Kind /= Frame_Item then
               --  The end or a failure: nothing more is produced until a command repositions.
               Producing := False;
            end if;
         end if;
      end Put;

      procedure Answer (Result : Reply) is
      begin
         Answer_Box := Result;
         Has_Answer := True;
      end Answer;

      procedure Exited is
      begin
         Gone := True;
         Producing := False;
      end Exited;

      procedure Crash (Occurrence : Ada.Exceptions.Exception_Occurrence) is
      begin
         Ada.Exceptions.Save_Occurrence (Saved, Occurrence);
         Crashed := True;
         Gone := True;
         Producing := False;
      end Crash;

   end Exchange;

   ------------------------------------------------------------------------------------------------------------
   --  The producer: shared by both modes, so they decode the same frames in the same order.

   --  Whether another repetition is wanted.
   function Loop_Wanted
     (P : Producer; Options : Session_Options; Info : Videolib.Metadata.Media_Info) return Boolean
   is
      Possible : constant Boolean := Info.Seekable and then P.First_Time.Known and then P.Advanced;
   begin
      if not Possible then
         return False;
      end if;
      case Options.Looping is
         when No_Loop =>
            return False;
         when Loop_Times =>
            return P.Loops_Done < Options.Loop_Count;
         when Loop_Forever =>
            return True;
         when Loop_As_Signalled =>
            if not Info.Repetition.Progresses then
               return False;
            end if;
            case Info.Repetition.Kind is
               when Videolib.Metadata.No_Repetition_Signal =>
                  return False;
               when Videolib.Metadata.Finite_Repetition =>
                  return P.Loops_Done < Info.Repetition.Count;
               when Videolib.Metadata.Infinite_Repetition =>
                  return True;
            end case;
      end case;
   end Loop_Wanted;

   --  Note a produced frame's time.
   procedure Note (P : in out Producer; F : Frames.Frame) is
      T : constant TS.Timestamp := Nav.Frame_Time (F);
   begin
      P.Produced := P.Produced + 1;
      if T.Known then
         if not P.First_Time.Known then
            P.First_Time := T;
         elsif T.Value /= P.First_Time.Value then
            P.Advanced := True;
         end if;
         P.Last_Time := T;
      end if;
      if Nav.State (P.Navigator) = Nav.Unknown_Position then
         --  A frame without a time: decoding goes on from where the reader and the decoder are.
         Nav.Forget (P.Navigator);
      end if;
   end Note;

   --  The next item in presentation order.
   procedure Produce
     (P       : in out Producer;
      Options : Session_Options;
      Info    : Videolib.Metadata.Media_Info;
      Bounds  : Videolib.Limits.Limit_Set;
      Token   : Videolib.Limits.Cancellation_Token;
      Item    : out Queue_Item)
   is
      F      : Frames.Frame;
      S      : Status_Code;
      Result : Videolib.Readers.Seek_Result;
   begin
      Nav.Step_Forward (P.Navigator, P.Reader, P.Decoder, F, S, Bounds, Token);
      if S = Ok then
         Note (P, F);
         Item := (Kind => Frame_Item, Frame => F, Status => Ok, Restart => P.Restart, others => <>);
         P.Restart := False;
         return;
      elsif S /= End_Of_Stream then
         Item := (Kind => Failure_Item, Status => S, others => <>);
         return;
      end if;
      if not Loop_Wanted (P, Options, Info) then
         Item := (Kind => End_Item, Status => End_Of_Stream, others => <>);
         return;
      end if;
      Nav.Seek_Frame (P.Navigator, P.Reader, P.Decoder, P.First_Time.Value, Videolib.Readers.Exact_At_Or_After,
                          F, Result, S, Bounds, Token);
      if S /= Ok then
         Item := (Kind => Failure_Item, Status => (if S = End_Of_Stream then Malformed else S), others => <>);
         return;
      end if;
      P.Loops_Done := P.Loops_Done + 1;
      Note (P, F);
      Item := (Kind => Frame_Item, Frame => F, Status => Ok, Restart => True, others => <>);
   end Produce;

   --  Carry out a command.
   procedure Execute
     (P      : in out Producer;
      Cmd    : Command;
      Bounds : Videolib.Limits.Limit_Set;
      Token  : Videolib.Limits.Cancellation_Token;
      Result : out Reply)
   is
      F      : Frames.Frame;
      S      : Status_Code;
      Placed : Videolib.Readers.Seek_Result;
   begin
      P.Restart := False;
      case Cmd.Kind is
         when Seek_Command =>
            if Cmd.To_Start then
               --  The first frame produced so far is the first frame; before any, the first sync point.
               Nav.Seek_Frame
                 (P.Navigator, P.Reader, P.Decoder, (if P.First_Time.Known then P.First_Time.Value else 0),
                  (if P.First_Time.Known then Videolib.Readers.Exact_At_Or_After else Videolib.Readers.Previous_Sync),
                  F, Placed, S, Bounds, Token);
            else
               Nav.Seek_Frame (P.Navigator, P.Reader, P.Decoder, Cmd.Target, Cmd.Mode, F, Placed, S, Bounds, Token);
            end if;
         when Step_Back_Command =>
            --  The navigator may be ahead of the presented frame: place it on that frame first.
            Nav.Seek_Frame (P.Navigator, P.Reader, P.Decoder, Cmd.Target, Videolib.Readers.Exact_At_Or_After, F,
                                Placed, S, Bounds, Token);
            if S = Ok then
               Nav.Step_Backward (P.Navigator, P.Reader, P.Decoder, F, S, Bounds, Token);
            elsif S = End_Of_Stream then
               S := Malformed;
            end if;
         when Select_Command =>
            declare
               Selection : Videolib.Tracks.Track_Id_Vectors.Vector;
               Found     : Boolean;
            begin
               Selection.Append (Cmd.Track);
               Videolib.Readers.Select_Tracks (P.Reader, Selection, S);
               if S = Ok then
                  Videolib.Decoders.Close (P.Decoder);
                  Videolib.Decoders.Configure
                    (P.Decoder,
                     Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (P.Reader), Cmd.Track, Found),
                     Videolib.Readers.Container (P.Reader), Bounds, S, Token);
               end if;
               if S = Ok then
                  P.Track := Cmd.Track;
                  Nav.Forget (P.Navigator);
                  P.First_Time := TS.Unknown;
                  P.Advanced := False;
                  if Cmd.Resume_To.Known then
                     Nav.Seek_Frame (P.Navigator, P.Reader, P.Decoder, Cmd.Resume_To.Value,
                                         Videolib.Readers.Exact_At_Or_After, F, Placed, S, Bounds, Token);
                  else
                     Nav.Step_Forward (P.Navigator, P.Reader, P.Decoder, F, S, Bounds, Token);
                  end if;
               end if;
            end;
         when No_Command | Shutdown_Command =>
            S := Invalid_State;
      end case;
      if S = Ok then
         Note (P, F);
      elsif Cmd.Kind /= Select_Command and then Cmd.Resume
        and then S in Invalid_Argument | Timestamp_Unavailable | Not_Seekable | Invalid_State
      then
         --  Refused before the position moved; frames queued ahead were dropped by the caller, so production
         --  continues after the presented frame.
         if Cmd.Resume_To.Known then
            declare
               G : Frames.Frame;
               R : Status_Code;
            begin
               Nav.Seek_Frame (P.Navigator, P.Reader, P.Decoder, Cmd.Resume_To.Value,
                                   Videolib.Readers.Exact_At_Or_After, G, Placed, R, Bounds, Token);
               if R /= Ok then
                  S := R;
               end if;
            end;
         end if;
      end if;
      Result := (Status => S, Frame => F);
   end Execute;

   procedure Close_Producer (P : in out Producer) is
   begin
      Nav.Forget (P.Navigator);
      Videolib.Decoders.Close (P.Decoder);
      Videolib.Readers.Close (P.Reader);
      P.Track := No_Track;
      P.Loops_Done := 0;
      P.First_Time := TS.Unknown;
      P.Last_Time := TS.Unknown;
      P.Advanced := False;
      P.Produced := 0;
      P.Restart := False;
   end Close_Producer;

   ------------------------------------------------------------------------------------------------------------
   --  The worker

   task body Worker is
      S       : Session renames Owner.all;
      Work    : Command;
      Item    : Queue_Item;
      Result  : Reply;
      Taken   : Boolean;
   begin
      loop
         S.Shared.Next_Work (Work);
         exit when Work.Kind = Shutdown_Command;
         if Work.Kind = No_Command then
            Produce (S.Make, S.Options, S.Info, S.Bounds, S.Token, Item);
            Item.Gen := Work.Gen;
            S.Shared.Put (Item, Taken);
            --  A rejected item belonged to an older generation: it is released here and never shown.
            Item := (others => <>);
         else
            Execute (S.Make, Work, S.Bounds, S.Token, Result);
            S.Shared.Answer (Result);
            Result := (others => <>);
         end if;
      end loop;
      S.Shared.Exited;
   exception
      when Error : others =>
         S.Shared.Crash (Error);
   end Worker;

   procedure Free is new Ada.Unchecked_Deallocation (Worker, Worker_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Exchange, Exchange_Access);

   ------------------------------------------------------------------------------------------------------------
   --  Events

   function Event_Full (Item : Session) return Boolean is (Item.Event_Count >= Item.Event_Limit);

   procedure Push
     (Item   : in out Session;
      Kind   : Event_Kind;
      Status : Status_Code := Ok;
      Count  : Natural_64 := 0;
      Track  : Track_Id := No_Track)
   is
      E    : constant Event :=
        (Kind => Kind, State => Item.Current_State, Status => Status, Position => Item.Shown_Time,
         Generation => Item.Gen, Count => Count, Track => Track);
      Last : constant Positive :=
        (if Item.Event_Count = 0 then Item.Event_First
         else (Item.Event_First - 2 + Item.Event_Count) mod Item.Events'Length + 1);
   begin
      if Kind in Progress | Frame_Dropped and then Item.Event_Count > 0 and then Item.Events (Last).Kind = Kind then
         --  Replaceable: the newest one stands for both.
         Item.Events (Last) := E;
         return;
      end if;
      if Item.Event_Count = Item.Events'Length then
         if Kind = Progress then
            return;
         end if;
         --  Only reached when more essential events arrive than the reserve allows: keep the newest.
         Item.Event_First := (if Item.Event_First = Item.Events'Last then 1 else Item.Event_First + 1);
         Item.Event_Count := Item.Event_Count - 1;
      end if;
      Item.Events ((Item.Event_First - 1 + Item.Event_Count) mod Item.Events'Length + 1) := E;
      Item.Event_Count := Item.Event_Count + 1;
   end Push;

   procedure Enter (Item : in out Session; State : Playback_State; Status : Status_Code := Ok) is
   begin
      if Item.Current_State /= State then
         Item.Current_State := State;
         Push (Item, State_Change, Status);
      end if;
   end Enter;

   procedure Fail (Item : in out Session; Status : Status_Code) is
   begin
      Item.Failed_With := Status;
      Push (Item, Decoder_Failure, Status);
      Enter (Item, Failed, Status);
   end Fail;

   procedure Next_Event (Item : in out Session; Item_Event : out Event; Status : out Status_Code) is
   begin
      if Item.Event_Count = 0 then
         Item_Event := (others => <>);
         Status := Would_Block;
         return;
      end if;
      Item_Event := Item.Events (Item.Event_First);
      Item.Event_First := (if Item.Event_First = Item.Events'Last then 1 else Item.Event_First + 1);
      Item.Event_Count := Item.Event_Count - 1;
      Status := Ok;
   end Next_Event;

   ------------------------------------------------------------------------------------------------------------
   --  Time

   function Clock_Now (Item : Session) return Tick is (Item.Time.Now);

   --  Media nanoseconds scaled to clock nanoseconds at the session rate, rounded up (never early).
   function To_Clock (Item : Session; Media : Tick) return Tick is
      Result : Tick;
      S      : Status_Code;
   begin
      TS.Rescale (Media, TS.Make (Positive_64 (Item.Rate_D), Positive_64 (Item.Rate_N) * Billion), TS.Nanoseconds,
                  Result, S, TS.Toward_Positive);
      return (if S = Ok then Result else Tick'Last);
   end To_Clock;

   --  Clock nanoseconds scaled to media nanoseconds, rounded down.
   function To_Media (Item : Session; Span : Tick) return Tick is
      Result : Tick;
      S      : Status_Code;
   begin
      TS.Rescale (Span, TS.Make (Positive_64 (Item.Rate_N), Positive_64 (Item.Rate_D) * Billion), TS.Nanoseconds,
                  Result, S);
      return (if S = Ok then Result else Tick'Last);
   end To_Media;

   function Media_Now (Item : Session; Now : Tick) return Tick is
     (if Item.Anchored then Item.Anchor_Media + To_Media (Item, Now - Item.Anchor_Clock)
      elsif Item.Shown_Time.Known then Item.Shown_Time.Value
      else 0);

   function Due (Item : Session; Media : Tick) return Tick is
     (Item.Anchor_Clock + To_Clock (Item, Media - Item.Anchor_Media));

   procedure Anchor (Item : in out Session; Media : Tick; Now : Tick) is
   begin
      Item.Anchor_Media := Media;
      Item.Anchor_Clock := Now;
      Item.Anchored := True;
   end Anchor;

   --  The presentation time of a queued frame: its own, or the fallback rate's.
   function Item_Time (Item : Session; Q : Queue_Item) return TS.Timestamp is
      T      : constant TS.Timestamp := Nav.Frame_Time (Q.Frame);
      Result : Tick;
      S      : Status_Code;
   begin
      if T.Known or else Item.Options.Fallback_Rate_Numerator = 0 then
         return T;
      end if;
      TS.Frame_Time (Q.Index, Positive_64 (Item.Options.Fallback_Rate_Numerator),
                     Positive_64 (Item.Options.Fallback_Rate_Denominator), TS.Nanoseconds, Result, S);
      return (if S = Ok then TS.At_Tick (Result) else TS.Unknown);
   end Item_Time;

   ------------------------------------------------------------------------------------------------------------
   --  Getting produced items

   function Async (Item : Session) return Boolean is (Item.Work /= null);

   --  Obtain one item: decode it (synchronous) or take it from the queue (Wait: block until one exists).
   procedure Obtain (Item : in out Session; Q : out Queue_Item; Got : out Boolean; Wait : Boolean) is
   begin
      if Async (Item) then
         if Wait then
            Item.Shared.Wait_Item (Q, Got);
         else
            Item.Shared.Take (Q, Got);
         end if;
         Item.Shared.Check_Crash;
         if not Got and then Wait then
            --  The worker is gone without an item: report it as a failure rather than waiting.
            Q := (Kind => Failure_Item, Status => Invalid_State, others => <>);
            Got := True;
         end if;
      else
         Produce (Item.Make, Item.Options, Item.Info, Item.Bounds, Item.Token, Q);
         Got := True;
      end if;
      if Got and then Q.Kind = Frame_Item then
         if Q.Restart then
            Item.Fallback_Index := 0;
         end if;
         Q.Index := Item.Fallback_Index;
         Item.Fallback_Index := Item.Fallback_Index + 1;
         Item.Stats.Decoded := Item.Stats.Decoded + 1;
      end if;
   end Obtain;

   procedure Fill_Next (Item : in out Session; Wait : Boolean) is
   begin
      if Item.Has_Next then
         return;
      elsif Item.Has_After then
         Item.Next := Item.After;
         Item.After := (others => <>);
         Item.Has_After := False;
         Item.Has_Next := True;
         return;
      end if;
      Obtain (Item, Item.Next, Item.Has_Next, Wait);
   end Fill_Next;

   procedure Fill_After (Item : in out Session) is
   begin
      if not Item.Has_After and then Item.Has_Next and then Item.Next.Kind = Frame_Item then
         Obtain (Item, Item.After, Item.Has_After, Wait => False);
      end if;
   end Fill_After;

   procedure Drop_Lookahead (Item : in out Session) is
   begin
      Item.Next_Anchored := False;
      Item.Next := (others => <>);
      Item.Has_Next := False;
      Item.After := (others => <>);
      Item.Has_After := False;
   end Drop_Lookahead;

   --  Make a frame the presented one.
   procedure Show (Item : in out Session; F : Frames.Frame; T : TS.Timestamp; Due_At : Tick) is
      Info : constant Frames.Frame_Info := Frames.Info (F);
   begin
      if Item.Have_Shown_Layout
        and then (Info.Layout.Format /= Item.Shown_Layout.Layout.Format
                  or else Info.Visible_Width /= Item.Shown_Layout.Visible_Width
                  or else Info.Visible_Height /= Item.Shown_Layout.Visible_Height)
      then
         Item.Shown := F;
         Item.Shown_Time := T;
         Push (Item, Format_Change);
      end if;
      Item.Shown := F;
      Item.Shown_Time := T;
      Item.Next_Anchored := False;
      Item.Shown_Layout := Info;
      Item.Have_Shown_Layout := True;
      Item.Stats.Presented := Item.Stats.Presented + 1;
      Item.Shown_End_Known := False;
      if Info.Duration.Known and then T.Known then
         declare
            Length : TS.Timestamp;
            S      : Status_Code;
         begin
            TS.Rescale (Info.Duration, Info.Time_Base, TS.Nanoseconds, Length, S, TS.Toward_Positive);
            if S = Ok then
               Item.Shown_End := Due_At + To_Clock (Item, Length.Value);
               Item.Shown_End_Known := True;
            end if;
         end;
      end if;
      Push (Item, Progress);
   end Show;

   --  A command that repositions: carried out inline (synchronous) or by the worker after a new generation.
   procedure Run_Command (Item : in out Session; Cmd : Command; Result : out Reply) is
      Work : Command := Cmd;
   begin
      Work.Resume_To := Item.Shown_Time;
      if Async (Item) then
         --  Refusals must put production back after the presented frame, since the queue is dropped.
         Work.Resume := True;
         Item.Gen := Item.Gen + 1;
         Work.Gen := Item.Gen;
         Drop_Lookahead (Item);
         Item.Shared.Reposition (Item.Gen, Work);
         Item.Shared.Wait_Reply (Result);
         Item.Shared.Check_Crash;
      else
         Work.Resume := False;
         Execute (Item.Make, Work, Item.Bounds, Item.Token, Result);
         if Result.Status not in Not_Seekable | Invalid_Argument | Timestamp_Unavailable | Invalid_State then
            --  The position moved: what was decoded ahead is of the old position.
            Item.Gen := Item.Gen + 1;
            Drop_Lookahead (Item);
         end if;
      end if;
      Item.Fallback_Index := 0;
   end Run_Command;

   ------------------------------------------------------------------------------------------------------------
   --  Opening and closing

   generic
      with procedure Open_Reader
        (Reader : in out Videolib.Readers.Reader; Options : Videolib.Readers.Reader_Options; Status : out Status_Code);
   procedure Open_Session
     (Item    : in out Session;
      Status  : out Status_Code;
      Options : Session_Options;
      Bounds  : Videolib.Limits.Limit_Set;
      Time    : Clock_Access);

   procedure Open_Session
     (Item    : in out Session;
      Status  : out Status_Code;
      Options : Session_Options;
      Bounds  : Videolib.Limits.Limit_Set;
      Time    : Clock_Access)
   is
      Reader_Options : Videolib.Readers.Reader_Options := Videolib.Readers.Default_Options;
      Found          : Boolean;
      Video          : Track_Id;
   begin
      if Item.Current_State /= Closed then
         Status := Invalid_State;
         return;
      elsif Options.Ahead_Frames > Max_Ahead
        or else (Options.Looping = Loop_Times and then Options.Loop_Count = 0)
      then
         Status := Invalid_Argument;
         return;
      end if;
      if Options.Video /= No_Track then
         Reader_Options.Tracks.Append (Options.Video);
      end if;
      Open_Reader (Item.Make.Reader, Reader_Options, Status);
      if Status /= Ok then
         Videolib.Readers.Close (Item.Make.Reader);
         return;
      end if;
      Video := Videolib.Readers.Selected_Video (Item.Make.Reader);
      if Video = No_Track then
         Videolib.Readers.Close (Item.Make.Reader);
         Status := Unsupported_Codec;
         return;
      end if;
      Item.Info := Videolib.Readers.Inspect (Item.Make.Reader);
      Videolib.Decoders.Configure
        (Item.Make.Decoder, Videolib.Metadata.Find_Track (Item.Info, Video, Found),
         Videolib.Readers.Container (Item.Make.Reader), Bounds, Status);
      if Status /= Ok then
         Close_Producer (Item.Make);
         return;
      end if;
      Item.Make.Track := Video;
      Item.Options := Options;
      Item.Bounds := Bounds;
      Item.Token := Videolib.Limits.New_Token;
      Item.Time := (if Time = null then Item.Own_Clock'Unchecked_Access else Time);
      Item.Failed_With := Ok;
      Item.Resume_To := Paused;
      Drop_Lookahead (Item);
      Item.Shown := Frames.Null_Frame;
      Item.Shown_Time := TS.Unknown;
      Item.Have_Shown_Layout := False;
      Item.Shown_End_Known := False;
      Item.Fallback_Index := 0;
      Item.Anchored := False;
      Item.Rate_N := 1;
      Item.Rate_D := 1;
      Item.Gen := 0;
      Item.Stats := (others => <>);
      Item.Event_First := 1;
      Item.Event_Count := 0;
      Item.Event_Limit := Natural'Min (Bounds.Max_Events, 256);
      Item.Stop_Final := False;
      Item.Last_Now := Clock_Now (Item);
      Item.Has_Audio := False;
      Item.Audio_Track := No_Track;
      for T of Item.Info.Tracks loop
         if T.Kind = Videolib.Tracks.Audio_Track and then not Item.Has_Audio then
            Item.Has_Audio := True;
            Item.Audio_Track := T.Id;
         end if;
      end loop;
      Item.Current_State := Ready;
      Push (Item, Opened, Track => Video);
      if Item.Has_Audio then
         Push (Item, Audio_Not_Decoded, Track => Item.Audio_Track);
      end if;
      if Options.Mode = Asynchronous then
         if Item.Shared = null then
            Item.Shared := new Exchange;
         end if;
         Item.Shared.Start (Options.Ahead_Frames);
         Item.Work := new Worker (Item'Unchecked_Access);
      end if;
      Status := Ok;
   end Open_Session;

   procedure Open_File
     (Item    : in out Session;
      Path    : String;
      Status  : out Status_Code;
      Options : Session_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Time    : Clock_Access := null)
   is
      procedure Open_Reader
        (Reader : in out Videolib.Readers.Reader; Options : Videolib.Readers.Reader_Options; Status : out Status_Code)
      is
      begin
         Videolib.Readers.Open_File (Reader, Path, Options, Bounds, Status);
      end Open_Reader;
      procedure Run is new Open_Session (Open_Reader);
   begin
      Run (Item, Status, Options, Bounds, Time);
   end Open_File;

   procedure Open_Memory
     (Item    : in out Session;
      Data    : Byte_Array;
      Status  : out Status_Code;
      Options : Session_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Time    : Clock_Access := null)
   is
      procedure Open_Reader
        (Reader : in out Videolib.Readers.Reader; Options : Videolib.Readers.Reader_Options; Status : out Status_Code)
      is
      begin
         Videolib.Readers.Open_Memory (Reader, Data, Options, Bounds, Status);
      end Open_Reader;
      procedure Run is new Open_Session (Open_Reader);
   begin
      Run (Item, Status, Options, Bounds, Time);
   end Open_Memory;

   procedure Close (Item : in out Session) is
   begin
      if Item.Work /= null then
         Videolib.Limits.Cancel (Item.Token);
         Item.Shared.Shutdown;
         Item.Shared.Wait_Exited;
         while not Item.Work'Terminated loop
            delay 0.000_1;
         end loop;
         Free (Item.Work);
      end if;
      if Item.Shared /= null then
         Free (Item.Shared);
      end if;
      if Item.Current_State /= Closed then
         Close_Producer (Item.Make);
      end if;
      Drop_Lookahead (Item);
      Item.Shown := Frames.Null_Frame;
      Item.Shown_Time := TS.Unknown;
      Item.Anchored := False;
      Item.Current_State := Closed;
   end Close;

   overriding procedure Finalize (Item : in out Session) is
   begin
      Close (Item);
   end Finalize;

   ------------------------------------------------------------------------------------------------------------
   --  Commands

   procedure Play (Item : in out Session; Status : out Status_Code) is
      Now : Tick;
   begin
      if Event_Full (Item) then
         Status := Need_Output;
         return;
      end if;
      case Item.Current_State is
         when Ready =>
            Item.Anchored := False;
         when Stopped =>
            if Item.Stop_Final then
               Status := Invalid_State;
               return;
            end if;
            Item.Anchored := False;
         when Paused =>
            Now := Clock_Now (Item);
            Anchor (Item, Item.Paused_Media, Now);
            Item.Last_Now := Now;
         when others =>
            Status := Invalid_State;
            return;
      end case;
      Enter (Item, Playing);
      Status := Ok;
   end Play;

   procedure Pause (Item : in out Session; Status : out Status_Code) is
   begin
      if Event_Full (Item) then
         Status := Need_Output;
         return;
      elsif Item.Current_State not in Playing | Buffering then
         Status := Invalid_State;
         return;
      end if;
      declare
         Media : constant Tick := Media_Now (Item, Clock_Now (Item));
      begin
         --  The media time stands at the clock's, but never before the presented frame.
         Item.Paused_Media :=
           (if Item.Shown_Time.Known and then Media < Item.Shown_Time.Value then Item.Shown_Time.Value else Media);
      end;
      Enter (Item, Paused);
      Status := Ok;
   end Pause;

   --  After a successful reposition with Frame shown: return to the state the command started from.
   procedure Settle (Item : in out Session; Before : Playback_State; F : Frames.Frame) is
      T   : constant TS.Timestamp := Nav.Frame_Time (F);
      Now : constant Tick := Clock_Now (Item);
   begin
      Show (Item, F, T, Now);
      if T.Known then
         Item.Paused_Media := T.Value;
      end if;
      if Before in Playing | Buffering then
         if T.Known then
            Anchor (Item, T.Value, Now);
         else
            Item.Anchored := False;
         end if;
         Item.Last_Now := Now;
         Enter (Item, Playing);
      else
         Enter (Item, Paused);
      end if;
   end Settle;

   procedure Seek
     (Item   : in out Session;
      Target : Tick;
      Mode   : Videolib.Readers.Seek_Mode;
      Frame  : out Videolib.Frames.Frame;
      Status : out Status_Code)
   is
      Before : constant Playback_State := Item.Current_State;
      Result : Reply;
   begin
      Frame := Frames.Null_Frame;
      if Event_Full (Item) then
         Status := Need_Output;
         return;
      elsif Before not in Ready | Playing | Paused | Buffering | Stopped | Ended then
         Status := Invalid_State;
         return;
      elsif not Item.Info.Seekable then
         Status := Not_Seekable;
         return;
      end if;
      Item.Current_State := Seeking;
      Run_Command (Item, (Kind => Seek_Command, Target => Target, Mode => Mode, others => <>), Result);
      Status := Result.Status;
      case Status is
         when Ok =>
            Item.Stop_Final := False;
            Push (Item, Seek_Done);
            Settle (Item, Before, Result.Frame);
            Frame := Result.Frame;
         when End_Of_Stream =>
            Item.Current_State := Before;
            Push (Item, Seek_Done, End_Of_Stream);
            Drop_Lookahead (Item);
            Item.Shown := Frames.Null_Frame;
            Item.Shown_Time := TS.Unknown;
            Push (Item, Stream_Ended);
            Enter (Item, Ended);
         when Not_Seekable | Invalid_Argument | Timestamp_Unavailable | Invalid_State =>
            Item.Current_State := Before;
            Push (Item, Seek_Done, Status);
         when others =>
            Item.Current_State := Before;
            Fail (Item, Status);
      end case;
   end Seek;

   procedure Stop (Item : in out Session; Status : out Status_Code) is
      Result : Reply;
   begin
      if Event_Full (Item) then
         Status := Need_Output;
         return;
      elsif Item.Current_State not in Ready | Playing | Paused | Buffering | Ended then
         Status := Invalid_State;
         return;
      end if;
      Item.Anchored := False;
      if not Item.Info.Seekable then
         --  Without random access the start cannot be reached again: only Close is possible.
         Item.Stop_Final := True;
         Drop_Lookahead (Item);
         Enter (Item, Stopped);
         Status := Ok;
         return;
      end if;
      Run_Command (Item, (Kind => Seek_Command, To_Start => True, others => <>), Result);
      Status := Result.Status;
      if Status /= Ok then
         Fail (Item, Status);
         return;
      end if;
      --  The first frame waits as the next one: Play presents it at once.
      Drop_Lookahead (Item);
      Item.Next := (Kind => Frame_Item, Frame => Result.Frame, Gen => Item.Gen, Index => 0, others => <>);
      Item.Has_Next := True;
      Item.Fallback_Index := 1;
      Item.Stats.Decoded := Item.Stats.Decoded + 1;
      Item.Shown := Frames.Null_Frame;
      Item.Shown_Time := TS.Unknown;
      Item.Have_Shown_Layout := False;
      Enter (Item, Stopped);
   end Stop;

   procedure Set_Rate (Item : in out Session; Numerator, Denominator : Positive; Status : out Status_Code) is
      Now : Tick;
   begin
      if Item.Current_State in Closed | Failed then
         Status := Invalid_State;
         return;
      elsif Long_Long_Integer (Numerator) * 4 < Long_Long_Integer (Denominator)
        or else Long_Long_Integer (Numerator) > 4 * Long_Long_Integer (Denominator)
      then
         Status := Invalid_Argument;
         return;
      end if;
      if Item.Current_State in Playing | Buffering and then Item.Anchored then
         Now := Clock_Now (Item);
         Anchor (Item, Media_Now (Item, Now), Now);
      end if;
      Item.Rate_N := Numerator;
      Item.Rate_D := Denominator;
      Status := Ok;
   end Set_Rate;

   --  Present a produced item while paused.
   procedure Present_Step (Item : in out Session; Frame : out Frames.Frame; Status : out Status_Code) is
      T : TS.Timestamp;
   begin
      Fill_Next (Item, Wait => True);
      case Item.Next.Kind is
         when End_Item =>
            Status := End_Of_Stream;
            return;
         when Failure_Item =>
            Status := Item.Next.Status;
            Drop_Lookahead (Item);
            Fail (Item, Status);
            return;
         when Frame_Item =>
            null;
      end case;
      if Item.Next.Restart then
         Item.Gen := Item.Gen + 1;
         Item.Stats.Loops := Item.Stats.Loops + 1;
         Push (Item, Loop_Restart, Count => Item.Stats.Loops);
      end if;
      T := Item_Time (Item, Item.Next);
      Show (Item, Item.Next.Frame, T, Clock_Now (Item));
      if T.Known then
         Item.Paused_Media := T.Value;
      end if;
      Frame := Item.Next.Frame;
      Item.Next := (others => <>);
      Item.Has_Next := False;
      Status := Ok;
   end Present_Step;

   procedure Step_Forward (Item : in out Session; Frame : out Videolib.Frames.Frame; Status : out Status_Code) is
   begin
      Frame := Frames.Null_Frame;
      if Event_Full (Item) then
         Status := Need_Output;
      elsif Item.Current_State /= Paused then
         Status := Invalid_State;
      else
         Present_Step (Item, Frame, Status);
      end if;
   end Step_Forward;

   procedure Step_Backward (Item : in out Session; Frame : out Videolib.Frames.Frame; Status : out Status_Code) is
      Result : Reply;
   begin
      Frame := Frames.Null_Frame;
      if Event_Full (Item) then
         Status := Need_Output;
         return;
      elsif Item.Current_State /= Paused then
         Status := Invalid_State;
         return;
      elsif not Item.Info.Seekable then
         Status := Not_Seekable;
         return;
      elsif not Item.Shown_Time.Known then
         Status := (if Frames.Is_Null (Item.Shown) then End_Of_Stream else Timestamp_Unavailable);
         return;
      end if;
      Run_Command (Item, (Kind => Step_Back_Command, Target => Item.Shown_Time.Value, others => <>), Result);
      Status := Result.Status;
      case Status is
         when Ok =>
            Settle (Item, Paused, Result.Frame);
            Frame := Result.Frame;
         when End_Of_Stream =>
            --  At the first frame: it stays presented, and decoding continues after it.
            null;
         when Not_Seekable | Invalid_Argument | Timestamp_Unavailable | Invalid_State =>
            null;
         when others =>
            Fail (Item, Status);
      end case;
   end Step_Backward;

   procedure Select_Video (Item : in out Session; Track : Track_Id; Status : out Status_Code) is
      Before : constant Playback_State := Item.Current_State;
      Found  : Boolean;
      Result : Reply;
   begin
      if Event_Full (Item) then
         Status := Need_Output;
         return;
      elsif Before in Closed | Failed | Seeking then
         Status := Invalid_State;
         return;
      end if;
      declare
         T : constant Videolib.Tracks.Track_Info := Videolib.Metadata.Find_Track (Item.Info, Track, Found);
      begin
         if not Found or else T.Kind /= Videolib.Tracks.Video_Track then
            Status := Invalid_Argument;
            return;
         elsif not Videolib.Capabilities.Is_Supported (Item.Info.Container, T.Codec) then
            Status := Unsupported_Codec;
            return;
         end if;
      end;
      if Track = Video_Track (Item) then
         Status := Ok;
         return;
      end if;
      --  The new track continues at the presented position (seekable input) or where the reader is.
      Run_Command (Item, (Kind => Select_Command, Track => Track, others => <>), Result);
      Status := Result.Status;
      if Status /= Ok then
         Fail (Item, Status);
         return;
      end if;
      Push (Item, Track_Change, Track => Track);
      Settle (Item, (if Before in Playing | Buffering then Playing else Paused), Result.Frame);
   end Select_Video;

   ------------------------------------------------------------------------------------------------------------
   --  Poll

   procedure Poll (Item : in out Session; Frame : out Videolib.Frames.Frame; Status : out Status_Code) is
      Now : Tick;
      T   : TS.Timestamp;
   begin
      Frame := Frames.Null_Frame;
      case Item.Current_State is
         when Closed =>
            Status := Invalid_State;
            return;
         when Failed =>
            Status := Item.Failed_With;
            return;
         when Ended =>
            Status := End_Of_Stream;
            return;
         when Playing | Buffering =>
            null;
         when others =>
            Status := Would_Block;
            return;
      end case;
      if Async (Item) then
         Item.Shared.Check_Crash;
      end if;
      if Event_Full (Item) then
         Status := Need_Output;
         return;
      end if;
      Now := Clock_Now (Item);
      if Now < Item.Last_Now then
         --  The clock went backwards: continue from the media time reached.
         if Item.Anchored then
            Anchor (Item, Media_Now (Item, Item.Last_Now), Now);
         end if;
         Push (Item, Clock_Discontinuity);
      end if;
      Item.Last_Now := Now;

      Fill_Next (Item, Wait => False);
      if not Item.Has_Next then
         Enter (Item, Buffering);
         Status := Would_Block;
         return;
      end if;
      case Item.Next.Kind is
         when End_Item =>
            if Item.Shown_End_Known and then Now < Item.Shown_End then
               --  The last frame is shown for its whole duration.
               Status := Would_Block;
               return;
            end if;
            Drop_Lookahead (Item);
            Push (Item, Stream_Ended);
            Enter (Item, Ended);
            Status := End_Of_Stream;
            return;
         when Failure_Item =>
            Status := Item.Next.Status;
            Drop_Lookahead (Item);
            Fail (Item, Status);
            return;
         when Frame_Item =>
            null;
      end case;
      T := Item_Time (Item, Item.Next);
      if not T.Known then
         --  No time and no fallback rate: no real-time scheduling.
         Enter (Item, Paused, Timestamp_Unavailable);
         Item.Paused_Media := (if Item.Shown_Time.Known then Item.Shown_Time.Value else 0);
         Status := Timestamp_Unavailable;
         return;
      end if;
      if Item.Current_State = Buffering then
         Enter (Item, Playing);
         if not Item.Anchored or else Due (Item, T.Value) < Now then
            --  Late because decoding fell behind: the timeline resumes from this frame instead of rushing.
            --  A frame that is not due yet keeps its time (never early).
            Anchor (Item, T.Value, Now);
         end if;
      end if;
      if Item.Next.Restart then
         Item.Gen := Item.Gen + 1;
         Item.Stats.Loops := Item.Stats.Loops + 1;
         Push (Item, Loop_Restart, Count => Item.Stats.Loops);
         Anchor (Item, T.Value, (if Item.Shown_End_Known and then Item.Shown_End > Now then Item.Shown_End else Now));
         Item.Next.Restart := False;
         Item.Next_Anchored := True;
      elsif not Item.Anchored then
         Anchor (Item, T.Value, Now);
      elsif not Item.Next_Anchored and then Item.Shown_Time.Known and then T.Value < Item.Shown_Time.Value then
         --  The presentation times went back: show the frame now and continue from it.
         Push (Item, Clock_Discontinuity);
         Anchor (Item, T.Value, Now);
         Item.Next_Anchored := True;
      end if;
      if Now < Due (Item, T.Value) then
         Status := Would_Block;
         return;
      end if;

      if Item.Options.Drop = Drop_Late then
         --  Skip the display of due frames whose successor is due as well; they were decoded all the same.
         loop
            Fill_After (Item);
            exit when not Item.Has_After or else Item.After.Kind /= Frame_Item or else Item.After.Restart;
            declare
               T2 : constant TS.Timestamp := Item_Time (Item, Item.After);
            begin
               exit when not T2.Known or else T2.Value < T.Value or else Now < Due (Item, T2.Value);
               Item.Stats.Dropped := Item.Stats.Dropped + 1;
               Push (Item, Frame_Dropped, Count => Item.Stats.Dropped);
               Item.Next := Item.After;
               Item.After := (others => <>);
               Item.Has_After := False;
               T := T2;
            end;
         end loop;
      end if;

      Show (Item, Item.Next.Frame, T, Due (Item, T.Value));
      Frame := Item.Next.Frame;
      Item.Next := (others => <>);
      Item.Has_Next := False;
      Status := Ok;
   end Poll;

   ------------------------------------------------------------------------------------------------------------
   --  Queries

   function State (Item : Session) return Playback_State is (Item.Current_State);

   function Failure (Item : Session) return Status_Code is (Item.Failed_With);

   function Current (Item : Session) return Videolib.Frames.Frame is (Item.Shown);

   function Position (Item : Session) return Videolib.Timestamps.Timestamp is (Item.Shown_Time);

   function Next_Due (Item : Session) return Videolib.Timestamps.Timestamp is
   begin
      if Item.Current_State /= Playing or else not Item.Has_Next or else Item.Next.Kind /= Frame_Item
        or else not Item.Anchored
      then
         return TS.Unknown;
      end if;
      declare
         T : constant TS.Timestamp := Item_Time (Item, Item.Next);
      begin
         return (if T.Known then TS.At_Tick (Due (Item, T.Value)) else TS.Unknown);
      end;
   end Next_Due;

   function Buffer_Depth (Item : Session) return Natural is
     ((if Item.Has_Next then 1 else 0) + (if Item.Has_After then 1 else 0)
      + (if Item.Work /= null then Item.Shared.Depth else 0));

   function Counters (Item : Session) return Statistics is (Item.Stats);

   function Generation (Item : Session) return Generation_Number is (Item.Gen);

   function Media (Item : Session) return Videolib.Metadata.Media_Info is (Item.Info);

   function Video_Track (Item : Session) return Track_Id is
     (if Item.Current_State = Closed then No_Track else Item.Make.Track);

   function Audio_Not_Decoded (Item : Session) return Boolean is (Item.Has_Audio);

   function Has_Worker (Item : Session) return Boolean is (Item.Work /= null);

   procedure Accounting (Item : Session; Live : out Byte_Count; Peak : out Byte_Count) is
      Reader_Live, Reader_Peak, Decoder_Live, Decoder_Peak : Byte_Count;
   begin
      Videolib.Readers.Accounting (Item.Make.Reader, Reader_Live, Reader_Peak);
      Videolib.Decoders.Accounting (Item.Make.Decoder, Decoder_Live, Decoder_Peak);
      Live := Reader_Live + Decoder_Live;
      Peak := Reader_Peak + Decoder_Peak;
   end Accounting;

end Videolib.Playback;
