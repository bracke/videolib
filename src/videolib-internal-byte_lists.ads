with Interfaces;
with Videolib.Tracks;
private with Ada.Finalization;

--  Bytes put together piece by piece: headers, boxes and elements of files being written.
package Videolib.Internal.Byte_Lists is

   use Interfaces;
   use type Byte_Offset;

   type Byte_List is tagged limited private;

   procedure Clear (Item : in out Byte_List);

   --  The bytes held.
   function Length (Item : Byte_List) return Byte_Offset;

   --  A copy of them, from 1.
   function Data (Item : Byte_List) return Byte_Array;

   procedure Read (Item : Byte_List; Process : not null access procedure (Data : Byte_Array));

   procedure Add (Item : in out Byte_List; Bytes : Byte_Array);
   procedure Add_Vector (Item : in out Byte_List; Bytes : Videolib.Tracks.Byte_Vectors.Vector);
   procedure Add_List (Item : in out Byte_List; Other : Byte_List'Class);

   --  The characters of Text as bytes.
   procedure Add_Text (Item : in out Byte_List; Text : String);

   --  The low Size bytes of a number, the most significant one first.
   procedure Add_BE (Item : in out Byte_List; Value : Unsigned_64; Size : Positive)
     with Pre => Size <= 8;

   --  The same with the least significant one first.
   procedure Add_LE (Item : in out Byte_List; Value : Unsigned_64; Size : Positive)
     with Pre => Size <= 8;

   procedure Add_Zeros (Item : in out Byte_List; Count : Natural);

   --  Change bytes that are there, from Index on.
   procedure Put_BE (Item : in out Byte_List; Index : Byte_Offset; Value : Unsigned_64; Size : Positive)
     with Pre => Size <= 8 and then Index >= 1 and then Index + Byte_Offset (Size) - 1 <= Item.Length;

   procedure Put_LE (Item : in out Byte_List; Index : Byte_Offset; Value : Unsigned_64; Size : Positive)
     with Pre => Size <= 8 and then Index >= 1 and then Index + Byte_Offset (Size) - 1 <= Item.Length;

   --  Begin a box of ISO/IEC 14496-12: Mark is where its size will stand.
   procedure Open_Box (Item : in out Byte_List; Name : String; Mark : out Byte_Offset)
     with Pre => Name'Length = 4;

   --  The same with a version and flags.
   procedure Open_Box
     (Item : in out Byte_List; Name : String; Version : Natural; Flags : Natural; Mark : out Byte_Offset)
     with Pre => Name'Length = 4;

   procedure Close_Box (Item : in out Byte_List; Mark : Byte_Offset);

   --  Begin a chunk of RIFF; Close_Chunk also pads it to an even length.
   procedure Open_Chunk (Item : in out Byte_List; Name : String; Mark : out Byte_Offset)
     with Pre => Name'Length = 4;

   procedure Close_Chunk (Item : in out Byte_List; Mark : Byte_Offset);

private

   type Bytes_Access is access Byte_Array;

   type Byte_List is new Ada.Finalization.Limited_Controlled with record
      Held : Bytes_Access;
      Fill : Byte_Offset := 0;
   end record;

   overriding procedure Finalize (Item : in out Byte_List);

   function Length (Item : Byte_List) return Byte_Offset is (Item.Fill);

end Videolib.Internal.Byte_Lists;
