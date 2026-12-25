with Jpeglib.Encoding;

--  @summary
--  JPEG pictures for MJPEG fixtures, encoded by jpeglib.
--  @description
--  Pictures show the fixture patterns: Sample planes 1, 2 and 3 as R, G and B (colour), plane 1 (gray), or
--  Deep_Sample at 12 bits as Y, Cb and Cr (12-bit). The encoder uses the standard Annex K Huffman tables,
--  except for 12-bit pictures, whose tables are optimised (Annex K has no codes for 12-bit coefficients).
package Videolib_Fixtures.JPEG is

   --  What a picture holds.
   --  @enum Colour_Picture RGB pattern encoded as YCbCr with the chosen subsampling.
   --  @enum Gray_Picture One component.
   --  @enum Twelve_Bit_Picture 12-bit Y, Cb and Cr, unsubsampled.
   type Picture_Kind is (Colour_Picture, Gray_Picture, Twelve_Bit_Picture);

   --  Encode a pattern picture.
   --  @param Width The width.
   --  @param Height The height.
   --  @param Frame The pattern frame number.
   --  @param Kind What the picture holds.
   --  @param Subsampling The chroma subsampling of a colour picture.
   --  @param Progressive Whether to use a progressive scan script.
   --  @param Quality The quality factor.
   --  @param Kind_Of_Pattern The pattern.
   --  @return The JPEG stream.
   function Picture
     (Width, Height   : Positive;
      Frame           : Natural;
      Kind            : Picture_Kind := Colour_Picture;
      Subsampling     : Jpeglib.Encoding.Chroma_Subsampling := Jpeglib.Encoding.Subsampling_420;
      Progressive     : Boolean := False;
      Quality         : Positive := 90;
      Kind_Of_Pattern : Pattern := Gradient) return Byte_Array;

   --  The picture with every DHT segment before its first scan removed.
   --  @param Picture A JPEG stream.
   --  @return The stream without those segments.
   function Without_Tables (Picture : Byte_Array) return Byte_Array;

   --  The picture with an AVI1 APP0 segment right after SOI.
   --  @param Picture A JPEG stream.
   --  @param Polarity The polarity byte (0 progressive frame, 1 or 2 a field pair).
   --  @return The stream with the segment.
   function With_AVI1 (Picture : Byte_Array; Polarity : Natural) return Byte_Array;

end Videolib_Fixtures.JPEG;
