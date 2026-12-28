with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Samples;
with Videolib.Internal.Codecs.MPEG4_Tables;

--  @summary
--  Coefficient blocks of MPEG-4 Part 2 and H.263: run and level codes with their escapes, and the two inverse
--  quantizations.
package Videolib.Internal.Codecs.MPEG4_Texture is

   use MPEG4_Bits;
   use MPEG4_Tables;

   --  Quantized levels in raster order, not beyond what the inverse quantization needs to know.
   subtype Level is Integer range -4_096 .. 4_095;
   type Level_Block is array (Block_Position) of Level;

   function Confined (Value : Integer) return Level is
     (Integer'Max (Level'First, Integer'Min (Level'Last, Value)));

   --  Look a symbol up: Bits is the length of the table's index. Valid is cleared for a code that does not exist
   --  and kept otherwise.
   procedure Read_Symbol
     (S : in out Bit_Source; Table : Symbol_Lookup; Bits : Positive; Symbol : out Natural; Valid : in out Boolean);

   --  How a level that has no code of its own is written: with the three escapes of MPEG-4, with the marked fixed
   --  lengths of its reversible codes, with the 15 bits of H.263, or with the 7 or 11 bit levels of Sorenson.
   --  Microsoft has the 15 bits in its first version and then three escapes with other codes than MPEG-4, of which the
   --  one that raises the run does so by one more in the predicted blocks of version 3.
   type Escape_Style is (Three_Ways, Reversible, Plain, Sized, Short, Swapped, Swapped_Longer);

   --  Read events from scan position First on until the last one. Levels are added to a cleared Block.
   --  A Plain level of -128 announces one of 11 bits (H.263 Annex T).
   procedure Read_Events
     (S     : in out Bit_Source;
      Table : Event_Table;
      Style : Escape_Style;
      Scan  : Scan_Table;
      First : Block_Position;
      Block : in out Level_Block;
      Valid : in out Boolean);

   --  Inverse quantization, method 2 of MPEG-4 and that of H.263. For an intra block DC_Scale multiplies the first
   --  level, for others it is 0.
   procedure Scale_H263
     (Block : Level_Block; Q : Quantizer; DC_Scale : Natural; Result : out MPEG4_Samples.Coefficient_Block);

   --  Method 1, with weights and mismatch control.
   procedure Scale_MPEG
     (Block    : Level_Block;
      Q        : Quantizer;
      Matrix   : Weight_Matrix;
      DC_Scale : Natural;
      Result   : out MPEG4_Samples.Coefficient_Block);

end Videolib.Internal.Codecs.MPEG4_Texture;
