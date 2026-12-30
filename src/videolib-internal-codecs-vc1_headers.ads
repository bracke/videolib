with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Headers;

--  @summary
--  The sequence, entry point and picture headers of VC-1 (SMPTE ST 421), which Windows Media Video 9 uses too.
package Videolib.Internal.Codecs.VC1_Headers is

   subtype Fault_Report is MPEG4_Headers.Fault_Report;

   type Profile_Kind is (Simple, Main, Advanced);

   --  How the quantizer is chosen (QUANTIZER).
   type Quantizer_Choice is (Implicit, By_Picture, Always_Non_Uniform, Always_Uniform);

   --  What holds for the pictures of a sequence: the sequence header and, in the advanced profile, the latest entry
   --  point header. Rate_Numerator is 0 if the picture rate is not known; an aspect of 0 : 0 is not stated.
   --  First_Version, Old_Transform and Old_Intra mark files of the encoders from before the standard: other rules
   --  for the pattern of a block's parts, the transform of WMV 8, and pictures that may use the intra coding of WMV 8.
   type Sequence is record
      Known              : Boolean := False;
      Entry_Known        : Boolean := False;
      Profile            : Profile_Kind := Main;
      Max_Width          : Natural := 0;
      Max_Height         : Natural := 0;
      Width, Height      : Natural := 0;
      Display_Width      : Natural := 0;
      Display_Height     : Natural := 0;
      Aspect_Width       : Natural := 0;
      Aspect_Height      : Natural := 0;
      Rate_Numerator     : Natural := 0;
      Rate_Denominator   : Positive := 1;
      Has_Colour         : Boolean := False;
      Primaries          : Natural := 0;
      Transfer           : Natural := 0;
      Matrix             : Natural := 0;
      Post_Processing    : Boolean := False;
      Pulldown           : Boolean := False;
      Interlaced         : Boolean := False;
      Counter            : Boolean := False;
      Interpolation      : Boolean := False;
      Segmented          : Boolean := False;
      Buckets            : Natural := 0;
      Has_Buckets        : Boolean := False;
      Closed_Entry       : Boolean := False;
      Broken_Link        : Boolean := False;
      Pan_Scan           : Boolean := False;
      Reference_Distance : Boolean := False;
      Loop_Filter        : Boolean := False;
      Fast_Chroma        : Boolean := False;
      Extended_Vectors   : Boolean := False;
      Extended_Changes   : Boolean := False;
      Quantizer_Changes  : Natural range 0 .. 3 := 0;
      Variable_Transform : Boolean := False;
      Overlap            : Boolean := False;
      Quantizer          : Quantizer_Choice := Implicit;
      Luma_Range         : Integer range -1 .. 7 := -1;
      Chroma_Range       : Integer range -1 .. 7 := -1;
      Multiple_Sizes     : Boolean := False;
      Sync_Markers       : Boolean := False;
      Range_Reduction    : Boolean := False;
      Bidirectional      : Natural range 0 .. 7 := 0;
      First_Version      : Boolean := False;
      Old_Transform      : Boolean := False;
      Old_Intra          : Boolean := False;
   end record;

   --  Read the 32 bits of STRUCT_C, which describe a sequence of the simple or main profile (Annex J). Its picture
   --  size comes from the container.
   procedure Read_Structure (S : in out MPEG4_Bits.Bit_Source; Item : out Sequence; Report : out Fault_Report);

   --  Read what follows a sequence header start code: the header of the advanced profile, or what MPEG systems have
   --  there for the others, the size and STRUCT_C (SMPTE RP 227, table 9).
   procedure Read_Sequence (S : in out MPEG4_Bits.Bit_Source; Item : out Sequence; Report : out Fault_Report);

   --  Read what follows an entry point start code. Item changes only if the header is accepted.
   procedure Read_Entry (S : in out MPEG4_Bits.Bit_Source; Item : in out Sequence; Report : out Fault_Report);

   ---------------------------------------------------------------------------------------------------------------
   --  Bitplanes.

   --  One flag for each macroblock in raster order, 0 or 1. Raw: the flags stand in the macroblocks instead.
   type Bitplane is record
      Raw  : Boolean := False;
      Bits : Buffers.Byte_Array_Access;
   end record;

   --  Read a bitplane (8.7). Bits must have room for Columns * Rows flags.
   procedure Read_Bitplane
     (S : in out MPEG4_Bits.Bit_Source; Columns, Rows : Positive; Item : in out Bitplane; Valid : out Boolean)
     with Pre => Buffers."/=" (Item.Bits, null) and then Item.Bits'Length >= Columns * Rows;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures.

   type Picture_Kind is (Intra, Predicted, Bidirectional, Intra_Bidirectional, Skipped);
   type Coding_Mode is (Progressive, Interlaced_Frame, Interlaced_Fields);
   type Vector_Mode is (One_Vector, One_Half, One_Half_Bilinear, Mixed);

   --  Which macroblocks have another quantizer than the picture's: none, those at the stated edges, those with a
   --  flag, or each its own.
   type Quantizer_Scope is (No_Change, At_Edges, By_Flag, By_Value);
   type Edge_Kind is (Left, Top, Right, Bottom);
   type Edge_Set is array (Edge_Kind) of Boolean;

   type Overlap_Condition is (Nowhere, Everywhere, By_Macroblock);

   --  Which of the flags of the macroblocks a header holds.
   type Plane_Use is (Prediction_Flags, Overlap_Flags, Field_Flags, Vector_Flags, Skip_Flags, Direct_Flags,
                      Forward_Flags);
   type Plane_Set is array (Plane_Use) of Bitplane;

   --  Intensity compensation of one reference field or of a frame.
   type Fading is record
      Used  : Boolean := False;
      Scale : Natural range 0 .. 63 := 0;
      Shift : Natural range 0 .. 63 := 0;
   end record;

   --  Fades: of the top and the bottom field; a frame uses the first.
   type Fading_Pair is array (Natural range 0 .. 1) of Fading;

   --  The part of a picture header that both fields share. Kind and Second_Kind differ only for two fields.
   type Frame_Header is record
      Mode             : Coding_Mode := Progressive;
      Kind             : Picture_Kind := Intra;
      Second_Kind      : Picture_Kind := Intra;
      Counter          : Natural range 0 .. 255 := 0;
      Top_First        : Boolean := True;
      Repeat_First     : Boolean := False;
      Repeats          : Natural range 0 .. 3 := 0;
      Rounding         : Boolean := False;
      Fields_Chroma    : Boolean := False;
      Reduced_Range    : Boolean := False;
      Distance         : Natural range 0 .. 16 := 0;
      Fraction_Top     : Natural range 0 .. 7 := 1;
      Fraction_Bottom  : Positive range 1 .. 8 := 2;
   end record;

   --  The part that belongs to a frame or to one field. Quantizer is PQUANT; Half adds one half to it.
   type Coding_Header is record
      Kind               : Picture_Kind := Intra;
      Quantizer_Index    : Natural range 0 .. 31 := 0;
      Quantizer          : Natural range 0 .. 31 := 0;
      Half               : Boolean := False;
      Uniform            : Boolean := True;
      Post_Processing    : Natural range 0 .. 3 := 0;
      Vector_Range       : Natural range 0 .. 3 := 0;
      Wide_Changes       : Boolean := False;
      Tall_Changes       : Boolean := False;
      Resolution         : Natural range 0 .. 3 := 0;
      Vectors            : Vector_Mode := One_Vector;
      Four_Vectors       : Boolean := False;
      Fades              : Fading_Pair;
      Two_References     : Boolean := False;
      Second_Reference   : Boolean := False;
      Mode_Table         : Natural range 0 .. 7 := 0;
      Vector_Table       : Natural range 0 .. 7 := 0;
      Pattern_Table      : Natural range 0 .. 7 := 0;
      Two_Vector_Table   : Natural range 0 .. 3 := 0;
      Four_Vector_Table  : Natural range 0 .. 3 := 0;
      Scope              : Quantizer_Scope := No_Change;
      Edges              : Edge_Set := [others => False];
      Other_Quantizer    : Natural range 0 .. 31 := 0;
      Transform_Fixed    : Boolean := True;
      Transform          : Natural range 0 .. 3 := 0;
      Overlap            : Overlap_Condition := Nowhere;
      Inter_Set          : Natural range 0 .. 2 := 0;
      Intra_Set          : Natural range 0 .. 2 := 0;
      Other_DC_Table     : Boolean := False;
      Old_Intra          : Boolean := False;
   end record;

   --  Read the part both fields share, and for a frame the part of its coding too. Fields: Coding stays as it was,
   --  and Read_Field must follow. Columns and Rows count the macroblocks of the whole frame.
   procedure Read_Picture
     (S : in out MPEG4_Bits.Bit_Source; Stream : Sequence; Columns, Rows : Positive; Frame : out Frame_Header;
      Coding : in out Coding_Header; Planes : in out Plane_Set; Report : out Fault_Report);

   --  Read the start of the part both fields share: Mode, the kinds, and how long the picture is shown.
   procedure Read_Start
     (S : in out MPEG4_Bits.Bit_Source; Stream : Sequence; Frame : out Frame_Header; Valid : out Boolean);

   --  Read the header of one field. Rows counts the macroblocks of the field.
   procedure Read_Field
     (S : in out MPEG4_Bits.Bit_Source; Stream : Sequence; Kind : Picture_Kind; Columns, Rows : Positive;
      Coding : out Coding_Header; Planes : in out Plane_Set; Report : out Fault_Report);

end Videolib.Internal.Codecs.VC1_Headers;
