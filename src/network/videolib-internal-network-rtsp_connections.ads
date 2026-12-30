with Ada.Strings.Unbounded;
with GNAT.Sockets;
with Videolib.Internal.Network.RTSP_Messages;

--  @summary
--  The sockets of an RTSP session: one for requests, which may carry the media too, and pairs for media over UDP.
package Videolib.Internal.Network.RTSP_Connections is

   use Ada.Strings.Unbounded;

   Most_Pairs : constant := 2;
   subtype Pair_Index is Positive range 1 .. Most_Pairs;

   --  What came.
   --  @enum Nothing Nothing within the time.
   --  @enum A_Message An answer or a request of the server.
   --  @enum Media A packet of media or control; Channel tells which.
   --  @enum Closed The server closed the connection for requests, or it broke.
   --  @enum Garbage What came is not RTSP.
   type Event_Kind is (Nothing, A_Message, Media, Closed, Garbage);

   --  Something that came.
   --  @field Kind What it is.
   --  @field Message The message, and Content its body.
   --  @field Channel The channel of interleaved media; for UDP 2 * pair - 2, and one more for control packets.
   --  @field First Where the packet lies in the connection's Packet.
   --  @field Last See First.
   type Event is record
      Kind    : Event_Kind := Nothing;
      Message : RTSP_Messages.Message;
      Content : Unbounded_String;
      Channel : Natural := 0;
      Last    : Videolib.Byte_Offset := 0;
   end record;

   subtype Packet_Bytes is Videolib.Byte_Array (1 .. 65_536);

   type Connection is limited private;

   --  Connect to a server; Status is Ok, Io_Error or Timed_Out.
   procedure Open
     (Item : in out Connection; Host : String; Port : Positive; Limit : Duration; Status : out Videolib.Status_Code);

   function Is_Open (Item : Connection) return Boolean;

   procedure Send (Item : in out Connection; Text : String; Status : out Videolib.Status_Code);

   --  Send a packet of an interleaved channel.
   procedure Send (Item : in out Connection; Channel : Natural; Data : Videolib.Byte_Array);

   --  Wait at most Patience for something. Packet holds the bytes of Media until the next call.
   procedure Receive (Item : in out Connection; Patience : Duration; Packet : out Packet_Bytes; Result : out Event);

   --  Prepare two neighbouring ports for media; Port is the first, 0 when there are none.
   procedure Open_Pair (Item : in out Connection; Pair : Pair_Index; Port : out Natural);

   --  Tell where the server sends from: other ports are not listened to, nor other computers. It also opens the way
   --  through address translation.
   procedure Set_Peer (Item : in out Connection; Pair : Pair_Index; Media_Port, Control_Port : Natural);

   --  Send a control packet of a pair.
   procedure Send_Control (Item : in out Connection; Pair : Pair_Index; Data : Videolib.Byte_Array);

   procedure Close (Item : in out Connection);

private

   type Port_Pair is record
      Used     : Boolean := False;
      Media    : GNAT.Sockets.Socket_Type := GNAT.Sockets.No_Socket;
      Control  : GNAT.Sockets.Socket_Type := GNAT.Sockets.No_Socket;
      Has_Peer : Boolean := False;
      Media_Port, Control_Port : Natural := 0;
   end record;
   type Pair_List is array (Pair_Index) of Port_Pair;

   type Connection is limited record
      Opened   : Boolean := False;
      Ended    : Boolean := False;
      Socket   : GNAT.Sockets.Socket_Type := GNAT.Sockets.No_Socket;
      Selector : GNAT.Sockets.Selector_Type;
      Peer     : GNAT.Sockets.Sock_Addr_Type;
      Own      : GNAT.Sockets.Sock_Addr_Type;
      Pairs    : Pair_List;
      --  What came over the connection for requests and was not looked at: Buffer (First .. Last).
      Buffer   : Videolib.Byte_Array (1 .. 262_144);
      First    : Videolib.Byte_Offset := 1;
      Last     : Videolib.Byte_Offset := 0;
   end record;

end Videolib.Internal.Network.RTSP_Connections;
