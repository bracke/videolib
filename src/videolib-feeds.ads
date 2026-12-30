with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Timestamps;

package Videolib.Feeds is

   --  @summary
   --  Packets supplied by the caller in place of a container.
   --  @description
   --  A Packet_Feed describes media and delivers its compressed packets. Videolib.Readers.Open_Feed reads it like a
   --  file, so that everything above a reader, such as decoding, seeking and playback, works with it. It is meant for
   --  media that is not one stream of bytes: segments that are fetched one after the other, or packets that arrive
   --  from a network, as Videolib.Network.Streams and Videolib.Network.RTSP_Streams do.
   --
   --  When the coding of a track changes, the first packet that needs it carries the new Codec_Private as its side
   --  data with the identifier Videolib.Packets.New_Headers, and is one where decoding can start.
   --
   --  A feed is used by one task at a time, which with an asynchronous session is the session's own. Its operations
   --  must not call the reader that uses it, and must end within a bounded time: with nothing to deliver yet,
   --  Next_Packet answers Need_Input.

   --  Which point of random access a feed's seek chooses.
   --  @enum At_Or_Before The last one at or before the time.
   --  @enum At_Or_After The first one at or after the time.
   type Sync_Choice is (At_Or_Before, At_Or_After);

   --  Caller code that delivers packets.
   type Packet_Feed is limited interface;

   --  Describe the media. Called once, when a reader opens.
   --  @param Feed The feed.
   --  @param Info The tracks and what else is known. Container names how the packets were stored, and Seekable
   --  whether Seek works. A track's Support is found by the reader.
   --  @param Status Ok; Need_Input when it is not known yet; or a failure.
   procedure Describe
     (Feed   : in out Packet_Feed;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code) is abstract;

   --  The next packet of any track, in decode order.
   --  @param Feed The feed.
   --  @param Packet The packet when Status is Ok; its Track is one of those described.
   --  @param Status Ok; End_Of_Stream after the last one; Need_Input when more may come later; or a failure.
   procedure Next_Packet
     (Feed   : in out Packet_Feed;
      Packet : out Videolib.Packets.Packet;
      Status : out Status_Code) is abstract;

   --  Go to a point of random access.
   --  @param Feed The feed.
   --  @param Track The track whose points count.
   --  @param Target The time in the track's time base.
   --  @param Choice Which point.
   --  @param Landed The time of the point, in the track's time base; may be unknown.
   --  @param Status Ok; End_Of_Stream when no such point follows; Not_Seekable; or a failure.
   procedure Seek
     (Feed   : in out Packet_Feed;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code) is abstract;

end Videolib.Feeds;
