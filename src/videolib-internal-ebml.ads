with Interfaces;

--  @summary
--  EBML variable-length integers (RFC 8794 section 4) over byte arrays.
--  @description
--  An element ID is a VINT whose marker bits are kept (IDs are compared as written: 16#1A45DFA3#). A data
--  size is a VINT whose marker is removed; a size with every value bit set is the reserved "unknown"
--  size. IDs are at most 4 bytes and sizes at most 8 (EBMLMaxIDLength and EBMLMaxSizeLength default to 4
--  and 8; larger header declarations are refused by the parser).
package Videolib.Internal.Ebml
  with SPARK_Mode
is

   use Interfaces;

   --  The length in bytes of a VINT starting with First, or 0 when First is 0 (invalid).
   function Vint_Length (First : Byte) return Natural
     with Post => Vint_Length'Result <= 8;

   --  Decode an element ID at Data (Index). Length 0 means invalid or incomplete (Complete False).
   procedure Read_Id
     (Data     : Byte_Array;
      Index    : Byte_Offset;
      Id       : out Unsigned_32;
      Length   : out Natural;
      Complete : out Boolean);

   --  Decode a data size at Data (Index). Unknown is True for the reserved all-ones value.
   procedure Read_Size
     (Data     : Byte_Array;
      Index    : Byte_Offset;
      Size     : out Unsigned_64;
      Unknown  : out Boolean;
      Length   : out Natural;
      Complete : out Boolean);

   --  Decode a size VINT from bytes already read (Length = Vint_Length (Bytes (Bytes'First))).
   procedure Decode_Size (Bytes : Byte_Array; Size : out Unsigned_64; Unknown : out Boolean)
     with Pre => Bytes'Length in 1 .. 8;

   --  The unsigned integer value of an element's payload (0 .. 8 bytes, big-endian).
   function Unsigned_Value (Payload : Byte_Array) return Unsigned_64
     with Pre => Payload'Length <= 8;

   --  The signed integer value of an element's payload (two's complement).
   function Signed_Value (Payload : Byte_Array) return Integer_64
     with Pre => Payload'Length <= 8;

   --  An EBML float element: empty (0.0), or IEEE 754 binary32 or binary64, big-endian. Valid is False
   --  for other lengths and for NaN or infinite values, and Value is then 0.0.
   procedure Float_Value (Payload : Byte_Array; Value : out Long_Float; Valid : out Boolean);

end Videolib.Internal.Ebml;
