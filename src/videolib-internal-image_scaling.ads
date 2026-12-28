--  @summary
--  Scaling of 16-bit RGBA pictures.
--  @description
--  Each axis is scaled on its own: by the average over the source interval that an output pixel covers where the
--  axis shrinks, and by linear interpolation between pixel centres, edges repeated, where it grows. Colour is
--  weighted by alpha. This is what Imagelib.Scale does in 8 bits.
package Videolib.Internal.Image_Scaling is

   --  Scale Source to Target. Both hold rows of R, G, B, A in 16-bit little-endian values without padding.
   procedure Scale
     (Source                     : Byte_Array;
      Source_Width, Source_Height : Positive;
      Target                     : out Byte_Array;
      Target_Width, Target_Height : Positive)
     with Pre => Source'Length = Byte_Count (Source_Width) * Byte_Count (Source_Height) * 8
                 and then Target'Length = Byte_Count (Target_Width) * Byte_Count (Target_Height) * 8;

end Videolib.Internal.Image_Scaling;
