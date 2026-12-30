with Videolib.Feeds;

--  @summary
--  The demultiplexer over a caller's packet feed.
package Videolib.Internal.Containers.Feeds is

   type Feed_Access is access all Videolib.Feeds.Packet_Feed'Class;

   type Feed_Demuxer is new Demuxer with record
      Feed   : Feed_Access := null;
      Tracks : Videolib.Metadata.Media_Info;
   end record;

   overriding procedure Open
     (D : in out Feed_Demuxer; Env : in out Environment; Info : out Videolib.Metadata.Media_Info;
      Status : out Status_Code);

   overriding procedure Next_Packet
     (D : in out Feed_Demuxer; Env : in out Environment; Item : out Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Seek
     (D : in out Feed_Demuxer; Env : in out Environment; Track : Track_Id; Target : Tick; Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp; Status : out Status_Code);

   overriding procedure Close (D : in out Feed_Demuxer);

end Videolib.Internal.Containers.Feeds;
