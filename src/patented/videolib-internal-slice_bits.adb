package body Videolib.Internal.Slice_Bits is

   use type Byte_Offset;

   type Zero_Table is array (Unsigned_64 range 0 .. 255) of Natural;

   --  The zeros on top of a byte.
   function Make_Table return Zero_Table is
      Result : Zero_Table;
   begin
      for K in Result'Range loop
         Result (K) :=
           (if K = 0 then 8 elsif K = 1 then 7 elsif K < 4 then 6 elsif K < 8 then 5 elsif K < 16 then 4
            elsif K < 32 then 3 elsif K < 64 then 2 elsif K < 128 then 1 else 0);
      end loop;
      return Result;
   end Make_Table;

   Table : constant Zero_Table := Make_Table;

   procedure Open
     (Item : out Reader; Data : Videolib.Internal.Buffers.Byte_Array_Access; First, Last : Byte_Offset) is
   begin
      Item := (Data  => Data,
               Next  => First,
               Last  => Last,
               Cache => 0,
               Count => 0,
               Left  => (if Last < First then 0 else 8 * Integer_64 (Last - First + 1)));
   end Open;

   procedure Fill (Item : in out Reader) is
   begin
      while Item.Count <= 56 loop
         if Item.Next <= Item.Last then
            Item.Cache := Item.Cache or Shift_Left (Unsigned_64 (Item.Data (Item.Next)), 56 - Item.Count);
            Item.Next := Item.Next + 1;
            Item.Count := Item.Count + 8;
         else
            Item.Count := 64;
         end if;
      end loop;
   end Fill;

   procedure Skip (Item : in out Reader; Bits : Natural) is
   begin
      Item.Cache := Shift_Left (Item.Cache, Bits);
      Item.Count := Item.Count - Bits;
      Item.Left := Item.Left - Integer_64 (Bits);
   end Skip;

   procedure Take (Item : in out Reader; Bits : Natural; Value : out Natural) is
   begin
      Fill (Item);
      Value := Natural (Peek (Item, Bits));
      Skip (Item, Bits);
   end Take;

   function Zeros (Item : Reader) return Natural is
      Top : Natural := 0;
   begin
      while Top < 64 loop
         declare
            Next : constant Unsigned_64 := Shift_Right (Shift_Left (Item.Cache, Top), 56);
         begin
            if Next /= 0 then
               return Top + Table (Next);
            end if;
         end;
         Top := Top + 8;
      end loop;
      return 64;
   end Zeros;

end Videolib.Internal.Slice_Bits;
