package body Videolib.Subtitles.Bitmaps is

   use type Byte;

   function Pack (Samples : Byte_Array; Wide, High : Positive; Shades : Palette) return Bitmap is
      Next : Byte_Offset := Samples'First;
   begin
      return Image : Bitmap := (Wide => Wide, High => High, Shades => Shades, Runs => <>) do
         while Next <= Samples'Last loop
            declare
               Value : constant Byte := Samples (Next);
               Count : Natural := 1;
            begin
               while Count < 65_535 and then Next + Byte_Offset (Count) <= Samples'Last
                 and then Samples (Next + Byte_Offset (Count)) = Value
               loop
                  Count := Count + 1;
               end loop;
               Image.Runs.Append (Value);
               Image.Runs.Append (Byte (Count / 256));
               Image.Runs.Append (Byte (Count mod 256));
               Next := Next + Byte_Offset (Count);
            end;
         end loop;
      end return;
   end Pack;

   procedure Unpack (Item : Bitmap; Samples : out Byte_Array) is
      Next : Byte_Offset := Samples'First;
      Run  : Natural := 0;
   begin
      while Run < Natural (Item.Runs.Length) loop
         declare
            Count : constant Byte_Offset :=
              256 * Byte_Offset (Byte'(Item.Runs (Run + 1)))
              + Byte_Offset (Byte'(Item.Runs (Run + 2)));
         begin
            Samples (Next .. Next + Count - 1) := [others => Byte'(Item.Runs (Run))];
            Next := Next + Count;
         end;
         Run := Run + 3;
      end loop;
      pragma Assert (Next = Samples'Last + 1);
   end Unpack;

end Videolib.Subtitles.Bitmaps;
