with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Pictures;
with Videolib.Internal.Codecs.MPEG4_Tables;

--  @summary
--  The headers of MPEG-4 Part 2 video: video object layer, group and video object plane, and the marks that
--  encoders leave in user data.
package Videolib.Internal.Codecs.MPEG4_Headers is

   --  Why a header was not accepted.
   type Header_Fault is (None, Damaged, Not_Supported);

   subtype Point_Count is Natural range 0 .. 3;

   --  A video object layer. Known is False until one was read.
   type Layer is record
      Known              : Boolean := False;
      Kind               : Natural := 0;
      Control_Known      : Boolean := False;
      Low_Delay          : Boolean := False;
      Aspect_Known       : Boolean := False;
      Aspect_Width       : Positive := 1;
      Aspect_Height      : Positive := 1;
      Resolution         : Positive := 1;
      Increment_Bits     : Positive := 1;
      Width, Height      : Natural := 0;
      Interlaced         : Boolean := False;
      Global_Motion      : Boolean := False;
      Points             : Point_Count := 0;
      Accuracy           : Natural range 0 .. 3 := 0;
      MPEG_Quantization  : Boolean := False;
      Intra_Matrix       : MPEG4_Tables.Weight_Matrix := MPEG4_Tables.Default_Intra_Matrix;
      Inter_Matrix       : MPEG4_Tables.Weight_Matrix := MPEG4_Tables.Default_Inter_Matrix;
      Quarter_Sample     : Boolean := False;
      --  Bits of complexity estimation in the headers of all, of not intra and of B pictures.
      Estimate_All       : Natural := 0;
      Estimate_Inter     : Natural := 0;
      Estimate_B         : Natural := 0;
      Resync             : Boolean := False;
      Partitioned        : Boolean := False;
      Reversible         : Boolean := False;
   end record;

   --  Reason names what is not supported.
   type Fault_Report is record
      Fault  : Header_Fault := None;
      Reason : String (1 .. 40) := [others => ' '];
   end record;

   --  Read what follows a video object layer start code. Item changes only if the header is accepted.
   procedure Read_Layer (S : in out MPEG4_Bits.Bit_Source; Item : in out Layer; Report : out Fault_Report);

   ---------------------------------------------------------------------------------------------------------------
   --  Encoders.

   --  Versions, -1 for not that encoder.
   type Encoder_Marks is record
      DivX_Version : Integer := -1;
      DivX_Build   : Integer := -1;
      Lavc_Build   : Integer := -1;
      Xvid_Build   : Integer := -1;
   end record;

   --  Read the text of user data.
   procedure Read_Marks (S : in out MPEG4_Bits.Bit_Source; Item : in out Encoder_Marks);

   --  The errors to repeat, so that pictures come out as their encoder saw them.
   type Workarounds is record
      Chroma            : MPEG4_Pictures.Chroma_Rounding := MPEG4_Pictures.Standard;
      Field_Chroma      : Boolean := False;
      True_Edges        : Boolean := False;
      Wide_DC           : Boolean := False;
      Whole_Direct      : Boolean := False;
      Always_Field_Flag : Boolean := False;
      Time_Steps_Back   : Boolean := False;
      Short_Trajectory  : Boolean := False;
   end record;

   --  Tag is the code of the container, in upper case.
   function Known_Errors (Item : Encoder_Marks; Tag : String; Current : Layer) return Workarounds;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures.

   type Picture_Kind is (Intra, Predicted, Bidirectional, Sprite);

   type Plane_Header is record
      Kind          : Picture_Kind := Intra;
      Seconds       : Natural := 0;
      Increment     : Natural := 0;
      Coded         : Boolean := False;
      Rounding      : Natural range 0 .. 1 := 0;
      --  intra_dc_vlc_thr as a quantizer: DC values have codes of their own below it.
      DC_Threshold  : Natural range 0 .. 99 := 99;
      Top_First     : Boolean := False;
      Alternate     : Boolean := False;
      Quantizer     : Natural range 0 .. 31 := 0;
      Forward_Code  : Natural range 0 .. 7 := 1;
      Backward_Code : Natural range 0 .. 7 := 1;
      Global        : MPEG4_Pictures.Global_Motion;
   end record;

   --  Read what follows a video object plane start code. Some encoders write the time with another number of bits than
   --  the layer says; then Current is corrected to what the picture's markers fit.
   procedure Read_Plane
     (S : in out MPEG4_Bits.Bit_Source; Current : in out Layer; Errors : Workarounds; Item : out Plane_Header;
      Report : out Fault_Report);

   --  The seconds of the time code after a group start code.
   procedure Read_Group (S : in out MPEG4_Bits.Bit_Source; Seconds : out Natural);

   --  The header of a video packet after its number and quantizer, in case it repeats the picture's.
   procedure Skip_Extension (S : in out MPEG4_Bits.Bit_Source; Current : Layer; Errors : Workarounds;
                             Kind : Picture_Kind);

   --  The mean motion vector of a macroblock with global motion.
   function Mean_Vector
     (From           : MPEG4_Pictures.Global_Motion;
      Column, Row    : Natural;
      Quarter_Sample : Boolean;
      Forward_Code   : Positive;
      Errors         : Workarounds) return MPEG4_Pictures.Vector;

end Videolib.Internal.Codecs.MPEG4_Headers;
