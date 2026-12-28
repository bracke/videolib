--  @summary
--  A small font made by formula, for tests that draw text.
--  @description
--  Every letter is a plain shape whose size follows from its character, so that no font of others has to be kept.
--  The file is a complete TrueType font which other programs can use too: tools/bin/make_subtitle_samples has libass
--  draw with it.
package Videolib_Fixtures.Fonts is

   --  The name of the font's family.
   Family : constant String := "VideolibShapes";

   --  Units to the em; the ascent is 800 of them and the descent 200.
   Em : constant := 1000;

   --  The font file: ASCII, some Hebrew, Arabic and Japanese letters.
   --  @param Bold Whether it is the bold face of the family, whose letters are wider.
   --  @return The bytes.
   function Font (Bold : Boolean := False) return Byte_Array;

   --  How far a character moves the pen on.
   --  @param Code The character.
   --  @param Bold Whether in the bold face.
   --  @return Units; 0 when the font lacks it.
   function Advance (Code : Natural; Bold : Boolean := False) return Natural;

end Videolib_Fixtures.Fonts;
