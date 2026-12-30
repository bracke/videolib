with Ada.Characters.Handling;
with Ada.Characters.Latin_1;
with Ada.Streams;
with Ada.Strings.Fixed;
with Ada.Unchecked_Deallocation;

package body Videolib.Testing.Network_Servers is

   use GNAT.Sockets;
   use type Ada.Streams.Stream_Element_Offset;

   CRLF : constant String := Ada.Characters.Latin_1.CR & Ada.Characters.Latin_1.LF;

   function Image (Value : Byte_Count) return String is
     (Ada.Strings.Fixed.Trim (Value'Image, Ada.Strings.Both));

   protected body Shelf is

      procedure Put (Path : String; What : Resource) is
      begin
         Things.Include (Path, What);
      end Put;

      procedure Remove (Path : String) is
      begin
         Things.Exclude (Path);
      end Remove;

      procedure Ask (Path : String; What : out Resource; Found : out Boolean) is
      begin
         if Asked.Contains (Path) then
            Asked.Replace (Path, Asked.Element (Path) + 1);
         else
            Asked.Insert (Path, 1);
         end if;
         Found := Things.Contains (Path);
         What := (others => <>);
         if Found then
            What := Things.Element (Path);
            if Length (What.Next_Tag) > 0 and then Asked.Element (Path) > 1 then
               What.Tag := What.Next_Tag;
            end if;
            if What.Breaks = 0 then
               What.Break_After := 0;
            else
               declare
                  Left : Resource := Things.Element (Path);
               begin
                  Left.Breaks := Left.Breaks - 1;
                  Things.Replace (Path, Left);
               end;
            end if;
         end if;
      end Ask;

      function Hits (Path : String) return Natural is
        (if Asked.Contains (Path) then Asked.Element (Path) else 0);

      procedure Close is
      begin
         Over := True;
      end Close;

      function Closing return Boolean is (Over);
   end Shelf;

   --  Answers one connection.
   task type Answerer is
      entry Start (Socket : Socket_Type; Shelf : Shelf_Access);
   end Answerer;
   type Answerer_Access is access Answerer;

   --  Send everything, or raise Socket_Error.
   procedure Send (Socket : Socket_Type; Data : Byte_Array) is
      Next : Byte_Offset := Data'First;
      Last : Byte_Offset;
   begin
      while Next <= Data'Last loop
         Send_Socket (Socket, Data (Next .. Data'Last), Last);
         exit when Last < Next;
         Next := Last + 1;
      end loop;
   end Send;

   procedure Send (Socket : Socket_Type; Text : String) is
      Data : Byte_Array (1 .. Text'Length);
   begin
      for K in Data'Range loop
         Data (K) := Character'Pos (Text (Text'First + Natural (K) - 1));
      end loop;
      Send (Socket, Data);
   end Send;

   --  Read the head of a request; empty when the other side left.
   function Head_Of (Socket : Socket_Type) return String is
      Text : Unbounded_String;
      One  : Byte_Array (1 .. 1024);
      Last : Byte_Offset;
   begin
      loop
         Receive_Socket (Socket, One, Last);
         if Last < One'First then
            return "";
         end if;
         for B of One (1 .. Last) loop
            Append (Text, Character'Val (B));
         end loop;
         exit when Index (Text, CRLF & CRLF) > 0;
         if Length (Text) > 65_536 then
            return "";
         end if;
      end loop;
      return To_String (Text);
   end Head_Of;

   --  The value of a header, empty without it.
   function Header (Head, Name : String) return String is
      Lower : constant String := Ada.Characters.Handling.To_Lower (Head);
      At_It : constant Natural := Ada.Strings.Fixed.Index (Lower, CRLF & Name & ":");
      Stop  : Natural;
   begin
      if At_It = 0 then
         return "";
      end if;
      Stop := Ada.Strings.Fixed.Index (Lower (At_It + 2 .. Lower'Last), CRLF);
      return Ada.Strings.Fixed.Trim (Head (At_It + Name'Length + 3 .. Stop - 1), Ada.Strings.Both);
   end Header;

   procedure Answer (Socket : Socket_Type; Things : Shelf_Access) is
      Head   : constant String := Head_Of (Socket);
      Space  : constant Natural := Ada.Strings.Fixed.Index (Head, " ");
      Second : constant Natural :=
        (if Space = 0 then 0 else Ada.Strings.Fixed.Index (Head (Space + 1 .. Head'Last), " "));
      What   : Resource;
      Found  : Boolean;
      First  : Byte_Count := 0;
      Stop   : Byte_Count := 0;
      Total  : Byte_Count := 0;
      Part   : Boolean := False;

      procedure Read_Range is
         Text  : constant String := Header (Head, "range");
         Equal : constant Natural := Ada.Strings.Fixed.Index (Text, "=");
         Dash  : constant Natural := Ada.Strings.Fixed.Index (Text, "-");
      begin
         if What.Ranges and then Equal > 0 and then Dash > Equal + 1 then
            First := Byte_Count'Value (Text (Equal + 1 .. Dash - 1));
            if Dash < Text'Last then
               Stop := Byte_Count'Min (Total, Byte_Count'Value (Text (Dash + 1 .. Text'Last)) + 1);
            end if;
            Part := True;
         end if;
      end Read_Range;
   begin
      if Second = 0 then
         return;
      end if;
      Things.Ask (Head (Space + 1 .. Second - 1), What, Found);
      if not Found then
         Send (Socket, "HTTP/1.1 404 Not Found" & CRLF & "Content-Length: 0" & CRLF & "Connection: close" & CRLF
               & CRLF);
         return;
      elsif What.Code /= 200 then
         Send (Socket, "HTTP/1.1" & What.Code'Image & " Other" & CRLF
               & (if Length (What.Location) > 0 then "Location: " & To_String (What.Location) & CRLF else "")
               & "Content-Length: 0" & CRLF & "Connection: close" & CRLF & CRLF);
         return;
      end if;
      Total := (if What.Content = null then 0 else What.Content'Length);
      Stop := Total;
      Read_Range;
      if Part and then First >= Stop then
         Send (Socket, "HTTP/1.1 416 Range Not Satisfiable" & CRLF & "Content-Range: bytes */" & Image (Total)
               & CRLF & "Content-Length: 0" & CRLF & "Connection: close" & CRLF & CRLF);
         return;
      end if;
      Send
        (Socket,
         (if Part
          then "HTTP/1.1 206 Partial Content" & CRLF & "Content-Range: bytes " & Image (First) & "-"
               & Image (Stop - 1) & "/" & Image (Total) & CRLF
          else "HTTP/1.1 200 OK" & CRLF)
         & "Content-Type: " & To_String (What.Kind) & CRLF
         & (if What.Ranges then "Accept-Ranges: bytes" & CRLF else "")
         & (if Length (What.Tag) > 0 then "ETag: " & To_String (What.Tag) & CRLF else "")
         & (if What.Chunked then "Transfer-Encoding: chunked" & CRLF
            else "Content-Length: " & Image (Stop - First) & CRLF)
         & "Connection: close" & CRLF & CRLF);
      declare
         Next  : Byte_Count := First;
         Count : Byte_Count;
         Sent  : Byte_Count := 0;
         Hex   : constant String := "0123456789ABCDEF";
      begin
         while Next < Stop and then not Things.Closing loop
            Count := Byte_Count'Min (Stop - Next, (if What.Pause > 0.0 then Byte_Count (What.Piece) else 16_384));
            if What.Break_After > 0 then
               Count := Byte_Count'Min (Count, What.Break_After - Sent);
            end if;
            if What.Stall_After > 0 then
               Count := Byte_Count'Min (Count, What.Stall_After - Sent);
            end if;
            if Count > 0 then
               if What.Chunked then
                  Send (Socket, [Hex (Natural (Count / 4096 mod 16) + 1), Hex (Natural (Count / 256 mod 16) + 1),
                                 Hex (Natural (Count / 16 mod 16) + 1), Hex (Natural (Count mod 16) + 1)] & CRLF);
               end if;
               declare
                  From : constant Byte_Offset := What.Content'First + Byte_Offset (Next);
               begin
                  Send (Socket, What.Content (From .. From + Byte_Offset (Count) - 1));
               end;
               if What.Chunked then
                  Send (Socket, CRLF);
               end if;
            end if;
            Next := Next + Count;
            Sent := Sent + Count;
            if What.Break_After > 0 and then Sent >= What.Break_After then
               return;
            elsif What.Stall_After > 0 and then Sent >= What.Stall_After then
               while not Things.Closing loop
                  delay 0.02;
               end loop;
               return;
            elsif What.Pause > 0.0 then
               delay What.Pause;
            end if;
         end loop;
         if What.Chunked then
            Send (Socket, "0" & CRLF & CRLF);
         end if;
      end;
   end Answer;

   task body Answerer is
      Mine : Socket_Type;
      Its  : Shelf_Access;
   begin
      accept Start (Socket : Socket_Type; Shelf : Shelf_Access) do
         Mine := Socket;
         Its := Shelf;
      end Start;
      begin
         Answer (Mine, Its);
         Shutdown_Socket (Mine, Shut_Write);
      exception
         when Socket_Error | Constraint_Error =>
            --  The client left, or sent what this server does not read.
            null;
      end;
      Close_Socket (Mine);
   end Answerer;

   task body Listener is
      Mine     : Socket_Type;
      Its      : Shelf_Access;
      Client   : Socket_Type;
      From     : Sock_Addr_Type;
      Worker   : Answerer_Access;
      Answered : Selector_Status;
   begin
      select
         accept Start (Socket : Socket_Type; Shelf : Shelf_Access) do
            Mine := Socket;
            Its := Shelf;
         end Start;
      or
         terminate;
      end select;
      while not Its.Closing loop
         Accept_Socket (Mine, Client, From, 0.05, null, Answered);
         if Answered = Completed then
            Worker := new Answerer;
            Worker.Start (Client, Its);
         end if;
      end loop;
   end Listener;

   procedure Start (Item : in out Server) is
      Where : Sock_Addr_Type;
   begin
      Create_Socket (Item.Socket);
      Set_Socket_Option (Item.Socket, Socket_Level, (Reuse_Address, True));
      Where.Addr := Inet_Addr ("127.0.0.1");
      Where.Port := Any_Port;
      Bind_Socket (Item.Socket, Where);
      Listen_Socket (Item.Socket, 32);
      Item.Port := Natural (Get_Socket_Name (Item.Socket).Port);
      if Item.Things = null then
         Item.Things := new Shelf;
      end if;
      Item.Works := new Listener;
      Item.Works.Start (Item.Socket, Item.Things);
   end Start;

   function Address (Item : Server; Path : String) return String is
     ("http://127.0.0.1:" & Image (Byte_Count (Item.Port)) & Path);

   procedure Put (Item : in out Server; Path : String; What : Resource) is
   begin
      Item.Things.Put (Path, What);
   end Put;

   procedure Put_Text (Item : in out Server; Path : String; Text : String; Kind : String := "text/plain") is
      Data : Byte_Array (1 .. Text'Length);
   begin
      for K in Data'Range loop
         Data (K) := Character'Pos (Text (Text'First + Natural (K) - 1));
      end loop;
      Item.Put (Path, (Content => new Byte_Array'(Data), Kind => To_Unbounded_String (Kind), others => <>));
   end Put_Text;

   procedure Remove (Item : in out Server; Path : String) is
   begin
      Item.Things.Remove (Path);
   end Remove;

   function Hits (Item : Server; Path : String) return Natural is (Item.Things.Hits (Path));

   procedure Stop (Item : in out Server) is
      procedure Free is new Ada.Unchecked_Deallocation (Listener, Listener_Access);
   begin
      if Item.Works /= null then
         Item.Things.Close;
         while not Item.Works'Terminated loop
            delay 0.01;
         end loop;
         Free (Item.Works);
         Close_Socket (Item.Socket);
      end if;
   end Stop;

   overriding procedure Finalize (Item : in out Server) is
   begin
      Stop (Item);
   end Finalize;

end Videolib.Testing.Network_Servers;
