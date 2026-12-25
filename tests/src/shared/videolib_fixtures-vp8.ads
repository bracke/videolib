--  @summary
--  Synthetic VP8 streams written from RFC 6386, with their decoded pictures computed independently.
--  @description
--  The writer uses the boolean encoder of RFC 6386 section 7.3 and the frame header and macroblock syntax of
--  sections 9, 13, 16 and 19. Every luma macroblock decodes to one flat value and chroma stays 128: key
--  frame macroblocks use DC_PRED, inter frame macroblocks ZEROMV from a chosen reference, and each carries
--  a single Y2 DC coefficient 8 k (quantiser index 0, so the Y2 DC factor is 8 and every pixel moves by
--  exactly k). The loop filter is off (level 0). The expected pictures follow from those rules alone, not
--  from the decoder under test. Nothing here is a production encoder.
package Videolib_Fixtures.VP8 is

   --  The packet sequences.
   --  @enum References Twelve packets with key frames at 0 and 6: a hidden packet 2 that only refreshes the
   --  altref, packets predicting from last, golden and altref, buffer copies (golden from last, altref from
   --  golden), a golden refresh with sign bias, two and four token partitions (some empty), a packet that
   --  does not refresh last, persistent and frame-local coefficient probability updates, and skipped
   --  macroblocks.
   --  @enum Plain Twelve shown packets, key frames at 0 and 6, every inter packet predicting from last;
   --  packets 2, 5, 8 and 11 do not refresh it (discardable).
   type Sequence_Kind is (References, Plain);

   Sequence_Length : constant := 12;

   subtype Packet_Index is Natural range 0 .. Sequence_Length - 1;

   --  Largest size accepted by the writer.
   Max_Side : constant := 1024;

   --  Whether a packet is a key frame.
   --  @param Kind The sequence.
   --  @param Index The packet.
   --  @return True for a key frame.
   function Is_Key (Kind : Sequence_Kind; Index : Packet_Index) return Boolean;

   --  Whether a packet is shown (show_frame).
   --  @param Kind The sequence.
   --  @param Index The packet.
   --  @return False for the hidden packet.
   function Is_Shown (Kind : Sequence_Kind; Index : Packet_Index) return Boolean;

   --  Whether no later packet predicts from the picture of a packet.
   --  @param Kind The sequence.
   --  @param Index The packet.
   --  @return True when the packet refreshes no reference.
   function Is_Discardable (Kind : Sequence_Kind; Index : Packet_Index) return Boolean;

   --  The bytes of one packet.
   --  @param Kind The sequence.
   --  @param Width The width, 1 to Max_Side.
   --  @param Height The height, 1 to Max_Side.
   --  @param Index The packet.
   --  @param Version The bitstream version written in the frame tag (0 to 7; the decoder accepts 0 to 3).
   --  @return The VP8 frame.
   function Frame
     (Kind : Sequence_Kind; Width, Height : Positive; Index : Packet_Index; Version : Natural := 0) return Byte_Array
     with Pre => Width <= Max_Side and then Height <= Max_Side and then Version <= 7;

   --  Luma values per macroblock: (row, column).
   type Luma_Grid is array (Natural range <>, Natural range <>) of Natural;

   --  The flat luma value of every macroblock of the picture a packet decodes to (hidden packets included).
   --  @param Kind The sequence.
   --  @param Width The width.
   --  @param Height The height.
   --  @param Index The packet.
   --  @return Rows (Height + 15) / 16 by columns (Width + 15) / 16.
   function Macroblock_Luma (Kind : Sequence_Kind; Width, Height : Positive; Index : Packet_Index) return Luma_Grid
     with Pre => Width <= Max_Side and then Height <= Max_Side;

   --  A luma sample of the picture a packet decodes to (hidden packets included); chroma samples are 128.
   --  @param Kind The sequence.
   --  @param Width The width.
   --  @param Height The height.
   --  @param Index The packet.
   --  @param X The column, below Width.
   --  @param Y The row, below Height.
   --  @return The sample.
   function Luma (Kind : Sequence_Kind; Width, Height : Positive; Index : Packet_Index; X, Y : Natural)
      return Natural
     with Pre => Width <= Max_Side and then Height <= Max_Side and then X < Width and then Y < Height;

   --  An IVF file (DKIF version 0, FourCC VP80) holding packets First .. Last, packet I at timestamp
   --  Base + I * Step.
   --  @param Kind The sequence.
   --  @param Width The width.
   --  @param Height The height.
   --  @param Rate The time base denominator (frame rate numerator).
   --  @param Scale The time base numerator.
   --  @param Base The first timestamp.
   --  @param Step The timestamp increment.
   --  @param First The first packet.
   --  @param Last The last packet.
   --  @return The file.
   function IVF_File
     (Kind          : Sequence_Kind;
      Width, Height : Positive;
      Rate          : Positive := 30;
      Scale         : Positive := 1;
      Base          : Interfaces.Unsigned_64 := 0;
      Step          : Interfaces.Unsigned_64 := 1;
      First         : Packet_Index := 0;
      Last          : Packet_Index := Packet_Index'Last) return Byte_Array
     with Pre => Width <= Max_Side and then Height <= Max_Side and then First <= Last;

   --  The presentation time of a packet in the Matroska and WebM files, in milliseconds: I * 1000 / 30
   --  rounded down.
   --  @param Index The packet.
   --  @return The time.
   function Millisecond (Index : Packet_Index) return Natural is ((Index * 1000) / 30);

   --  A Matroska or WebM file with the whole sequence: one Cluster per group of pictures (at the key frames),
   --  SimpleBlocks keyed as in the sequence, and Cues pointing at both Clusters.
   --  @param Kind The sequence.
   --  @param Width The width.
   --  @param Height The height.
   --  @param Doc_Type "webm" or "matroska".
   --  @return The file.
   function Matroska_File (Kind : Sequence_Kind; Width, Height : Positive; Doc_Type : String) return Byte_Array
     with Pre => Width <= Max_Side and then Height <= Max_Side;

end Videolib_Fixtures.VP8;
