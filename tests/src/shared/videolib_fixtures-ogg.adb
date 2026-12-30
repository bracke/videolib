package body Videolib_Fixtures.Ogg is

   use Interfaces;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Streams.Stream_Element_Offset;

   Fixed_Bytes : constant := 27;

   --  "OggS".
   Capture : constant Byte_Array := [16#4F#, 16#67#, 16#67#, 16#53#];

   function Word (Data : Byte_Array; At_Byte : Natural) return Unsigned_32 is
      First : constant Ada.Streams.Stream_Element_Offset :=
        Data'First + Ada.Streams.Stream_Element_Offset (At_Byte);
   begin
      return Unsigned_32 (Data (First)) or Shift_Left (Unsigned_32 (Data (First + 1)), 8)
        or Shift_Left (Unsigned_32 (Data (First + 2)), 16) or Shift_Left (Unsigned_32 (Data (First + 3)), 24);
   end Word;

   procedure Put_Word (Data : in out Byte_Array; At_Byte : Natural; Value : Unsigned_32) is
   begin
      for K in 0 .. 3 loop
         Data (Data'First + Ada.Streams.Stream_Element_Offset (At_Byte + K)) :=
           Byte (Shift_Right (Value, 8 * K) and 255);
      end loop;
   end Put_Word;

   --  The checksum of a page whose own field counts as zero: the polynomial 16#04C1_1DB7#, bit by bit.
   function Sealed (Page : Byte_Array) return Byte_Array is
      Result : Byte_Array := Page;
      Sum    : Unsigned_32 := 0;
   begin
      Put_Word (Result, 22, 0);
      for Value of Result loop
         Sum := Sum xor Shift_Left (Unsigned_32 (Value), 24);
         for Bit in 1 .. 8 loop
            Sum := (if Sum >= 2 ** 31 then Shift_Left (Sum, 1) xor 16#04C1_1DB7# else Shift_Left (Sum, 1));
         end loop;
      end loop;
      Put_Word (Result, 22, Sum);
      return Result;
   end Sealed;

   function Resealed (File : Byte_Array) return Byte_Array is
      Result : Byte_Array := File;
      From   : Ada.Streams.Stream_Element_Offset := File'First;
      Last   : Ada.Streams.Stream_Element_Offset;
   begin
      while From + Fixed_Bytes - 1 <= File'Last loop
         Last := From + Fixed_Bytes - 1 + Ada.Streams.Stream_Element_Offset (File (From + Fixed_Bytes - 1));
         if File (From .. From + 3) = Capture and then Last <= File'Last then
            for K in From + Fixed_Bytes .. Last loop
               Last := Last + Ada.Streams.Stream_Element_Offset (File (K));
            end loop;
            if Last <= File'Last then
               Result (From .. Last) := Sealed (File (From .. Last));
               From := Last;
            end if;
         end if;
         From := From + 1;
      end loop;
      return Result;
   end Resealed;

   function Split (File : Byte_Array) return Page_Vectors.Vector is
      Result : Page_Vectors.Vector;
      From   : Ada.Streams.Stream_Element_Offset := File'First;
   begin
      while From <= File'Last loop
         declare
            Segments : constant Ada.Streams.Stream_Element_Offset :=
              Ada.Streams.Stream_Element_Offset (File (From + Fixed_Bytes - 1));
            Length   : Ada.Streams.Stream_Element_Offset := Fixed_Bytes + Segments;
         begin
            for K in From + Fixed_Bytes .. From + Fixed_Bytes + Segments - 1 loop
               Length := Length + Ada.Streams.Stream_Element_Offset (File (K));
            end loop;
            Result.Append (File (From .. From + Length - 1));
            From := From + Length;
         end;
      end loop;
      return Result;
   end Split;

   function Join (Pages : Page_Vectors.Vector; Seal : Boolean := True) return Byte_Array is
      B : Builder;
   begin
      for Item of Pages loop
         B.Bytes (if Seal then Sealed (Item) else Item);
      end loop;
      return B.To_Array;
   end Join;

   function Serial (Page : Byte_Array) return Unsigned_32 is (Word (Page, 14));

   function With_Serial (Page : Byte_Array; Number : Unsigned_32) return Byte_Array is
      Result : Byte_Array := Page;
   begin
      Put_Word (Result, 14, Number);
      return Sealed (Result);
   end With_Serial;

   function Sequence (Page : Byte_Array) return Unsigned_32 is (Word (Page, 18));

   function Begins (Page : Byte_Array) return Boolean is (Page (Page'First + 5) / 2 mod 2 = 1);

   function Page
     (Number, Order : Unsigned_32; Granule : Unsigned_64; First, Last : Boolean; Data : Byte_Array)
      return Byte_Array
   is
      B : Builder;
   begin
      B.Text ("OggS");
      B.U8 (0);
      B.U8 (2 * Boolean'Pos (First) + 4 * Boolean'Pos (Last));
      B.U64_LE (Granule);
      B.U32_LE (Number);
      B.U32_LE (Order);
      B.U32_LE (0);
      B.U8 (Data'Length / 255 + 1);
      for K in 1 .. Data'Length / 255 loop
         B.U8 (255);
      end loop;
      B.U8 (Data'Length mod 255);
      B.Bytes (Data);
      return Sealed (B.To_Array);
   end Page;

end Videolib_Fixtures.Ogg;
