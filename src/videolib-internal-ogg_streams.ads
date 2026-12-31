with Ada.Containers.Vectors;
with Interfaces;
with Audiolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Limits;
with Videolib.Tracks;
with Videolib.Internal.Buffers;

--  @summary
--  What the streams of an Ogg file carry: their headers, and what a position on a page means for each.
--  @description
--  Theora specification appendix A, Vorbis I appendix A, RFC 7845 (Opus), RFC 9639 section 10.1 (FLAC), the Speex
--  manual, and the mapping of VP8 that the WebM project's tools write.
--  All times are counted in units of a stream: pictures for video, samples for sound.
package Videolib.Internal.Ogg_Streams is

   use Interfaces;

   --  @enum Skeleton Descriptions of the other streams.
   --  @enum Unknown Anything else; it is listed as a track that is not supported.
   type Stream_Kind is (Unknown, Skeleton, Theora, VP8, Vorbis, Opus, FLAC, Speex);
   subtype Played_Kind is Stream_Kind range Theora .. Speex;
   subtype Video_Kind is Stream_Kind range Theora .. VP8;
   subtype Sound_Kind is Stream_Kind range Vorbis .. Speex;

   package Packet_Lists is new Ada.Containers.Vectors (Positive, Buffers.Shared_Buffer, Buffers."=");

   type Decoder_Access is access Audiolib.Decoders.Decoder;

   --  @field Wanted How many more header packets come.
   --  @field Headers Those that came.
   --  @field Total Their bytes.
   --  @field Track What it is as a track, without its number; Codec_Private holds the headers.
   --  @field Decoder Of sound: it tells the lengths of packets.
   --  @field Shift, Revised For Theora: the bits of a position that count pictures since the key picture, and whether
   --  positions count the picture itself.
   type Stream is record
      Kind     : Stream_Kind := Unknown;
      Wanted   : Natural := 0;
      Headers  : Packet_Lists.Vector;
      Total    : Byte_Count := 0;
      Track    : Videolib.Tracks.Track_Info;
      Decoder  : Decoder_Access;
      Shift    : Natural range 0 .. 31 := 0;
      Revised  : Boolean := True;
   end record;

   --  Take the first packet of a stream.
   --  @param Item The stream.
   --  @param Packet The packet; not null.
   --  @param Diagnostics As for Take_Header, when no other header follows.
   procedure Begin_Stream
     (Item        : in out Stream;
      Packet      : Buffers.Shared_Buffer;
      Diagnostics : in out Videolib.Diagnostics.Diagnostic_List);

   --  Take a further header packet; after the last one Track is complete.
   --  @param Item The stream; Wanted is positive.
   --  @param Packet The packet; not null.
   --  @param Bounds The limits.
   --  @param Diagnostics What is wrong with them is added; Track.Support then tells the status.
   procedure Take_Header
     (Item        : in out Stream;
      Packet      : Buffers.Shared_Buffer;
      Bounds      : Videolib.Limits.Limit_Set;
      Diagnostics : in out Videolib.Diagnostics.Diagnostic_List)
     with Pre => Item.Wanted > 0;

   procedure Free (Item : in out Stream);

   --  The packet with the comments of a stream, and where they begin in it.
   --  @param Item The stream, with its headers.
   --  @param Packet The packet; null when there is none.
   --  @param First The index of the first byte.
   procedure Find_Comments (Item : Stream; Packet : out Buffers.Shared_Buffer; First : out Byte_Offset);

   ---------------------------------------------------------------------------------------------------------------

   --  Whether a packet is one of the headers, come again among the pictures or sounds.
   function Is_Header (Item : Stream; Data : Byte_Array) return Boolean;

   --  How long a packet is; for Vorbis half of its block, see Audiolib.Decoders.Packet_Frames.
   function Length (Item : Stream; Data : Byte_Array) return Natural;

   function Is_Key (Item : Stream; Data : Byte_Array) return Boolean;

   --  The end of the last packet of a page.
   --  @param Granule The page's position; not negative.
   function End_Of (Item : Stream; Granule : Integer_64) return Integer_64 with Pre => Granule >= 0;

   --  The number of the key picture that the last picture of a page is decoded from.
   --  @param Granule The page's position; not negative.
   function Key_Of (Item : Stream; Granule : Integer_64) return Integer_64
     with Pre => Granule >= 0 and then Item.Kind in Video_Kind;

   --  How much sound is to be decoded before a time to be right there.
   function Lead (Item : Stream) return Integer_64;

end Videolib.Internal.Ogg_Streams;
