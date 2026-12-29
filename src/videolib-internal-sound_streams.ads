--  @summary
--  What a DTS, TrueHD or MLP stream sounds like, by its first frame.
--  @description
--  Containers often describe only a part of such a stream, or something else; its frames tell the rate and the
--  channels that are heard. audiolib reads them.
package Videolib.Internal.Sound_Streams is

   --  Read a frame.
   --  @param Codec DTS, TrueHD or MLP.
   --  @param Frame A whole frame with its extensions, or an access unit with a major sync; more may follow.
   --  @param Rate Samples per second; 0 when the bytes are no frame that can be decoded.
   --  @param Channels The channels that audiolib delivers under its default limits; 0 in the same case.
   procedure Learn (Codec : Codec_Id; Frame : Byte_Array; Rate, Channels : out Natural)
     with Pre => Codec in DTS | TrueHD | MLP;

end Videolib.Internal.Sound_Streams;
