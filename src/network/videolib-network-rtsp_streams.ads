with Ada.Strings.Unbounded;
with Videolib.Feeds;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Timestamps;
with Videolib.Network.Rules;
private with Ada.Finalization;

package Videolib.Network.RTSP_Streams is

   --  @summary
   --  Cameras and servers that speak RTSP (RFC 2326), with the media in RTP packets (RFC 3550).
   --  @description
   --  A Stream asks a server for its pictures and sound and delivers them as a Videolib.Feeds.Packet_Feed, for
   --  Videolib.Readers.Open_Feed, Videolib.Playback.Open_Feed or Videolib.Players.Play_Feed. A task of its own receives
   --  the packets, puts them in order and puts the pictures together again.
   --
   --  Pictures are H.264, MPEG-1, MPEG-2 or MPEG-4 Part 2; sound is AAC, MPEG audio or G.711. The media come over the
   --  connection of the requests, or over UDP. When packets of a picture are lost, nothing is shown until decoding can
   --  start again, rather than damaged pictures.
   --
   --  The description names MPEG_TS as the container, whose rules the packets follow, and "RTSP" as its brand.
   --
   --  Times are nanoseconds from the start of a recording, or from where a live stream was entered. A recording that
   --  arrives faster than it is played is paused at the server; a live stream that isn't played loses its newest
   --  pictures.


   --  How the media come.
   --  @enum TCP_Then_UDP Over the connection of the requests, or over UDP when the server refuses that.
   --  @enum TCP_Only Over the connection of the requests.
   --  @enum UDP_Only Over UDP, whose packets may be lost or change places, but are never late because of others.
   type Transport_Choice is (TCP_Then_UDP, TCP_Only, UDP_Only);

   --  What a stream is opened with.
   --  @field User The name for a server that asks for one. Addresses with a name in them are refused. Name and password
   --  are for the host and port of the address given to Open; a server that it leads to elsewhere does not get them.
   --  @field Password The password that goes with it.
   --  @field Allow_Plain_Password Whether the password may be sent as it is, over a connection that others can read, to
   --  a server that knows no better way.
   --  @field Transport How the media come.
   --  @field With_Sound Whether sound is asked for.
   --  @field Reorder_Delay Milliseconds that a missing packet is waited for over UDP.
   --  @field Ahead Nanoseconds held at most.
   --  @field Ahead_Bytes Bytes held at most.
   --  @field Open_Limit Seconds within which opening, or a seek, must be done.
   type Stream_Options is record
      User                 : Ada.Strings.Unbounded.Unbounded_String;
      Password             : Ada.Strings.Unbounded.Unbounded_String;
      Allow_Plain_Password : Boolean := False;
      Transport            : Transport_Choice := TCP_Then_UDP;
      With_Sound           : Boolean := True;
      Reorder_Delay        : Natural := 200;
      Ahead                : Videolib.Tick := 30_000_000_000;
      Ahead_Bytes          : Videolib.Byte_Count := 64 * 1024 * 1024;
      Open_Limit           : Positive := 30;
   end record;

   --  How a stream is doing.
   --  @field Is_Live Whether it has no end that is known.
   --  @field Over_UDP Whether the media come over UDP.
   --  @field Is_Waiting Whether everything that came was delivered.
   --  @field Loaded Nanoseconds that came and were not yet delivered.
   --  @field Loaded_Bytes Bytes that came and were not yet delivered.
   --  @field Received Packets of RTP that came.
   --  @field Lost Packets of RTP that never came.
   --  @field Late Packets of RTP that came twice, or too late to be used.
   --  @field Left_Out Packets of pictures or sound that were dropped because too much was held.
   type Stream_State is record
      Is_Live      : Boolean := False;
      Over_UDP     : Boolean := False;
      Is_Waiting   : Boolean := False;
      Loaded       : Videolib.Tick := 0;
      Loaded_Bytes : Videolib.Byte_Count := 0;
      Received     : Videolib.Natural_64 := 0;
      Lost         : Videolib.Natural_64 := 0;
      Late         : Videolib.Natural_64 := 0;
      Left_Out     : Videolib.Natural_64 := 0;
   end record;

   --  A stream. State may be called by other tasks than the one that reads it.
   type Stream is limited new Videolib.Feeds.Packet_Feed with private;

   --  The options that apply unless others are given.
   --  @return The defaults.
   function Default_Options return Stream_Options;

   --  Open a stream and wait for its beginning.
   --  @param Item The stream; what it did before is given up.
   --  @param Address An address that begins with "rtsp://".
   --  @param Set The rules; of the limits, Connect_Limit, Stall_Limit, Max_Redirects and Max_Segment apply, the last
   --  to a single picture.
   --  @param Status Ok; Invalid_Argument when the rules forbid the address; Io_Error when there is no connection or the
   --  server fails; Unreadable when it does not have the stream; Protected_Content when it wants a name and password
   --  that it wasn't given, or a way of telling them that isn't allowed; Unsupported_Codec or Unsupported_Feature when
   --  no pictures can be decoded; Malformed; Timed_Out; or Cancelled.
   --  @param Options How to receive it.
   --  @param Token Ends the stream when cancelled.
   procedure Open
     (Item    : in out Stream;
      Address : String;
      Set     : Videolib.Network.Rules.Rule_Set;
      Status  : out Videolib.Status_Code;
      Options : Stream_Options := Default_Options;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

   --  Say goodbye to the server and free everything. Idempotent. No reader may use the stream any more.
   --  @param Item The stream.
   procedure Close (Item : in out Stream);

   --  How the stream is doing.
   --  @param Item The stream.
   --  @return Its state.
   function State (Item : Stream) return Stream_State;

   --  What the stream holds; see Videolib.Feeds.Describe.
   --  @param Feed The stream.
   --  @param Info The tracks and what else is known.
   --  @param Status Ok, Need_Input or a failure.
   overriding procedure Describe
     (Feed   : in out Stream;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Videolib.Status_Code);

   --  The next packet; see Videolib.Feeds.Next_Packet.
   --  @param Feed The stream.
   --  @param Packet The packet when Status is Ok.
   --  @param Status Ok, End_Of_Stream, Need_Input or a failure.
   overriding procedure Next_Packet
     (Feed   : in out Stream;
      Packet : out Videolib.Packets.Packet;
      Status : out Videolib.Status_Code);

   --  Go to another place; see Videolib.Feeds.Seek.
   --  @param Feed The stream.
   --  @param Track The track whose points of random access count.
   --  @param Target The time in the track's time base.
   --  @param Choice Which point.
   --  @param Landed The time of the point.
   --  @param Status Ok, End_Of_Stream, Not_Seekable or a failure.
   overriding procedure Seek
     (Feed   : in out Stream;
      Track  : Videolib.Track_Id;
      Target : Videolib.Tick;
      Choice : Videolib.Feeds.Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Videolib.Status_Code);

private

   type Engine;
   type Engine_Access is access Engine;

   type Holder is new Ada.Finalization.Limited_Controlled with record
      Engine : Engine_Access;
   end record;

   --  Ends the task and closes the connection.
   --  @param Item What is held.
   overriding procedure Finalize (Item : in out Holder);

   type Stream is limited new Videolib.Feeds.Packet_Feed with record
      Held : Holder;
   end record;

end Videolib.Network.RTSP_Streams;
