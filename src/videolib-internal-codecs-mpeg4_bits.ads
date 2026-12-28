with Ada.Streams;
with Interfaces;
with Videolib.Internal.Buffers;

--  @summary
--  Reading bits, most significant first, from the bytes of a packet.
--  @description
--  Bits past the end read as zero. Reading them sets Overrun, which stays set, so that a caller may test it once
--  for each macroblock.
package Videolib.Internal.Codecs.MPEG4_Bits is

   use Interfaces;
   use type Ada.Streams.Stream_Element_Offset;
   use type Buffers.Byte_Array_Access;

   type Bit_Source is record
      Data     : Buffers.Byte_Array_Access;
      First    : Byte_Offset := 1;
      Last     : Byte_Offset := 0;
      Position : Natural_64 := 0;
      Overrun  : Boolean := False;
   end record;

   --  The number of bits of the source.
   function Size (S : Bit_Source) return Natural_64 is
     (if S.Last < S.First then 0 else 8 * Natural_64 (S.Last - S.First + 1));

   --  The bits not read yet.
   function Left (S : Bit_Source) return Natural_64 is
     (if S.Position >= Size (S) then 0 else Size (S) - S.Position);

   --  The next Count bits, which stay unread.
   function Peek (S : Bit_Source; Count : Positive) return Unsigned_32
     with Pre => Count <= 32;

   procedure Skip (S : in out Bit_Source; Count : Natural);

   function Read (S : in out Bit_Source; Count : Natural) return Unsigned_32
     with Pre => Count <= 32;

   function Read (S : in out Bit_Source; Count : Natural) return Natural is (Natural (Unsigned_32'(Read (S, Count))))
     with Pre => Count <= 31;

   function Flag (S : in out Bit_Source) return Boolean is (Unsigned_32'(Read (S, 1)) = 1);

   --  Two's complement.
   function Read_Signed (S : in out Bit_Source; Count : Positive) return Integer
     with Pre => Count <= 24;

   --  Go to the next multiple of 8 bits, or stay on one.
   procedure Align (S : in out Bit_Source);

end Videolib.Internal.Codecs.MPEG4_Bits;
