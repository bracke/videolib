with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Videolib.Feeds;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Timestamps;
with Videolib.Network.Rules;
private with Ada.Finalization;

package Videolib.Network.Streams is

   --  @summary
   --  HTTP Live Streaming and MPEG-DASH, played like files.
   --  @description
   --  A Stream reads a playlist or manifest and delivers the packets of its segments as a Videolib.Feeds.Packet_Feed,
   --  for Videolib.Readers.Open_Feed, Videolib.Playback.Open_Feed or Videolib.Players.Play_Feed. A task of its own
   --  downloads ahead, within bounds of time and memory, so that playing never waits for the network without need.
   --
   --  Unless the caller chooses, the quality follows the measured throughput and what is loaded ahead: it goes down
   --  before the picture stops, and up only with a good reserve. It changes at the start of a segment, and only when
   --  the new pictures go on exactly where the old ones end.
   --
   --  Times are nanoseconds. 0 is the start of a recording, or the oldest that a live stream offered when it was
   --  opened. Presentations of sound only, and those encrypted by a protection system, are refused.


   --  What a stream is opened with.
   --  @field Language The preferred language of the sound, such as "de"; empty for the author's choice.
   --  @field Adapt Whether the quality changes by itself.
   --  @field Max_Width Codings of wider pictures are not chosen by themselves; 0 for no bound.
   --  @field Max_Height Codings of higher pictures are not chosen by themselves; 0 for no bound.
   --  @field Max_Bandwidth Codings of more bits per second are not chosen by themselves; 0 for no bound.
   --  @field First_Bandwidth The throughput in bits per second assumed before one was measured.
   --  @field Ahead Nanoseconds loaded ahead at most.
   --  @field Ahead_Bytes Bytes loaded ahead at most; one segment more may be held.
   --  @field Open_Limit Seconds within which opening, or a seek, must be done.
   type Stream_Options is record
      Language        : Ada.Strings.Unbounded.Unbounded_String;
      Adapt           : Boolean := True;
      Max_Width       : Natural := 0;
      Max_Height      : Natural := 0;
      Max_Bandwidth   : Videolib.Natural_64 := 0;
      First_Bandwidth : Videolib.Natural_64 := 2_000_000;
      Ahead           : Videolib.Tick := 30_000_000_000;
      Ahead_Bytes     : Videolib.Byte_Count := 128 * 1024 * 1024;
      Open_Limit      : Positive := 60;
   end record;

   --  A coding of the pictures.
   --  @field Bandwidth Bits per second; 0 when not given.
   --  @field Width The width in pixels; 0 when not given.
   --  @field Height The height in pixels; 0 when not given.
   --  @field Codecs The formats, as RFC 6381 names them; may be empty.
   type Quality is record
      Bandwidth : Videolib.Natural_64 := 0;
      Width     : Natural := 0;
      Height    : Natural := 0;
      Codecs    : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   --  Qualities from the lowest bandwidth to the highest.
   package Quality_Vectors is new Ada.Containers.Vectors (Positive, Quality);

   --  What happened.
   --  @enum Quality_Changed Segments of another quality follow; Detail is its number.
   --  @enum Waiting_For_Data The packets ran out before the network delivered more.
   --  @enum Data_Arrived Packets are there again.
   --  @enum Segments_Skipped Some of a live stream were missed or could not be had; Detail tells how many, 0 when it
   --  is not known.
   --  @enum Transfer_Failed A download failed and is tried again; Outcome tells why.
   --  @enum Stream_Failed The stream ends with Outcome after what is loaded.
   type Event_Kind is
     (Quality_Changed, Waiting_For_Data, Data_Arrived, Segments_Skipped, Transfer_Failed, Stream_Failed);

   --  An event.
   --  @field Kind What happened.
   --  @field Detail A number, by kind.
   --  @field Outcome A status, by kind; else Ok.
   type Event is record
      Kind    : Event_Kind := Quality_Changed;
      Detail  : Natural := 0;
      Outcome : Videolib.Status_Code := Videolib.Ok;
   end record;

   --  How a stream is doing.
   --  @field Is_Live Whether more is being added to it.
   --  @field Is_Waiting Whether the packets ran out.
   --  @field Current The number of the quality loaded last.
   --  @field Throughput The measured bits per second; 0 before the first segment.
   --  @field Loaded Nanoseconds loaded and not yet delivered.
   --  @field Loaded_Bytes Bytes loaded and not yet delivered.
   --  @field Segments Segments downloaded.
   --  @field Received Bytes of them.
   type Stream_State is record
      Is_Live      : Boolean := False;
      Is_Waiting   : Boolean := False;
      Current      : Natural := 0;
      Throughput   : Videolib.Natural_64 := 0;
      Loaded       : Videolib.Tick := 0;
      Loaded_Bytes : Videolib.Byte_Count := 0;
      Segments     : Videolib.Natural_64 := 0;
      Received     : Videolib.Byte_Count := 0;
   end record;

   --  A stream. State, Take_Event and Choose may be called by other tasks than the one that reads it.
   type Stream is limited new Videolib.Feeds.Packet_Feed with private;

   --  The options that apply unless others are given.
   --  @return The defaults.
   function Default_Options return Stream_Options;

   --  Open a stream and load its beginning.
   --  @param Item The stream; what it did before is given up.
   --  @param Address The address of the playlist or manifest.
   --  @param Set The rules for it and everything it leads to.
   --  @param Status Ok; Invalid_Argument when the rules forbid an address; Unknown_Format; Malformed;
   --  Unsupported_Codec when no coding of the pictures can be decoded; Protected_Content; Unreadable when the server
   --  does not have it; Io_Error when there is no connection; Timed_Out; Cancelled; or another failure.
   --  @param Options How to play it.
   --  @param Token Ends the stream when cancelled.
   procedure Open
     (Item    : in out Stream;
      Address : String;
      Set     : Videolib.Network.Rules.Rule_Set;
      Status  : out Videolib.Status_Code;
      Options : Stream_Options := Default_Options;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

   --  End the downloads and free everything. Idempotent. No reader may use the stream any more. It returns at once; a
   --  connection to a server that keeps silent is given up within the rules' Stall_Limit, which a program that ends
   --  waits for.
   --  @param Item The stream.
   procedure Close (Item : in out Stream);

   --  The codings of the pictures that can be decoded.
   --  @param Item The stream.
   --  @return The qualities.
   function Qualities (Item : Stream) return Quality_Vectors.Vector;

   --  The languages of the sound.
   --  @param Item The stream.
   --  @return Their tags in the order of the presentation, separated by commas.
   function Languages (Item : Stream) return String;

   --  Choose a quality for the segments not loaded yet.
   --  @param Item The stream.
   --  @param Number Its place in Qualities; 0 lets the quality change by itself again.
   procedure Choose (Item : in out Stream; Number : Natural);

   --  How the stream is doing.
   --  @param Item The stream.
   --  @return Its state.
   function State (Item : Stream) return Stream_State;

   --  The oldest event not taken yet. At most 64 are kept, the newest.
   --  @param Item The stream.
   --  @param Result The event.
   --  @param Found Whether there was one.
   procedure Take_Event (Item : in out Stream; Result : out Event; Found : out Boolean);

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

end Videolib.Network.Streams;
