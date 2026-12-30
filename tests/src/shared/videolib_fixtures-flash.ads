--  Flash video files (Adobe Flash Video File Format Specification 10.1, annex E, and Enhanced RTMP version 2), with
--  Screen Video pictures of known content, and VP6 streams of random data.
package Videolib_Fixtures.Flash is

   Script_Tag  : constant := 18;
   Picture_Tag : constant := 9;
   Sound_Tag   : constant := 8;

   --  The file header with the zero that precedes the first tag.
   function File_Header (Sound, Pictures : Boolean) return Builder;

   --  Add a tag and the size that follows it.
   --  @param File The file.
   --  @param Kind One of the constants above, or another number.
   --  @param Time When, in milliseconds.
   --  @param Content The body.
   procedure Add_Tag (File : in out Builder; Kind : Natural; Time : Natural; Content : Builder);

   --  The body of a picture tag of older files.
   --  @param Codec 2 to 6: Sorenson H.263, Screen Video, VP6, VP6 with alpha, Screen Video 2.
   --  @param Key Whether the picture needs no other.
   --  @param Data The coded picture.
   function Picture (Codec : Natural; Key : Boolean; Data : Byte_Array) return Builder;

   --  The body of a picture tag that names its codec by four letters.
   function Named_Picture (Name : String; Key : Boolean; Data : Byte_Array) return Builder;

   --  The script data onMetaData with numbers.
   --  @param Width, Height, Rate, Seconds What it says of the pictures and the duration.
   function Metadata (Width, Height, Rate, Seconds : Natural) return Builder;

   ------------------------------------------------------------------------------------------------------------
   --  Screen Video 2 by the letter of Adobe's SWF specification: a palette, rows that differ from the key picture,
   --  both kinds of continued compression, and pictures sent in two halves.

   Screen_Width  : constant := 80;
   Screen_Height : constant := 40;
   Screen_Frames : constant := 6;

   --  The file: 100 ms each picture; the first and the fourth are key pictures.
   function Screen_File return Byte_Array;

   --  What picture Frame (from 0) shows: blue, green and red of each pixel, rows from the top.
   function Screen_Pixels (Frame : Natural) return Byte_Array;

   ------------------------------------------------------------------------------------------------------------
   --  VP6: any bits decode to some picture. The numbers were chosen so that the headers do not contradict themselves.

   VP6_Frames : constant := 12;

   --  A file of random pictures, 100 ms each; the first and the eighth are key pictures.
   --  @param Seed Which one.
   function VP6_File (Seed : Natural) return Byte_Array;

end Videolib_Fixtures.Flash;
