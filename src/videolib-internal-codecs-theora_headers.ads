with Interfaces;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.Theora_Tables;

--  @summary
--  The headers of a Theora stream: what its pictures are like, and the tables they are decoded with.
--  @description
--  Theora specification, chapter 6. VP3 has no headers; its tables are fixed.
package Videolib.Internal.Codecs.Theora_Headers is

   use Interfaces;
   use Theora_Tables;

   type Subsampling is (Sampling_420, Sampling_422, Sampling_444);

   --  The identification header. The picture shown is Width x Height samples at (Left, Bottom) of a frame of
   --  Columns x Rows macroblocks, whose first row is the bottom one.
   type Identification is record
      Revision      : Natural range 0 .. 255 := 0;
      Columns, Rows : Natural range 0 .. 65_535 := 0;
      Width, Height : Natural := 0;
      Left, Bottom  : Natural := 0;
      Rate_Top      : Unsigned_32 := 0;
      Rate_Bottom   : Unsigned_32 := 0;
      Aspect_Width  : Natural := 0;
      Aspect_Height : Natural := 0;
      Colour_Space  : Natural range 0 .. 255 := 0;
      Key_Shift     : Natural range 0 .. 31 := 0;
      Sampling      : Subsampling := Sampling_420;
   end record;

   --  Why a header cannot be used.
   type Fault is (None, Damaged, Unsupported);

   --  @param S At the start of the packet.
   --  @param Item What it says.
   --  @param Result Damaged also for another packet; Unsupported for another version of the format.
   procedure Read_Identification
     (S : in out MPEG4_Bits.Bit_Source; Item : out Identification; Result : out Fault);

   ---------------------------------------------------------------------------------------------------------------

   subtype Plane_Number is Positive range 1 .. 3;
   type Block_Kind is (Intra_Block, Inter_Block);

   subtype Matrix_Number is Natural range 0 .. 383;

   --  The matrices of a kind of block over the qualities: from one entry to the next they are interpolated.
   type Range_Entry is record
      Start  : Quality := 0;
      Matrix : Matrix_Number := 0;
   end record;
   type Range_List is array (Natural range 0 .. 63) of Range_Entry;
   type Quality_Ranges is record
      Count   : Natural range 0 .. 63 := 0;
      Entries : Range_List;
   end record;
   type Range_Table is array (Block_Kind, Plane_Number) of Quality_Ranges;

   --  A code table: the next nine bits lead to a token and the length of its code, or to a node from which single
   --  bits lead on. Values from 0 are tokens, others the negative number of a node.
   subtype Link is Integer range -31 .. 31;
   type Fast_Entry is record
      Value  : Link := 0;
      Length : Natural range 0 .. 9 := 0;
   end record;
   Fast_Bits : constant := 9;
   type Fast_List is array (Natural range 0 .. 2 ** Fast_Bits - 1) of Fast_Entry;
   type Pair is array (Natural range 0 .. 1) of Link;
   type Node_List is array (Natural range 0 .. 31) of Pair;
   type Code_Table is record
      Fast  : Fast_List;
      Nodes : Node_List := [others => [others => 0]];
   end record;
   type Code_Tables is array (Natural range 0 .. 79) of Code_Table;

   type Setup is record
      Limits    : Limit_List := [others => 0];
      AC_Scales : Scale_List := [others => 0];
      DC_Scales : Scale_List := [others => 0];
      Matrices  : Matrix_List (Matrix_Number);
      Ranges    : Range_Table;
      Codes     : Code_Tables;
   end record;

   procedure Read_Setup (S : in out MPEG4_Bits.Bit_Source; Item : in out Setup; Result : out Fault);

   --  The tables of VP3.
   procedure Set_VP3 (Item : out Setup);

   --  Quantizer steps in natural order.
   type Step_Matrix is array (Place) of Natural range 0 .. 4_096;

   procedure Compute_Steps
     (Item : Setup; Kind : Block_Kind; Plane : Plane_Number; Level : Quality; Steps : out Step_Matrix);

   --  The next token.
   function Read_Token (S : in out MPEG4_Bits.Bit_Source; Table : Code_Table) return Natural
     with Post => Read_Token'Result <= 31;

   ---------------------------------------------------------------------------------------------------------------

   --  Where a header packet lies in the private data of a track: Matroska and videolib's Ogg reader join the three
   --  of them, with their lengths before them.
   type Span is record
      First, Last : Natural := 0;
   end record;
   type Span_List is array (1 .. 3) of Span;

   --  @param Item The private data.
   --  @param Spans First and last index of the three packets.
   --  @return Whether it has three packets.
   function Find_Packets (Item : Videolib.Tracks.Byte_Vectors.Vector; Spans : out Span_List) return Boolean;

end Videolib.Internal.Codecs.Theora_Headers;
