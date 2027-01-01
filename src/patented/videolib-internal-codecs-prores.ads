with Videolib.Tracks;

--  @summary
--  The decoder of Apple ProRes 422 and 4444.
--  @description
--  SMPTE RDD 36: pictures of 4:2:2 and 4:4:4 samples, progressive or two fields, with or without transparency.
--  4:2:2 gives 10 bits, 4:4:4 gives 12 bits, and pictures with 16 bits of transparency give 16 bits, so that it stays
--  exact. Rows of macroblocks are decoded in parallel when a pool is given.
package Videolib.Internal.Codecs.ProRes is

   type ProRes_Decoder is new Codec_Decoder with private;

   overriding procedure Configure
     (Codec  : in out ProRes_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out ProRes_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out ProRes_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out ProRes_Decoder; Env : in out Environment);

   overriding procedure Close (Codec : in out ProRes_Decoder);

   overriding function Uses_Workers (Codec : ProRes_Decoder) return Boolean is (True);

private

   type ProRes_Decoder is new Codec_Decoder with record
      Track      : Videolib.Tracks.Track_Info;
      Configured : Boolean := False;
   end record;

end Videolib.Internal.Codecs.ProRes;
