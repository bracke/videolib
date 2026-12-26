package body Videolib.Internal.Byte_Readers is

   function LE_16 (Data : Byte_Array; Index : Byte_Offset) return Unsigned_16 is
     (Unsigned_16 (Data (Index)) or Shift_Left (Unsigned_16 (Data (Index + 1)), 8));

   function LE_32 (Data : Byte_Array; Index : Byte_Offset) return Unsigned_32 is
     (Unsigned_32 (Data (Index)) or Shift_Left (Unsigned_32 (Data (Index + 1)), 8)
      or Shift_Left (Unsigned_32 (Data (Index + 2)), 16) or Shift_Left (Unsigned_32 (Data (Index + 3)), 24));

end Videolib.Internal.Byte_Readers;
