with Interfaces;

--  @summary
--  Bounded MSB-first and LSB-first bit readers with Exp-Golomb and generic VLC decoding.
--  @description
--  A Reader walks the bits of Data from First_Bit (bit 0 is the most significant bit of Data (Data'First)
--  for MSB order, the least significant for LSB order) up to Bit_Limit, exclusive. Reading past the limit
--  returns zero and sets Failed, which is sticky. Exp-Golomb codes with more than 31 leading zeros fail:
--  every legal syntax element of the supported codecs fits 32 bits.
package Videolib.Internal.Bit_Readers is

   use Interfaces;
   use type Byte_Offset;

   type Bit_Order is (MSB_First, LSB_First);

   type Reader (Data : not null access constant Byte_Array) is record
      Order     : Bit_Order := MSB_First;
      Position  : Natural_64 := 0;
      Bit_Limit : Natural_64 := 8 * Natural_64 (Data'Length);
      Failed    : Boolean := False;
   end record;

   --  Restrict R to Data (First .. Last) and start at First.
   procedure Restrict (R : in out Reader; First : Byte_Offset; Last : Byte_Offset);

   function Bits_Left (R : Reader) return Natural_64 is
     (if R.Position >= R.Bit_Limit then 0 else R.Bit_Limit - R.Position);

   function Byte_Aligned (R : Reader) return Boolean is (R.Position mod 8 = 0);

   --  Read Count (0 .. 32) bits as an unsigned number.
   function Read_Bits (R : in out Reader; Count : Natural) return Unsigned_32
     with Pre => Count <= 32;

   --  Read Count (0 .. 64) bits.
   function Read_Bits_64 (R : in out Reader; Count : Natural) return Unsigned_64
     with Pre => Count <= 64;

   --  Look at Count (0 .. 32) bits without consuming them; bits past the limit read as zero (no failure).
   function Peek_Bits (R : Reader; Count : Natural) return Unsigned_32
     with Pre => Count <= 32;

   function Read_Flag (R : in out Reader) return Boolean;

   --  Read Count bits as a two's complement signed number.
   function Read_Signed (R : in out Reader; Count : Natural) return Integer_32
     with Pre => Count in 1 .. 32;

   procedure Skip_Bits (R : in out Reader; Count : Natural_64);

   --  Skip to the next byte boundary.
   procedure Align (R : in out Reader);

   --  ue(v): unsigned Exp-Golomb.
   function Read_UE (R : in out Reader) return Unsigned_32;

   --  se(v): signed Exp-Golomb.
   function Read_SE (R : in out Reader) return Integer_32;

   --  te(v) with range Max: one inverted bit when Max = 1, ue(v) otherwise.
   function Read_TE (R : in out Reader; Max : Unsigned_32) return Unsigned_32;

   --  The byte offset (in Data) of the byte holding the next bit.
   function Byte_Position (R : Reader) return Byte_Offset;

   procedure Fail (R : in out Reader);

   --  One entry of a variable-length code: the code word of Length bits and the symbol it stands for.
   type VLC_Entry is record
      Length : Natural range 0 .. 32 := 0;
      Code   : Unsigned_32 := 0;
      Symbol : Integer := 0;
   end record;

   type VLC_Table is array (Positive range <>) of VLC_Entry;

   --  Decode one symbol of a prefix code by reading at most Max_Length bits, MSB first. Entries may be in
   --  any order; a bit pattern that matches no entry within Max_Length bits fails the reader and returns 0.
   function Read_VLC (R : in out Reader; Table : VLC_Table; Max_Length : Positive) return Integer
     with Pre => Max_Length <= 32;

end Videolib.Internal.Bit_Readers;
