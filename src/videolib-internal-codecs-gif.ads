with Giflib.Decoding;
with Giflib.Streams;

--  @summary
--  GIF animation frames composed by giflib.
--  @description
--  The track's codec private data holds the GIF header, logical screen descriptor and global colour table;
--  each packet holds one image and the extension blocks before it (Videolib.Internal.Containers.GIF). The
--  decoder keeps one giflib decoder in Composited_RGBA mode reading from a feed: the private data first, then
--  every packet in order. giflib applies palettes, interlacing, transparency and disposal, so each output
--  frame is the whole logical screen after the image is drawn and before its disposal (GIF89a section 23),
--  as straight RGBA_32. The canvas starts as the background colour when the global colour table holds the
--  background index, opaque; otherwise transparent black. Disposal 2 restores the image's rectangle to that
--  same colour.
--
--  giflib reads its input exactly and never ahead, so each packet is consumed completely by its image. Before
--  the first frame, and again after Reset, the canvas is fresh: the next packet must be a sync point. giflib's
--  working storage (canvas, restore snapshot, indexed frame and LZW tables) is bounded by its limits, which
--  are set from the session limits; their total is reserved from the session account while the decoder
--  exists. Cancellation and the deadline are checked between giflib calls; a single image's decode is
--  bounded by the packet size but not interrupted.
package Videolib.Internal.Codecs.GIF is

   --  Bytes on the heap.
   type Bytes_Access is access Giflib.Streams.Byte_Array;

   --  giflib's input: bytes supplied by the decoder, read in order.
   --  @field Data The buffered bytes (Data (First .. Last) are unread).
   --  @field First The next unread byte.
   --  @field Last The last buffered byte.
   --  @field Consumed The bytes read since the feed was opened.
   --  @field Charged The bytes charged for Data.
   type Feed_Source is limited new Giflib.Streams.Source with record
      Data     : Bytes_Access := null;
      First    : Positive := 1;
      Last     : Natural := 0;
      Consumed : Giflib.Source_Offset := 0;
      Charged  : Byte_Count := 0;
   end record;

   --  Copy up to Buffer'Length unread bytes; End_Of_Input when none is left.
   --  @param Object The feed.
   --  @param Buffer The destination.
   --  @return The count copied.
   overriding function Read
     (Object : in out Feed_Source;
      Buffer : out Giflib.Streams.Byte_Array) return Giflib.Streams.Source_Result;

   --  The bytes read so far.
   --  @param Object The feed.
   --  @return The offset.
   overriding function Offset (Object : Feed_Source) return Giflib.Source_Offset;

   --  Skip up to Count unread bytes.
   --  @param Object The feed.
   --  @param Count The bytes to skip.
   --  @return The count skipped.
   overriding function Skip
     (Object : in out Feed_Source;
      Count  : Giflib.Byte_Count) return Giflib.Streams.Source_Result;

   --  A feed on the heap, so that giflib's decoder can designate it.
   type Feed_Access is access Feed_Source;

   --  A giflib decoder on the heap.
   type Decoder_Access is access Giflib.Decoding.Decoder;

   --  The GIF decoder.
   --  @field Width The logical screen width.
   --  @field Height The logical screen height.
   --  @field Prefix The codec private data.
   --  @field Feed giflib's input.
   --  @field Session The giflib decoder, or null.
   --  @field Fresh Whether the canvas is fresh, so that the next packet must be a sync point.
   --  @field Canvas giflib's output buffer.
   --  @field Reserved The bytes reserved for giflib's working storage and Canvas.
   --  @field Account The account Reserved is charged to.
   --  @field Track The track.
   type GIF_Decoder is new Codec_Decoder with record
      Width, Height : Natural := 0;
      Prefix        : Videolib.Tracks.Byte_Vectors.Vector;
      Feed          : Feed_Access := null;
      Session       : Decoder_Access := null;
      Fresh         : Boolean := True;
      Canvas        : Bytes_Access := null;
      Reserved      : Byte_Count := 0;
      Account       : Videolib.Internal.Memory_Budget.Account;
      Track         : Videolib.Tracks.Track_Info;
   end record;

   --  Accept a GIF track whose private data holds a valid header and logical screen within the limits.
   --  @param Codec The decoder.
   --  @param Track The track.
   --  @param Env The environment.
   --  @param Status Ok, Malformed, Over_Limit or Out_Of_Memory.
   overriding procedure Configure
     (Codec  : in out GIF_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code);

   --  Decode one image and emit the composed canvas.
   --  @param Codec The decoder.
   --  @param Item The packet.
   --  @param Env The environment.
   --  @param Sink Where the frame goes.
   --  @param Status Ok, Malformed, Truncated, Over_Limit, Out_Of_Memory, Unsupported_Feature, Cancelled or
   --  Timed_Out.
   overriding procedure Decode
     (Codec  : in out GIF_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   --  Nothing is delayed.
   --  @param Codec The decoder.
   --  @param Env The environment.
   --  @param Sink Unused.
   --  @param Status Ok.
   overriding procedure Flush
     (Codec  : in out GIF_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   --  Discard the canvas: the next packet must be a sync point.
   --  @param Codec The decoder.
   --  @param Env The environment.
   overriding procedure Reset (Codec : in out GIF_Decoder; Env : in out Environment);

   --  Release giflib and every reservation.
   --  @param Codec The decoder.
   overriding procedure Close (Codec : in out GIF_Decoder);

end Videolib.Internal.Codecs.GIF;
