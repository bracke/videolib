--  Writes the two formats that hold nothing but pictures: IVF for VP8 and VP9, and YUV4MPEG2 for uncompressed ones.
package Videolib.Internal.Muxing.Simple is

   type IVF_Muxer is limited new Muxer with private;

   --  Whether an IVF file takes a track.
   function IVF_Support (Track : Stream) return Status_Code;

   overriding procedure Start
     (Item   : in out IVF_Muxer;
      Target : in out Videolib.Outputs.Output;
      About  : Movie;
      Tracks : Stream_Vectors.Vector;
      Status : out Status_Code);

   overriding procedure Put
     (Item   : in out IVF_Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Finish
     (Item : in out IVF_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code);

   type Y4M_Muxer is limited new Muxer with private;

   --  Whether a YUV4MPEG2 file takes a track.
   function Y4M_Support (Track : Stream) return Status_Code;

   overriding procedure Start
     (Item   : in out Y4M_Muxer;
      Target : in out Videolib.Outputs.Output;
      About  : Movie;
      Tracks : Stream_Vectors.Vector;
      Status : out Status_Code);

   overriding procedure Put
     (Item   : in out Y4M_Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Finish
     (Item : in out Y4M_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code);

   --  GIF files: the header and logical screen of the track, its packets, which are whole blocks, and a trailer.
   --  How long a picture is shown stands in the packets.
   type GIF_Muxer is limited new Muxer with private;

   --  Whether a GIF file takes a track.
   function GIF_Support (Track : Stream) return Status_Code;

   overriding procedure Start
     (Item   : in out GIF_Muxer;
      Target : in out Videolib.Outputs.Output;
      About  : Movie;
      Tracks : Stream_Vectors.Vector;
      Status : out Status_Code);

   overriding procedure Put
     (Item   : in out GIF_Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Finish
     (Item : in out GIF_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code);

private

   type GIF_Muxer is limited new Muxer with null record;

   type IVF_Muxer is limited new Muxer with record
      Tracks : Stream_Vectors.Vector;
      Base   : Videolib.Timestamps.Time_Base := (1, 1_000);
      Count  : Natural_64 := 0;
   end record;

   --  @field Picture The one written last, which is written again where one is missing.
   type Y4M_Muxer is limited new Muxer with record
      Tracks  : Stream_Vectors.Vector;
      Period  : Videolib.Timestamps.Time_Base := (1, 25);
      Count   : Tick := 0;
      Picture : Byte_Lists.Byte_List;
   end record;

end Videolib.Internal.Muxing.Simple;
