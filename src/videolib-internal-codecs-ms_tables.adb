package body Videolib.Internal.Codecs.MS_Tables is

   use MPEG4_Bits;

   Short_Bits : constant := 9;

   --  Put the codes in order and note the short ones.
   procedure Settle (Book : in out Code_Book) is
      Item : Code_Place;
      Hole : Natural;
   begin
      for I in 2 .. Book.Count loop
         Item := Book.Codes (I);
         Hole := I;
         while Hole > 1 and then Book.Codes (Hole - 1).Start > Item.Start loop
            Book.Codes (Hole) := Book.Codes (Hole - 1);
            Hole := Hole - 1;
         end loop;
         Book.Codes (Hole) := Item;
      end loop;
      for E of Book.Codes loop
         if E.Length in 1 .. Short_Bits then
            declare
               First : constant Unsigned_32 := Shift_Right (E.Start, 32 - Short_Bits);
            begin
               for K in First .. First + Shift_Left (Unsigned_32 (1), Short_Bits - E.Length) - 1 loop
                  Book.Short (K) := E;
               end loop;
            end;
         end if;
      end loop;
   end Settle;

   procedure Fill (Book : in out Code_Book; Codes : Code_List) is
   begin
      for Symbol in Codes'Range loop
         Book.Codes (Symbol - Codes'First + 1) :=
           (Start  => Shift_Left (Codes (Symbol).Code, 32 - Codes (Symbol).Length),
            Length => Codes (Symbol).Length,
            Symbol => Symbol);
      end loop;
      Settle (Book);
   end Fill;

   procedure Fill (Book : in out Code_Book; Codes : Vector_Codes) is
      Next : Unsigned_32 := 0;
   begin
      for Symbol in Codes'Range loop
         Book.Codes (Symbol + 1) := (Next, Codes (Symbol).Length, Symbol);
         Next := Next + Shift_Left (Unsigned_32 (1), 32 - Codes (Symbol).Length);
      end loop;
      Settle (Book);
   end Fill;

   procedure Read_Code
     (S : in out MPEG4_Bits.Bit_Source; Book : Code_Book; Symbol : out Natural; Valid : in out Boolean)
   is
      Bits  : constant Unsigned_32 := Peek (S, 32);
      Found : Code_Place := Book.Short (Shift_Right (Bits, 32 - Short_Bits));
      Low   : Natural := 1;
      High  : Natural := Book.Count;
      Half  : Positive;
   begin
      if Found.Length = 0 then
         --  The last code that is not above the bits.
         while Low < High loop
            Half := (Low + High + 1) / 2;
            if Book.Codes (Half).Start <= Bits then
               Low := Half;
            else
               High := Half - 1;
            end if;
         end loop;
         Found := Book.Codes (Low);
      end if;
      Symbol := Found.Symbol;
      if Found.Length = 0 or else Shift_Right (Bits xor Found.Start, 32 - Found.Length) /= 0 then
         Valid := False;
         return;
      end if;
      Skip (S, Found.Length);
      if S.Overrun then
         Valid := False;
      end if;
   end Read_Code;

begin
   Fill (Low_Intra_Table, Low_Intra_Events, 15);
   Fill (High_Intra_Table, High_Intra_Events, 15);
   Fill (Low_Inter_Table, Low_Inter_Events, 15);
   Fill (High_Inter_Table, High_Inter_Events, 15);
   Fill (Intra_Pattern_Book, Intra_Patterns);
   Fill (Inter_Pattern_Book, Inter_Patterns);
   Fill (Second_Type_Book, Second_Types);
   Fill (Second_Intra_Type_Book, Second_Intra_Types);
   Fill (First_Luma_Book, First_Luma_DC);
   Fill (First_Chroma_Book, First_Chroma_DC);
   Fill (Second_Luma_Book, Second_Luma_DC);
   Fill (Second_Chroma_Book, Second_Chroma_DC);
   Fill (First_Vector_Book, First_Vectors);
   Fill (Second_Vector_Book, Second_Vectors);
end Videolib.Internal.Codecs.MS_Tables;
