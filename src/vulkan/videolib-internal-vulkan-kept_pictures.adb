with Ada.Streams;
with Ada.Unchecked_Deallocation;

package body Videolib.Internal.Vulkan.Kept_Pictures is

   use type Byte_Offset;
   use type Devices.Verdict;

   procedure Free is new Ada.Unchecked_Deallocation (Pool, Pool_Access);

   function Device_Of (Item : Kept_Picture) return Devices.Device_Access is (Item.Home.Device);
   function Area_Of (Item : Kept_Picture) return Stores.Buffer is (Item.Area);
   function Shape_Of (Item : Kept_Picture) return Geometry is (Item.Shape);

   procedure Make (Item : out Pool_Access; Device : Devices.Device_Access; Account : Memory_Budget.Account) is
   begin
      Item := new Pool;
      Item.Account := Account;
      Item.Device := Device;
      Devices.Share (Device);
   end Make;

   --  Free the pool when nobody uses it any more. The caller has its door, which goes with it.
   procedure End_Or_Give (Item : in out Pool_Access) is
   begin
      if Item.Left and then Item.Lent = 0 then
         for K in 1 .. Item.Count loop
            Stores.Free (Item.Device.all, Item.Account, Item.Spare (K));
         end loop;
         Devices.Release (Item.Device);
         Item.Door.Give;
         Free (Item);
      else
         Item.Door.Give;
      end if;
   end End_Or_Give;

   procedure Leave (Item : in out Pool_Access) is
   begin
      if Item /= null then
         Item.Door.Take;
         Item.Left := True;
         End_Or_Give (Item);
         Item := null;
      end if;
   end Leave;

   overriding procedure Finalize (Item : in out Kept_Picture) is
      Home : Pool_Access := Item.Home;
   begin
      if Home = null then
         return;
      end if;
      Item.Home := null;
      Home.Door.Take;
      Home.Lent := Home.Lent - 1;
      if not Home.Left and then Home.Count < Max_Spare then
         Home.Count := Home.Count + 1;
         Home.Spare (Home.Count) := Item.Area;
      else
         Stores.Free (Home.Device.all, Home.Account, Item.Area);
      end if;
      End_Or_Give (Home);
   end Finalize;

   procedure Take
     (Item  : not null Pool_Access;
      Area  : in out Stores.Buffer;
      Size  : Unsigned_64;
      Usage : Unsigned_32;
      Shape : Geometry;
      Kept  : out Buffers.Late_Access)
   is
      Next   : Stores.Buffer;
      Result : Devices.Verdict := Devices.Fine;
   begin
      Kept := null;
      Item.Door.Take;
      if Item.Lent < Max_Lent then
         if Item.Count > 0 then
            Next := Item.Spare (Item.Count);
            Item.Spare (Item.Count) := (others => <>);
            Item.Count := Item.Count - 1;
         elsif Memory_Budget.Live (Item.Account) + Byte_Count (Size) > Memory_Budget.Limit (Item.Account) / 2 then
            Result := Devices.No_Room;
         end if;
         if Result = Devices.Fine then
            Stores.Provide (Item.Device.all, Item.Account, Size, Usage, Stores.From_Card, Next, Result);
         end if;
         if Result = Devices.Fine then
            Kept := new Kept_Picture;
            Kept_Picture (Kept.all).Home := Item;
            Kept_Picture (Kept.all).Area := Area;
            Kept_Picture (Kept.all).Shape := Shape;
            Item.Lent := Item.Lent + 1;
            Area := Next;
         end if;
      end if;
      Item.Door.Give;
   end Take;

   overriding procedure Fill (From : in out Kept_Picture; Target : in out Byte_Array) is
   begin
      Copy (From.Area.Place, From.Shape, Target);
   end Fill;

   procedure Copy (Samples : System.Address; Shape : Geometry; Target : in out Byte_Array) is
      use Videolib.Pixel_Formats;
      Layout : Frame_Layout renames Shape.Layout;
      Source : Byte_Array
        (0 .. Byte_Offset (Shape.Chroma + Unsigned_64 (Layout.Planes (2).Height) * Shape.Stride) - 1)
        with Import, Address => Samples;
      Stride : constant Byte_Offset := Byte_Offset (Shape.Stride);
      Luma   : constant Byte_Offset := Byte_Offset (Shape.Luma);
      Chroma : constant Byte_Offset := Byte_Offset (Shape.Chroma);

      --  The first byte of a row of the frame.
      function Row_Of (P : Plane_Number; Row : Natural) return Byte_Offset is
        (Target'First + Byte_Offset (Layout.Planes (P).Offset + Byte_Count (Row) * Layout.Planes (P).Stride));

      --  Store the sample of two bytes at Place, shifted down.
      procedure Put (To, Place : Byte_Offset) is
         Value : constant Unsigned_16 :=
           Shift_Right (Unsigned_16 (Source (Place)) or Shift_Left (Unsigned_16 (Source (Place + 1)), 8),
                        Shape.Shift);
      begin
         Target (To) := Ada.Streams.Stream_Element (Value and 255);
         Target (To + 1) := Ada.Streams.Stream_Element (Shift_Right (Value, 8));
      end Put;
   begin
      for Row in 0 .. Layout.Planes (1).Height - 1 loop
         declare
            At_Row : constant Byte_Offset := Luma + Byte_Offset (Row) * Stride;
            To     : constant Byte_Offset := Row_Of (1, Row);
            Width  : constant Byte_Offset := Byte_Offset (Layout.Planes (1).Width);
         begin
            if Shape.Shift = 0 then
               Target (To .. To + Width - 1) := Source (At_Row .. At_Row + Width - 1);
            else
               for X in 0 .. Width - 1 loop
                  Put (To + 2 * X, At_Row + 2 * X);
               end loop;
            end if;
         end;
      end loop;
      for Row in 0 .. Layout.Planes (2).Height - 1 loop
         declare
            At_Row : constant Byte_Offset := Chroma + Byte_Offset (Row) * Stride;
            To     : constant Byte_Offset := Row_Of (2, Row);
            To_Cr  : constant Byte_Offset := Row_Of (3, Row);
         begin
            for X in 0 .. Byte_Offset (Layout.Planes (2).Width) - 1 loop
               if Shape.Shift = 0 then
                  Target (To + X) := Source (At_Row + 2 * X);
                  Target (To_Cr + X) := Source (At_Row + 2 * X + 1);
               else
                  Put (To + 2 * X, At_Row + 4 * X);
                  Put (To_Cr + 2 * X, At_Row + 4 * X + 2);
               end if;
            end loop;
         end;
      end loop;
   end Copy;

end Videolib.Internal.Vulkan.Kept_Pictures;
