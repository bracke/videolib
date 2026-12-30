with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Samples;
with Videolib.Internal.Codecs.VC1_Headers;
with Videolib.Internal.Codecs.VC1_Pictures;
with Videolib.Internal.Codecs.VC1_Tables;
with Videolib.Internal.Codecs.VC1_Texture;

--  @summary
--  What the macroblocks of all VC-1 pictures share: quantizers, blocks and their prediction, and vectors.
package Videolib.Internal.Codecs.VC1_Macroblocks is

   use VC1_Headers;
   use VC1_Pictures;

   --  A picture or a field being decoded. References: the one before and the one after a bidirectional picture; for
   --  others only the first counts. Slice numbers the slice being decoded, from 1 on, and First_Row is its first row
   --  of macroblocks. Smoothing says that intra blocks are kept for overlap smoothing, and Bias what is added to
   --  the others. Second: this is the later field of its frame. Ahead and Behind are the distances of the references
   --  of a field, in frames, as far as the prediction of vectors tells them apart.
   type Picture_State is record
      Pool       : Store;
      Into       : Canvas;
      Stream     : Sequence;
      Frame      : Frame_Header;
      Coding     : Coding_Header;
      Planes     : VC1_Headers.Plane_Set;
      Before     : Slot := 0;
      After      : Slot := 0;
      Slice      : Positive := 1;
      First_Row  : Natural := 0;
      Style      : Motion_Style;
      Escape     : VC1_Texture.Escape_State;
      Smoothing  : Boolean := False;
      Bias       : MPEG4_Samples.Term := 128;
      Second     : Boolean := False;
      Ahead      : Natural range 0 .. 3 := 0;
      Behind     : Natural range 0 .. 3 := 0;
   end record;

   --  Prepare for the macroblocks of a slice, whose first row is Row.
   procedure Start_Slice (F : in out Picture_State; Number : Positive; Row : Natural);

   function Index_Of (F : Picture_State; Column, Row : Natural) return Natural is
     (Row * F.Pool.Columns + Column);

   --  Set up the state of a macroblock.
   procedure Start_Macroblock (F : in out Picture_State; Index : Natural);

   --  How far a bidirectional picture lies between its references, of 256.
   function Factor_Of (F : Picture_State) return Natural;

   --  A vector of the reference after, scaled for the direct mode.
   function Scaled (F : Picture_State; Value : Vector; By : Integer) return Vector;

   --  Which blocks of a macroblock are coded, from the bits of a pattern; the first block has the highest one.
   type Coded_Blocks is array (Block_Number) of Boolean;
   function Blocks_Of (Pattern : Natural) return Coded_Blocks is
     [for B in Block_Number => Pattern / 2 ** (5 - B) mod 2 = 1];

   --  A flag that stands in a bitplane or in the macroblock.
   procedure Read_Plane_Flag
     (S : in out MPEG4_Bits.Bit_Source; F : Picture_State; Which : Plane_Use; Index : Natural; Value : out Boolean);

   --  Read the quantizer of a macroblock, as far as it is coded there.
   procedure Read_Quantizer
     (S : in out MPEG4_Bits.Bit_Source; F : in out Picture_State; Column, Row : Natural; Valid : in out Boolean);

   --  The set of codes for a block. Index is the header's choice.
   function Set_Of (Index : Natural; Quantizer_Index : Natural; Intra : Boolean) return VC1_Tables.Event_Set
     with Pre => Index <= 2;

   --  Whether an intra block has a neighbour that is intra, too, and in which direction it is predicted.
   procedure Look_Around
     (F : Picture_State; Column, Row : Natural; Block : Block_Number; Any : out Boolean; Above : out Boolean;
      DC : out VC1_Texture.Level);

   --  Read and reconstruct an intra block. The macroblock's quantizer must be known. Predict adds AC prediction,
   --  Has_Levels says whether levels follow the DC value.
   procedure Decode_Intra
     (S           : in out MPEG4_Bits.Bit_Source;
      F           : in out Picture_State;
      Column, Row : Natural;
      Block       : Block_Number;
      Predict     : Boolean;
      Has_Levels  : Boolean;
      Interleaved : Boolean;
      Valid       : in out Boolean);

   --  The transform type of a macroblock: whether it holds for all blocks, or how the first block is coded.
   type Transform_State is record
      Per_Block : Boolean := False;
      First     : Boolean := True;
      Split     : Division := Undivided;
      Coded     : Quarter_Flags := [others => True];
      Has_Parts : Boolean := False;
   end record;

   --  Read the transform type of a macroblock with coded inter blocks (TTMB), or take the picture's.
   procedure Read_Transform
     (S : in out MPEG4_Bits.Bit_Source; F : Picture_State; Kind : out Transform_State; Valid : in out Boolean);

   --  Read a coded inter block and add it to the prediction in the picture.
   procedure Decode_Inter
     (S           : in out MPEG4_Bits.Bit_Source;
      F           : in out Picture_State;
      Column, Row : Natural;
      Block       : Block_Number;
      Kind        : in out Transform_State;
      Interleaved : Boolean;
      Valid       : in out Boolean);

   --  Read all blocks after the motion compensation. Levels says which intra blocks have levels and which others
   --  are coded.
   procedure Decode_Blocks
     (S           : in out MPEG4_Bits.Bit_Source;
      F           : in out Picture_State;
      Column, Row : Natural;
      Levels      : Coded_Blocks;
      Predict     : Boolean;
      Interleaved : Boolean;
      Valid       : in out Boolean);

   function Median (A, B, C : Component) return Component is
     (Component'Max (Component'Min (A, B), Component'Min (Component'Max (A, B), C)));

   --  The mean of the middle two, rounded toward zero.
   function Median (A, B, C, D : Component) return Component;

   --  Value taken into -Bound .. Bound - 1.
   function Wrapped (Value : Integer; Bound : Positive) return Component is ((Value + Bound) mod (2 * Bound) - Bound);

   --  The range of vectors in quarters, and the lengths of their long codes (Table 75).
   type Range_List is array (Natural range 0 .. 3) of Positive;
   Range_X : constant Range_List := [256, 512, 2_048, 4_096];
   Range_Y : constant Range_List := [128, 256, 512, 1_024];
   Long_X  : constant Range_List := [9, 10, 12, 13];
   Long_Y  : constant Range_List := [8, 9, 10, 11];

end Videolib.Internal.Codecs.VC1_Macroblocks;
