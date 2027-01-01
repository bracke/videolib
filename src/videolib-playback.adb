with Ada.Containers.Vectors;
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
   type Command_Kind is (No_Command, Seek_Command, Step_Back_Command, Select_Command, Audio_Command,
                         Shutdown_Command);

   --  A command. Resume_To is the presented position: where a track switch continues and, with Resume (the
   --  asynchronous mode), where production continues after a refusal. To_Start seeks to the first frame.
   --  Audio is the delivered audio track (kept by a video switch; the new one for Audio_Command).
   type Command is record
      Kind      : Command_Kind := No_Command;
      Target    : Tick := 0;
      Mode      : Videolib.Readers.Seek_Mode := Videolib.Readers.Exact_At_Or_After;
      Track     : Track_Id := No_Track;
      Gen       : Generation_Number := 0;
      Resume    : Boolean := False;
      Resume_To : Videolib.Timestamps.Timestamp;
      To_Start  : Boolean := False;
      Audio     : Track_Id := No_Track;
   end record;

   type Reply is record
      Status : Status_Code := Ok;
      Frame  : Videolib.Frames.Frame;
   end record;

   --  A side (audio) packet in the exchange, with the generation it was produced for.
   type Side_Item is record
      Packet : Videolib.Packets.Packet;
      Gen    : Generation_Number := 0;
   end record;

   package Side_Vectors is new Ada.Containers.Vectors (Positive, Side_Item);

   --  What became of a side packet offered to the exchange.
   type Side_Result is (Side_Accepted, Side_Full, Side_Stale);

   --  Everything the caller and the worker share.
   protected type Exchange is
      --  Caller side.
      procedure Resize (Frames : Positive);
      procedure Start (Capacity : Positive; Side_Capacity : Positive; Side_Bytes : Byte_Count);
      procedure Take_Side (Packet : out Videolib.Packets.Packet; Got : out Boolean; Ended : out Boolean);
      function Side_Is_Full return Boolean;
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
      procedure Put_Side (Packet : Videolib.Packets.Packet; For_Gen : Generation_Number; Result : out Side_Result);
      procedure Mark_Side_End (For_Gen : Generation_Number);
      entry Wait_Side_Space (Command_Waiting : out Boolean);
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
      Side        : Side_Vectors.Vector;
      Side_Count  : Natural := 0;
      Side_Size   : Byte_Count := 0;
      Side_Limit  : Positive := 64;
      Side_Max    : Byte_Count := 0;
      Side_Ended  : Boolean := False;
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

      procedure Resize (Frames : Positive) is
      begin
         Capacity := Positive'Min (Max_Ahead, Frames);
      end Resize;

      procedure Start (Capacity : Positive; Side_Capacity : Positive; Side_Bytes : Byte_Count) is
      begin
         Side.Clear;
         Side_Count := 0;
         Side_Size := 0;
         Side_Limit := Side_Capacity;
         Side_Max := Side_Bytes;
         Side_Ended := False;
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

      entry Wait_Item (Item : out Queue_Item; Got : out Boolean)
        when Count > 0 or else not Producing or else Gone or else Side_Count >= Side_Limit
          or else Side_Size >= Side_Max
      is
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
         Side.Clear;
         Side_Count := 0;
         Side_Size := 0;
         Side_Ended := False;
      end Flush;

      function Full return Boolean is (Side_Count >= Side_Limit or else Side_Size >= Side_Max);

      function Side_Is_Full return Boolean is (Full);

      procedure Take_Side (Packet : out Videolib.Packets.Packet; Got : out Boolean; Ended : out Boolean) is
      begin
         Got := Side_Count > 0;
         if Got then
            Packet := Side.First_Element.Packet;
            Side_Size := Side_Size - Videolib.Packets.Size (Packet);
            Side.Delete_First;
            Side_Count := Side_Count - 1;
         else
            Packet := Videolib.Packets.Null_Packet;
         end if;
         Ended := Side_Ended and then Side_Count = 0;
      end Take_Side;

      procedure Put_Side (Packet : Videolib.Packets.Packet; For_Gen : Generation_Number; Result : out Side_Result)
      is
      begin
         if Stopping or else For_Gen /= Gen then
            Result := Side_Stale;
         elsif Full then
            Result := Side_Full;
         else
            Side.Append (Side_Item'(Packet => Packet, Gen => For_Gen));
            Side_Count := Side_Count + 1;
            Side_Size := Side_Size + Videolib.Packets.Size (Packet);
            Result := Side_Accepted;
         end if;
      end Put_Side;

      procedure Mark_Side_End (For_Gen : Generation_Number) is
      begin
         if For_Gen = Gen then
            Side_Ended := True;
         end if;
      end Mark_Side_End;

      entry Wait_Side_Space (Command_Waiting : out Boolean)
        when Stopping or else Has_Command or else (Side_Count < Side_Limit and then Side_Size < Side_Max)
      is
      begin
         Command_Waiting := Stopping or else Has_Command;
      end Wait_Side_Space;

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
        when Stopping or else Has_Command
          or else (Producing and then Count < Capacity and then Side_Count < Side_Limit and then Side_Size < Side_Max)
      is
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
         Accepted := not Stopping and then Item.Gen = Gen and then Count < Max_Ahead;
         --  Next_Work enforces Capacity. Keep the one frame that may have
         --  started decoding before a reduction in the read-ahead target.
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

   --  Give up what Open produced.
   procedure Drop_First (P : in out Producer) is
   begin
      P.First_Item := (others => <>);
      P.Has_First := False;
   end Drop_First;

   --  The next decoded item in presentation order.
   procedure Produce_Decoded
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
      elsif S = Need_Output then
         --  The side queue is full: nothing was read.
         Item := (Kind => Blocked_Item, Status => Need_Output, others => <>);
         return;
      elsif S = Need_Input then
         --  A live source or a feed has nothing yet: go on from here when it has.
         Item := (Kind => Blocked_Item, Status => Need_Input, others => <>);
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
   end Produce_Decoded;

   --  Forget what the filters hold.
   procedure Restart_Filters (P : in out Producer) is
   begin
      if P.Filtering then
         Videolib.Filters.Reset (P.Chain);
         P.Parked := Frames.Null_Frame;
         P.New_Loop := False;
         P.Cut := False;
         P.Skip_Until := TS.Unknown;
      end if;
   end Restart_Filters;

   --  The next item in presentation order, filtered.
   procedure Produce
     (P       : in out Producer;
      Options : Session_Options;
      Info    : Videolib.Metadata.Media_Info;
      Bounds  : Videolib.Limits.Limit_Set;
      Token   : Videolib.Limits.Cancellation_Token;
      Item    : out Queue_Item)
   is
      F : Frames.Frame;
      S : Status_Code;
      T : TS.Timestamp;
   begin
      if P.Has_First then
         --  Produced by Open.
         Item := P.First_Item;
         Drop_First (P);
         return;
      elsif not P.Filtering then
         Produce_Decoded (P, Options, Info, Bounds, Token, Item);
         return;
      end if;
      loop
         Videolib.Filters.Pull (P.Chain, F, S);
         case S is
            when Ok =>
               T := Nav.Frame_Time (F);
               if not (P.Skip_Until.Known and then T.Known and then T.Value <= P.Skip_Until.Value) then
                  P.Skip_Until := TS.Unknown;
                  Item := (Kind => Frame_Item, Frame => F, Status => Ok, Restart => P.New_Loop, others => <>);
                  P.New_Loop := False;
                  return;
               end if;
               S := Ok;
            when Need_Input =>
               Produce_Decoded (P, Options, Info, Bounds, Token, Item);
               case Item.Kind is
                  when Frame_Item =>
                     if Item.Restart then
                        --  A repetition begins: what the filters hold of the last one comes first.
                        P.Parked := Item.Frame;
                        Videolib.Filters.Finish (P.Chain, S);
                     else
                        Videolib.Filters.Push (P.Chain, Item.Frame, S);
                     end if;
                  when End_Item =>
                     Videolib.Filters.Finish (P.Chain, S);
                  when Failure_Item | Blocked_Item =>
                     return;
               end case;
            when End_Of_Stream =>
               if not Frames.Is_Null (P.Parked) then
                  F := P.Parked;
                  Restart_Filters (P);
                  P.New_Loop := True;
                  Videolib.Filters.Push (P.Chain, F, S);
               elsif P.Cut then
                  Restart_Filters (P);
                  S := Ok;
               else
                  Item := (Kind => End_Item, Status => End_Of_Stream, others => <>);
                  return;
               end if;
            when others =>
               null;
         end case;
         if S /= Ok then
            Item := (Kind => Failure_Item, Status => S, others => <>);
            return;
         end if;
      end loop;
   end Produce;

   --  Start the filters anew with a frame, the first at a new position, and take their first result for it.
   procedure Refilter
     (P       : in out Producer;
      Options : Session_Options;
      Info    : Videolib.Metadata.Media_Info;
      Bounds  : Videolib.Limits.Limit_Set;
      Token   : Videolib.Limits.Cancellation_Token;
      Frame   : in out Frames.Frame;
      Status  : in out Status_Code)
   is
      Item : Queue_Item;
   begin
      Restart_Filters (P);
      Videolib.Filters.Push (P.Chain, Frame, Status);
      if Status = Ok then
         Produce (P, Options, Info, Bounds, Token, Item);
         if Item.Kind = Blocked_Item then
            --  No frame can be read before audio is taken or more input comes: do without the ones after.
            Videolib.Filters.Finish (P.Chain, Status);
            P.Cut := True;
            if Status = Ok then
               Produce (P, Options, Info, Bounds, Token, Item);
            end if;
         end if;
      end if;
      if Status = Ok then
         Status := Item.Status;
         Frame := Item.Frame;
      end if;
      if Status /= Ok then
         Frame := Frames.Null_Frame;
      end if;
   end Refilter;

   --  Seconds that a command waits for a live source or a feed that gives nothing.
   Longest_Wait : constant Duration := 60.0;

   --  Carry out a command.
   procedure Execute
     (P       : in out Producer;
      Options : Session_Options;
      Info    : Videolib.Metadata.Media_Info;
      Cmd     : Command;
      Bounds  : Videolib.Limits.Limit_Set;
      Token  : Videolib.Limits.Cancellation_Token;
      Result : out Reply)
   is
      F      : Frames.Frame;
      S      : Status_Code;
      Placed : Videolib.Readers.Seek_Result;
   begin
      P.Restart := False;
      --  The caller waits for a frame: wait with them for a source that has nothing yet.
      Nav.Set_Patience (P.Navigator, Longest_Wait);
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
               Rewind    : constant Boolean := P.First_Time.Known and then not Cmd.Resume_To.Known;
            begin
               Selection.Append (Cmd.Track);
               if Cmd.Audio /= No_Track then
                  Selection.Append (Cmd.Audio);
               end if;
               Videolib.Readers.Select_Tracks (P.Reader, Selection, S);
               if S = Ok then
                  Videolib.Decoders.Close (P.Decoder);
                  Videolib.Decoders.Configure
                    (P.Decoder,
                     Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (P.Reader), Cmd.Track, Found),
                     Videolib.Readers.Container (P.Reader), Bounds, S, Token, P.Workers, P.Card);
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
                     if Rewind then
                        --  Frames were produced but none is presented: the new track starts at its beginning.
                        Nav.Seek_Frame (P.Navigator, P.Reader, P.Decoder, 0, Videolib.Readers.Previous_Sync, F,
                                        Placed, S, Bounds, Token);
                     end if;
                     if not Rewind or else S in Not_Seekable | Timestamp_Unavailable then
                        Nav.Step_Forward (P.Navigator, P.Reader, P.Decoder, F, S, Bounds, Token);
                     end if;
                  end if;
               end if;
            end;
         when Audio_Command =>
            declare
               Selection : Videolib.Tracks.Track_Id_Vectors.Vector;
               Side      : Videolib.Tracks.Track_Id_Vectors.Vector;
            begin
               Selection.Append (P.Track);
               if Cmd.Audio /= No_Track then
                  Selection.Append (Cmd.Audio);
                  Side.Append (Cmd.Audio);
               end if;
               Videolib.Readers.Select_Tracks (P.Reader, Selection, S);
               if S = Ok then
                  Nav.Keep_Side_Packets (P.Navigator, Side, Bounds.Max_Packet_Queue,
                                         Bounds.Max_Compressed_Queue_Bytes);
                  --  Continue at the presented frame, or at the first one when frames were produced but none
                  --  presented; before any frame the reader has not moved.
                  if Cmd.Resume_To.Known then
                     Nav.Seek_Frame (P.Navigator, P.Reader, P.Decoder, Cmd.Resume_To.Value,
                                     Videolib.Readers.Exact_At_Or_After, F, Placed, S, Bounds, Token);
                  elsif P.Produced > 0 then
                     Nav.Seek_Frame
                       (P.Navigator, P.Reader, P.Decoder, (if P.First_Time.Known then P.First_Time.Value else 0),
                        (if P.First_Time.Known then Videolib.Readers.Exact_At_Or_After
                         else Videolib.Readers.Previous_Sync),
                        F, Placed, S, Bounds, Token);
                  end if;
               end if;
            end;
         when No_Command | Shutdown_Command =>
            S := Invalid_State;
      end case;
      if S not in Invalid_Argument | Timestamp_Unavailable | Not_Seekable | Invalid_State
        and then not (Cmd.Kind = Audio_Command and then S = Ok and then Frames.Is_Null (F))
      then
         --  The position moved: what Open produced is of the old one.
         Drop_First (P);
         Restart_Filters (P);
      end if;
      if S = Ok and then not Frames.Is_Null (F) then
         Note (P, F);
         if P.Filtering then
            Refilter (P, Options, Info, Bounds, Token, F, S);
         end if;
      elsif S = Ok then
         null;
      elsif Cmd.Kind not in Select_Command | Audio_Command and then Cmd.Resume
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
               if R = Ok and then P.Filtering then
                  --  Go on after the picture presented, which may not be the last one made of its frame.
                  Restart_Filters (P);
                  P.Skip_Until := Cmd.Resume_To;
                  Videolib.Filters.Push (P.Chain, G, R);
               end if;
               if R /= Ok then
                  S := R;
               end if;
            end;
         end if;
      end if;
      Result := (Status => S, Frame => F);
      Nav.Set_Patience (P.Navigator, 0.0);
   end Execute;

   procedure Close_Producer (P : in out Producer) is
   begin
      Nav.Forget (P.Navigator);
      Nav.Keep_Side_Packets (P.Navigator, Videolib.Tracks.Track_Id_Vectors.Empty_Vector, 1, 0);
      Videolib.Decoders.Close (P.Decoder);
      Videolib.Readers.Close (P.Reader);
      P.Track := No_Track;
      P.Loops_Done := 0;
      P.First_Time := TS.Unknown;
      P.Last_Time := TS.Unknown;
      P.Advanced := False;
      P.Produced := 0;
      P.Restart := False;
      Drop_First (P);
      Restart_Filters (P);
      Videolib.Filters.Close (P.Chain);
      P.Filtering := False;
   end Close_Producer;

   ------------------------------------------------------------------------------------------------------------
   --  The worker

   --  How long the worker waits before it asks a source again that had nothing yet.
   Input_Pause : constant Duration := 0.005;

   task body Worker is
      S       : Session renames Owner.all;
      Work    : Command;
      Item    : Queue_Item;
      Result  : Reply;
      Taken   : Boolean;
      Carry   : Videolib.Packets.Packet;
      Made    : Generation_Number := 0;
      Waiting : Boolean;

      --  Move side packets from the navigator to the exchange, tagged with the generation they were read
      --  for; one that does not fit is carried until there is room.
      procedure Transfer is
         Got    : Boolean;
         Placed : Side_Result;
      begin
         loop
            if Videolib.Packets.Is_Null (Carry) then
               Nav.Take_Side_Packet (S.Make.Navigator, Carry, Got);
               exit when not Got;
            end if;
            S.Shared.Put_Side (Carry, Made, Placed);
            exit when Placed = Side_Full;
            Videolib.Packets.Release (Carry);
         end loop;
         if Videolib.Packets.Is_Null (Carry) and then Nav.Input_Ended (S.Make.Navigator) then
            S.Shared.Mark_Side_End (Made);
         end if;
      end Transfer;
   begin
      loop
         Transfer;
         Waiting := True;
         if not Videolib.Packets.Is_Null (Carry) then
            S.Shared.Wait_Side_Space (Waiting);
         end if;
         if Waiting then
            S.Shared.Next_Work (Work);
            exit when Work.Kind = Shutdown_Command;
            if Work.Kind = No_Command then
               Made := Work.Gen;
               Produce (S.Make, S.Options, S.Info, S.Bounds, S.Token, Item);
               if Item.Kind /= Blocked_Item then
                  Item.Gen := Work.Gen;
                  S.Shared.Put (Item, Taken);
               elsif Item.Status = Need_Input then
                  delay Input_Pause;
               end if;
               --  A rejected item belonged to an older generation: it is released here and never shown.
               Item := (others => <>);
            else
               --  Side packets read before the command are of the old position.
               Videolib.Packets.Release (Carry);
               Made := Work.Gen;
               Execute (S.Make, S.Options, S.Info, Work, S.Bounds, S.Token, Result);
               S.Shared.Answer (Result);
               Result := (others => <>);
            end if;
         end if;
      end loop;
      Videolib.Packets.Release (Carry);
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
      if Kind in Progress | Frame_Dropped | Cue_Change and then Item.Event_Count > 0
        and then Item.Events (Last).Kind = Kind
      then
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
         if not Got and then Item.Shared.Side_Is_Full then
            --  Production waits for the audio consumer.
            Item.Audio_Blocked := True;
         elsif not Got and then Wait then
            --  The worker is gone without an item: report it as a failure rather than waiting.
            Q := (Kind => Failure_Item, Status => Invalid_State, others => <>);
            Got := True;
         end if;
      else
         Produce (Item.Make, Item.Options, Item.Info, Item.Bounds, Item.Token, Q);
         Got := Q.Kind /= Blocked_Item;
         Item.Audio_Blocked := not Got and then Q.Status = Need_Output;
         if not Got then
            Q := (others => <>);
         end if;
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

   ------------------------------------------------------------------------------------------------------------
   --  Audio and subtitles

   function Master_Policy (Item : Session) return Boolean is
     (Item.Audio_Sel /= No_Track and then Item.Options.Audio_Clock /= Video_Clock);

   --  A new audio generation: Flush voids the queued audio, otherwise only its timing changed.
   procedure Audio_Event (Item : in out Session; Flush : Boolean) is
   begin
      if Item.Audio_Sel = No_Track then
         return;
      end if;
      Item.Audio_Gen := Item.Audio_Gen + 1;
      if Flush then
         Item.Audio_Flushed := Item.Audio_Gen;
         Item.Audio_Start := TS.Unknown;
      end if;
      Item.Audio_Acked := False;
      Item.Audio_Stalled := False;
      Push (Item, (if Flush then Audio_Flush else Audio_Timing), Count => Natural_64 (Item.Audio_Gen));
   end Audio_Event;

   --  The media time the subtitles follow.
   function Cue_Time (Item : Session) return Tick is
     (if Item.Audio_Stalled then Item.Audio_Pos
      elsif Item.Current_State in Playing | Buffering and then Item.Anchored then Media_Now (Item, Clock_Now (Item))
      elsif Item.Current_State = Paused then Item.Paused_Media
      elsif Item.Shown_Time.Known then Item.Shown_Time.Value
      else 0);

   function Same_Cues (A, B : Videolib.Subtitles.Cue_Vectors.Vector) return Boolean is
     (Natural (A.Length) = Natural (B.Length)
      and then (for all I in 1 .. Natural (A.Length) => A (I).Sequence = B (I).Sequence));

   --  Report the active cues when they changed (or always, with Force).
   procedure Follow_Cues (Item : in out Session; Force : Boolean := False) is
      Now_Active : Videolib.Subtitles.Cue_Vectors.Vector;
   begin
      if not Item.Has_Cues then
         return;
      end if;
      Now_Active := Videolib.Subtitles.Active (Item.Cues, Cue_Time (Item));
      if Force or else not Same_Cues (Now_Active, Item.Cue_Active) then
         Item.Cue_Active := Now_Active;
         Push (Item, Cue_Change, Count => Natural_64 (Item.Cue_Gen));
      end if;
   end Follow_Cues;

   --  The position or the timeline changed: a new cue generation with the active set re-evaluated.
   procedure Cue_Reposition (Item : in out Session) is
   begin
      if Item.Has_Cues then
         Item.Cue_Gen := Item.Cue_Gen + 1;
         Follow_Cues (Item, Force => True);
      end if;
   end Cue_Reposition;

   --  A command that repositions: carried out inline (synchronous) or by the worker after a new generation.
   procedure Run_Command (Item : in out Session; Cmd : Command; Result : out Reply) is
      Work : Command := Cmd;
   begin
      Work.Resume_To := Item.Shown_Time;
      if Work.Kind /= Audio_Command then
         Work.Audio := Item.Audio_Sel;
      end if;
      if Async (Item) then
         --  Refusals must put production back after the presented frame, since the queue is dropped.
         Work.Resume := True;
         Item.Gen := Item.Gen + 1;
         Work.Gen := Item.Gen;
         Drop_Lookahead (Item);
         Item.Shared.Reposition (Item.Gen, Work);
         Item.Audio_Blocked := False;
         Audio_Event (Item, Flush => True);
         Item.Shared.Wait_Reply (Result);
         Item.Shared.Check_Crash;
      else
         Work.Resume := False;
         Execute (Item.Make, Item.Options, Item.Info, Work, Item.Bounds, Item.Token, Result);
         if Result.Status not in Not_Seekable | Invalid_Argument | Timestamp_Unavailable | Invalid_State then
            --  The position moved: what was decoded ahead is of the old position.
            Item.Gen := Item.Gen + 1;
            Drop_Lookahead (Item);
            Item.Audio_Blocked := False;
            Audio_Event (Item, Flush => True);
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
      elsif (if Options.Mode = Asynchronous then 1 else 0) + Options.Decode_Workers - 1 > Bounds.Max_Workers then
         Status := Over_Limit;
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
         Videolib.Readers.Container (Item.Make.Reader), Bounds, Status, Workers => Options.Decode_Workers,
         Card => Options.Card);
      if Status /= Ok then
         Close_Producer (Item.Make);
         return;
      end if;
      Item.Make.Track := Video;
      Item.Make.Workers := Options.Decode_Workers;
      Item.Make.Card := Options.Card;
      Item.Options := Options;
      Item.Bounds := Bounds;
      Item.Token := Videolib.Limits.New_Token;
      if not Options.Filters.Is_Empty then
         Videolib.Filters.Configure
           (Item.Make.Chain, Options.Filters, Status, Bounds, Item.Token,
            Workers => 1 + Integer'Max (0, Bounds.Max_Workers - (if Options.Mode = Asynchronous then 1 else 0)
                                           - (Options.Decode_Workers - 1)));
         if Status /= Ok then
            Close_Producer (Item.Make);
            return;
         end if;
         Item.Make.Filtering := True;
      end if;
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
      Item.Audio_Sel := No_Track;
      Item.Audio_Gen := 0;
      Item.Audio_Flushed := 0;
      Item.Audio_Dec_Gen := 0;
      Item.Audio_Dec_On := False;
      Item.Audio_Acked := False;
      Item.Audio_Stalled := False;
      Item.Audio_Lost := False;
      Item.Audio_Blocked := False;
      Item.Has_Cues := False;
      Item.Cues := Videolib.Subtitles.Empty;
      Item.Cue_Gen := 0;
      Item.Cue_Active.Clear;
      if Options.Audio /= No_Track then
         declare
            T         : constant Videolib.Tracks.Track_Info :=
              Videolib.Metadata.Find_Track (Item.Info, Options.Audio, Found);
            Selection : Videolib.Tracks.Track_Id_Vectors.Vector;
         begin
            if not Found or else T.Kind /= Videolib.Tracks.Audio_Track then
               Close_Producer (Item.Make);
               Status := Invalid_Argument;
               return;
            end if;
            Selection.Append (Video);
            Selection.Append (Options.Audio);
            Videolib.Readers.Select_Tracks (Item.Make.Reader, Selection, Status);
            if Status /= Ok then
               Close_Producer (Item.Make);
               return;
            end if;
            Selection.Delete_First;
            Nav.Keep_Side_Packets (Item.Make.Navigator, Selection, Bounds.Max_Packet_Queue,
                                   Bounds.Max_Compressed_Queue_Bytes);
            Item.Audio_Sel := Options.Audio;
         end;
      end if;
      --  Some variants of a supported codec show only in the video data: decode the first frame, and refuse
      --  the media when it is one of those. Everything else waits for its turn.
      Produce (Item.Make, Item.Options, Item.Info, Item.Bounds, Item.Token, Item.Make.First_Item);
      Item.Make.Has_First := Item.Make.First_Item.Kind /= Blocked_Item;
      if Item.Make.First_Item.Kind = Failure_Item and then Item.Make.First_Item.Status in Unsupported_Status then
         Status := Item.Make.First_Item.Status;
         Close_Producer (Item.Make);
         return;
      end if;
      Item.Current_State := Ready;
      Push (Item, Opened, Track => Video);
      if Item.Has_Audio then
         Push (Item, Audio_Not_Decoded, Track => Item.Audio_Track);
      end if;
      if Options.Mode = Asynchronous then
         if Item.Shared = null then
            Item.Shared := new Exchange;
         end if;
         Item.Shared.Start (Options.Ahead_Frames, Bounds.Max_Packet_Queue, Bounds.Max_Compressed_Queue_Bytes);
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

   procedure Open_Source
     (Item    : in out Session;
      Source  : aliased in out Videolib.Sources.Source;
      Status  : out Status_Code;
      Options : Session_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Time    : Clock_Access := null)
   is
      procedure Open_Reader
        (Reader : in out Videolib.Readers.Reader; Options : Videolib.Readers.Reader_Options; Status : out Status_Code)
      is
      begin
         Videolib.Readers.Open (Reader, Source, Options, Bounds, Status);
      end Open_Reader;
      procedure Run is new Open_Session (Open_Reader);
   begin
      Run (Item, Status, Options, Bounds, Time);
   end Open_Source;

   procedure Open_Feed
     (Item    : in out Session;
      Feed    : aliased in out Videolib.Feeds.Packet_Feed'Class;
      Status  : out Status_Code;
      Options : Session_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Time    : Clock_Access := null)
   is
      procedure Open_Reader
        (Reader : in out Videolib.Readers.Reader; Options : Videolib.Readers.Reader_Options; Status : out Status_Code)
      is
      begin
         Videolib.Readers.Open_Feed (Reader, Feed, Options, Bounds, Status);
      end Open_Reader;
      procedure Run is new Open_Session (Open_Reader);
   begin
      Run (Item, Status, Options, Bounds, Time);
   end Open_Feed;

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
      Audio_Event (Item, Flush => False);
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
      Audio_Event (Item, Flush => False);
      Follow_Cues (Item);
      Status := Ok;
   end Pause;

   --  After a successful reposition with Frame shown: return to the state the command started from.
   procedure Settle (Item : in out Session; Before : Playback_State; F : Frames.Frame) is
      T   : constant TS.Timestamp := Nav.Frame_Time (F);
      Now : constant Tick := Clock_Now (Item);
   begin
      Show (Item, F, T, Now);
      Item.Audio_Start := T;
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
      Cue_Reposition (Item);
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
            Cue_Reposition (Item);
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
      Cue_Reposition (Item);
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
      if Numerator * Item.Rate_D /= Item.Rate_N * Denominator then
         Item.Rate_N := Numerator;
         Item.Rate_D := Denominator;
         Audio_Event (Item, Flush => False);
      end if;
      Status := Ok;
   end Set_Rate;

   --  Present a produced item while paused.
   procedure Present_Step (Item : in out Session; Frame : out Frames.Frame; Status : out Status_Code) is
      T : TS.Timestamp;
   begin
      Fill_Next (Item, Wait => True);
      if not Item.Has_Next then
         --  Production waits for the audio consumer, or for a source that has nothing yet.
         Frame := Frames.Null_Frame;
         Status := (if Item.Audio_Blocked then Need_Output else Need_Input);
         return;
      end if;
      case Item.Next.Kind is
         when Blocked_Item =>
            raise Program_Error with "blocked item queued";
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
      T := Item_Time (Item, Item.Next);
      Show (Item, Item.Next.Frame, T, Clock_Now (Item));
      if T.Known then
         Item.Paused_Media := T.Value;
      end if;
      if Item.Next.Restart then
         Item.Gen := Item.Gen + 1;
         Item.Stats.Loops := Item.Stats.Loops + 1;
         Push (Item, Loop_Restart, Count => Item.Stats.Loops);
         Audio_Event (Item, Flush => False);
         Cue_Reposition (Item);
      end if;
      Frame := Item.Next.Frame;
      Item.Next := (others => <>);
      Item.Has_Next := False;
      Follow_Cues (Item);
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

   procedure Poll_Frame (Item : in out Session; Frame : out Videolib.Frames.Frame; Status : out Status_Code) is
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
         Cue_Reposition (Item);
      end if;
      Item.Last_Now := Now;

      if Master_Policy (Item) and then Item.Audio_Acked and then not Item.Audio_Lost and then not Item.Audio_Stalled
        and then Now - Item.Audio_Report > Item.Options.Audio_Stall
      then
         --  The audio consumer stopped reporting.
         if Item.Options.Audio_Clock = Audio_Master_Pause then
            Item.Audio_Stalled := True;
         else
            Item.Audio_Lost := True;
            Push (Item, Audio_Clock_Lost);
         end if;
      end if;
      if Item.Audio_Stalled then
         Enter (Item, Buffering);
         Status := Would_Block;
         return;
      end if;

      Fill_Next (Item, Wait => False);
      if not Item.Has_Next then
         if Item.Audio_Blocked then
            Status := Need_Output;
            return;
         end if;
         Enter (Item, Buffering);
         Status := Would_Block;
         return;
      end if;
      case Item.Next.Kind is
         when Blocked_Item =>
            raise Program_Error with "blocked item queued";
         when End_Item =>
            if Item.Shown_End_Known and then Now < Item.Shown_End then
               --  The last frame is shown for its whole duration.
               if Item.Current_State = Buffering then
                  --  Nothing is awaited any more: a caller whose clock stands still while Buffering must go on.
                  Enter (Item, Playing);
               end if;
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
         Audio_Event (Item, Flush => False);
         Cue_Reposition (Item);
      elsif not Item.Anchored then
         Anchor (Item, T.Value, Now);
      elsif not Item.Next_Anchored and then Item.Shown_Time.Known and then T.Value < Item.Shown_Time.Value then
         --  The presentation times went back: show the frame now and continue from it.
         Push (Item, Clock_Discontinuity);
         Anchor (Item, T.Value, Now);
         Item.Next_Anchored := True;
         Cue_Reposition (Item);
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
   end Poll_Frame;

   procedure Poll (Item : in out Session; Frame : out Videolib.Frames.Frame; Status : out Status_Code) is
   begin
      Poll_Frame (Item, Frame, Status);
      if Item.Current_State not in Closed | Failed then
         Follow_Cues (Item);
      end if;
   end Poll;

   procedure Select_Audio (Item : in out Session; Track : Track_Id; Status : out Status_Code) is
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
      if Track /= No_Track then
         declare
            T : constant Videolib.Tracks.Track_Info := Videolib.Metadata.Find_Track (Item.Info, Track, Found);
         begin
            if not Found or else T.Kind /= Videolib.Tracks.Audio_Track then
               Status := Invalid_Argument;
               return;
            end if;
         end;
      end if;
      if Track = Item.Audio_Sel then
         Status := Ok;
         return;
      elsif not Item.Info.Seekable then
         --  Choose the audio track at Open (Session_Options.Audio) on input without random access.
         Status := Not_Seekable;
         return;
      elsif Before = Stopped and then Item.Stop_Final then
         Status := Invalid_State;
         return;
      end if;
      Item.Audio_Sel := Track;
      Run_Command (Item, (Kind => Audio_Command, Audio => Track, others => <>), Result);
      Status := Result.Status;
      if Status /= Ok then
         Fail (Item, Status);
         return;
      end if;
      if not Frames.Is_Null (Result.Frame) then
         if Item.Shown_Time.Known then
            Settle (Item, (if Before in Playing | Buffering then Playing else Paused), Result.Frame);
         else
            --  Nothing presented yet: the first frame waits as the next one, as after Stop.
            Item.Next := (Kind => Frame_Item, Frame => Result.Frame, Gen => Item.Gen, Index => 0, others => <>);
            Item.Has_Next := True;
            Item.Fallback_Index := 1;
            Item.Stats.Decoded := Item.Stats.Decoded + 1;
            Cue_Reposition (Item);
         end if;
      end if;
   end Select_Audio;

   procedure Next_Audio
     (Item      : in out Session;
      Packet    : out Videolib.Packets.Packet;
      Audio_Gen : out Generation_Number;
      Status    : out Status_Code)
   is
      Got   : Boolean;
      Ended : Boolean;
   begin
      Packet := Videolib.Packets.Null_Packet;
      Audio_Gen := Item.Audio_Gen;
      if Item.Current_State = Closed or else Item.Audio_Sel = No_Track then
         Status := Invalid_State;
         return;
      end if;
      if Async (Item) then
         Item.Shared.Take_Side (Packet, Got, Ended);
         Item.Shared.Check_Crash;
      else
         Nav.Take_Side_Packet (Item.Make.Navigator, Packet, Got);
         Ended := not Got and then Nav.Input_Ended (Item.Make.Navigator);
      end if;
      if Got then
         Item.Audio_Blocked := False;
         Status := Ok;
      else
         Status := (if Ended then End_Of_Stream else Would_Block);
      end if;
   end Next_Audio;

   procedure Next_Audio_Samples
     (Item      : in out Session;
      Samples   : in out Audiolib.Buffers.Buffer;
      Start     : out Tick;
      Audio_Gen : out Generation_Number;
      Status    : out Status_Code)
   is
      Packet : Videolib.Packets.Packet;

      --  The first packet may begin before the frame presented; its samples from there on are wanted.
      procedure Start_Audio is
      begin
         if Item.Audio_Start.Known then
            Item.Audio_Dec.Start_At (Item.Audio_Start.Value);
         end if;
      end Start_Audio;
   begin
      Start := 0;
      loop
         Next_Audio (Item, Packet, Audio_Gen, Status);
         if Status = End_Of_Stream and then Item.Audio_Dec_On and then not Item.Audio_Drained
           and then Item.Audio_Dec.Track = Item.Audio_Sel and then Item.Audio_Dec_Gen = Item.Audio_Flushed
         then
            --  What the decoder still holds, once.
            Item.Audio_Drained := True;
            Item.Audio_Dec.Drain (Samples, Start, Status);
            if Status = Ok and then Samples.Frames = 0 then
               Status := End_Of_Stream;
            end if;
            return;
         elsif Status /= Ok then
            return;
         end if;
         Item.Audio_Drained := False;
         --  A decoder for the delivered track, configured from its descriptor.
         if not Item.Audio_Dec_On or else Item.Audio_Dec.Track /= Item.Audio_Sel then
            declare
               Found : Boolean;
               T     : constant Videolib.Tracks.Track_Info :=
                 Videolib.Metadata.Find_Track (Item.Info, Item.Audio_Sel, Found);
            begin
               Item.Audio_Dec_On := False;
               if not Found then
                  Status := Invalid_State;
                  return;
               end if;
               Item.Audio_Dec.Configure (T, Packet, Status);
               Item.Audio_Dec.Set_Output (Item.Options.Audio_Output);
               if Status /= Ok then
                  return;
               end if;
               Item.Audio_Dec_On := True;
               --  After a seek or a track change the decoder does not start at the start of the track.
               if Item.Audio_Flushed > 0 then
                  Item.Audio_Dec.Reset;
                  Start_Audio;
               end if;
               Item.Audio_Dec_Gen := Item.Audio_Flushed;
            end;
         end if;
         --  A flush voids the decoding history: the first packet of the new generation starts afresh.
         if Item.Audio_Dec_Gen /= Item.Audio_Flushed then
            Item.Audio_Dec.Reset;
            Start_Audio;
            Item.Audio_Dec_Gen := Item.Audio_Flushed;
         end if;
         Item.Audio_Dec.Decode (Packet, Samples, Start, Status);
         if Status /= Ok or else Samples.Frames > 0 then
            return;
         end if;
      end loop;
   end Next_Audio_Samples;

   function Audio_Format_Known (Item : Session) return Boolean is (Item.Audio_Dec_On);

   function Audio_Format (Item : Session) return Audiolib.Descriptions.Description is
     (Item.Audio_Dec.Description);

   function Audio_Diagnostics (Item : Session) return Audiolib.Diagnostics.Diagnostic_List is
     (Item.Audio_Dec.Diagnostics);

   procedure Report_Audio_Clock
     (Item      : in out Session;
      Audio_Gen : Generation_Number;
      Position  : Tick;
      Status    : out Status_Code)
   is
      Now : Tick;
   begin
      if Item.Current_State in Closed | Failed or else not Master_Policy (Item) then
         Status := Invalid_State;
         return;
      elsif Audio_Gen /= Item.Audio_Gen then
         Status := Invalid_Argument;
         return;
      end if;
      Now := Clock_Now (Item);
      if Item.Audio_Acked and then Position < Item.Audio_Pos then
         Push (Item, Clock_Discontinuity);
         Cue_Reposition (Item);
      end if;
      Item.Audio_Acked := True;
      Item.Audio_Report := Now;
      Item.Audio_Pos := Position;
      Item.Audio_Lost := False;
      if Item.Current_State in Playing | Buffering then
         --  The video follows the audio consumer.
         Anchor (Item, Position, Now);
         Item.Last_Now := Now;
         if Item.Audio_Stalled then
            Item.Audio_Stalled := False;
            Enter (Item, Playing);
         end if;
      end if;
      Status := Ok;
   end Report_Audio_Clock;

   procedure Set_Subtitles (Item : in out Session; Cues : Videolib.Subtitles.Cue_Track; Status : out Status_Code) is
   begin
      if Item.Current_State in Closed | Failed then
         Status := Invalid_State;
         return;
      end if;
      Item.Cues := Cues;
      Item.Has_Cues := True;
      Item.Cue_Active.Clear;
      Cue_Reposition (Item);
      Status := Ok;
   end Set_Subtitles;

   procedure Clear_Subtitles (Item : in out Session) is
   begin
      if Item.Has_Cues then
         Item.Cue_Gen := Item.Cue_Gen + 1;
         Item.Cue_Active.Clear;
         Item.Has_Cues := False;
         Item.Cues := Videolib.Subtitles.Empty;
         if Item.Current_State /= Closed then
            Push (Item, Cue_Change, Count => Natural_64 (Item.Cue_Gen));
         end if;
      end if;
   end Clear_Subtitles;

   ------------------------------------------------------------------------------------------------------------
   --  Queries

   function State (Item : Session) return Playback_State is (Item.Current_State);

   function Failure (Item : Session) return Status_Code is (Item.Failed_With);

   function Current (Item : Session) return Videolib.Frames.Frame is (Item.Shown);

   function Position (Item : Session) return Videolib.Timestamps.Timestamp is (Item.Shown_Time);

   function Next_Due (Item : Session) return Videolib.Timestamps.Timestamp is
      Result : TS.Timestamp := TS.Unknown;
   begin
      if Item.Current_State /= Playing or else not Item.Anchored then
         return TS.Unknown;
      end if;
      if Item.Has_Next and then Item.Next.Kind = Frame_Item then
         declare
            T : constant TS.Timestamp := Item_Time (Item, Item.Next);
         begin
            if T.Known then
               Result := TS.At_Tick (Due (Item, T.Value));
            end if;
         end;
      end if;
      if Item.Has_Cues then
         declare
            Change : Tick;
            Found  : Boolean;
         begin
            Videolib.Subtitles.Next_Change (Item.Cues, Cue_Time (Item), Change, Found);
            if Found and then (not Result.Known or else Due (Item, Change) < Result.Value) then
               Result := TS.At_Tick (Due (Item, Change));
            end if;
         end;
      end if;
      return Result;
   end Next_Due;

   procedure Set_Lookahead (Item : in out Session; Frames : Positive) is
   begin
      if Item.Shared /= null then
         Item.Options.Ahead_Frames := Positive'Min (Frames, Positive'Min (Max_Ahead,
            Item.Bounds.Max_Output_Queue_Frames));
         Item.Shared.Resize (Item.Options.Ahead_Frames);
      end if;
   end Set_Lookahead;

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

   function Delivered_Audio (Item : Session) return Track_Id is
     (if Item.Current_State = Closed then No_Track else Item.Audio_Sel);

   function Audio_Generation (Item : Session) return Generation_Number is (Item.Audio_Gen);

   function Audio_Master (Item : Session) return Boolean is
     (Master_Policy (Item) and then Item.Audio_Acked and then not Item.Audio_Lost);

   procedure Rate (Item : Session; Numerator, Denominator : out Positive) is
   begin
      Numerator := Item.Rate_N;
      Denominator := Item.Rate_D;
   end Rate;

   function Active_Cues (Item : Session) return Videolib.Subtitles.Cue_Vectors.Vector is (Item.Cue_Active);

   function Cue_Generation (Item : Session) return Generation_Number is (Item.Cue_Gen);

   function Tasks (Item : Session) return Natural is
     ((if Has_Worker (Item) then 1 else 0) + Videolib.Decoders.Helper_Tasks (Item.Make.Decoder));

   procedure Accounting (Item : Session; Live : out Byte_Count; Peak : out Byte_Count) is
      Reader_Live, Reader_Peak, Decoder_Live, Decoder_Peak : Byte_Count;
   begin
      Videolib.Readers.Accounting (Item.Make.Reader, Reader_Live, Reader_Peak);
      Videolib.Decoders.Accounting (Item.Make.Decoder, Decoder_Live, Decoder_Peak);
      Live := Reader_Live + Decoder_Live;
      Peak := Reader_Peak + Decoder_Peak;
   end Accounting;

end Videolib.Playback;
