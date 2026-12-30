with Videolib.Tracks;

--  @summary
--  The decoder of VC-3, which Avid's DNxHD and DNxHR are.
--  @description
--  SMPTE ST 2019-1: 4:2:2, 4:2:0, 4:4:4 and RGB pictures of 8, 10 and 12 bits, progressive, as two fields or with
--  macroblocks of both kinds, with constant or variable size, with transparency (coded like luma or exactly). Rows of
--  macroblocks are decoded in parallel when a pool is given.
package Videolib.Internal.Codecs.VC3 is

   type VC3_Decoder is new Codec_Decoder with private;

   overriding procedure Configure
     (Codec  : in out VC3_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out VC3_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out VC3_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out VC3_Decoder; Env : in out Environment);

   overriding procedure Close (Codec : in out VC3_Decoder);

   overriding function Uses_Workers (Codec : VC3_Decoder) return Boolean is (True);

private

   type VC3_Decoder is new Codec_Decoder with record
      Track      : Videolib.Tracks.Track_Info;
      Configured : Boolean := False;
   end record;

end Videolib.Internal.Codecs.VC3;
