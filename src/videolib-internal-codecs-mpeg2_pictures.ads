with Videolib.Internal.Codecs.MPEG2_Headers;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Samples;
with Videolib.Internal.Memory_Budget;

--  @summary
--  The pictures of MPEG-1 and MPEG-2 video, and the decoding of their slices.
--  @description
--  Slices do not depend on each other. Those of MPEG-2 stay in one row of macroblocks, so that rows may be decoded
--  at the same time.
package Videolib.Internal.Codecs.MPEG2_Pictures is

   use MPEG4_Samples;

   type Pixel_Access is access Pixel_Array;
   subtype Plane_Number is Positive range 1 .. 3;
   type Plane_Set is array (Plane_Number) of Pixel_Access;

   --  The two references and the picture being decoded.
   subtype Slot is Natural range 0 .. 2;
   type Picture_Pool is array (Slot) of Plane_Set;

   --  Which macroblocks of a coded picture were decoded.
   type Mark_List is array (Natural range <>) of Boolean;
   type Mark_Access is access Mark_List;

   --  Frames of Columns x Rows macroblocks, Rows even if fields may be coded.
   type Store is record
      Width, Height : Natural := 0;
      Columns, Rows : Natural := 0;
      Half_Chroma   : Boolean := False;
      Pool          : Picture_Pool;
      Marks         : Mark_Access;
      Reserved      : Byte_Count := 0;
   end record;

   function Ready (Item : Store) return Boolean is (Item.Columns > 0);

   --  The chroma lines of a macroblock.
   function Chroma_Lines (Item : Store) return Positive is (if Item.Half_Chroma then 16 else 8);

   procedure Allocate
     (Item        : in out Store;
      Account     : Memory_Budget.Account;
      Width       : Positive;
      Height      : Positive;
      Progressive : Boolean;
      Half_Chroma : Boolean;
      Status      : out Status_Code);

   procedure Release (Item : in out Store; Account : Memory_Budget.Account);

   ---------------------------------------------------------------------------------------------------------------

   --  0 is the top field and forward prediction.
   subtype Parity is Natural range 0 .. 1;
   subtype Direction is Natural range 0 .. 1;

   --  The frame that holds a field predictions are taken from; not Known if there is none.
   type Field_Source is record
      Known : Boolean := False;
      Frame : Slot := 0;
   end record;
   type Source_Set is array (Direction, Parity) of Field_Source;

   --  A coded picture: a frame or a field.
   type Picture_Setup is record
      Header   : MPEG2_Headers.Picture_Header;
      Matrices : MPEG2_Headers.Matrix_Set;
      Target   : Slot := 0;
      Sources  : Source_Set;
      --  Lines of the picture above 2800: slices have three more bits of position.
      Tall     : Boolean := False;
   end record;

   --  The rows of macroblocks of the coded picture.
   function Coded_Rows (Item : Store; Setup : Picture_Setup) return Natural;

   --  Forget which macroblocks were decoded.
   procedure Start (Item : in out Store);

   --  Whether all macroblocks of the coded picture were decoded.
   function Complete (Item : Store; Setup : Picture_Setup) return Boolean;

   --  The row a slice starts in, from its start code and what follows it, where S stays.
   function Row_Of (S : MPEG4_Bits.Bit_Source; Setup : Picture_Setup; Code : Positive) return Natural;

   --  Decode the slice whose start code is Code. S starts after the code and ends with the slice. Valid is False for
   --  damage.
   procedure Decode_Slice
     (S     : in out MPEG4_Bits.Bit_Source;
      Item  : in out Store;
      Setup : Picture_Setup;
      Code  : Positive;
      Valid : out Boolean);

   --  Repeat the lines of field From in the other one, whose picture is missing.
   procedure Fill_Field (Item : in out Store; Target : Slot; From : Parity);

end Videolib.Internal.Codecs.MPEG2_Pictures;
