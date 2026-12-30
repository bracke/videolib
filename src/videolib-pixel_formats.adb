with Ada.Characters.Handling;

package body Videolib.Pixel_Formats is

   function Plane_Count (Format : Pixel_Format) return Plane_Number is
     (case Format is
         when Gray_8 | Gray_16 => 1,
         when Gray_Alpha_8 | Gray_Alpha_16 => 2,
         when YUV420_8 .. YUV410_8 | GBR_8 | GBR_16 => 3,
         when YUVA420_8 .. YUVA444_16 | GBRA_8 | GBRA_16 => 4,
         when Packed_Format => 1);

   function Is_YCbCr (Format : Pixel_Format) return Boolean is
     (Format in Gray_8 .. YUVA444_16 | YUYV_422);

   function Element_Bytes (Format : Pixel_Format) return Positive is
     (case Format is
         when Gray_8 | Gray_Alpha_8 | YUV420_8 .. YUV444_8 | YUV411_8 .. YUVA444_8 | GBR_8 | GBRA_8 => 1,
         when Gray_16 | Gray_Alpha_16 | YUV420_16 .. YUV444_16 | YUVA420_16 .. YUVA444_16 | GBR_16 | GBRA_16 => 2,
         when RGB_24 | BGR_24 => 3,
         when RGBX_32 | BGRX_32 | RGBA_32 | BGRA_32 => 4,
         when RGBA_64 => 8,
         when YUYV_422 => 2);

   function Chroma_Shift_X (Format : Pixel_Format) return Natural is
     (case Format is
         when YUV420_8 | YUV422_8 | YUV420_16 | YUV422_16 | YUYV_422 | YUVA420_8 | YUVA422_8 | YUVA420_16
            | YUVA422_16 => 1,
         when YUV411_8 | YUV410_8 => 2,
         when others => 0);

   function Chroma_Shift_Y (Format : Pixel_Format) return Natural is
     (case Format is
         when YUV420_8 | YUV440_8 | YUV420_16 | YUV440_16 | YUVA420_8 | YUVA420_16 => 1,
         when YUV410_8 => 2,
         when others => 0);

   function YUV_Format (Shift_X, Shift_Y : Natural; Deep : Boolean) return Pixel_Format is
   begin
      if Shift_X = 0 and then Shift_Y = 0 then
         return (if Deep then YUV444_16 else YUV444_8);
      elsif Shift_X = 0 then
         return (if Deep then YUV440_16 else YUV440_8);
      elsif Shift_Y = 0 then
         return (if Deep then YUV422_16 else YUV422_8);
      else
         return (if Deep then YUV420_16 else YUV420_8);
      end if;
   end YUV_Format;

   procedure Compute_Layout
     (Format    : Pixel_Format;
      Width     : Natural;
      Height    : Natural;
      Bit_Depth : Positive;
      Alignment : Positive;
      Layout    : out Frame_Layout;
      Status    : out Status_Code)
   is
      Element : constant Positive := Element_Bytes (Format);
      Offset  : Byte_Count := 0;
      Limit   : constant Byte_Count := 2 ** 46;

      function Power_Of_Two (Value : Positive) return Boolean is
        (Value in 1 | 2 | 4 | 8 | 16 | 32 | 64);
   begin
      Layout := (others => <>);
      Status := Ok;
      if Width = 0 or else Height = 0 or else not Power_Of_Two (Alignment)
        or else (Format = YUYV_422 and then Width mod 2 /= 0)
        or else (Is_Deep (Format) and then Bit_Depth not in 9 .. 16)
        or else (not Is_Deep (Format) and then Bit_Depth /= 8)
      then
         Status := Invalid_Argument;
         return;
      end if;
      Layout.Format := Format;
      Layout.Bit_Depth := Bit_Depth;
      Layout.Width := Width;
      Layout.Height := Height;
      for P in 1 .. Plane_Count (Format) loop
         declare
            Is_Chroma : constant Boolean := Videolib.Pixel_Formats.Is_Chroma (Format, P);
            Shift_X   : constant Natural := (if Is_Chroma then Chroma_Shift_X (Format) else 0);
            Shift_Y   : constant Natural := (if Is_Chroma then Chroma_Shift_Y (Format) else 0);
            --  Ceiling division without overflow at Natural'Last.
            W         : constant Natural := Width / 2 ** Shift_X + (if Width mod 2 ** Shift_X = 0 then 0 else 1);
            H         : constant Natural := Height / 2 ** Shift_Y + (if Height mod 2 ** Shift_Y = 0 then 0 else 1);
            Row       : constant Byte_Count := Byte_Count (W) * Byte_Count (Element);
            Stride    : constant Byte_Count :=
              (Row + Byte_Count (Alignment) - 1) / Byte_Count (Alignment) * Byte_Count (Alignment);
            Size      : Byte_Count;
         begin
            if Stride > Limit / Byte_Count (H) then
               Status := Over_Limit;
               return;
            end if;
            Size := Stride * Byte_Count (H);
            if Offset > Limit - Size then
               Status := Over_Limit;
               return;
            end if;
            Layout.Planes (P) :=
              (Width => W, Height => H, Element_Bytes => Element, Row_Bytes => Row, Stride => Stride,
               Offset => Offset);
            Offset := Offset + Size;
         end;
      end loop;
      Layout.Total_Bytes := Offset;
   end Compute_Layout;

   function Is_Valid (Layout : Frame_Layout; Storage_Length : Byte_Count) return Boolean is
      Count : constant Plane_Number := Plane_Count (Layout.Format);
      Limit : constant Byte_Count := 2 ** 46;

      --  The byte just past the plane's last row, or 0 when the arithmetic is out of range.
      function Plane_End (P : Plane_Layout) return Byte_Count is
      begin
         if P.Height = 0 or else P.Stride > Limit or else P.Offset > Limit or else P.Row_Bytes > P.Stride then
            return 0;
         end if;
         return P.Offset + Byte_Count (P.Height - 1) * P.Stride + P.Row_Bytes;
      end Plane_End;
   begin
      if Layout.Width = 0 or else Layout.Height = 0 then
         return False;
      end if;
      for I in 1 .. Count loop
         declare
            P : Plane_Layout renames Layout.Planes (I);
         begin
            if P.Width = 0 or else P.Height = 0 or else P.Element_Bytes /= Element_Bytes (Layout.Format)
              or else P.Row_Bytes /= Byte_Count (P.Width) * Byte_Count (P.Element_Bytes)
              or else Plane_End (P) = 0 or else Plane_End (P) > Storage_Length
            then
               return False;
            end if;
            --  Planes are disjoint as byte ranges [Offset, End).
            for J in 1 .. I - 1 loop
               declare
                  Q : Plane_Layout renames Layout.Planes (J);
               begin
                  if P.Offset < Plane_End (Q) and then Q.Offset < Plane_End (P) then
                     return False;
                  end if;
               end;
            end loop;
         end;
      end loop;
      return True;
   end Is_Valid;

   function Format_Image (Format : Pixel_Format) return String is
     (Ada.Characters.Handling.To_Lower (Pixel_Format'Image (Format)));

end Videolib.Pixel_Formats;
