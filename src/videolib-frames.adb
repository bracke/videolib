with Videolib.Internal.Frame_Bridge;

package body Videolib.Frames is

   use type Ada.Streams.Stream_Element_Offset;
   use Videolib.Pixel_Formats;

   function Null_Frame return Frame is ((Data => <>, Storage => Videolib.Internal.Buffers.Null_Buffer));

   function Is_Null (Item : Frame) return Boolean is (Item.Storage.Is_Null);

   function Info (Item : Frame) return Frame_Info is (Item.Data);

   procedure Retain (Item : Frame; Copy : out Frame) is
   begin
      Copy := Item;
   end Retain;

   procedure Release (Item : in out Frame) is
   begin
      Item.Storage.Clear;
      Item.Data := (others => <>);
   end Release;

   function Use_Count (Item : Frame) return Natural is (Item.Storage.Use_Count);

   function Storage_Bytes (Item : Frame) return Byte_Count is (Item.Storage.Length);

   procedure Read_Plane
     (Item    : Frame;
      Plane   : Videolib.Pixel_Formats.Plane_Number;
      Process : not null access procedure
        (Data : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout))
   is
      P     : constant Plane_Layout := Item.Data.Layout.Planes (Plane);
      First : constant Byte_Offset := Byte_Offset (P.Offset) + 1;
      Last  : constant Byte_Offset :=
        Byte_Offset (P.Offset + Byte_Count (P.Height - 1) * P.Stride + P.Row_Bytes);
   begin
      Process (Item.Storage.Data (First .. Last), P);
   end Read_Plane;

   function Sample (Item : Frame; Plane : Videolib.Pixel_Formats.Plane_Number; X, Y : Natural) return Natural is
      P     : constant Plane_Layout := Item.Data.Layout.Planes (Plane);
      Index : Byte_Offset;
   begin
      if Y >= P.Height then
         raise Constraint_Error with "row outside the plane";
      end if;
      if Plane_Count (Item.Data.Layout.Format) = 1 and then Item.Data.Layout.Format in Packed_Format then
         if Byte_Count (X) >= P.Row_Bytes then
            raise Constraint_Error with "byte column outside the plane";
         end if;
         Index := Byte_Offset (P.Offset + Byte_Count (Y) * P.Stride + Byte_Count (X)) + 1;
         return Natural (Item.Storage.Data (Index));
      end if;
      if X >= P.Width then
         raise Constraint_Error with "column outside the plane";
      end if;
      Index := Byte_Offset (P.Offset + Byte_Count (Y) * P.Stride + Byte_Count (X) * Byte_Count (P.Element_Bytes)) + 1;
      if P.Element_Bytes = 2 then
         return Natural (Item.Storage.Data (Index)) + 256 * Natural (Item.Storage.Data (Index + 1));
      else
         return Natural (Item.Storage.Data (Index));
      end if;
   end Sample;

   procedure Copy_Plane
     (Item          : Frame;
      Plane         : Videolib.Pixel_Formats.Plane_Number;
      Target        : out Byte_Array;
      Target_Stride : Byte_Count;
      Status        : out Status_Code)
   is
      P : constant Plane_Layout := Item.Data.Layout.Planes (Plane);
   begin
      if Target_Stride < P.Row_Bytes
        or else Target_Stride > Byte_Count (Target'Length)
        or else Byte_Count (Target'Length) < Byte_Count (P.Height - 1) * Target_Stride + P.Row_Bytes
      then
         Status := Invalid_Argument;
         return;
      end if;
      for Row in 0 .. P.Height - 1 loop
         declare
            From : constant Byte_Offset := Byte_Offset (P.Offset + Byte_Count (Row) * P.Stride) + 1;
            To   : constant Byte_Offset := Target'First + Byte_Offset (Byte_Count (Row) * Target_Stride);
            Size : constant Byte_Offset := Byte_Offset (P.Row_Bytes);
         begin
            Target (To .. To + Size - 1) := Item.Storage.Data (From .. From + Size - 1);
         end;
      end loop;
      Status := Ok;
   end Copy_Plane;

   function Make
     (Info : Frame_Info; Storage : Videolib.Internal.Buffers.Shared_Buffer) return Frame is
   begin
      if not Videolib.Pixel_Formats.Is_Valid (Info.Layout, Storage.Length) then
         raise Program_Error with "frame storage does not match its layout";
      end if;
      return (Data => Info, Storage => Storage);
   end Make;

   function Storage_Of (Item : Frame) return Videolib.Internal.Buffers.Shared_Buffer is (Item.Storage);

   procedure Update (Item : in out Frame; Info : Frame_Info) is
   begin
      if Info.Layout /= Item.Data.Layout then
         raise Program_Error with "frame layout may not change";
      end if;
      Item.Data := Info;
   end Update;

begin
   Videolib.Internal.Frame_Bridge.Make_Hook := Make'Access;
   Videolib.Internal.Frame_Bridge.Storage_Hook := Storage_Of'Access;
   Videolib.Internal.Frame_Bridge.Update_Hook := Update'Access;
end Videolib.Frames;
