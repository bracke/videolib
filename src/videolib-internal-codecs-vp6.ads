with Videolib.Tracks;
with Videolib.Internal.Codecs.VP6_Streams;

--  @summary
--  The decoder of VP6, with and without alpha.
--  @description
--  Every packet is one picture; an empty one shows the picture before again. In Flash video the track's private data
--  is one byte: how much narrower (high four bits) and lower the picture is than its macroblocks. A packet with alpha
--  begins with the length of the part without it, in three bytes. Streams of other files are stored upside down.
package Videolib.Internal.Codecs.VP6 is

   type VP6_Decoder is new Codec_Decoder with private;

   overriding procedure Configure
     (Codec  : in out VP6_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out VP6_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out VP6_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out VP6_Decoder; Env : in out Environment);

   overriding procedure Close (Codec : in out VP6_Decoder);

private

   type VP6_Decoder is new Codec_Decoder with record
      Track     : Videolib.Tracks.Track_Info;
      Account   : Memory_Budget.Account;
      Has_Alpha : Boolean := False;
      Turned    : Boolean := False;
      Colours   : VP6_Streams.Stream;
      Alpha     : VP6_Streams.Stream;
   end record;

end Videolib.Internal.Codecs.VP6;
