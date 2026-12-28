with Videolib.Colour;
with Videolib.Internal.Codecs.MPEG2_Tables;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Headers;

--  @summary
--  The sequence and picture headers of MPEG-1 and MPEG-2 video.
package Videolib.Internal.Codecs.MPEG2_Headers is

   subtype Fault_Report is MPEG4_Headers.Fault_Report;

   --  Weighting matrices in raster order (Table 7-5): intra and inter for luma, then for the chroma of 4:2:2.
   subtype Matrix_Number is Natural range 0 .. 3;
   type Matrix_Set is array (Matrix_Number) of MPEG2_Tables.Weight_Matrix;
   Default_Matrices : constant Matrix_Set :=
     [0 | 2 => MPEG2_Tables.Default_Intra, 1 | 3 => MPEG2_Tables.Default_Inter];

   --  What holds for the pictures of a sequence. Extended: the stream is MPEG-2. Rate_Numerator is 0 if the picture
   --  rate is not known.
   type Sequence is record
      Known            : Boolean := False;
      Extended         : Boolean := False;
      Width, Height    : Natural := 0;
      Aspect_Code      : Natural range 0 .. 15 := 0;
      Rate_Numerator   : Natural := 0;
      Rate_Denominator : Positive := 1;
      Progressive      : Boolean := True;
      Half_Chroma      : Boolean := False;
      Low_Delay        : Boolean := False;
      Display_Width    : Natural := 0;
      Display_Height   : Natural := 0;
      Colour           : Videolib.Colour.Colour_Description;
      Matrices         : Matrix_Set := Default_Matrices;
   end record;

   --  DC_Only: the D pictures of MPEG-1.
   type Picture_Kind is (Intra, Predicted, Bidirectional, DC_Only);
   type Picture_Structure is (Top_Field, Bottom_Field, Whole_Frame);

   --  f_code by direction (0 is forward) and component (0 is horizontal); 15 if there are no such vectors.
   type Code_Pair is array (Natural range 0 .. 1) of Natural range 0 .. 15;
   type Code_Set is array (Natural range 0 .. 1) of Code_Pair;
   type Direction_Flags is array (Natural range 0 .. 1) of Boolean;

   type Picture_Header is record
      Kind               : Picture_Kind := Intra;
      Extended           : Boolean := False;
      Full_Sample        : Direction_Flags := [others => False];
      Codes              : Code_Set := [others => [others => 15]];
      DC_Precision       : Natural range 0 .. 3 := 0;
      Structure          : Picture_Structure := Whole_Frame;
      Top_First          : Boolean := False;
      Frame_Only         : Boolean := True;
      Concealment        : Boolean := False;
      Other_Scale        : Boolean := False;
      Other_Coefficients : Boolean := False;
      Other_Scan         : Boolean := False;
      Repeat_First       : Boolean := False;
      Progressive        : Boolean := True;
   end record;

   --  Each reads what follows the start code.
   procedure Read_Sequence (S : in out MPEG4_Bits.Bit_Source; Item : out Sequence; Report : out Fault_Report);

   procedure Read_Group (S : in out MPEG4_Bits.Bit_Source; Closed : out Boolean);

   procedure Read_Picture (S : in out MPEG4_Bits.Bit_Source; Item : out Picture_Header; Report : out Fault_Report);

   --  An extension of the sequence or, once After_Picture, of the picture.
   procedure Read_Extension
     (S             : in out MPEG4_Bits.Bit_Source;
      Item          : in out Sequence;
      Picture       : in out Picture_Header;
      After_Picture : Boolean;
      Report        : out Fault_Report);

   --  The width and height of a sample relative to each other, reduced; 0 if not known.
   procedure Sample_Aspect (Item : Sequence; Width, Height : out Natural);

   --  How long a frame is shown, in fields; those of a progressive sequence show a frame as two.
   function Shown_Fields (Item : Sequence; Picture : Picture_Header) return Positive is
     (if not Picture.Repeat_First or else not Picture.Extended then 2
      elsif not Item.Progressive then 3
      elsif Picture.Top_First then 6
      else 4);

end Videolib.Internal.Codecs.MPEG2_Headers;
