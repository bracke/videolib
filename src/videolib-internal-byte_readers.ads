with Interfaces;

--  @summary
--  Bounded big- and little-endian readers over a byte array.
--  @description
--  A Reader walks Data (Data'First .. Limit). Reads past Limit return zero and set Failed, which stays set
--  (sticky), so a parser reads a whole structure and checks once. Sub_Reader restricts a reader to a
--  nested extent checked against its parent's.
package Videolib.Internal.Byte_Readers is

   use Interfaces;
   use type Byte_Offset;

   type Reader (Data : not null access constant Byte_Array) is record
      Position : Byte_Offset := Data'First;
      Limit    : Byte_Offset := Data'Last;
      Failed   : Boolean := False;
   end record;

   --  Bytes left before Limit.
   function Remaining (R : Reader) return Byte_Count is
     (if R.Position > R.Limit then 0 else Byte_Count (R.Limit - R.Position + 1));

   --  Whether at least Count bytes remain.
   function Has (R : Reader; Count : Byte_Count) return Boolean is (Remaining (R) >= Count);

   --  The offset of the next byte relative to Data'First.
   function Offset (R : Reader) return Byte_Count is (Byte_Count (R.Position - R.Data'First));

   function U8 (R : in out Reader) return Unsigned_8;
   function U16_BE (R : in out Reader) return Unsigned_16;
   function U24_BE (R : in out Reader) return Unsigned_32;
   function U32_BE (R : in out Reader) return Unsigned_32;
   function U64_BE (R : in out Reader) return Unsigned_64;
   function U16_LE (R : in out Reader) return Unsigned_16;
   function U24_LE (R : in out Reader) return Unsigned_32;
   function U32_LE (R : in out Reader) return Unsigned_32;
   function U64_LE (R : in out Reader) return Unsigned_64;

   --  An unsigned big-endian number of Count bytes (0 .. 8).
   function UN_BE (R : in out Reader; Count : Natural) return Unsigned_64;

   --  Four bytes as a four-character code.
   function Four_CC (R : in out Reader) return String;

   --  Skip Count bytes; failing when fewer remain.
   procedure Skip (R : in out Reader; Count : Byte_Count);

   --  Copy Target'Length bytes.
   procedure Read (R : in out Reader; Target : out Byte_Array);

   --  Make Sub (over the same data as R) cover the next Count bytes of R, and advance R past them. Fails
   --  (both) when fewer remain.
   procedure Sub_Reader (R : in out Reader; Count : Byte_Count; Sub : in out Reader)
     with Pre => Sub.Data = R.Data;

   --  The index range of the next Count bytes, advancing past them; empty and failing when fewer remain.
   procedure Take (R : in out Reader; Count : Byte_Count; First, Last : out Byte_Offset);

   --  Mark the reader failed.
   procedure Fail (R : in out Reader);

   --  Big-endian value of a byte array slice (at most 8 bytes).
   function BE_Value (Data : Byte_Array) return Unsigned_64
     with Pre => Data'Length <= 8;

   --  Little-endian 16/32-bit value at Data (Index).
   function LE_16 (Data : Byte_Array; Index : Byte_Offset) return Unsigned_16
     with Pre => Index >= Data'First and then Index < Data'Last;
   function LE_32 (Data : Byte_Array; Index : Byte_Offset) return Unsigned_32
     with Pre => Index >= Data'First and then Index <= Data'Last - 3;
   function BE_32 (Data : Byte_Array; Index : Byte_Offset) return Unsigned_32
     with Pre => Index >= Data'First and then Index <= Data'Last - 3;

end Videolib.Internal.Byte_Readers;
