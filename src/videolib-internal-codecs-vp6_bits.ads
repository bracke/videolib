with Ada.Streams;
with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs.VP6_Tables;

--  @summary
--  The entropy coding of VP6: a range decoder, and Huffman codes made from the same probabilities.
package Videolib.Internal.Codecs.VP6_Bits is

   use VP6_Tables;
   use type Ada.Streams.Stream_Element_Offset;
   use type Buffers.Byte_Array_Access;

   --  Missing counts the bytes read as zero after the end.
   type Range_Decoder is record
      Data    : Buffers.Byte_Array_Access;
      Next    : Byte_Offset := 1;
      Last    : Byte_Offset := 0;
      Value   : Natural := 0;
      Span    : Positive range 1 .. 255 := 255;
      Shifts  : Natural range 0 .. 7 := 0;
      Missing : Natural := 0;
   end record;

   --  Valid is False where no encoder starts like this; nothing may be read then.
   procedure Start
     (D : out Range_Decoder; Data : Buffers.Byte_Array_Access; First, Last : Byte_Offset; Valid : out Boolean)
     with Pre => Data /= null;

   function Read (D : in out Range_Decoder; Chance : Prob) return Boolean;

   function Flag (D : in out Range_Decoder) return Boolean is (Read (D, 128));

   function Number (D : in out Range_Decoder; Bits : Natural) return Natural
     with Pre => Bits <= 16;

   procedure Skip (D : in out Range_Decoder; Bits : Positive);

   --  A probability in seven bits, never zero.
   function Chance (D : in out Range_Decoder) return Prob;

   --  Chances is indexed from its own beginning.
   function Read (D : in out Range_Decoder; T : Tree; Chances : Prob_List) return Natural;

   --  A Huffman code: the children of each node, above zero for a node, otherwise a symbol negated. Node 1 is the
   --  root.
   type Node_List is array (Positive range <>, Natural range <>) of Integer;
   subtype Level_Code is Node_List (1 .. 11, 0 .. 1);
   subtype Run_Code is Node_List (1 .. 8, 0 .. 1);

   --  Make a code of Code'Length (1) + 1 symbols out of the probabilities of a tree with as many nodes. Places says
   --  where the shares of each node go: to a symbol, or to a later node counted after the symbols.
   procedure Make_Code (Chances : Prob_List; Places : Symbol_List; Code : out Node_List)
     with Pre => Code'First (1) = 1 and then Code'Last (1) in 1 .. 15 and then Code'First (2) = 0
                 and then Code'Last (2) = 1
                 and then Chances'Length >= Code'Last (1) and then Places'Length = 2 * Code'Last (1);

end Videolib.Internal.Codecs.VP6_Bits;
