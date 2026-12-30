with Interfaces;

package body Videolib.Internal.Codecs.WMV_Tables is

   use Interfaces;

   --  Give the symbols their codes.
   procedure Fill (Book : in out Code_Book; Symbols : Symbol_List) is
      Codes : Code_List (Symbols'Range) := [others => (0, 0)];
      Next  : Unsigned_32 := 0;
   begin
      for Item of Symbols loop
         Codes (Item.Symbol) := (Shift_Right (Next, 32 - Item.Length), Item.Length);
         Next := Next + Shift_Left (Unsigned_32 (1), 32 - Item.Length);
      end loop;
      Fill (Book, Codes);
   end Fill;

begin
   for K in Patterns'Range loop
      Fill (Pattern_Books (K), Patterns (K));
   end loop;
   for K in Coarse_Directions'Range loop
      Fill (Coarse_Direction_Books (K), Coarse_Directions (K));
   end loop;
   for K in Fine_Directions'Range loop
      Fill (Fine_Direction_Books (K), Fine_Directions (K));
   end loop;
   for K in Values'Range loop
      Fill (Value_Books (K), Values (K));
   end loop;
   for K in Runs'Range loop
      Fill (Run_Books (K), Runs (K));
   end loop;
end Videolib.Internal.Codecs.WMV_Tables;
