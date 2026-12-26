with Interfaces;

--  @summary
--  Little-endian fields of a byte array.
package Videolib.Internal.Byte_Readers is

   use Interfaces;
   use type Byte_Offset;

   --  The 16-bit field at Index.
   function LE_16 (Data : Byte_Array; Index : Byte_Offset) return Unsigned_16
     with Pre => Index >= Data'First and then Index < Data'Last;

   --  The 32-bit field at Index.
   function LE_32 (Data : Byte_Array; Index : Byte_Offset) return Unsigned_32
     with Pre => Index >= Data'First and then Index <= Data'Last - 3;

end Videolib.Internal.Byte_Readers;
