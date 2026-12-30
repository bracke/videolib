package body Videolib.Internal.Picture_Samples is

   use Videolib.Pixel_Formats;
   use type Byte_Offset;

   function Shape_Of (Format : Pixel_Format) return Shape is
      Deep   : constant Boolean := Is_Deep (Format);
      Step   : constant Byte_Count := (if Deep then 2 else 1);
      Alpha  : constant Boolean := Has_Alpha (Format);
      Result : Shape;

      --  The bytes of an element of a packed format with these colours; alpha is the last.
      function Packed (Red, Green, Blue, Size : Byte_Count) return Places is
        ([1 => (1, Green * Step, Size), 2 => (1, Blue * Step, Size), 3 => (1, Red * Step, Size),
          4 => (1, 3 * Step, Size)]);
   begin
      Result.Deep := Deep;
      Result.Model := (if Is_Gray (Format) then Gray elsif Is_YCbCr (Format) then YCbCr else RGB);
      Result.Has := [1 => True, 2 | 3 => Result.Model /= Gray, 4 => Alpha];
      Result.Log2_H := Chroma_Shift_X (Format);
      Result.Log2_V := Chroma_Shift_Y (Format);
      case Format is
         when Planar_Format =>
            for C in Component loop
               Result.Where_Is (C) := (Plane_Number (if C = 4 and then Is_Gray (Format) then 2 else C), 0, Step);
            end loop;
         when RGB_24 => Result.Where_Is := Packed (0, 1, 2, 3);
         when BGR_24 => Result.Where_Is := Packed (2, 1, 0, 3);
         when RGBX_32 | RGBA_32 => Result.Where_Is := Packed (0, 1, 2, 4);
         when BGRX_32 | BGRA_32 => Result.Where_Is := Packed (2, 1, 0, 4);
         when RGBA_64 => Result.Where_Is := Packed (0, 1, 2, 8);
         when YUYV_422 =>
            Result.Log2_H := 1;
            Result.Log2_V := 0;
            Result.Where_Is := [1 => (1, 0, 2), 2 => (1, 1, 4), 3 => (1, 3, 4), 4 => (1, 0, 1)];
      end case;
      return Result;
   end Shape_Of;

   function Is_Fewer (S : Shape; C : Component) return Boolean is (S.Model = YCbCr and then C in 2 .. 3);

   function Part (Size, Shift : Natural) return Positive is ((Size + 2 ** Shift - 1) / 2 ** Shift);

   function Columns (Info : Videolib.Frames.Frame_Info; S : Shape; C : Component) return Positive is
     (if Is_Fewer (S, C) then Part (Info.Visible_Width, S.Log2_H) else Info.Visible_Width);

   function Rows (Info : Videolib.Frames.Frame_Info; S : Shape; C : Component) return Positive is
     (if Is_Fewer (S, C) then Part (Info.Visible_Height, S.Log2_V) else Info.Visible_Height);

   function Aligned (Info : Videolib.Frames.Frame_Info; S : Shape) return Boolean is
     (Info.Crop_Left mod 2 ** S.Log2_H = 0 and then Info.Crop_Top mod 2 ** S.Log2_V = 0);

   procedure Read_Row
     (Storage : Buffers.Shared_Buffer;
      Info    : Videolib.Frames.Frame_Info;
      S       : Shape;
      C       : Component;
      Row     : Natural;
      First   : Natural;
      Into    : out Sample_Row)
   is
      Data   : Byte_Array renames Buffers.Data (Storage).all;
      P      : Place renames S.Where_Is (C);
      Layout : Plane_Layout renames Info.Layout.Planes (P.Plane);
      Left   : constant Natural := (if Is_Fewer (S, C) then Info.Crop_Left / 2 ** S.Log2_H else Info.Crop_Left);
      Top    : constant Natural := (if Is_Fewer (S, C) then Info.Crop_Top / 2 ** S.Log2_V else Info.Crop_Top);
      Step   : constant Byte_Offset := Byte_Offset (P.Step);
      From   : Byte_Offset :=
        Data'First + Byte_Offset (Layout.Offset + Byte_Count (Top + Row) * Layout.Stride + P.Shift
                                  + Byte_Count (Left + First) * P.Step);
   begin
      if S.Deep then
         for V of Into loop
            V := Unsigned_16 (Data (From)) or Shift_Left (Unsigned_16 (Data (From + 1)), 8);
            From := From + Step;
         end loop;
      else
         for V of Into loop
            V := Unsigned_16 (Data (From));
            From := From + Step;
         end loop;
      end if;
   end Read_Row;

end Videolib.Internal.Picture_Samples;
