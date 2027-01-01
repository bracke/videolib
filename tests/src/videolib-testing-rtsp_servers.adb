with Ada.Characters.Handling;
with Ada.Real_Time;
with Ada.Streams;
with Ada.Strings.Fixed;
with Ada.Unchecked_Deallocation;
with GNAT.MD5;
with Interfaces;
with Videolib.Testing.Network_Media;
with Videolib.Testing.Network_Servers;

package body Videolib.Testing.RTSP_Servers is

   use GNAT.Sockets;
   use type Ada.Real_Time.Time;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_32;

   CRLF   : constant String := ASCII.CR & ASCII.LF;
   Second : constant := 1_000_000_000;
   User   : constant String := "eva";
   Secret : constant String := "secret word";

   protected body Diary is
      procedure Set (What : Behaviour) is
      begin
         How := What;
      end Set;
      function Get return Behaviour is (How);
      procedure Note (Method : String) is
      begin
         Methods.Append (Method);
      end Note;
      procedure Note_Report is
      begin
         Told := Told + 1;
      end Note_Report;
      procedure Wait_At (Time : Tick) is
      begin
         Barrier := Time;
      end Wait_At;
      function Waits_At return Tick is (Barrier);
      function Count (Method : String) return Natural is
         Result : Natural := 0;
      begin
         for M of Methods loop
            Result := Result + Boolean'Pos (M = Method);
         end loop;
         return Result;
      end Count;
      function Reports return Natural is (Told);
      procedure Close is
      begin
         Ended := True;
      end Close;
      function Closing return Boolean is (Ended);
   end Diary;

   function Image (N : Natural) return String is (Ada.Strings.Fixed.Trim (N'Image, Ada.Strings.Both));

   package Packet_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, Byte_Array, Ada.Streams."=");

   --  A medium being sent.
   type Medium is record
      Used    : Boolean := False;
      Packets : Packet_Vectors.Vector;
      Section : Unbounded_String;
      Rate    : Positive := 90_000;
      Base    : Interfaces.Unsigned_32 := 0;    --  the time stamp of the first packet in the sample
      Shift   : Interfaces.Unsigned_32 := 0;    --  added to every time stamp
      Number  : Natural := 0;                   --  the number of the next packet sent
      Place   : Positive := 1;                  --  the next packet of the sample
      Round   : Natural := 0;
      Due     : Tick := 0;                      --  when it is due
      Sent    : Natural := 0;
      Bytes   : Natural := 0;
      Told    : Tick := -10 * Second;
      Ended   : Boolean := False;
      Is_Set  : Boolean := False;
      Channel : Natural := 0;
      Socket  : Socket_Type := No_Socket;
      Control : Socket_Type := No_Socket;
      Peer    : Port_Type := 0;
   end record;
   type Medium_List is array (1 .. 2) of Medium;

   function Stamp_Of (Data : Byte_Array) return Interfaces.Unsigned_32 is
      R : Interfaces.Unsigned_32 := 0;
   begin
      for K in Data'First + 4 .. Data'First + 7 loop
         R := R * 256 + Interfaces.Unsigned_32 (Data (K));
      end loop;
      return R;
   end Stamp_Of;

   procedure Put_32 (Data : in out Byte_Array; At_Byte : Byte_Offset; Value : Interfaces.Unsigned_32) is
   begin
      for K in Byte_Offset range 0 .. 3 loop
         Data (At_Byte + K) := Ada.Streams.Stream_Element (Value / 2 ** Natural (8 * (3 - K)) mod 256);
      end loop;
   end Put_32;

   --  The time of a packet of the sample, in nanoseconds.
   function Time_Of (M : Medium; K : Positive) return Tick is
     (Tick (Stamp_Of (M.Packets (K)) - M.Base) * Second / Tick (M.Rate));

   procedure Load (M : out Medium; Name : String; Number : Positive) is
      Path  : constant String := Network_Media.Folder & "rtp/" & Name;
      Data  : constant Network_Servers.Bytes_Access := Network_Media.File_Bytes (Path & ".rtp");
      Text  : constant Network_Servers.Bytes_Access := Network_Media.File_Bytes (Path & ".sdp");
      Words : String (1 .. Text'Length);
      Place : Byte_Offset := 1;
      Size  : Byte_Offset;
      From  : Natural;
      Slash : Natural;
      Last  : Natural;
   begin
      M := (others => <>);
      while Place < Data'Last loop
         Size := Byte_Offset (Data (Place)) * 256 + Byte_Offset (Data (Place + 1));
         M.Packets.Append (Data (Place + 2 .. Place + 1 + Size));
         Place := Place + 2 + Size;
      end loop;
      for K in Words'Range loop
         Words (K) := Character'Val (Text (Byte_Offset (K)));
      end loop;
      From := Ada.Strings.Fixed.Index (Words, "m=");
      --  The port is the client's affair.
      M.Section := To_Unbounded_String
        (Words (From .. From + 7) & "0" & Words (Ada.Strings.Fixed.Index (Words, " RTP/AVP") .. Words'Last)
         & "a=control:track" & Image (Number) & CRLF);
      From := Ada.Strings.Fixed.Index (Words, "a=rtpmap:");
      if From > 0 then
         Slash := Ada.Strings.Fixed.Index (Words, "/", From);
         Last := Slash + 1;
         while Last < Words'Last and then Words (Last + 1) in '0' .. '9' loop
            Last := Last + 1;
         end loop;
         M.Rate := Positive'Value (Words (Slash + 1 .. Last));
      elsif Name in "mulaw" | "alaw" then
         M.Rate := 8_000;
      end if;
      M.Base := Stamp_Of (M.Packets (1));
      M.Shift := 16#FFFF_F000# - M.Base;     --  so that the clock soon starts over
      M.Number := 65_500;
      M.Used := True;
   end Load;

   --  How long a round of the sample lasts.
   Round_Length : constant array (Boolean) of Tick := [True => 8 * Second, False => 4 * Second];

   task body Host is
      Listener : Socket_Type;
      Link     : Socket_Type := No_Socket;
      Peer     : Sock_Addr_Type;
      Book     : Diary_Access;
      How      : Behaviour;
      Media    : Medium_List;
      Whole    : Tick := 8 * Second;
      Asked    : Unbounded_String;       --  what came and isn't a whole request yet
      Playing  : Boolean := False;
      Started  : Ada.Real_Time.Time := Ada.Real_Time.Clock;
      Offset   : Tick := 0;              --  the time in the media at Started
      Total    : Natural := 0;           --  packets sent
      Held     : Packet_Vectors.Vector;  --  one that is sent after the next
      Broken   : Boolean := False;

      function Now return Tick is
        (if Playing
         then Offset + Tick (Ada.Real_Time.To_Duration (Ada.Real_Time.Clock - Started) * 1_000_000)
                       * 1_000 * Tick (How.Speed)
         else Offset);

      procedure Send_All (Data : Byte_Array) is
         First : Byte_Offset := Data'First;
         Last  : Byte_Offset;
      begin
         while First <= Data'Last loop
            Send_Socket (Link, Data (First .. Data'Last), Last);
            exit when Last < First;
            First := Last + 1;
         end loop;
      end Send_All;

      procedure Say (Text : String) is
         Data : Byte_Array (1 .. Text'Length);
      begin
         for K in Data'Range loop
            Data (K) := Character'Pos (Text (Text'First + Natural (K) - 1));
         end loop;
         Send_All (Data);
      end Say;

      --  Send a packet of a medium, or one of its control packets.
      procedure Send (M : Medium; Data : Byte_Array; Control : Boolean := False) is
         Last : Byte_Offset;
         To   : aliased Sock_Addr_Type :=
           (Family_Inet, Inet_Addr ("127.0.0.1"), M.Peer + Boolean'Pos (Control));
      begin
         if M.Socket = No_Socket then
            Send_All
              ([16#24#, Ada.Streams.Stream_Element (M.Channel + Boolean'Pos (Control)),
                Ada.Streams.Stream_Element (Data'Length / 256), Ada.Streams.Stream_Element (Data'Length mod 256)]
               & Data);
         else
            Send_Socket ((if Control then M.Control else M.Socket), Data, Last, To'Unchecked_Access);
         end if;
      end Send;

      procedure Tell_Clock (M : in out Medium; Index : Positive; At_Time : Tick) is
         Told   : Byte_Array (1 .. 28) := [16#80#, 200, 0, 6, others => 0];
         Wall   : constant Tick := At_Time + (if Index = 2 then How.Sound_Later else 0) + 1_000 * Second;
      begin
         Put_32 (Told, 5, 16#1234_0000# + Interfaces.Unsigned_32 (Index));
         Put_32 (Told, 9, Interfaces.Unsigned_32 (Wall / Second));
         Put_32 (Told, 13, Interfaces.Unsigned_32 (Wall mod Second * 2 ** 32 / Second));
         Put_32 (Told, 17, M.Base + M.Shift + Interfaces.Unsigned_32'Mod (At_Time * Tick (M.Rate) / Second));
         Put_32 (Told, 21, Interfaces.Unsigned_32 (M.Sent));
         Put_32 (Told, 25, Interfaces.Unsigned_32 (M.Bytes));
         Send (M, Told, Control => True);
         M.Told := At_Time;
      end Tell_Clock;

      procedure Say_Bye (M : Medium; Index : Positive) is
         Told : Byte_Array (1 .. 16) := [16#80#, 201, 0, 1, 0, 0, 0, 0, 16#81#, 203, 0, 1, others => 0];
      begin
         Put_32 (Told, 5, 16#1234_0000# + Interfaces.Unsigned_32 (Index));
         Put_32 (Told, 13, 16#1234_0000# + Interfaces.Unsigned_32 (Index));
         Send (M, Told, Control => True);
      end Say_Bye;

      --  Send the next packet of a medium.
      procedure Send_Next (M : in out Medium; Index : Positive) is
         Data : Byte_Array := M.Packets (M.Place);
         Time : constant Tick := Tick (M.Round) * Whole + Time_Of (M, M.Place);

         function Every (Count : Natural) return Boolean is (Count > 0 and then Total mod Count = 0);
      begin
         if How.With_Reports and then Time - M.Told >= Second then
            Tell_Clock (M, Index, Time);
         end if;
         Total := Total + 1;
         M.Sent := M.Sent + 1;
         M.Bytes := (M.Bytes + Data'Length) mod 2 ** 30;
         Data (Data'First + 2) := Ada.Streams.Stream_Element (M.Number / 256);
         Data (Data'First + 3) := Ada.Streams.Stream_Element (M.Number mod 256);
         M.Number := (M.Number + 1) mod 65_536;
         Put_32 (Data, Data'First + 4,
                 M.Base + M.Shift + Interfaces.Unsigned_32'Mod
                   (Tick (Stamp_Of (Data) - M.Base) + Tick (M.Round) * Whole / Second * Tick (M.Rate)));
         Put_32 (Data, Data'First + 8, 16#1234_0000# + Interfaces.Unsigned_32 (Index));
         if Every (How.Spoil_Every) then
            declare
               Where : constant Byte_Offset := Data'First + 12 + Byte_Offset (Total * 7) mod (Data'Length - 12);
            begin
               Data (Where) := Data (Where) xor Ada.Streams.Stream_Element (1 + Total mod 255);
            end;
         end if;
         if Every (How.Lose_Every) then
            null;
         elsif Every (How.Swap_Every) and then Held.Is_Empty then
            Held.Append ([Ada.Streams.Stream_Element (Index)] & Data);
         else
            Send (M, Data);
            if Every (How.Repeat_Every) then
               Send (M, Data);
            end if;
            if not Held.Is_Empty then
               declare
                  Late : constant Byte_Array := Held.First_Element;
               begin
                  Send (Media (Positive (Late (Late'First))), Late (Late'First + 1 .. Late'Last));
               end;
               Held.Clear;
            end if;
         end if;
         if M.Place < M.Packets.Last_Index then
            M.Place := M.Place + 1;
         elsif How.Live and then M.Round + 1 < How.Rounds then
            M.Place := 1;
            M.Round := M.Round + 1;
         else
            M.Ended := True;
            if How.With_Bye then
               Say_Bye (M, Index);
            end if;
         end if;
         --  Pictures are sent in the order of decoding: a time never goes back.
         M.Due := Tick'Max (M.Due, Tick (M.Round) * Whole + Time_Of (M, M.Place));
      end Send_Next;

      procedure Go_To (Target : Tick) is
      begin
         for M of Media loop
            if M.Used then
               M.Place := 1;
               M.Round := 0;
               M.Ended := False;
               M.Told := -10 * Second;
               while M.Place < M.Packets.Last_Index and then Time_Of (M, M.Place) < Target loop
                  M.Place := M.Place + 1;
               end loop;
               M.Ended := Time_Of (M, M.Place) < Target;
               M.Due := Time_Of (M, M.Place);
            end if;
         end loop;
         Held.Clear;
         Offset := Target;
      end Go_To;

      --  The value of a header of a request.
      function Header (Request, Name : String) return String is
         Low   : constant String := Ada.Characters.Handling.To_Lower (Request);
         First : Natural := Ada.Strings.Fixed.Index (Low, ASCII.LF & Name & ":");
         Last  : Natural;
      begin
         if First = 0 then
            return "";
         end if;
         First := First + Name'Length + 2;
         Last := Ada.Strings.Fixed.Index (Request, [ASCII.CR], First);
         return Ada.Strings.Fixed.Trim (Request (First .. Last - 1), Ada.Strings.Both);
      end Header;

      --  A quoted value such as nonce="x" in a header.
      function Quoted (Text, Name : String) return String is
         First : constant Natural := Ada.Strings.Fixed.Index (Text, Name & "=""");
      begin
         return (if First = 0 then ""
                 else Text (First + Name'Length + 2
                            .. Ada.Strings.Fixed.Index (Text, """", First + Name'Length + 2) - 1));
      end Quoted;

      function Is_Let_In (Method, Request : String) return Boolean is
         Told : constant String := Header (Request, "authorization");
      begin
         case How.Lock is
            when Open_To_All =>
               return True;
            when Basic_Lock =>
               return Told = "Basic ZXZhOnNlY3JldCB3b3Jk";
            when Digest_Lock =>
               return Quoted (Told, "username") = User
                 and then Quoted (Told, "response") =
                   GNAT.MD5.Digest
                     (GNAT.MD5.Digest (User & ":door:" & Secret) & ":n0nce:"
                      & GNAT.MD5.Digest (Method & ":" & Quoted (Told, "uri")));
         end case;
      end Is_Let_In;

      function Address_Of_Request (Request : String) return String;
      procedure Set_Up (Request, Start, Target : String);
      function Length_Of_Samples return Tick;

      procedure Answer (Request : String) is
         Method : constant String := Request (Request'First .. Ada.Strings.Fixed.Index (Request, " ") - 1);
         Start  : constant String := "RTSP/1.0 200 OK" & CRLF & "CSeq: " & Header (Request, "cseq") & CRLF;
         Target : constant String := Address_Of_Request (Request);
      begin
         if How.Mute or else Method = "RTSP/1.0" then
            return;
         end if;
         Book.Note (Method);
         if Method = "OPTIONS" then
            Say (Start & "Public: OPTIONS, DESCRIBE, SETUP, PLAY, PAUSE, TEARDOWN, GET_PARAMETER" & CRLF & CRLF);
         elsif not Is_Let_In (Method, Request) then
            Say ("RTSP/1.0 401 Unauthorized" & CRLF & "CSeq: " & Header (Request, "cseq") & CRLF
                 & (if How.Lock = Digest_Lock then "WWW-Authenticate: Digest realm=""door"", nonce=""n0nce""" & CRLF
                    else "")
                 & "WWW-Authenticate: Basic realm=""door""" & CRLF & CRLF);
         elsif Method = "DESCRIBE" and then How.Code /= 200 then
            Say ("RTSP/1.0 " & Image (How.Code) & " No" & CRLF & "CSeq: " & Header (Request, "cseq") & CRLF
                 & (if How.Location = Null_Unbounded_String then ""
                    else "Location: " & To_String (How.Location) & CRLF) & CRLF);
         elsif Method = "DESCRIBE" then
            declare
               Text : Unbounded_String := How.Text;
            begin
               if Text = Null_Unbounded_String then
                  Text := To_Unbounded_String
                    ("v=0" & CRLF & "o=- 1 1 IN IP4 127.0.0.1" & CRLF & "s=A test" & CRLF
                     & "c=IN IP4 0.0.0.0" & CRLF & "t=0 0" & CRLF & "a=control:*" & CRLF
                     & (if How.Live then "a=range:npt=now-"
                        else "a=range:npt=0-" & Image (Natural (Whole / Second)) & ".000") & CRLF);
                  for M of Media loop
                     if M.Used then
                        Append (Text, M.Section);
                     end if;
                  end loop;
               end if;
               Say (Start & "Content-Type: application/sdp" & CRLF & "Content-Base: " & Target & "/" & CRLF
                    & "Content-Length: " & Image (Length (Text)) & CRLF & CRLF & To_String (Text));
            end;
         elsif Method = "SETUP" then
            Set_Up (Request, Start, Target);
         elsif Method = "PLAY" then
            declare
               Way   : constant String := Header (Request, "range");
               Dash  : constant Natural := Ada.Strings.Fixed.Index (Way, "-");
               Info  : Unbounded_String;
            begin
               if Way /= "" and then not How.Live then
                  Go_To (Tick (Long_Long_Float'Value (Way (Way'First + 4 .. Dash - 1)) * 1.0E9));
               end if;
               for K in Media'Range loop
                  if Media (K).Is_Set then
                     Append (Info, (if Info = Null_Unbounded_String then "" else ",")
                             & "url=" & Target & "/track" & Image (K) & ";seq=" & Image (Media (K).Number)
                             & ";rtptime="
                             & Ada.Strings.Fixed.Trim
                               (Interfaces.Unsigned_32'Image
                                  (Media (K).Base + Media (K).Shift
                                   + Interfaces.Unsigned_32'Mod (Offset * Tick (Media (K).Rate) / Second)),
                                Ada.Strings.Both));
                  end if;
               end loop;
               Say (Start & "Session: 77" & CRLF
                    & (if How.Live then "Range: npt=now-"
                       else "Range: npt=" & Image (Natural (Offset / Second)) & "."
                            & Ada.Strings.Fixed.Tail (Image (Natural (Offset mod Second / 1_000_000)), 3, '0') & "-")
                    & CRLF & (if How.With_Info then "RTP-Info: " & To_String (Info) & CRLF else "") & CRLF);
               Started := Ada.Real_Time.Clock;
               Playing := True;
            end;
         elsif Method = "PAUSE" then
            Offset := Now;
            Playing := False;
            Say (Start & CRLF);
         elsif Method = "TEARDOWN" then
            Say (Start & CRLF);
            Broken := True;
         else
            Say (Start & CRLF);
         end if;
      end Answer;

      function Address_Of_Request (Request : String) return String is
         First : constant Positive := Ada.Strings.Fixed.Index (Request, " ") + 1;
         Last  : Natural := Ada.Strings.Fixed.Index (Request, " ", First) - 1;
      begin
         if Request (Last) = '/' then
            Last := Last - 1;
         end if;
         return Request (First .. Last);
      end Address_Of_Request;

      procedure Set_Up (Request, Start, Target : String) is
         Way  : constant String := Header (Request, "transport");
         K    : constant Positive := Character'Pos (Target (Target'Last)) - Character'Pos ('0');
         Port : constant Natural := Ada.Strings.Fixed.Index (Way, "client_port=");
         Dash : constant Natural := Ada.Strings.Fixed.Index (Way, "-", Way'Last, Ada.Strings.Backward);

         function Own (Socket : Socket_Type) return Port_Type is (Get_Socket_Name (Socket).Port);
      begin
         if (Port > 0 and then not How.Takes_UDP) or else (Port = 0 and then not How.Takes_TCP) then
            Say ("RTSP/1.0 461 Unsupported Transport" & CRLF & "CSeq: " & Header (Request, "cseq") & CRLF & CRLF);
            return;
         end if;
         Media (K).Is_Set := True;
         if Port = 0 then
            Media (K).Channel := 2 * K + 4;       --  not what the client proposes
            Say (Start & "Session: 77;timeout=4" & CRLF & "Transport: RTP/AVP/TCP;unicast;interleaved="
                 & Image (Media (K).Channel) & "-" & Image (Media (K).Channel + 1) & CRLF & CRLF);
         else
            Media (K).Peer := Port_Type'Value (Way (Port + 12 .. Dash - 1));
            Create_Socket (Media (K).Socket, Family_Inet, Socket_Datagram);
            Bind_Socket (Media (K).Socket, (Family_Inet, Inet_Addr ("127.0.0.1"), 0));
            Create_Socket (Media (K).Control, Family_Inet, Socket_Datagram);
            Bind_Socket (Media (K).Control, (Family_Inet, Inet_Addr ("127.0.0.1"), 0));
            Say (Start & "Session: 77;timeout=4" & CRLF & "Transport: RTP/AVP;unicast;"
                 & Way (Port .. Way'Last) & ";server_port=" & Image (Natural (Own (Media (K).Socket))) & "-"
                 & Image (Natural (Own (Media (K).Control))) & CRLF & CRLF);
         end if;
      end Set_Up;

      --  Take what came from the client; False when it is gone.
      procedure Listen (Gone : out Boolean) is
         Data  : Byte_Array (1 .. 4_096);
         Last  : Byte_Offset;
         Wait  : Request_Type (N_Bytes_To_Read);
         Stop  : Natural;
         Here  : Socket_Set_Type;
         None  : Socket_Set_Type;
         Ready : Selector_Status;
      begin
         Gone := False;
         for M of Media loop
            if M.Control /= No_Socket then
               loop
                  Control_Socket (M.Control, Wait);
                  exit when Wait.Size = 0;
                  Receive_Socket (M.Control, Data, Last);
                  Book.Note_Report;
               end loop;
            end if;
         end loop;
         begin
            --  Ask before reading: on Windows a socket must not be used any more once reading has timed out.
            Set (Here, Link);
            Check_Selector (Null_Selector, Here, None, Ready, 0.001);
            if Ready /= Completed then
               return;
            end if;
            Receive_Socket (Link, Data, Last);
            if Last < Data'First then
               Gone := True;
               return;
            end if;
            for B of Data (1 .. Last) loop
               Append (Asked, Character'Val (B));
            end loop;
         exception
            when Socket_Error =>
               Gone := True;
               return;
         end;
         loop
            if Length (Asked) >= 4 and then Element (Asked, 1) = '$' then
               Stop := 4 + Character'Pos (Element (Asked, 3)) * 256 + Character'Pos (Element (Asked, 4));
               exit when Length (Asked) < Stop;
               Book.Note_Report;
               Delete (Asked, 1, Stop);
            else
               Stop := Index (Asked, CRLF & CRLF);
               exit when Stop = 0;
               declare
                  Request : constant String := Slice (Asked, 1, Stop + 3);
               begin
                  Delete (Asked, 1, Stop + 3);
                  Answer (Request);
               end;
            end if;
         end loop;
      end Listen;

      procedure Serve is
         Gone  : Boolean;
         Next  : Natural;
         Count : Natural;
      begin
         How := Book.Get;
         Playing := False;
         Broken := False;
         Total := 0;
         Offset := 0;
         Asked := Null_Unbounded_String;
         Media := [others => <>];
         if Length (How.Pictures) > 0 then
            Load (Media (1), To_String (How.Pictures), 1);
         end if;
         if Length (How.Sound) > 0 then
            Load (Media (2), To_String (How.Sound), 2);
            Media (2).Shift := Media (2).Shift + 12_345;
         end if;
         Whole := Length_Of_Samples;
         Set_Socket_Option (Link, IP_Protocol_For_TCP_Level, (No_Delay, True));
         loop
            Listen (Gone);
            exit when Gone or else Broken or else Book.Closing;
            Count := 0;
            if Playing and then Now > Book.Waits_At then
               Offset := Book.Waits_At;
               Started := Ada.Real_Time.Clock;
            end if;
            while Playing and then Count < 200 and then (How.Silent_After = 0 or else Total < How.Silent_After) loop
               Next := 0;
               for K in Media'Range loop
                  if Media (K).Is_Set and then not Media (K).Ended and then Media (K).Due <= Now
                    and then (Next = 0 or else Media (K).Due < Media (Next).Due)
                  then
                     Next := K;
                  end if;
               end loop;
               exit when Next = 0;
               Send_Next (Media (Next), Next);
               Count := Count + 1;
               if How.Asks and then Total mod 50 = 0 then
                  Say ("GET_PARAMETER * RTSP/1.0" & CRLF & "CSeq: 9" & CRLF & CRLF);
               end if;
               if How.Leave_After > 0 and then Total >= How.Leave_After then
                  Broken := True;
                  exit;
               end if;
            end loop;
         end loop;
      exception
         when Socket_Error =>
            null;
      end Serve;

      function Length_Of_Samples return Tick is (Round_Length (To_String (How.Pictures) = "h264"));

      Ready : Selector_Status;
   begin
      accept Start (Socket : Socket_Type; Book : Diary_Access) do
         Listener := Socket;
         Host.Book := Book;
      end Start;
      while not Book.Closing loop
         Accept_Socket (Listener, Link, Peer, 0.05, null, Ready);
         if Ready = Completed then
            Serve;
            begin
               Shutdown_Socket (Link);
            exception
               when Socket_Error =>
                  null;
            end;
            Close_Socket (Link);
            for M of Media loop
               if M.Socket /= No_Socket then
                  Close_Socket (M.Socket);
                  Close_Socket (M.Control);
               end if;
            end loop;
         end if;
      end loop;
      Close_Socket (Listener);
   end Host;

   procedure Start (Item : in out Server; How : Behaviour) is
      Socket : Socket_Type;
   begin
      Item.Book := new Diary;
      Item.Book.Set (How);
      Create_Socket (Socket);
      Bind_Socket (Socket, (Family_Inet, Inet_Addr ("127.0.0.1"), 0));
      Listen_Socket (Socket);
      Item.Port := Natural (Get_Socket_Name (Socket).Port);
      Item.Work := new Host;
      Item.Work.Start (Socket, Item.Book);
   end Start;

   function Address (Item : Server) return String is ("rtsp://127.0.0.1:" & Image (Item.Port) & "/movie");
   function Count (Item : Server; Method : String) return Natural is (Item.Book.Count (Method));
   function Reports (Item : Server) return Natural is (Item.Book.Reports);

   procedure Wait_At (Item : Server; Time : Tick) is
   begin
      Item.Book.Wait_At (Time);
   end Wait_At;

   procedure Stop (Item : in out Server) is
      procedure Free is new Ada.Unchecked_Deallocation (Host, Host_Access);
   begin
      if Item.Work /= null then
         Item.Book.Close;
         while not Item.Work'Terminated loop
            delay 0.002;
         end loop;
         Free (Item.Work);
      end if;
   end Stop;

   overriding procedure Finalize (Item : in out Server) is
   begin
      Stop (Item);
   end Finalize;

end Videolib.Testing.RTSP_Servers;
