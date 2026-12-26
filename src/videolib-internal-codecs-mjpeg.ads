private with Videolib.Pixel_Formats;

--  @summary
--  Motion JPEG through jpeglib.
--  @description
--  Each packet is one JPEG picture (ITU-T T.81), decoded by jpeglib's public API. A bounded marker walk
--  checks the picture before jpeglib sees it: SOI first, every segment inside the packet, a frame header
--  before the first scan, one picture per packet. Packets that hold a field pair (an AVI1 APP0 polarity of 1
--  or 2, or a second SOI after the first scan) are refused. A Huffman-coded sequential picture without DHT
--  segments before its first scan gets the T.81 Annex K.3 tables inserted, the MJPEG convention for omitted
--  tables; any other picture without the tables it needs is refused.
--
--  Grayscale and YCbCr pictures whose chroma sampling is 4:4:4, 4:2:2 or 4:2:0 are delivered in their
--  native planar format (8-bit, or 16-bit little-endian for 9 to 12-bit pictures) without colour conversion,
--  marked full-range BT.601 as JFIF defines YCbCr. Other three-component pictures are converted to RGB by
--  jpeglib. CMYK and YCCK pictures, and precisions beyond 12 bits, are refused. Every picture must keep the
--  track's size and the first picture's format.
--
--  jpeglib allocates its own working storage: before each picture that storage's cap is reserved from the
--  session account and passed to jpeglib as its allocation limit, and released afterwards. Cancellation and
--  the deadline are checked by jpeglib's Continue callback while it decodes.
--
--  With helper tasks (Env.Pool) pictures are decoded side by side, one task each. Each goes into a slot of a
--  ring with everything its decode needs and yields; the slots are collected in packet order on the calling
--  task, which alone compares formats, merges diagnostics and emits. The serial path is the same with one slot
--  that is collected at once. The most a picture can need is reserved before it starts, so that pictures under
--  way never compete for memory; without room for that, the ones before it are collected first.
package Videolib.Internal.Codecs.MJPEG is

   --  The MJPEG decoder.
   type MJPEG_Decoder is new Codec_Decoder with private;

   --  Accept a track with a known size within the limits.
   --  @param Codec The decoder.
   --  @param Track The track.
   --  @param Env The environment.
   --  @param Status Ok, Malformed or Over_Limit.
   overriding procedure Configure
     (Codec  : in out MJPEG_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code);

   --  Decode one picture, or start it on a helper and collect the earlier ones whose turn has come.
   --  @param Codec The decoder.
   --  @param Item The packet.
   --  @param Env The environment.
   --  @param Sink Where the frame goes.
   --  @param Status Ok or why a picture was refused: this one, or an earlier one whose turn had come.
   overriding procedure Decode
     (Codec  : in out MJPEG_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   --  Collect every picture under way; the stream goes on.
   --  @param Codec The decoder.
   --  @param Env The environment.
   --  @param Sink Where the frames go.
   --  @param Status Ok or why a picture was refused.
   overriding procedure Catch_Up
     (Codec  : in out MJPEG_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   --  Collect every picture under way.
   --  @param Codec The decoder.
   --  @param Env The environment.
   --  @param Sink Where the frames go.
   --  @param Status Ok or why a picture was refused.
   overriding procedure Flush
     (Codec  : in out MJPEG_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   --  Abandon the pictures under way and forget the output format.
   --  @param Codec The decoder.
   --  @param Env The environment.
   overriding procedure Reset (Codec : in out MJPEG_Decoder; Env : in out Environment);

   --  Abandon the pictures under way and release the slots.
   --  @param Codec The decoder.
   overriding procedure Close (Codec : in out MJPEG_Decoder);

   --  Pictures are decoded side by side.
   --  @param Codec The decoder.
   --  @return True.
   overriding function Uses_Workers (Codec : MJPEG_Decoder) return Boolean is (True);

   --  The T.81 Annex K.3 Huffman tables as one DHT segment, marker included.
   --  @return The 420-byte segment.
   function Default_Huffman_Segment return Byte_Array;

private

   --  The pictures under way.
   type Picture_Ring;
   type Ring_Access is access Picture_Ring;

   --  @field Width The track's width.
   --  @field Height The track's height.
   --  @field Format_Known Whether a picture has fixed the output format.
   --  @field Format The output format.
   --  @field Depth The output bit depth.
   --  @field Track The track.
   --  @field Ring The slots.
   --  @field Pool The helper tasks, or null.
   type MJPEG_Decoder is new Codec_Decoder with record
      Width, Height : Natural := 0;
      Format_Known  : Boolean := False;
      Format        : Videolib.Pixel_Formats.Pixel_Format := Videolib.Pixel_Formats.Gray_8;
      Depth         : Positive := 8;
      Track         : Videolib.Tracks.Track_Info;
      Ring          : Ring_Access := null;
      Pool          : Worker_Pools.Pool_Access := null;
   end record;

end Videolib.Internal.Codecs.MJPEG;
