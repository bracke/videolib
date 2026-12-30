package body Videolib.Internal.Ogg_Pages is

   use Interfaces;

   type Sum_Table is array (Unsigned_32 range 0 .. 255) of Unsigned_32;

   function Make_Table return Sum_Table is
      Result : Sum_Table;
   begin
      for I in Result'Range loop
         declare
            V : Unsigned_32 := Shift_Left (I, 24);
         begin
            for Bit in 1 .. 8 loop
               V := (if V >= 16#8000_0000# then Shift_Left (V, 1) xor 16#04C1_1DB7# else Shift_Left (V, 1));
            end loop;
            Result (I) := V;
         end;
      end loop;
      return Result;
   end Make_Table;

   Table : constant Sum_Table := Make_Table;

   function Little (Data : Byte_Array; From : Byte_Offset) return Unsigned_32 is
     (Unsigned_32 (Data (From)) or Shift_Left (Unsigned_32 (Data (From + 1)), 8)
      or Shift_Left (Unsigned_32 (Data (From + 2)), 16) or Shift_Left (Unsigned_32 (Data (From + 3)), 24));

   function Starts_Page (Data : Byte_Array; From : Byte_Offset) return Boolean is
     (From >= Data'First and then From <= Data'Last - 3
      and then Data (From) = Character'Pos ('O') and then Data (From + 1) = Character'Pos ('g')
      and then Data (From + 2) = Character'Pos ('g') and then Data (From + 3) = Character'Pos ('S'));

   procedure Parse (Data : Byte_Array; From : Byte_Offset; Item : out Page; Result : out Outcome) is
      Have  : constant Byte_Offset := Data'Last - From + 1;
      Flags : Unsigned_8;
      Sum   : Unsigned_32 := 0;
   begin
      Item := (others => <>);
      if Have < Fixed_Bytes then
         Result := Short;
         return;
      elsif not Starts_Page (Data, From) or else Data (From + 4) /= 0 or else Data (From + 5) > 7 then
         Result := No_Page;
         return;
      end if;
      Flags := Unsigned_8 (Data (From + 5));
      Item.Continued := (Flags and 1) /= 0;
      Item.First := (Flags and 2) /= 0;
      Item.Last := (Flags and 4) /= 0;
      declare
         High : constant Unsigned_32 := Little (Data, From + 10);
      begin
         --  Of a negative position only -1 means something; one that no file can reach is taken for the same.
         if High < 16#1000_0000# then
            Item.Granule := Integer_64 (Shift_Left (Unsigned_64 (High), 32) or Unsigned_64 (Little (Data, From + 6)));
         end if;
      end;
      Item.Serial := Little (Data, From + 14);
      Item.Sequence := Little (Data, From + 18);
      Item.Segments := Natural (Data (From + 26));
      Item.Header_Length := Fixed_Bytes + Byte_Offset (Item.Segments);
      if Have < Item.Header_Length then
         Result := Short;
         return;
      end if;
      for K in 0 .. Item.Segments - 1 loop
         Item.Lacing (K) := Byte_Offset (Data (From + Fixed_Bytes + Byte_Offset (K)));
         Item.Body_Length := Item.Body_Length + Item.Lacing (K);
      end loop;
      if Have < Length (Item) then
         Result := Short;
         return;
      end if;
      for K in From .. From + Length (Item) - 1 loop
         --  The checksum itself counts as zero.
         Sum := Shift_Left (Sum, 8)
           xor Table (Shift_Right (Sum, 24) xor (if K - From in 22 .. 25 then 0 else Unsigned_32 (Data (K))));
      end loop;
      Result := (if Sum = Little (Data, From + 22) then Good else Damaged);
   end Parse;

end Videolib.Internal.Ogg_Pages;
