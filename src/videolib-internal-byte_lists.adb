with Ada.Unchecked_Deallocation;

package body Videolib.Internal.Byte_Lists is

   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Bytes_Access);

   procedure Clear (Item : in out Byte_List) is
   begin
      Item.Fill := 0;
   end Clear;

   function Data (Item : Byte_List) return Byte_Array is
     (if Item.Held = null then [1 .. 0 => 0] else Item.Held (1 .. Item.Fill));

   procedure Read (Item : Byte_List; Process : not null access procedure (Data : Byte_Array)) is
   begin
      if Item.Held = null then
         Process ([1 .. 0 => 0]);
      else
         Process (Item.Held (1 .. Item.Fill));
      end if;
   end Read;

   --  Make room for Count bytes more.
   procedure Grow (Item : in out Byte_List; Count : Byte_Offset) is
      Wider : Bytes_Access;
   begin
      if Item.Held = null then
         Item.Held := new Byte_Array (1 .. Byte_Offset'Max (Count, 256));
      elsif Item.Held'Length - Item.Fill < Count then
         Wider := new Byte_Array (1 .. Byte_Offset'Max (Item.Fill + Count, 2 * Item.Held'Length));
         Wider (1 .. Item.Fill) := Item.Held (1 .. Item.Fill);
         Free (Item.Held);
         Item.Held := Wider;
      end if;
   end Grow;

   procedure Add (Item : in out Byte_List; Bytes : Byte_Array) is
   begin
      Grow (Item, Bytes'Length);
      Item.Held (Item.Fill + 1 .. Item.Fill + Bytes'Length) := Bytes;
      Item.Fill := Item.Fill + Bytes'Length;
   end Add;

   procedure Add_Vector (Item : in out Byte_List; Bytes : Videolib.Tracks.Byte_Vectors.Vector) is
   begin
      Grow (Item, Byte_Offset (Bytes.Length));
      for B of Bytes loop
         Item.Fill := Item.Fill + 1;
         Item.Held (Item.Fill) := B;
      end loop;
   end Add_Vector;

   procedure Add_List (Item : in out Byte_List; Other : Byte_List'Class) is
   begin
      if Other.Fill > 0 then
         Add (Item, Other.Held (1 .. Other.Fill));
      end if;
   end Add_List;

   procedure Add_Text (Item : in out Byte_List; Text : String) is
   begin
      Grow (Item, Text'Length);
      for C of Text loop
         Item.Fill := Item.Fill + 1;
         Item.Held (Item.Fill) := Character'Pos (C);
      end loop;
   end Add_Text;

   procedure Add_BE (Item : in out Byte_List; Value : Unsigned_64; Size : Positive) is
   begin
      Add_Zeros (Item, Size);
      Put_BE (Item, Item.Fill - Byte_Offset (Size) + 1, Value, Size);
   end Add_BE;

   procedure Add_LE (Item : in out Byte_List; Value : Unsigned_64; Size : Positive) is
   begin
      Add_Zeros (Item, Size);
      Put_LE (Item, Item.Fill - Byte_Offset (Size) + 1, Value, Size);
   end Add_LE;

   procedure Add_Zeros (Item : in out Byte_List; Count : Natural) is
   begin
      Grow (Item, Byte_Offset (Count));
      Item.Held (Item.Fill + 1 .. Item.Fill + Byte_Offset (Count)) := [others => 0];
      Item.Fill := Item.Fill + Byte_Offset (Count);
   end Add_Zeros;

   procedure Put_BE (Item : in out Byte_List; Index : Byte_Offset; Value : Unsigned_64; Size : Positive) is
   begin
      for K in 0 .. Size - 1 loop
         Item.Held (Index + Byte_Offset (Size - 1 - K)) := Byte (Shift_Right (Value, 8 * K) and 16#FF#);
      end loop;
   end Put_BE;

   procedure Put_LE (Item : in out Byte_List; Index : Byte_Offset; Value : Unsigned_64; Size : Positive) is
   begin
      for K in 0 .. Size - 1 loop
         Item.Held (Index + Byte_Offset (K)) := Byte (Shift_Right (Value, 8 * K) and 16#FF#);
      end loop;
   end Put_LE;

   procedure Open_Box (Item : in out Byte_List; Name : String; Mark : out Byte_Offset) is
   begin
      Mark := Item.Fill + 1;
      Add_Zeros (Item, 4);
      Add_Text (Item, Name);
   end Open_Box;

   procedure Open_Box
     (Item : in out Byte_List; Name : String; Version : Natural; Flags : Natural; Mark : out Byte_Offset) is
   begin
      Open_Box (Item, Name, Mark);
      Add_BE (Item, Unsigned_64 (Version), 1);
      Add_BE (Item, Unsigned_64 (Flags), 3);
   end Open_Box;

   procedure Close_Box (Item : in out Byte_List; Mark : Byte_Offset) is
   begin
      Put_BE (Item, Mark, Unsigned_64 (Item.Fill - Mark + 1), 4);
   end Close_Box;

   procedure Open_Chunk (Item : in out Byte_List; Name : String; Mark : out Byte_Offset) is
   begin
      Add_Text (Item, Name);
      Mark := Item.Fill + 1;
      Add_Zeros (Item, 4);
   end Open_Chunk;

   procedure Close_Chunk (Item : in out Byte_List; Mark : Byte_Offset) is
      Size : constant Byte_Offset := Item.Fill - Mark - 3;
   begin
      Put_LE (Item, Mark, Unsigned_64 (Size), 4);
      if Size mod 2 = 1 then
         Add_Zeros (Item, 1);
      end if;
   end Close_Chunk;

   overriding procedure Finalize (Item : in out Byte_List) is
   begin
      Free (Item.Held);
      Item.Fill := 0;
   end Finalize;

end Videolib.Internal.Byte_Lists;
