with Ada.Real_Time;
with Ada.Streams;
with Ada.Strings.Fixed;

package body Videolib.Internal.Network.RTSP_Connections is

   use GNAT.Sockets;
   use type Ada.Real_Time.Time;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;

   --  The longest head of a message, and the longest body.
   Longest_Head : constant := 65_536;
   Longest_Body : constant := 131_072;

   procedure Shut (Socket : in out Socket_Type) is
   begin
      if Socket /= No_Socket then
         Close_Socket (Socket);
         Socket := No_Socket;
      end if;
   exception
      when Socket_Error =>
         Socket := No_Socket;
   end Shut;

   procedure Open
     (Item : in out Connection; Host : String; Port : Positive; Limit : Duration; Status : out Status_Code)
   is
      Answer : Selector_Status;
   begin
      Close (Item);
      Status := Io_Error;
      for Where of Get_Address_Info (Host, Ada.Strings.Fixed.Trim (Port'Image, Ada.Strings.Both)) loop
         if Where.Mode = Socket_Stream and then Where.Addr.Family in Family_Inet | Family_Inet6 then
            begin
               Create_Socket (Item.Socket, Where.Addr.Family, Socket_Stream);
               Connect_Socket (Item.Socket, Where.Addr, Limit, null, Answer);
               if Answer = Completed then
                  Item.Peer := Where.Addr;
                  Item.Own := Get_Socket_Name (Item.Socket);
                  Set_Socket_Option (Item.Socket, IP_Protocol_For_TCP_Level, (No_Delay, True));
                  Set_Socket_Option (Item.Socket, Socket_Level, (Send_Timeout, Limit));
                  Create_Selector (Item.Selector);
                  Item.Opened := True;
                  Item.Ended := False;
                  Item.First := 1;
                  Item.Last := 0;
                  Status := Ok;
                  return;
               end if;
               Status := Timed_Out;
            exception
               when Socket_Error =>
                  Status := Io_Error;
            end;
            Shut (Item.Socket);
         end if;
      end loop;
   exception
      when Host_Error | Socket_Error =>
         Shut (Item.Socket);
         Status := Io_Error;
   end Open;

   function Is_Open (Item : Connection) return Boolean is (Item.Opened and then not Item.Ended);

   procedure Send_All (Item : in out Connection; Data : Byte_Array; Status : out Status_Code) is
      Next : Byte_Offset := Data'First;
      Last : Byte_Offset;
   begin
      Status := Io_Error;
      if not Is_Open (Item) then
         return;
      end if;
      while Next <= Data'Last loop
         Send_Socket (Item.Socket, Data (Next .. Data'Last), Last);
         if Last < Next then
            Item.Ended := True;
            return;
         end if;
         Next := Last + 1;
      end loop;
      Status := Ok;
   exception
      when Socket_Error =>
         Item.Ended := True;
   end Send_All;

   procedure Send (Item : in out Connection; Text : String; Status : out Status_Code) is
      Data : Byte_Array (1 .. Text'Length);
   begin
      for K in Data'Range loop
         Data (K) := Character'Pos (Text (Text'First + Natural (K) - 1));
      end loop;
      Send_All (Item, Data, Status);
   end Send;

   procedure Send (Item : in out Connection; Channel : Natural; Data : Byte_Array) is
      Ignored : Status_Code;
      Whole   : Byte_Array (1 .. Data'Length + 4);
   begin
      if Data'Length < 65_536 and then Channel < 256 then
         Whole (1 .. 4) := [16#24#, Byte (Channel), Byte (Data'Length / 256), Byte (Data'Length mod 256)];
         Whole (5 .. Whole'Last) := Data;
         Send_All (Item, Whole, Ignored);
      end if;
   end Send;

   --  Take what is complete out of the buffer.
   procedure Take_Buffered (Item : in out Connection; Packet : in out Packet_Bytes; Result : in out Event) is
      Count : Byte_Offset;
      Size  : Byte_Offset;
      Stop  : Byte_Offset := 0;
   begin
      --  Empty lines between messages mean nothing.
      while Item.First <= Item.Last and then Item.Buffer (Item.First) in 10 | 13 loop
         Item.First := Item.First + 1;
      end loop;
      Count := Item.Last - Item.First + 1;
      if Item.First > Item.Last then
         return;
      elsif Item.Buffer (Item.First) = 16#24# then
         if Count >= 4 then
            Size := Byte_Offset (Item.Buffer (Item.First + 2)) * 256 + Byte_Offset (Item.Buffer (Item.First + 3));
            if Count >= Size + 4 then
               Result.Kind := Media;
               Result.Channel := Natural (Item.Buffer (Item.First + 1));
               Result.Last := Size;
               Packet (1 .. Size) := Item.Buffer (Item.First + 4 .. Item.First + 3 + Size);
               Item.First := Item.First + 4 + Size;
            end if;
         end if;
         return;
      end if;
      for K in Item.First .. Item.Last loop
         if Item.Buffer (K) = 10
           and then ((K > Item.First and then Item.Buffer (K - 1) = 10)
                     or else (K > Item.First + 1 and then Item.Buffer (K - 1) = 13 and then Item.Buffer (K - 2) = 10))
         then
            Stop := K;
            exit;
         end if;
         exit when K - Item.First > Longest_Head;
      end loop;
      if Stop = 0 then
         if Count > Longest_Head or else Item.Buffer (Item.First) not in 65 .. 90 then
            Result.Kind := Garbage;
         end if;
         return;
      end if;
      declare
         Text : String (1 .. Natural (Stop - Item.First + 1));
      begin
         for K in Text'Range loop
            Text (K) := Character'Val (Item.Buffer (Item.First + Byte_Offset (K) - 1));
         end loop;
         Result.Message := RTSP_Messages.Read (Text);
      end;
      Size := Byte_Offset (Result.Message.Body_Bytes);
      if not Result.Message.Good or else Size > Longest_Body then
         Result.Kind := Garbage;
      elsif Item.Last - Stop >= Size then
         declare
            Text : String (1 .. Natural (Size));
         begin
            for K in Text'Range loop
               Text (K) := Character'Val (Item.Buffer (Stop + Byte_Offset (K)));
            end loop;
            Result.Content := To_Unbounded_String (Text);
         end;
         Result.Kind := A_Message;
         Item.First := Stop + Size + 1;
      end if;
   end Take_Buffered;

   procedure Receive (Item : in out Connection; Patience : Duration; Packet : out Packet_Bytes; Result : out Event) is
      Limit  : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.To_Time_Span (Patience);
      Left   : Duration;
      Ready  : Socket_Set_Type;
      Unused : Socket_Set_Type;
      Answer : Selector_Status;
      Last   : Byte_Offset;
      From   : Sock_Addr_Type;

      --  A packet of UDP that comes from the right place.
      procedure Take_Datagram (Socket : Socket_Type; Channel, Port : Natural; Has_Peer : Boolean) is
      begin
         if Socket /= No_Socket and then Is_Set (Ready, Socket) then
            Receive_Socket (Socket, Packet, Last, From);
            if From.Addr = Item.Peer.Addr and then (not Has_Peer or else Port = 0 or else Natural (From.Port) = Port)
              and then Last >= Packet'First
            then
               Result.Kind := Media;
               Result.Channel := Channel;
               Result.Last := Last;
            end if;
         end if;
      exception
         when Socket_Error =>
            --  The server's computer tells that nobody listens there.
            null;
      end Take_Datagram;
   begin
      Result := (others => <>);
      if not Item.Opened then
         Result.Kind := Closed;
         return;
      end if;
      loop
         Take_Buffered (Item, Packet, Result);
         exit when Result.Kind /= Nothing;
         if Item.First > 1 then
            Item.Buffer (1 .. Item.Last - Item.First + 1) := Item.Buffer (Item.First .. Item.Last);
            Item.Last := Item.Last - Item.First + 1;
            Item.First := 1;
         end if;
         Empty (Ready);
         Empty (Unused);
         if not Item.Ended then
            Set (Ready, Item.Socket);
         end if;
         for P of Item.Pairs loop
            if P.Used then
               Set (Ready, P.Media);
               Set (Ready, P.Control);
            end if;
         end loop;
         if Is_Empty (Ready) then
            Result.Kind := Closed;
            return;
         end if;
         Left := Duration'Max (0.0, Ada.Real_Time.To_Duration (Limit - Ada.Real_Time.Clock));
         Check_Selector (Item.Selector, Ready, Unused, Answer, Left);
         exit when Answer /= Completed;
         for K in Item.Pairs'Range loop
            if Item.Pairs (K).Used then
               Take_Datagram (Item.Pairs (K).Control, 2 * K - 1, Item.Pairs (K).Control_Port, Item.Pairs (K).Has_Peer);
               if Result.Kind = Nothing then
                  Take_Datagram (Item.Pairs (K).Media, 2 * K - 2, Item.Pairs (K).Media_Port, Item.Pairs (K).Has_Peer);
               end if;
               exit when Result.Kind /= Nothing;
            end if;
         end loop;
         exit when Result.Kind /= Nothing;
         if not Item.Ended and then Is_Set (Ready, Item.Socket) then
            Receive_Socket (Item.Socket, Item.Buffer (Item.Last + 1 .. Item.Buffer'Last), Last);
            if Last <= Item.Last then
               Item.Ended := True;
               Result.Kind := Closed;
               exit;
            end if;
            Item.Last := Last;
         end if;
      end loop;
   exception
      when Socket_Error =>
         Item.Ended := True;
         Result.Kind := Closed;
   end Receive;

   procedure Open_Pair (Item : in out Connection; Pair : Pair_Index; Port : out Natural) is
      Family : constant Family_Inet_4_6 := Item.Own.Family;
      Mine   : Port_Pair renames Item.Pairs (Pair);

      procedure Bind (Socket : in out Socket_Type; Wanted : Port_Type) is
      begin
         Create_Socket (Socket, Family, Socket_Datagram);
         Set_Socket_Option (Socket, Socket_Level, (Receive_Buffer, 1024 * 1024));
         Bind_Socket (Socket, (if Family = Family_Inet then (Family_Inet, Item.Own.Addr, Wanted)
                               else (Family_Inet6, Item.Own.Addr, Wanted)));
      end Bind;
   begin
      Port := 0;
      Shut (Mine.Media);
      Shut (Mine.Control);
      Mine.Used := False;
      Mine.Has_Peer := False;
      if not Is_Open (Item) then
         return;
      end if;
      --  RFC 3550 wants an even port and the one after it.
      for Attempt in 1 .. 64 loop
         begin
            Bind (Mine.Media, Any_Port);
            Port := Natural (Get_Socket_Name (Mine.Media).Port);
            if Port mod 2 = 0 then
               Bind (Mine.Control, Port_Type (Port + 1));
               Mine.Used := True;
               return;
            end if;
         exception
            when Socket_Error =>
               null;
         end;
         Port := 0;
         Shut (Mine.Media);
         Shut (Mine.Control);
      end loop;
   end Open_Pair;

   procedure Send_To (Item : Connection; Socket : Socket_Type; Port : Natural; Data : Byte_Array) is
      Last : Byte_Offset;
      Into : aliased Sock_Addr_Type := Item.Peer;
   begin
      if Socket /= No_Socket and then Port in 1 .. 65_535 then
         Into.Port := Port_Type (Port);
         Send_Socket (Socket, Data, Last, Into);
      end if;
   exception
      when Socket_Error =>
         null;
   end Send_To;

   procedure Set_Peer (Item : in out Connection; Pair : Pair_Index; Media_Port, Control_Port : Natural) is
      Mine : Port_Pair renames Item.Pairs (Pair);
   begin
      Mine.Media_Port := Media_Port;
      Mine.Control_Port := Control_Port;
      Mine.Has_Peer := True;
      --  An RTP packet and a receiver report, both empty.
      Send_To (Item, Mine.Media, Media_Port, [128, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
      Send_To (Item, Mine.Control, Control_Port, [128, 201, 0, 1, 0, 0, 0, 0]);
   end Set_Peer;

   procedure Send_Control (Item : in out Connection; Pair : Pair_Index; Data : Byte_Array) is
   begin
      if Item.Pairs (Pair).Used then
         Send_To (Item, Item.Pairs (Pair).Control, Item.Pairs (Pair).Control_Port, Data);
      end if;
   end Send_Control;

   procedure Close (Item : in out Connection) is
   begin
      for P of Item.Pairs loop
         Shut (P.Media);
         Shut (P.Control);
         P.Used := False;
         P.Has_Peer := False;
      end loop;
      if Item.Opened then
         Shut (Item.Socket);
         Close_Selector (Item.Selector);
         Item.Opened := False;
      end if;
   end Close;

end Videolib.Internal.Network.RTSP_Connections;
