with Ada.Characters.Handling;
with Ada.Containers.Doubly_Linked_Lists;
with Ada.Real_Time;
with Ada.Strings.Fixed;
with Ada.Unchecked_Deallocation;
with Http_Client.Auth.Digest;
with Http_Client.Errors;
with Interfaces;
with Videolib.Internal.Network.Addresses;
with Videolib.Internal.Network.Attics;
with Videolib.Internal.Network.Descriptions;
with Videolib.Internal.Network.Payloads;
with Videolib.Internal.Network.RTP;
with Videolib.Internal.Network.RTSP_Connections;
with Videolib.Internal.Network.RTSP_Messages;
with Videolib.Tracks;

package body Videolib.Network.RTSP_Streams is

   package Descriptions renames Videolib.Internal.Network.Descriptions;
   package Payloads renames Videolib.Internal.Network.Payloads;
   package RTP renames Videolib.Internal.Network.RTP;
   package RTSP_Connections renames Videolib.Internal.Network.RTSP_Connections;
   package RTSP_Messages renames Videolib.Internal.Network.RTSP_Messages;

   package Addresses renames Videolib.Internal.Network.Addresses;
   use Ada.Strings.Unbounded;
   use Videolib;
   use type Ada.Real_Time.Time;
   use type Ada.Real_Time.Time_Span;
   use type Interfaces.Unsigned_32;
   use type RTSP_Connections.Event_Kind;
   use type Descriptions.Media_Kind;
   use type Videolib.Byte_Offset;
   use type Videolib.Feeds.Sync_Choice;

   package Digests renames Http_Client.Auth.Digest;
   package TS renames Videolib.Timestamps;
   package Packet_Lists is new Ada.Containers.Doubly_Linked_Lists (Videolib.Packets.Packet, Videolib.Packets."=");

   Second : constant := 1_000_000_000;
   CRLF   : constant String := ASCII.CR & ASCII.LF;

   Pictures : constant := 1;
   Sound    : constant := 2;
   subtype Lane_Index is Positive range Pictures .. Sound;

   --  A step of a clock beyond this is a new start of it.
   Longest_Step : constant Tick := 10 * Second;

   --  Sound that differs from the pictures by more is moved.
   Sync_Slack : constant Tick := Second / 50;

   --  Pictures that came are held while no sound has come, at most so long at the opening.
   Sound_Wait : constant := 3;

   function Seconds (Count : Natural) return Ada.Real_Time.Time_Span is
     (Ada.Real_Time.Milliseconds (Integer'Min (Count, 86_400) * 1_000));

   ------------------------------------------------------------------------------------------------------------
   --  What the receiving task and the reading one share.

   type Order is record
      Target : Tick := 0;
      Choice : Videolib.Feeds.Sync_Choice := Videolib.Feeds.At_Or_Before;
   end record;

   protected type Store is

      --  The receiving task's side.
      procedure Set_Opened (Info : Videolib.Metadata.Media_Info; Status : Status_Code);
      procedure Put (Packet : Videolib.Packets.Packet);
      procedure Finish (Status : Status_Code);
      procedure Clear;
      procedure Set_Counts (Received, Lost, Late, Left_Out : Natural_64; Over_UDP : Boolean);
      --  A seek that waits.
      procedure Take_Order (What : out Order; Found : out Boolean);
      --  Sound that ends before the point reached is there for its decoder only.
      procedure Set_Landed (Place : TS.Timestamp; Status : Status_Code);
      function Bytes return Byte_Count;
      function Span return Tick;
      function Is_Stopping return Boolean;

      --  The reading task's side.
      entry Await_Opened (Info : out Videolib.Metadata.Media_Info; Status : out Status_Code);
      procedure Take (Packet : out Videolib.Packets.Packet; Status : out Status_Code);
      procedure Ask (What : Order);
      entry Await_Landed (Place : out TS.Timestamp; Status : out Status_Code);
      procedure Stop;
      function State return Stream_State;
      function Description return Videolib.Metadata.Media_Info;
   private
      Info       : Videolib.Metadata.Media_Info;
      Opened     : Boolean := False;
      Outcome    : Status_Code := Ok;
      Packets    : Packet_Lists.List;
      Held       : Byte_Count := 0;
      Ended      : Boolean := False;
      Ending     : Status_Code := End_Of_Stream;
      Has_Order  : Boolean := False;
      Wanted     : Order;
      Seeking    : Boolean := False;
      Place      : TS.Timestamp;
      Stopping   : Boolean := False;
      Counts     : Stream_State;
   end Store;

   --  When a packet is due.
   function Due (Packet : Videolib.Packets.Packet) return Tick is
      Info : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
   begin
      return (if Info.PTS.Known then Info.PTS.Value elsif Info.DTS.Known then Info.DTS.Value else 0);
   end Due;

   protected body Store is

      procedure Set_Opened (Info : Videolib.Metadata.Media_Info; Status : Status_Code) is
      begin
         Store.Info := Info;
         Outcome := Status;
         Opened := True;
      end Set_Opened;

      procedure Put (Packet : Videolib.Packets.Packet) is
      begin
         if not Stopping then
            Packets.Append (Packet);
            Held := Held + Videolib.Packets.Size (Packet);
         end if;
      end Put;

      procedure Finish (Status : Status_Code) is
      begin
         Ended := True;
         Ending := Status;
      end Finish;

      procedure Clear is
      begin
         Packets.Clear;
         Held := 0;
         Ended := False;
      end Clear;

      procedure Set_Counts (Received, Lost, Late, Left_Out : Natural_64; Over_UDP : Boolean) is
      begin
         Counts.Received := Received;
         Counts.Lost := Lost;
         Counts.Late := Late;
         Counts.Left_Out := Left_Out;
         Counts.Over_UDP := Over_UDP;
      end Set_Counts;

      procedure Take_Order (What : out Order; Found : out Boolean) is
      begin
         What := Wanted;
         Found := Has_Order;
         Has_Order := False;
      end Take_Order;

      procedure Set_Landed (Place : TS.Timestamp; Status : Status_Code) is
         Where : Packet_Lists.Cursor := Packets.First;
      begin
         if Has_Order then
            --  Another seek was asked for meanwhile.
            return;
         end if;
         while Place.Known and then Packet_Lists.Has_Element (Where) loop
            declare
               Item : Videolib.Packets.Packet := Packet_Lists.Element (Where);
               Info : Videolib.Packets.Packet_Info := Videolib.Packets.Info (Item);
            begin
               if Info.Track = Sound and then Info.PTS.Known
                 and then Info.PTS.Value + (if Info.Duration.Known then Info.Duration.Value else 0) <= Place.Value
               then
                  Info.Lead_In := True;
                  Videolib.Packets.Set_Info (Item, Info);
                  Packets.Replace_Element (Where, Item);
               end if;
            end;
            Packet_Lists.Next (Where);
         end loop;
         Store.Place := Place;
         Outcome := Status;
         Seeking := False;
      end Set_Landed;

      function Bytes return Byte_Count is (Held);
      function Span return Tick is
        (if Packets.Is_Empty then 0 else Tick'Max (0, Due (Packets.Last_Element) - Due (Packets.First_Element)));
      function Is_Stopping return Boolean is (Stopping);

      entry Await_Opened (Info : out Videolib.Metadata.Media_Info; Status : out Status_Code) when Opened is
      begin
         Info := Store.Info;
         Status := Outcome;
      end Await_Opened;

      procedure Take (Packet : out Videolib.Packets.Packet; Status : out Status_Code) is
      begin
         Packet := Videolib.Packets.Null_Packet;
         if not Packets.Is_Empty then
            Packet := Packets.First_Element;
            Packets.Delete_First;
            Held := Held - Videolib.Packets.Size (Packet);
            Status := Ok;
         else
            Status := (if Ended then Ending else Need_Input);
         end if;
      end Take;

      procedure Ask (What : Order) is
      begin
         Wanted := What;
         Has_Order := True;
         Seeking := True;
         Packets.Clear;
         Held := 0;
      end Ask;

      entry Await_Landed (Place : out TS.Timestamp; Status : out Status_Code) when not Seeking is
      begin
         Place := Store.Place;
         Status := Outcome;
      end Await_Landed;

      procedure Stop is
      begin
         Stopping := True;
         Packets.Clear;
         Held := 0;
      end Stop;

      function State return Stream_State is
         Result : Stream_State := Counts;
      begin
         Result.Is_Live := not Info.Duration.Known;
         Result.Is_Waiting := Packets.Is_Empty and then not Ended;
         Result.Loaded := Span;
         Result.Loaded_Bytes := Held;
         return Result;
      end State;

      function Description return Videolib.Metadata.Media_Info is (Info);

   end Store;

   ------------------------------------------------------------------------------------------------------------
   --  A session with a server, used by the receiving task alone.

   --  A clock of RTP packets.
   --  @field Rate Ticks per second.
   --  @field Is_Set Whether Base is known.
   --  @field Last The last value, and Count the same with its carries.
   --  @field Base Nanoseconds of the stream at Count = From.
   type Media_Clock is record
      Rate   : Positive := 90_000;
      Is_Set : Boolean := False;
      Last   : Interfaces.Unsigned_32 := 0;
      Count  : Tick := 0;
      From   : Tick := 0;
      Base   : Tick := 0;
   end record;

   type Lane is record
      Used       : Boolean := False;
      Medium     : Descriptions.Medium;
      Control    : Unbounded_String;
      --  Where its packets come: a channel, and one more for control packets.
      Channel    : Natural := 0;
      Queue      : RTP.Queue;
      Unpacker   : Payloads.Unpacker;
      Clock      : Media_Clock;
      --  What the last answer to PLAY told about its start.
      Start      : RTSP_Messages.Start_Point;
      Report     : RTP.Clock_Report;
      Bye        : Boolean := False;
      --  When the last of its packets is due.
      Reached    : Tick := 0;
      Has_Come   : Boolean := False;
      --  Packets are dropped until decoding can start again.
      Skipping   : Boolean := False;
      Received   : Natural_64 := 0;
      Lost, Late : Natural_64 := 0;
   end record;
   type Lane_List is array (Lane_Index) of Lane;

   type Session_State is (Closed, Ready, Playing, Paused, Over);

   task type Receiver (E : not null access Engine) is
      pragma Storage_Size (4 * 1024 * 1024);
   end Receiver;
   type Receiver_Access is access Receiver;

   type Engine is limited record
      Shared     : Store;
      Address    : Unbounded_String;
      Origin     : Unbounded_String;
      Set        : Videolib.Network.Rules.Rule_Set;
      Options    : Stream_Options;
      Token      : Videolib.Limits.Cancellation_Token;
      Bounds     : Videolib.Limits.Limit_Set;

      Link       : RTSP_Connections.Connection;
      Packet     : RTSP_Connections.Packet_Bytes;
      State      : Session_State := Closed;
      Number     : Natural := 0;
      Session    : Unbounded_String;
      Alive      : Positive := 60;       --  seconds that the server keeps a silent session
      Told_At    : Ada.Real_Time.Time := Ada.Real_Time.Clock;
      Has_Get    : Boolean := False;     --  GET_PARAMETER is known to it
      Challenge  : Digests.Challenge;
      Digest     : Boolean := False;
      Basic      : Boolean := False;
      Uses       : Natural := 0;         --  of the challenge
      Is_Home    : Boolean := True;      --  the server is the one that the caller named, and may ask for the password
      Home       : Unbounded_String;     --  what names the whole presentation in requests
      Offer      : Descriptions.Description;
      Over_UDP   : Boolean := False;
      Lanes      : Lane_List;
      Heard_At   : Ada.Real_Time.Time := Ada.Real_Time.Clock;
      Reported   : Ada.Real_Time.Time := Ada.Real_Time.Clock;
      Own_Source : Interfaces.Unsigned_32 := 0;
      --  The time that the next packet of a clock without a base gets.
      Began_At   : Ada.Real_Time.Time := Ada.Real_Time.Clock;
      Began      : Boolean := False;
      Begin_Time : Tick := 0;
      --  A seek under way: pictures before Least are not wanted.
      Seeking    : Boolean := False;
      Wanted     : Order;
      Back       : Natural := 0;
      Give_Up_At : Ada.Real_Time.Time := Ada.Real_Time.Clock;
      Left_Out   : Natural_64 := 0;
      --  The search for a point of access goes on further ahead.
      Again      : Boolean := False;
      Can_Pause  : Boolean := True;
      Failure    : Status_Code := Ok;
      Worker     : Receiver_Access;
   end record;

   procedure Free is new Ada.Unchecked_Deallocation (Engine, Engine_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Receiver, Receiver_Access);

   function Is_Stopping (E : in out Engine) return Boolean is
     (E.Shared.Is_Stopping or else Videolib.Limits.Is_Cancelled (E.Token));

   function Image (Value : Natural) return String is (Ada.Strings.Fixed.Trim (Value'Image, Ada.Strings.Both));

   --  What an answer that isn't 200 means.
   function Meaning (Code : Natural) return Status_Code is
     (case Code is
         when 200 .. 299      => Ok,
         when 401 | 403 | 407 => Protected_Content,
         when 408             => Timed_Out,
         when 461 | 551       => Unsupported_Feature,
         when 454 | 500 | 502 .. 504 => Io_Error,
         when others          => Unreadable);

   ------------------------------------------------------------------------------------------------------------
   --  Clocks

   --  The way from A to B, at most half a round.
   function Step (A, B : Interfaces.Unsigned_32) return Tick is
      Way : constant Tick := Tick (B - A);
   begin
      return (if Way >= 2 ** 31 then Way - 2 ** 32 else Way);
   end Step;

   function In_Nanoseconds (Count : Tick; Rate : Positive) return Tick is
     (Count / Tick (Rate) * Second + Count rem Tick (Rate) * Second / Tick (Rate));

   function Time_At (Clock : Media_Clock; Stamp : Interfaces.Unsigned_32) return Tick is
     (Clock.Base + In_Nanoseconds (Clock.Count + Step (Clock.Last, Stamp) - Clock.From, Clock.Rate));

   --  Give a time to a packet that comes now.
   procedure Get_Time (E : in out Engine; L : in out Lane; Stamp : Interfaces.Unsigned_32; Time : out Tick) is
      Clock : Media_Clock renames L.Clock;
      Now   : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
      Way   : Tick;
   begin
      if not Clock.Is_Set then
         Clock.Is_Set := True;
         Clock.Count := 0;
         Clock.From := 0;
         if L.Start.Has_Stamp
           and then abs In_Nanoseconds (Step (L.Start.Stamp, Stamp), Clock.Rate) <= Longest_Step
         then
            Clock.Last := L.Start.Stamp;
            Clock.Base := E.Begin_Time;
         else
            --  The server doesn't tell: count from when the first one came.
            if not E.Began then
               E.Began := True;
               E.Began_At := Now;
            end if;
            Clock.Last := Stamp;
            Clock.Base := E.Begin_Time + Tick (Ada.Real_Time.To_Duration (Now - E.Began_At) * 1_000) * 1_000_000;
         end if;
      end if;
      Way := Step (Clock.Last, Stamp);
      if abs In_Nanoseconds (Way, Clock.Rate) > Longest_Step then
         --  The clock starts over: go on where it was.
         Clock.Base := Time_At (Clock, Clock.Last) + Second / 25;
         Clock.From := Clock.Count;
         L.Report.Known := False;
      else
         Clock.Count := Clock.Count + Way;
      end if;
      Clock.Last := Stamp;
      Time := Time_At (Clock, Stamp);
   end Get_Time;

   --  Bring the sound in line with the pictures, by what the server told of both clocks.
   procedure Align (E : in out Engine) is
      P : Lane renames E.Lanes (Pictures);
      S : Lane renames E.Lanes (Sound);
      Apart : Tick;
   begin
      if P.Report.Known and then S.Report.Known and then P.Clock.Is_Set and then S.Clock.Is_Set then
         Apart := S.Report.Wall - P.Report.Wall;
         if abs Apart < 60 * Second then
            Apart := Time_At (P.Clock, P.Report.Stamp) + Apart - Time_At (S.Clock, S.Report.Stamp);
            if abs Apart in Sync_Slack .. Longest_Step then
               S.Clock.Base := S.Clock.Base + Apart;
            end if;
         end if;
      end if;
   end Align;

   ------------------------------------------------------------------------------------------------------------
   --  Requests

   --  Keep what came until it is its turn.
   procedure Dispatch (E : in out Engine; Event : RTSP_Connections.Event) is
      Now  : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
      Head : RTP.Header;
      Told : RTP.Clock_Report;
      Bye  : Boolean;
   begin
      for L of E.Lanes loop
         if L.Used and then Event.Channel = L.Channel then
            Head := RTP.Read (E.Packet (1 .. Event.Last));
            if Head.Good and then Head.Payload = L.Medium.Number then
               L.Received := L.Received + 1;
               E.Heard_At := Now;
               RTP.Note_Arrival (L.Queue, Head.Stamp, Now, L.Clock.Rate);
               RTP.Put (L.Queue, E.Packet (1 .. Event.Last), Now);
            end if;
         elsif L.Used and then Event.Channel = L.Channel + 1 then
            RTP.Read_Control (L.Queue, E.Packet (1 .. Event.Last), Now, Told, Bye);
            L.Bye := L.Bye or else Bye;
            if Told.Known then
               L.Report := Told;
               Align (E);
            end if;
         end if;
      end loop;
   end Dispatch;

   --  The line that says who asks; empty when the server didn't want to know.
   procedure Get_Authorization (E : in out Engine; Method, Address : String; Line : out Unbounded_String) is
      use type Http_Client.Errors.Result_Status;
      Nonce, Value : Unbounded_String;
   begin
      Line := Null_Unbounded_String;
      if E.Digest then
         E.Uses := E.Uses + 1;
         if Digests.Generate_CNonce (Nonce) = Http_Client.Errors.Ok
           and then Digests.Generate_Response
             (E.Challenge, To_String (E.Options.User), To_String (E.Options.Password), Method, Address, E.Uses,
              To_String (Nonce), Value, Allow_Legacy_MD5 => True) = Http_Client.Errors.Ok
         then
            Line := "Authorization: " & Value & CRLF;
         end if;
      elsif E.Basic then
         Line := To_Unbounded_String
           ("Authorization: Basic "
            & Descriptions.To_Base_64 (To_String (E.Options.User) & ":" & To_String (E.Options.Password)) & CRLF);
      end if;
   end Get_Authorization;

   --  Learn how the server wants to be told; Good is False when it can't be, or was told already.
   procedure Read_Challenge (E : in out Engine; Reply : RTSP_Messages.Message; Good : out Boolean) is
      use type Http_Client.Errors.Result_Status;
      Had   : constant Boolean := E.Digest or else E.Basic;
      Asked : Digests.Challenge;
      Plain : Boolean := False;
   begin
      Good := False;
      if E.Options.User = Null_Unbounded_String or else not E.Is_Home then
         return;
      end if;
      for K in 1 .. 8 loop
         declare
            Text : constant String := RTSP_Messages.Value (Reply, "www-authenticate", K);
            Kind : constant String := Ada.Characters.Handling.To_Lower (Ada.Strings.Fixed.Head (Text, 6));
         begin
            exit when Text = "";
            if Kind = "digest" and then Digests.Parse_Challenge (Text, Asked) = Http_Client.Errors.Ok
              and then Asked.Valid
            then
               Good := not Had or else Asked.Stale;
               E.Challenge := Asked;
               E.Digest := True;
               E.Uses := 0;
               return;
            end if;
            Plain := Plain or else Kind = "basic ";
         end;
      end loop;
      if Plain and then E.Options.Allow_Plain_Password and then not Had then
         E.Basic := True;
         Good := True;
      end if;
   end Read_Challenge;

   procedure Send_Request
     (E : in out Engine; Method, Address, Extra : String; Status : out Status_Code)
   is
      Who : Unbounded_String;
   begin
      E.Number := E.Number + 1;
      Get_Authorization (E, Method, Address, Who);
      RTSP_Connections.Send
        (E.Link,
         Method & " " & Address & " RTSP/1.0" & CRLF
         & "CSeq: " & Image (E.Number) & CRLF
         & "User-Agent: videolib" & CRLF
         & (if E.Session = Null_Unbounded_String then "" else "Session: " & To_String (E.Session) & CRLF)
         & To_String (Who) & Extra & CRLF, Status);
      E.Told_At := Ada.Real_Time.Clock;
   end Send_Request;

   --  A server may ask something too.
   procedure Answer (E : in out Engine; Asked : RTSP_Messages.Message) is
      Known   : constant Boolean := To_String (Asked.Method) in "OPTIONS" | "GET_PARAMETER" | "SET_PARAMETER";
      Ignored : Status_Code;
   begin
      RTSP_Connections.Send
        (E.Link,
         "RTSP/1.0 " & (if Known then "200 OK" else "501 Not Implemented") & CRLF
         & "CSeq: " & RTSP_Messages.Value (Asked, "cseq") & CRLF & CRLF, Ignored);
   end Answer;

   --  Ask, and wait for the answer. Status is Ok when one came, whatever it says.
   procedure Request
     (E       : in out Engine;
      Method, Address, Extra : String;
      Reply   : out RTSP_Messages.Message;
      Content : out Unbounded_String;
      Status  : out Status_Code)
   is
      Limit : Ada.Real_Time.Time;
      Event : RTSP_Connections.Event;
      Good  : Boolean;
   begin
      Reply := (others => <>);
      Content := Null_Unbounded_String;
      for Attempt in 1 .. 3 loop
         Send_Request (E, Method, Address, Extra, Status);
         if Status /= Ok then
            return;
         end if;
         Limit := Ada.Real_Time.Clock + Seconds (E.Set.Stall_Limit);
         Status := Timed_Out;
         while Status = Timed_Out and then Ada.Real_Time.Clock < Limit loop
            RTSP_Connections.Receive (E.Link, 0.02, E.Packet, Event);
            case Event.Kind is
               when RTSP_Connections.Nothing =>
                  null;
               when RTSP_Connections.Media =>
                  Dispatch (E, Event);
               when RTSP_Connections.Closed =>
                  Status := Io_Error;
               when RTSP_Connections.Garbage =>
                  Status := Malformed;
               when RTSP_Connections.A_Message =>
                  if Event.Message.Code = 0 then
                     Answer (E, Event.Message);
                  elsif RTSP_Messages.Value (Event.Message, "cseq") = Image (E.Number)
                    and then Event.Message.Code >= 200
                  then
                     Reply := Event.Message;
                     Content := Event.Content;
                     Status := Ok;
                  end if;
            end case;
            if Is_Stopping (E) then
               Status := Cancelled;
            end if;
         end loop;
         exit when Status /= Ok or else Reply.Code /= 401;
         Read_Challenge (E, Reply, Good);
         exit when not Good;
      end loop;
   end Request;

   ------------------------------------------------------------------------------------------------------------
   --  Media

   --  Hand a packet of pictures or sound to the reader.
   procedure Deliver (E : in out Engine; Index : Lane_Index; Packet : in out Videolib.Packets.Packet) is
      L    : Lane renames E.Lanes (Index);
      Info : Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      Full : constant Boolean :=
        E.Shared.Bytes > E.Options.Ahead_Bytes + (if E.Offer.Has_Length then E.Options.Ahead_Bytes / 4 else 0)
        or else E.Shared.Span > E.Options.Ahead + (if E.Offer.Has_Length then 10 * Second else 0);
   begin
      if E.Again then
         return;
      end if;
      if Info.PTS.Known then
         L.Reached := Info.PTS.Value + (if Info.Duration.Known then Info.Duration.Value else 0);
         L.Has_Come := True;
      end if;
      if E.Seeking and then Index = Pictures then
         if not Info.Random_Access or else not Info.PTS.Known then
            return;
         elsif E.Wanted.Choice = Videolib.Feeds.At_Or_After and then Info.PTS.Value < E.Wanted.Target then
            return;
         elsif E.Wanted.Choice = Videolib.Feeds.At_Or_Before and then Info.PTS.Value > E.Wanted.Target
           and then E.Back < 4
         then
            E.Again := True;
            return;
         end if;
         Info.Discontinuity := False;
         Videolib.Packets.Set_Info (Packet, Info);
         E.Seeking := False;
         E.Shared.Put (Packet);
         E.Shared.Set_Landed (Info.PTS, Ok);
         return;
      end if;
      if Full or else (L.Skipping and then not Info.Random_Access) then
         L.Skipping := True;
         E.Left_Out := E.Left_Out + 1;
         return;
      elsif L.Skipping then
         L.Skipping := False;
         Info.Discontinuity := True;
         Videolib.Packets.Set_Info (Packet, Info);
      end if;
      E.Shared.Put (Packet);
   end Deliver;

   procedure Collect (E : in out Engine; Index : Lane_Index; Final : Boolean) is
      Packet : Videolib.Packets.Packet;
      Found  : Boolean;
      Status : Status_Code;
   begin
      loop
         Payloads.Take (E.Lanes (Index).Unpacker, Final, Packet, Found, Status);
         if Status /= Ok then
            E.Failure := Status;
         end if;
         exit when not Found;
         Deliver (E, Index, Packet);
      end loop;
   end Collect;

   --  Unpack what is next in order. Final gives up on what is missing.
   procedure Drain (E : in out Engine; Final : Boolean := False) is
      Patience : constant Ada.Real_Time.Time_Span :=
        (if Final or else not E.Over_UDP then Ada.Real_Time.Time_Span_Zero
         else Ada.Real_Time.Milliseconds (Integer'Min (E.Options.Reorder_Delay, 60_000)));
      Data   : RTP.Byte_Holders.Holder;
      Broken : Boolean;
      Found  : Boolean;
      Head   : RTP.Header;
      Time   : Tick;
      Status : Status_Code;
   begin
      for K in E.Lanes'Range loop
         while E.Lanes (K).Used and then E.Failure = Ok loop
            RTP.Take (E.Lanes (K).Queue, Ada.Real_Time.Clock, Patience, Data, Broken, Found);
            exit when not Found;
            declare
               Bytes : constant Byte_Array := Data.Element;
            begin
               Head := RTP.Read (Bytes);
               Get_Time (E, E.Lanes (K), Head.Stamp, Time);
               Payloads.Put
                 (E.Lanes (K).Unpacker, Bytes (Head.First .. Head.Last), Head.Marker, Time, Broken, Status);
            end;
            if Status /= Ok then
               E.Failure := Status;
            end if;
            Collect (E, K, False);
         end loop;
         if Final and then E.Lanes (K).Used then
            Collect (E, K, True);
         end if;
      end loop;
   end Drain;

   ------------------------------------------------------------------------------------------------------------
   --  Playing

   --  Forget what came, before the media start elsewhere.
   procedure Restart (L : in out Lane; Bounds : Videolib.Limits.Limit_Set; Index : Lane_Index) is
      Ignored : Status_Code;
   begin
      L.Lost := L.Lost + RTP.Lost (L.Queue);
      L.Late := L.Late + RTP.Late (L.Queue);
      RTP.Reset (L.Queue);
      Payloads.Start (L.Unpacker, L.Medium, Track_Id (Index), Bounds, Ignored);
      L.Clock.Is_Set := False;
      L.Start := (others => <>);
      L.Report := (others => <>);
      L.Bye := False;
      L.Has_Come := False;
      L.Skipping := False;
   end Restart;

   --  Have the media sent from a time on; without From the server goes on where it was, or a live stream begins.
   procedure Play (E : in out Engine; From : Tick; Has_From : Boolean; Status : out Status_Code) is
      Fresh   : constant Boolean := E.State /= Paused or else Has_From;
      Reply   : RTSP_Messages.Message;
      Content : Unbounded_String;
      First, Last : Tick;
      Has_First, Has_Last, Good : Boolean;
      Place   : Natural := 0;
      Total   : constant Positive := (if E.Lanes (Sound).Used then 2 else 1);
      Point   : RTSP_Messages.Start_Point;
   begin
      if Fresh then
         for K in E.Lanes'Range loop
            if E.Lanes (K).Used then
               Restart (E.Lanes (K), E.Bounds, K);
            end if;
         end loop;
      end if;
      Request (E, "PLAY", To_String (E.Home),
               (if Has_From then "Range: npt=" & RTSP_Messages.Seconds_Image (From) & "-" & CRLF else ""), Reply,
               Content, Status);
      if Status = Ok then
         Status := Meaning (Reply.Code);
      end if;
      if Status /= Ok then
         return;
      end if;
      Descriptions.Get_Range (RTSP_Messages.Value (Reply, "range"), First, Has_First, Last, Has_Last, Good);
      Has_First := Good and then Has_First and then E.Offer.Has_Length;
      if Fresh then
         E.Begin_Time := (if Has_First then First elsif Has_From then From else 0);
         E.Began := False;
      end if;
      for K in E.Lanes'Range loop
         if E.Lanes (K).Used then
            Place := Place + 1;
            Point := RTSP_Messages.Find_Start
              (RTSP_Messages.Value (Reply, "rtp-info"), To_String (E.Lanes (K).Medium.Control), Place, Total);
            if Fresh then
               E.Lanes (K).Start := Point;
               if Point.Has_Sequence then
                  RTP.Begin_At (E.Lanes (K).Queue, Point.Sequence);
               end if;
            elsif Has_First and then Point.Has_Stamp and then abs (First - E.Lanes (K).Reached) < 2 * Second then
               E.Lanes (K).Start := Point;
               E.Lanes (K).Clock.Is_Set := False;
               E.Lanes (K).Report := (others => <>);
               E.Begin_Time := First;
            end if;
         end if;
      end loop;
      E.State := Playing;
      E.Heard_At := Ada.Real_Time.Clock;
   end Play;

   procedure Pause (E : in out Engine) is
      Reply   : RTSP_Messages.Message;
      Content : Unbounded_String;
      Status  : Status_Code;
   begin
      Request (E, "PAUSE", To_String (E.Home), "", Reply, Content, Status);
      if Status = Ok and then Meaning (Reply.Code) = Ok then
         E.State := Paused;
      else
         E.Can_Pause := False;
      end if;
   end Pause;

   --  Everything has come, or nothing more will.
   procedure Finish (E : in out Engine; Status : Status_Code) is
   begin
      Drain (E, Final => True);
      if E.Again then
         return;
      elsif E.Seeking then
         if E.Wanted.Choice = Videolib.Feeds.At_Or_Before and then E.Back < 4 and then Status = End_Of_Stream then
            E.Again := True;
            return;
         end if;
         E.Seeking := False;
         E.Shared.Set_Landed (TS.Unknown, Status);
      end if;
      E.State := Over;
      E.Shared.Finish (Status);
   end Finish;

   --  Look for the point of access from the time asked for, and further ahead every time.
   procedure Search (E : in out Engine) is
      Ahead  : constant array (0 .. 4) of Tick := [0, 2 * Second, 10 * Second, 60 * Second, Tick'Last];
      Target : Tick := E.Wanted.Target;
      Status : Status_Code := Unreadable;
   begin
      E.Again := False;
      E.Failure := Ok;
      if E.State = Playing then
         Pause (E);
      end if;
      E.Shared.Clear;
      if E.Wanted.Choice = Videolib.Feeds.At_Or_Before then
         Target := Tick'Max (0, Tick'Min (Target, E.Offer.Length - 1_000_000));
      end if;
      loop
         Play (E, Tick'Max (0, Target - Tick'Min (Target, Ahead (E.Back))), True, Status);
         E.Back := E.Back + 1;
         --  A server may refuse a time that is too close to the end.
         exit when Status /= Unreadable or else E.Back > 4 or else E.Wanted.Choice = Videolib.Feeds.At_Or_After;
      end loop;
      if Status /= Ok then
         Status := (if Status = Unreadable then End_Of_Stream else Status);
         E.Seeking := False;
         E.Shared.Set_Landed (TS.Unknown, Status);
         if E.State = Over then
            --  Clear has taken back that it ended.
            E.Shared.Finish (Status);
         end if;
      end if;
   end Search;

   procedure Begin_Seek (E : in out Engine; What : Order) is
      Failed : constant Status_Code :=
        (if not E.Offer.Has_Length then Not_Seekable
         elsif not RTSP_Connections.Is_Open (E.Link) then Io_Error
         elsif What.Choice = Videolib.Feeds.At_Or_After and then What.Target >= E.Offer.Length then End_Of_Stream
         else Ok);
   begin
      if Failed /= Ok then
         E.Shared.Set_Landed (TS.Unknown, Failed);
         return;
      end if;
      E.Wanted := What;
      E.Back := 0;
      E.Seeking := True;
      E.Give_Up_At := Ada.Real_Time.Clock + Seconds (E.Options.Open_Limit);
      Search (E);
   end Begin_Seek;

   --  What has to be done from time to time.
   procedure Look_After (E : in out Engine) is
      Now     : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
      Silence : constant Ada.Real_Time.Time_Span := Now - E.Heard_At;
      Full    : Boolean;
      Status  : Status_Code;

      function Is_At_End return Boolean is
        (E.Offer.Has_Length and then E.Lanes (Pictures).Has_Come
         and then E.Lanes (Pictures).Reached >= E.Offer.Length - Second);
   begin
      if E.State /= Closed and then RTSP_Connections.Is_Open (E.Link)
        and then Now - E.Told_At > Seconds (Integer'Max (1, E.Alive / 2))
      then
         Send_Request (E, (if E.Has_Get then "GET_PARAMETER" else "OPTIONS"), To_String (E.Home), "", Status);
      end if;
      if E.State = Playing and then Now - E.Reported > Seconds (5) then
         E.Reported := Now;
         for K in E.Lanes'Range loop
            if E.Lanes (K).Used and then E.Lanes (K).Received > 0 then
               declare
                  Told : constant Byte_Array := RTP.Report (E.Lanes (K).Queue, E.Own_Source, Now);
               begin
                  if E.Over_UDP then
                     RTSP_Connections.Send_Control (E.Link, K, Told);
                  else
                     RTSP_Connections.Send (E.Link, E.Lanes (K).Channel + 1, Told);
                  end if;
               end;
            end if;
         end loop;
      end if;
      E.Shared.Set_Counts
        (E.Lanes (Pictures).Received + E.Lanes (Sound).Received,
         E.Lanes (Pictures).Lost + E.Lanes (Sound).Lost + RTP.Lost (E.Lanes (Pictures).Queue)
         + RTP.Lost (E.Lanes (Sound).Queue),
         E.Lanes (Pictures).Late + E.Lanes (Sound).Late + RTP.Late (E.Lanes (Pictures).Queue)
         + RTP.Late (E.Lanes (Sound).Queue), E.Left_Out, E.Over_UDP);
      if E.Seeking and then not E.Again and then Now >= E.Give_Up_At then
         E.Seeking := False;
         E.Shared.Set_Landed (TS.Unknown, Timed_Out);
      end if;
      if E.State = Playing then
         if E.Failure /= Ok then
            Finish (E, E.Failure);
         elsif E.Lanes (Pictures).Bye and then (E.Lanes (Sound).Bye or else not E.Lanes (Sound).Used
                                                or else Silence > Seconds (1))
           and then (Silence > Ada.Real_Time.Milliseconds (E.Options.Reorder_Delay) or else not E.Over_UDP)
         then
            Finish (E, End_Of_Stream);
         elsif Silence > Seconds (1) and then Is_At_End then
            Finish (E, End_Of_Stream);
         elsif Silence > Seconds (E.Set.Stall_Limit) then
            Finish (E, Timed_Out);
         elsif not RTSP_Connections.Is_Open (E.Link) and then not E.Over_UDP then
            Finish (E, (if Is_At_End then End_Of_Stream else Io_Error));
         end if;
      end if;
      if E.Offer.Has_Length and then not E.Seeking and then E.Can_Pause then
         Full := E.Shared.Span > E.Options.Ahead or else E.Shared.Bytes > E.Options.Ahead_Bytes;
         if E.State = Playing and then Full then
            Pause (E);
         elsif E.State = Paused and then E.Shared.Span < E.Options.Ahead / 2
           and then E.Shared.Bytes < E.Options.Ahead_Bytes / 2
         then
            Play (E, 0, False, Status);
            if Status /= Ok then
               Finish (E, (if Status = Unreadable then Io_Error else Status));
            end if;
         end if;
      end if;
   end Look_After;

   --  Take in whatever comes within a moment.
   procedure Receive (E : in out Engine; Patience : Duration) is
      Event : RTSP_Connections.Event;
   begin
      RTSP_Connections.Receive (E.Link, Patience, E.Packet, Event);
      case Event.Kind is
         when RTSP_Connections.Nothing =>
            null;
         when RTSP_Connections.Media =>
            Dispatch (E, Event);
         when RTSP_Connections.A_Message =>
            if Event.Message.Code = 0 then
               Answer (E, Event.Message);
            end if;
         when RTSP_Connections.Closed =>
            delay Patience;
         when RTSP_Connections.Garbage =>
            E.Failure := Malformed;
            delay Patience;
      end case;
   end Receive;

   ------------------------------------------------------------------------------------------------------------
   --  Opening

   --  What a control attribute means (RFC 2326, C.1.1). Servers expect it behind the address, not in place of its end.
   function Resolved (Base, Control : String) return String is
     (if Control = "" or else Control = "*" then Base
      elsif Addresses.Scheme (Control) /= "" then Control
      elsif Base (Base'Last) = '/' or else Control (Control'First) = '/' then Base & Control
      else Base & "/" & Control);

   --  Connect and learn what is offered, following redirections.
   procedure Get_Offer (E : in out Engine; Status : out Status_Code) is
      Address : Unbounded_String := E.Address;
      From    : Unbounded_String;
      Reply   : RTSP_Messages.Message;
      Content : Unbounded_String;
      Port    : Natural;
      Base    : Unbounded_String;
   begin
      for Hop in 0 .. E.Set.Max_Redirects loop
         Port := Addresses.Port (To_String (Address), 554);
         if Addresses.Scheme (To_String (Address)) /= "rtsp" or else Port = 0
           or else not Rules.Allowed (E.Set, To_String (Address), To_String (E.Address), To_String (From))
           or else (for some C of To_String (Address) => C not in '!' .. '~')
         then
            Status := Invalid_Argument;
            return;
         end if;
         --  What one server was told is not for the next.
         E.Digest := False;
         E.Basic := False;
         E.Uses := 0;
         E.Is_Home := Port = Addresses.Port (To_String (E.Address), 554)
           and then Ada.Characters.Handling.To_Lower (Addresses.Host (To_String (Address)))
                    = Ada.Characters.Handling.To_Lower (Addresses.Host (To_String (E.Address)));
         RTSP_Connections.Open
           (E.Link, Addresses.Host (To_String (Address)), Port, Duration (Integer'Min (E.Set.Connect_Limit, 3_600)),
            Status);
         if Status /= Ok then
            return;
         end if;
         Request (E, "OPTIONS", To_String (Address), "", Reply, Content, Status);
         if Status /= Ok then
            return;
         end if;
         E.Has_Get := Ada.Strings.Fixed.Index (RTSP_Messages.Value (Reply, "public"), "GET_PARAMETER") > 0;
         Request (E, "DESCRIBE", To_String (Address), "Accept: application/sdp" & CRLF, Reply, Content, Status);
         if Status /= Ok then
            return;
         end if;
         if Reply.Code in 300 .. 399 then
            From := Address;
            Address := To_Unbounded_String
              (Addresses.Resolve (To_String (Address), RTSP_Messages.Value (Reply, "location")));
            RTSP_Connections.Close (E.Link);
         else
            Status := Meaning (Reply.Code);
            if Status = Ok then
               Base := To_Unbounded_String (RTSP_Messages.Value (Reply, "content-base"));
               if Addresses.Scheme (To_String (Base)) /= "rtsp" then
                  Base := Address;
               end if;
               Descriptions.Read (To_String (Content), E.Offer, Status);
               E.Home := To_Unbounded_String (Resolved (To_String (Base), To_String (E.Offer.Control)));
               for M of E.Offer.Media loop
                  M.Control := To_Unbounded_String (Resolved (To_String (Base), To_String (M.Control)));
               end loop;
            end if;
            return;
         end if;
      end loop;
      Status := Over_Limit;
   end Get_Offer;

   --  Agree on how the packets of a lane come.
   procedure Set_Up (E : in out Engine; Index : Lane_Index; Status : out Status_Code) is
      L       : Lane renames E.Lanes (Index);
      Reply   : RTSP_Messages.Message;
      Content : Unbounded_String;
      Field   : Unbounded_String;
      Found   : Boolean;
      Port, Next : Natural;
      Good    : Boolean;
   begin
      loop
         Next := 2 * Index - 2;
         if E.Over_UDP then
            RTSP_Connections.Open_Pair (E.Link, Index, Port);
            if Port = 0 then
               Status := Io_Error;
               return;
            end if;
         end if;
         Request
           (E, "SETUP", To_String (L.Medium.Control),
            (if E.Over_UDP
             then "Transport: RTP/AVP;unicast;client_port=" & Image (Port) & "-" & Image (Port + 1) & CRLF
             else "Transport: RTP/AVP/TCP;unicast;interleaved=" & Image (Next) & "-" & Image (Next + 1) & CRLF),
            Reply, Content, Status);
         if Status /= Ok then
            return;
         end if;
         exit when Reply.Code /= 461 or else E.Over_UDP or else Index /= Pictures
           or else E.Options.Transport /= TCP_Then_UDP;
         E.Over_UDP := True;
      end loop;
      Status := Meaning (Reply.Code);
      if Status /= Ok then
         return;
      end if;
      declare
         Session : constant String := RTSP_Messages.Value (Reply, "session");
         Way     : constant String := RTSP_Messages.Value (Reply, "transport");
         Semi    : constant Natural := Ada.Strings.Fixed.Index (Session, ";");
      begin
         if E.Session = Null_Unbounded_String then
            E.Session := To_Unbounded_String
              (if Semi = 0 then Session
               else Ada.Strings.Fixed.Trim (Session (Session'First .. Semi - 1), Ada.Strings.Both));
            RTSP_Messages.Get_Field (Session, "timeout", Field, Found);
            RTSP_Messages.Get_Pair (To_String (Field), Port, Next, Good);
            if Found and then Good and then Port > 0 then
               E.Alive := Port;
            end if;
         end if;
         L.Channel := 2 * Index - 2;
         if E.Over_UDP then
            RTSP_Messages.Get_Field (Way, "server_port", Field, Found);
            RTSP_Messages.Get_Pair (To_String (Field), Port, Next, Good);
            RTSP_Messages.Get_Field (Way, "multicast", Field, Found);
            if Found then
               Status := Unsupported_Feature;
               return;
            end if;
            RTSP_Connections.Set_Peer
              (E.Link, Index, (if Good then Port else 0), (if Good then Next else 0));
         else
            RTSP_Messages.Get_Field (Way, "interleaved", Field, Found);
            if Found then
               RTSP_Messages.Get_Pair (To_String (Field), Port, Next, Good);
               if not Good or else Port > 254 then
                  Status := Malformed;
                  return;
               end if;
               L.Channel := Port;
            end if;
         end if;
      end;
   end Set_Up;

   procedure Open_Session (E : in out Engine; Info : out Videolib.Metadata.Media_Info; Status : out Status_Code) is
      Limit   : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Seconds (E.Options.Open_Limit);
      Seen_At : Ada.Real_Time.Time;
      Reason  : Status_Code := Unsupported_Feature;
      Seen    : Boolean := False;
      Track   : Videolib.Tracks.Track_Info;
   begin
      Info := (others => <>);
      E.Bounds := Videolib.Limits.Default_Limits;
      E.Bounds.Max_Packet_Bytes := Byte_Count'Min (E.Bounds.Max_Packet_Bytes, E.Set.Max_Segment);
      E.Over_UDP := E.Options.Transport = UDP_Only;
      declare
         Whole : Ada.Real_Time.Seconds_Count;
         Rest  : Ada.Real_Time.Time_Span;
      begin
         --  Any number will do that hardly another uses.
         Ada.Real_Time.Split (Ada.Real_Time.Clock, Whole, Rest);
         E.Own_Source := (Interfaces.Unsigned_32'Mod (Whole) * 1_000_003
                          + Interfaces.Unsigned_32'Mod (Rest / Ada.Real_Time.Nanoseconds (1_000))) * 2_654_435_761;
      end;
      Get_Offer (E, Status);
      if Status /= Ok then
         return;
      end if;
      for M of E.Offer.Media loop
         declare
            Index : constant Lane_Index := (if M.Kind = Descriptions.Pictures then Pictures else Sound);
         begin
            if M.Kind /= Descriptions.Other and then not E.Lanes (Index).Used
              and then (Index = Pictures or else E.Options.With_Sound)
            then
               Payloads.Start (E.Lanes (Index).Unpacker, M, Track_Id (Index), E.Bounds, Status);
               E.Lanes (Index).Used := Status = Ok;
               if Status = Ok then
                  E.Lanes (Index).Medium := M;
                  E.Lanes (Index).Clock.Rate := M.Rate;
               elsif Index = Pictures then
                  Reason := Status;
               end if;
            end if;
         end;
      end loop;
      if not E.Lanes (Pictures).Used then
         Status := Reason;
         return;
      end if;
      for K in E.Lanes'Range loop
         if E.Lanes (K).Used then
            Set_Up (E, K, Status);
            if Status /= Ok and then K = Sound and then Status not in Cancelled | Timed_Out | Io_Error then
               E.Lanes (K).Used := False;
            elsif Status /= Ok then
               return;
            end if;
         end if;
      end loop;
      E.State := Ready;
      Play (E, 0, E.Offer.Has_Length, Status);
      if Status /= Ok then
         return;
      end if;
      loop
         Receive (E, 0.02);
         Drain (E);
         Look_After (E);
         if not Seen and then E.Lanes (Pictures).Has_Come and then Payloads.Is_Known (E.Lanes (Pictures).Unpacker) then
            Seen := True;
            Seen_At := Ada.Real_Time.Clock;
         end if;
         exit when Seen
           and then (not E.Lanes (Sound).Used
                     or else (E.Lanes (Sound).Has_Come and then Payloads.Is_Known (E.Lanes (Sound).Unpacker))
                     or else E.State = Over or else Ada.Real_Time.Clock > Seen_At + Seconds (Sound_Wait));
         if Is_Stopping (E) then
            Status := Cancelled;
            return;
         elsif E.State = Over then
            Status := (if E.Failure /= Ok then E.Failure
                       elsif RTSP_Connections.Is_Open (E.Link) then Timed_Out else Io_Error);
            return;
         elsif Ada.Real_Time.Clock > Limit then
            Status := Timed_Out;
            return;
         end if;
      end loop;
      for K in E.Lanes'Range loop
         if E.Lanes (K).Used then
            Track := Payloads.Description (E.Lanes (K).Unpacker);
            if Track.Support = Ok then
               if E.Offer.Has_Length then
                  Track.Duration := TS.At_Tick (E.Offer.Length);
               end if;
               Info.Tracks.Append (Track);
            else
               --  Sound that never came.
               E.Lanes (K).Used := False;
            end if;
         end if;
      end loop;
      --  Its packets are cut as those of a transport stream.
      Info.Container := MPEG_TS;
      Info.Brand := To_Unbounded_String ("RTSP");
      Info.Title := E.Offer.Title;
      Info.Seekable := E.Offer.Has_Length;
      if E.Offer.Has_Length then
         Info.Duration := TS.At_Tick (E.Offer.Length);
      end if;
      Status := Ok;
   end Open_Session;

   task body Receiver is
      Info    : Videolib.Metadata.Media_Info;
      Status  : Status_Code;
      What    : Order;
      Found   : Boolean;
      Opened  : Boolean := False;
      Ignored : Status_Code;
   begin
      Open_Session (E.all, Info, Status);
      E.Shared.Set_Opened (Info, Status);
      Opened := True;
      if Status = Ok then
         while not Is_Stopping (E.all) loop
            Receive (E.all, 0.02);
            Drain (E.all);
            E.Shared.Take_Order (What, Found);
            if Found then
               Begin_Seek (E.all, What);
            elsif E.Again then
               Search (E.all);
            end if;
            Look_After (E.all);
         end loop;
      end if;
      if E.Session /= Null_Unbounded_String and then RTSP_Connections.Is_Open (E.Link) then
         Send_Request (E.all, "TEARDOWN", To_String (E.Home), "", Ignored);
      end if;
      RTSP_Connections.Close (E.Link);
      for L of E.Lanes loop
         Payloads.Clear (L.Unpacker);
      end loop;
   exception
      when others =>
         --  Nothing foreseen: the stream ends rather than hangs.
         RTSP_Connections.Close (E.Link);
         if not Opened then
            E.Shared.Set_Opened (Info, Invalid_State);
         end if;
         E.Shared.Finish (Invalid_State);
         E.Shared.Set_Landed (TS.Unknown, Invalid_State);
   end Receiver;

   ------------------------------------------------------------------------------------------------------------

   function Has_Ended (Item : Engine_Access) return Boolean is (Item.Worker'Terminated);

   procedure Free_All (Item : in out Engine_Access) is
   begin
      Free (Item.Worker);
      Free (Item);
   end Free_All;

   package Attic is new Videolib.Internal.Network.Attics (Engine, Engine_Access, Has_Ended, Free_All);

   procedure Shut (Item : in out Engine_Access) is
      Rounds : Natural := 0;
   begin
      Attic.Clear;
      if Item = null then
         return;
      end if;
      Item.Shared.Stop;
      while not Has_Ended (Item) loop
         delay 0.001;
         Rounds := Rounds + 1;
         if Rounds = 200 then
            Attic.Put (Item);
            Item := null;
            return;
         end if;
      end loop;
      Free_All (Item);
   end Shut;

   overriding procedure Finalize (Item : in out Holder) is
   begin
      Shut (Item.Engine);
   end Finalize;

   procedure Close (Item : in out Stream) is
   begin
      Shut (Item.Held.Engine);
   end Close;

   function Default_Options return Stream_Options is ((others => <>));

   procedure Open
     (Item    : in out Stream;
      Address : String;
      Set     : Videolib.Network.Rules.Rule_Set;
      Status  : out Status_Code;
      Options : Stream_Options := Default_Options;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
   is
      Info  : Videolib.Metadata.Media_Info;
      Limit : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Seconds (Options.Open_Limit);
   begin
      Close (Item);
      Item.Held.Engine := new Engine;
      declare
         E : Engine renames Item.Held.Engine.all;
      begin
         E.Address := To_Unbounded_String (Address);
         E.Set := Set;
         E.Options := Options;
         E.Token := Token;
         E.Worker := new Receiver (Item.Held.Engine);
         loop
            select
               E.Shared.Await_Opened (Info, Status);
               exit;
            or
               delay 0.02;
            end select;
            if Videolib.Limits.Is_Cancelled (Token) then
               Status := Cancelled;
               exit;
            elsif Ada.Real_Time.Clock > Limit then
               Status := Timed_Out;
               exit;
            end if;
         end loop;
      end;
      if Status /= Ok then
         Close (Item);
      end if;
   end Open;

   function State (Item : Stream) return Stream_State is
     (if Item.Held.Engine = null then (others => <>) else Item.Held.Engine.Shared.State);

   overriding procedure Describe
     (Feed : in out Stream; Info : out Videolib.Metadata.Media_Info; Status : out Status_Code) is
   begin
      Info := (others => <>);
      Status := Invalid_State;
      if Feed.Held.Engine /= null then
         Info := Feed.Held.Engine.Shared.Description;
         Status := Ok;
      end if;
   end Describe;

   overriding procedure Next_Packet
     (Feed : in out Stream; Packet : out Videolib.Packets.Packet; Status : out Status_Code) is
   begin
      Packet := Videolib.Packets.Null_Packet;
      if Feed.Held.Engine = null then
         Status := Invalid_State;
      elsif Videolib.Limits.Is_Cancelled (Feed.Held.Engine.Token) then
         Status := Cancelled;
      else
         Feed.Held.Engine.Shared.Take (Packet, Status);
      end if;
   end Next_Packet;

   overriding procedure Seek
     (Feed   : in out Stream;
      Track  : Track_Id;
      Target : Tick;
      Choice : Videolib.Feeds.Sync_Choice;
      Landed : out TS.Timestamp;
      Status : out Status_Code)
   is
      pragma Unreferenced (Track);
      Limit : Ada.Real_Time.Time;
   begin
      Landed := TS.Unknown;
      if Feed.Held.Engine = null then
         Status := Invalid_State;
         return;
      end if;
      declare
         E : Engine renames Feed.Held.Engine.all;
      begin
         --  The task answers within Open_Limit; a server that keeps silent may take a request longer.
         Limit := Ada.Real_Time.Clock + Seconds (E.Options.Open_Limit) + Seconds (E.Set.Stall_Limit);
         E.Shared.Ask ((Target => Tick'Max (0, Target), Choice => Choice));
         loop
            select
               E.Shared.Await_Landed (Landed, Status);
               exit;
            or
               delay 0.02;
            end select;
            if Videolib.Limits.Is_Cancelled (E.Token) then
               Status := Cancelled;
               exit;
            elsif Ada.Real_Time.Clock > Limit then
               Status := Timed_Out;
               exit;
            end if;
         end loop;
      end;
   end Seek;

end Videolib.Network.RTSP_Streams;
