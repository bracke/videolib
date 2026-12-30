with Ada.Streams;

package body Videolib.Internal.Network.Block_Ciphers is

   use Interfaces;
   use type Ada.Streams.Stream_Element_Offset;

   type Byte_Table is array (Unsigned_8) of Unsigned_8;
   type Word_Table is array (Unsigned_8) of Unsigned_32;
   type Word_Tables is array (0 .. 3) of Word_Table;

   --  Multiplication in the field of FIPS 197, section 4.2.
   function Product (A, B : Unsigned_8) return Unsigned_8 is
      X      : Unsigned_8 := A;
      Y      : Unsigned_8 := B;
      Result : Unsigned_8 := 0;
   begin
      for Step in 1 .. 8 loop
         if (Y and 1) /= 0 then
            Result := Result xor X;
         end if;
         X := Shift_Left (X, 1) xor (if X >= 16#80# then 16#1B# else 0);
         Y := Shift_Right (Y, 1);
      end loop;
      return Result;
   end Product;

   --  The substitution of section 5.1.1: the inverse in the field, then an affine mapping.
   function Substitution return Byte_Table is
      Result  : Byte_Table := [others => 0];
      Inverse : Unsigned_8 := 1;
      Item    : Unsigned_8 := 1;
   begin
      Result (0) := 16#63#;
      --  3 generates the field, and 16#F6# is its inverse.
      for Step in 1 .. 255 loop
         Result (Item) :=
           Inverse xor Rotate_Left (Inverse, 1) xor Rotate_Left (Inverse, 2) xor Rotate_Left (Inverse, 3)
           xor Rotate_Left (Inverse, 4) xor 16#63#;
         Item := Product (Item, 3);
         Inverse := Product (Inverse, 16#F6#);
      end loop;
      return Result;
   end Substitution;

   Forward : constant Byte_Table := Substitution;

   function Inverted return Byte_Table is
      Result : Byte_Table := [others => 0];
   begin
      for K in Unsigned_8 loop
         Result (Forward (K)) := K;
      end loop;
      return Result;
   end Inverted;

   Backward : constant Byte_Table := Inverted;

   function Word (A, B, C, D : Unsigned_8) return Unsigned_32 is
     (Shift_Left (Unsigned_32 (A), 24) or Shift_Left (Unsigned_32 (B), 16) or Shift_Left (Unsigned_32 (C), 8)
      or Unsigned_32 (D));

   --  A column of the inverse mixing of section 5.3.3.
   function Mixed (Item : Unsigned_8) return Unsigned_32 is
     (Word (Product (Item, 14), Product (Item, 9), Product (Item, 13), Product (Item, 11)));

   --  The mixing alone, and together with the inverse substitution, for each row.
   function Tables (Substituted : Boolean) return Word_Tables is
      Result : Word_Tables;
   begin
      for K in Unsigned_8 loop
         for Row in Result'Range loop
            Result (Row) (K) := Rotate_Right (Mixed (if Substituted then Backward (K) else K), 8 * Row);
         end loop;
      end loop;
      return Result;
   end Tables;

   Mixing   : constant Word_Tables := Tables (False);
   Together : constant Word_Tables := Tables (True);

   function Part (Item : Unsigned_32; Row : Natural) return Unsigned_8 is
     (Unsigned_8 (Shift_Right (Item, 24 - 8 * Row) and 16#FF#));

   procedure Prepare (Schedule : out Key_Schedule; Key : Playlists.Vector_16) is
      Plain : Key_Schedule := [others => 0];
      Round : Unsigned_8 := 1;
      Last  : Unsigned_32;
   begin
      for K in 0 .. 3 loop
         declare
            At_Byte : constant Videolib.Byte_Offset := Key'First + 4 * Videolib.Byte_Offset (K);
         begin
            Plain (K) :=
              Word (Unsigned_8 (Key (At_Byte)), Unsigned_8 (Key (At_Byte + 1)), Unsigned_8 (Key (At_Byte + 2)),
                    Unsigned_8 (Key (At_Byte + 3)));
         end;
      end loop;
      for K in 4 .. Plain'Last loop
         Last := Plain (K - 1);
         if K mod 4 = 0 then
            Last := Rotate_Left (Last, 8);
            Last := Word (Forward (Part (Last, 0)), Forward (Part (Last, 1)), Forward (Part (Last, 2)),
                          Forward (Part (Last, 3))) xor Shift_Left (Unsigned_32 (Round), 24);
            Round := Product (Round, 2);
         end if;
         Plain (K) := Plain (K - 4) xor Last;
      end loop;
      --  The equivalent inverse cipher of section 5.3.5: rounds in reverse, with mixed keys.
      for K in Schedule'Range loop
         Last := Plain (40 - K / 4 * 4 + K mod 4);
         Schedule (K) :=
           (if K in 4 .. 39
            then Mixing (0) (Part (Last, 0)) xor Mixing (1) (Part (Last, 1)) xor Mixing (2) (Part (Last, 2))
                 xor Mixing (3) (Part (Last, 3))
            else Last);
      end loop;
   end Prepare;

   type Block is array (0 .. 3) of Unsigned_32;

   procedure Decrypt
     (Schedule : Key_Schedule; Vector : in out Playlists.Vector_16; Data : in out Videolib.Byte_Array)
   is
      function Loaded (From : Videolib.Byte_Array) return Block is
         Result  : Block := [others => 0];
         At_Byte : Videolib.Byte_Offset := From'First;
      begin
         for Column of Result loop
            Column :=
              Word (Unsigned_8 (From (At_Byte)), Unsigned_8 (From (At_Byte + 1)), Unsigned_8 (From (At_Byte + 2)),
                    Unsigned_8 (From (At_Byte + 3)));
            At_Byte := At_Byte + 4;
         end loop;
         return Result;
      end Loaded;

      Chain : Block := Loaded (Vector);
      Input : Block;
      State : Block;
      Next  : Block;
      Place : Videolib.Byte_Offset := Data'First;
   begin
      if Data'Length = 0 then
         return;
      end if;
      Vector := Data (Data'Last - 15 .. Data'Last);
      while Place <= Data'Last loop
         Input := Loaded (Data (Place .. Place + 15));
         for K in Block'Range loop
            State (K) := Input (K) xor Schedule (K);
         end loop;
         for Round in 1 .. 9 loop
            for K in Block'Range loop
               Next (K) :=
                 Together (0) (Part (State (K), 0)) xor Together (1) (Part (State ((K + 3) mod 4), 1))
                 xor Together (2) (Part (State ((K + 2) mod 4), 2)) xor Together (3) (Part (State ((K + 1) mod 4), 3))
                 xor Schedule (4 * Round + K);
            end loop;
            State := Next;
         end loop;
         for K in Block'Range loop
            Next (K) :=
              Word (Backward (Part (State (K), 0)), Backward (Part (State ((K + 3) mod 4), 1)),
                    Backward (Part (State ((K + 2) mod 4), 2)), Backward (Part (State ((K + 1) mod 4), 3)))
              xor Schedule (40 + K) xor Chain (K);
            for Row in 0 .. 3 loop
               Data (Place + 4 * Videolib.Byte_Offset (K) + Videolib.Byte_Offset (Row)) :=
                 Ada.Streams.Stream_Element (Part (Next (K), Row));
            end loop;
         end loop;
         Chain := Input;
         Place := Place + 16;
      end loop;
   end Decrypt;

end Videolib.Internal.Network.Block_Ciphers;
