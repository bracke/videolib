--  @summary
--  What a DTS or DTS-HD stream sounds like, by its first frame.
--  @description
--  Containers often describe only the core of such a stream, or something else; its frames tell the rate and the
--  channels that are heard. audiolib reads them.
package Videolib.Internal.DTS_Streams is

   --  Read a frame.
   --  @param Frame A whole frame with its extensions; more may follow.
   --  @param Rate Samples per second; 0 when the bytes are no frame that can be decoded.
   --  @param Channels The channels that audiolib delivers under its default limits; 0 in the same case.
   procedure Learn (Frame : Byte_Array; Rate, Channels : out Natural);

end Videolib.Internal.DTS_Streams;
