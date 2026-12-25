with Videolib.Pixel_Formats;

--  @summary
--  Uncompressed video: copies each packet's rows into a native frame after checking its exact size.
--  @description
--  A packet must hold exactly one picture: Height rows of the source row size, each padded to
--  Raw_Row_Alignment, planes in order (Cr first when Raw_Swap_Chroma). A packet of any other size is
--  Malformed; no picture is made from a short packet. Bottom-up sources are flipped so frames are top-down.
package Videolib.Internal.Codecs.Raw is

   type Raw_Decoder is new Codec_Decoder with record
      Width, Height : Natural := 0;
      Format        : Videolib.Pixel_Formats.Pixel_Format := Videolib.Pixel_Formats.Gray_8;
      Depth         : Positive := 8;
      Alignment     : Positive := 1;
      Bottom_Up     : Boolean := False;
      Swap_Chroma   : Boolean := False;
      Source        : Videolib.Pixel_Formats.Frame_Layout;
      Track         : Videolib.Tracks.Track_Info;
   end record;

   overriding procedure Configure
     (Codec  : in out Raw_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out Raw_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out Raw_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out Raw_Decoder; Env : in out Environment);

   overriding procedure Close (Codec : in out Raw_Decoder);

   --  The source layout of one raw picture: planes contiguous, rows padded to Alignment.
   procedure Source_Layout
     (Format    : Videolib.Pixel_Formats.Pixel_Format;
      Width     : Natural;
      Height    : Natural;
      Depth     : Positive;
      Alignment : Positive;
      Layout    : out Videolib.Pixel_Formats.Frame_Layout;
      Status    : out Status_Code);

end Videolib.Internal.Codecs.Raw;
