with Interfaces;
with Videolib.Internal.Buffers;

--  @summary
--  Fast reading of bits, the most significant first, from a part of a buffer.
--  @description
--  Up to 57 bits can be looked at after a Fill. Behind the end there are zeros; Left is negative once more was taken
--  than there is.
package Videolib.Internal.Slice_Bits is

   use Interfaces;

   --  A place in a buffer.
   --  @field Data The buffer.
   --  @field Next The next byte to fetch.
   --  @field Last The last byte that belongs to the part.
   --  @field Cache The bits fetched and not yet taken, the next one on top, then zeros.
   --  @field Count How many bits Cache holds, among them zeros from behind the end.
   --  @field Left How many bits of the part were not taken yet.
   type Reader is record
      Data  : Videolib.Internal.Buffers.Byte_Array_Access := null;
      Next  : Byte_Offset := 1;
      Last  : Byte_Offset := 0;
      Cache : Unsigned_64 := 0;
      Count : Natural := 0;
      Left  : Integer_64 := 0;
   end record;

   --  Begin to read a part.
   --  @param Item The reader.
   --  @param Data The buffer.
   --  @param First The part's first byte.
   --  @param Last The part's last byte.
   procedure Open
     (Item : out Reader; Data : Videolib.Internal.Buffers.Byte_Array_Access; First, Last : Byte_Offset);

   --  Fetch bytes until 57 bits or more are in the cache.
   --  @param Item The reader.
   procedure Fill (Item : in out Reader) with Inline;

   --  Look at bits that a Fill has fetched.
   --  @param Item The reader.
   --  @param Bits How many.
   --  @return Their value.
   function Peek (Item : Reader; Bits : Natural) return Unsigned_64 is
     (if Bits = 0 then 0 else Shift_Right (Item.Cache, 64 - Bits))
   with Inline, Pre => Bits <= 57;

   --  Take bits that a Fill has fetched.
   --  @param Item The reader.
   --  @param Bits How many.
   procedure Skip (Item : in out Reader; Bits : Natural)
   with Inline, Pre => Bits <= Item.Count;

   --  Fetch and take bits.
   --  @param Item The reader.
   --  @param Bits How many.
   --  @param Value Their value.
   procedure Take (Item : in out Reader; Bits : Natural; Value : out Natural)
   with Pre => Bits <= 31;

   --  How many zeros stand before the first one bit in the cache; 64 if there is none.
   --  @param Item The reader.
   --  @return The number of zeros.
   function Zeros (Item : Reader) return Natural with Inline;

end Videolib.Internal.Slice_Bits;
