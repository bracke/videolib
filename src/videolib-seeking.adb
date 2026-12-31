with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Videolib.Diagnostics;
with Videolib.Internal.Audio_Lead;
with Videolib.Internal.Packet_Bridge;
with Videolib.Metadata;

package body Videolib.Seeking is

   use type Videolib.Readers.Reader_State;
   use type Videolib.Readers.Seek_Mode;
   use type Videolib.Decoders.Decoder_State;
   use type Videolib.Timestamps.Time_Base;

   package TS renames Videolib.Timestamps;

   --  Packets and bytes read by one operation.
   type Spending is record
      Packets : Natural_64 := 0;
      Bytes   : Byte_Count := 0;
   end record;

   function State (Item : Navigator) return Position_State is (Item.Current);

   function Frame_Time (Frame : Videolib.Frames.Frame) return Videolib.Timestamps.Timestamp is
      Info   : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Frame);
      Result : TS.Timestamp;
      Status : Status_Code;
   begin
      if not Info.PTS.Known then
         return TS.Unknown;
      end if;
      TS.Rescale (Info.PTS, Info.Time_Base, TS.Nanoseconds, Result, Status);
      return (if Status = Ok then Result else TS.Unknown);
   end Frame_Time;

   function Time (Item : Navigator) return Videolib.Timestamps.Timestamp is
      Result : TS.Timestamp;
      Status : Status_Code;
   begin
      if Item.Current /= At_Frame then
         return TS.Unknown;
      end if;
      TS.Rescale (TS.At_Tick (Item.Last_PTS), Item.Last_Base, TS.Nanoseconds, Result, Status);
      return (if Status = Ok then Result else TS.Unknown);
   end Time;

   procedure Keep_Side_Packets
     (Item      : in out Navigator;
      Tracks    : Videolib.Tracks.Track_Id_Vectors.Vector;
      Capacity  : Positive;
      Max_Bytes : Byte_Count) is
   begin
      Clear_Side_Packets (Item);
      Item.Side_Tracks := Tracks;
      Item.Side_Limit := Capacity;
      Item.Side_Max := Max_Bytes;
   end Keep_Side_Packets;

   function Side_Count (Item : Navigator) return Natural is (Natural (Item.Side.Length));

   procedure Take_Side_Packet (Item : in out Navigator; Packet : out Videolib.Packets.Packet; Got : out Boolean) is
   begin
      Got := not Item.Side.Is_Empty;
      if Got then
         Packet := Item.Side.First_Element;
         Item.Side_Bytes := Item.Side_Bytes - Videolib.Packets.Size (Packet);
         Item.Side.Delete_First;
      else
         Packet := Videolib.Packets.Null_Packet;
      end if;
   end Take_Side_Packet;

   procedure Clear_Side_Packets (Item : in out Navigator) is
   begin
      Item.Side.Clear;
      Item.Side_Bytes := 0;
   end Clear_Side_Packets;

   function Input_Ended (Item : Navigator) return Boolean is (Item.Ended);

   function Side_Full (Item : Navigator) return Boolean is
     (not Item.Side_Tracks.Is_Empty
      and then (Natural (Item.Side.Length) >= Item.Side_Limit or else Item.Side_Bytes >= Item.Side_Max));

   --  Queue a side packet; during a seek the oldest one gives way when the queue is full. The packets
   --  that only prepare a decoder may be more than its limit: Trim_Side leaves no others.
   procedure Keep (Item : in out Navigator; Packet : Videolib.Packets.Packet) is
   begin
      while Item.In_Seek and then not Item.Side.Is_Empty
        and then (Natural (Item.Side.Length) >= Item.Side_Limit + Videolib.Internal.Audio_Lead.Max_History
                  or else Item.Side_Bytes + Videolib.Packets.Size (Packet) > Item.Side_Max)
      loop
         Item.Side_Bytes := Item.Side_Bytes - Videolib.Packets.Size (Item.Side.First_Element);
         Item.Side.Delete_First;
      end loop;
      Item.Side.Append (Packet);
      Item.Side_Bytes := Item.Side_Bytes + Videolib.Packets.Size (Packet);
   end Keep;

   --  After a seek or a backward step: drop side packets that end at or before the frame found, except the last ones of
   --  a track whose next packets cannot be decoded completely without them.
   procedure Trim_Side
     (Item : in out Navigator; Reader : Videolib.Readers.Reader; Frame : Videolib.Frames.Frame)
   is
      package Lead renames Videolib.Internal.Audio_Lead;

      type Track_Lead is record
         Track : Track_Id;
         Left  : Lead.Lead;
         --  The end of the encoder's delay in the track's time base, and whether a packet kept begins before it. The
         --  packets before that one are then kept as well: Audio_Decoder takes them for the start of the track.
         Delay_End : Tick := 0;
         At_Start  : Boolean := False;
      end record;
      package Lead_Lists is new Ada.Containers.Vectors (Positive, Track_Lead);

      Start : constant TS.Timestamp := Frame_Time (Frame);
      Kept  : Packet_Lists.List;
      Leads : Lead_Lists.Vector;
   begin
      Item.In_Seek := False;
      if not Start.Known then
         return;
      end if;
      for T of Videolib.Readers.Inspect (Reader).Tracks loop
         if T.Kind in Videolib.Tracks.Audio_Track then
            Leads.Append
              (Track_Lead'(T.Id, (Lead.Lead_Of (T.Codec, (if T.Audio.Rate_Known then T.Audio.Sample_Rate else 0),
                                               Mono => T.Audio.Channels_Known and then T.Audio.Channels = 1,
                                               Cut  => Ada.Strings.Unbounded.Index (T.Codec_Tag, "wFormatTag") = 1,
                                               History => Lead.History (T))
                                  with delta Start => Lead.Starts_Seldom (T)),
                           Delay_End => (if T.Audio.Delay_Known then T.Audio.Codec_Delay else 0),
                           At_Start  => False));
         end if;
      end loop;
      Item.Side_Bytes := 0;
      for P of reverse Item.Side loop
         declare
            Stop  : constant TS.Timestamp := Lead.End_Of (P);
            Track : constant Track_Id := Videolib.Packets.Info (P).Track;
            Keeps : Boolean := not Stop.Known or else Stop.Value > Start.Value;
            Into  : Boolean := False;
         begin
            if not Keeps then
               for L of Leads loop
                  if L.Track = Track and then (Lead.Needed (L.Left) or else L.At_Start) then
                     if Lead.Needed (L.Left) then
                        Lead.Take (L.Left, Natural_64 (Videolib.Packets.Size (P)),
                                   First => (if Videolib.Packets.Size (P) > 0
                                             then Videolib.Packets.Payload (P) (1) else 0));
                     end if;
                     L.At_Start := Videolib.Packets.Info (P).PTS.Known
                       and then Videolib.Packets.Info (P).PTS.Value <= L.Delay_End;
                     Keeps := True;
                     Into := True;
                  end if;
               end loop;
            end if;
            if Keeps then
               declare
                  Marked : Videolib.Packets.Packet := P;
               begin
                  if Into then
                     Videolib.Internal.Packet_Bridge.Update
                       (Marked, (Videolib.Packets.Info (P) with delta Lead_In => True));
                  end if;
                  Kept.Prepend (Marked);
               end;
               Item.Side_Bytes := Item.Side_Bytes + Videolib.Packets.Size (P);
            end if;
         end;
      end loop;
      Item.Side := Kept;
   end Trim_Side;

   procedure Set_Patience (Item : in out Navigator; Limit : Duration) is
   begin
      Item.Patience := Limit;
   end Set_Patience;

   procedure Forget (Item : in out Navigator) is
   begin
      Item.In_Seek := False;
      Item.Held.Clear;
      Item.Current := Not_Started;
      Item.Bound := False;
   end Forget;

   overriding procedure Finalize (Item : in out Navigator) is
   begin
      Item.Held.Clear;
   end Finalize;

   --  Lose the position after a failure that moved the reader or the decoder.
   procedure Lose (Item : in out Navigator) is
   begin
      Item.In_Seek := False;
      Item.Held.Clear;
      Item.Current := Unknown_Position;
      Item.Bound := False;
   end Lose;

   --  Whether the reader and the decoder can be used together.
   function Usable_Pair
     (Reader  : Videolib.Readers.Reader;
      Decoder : Videolib.Decoders.Decoder) return Boolean
   is
      Found : Boolean;
   begin
      if Videolib.Readers.State (Reader) not in Videolib.Readers.Open | Videolib.Readers.Ended
        or else Videolib.Decoders.State (Decoder) = Videolib.Decoders.Unconfigured
      then
         return False;
      end if;
      declare
         Track : constant Videolib.Tracks.Track_Info :=
           Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (Reader), Videolib.Decoders.Track (Decoder), Found);
         pragma Unreferenced (Track);
      begin
         return Found;
      end;
   end Usable_Pair;

   --  Whether the Navigator's position still describes the reader and the decoder.
   function In_Step
     (Item    : Navigator;
      Reader  : Videolib.Readers.Reader;
      Decoder : Videolib.Decoders.Decoder) return Boolean is
     (Item.Current = Not_Started
      or else (Item.Current /= Unknown_Position and then Item.Bound
               and then Item.Reader_Gen = Videolib.Readers.Generation (Reader)
               and then Item.Decoder_Gen = Videolib.Decoders.Generation (Decoder)));

   --  Record the reader's and the decoder's generations as those of the position.
   procedure Bind
     (Item    : in out Navigator;
      Reader  : Videolib.Readers.Reader;
      Decoder : Videolib.Decoders.Decoder) is
   begin
      Item.Reader_Gen := Videolib.Readers.Generation (Reader);
      Item.Decoder_Gen := Videolib.Decoders.Generation (Decoder);
      Item.Bound := True;
   end Bind;

   --  Make Frame the delivered frame.
   procedure Deliver
     (Item    : in out Navigator;
      Reader  : Videolib.Readers.Reader;
      Decoder : Videolib.Decoders.Decoder;
      Frame   : Videolib.Frames.Frame)
   is
      Info : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Frame);
   begin
      if Info.PTS.Known then
         Item.Current := At_Frame;
         Item.Last_PTS := Info.PTS.Value;
         Item.Last_Base := Info.Time_Base;
      else
         --  A frame without a time can be delivered, but no later step can be placed relative to it.
         Item.Current := Unknown_Position;
      end if;
      Bind (Item, Reader, Decoder);
      if Item.Current = Unknown_Position then
         Item.Bound := False;
      end if;
   end Deliver;

   --  The next frame of the decoder in presentation order, feeding it packets of its track from the reader
   --  and draining it at the end of the stream.
   procedure Next_Frame
     (Item    : in out Navigator;
      Reader  : in out Videolib.Readers.Reader;
      Decoder : in out Videolib.Decoders.Decoder;
      Frame   : out Videolib.Frames.Frame;
      Status  : out Status_Code;
      Spent   : in out Spending;
      Bounds  : Videolib.Limits.Limit_Set;
      Token   : Videolib.Limits.Cancellation_Token)
   is
      Packet : Videolib.Packets.Packet;
      S      : Status_Code;
      Waited : Duration := 0.0;
      Nap    : constant Duration := 0.002;
   begin
      loop
         Videolib.Decoders.Receive (Decoder, Frame, S);
         if S /= Need_Input then
            Status := S;
            return;
         end if;
         if Videolib.Limits.Is_Cancelled (Token) then
            Status := Cancelled;
            return;
         end if;
         if Side_Full (Item) then
            --  Reading on would cost side packets during a seek and is not possible otherwise: first take what the
            --  decoder has ahead. An ended decoder answers Invalid_State, and Receive as before.
            Videolib.Decoders.Catch_Up (Decoder, S);
            Videolib.Decoders.Receive (Decoder, Frame, S);
            if S /= Need_Input then
               Status := S;
               return;
            elsif not Item.In_Seek then
               Status := Need_Output;
               return;
            end if;
         end if;
         Videolib.Readers.Next_Packet (Reader, Packet, S);
         if S = End_Of_Stream then
            Item.Ended := True;
            if Videolib.Decoders.State (Decoder) in Videolib.Decoders.Draining | Videolib.Decoders.Ended then
               --  Drained and empty: Receive would have said so; nothing more can come.
               Status := End_Of_Stream;
               return;
            end if;
            Videolib.Decoders.Drain (Decoder, S);
            --  Frames decoded before a failure come first; Receive then answers with the failure.
            if S /= Ok and then Videolib.Decoders.Queued (Decoder) = 0 then
               Status := S;
               return;
            end if;
         elsif S = Need_Input and then Item.Patience > 0.0 then
            if Waited >= Item.Patience then
               Status := Timed_Out;
               return;
            end if;
            delay Nap;
            Waited := Waited + Nap;
         elsif S /= Ok then
            Status := S;
            return;
         else
            Waited := 0.0;
            Spent.Packets := Spent.Packets + 1;
            Spent.Bytes := Spent.Bytes + Videolib.Packets.Size (Packet);
            if Spent.Packets > Bounds.Max_Seek_Scan_Packets or else Spent.Bytes > Bounds.Max_Seek_Scan_Bytes then
               Status := Over_Limit;
               return;
            end if;
            if Videolib.Packets.Info (Packet).Track = Videolib.Decoders.Track (Decoder) then
               Videolib.Decoders.Submit (Decoder, Packet, S);
               if S = Need_Output then
                  --  The output queue was empty when the packet was read: a codec that queues more frames
                  --  than Max_Output_Queue_Frames from one packet cannot be stepped within the limits.
                  Status := Over_Limit;
                  return;
               elsif S /= Ok and then Videolib.Decoders.Queued (Decoder) = 0 then
                  Status := S;
                  return;
               end if;
            elsif Item.Side_Tracks.Contains (Videolib.Packets.Info (Packet).Track) then
               Keep (Item, Packet);
            end if;
         end if;
      end loop;
   end Next_Frame;

   --  Whether frame time A (in base AB) is before B (in BB).
   function Before (A : Tick; AB : TS.Time_Base; B : Tick; BB : TS.Time_Base) return Boolean is
     (TS.Compare (A, AB, B, BB) < 0);

   --  Whether, for frames A < Target <= B, A is at least as near Target as B (a tie goes to A).
   function Earlier_Is_Nearer
     (A : Videolib.Frames.Frame; B : Videolib.Frames.Frame; Target : Tick) return Boolean
   is
      IA : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (A);
      IB : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (B);
      Sum, Twice : Tick;
      S1, S2     : Status_Code;
   begin
      --  Target - A <= B - Target  <=>  2 Target <= A + B, compared exactly when both share a base.
      if IA.Time_Base = IB.Time_Base then
         TS.Add (IA.PTS.Value, IB.PTS.Value, Sum, S1);
         TS.Add (Target, Target, Twice, S2);
         if S1 = Ok and then S2 = Ok then
            return TS.Compare (Twice, TS.Nanoseconds, Sum, IA.Time_Base) <= 0;
         end if;
      end if;
      declare
         NA : constant TS.Timestamp := Frame_Time (A);
         NB : constant TS.Timestamp := Frame_Time (B);
         DA, DB : Tick;
      begin
         if not NA.Known or else not NB.Known then
            return True;
         end if;
         TS.Subtract (Target, NA.Value, DA, S1);
         TS.Subtract (NB.Value, Target, DB, S2);
         return S1 /= Ok or else S2 /= Ok or else DA <= DB;
      end;
   end Earlier_Is_Nearer;

   procedure Seek_Frame
     (Item    : in out Navigator;
      Reader  : in out Videolib.Readers.Reader;
      Decoder : in out Videolib.Decoders.Decoder;
      Target  : Tick;
      Mode    : Videolib.Readers.Seek_Mode;
      Frame   : out Videolib.Frames.Frame;
      Result  : out Videolib.Readers.Seek_Result;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
   is
      Placed : Videolib.Readers.Seek_Result;
      Spent  : Spending;
      F      : Videolib.Frames.Frame;
      S      : Status_Code;

      --  The other views of the time of Frame, for Nearest_Frame.
      Views  : Frame_Lists.List;

      --  A frame came since the reader was placed.
      Any    : Boolean := False;

      --  Whether decoding failed for want of an earlier picture.
      function Lacks_Reference return Boolean is
         use type Videolib.Diagnostics.Diagnostic_Code;
         List : constant Videolib.Diagnostics.Diagnostic_List := Videolib.Decoders.Diagnostics (Decoder);
      begin
         return (for some I in 1 .. List.Count =>
                   List.Items (I).Code = Videolib.Diagnostics.Codec_Missing_Reference);
      end Lacks_Reference;

      --  Whether the point the reader found gave no picture up to the end of the file.
      function Nothing_There return Boolean is
      begin
         return S = End_Of_Stream and then Mode /= Videolib.Readers.Next_Sync and then Placed.Sync_Time.Known;
      end Nothing_There;

      --  Whether the first frame is later than the target although the point was not. AVI knows only the order of
      --  decoding: the B pictures after a key picture are shown before it and need the pictures before it.
      function Late return Boolean is
         Slack : constant := 1_000;
      begin
         if S /= Ok or else Mode not in Videolib.Readers.Exact_At_Or_After | Videolib.Readers.Nearest_Frame
           or else not Placed.Sync_Time.Known or else Placed.Sync_Time.Value > Tick'Last - Slack
         then
            return False;
         end if;
         declare
            Info : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (F);
         begin
            return Info.PTS.Known
              and then TS.Compare (Info.PTS.Value, Info.Time_Base, Target, TS.Nanoseconds) > 0
              and then TS.Compare
                         (Info.PTS.Value, Info.Time_Base, Placed.Sync_Time.Value + Slack, TS.Nanoseconds) > 0;
         end;
      end Late;

      --  Files exist that mark predicted pictures as random-access points. When decoding cannot start at the one the
      --  reader found, go on to another: the next one for Next_Sync, the one before for Previous_Sync, and otherwise
      --  back by twice the distance each time, because some files mark every picture. S is not Ok if there is none.
      procedure Place_Again is
         Old  : constant TS.Timestamp := Placed.Sync_Time;
         From : Tick;
      begin
         S := Malformed;
         if not Old.Known then
            return;
         end if;
         case Mode is
            when Videolib.Readers.Next_Sync =>
               if Old.Value = Tick'Last then
                  return;
               end if;
               From := Old.Value + 1;
            when Videolib.Readers.Previous_Sync =>
               From := Old.Value - 1;
            when Videolib.Readers.Exact_At_Or_After | Videolib.Readers.Nearest_Frame =>
               From := Old.Value - Tick'Max (1, Target - Old.Value);
         end case;
         if From < 0 and then Old.Value > 0 then
            From := 0;
         end if;
         Videolib.Readers.Seek
           (Reader, Videolib.Decoders.Track (Decoder), From,
            (if Mode = Videolib.Readers.Next_Sync then Videolib.Readers.Next_Sync else Videolib.Readers.Previous_Sync),
            Placed, S);
         if S = Ok
           and then (not Placed.Sync_Time.Known
                     or else (if Mode = Videolib.Readers.Next_Sync then Placed.Sync_Time.Value <= Old.Value
                              else Placed.Sync_Time.Value >= Old.Value))
         then
            S := Malformed;
         end if;
         if S = Ok then
            Clear_Side_Packets (Item);
            Item.Ended := False;
            Result.Sync_Time := Placed.Sync_Time;
            Videolib.Decoders.Reset (Decoder, S);
         end if;
      end Place_Again;

      Failure : Status_Code;
   begin
      Frame := Videolib.Frames.Null_Frame;
      Result := (Requested => Target, others => <>);
      if not Usable_Pair (Reader, Decoder) then
         Status := Invalid_State;
         return;
      elsif Videolib.Limits.Is_Cancelled (Token) then
         Status := Cancelled;
         return;
      end if;
      Videolib.Readers.Seek
        (Reader, Videolib.Decoders.Track (Decoder), Target,
         (if Mode = Videolib.Readers.Next_Sync then Videolib.Readers.Next_Sync else Videolib.Readers.Previous_Sync),
         Placed, S);
      if S = End_Of_Stream and then Mode /= Videolib.Readers.Next_Sync then
         --  The target is before the first picture, which is then the one to begin with.
         Videolib.Readers.Seek
           (Reader, Videolib.Decoders.Track (Decoder), Target, Videolib.Readers.Next_Sync, Placed, S);
      end if;
      Result.Sync_Time := Placed.Sync_Time;
      if S in Not_Seekable | Invalid_Argument | Timestamp_Unavailable | Invalid_State then
         --  Refused before anything moved.
         Status := S;
         return;
      end if;
      Item.Held.Clear;
      Clear_Side_Packets (Item);
      Item.Ended := False;
      Item.In_Seek := True;
      if S not in Ok | End_Of_Stream then
         Lose (Item);
         Status := S;
         return;
      end if;
      Videolib.Decoders.Reset (Decoder, Status);
      if Status /= Ok then
         Lose (Item);
         return;
      end if;
      if S = End_Of_Stream then
         Item.Current := At_End;
         Item.In_Seek := False;
         Item.Ended := True;
         Bind (Item, Reader, Decoder);
         Status := End_Of_Stream;
         return;
      end if;

      loop
         Next_Frame (Item, Reader, Decoder, F, S, Spent, Bounds, Token);
         while not Any and then ((S = Malformed and then Lacks_Reference) or else Nothing_There or else Late) loop
            Failure := S;
            Videolib.Frames.Release (F);
            Place_Again;
            if S = Ok then
               Next_Frame (Item, Reader, Decoder, F, S, Spent, Bounds, Token);
            elsif Failure = Ok then
               --  No earlier point: what the first one gave is all there is.
               Videolib.Readers.Seek
                 (Reader, Videolib.Decoders.Track (Decoder), Target, Videolib.Readers.Previous_Sync, Placed, S);
               if S = Ok then
                  Clear_Side_Packets (Item);
                  Item.Ended := False;
                  Result.Sync_Time := Placed.Sync_Time;
                  Videolib.Decoders.Reset (Decoder, S);
               end if;
               if S = Ok then
                  Next_Frame (Item, Reader, Decoder, F, S, Spent, Bounds, Token);
               end if;
               exit;
            else
               S := (if S = End_Of_Stream and then Mode = Videolib.Readers.Next_Sync then S else Failure);
               exit;
            end if;
         end loop;
         Any := True;
         if S = End_Of_Stream then
            if Mode = Videolib.Readers.Nearest_Frame and then not Videolib.Frames.Is_Null (Frame) then
               --  Beyond the last frame: the last frame is the nearest.
               Item.Held := Views;
               exit;
            end if;
            Item.Current := At_End;
            Item.In_Seek := False;
            Bind (Item, Reader, Decoder);
            Videolib.Frames.Release (Frame);
            Status := End_Of_Stream;
            return;
         elsif S /= Ok then
            Videolib.Frames.Release (Frame);
            Lose (Item);
            Status := S;
            return;
         end if;
         declare
            Info : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (F);
         begin
            case Mode is
               when Videolib.Readers.Previous_Sync | Videolib.Readers.Next_Sync =>
                  Frame := F;
                  exit;
               when Videolib.Readers.Exact_At_Or_After | Videolib.Readers.Nearest_Frame =>
                  if not Info.PTS.Known then
                     Videolib.Frames.Release (F);
                     Videolib.Frames.Release (Frame);
                     Lose (Item);
                     Status := Timestamp_Unavailable;
                     return;
                  end if;
                  if not Before (Info.PTS.Value, Info.Time_Base, Target, TS.Nanoseconds) then
                     if Mode = Videolib.Readers.Nearest_Frame and then not Videolib.Frames.Is_Null (Frame)
                       and then Earlier_Is_Nearer (Frame, F, Target)
                     then
                        Item.Held := Views;
                        Item.Held.Append (F);
                     else
                        Frame := F;
                     end if;
                     exit;
                  end if;
                  --  Earlier than the target: a candidate for Nearest_Frame, discarded otherwise.
                  if Mode = Videolib.Readers.Nearest_Frame then
                     if Info.View > 0 and then not Videolib.Frames.Is_Null (Frame) then
                        Views.Append (F);
                     else
                        Views.Clear;
                        Frame := F;
                     end if;
                  end if;
            end case;
            Videolib.Frames.Release (F);
         end;
      end loop;
      Videolib.Frames.Release (F);
      Deliver (Item, Reader, Decoder, Frame);
      Trim_Side (Item, Reader, Frame);
      Result.Actual := Frame_Time (Frame);
      declare
         Info : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Frame);
      begin
         Result.Exact :=
           (case Mode is
               when Videolib.Readers.Previous_Sync | Videolib.Readers.Next_Sync =>
                 Info.PTS.Known and then TS.Compare (Info.PTS.Value, Info.Time_Base, Target, TS.Nanoseconds) = 0,
               when Videolib.Readers.Exact_At_Or_After | Videolib.Readers.Nearest_Frame => True);
      end;
      Status := Ok;
   end Seek_Frame;

   procedure Step_Forward
     (Item    : in out Navigator;
      Reader  : in out Videolib.Readers.Reader;
      Decoder : in out Videolib.Decoders.Decoder;
      Frame   : out Videolib.Frames.Frame;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
   is
      Spent : Spending;
   begin
      Frame := Videolib.Frames.Null_Frame;
      if not Usable_Pair (Reader, Decoder) or else not In_Step (Item, Reader, Decoder) then
         if Item.Current /= Not_Started then
            Lose (Item);
         end if;
         Status := Invalid_State;
         return;
      elsif Item.Current = At_End then
         Status := End_Of_Stream;
         return;
      elsif Videolib.Limits.Is_Cancelled (Token) then
         Status := Cancelled;
         return;
      end if;
      if not Item.Held.Is_Empty then
         if Videolib.Frames.Info (Item.Held.First_Element).Generation /= Videolib.Decoders.Generation (Decoder) then
            Lose (Item);
            Status := Invalid_State;
            return;
         end if;
         Frame := Item.Held.First_Element;
         Item.Held.Delete_First;
         Deliver (Item, Reader, Decoder, Frame);
         Status := Ok;
         return;
      end if;
      Next_Frame (Item, Reader, Decoder, Frame, Status, Spent, Bounds, Token);
      case Status is
         when Ok =>
            Deliver (Item, Reader, Decoder, Frame);
         when End_Of_Stream =>
            Item.Current := At_End;
            Bind (Item, Reader, Decoder);
         when Need_Output | Need_Input =>
            --  Nothing was read, or no more yet: the position stands.
            null;
         when Cancelled | Over_Limit =>
            --  Packets were consumed without a frame: the next frame is no longer the one after the position.
            Lose (Item);
         when others =>
            Lose (Item);
      end case;
   end Step_Forward;

   procedure Step_Backward
     (Item    : in out Navigator;
      Reader  : in out Videolib.Readers.Reader;
      Decoder : in out Videolib.Decoders.Decoder;
      Frame   : out Videolib.Frames.Frame;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
   is
      Here      : constant TS.Timestamp := Time (Item);
      Mark      : constant Tick := Item.Last_PTS;
      Mark_Base : constant TS.Time_Base := Item.Last_Base;
      Spent     : Spending;
      Target    : Tick;
      Last_Sync : TS.Timestamp := TS.Unknown;
      Placed    : Videolib.Readers.Seek_Result;
      First     : Boolean := True;
      S         : Status_Code;
   begin
      Frame := Videolib.Frames.Null_Frame;
      if not Usable_Pair (Reader, Decoder) or else not In_Step (Item, Reader, Decoder)
        or else Item.Current /= At_Frame
      then
         if Item.Current /= Not_Started then
            Lose (Item);
         end if;
         Status := Invalid_State;
         return;
      elsif not Here.Known then
         Status := Timestamp_Unavailable;
         return;
      elsif Videolib.Limits.Is_Cancelled (Token) then
         Status := Cancelled;
         return;
      end if;
      TS.Subtract (Here.Value, 1, Target, S);
      if S /= Ok then
         Status := Timestamp_Unavailable;
         return;
      end if;
      loop
         Videolib.Readers.Seek
           (Reader, Videolib.Decoders.Track (Decoder), Target, Videolib.Readers.Previous_Sync, Placed, S);
         if First and then S in Not_Seekable | Invalid_Argument | Timestamp_Unavailable | Invalid_State then
            Status := S;
            return;
         end if;
         First := False;
         Item.Held.Clear;
         Clear_Side_Packets (Item);
         Item.Ended := False;
         Item.In_Seek := True;
         if S /= Ok then
            Lose (Item);
            Status := (if S = End_Of_Stream then Malformed else S);
            return;
         end if;
         Videolib.Decoders.Reset (Decoder, S);
         if S /= Ok then
            Lose (Item);
            Status := S;
            return;
         end if;
         declare
            Candidate : Videolib.Frames.Frame;
            Views     : Frame_Lists.List;
            Next      : Videolib.Frames.Frame;
            F         : Videolib.Frames.Frame;
         begin
            loop
               Next_Frame (Item, Reader, Decoder, F, S, Spent, Bounds, Token);
               exit when S = End_Of_Stream;
               if S /= Ok then
                  Lose (Item);
                  Status := S;
                  return;
               end if;
               declare
                  Info : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (F);
               begin
                  if not Info.PTS.Known then
                     Lose (Item);
                     Status := Timestamp_Unavailable;
                     return;
                  end if;
                  if Before (Info.PTS.Value, Info.Time_Base, Mark, Mark_Base) then
                     if Info.View > 0 and then not Videolib.Frames.Is_Null (Candidate) then
                        Views.Append (F);
                     else
                        Views.Clear;
                        Candidate := F;
                     end if;
                  else
                     Next := F;
                     exit;
                  end if;
               end;
               Videolib.Frames.Release (F);
            end loop;
            if not Videolib.Frames.Is_Null (Candidate) then
               Frame := Candidate;
               Item.Held := Views;
               if not Videolib.Frames.Is_Null (Next) then
                  Item.Held.Append (Next);
               end if;
               Deliver (Item, Reader, Decoder, Frame);
               Trim_Side (Item, Reader, Frame);
               Status := Ok;
               return;
            end if;
            --  The random-access point's first frame is not earlier than the position: try an earlier point,
            --  unless the reader cannot go further back.
            if not Placed.Sync_Time.Known
              or else (Last_Sync.Known and then Placed.Sync_Time.Value >= Last_Sync.Value)
            then
               if Videolib.Frames.Is_Null (Next) then
                  Lose (Item);
                  Status := Malformed;
                  return;
               end if;
               declare
                  Info : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Next);
               begin
                  if TS.Compare (Info.PTS.Value, Info.Time_Base, Mark, Mark_Base) > 0 then
                     --  The frame at the position did not reappear: the next forward step gives this one.
                     Item.Held.Append (Next);
                  end if;
               end;
               Item.Current := At_Frame;
               Bind (Item, Reader, Decoder);
               Trim_Side (Item, Reader, Next);
               Status := End_Of_Stream;
               return;
            end if;
            Last_Sync := Placed.Sync_Time;
            TS.Subtract (Placed.Sync_Time.Value, 1, Target, S);
            if S /= Ok then
               Lose (Item);
               Status := Timestamp_Unavailable;
               return;
            end if;
         end;
      end loop;
   end Step_Backward;

end Videolib.Seeking;
