private package Videolib.Subtitles.Pictures.DVD is

   --  @summary
   --  Subpictures of DVD-Video and HD DVD (VobSub).
   --  @description
   --  There is no public specification: the layout of the units and their
   --  commands was learnt from FFmpeg's decoder (docs/STANDARDS.md); no code was taken.

   --  The colours of a disc.
   type Sixteen is array (Natural range 0 .. 15) of Colour;

   --  What is known beside the units.
   --  @field Wide The canvas width; 0 when unknown.
   --  @field High The canvas height.
   --  @field Known Whether the palette is known; else shades of gray are made up.
   --  @field Shades The disc's sixteen colours.
   type Setup is record
      Wide, High : Natural := 0;
      Known      : Boolean := False;
      Shades     : Sixteen;
   end record;

   --  Read "size:" and "palette:" lines, as an .idx file and Matroska's CodecPrivate have them.
   --  @param Text The lines.
   --  @param Item What they say.
   --  @param Status Ok, or Malformed for a line that cannot be read.
   procedure Read_Setup (Text : String; Item : in out Setup; Status : out Status_Code);

   --  The sixteen colours of an MP4 decoder configuration: 0, Y, Cr, Cb each.
   --  @param Data 64 bytes.
   --  @param Item Gets them.
   procedure Read_YCbCr (Data : Byte_Array; Item : in out Setup)
     with Pre => Data'Length = 64;

   --  The size a unit gives itself.
   --  @param Data The first bytes of a unit, at least 6.
   --  @return The bytes of the unit.
   function Unit_Size (Data : Byte_Array) return Natural
     with Pre => Data'Length >= 6;

   --  Decode one whole unit.
   --  @param B Where the pictures go.
   --  @param Item What is known beside it.
   --  @param Data The unit.
   --  @param Time Its time.
   --  @param Status Ok or a failure.
   procedure Decode
     (B : in out Builder; Item : Setup; Data : Byte_Array; Time : Tick; Status : out Status_Code);

end Videolib.Subtitles.Pictures.DVD;
