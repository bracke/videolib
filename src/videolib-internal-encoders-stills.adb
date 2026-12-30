with Interfaces;
with Videolib.Internal.Buffers;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Picture_Samples;

package body Videolib.Internal.Encoders.Stills is

   use Interfaces;
   use Videolib.Colour;

   package Samples renames Videolib.Internal.Picture_Samples;
   use type Samples.Colour_Model;

   function Rounded_Up (V, To : Positive) return Positive is ((V + To - 1) / To * To);

   function Size_Of (Width, Height : Positive; Block : Positive) return Byte_Count is
     (Byte_Count (Rounded_Up (Width, Block)) * Byte_Count (Rounded_Up (Height, Block)) * 3 / 2);

   procedure Allocate (S : in out Still; Width, Height : Positive; Block : Positive) is
   begin
      Free (S);
      S.Width := Width;
      S.Height := Height;
      S.Wide := Rounded_Up (Width, Block);
      S.High := Rounded_Up (Height, Block);
      S.Planes (0) := new Pixel_Array (0 .. S.Wide * S.High - 1);
      S.Planes (1) := new Pixel_Array (0 .. S.Wide * S.High / 4 - 1);
      S.Planes (2) := new Pixel_Array (0 .. S.Wide * S.High / 4 - 1);
   end Allocate;

   procedure Free (S : in out Still) is
   begin
      for P of S.Planes loop
         Release (P);
      end loop;
   end Free;

   function Colours_Of (Like : Videolib.Frames.Frame_Info) return Colour_Description is
      Result : Colour_Description := Like.Colour;
   begin
      if Samples.Shape_Of (Like.Layout.Format).Model = Samples.RGB then
         Result.Matrix := (if Like.Visible_Height >= 720 then BT709_Matrix else BT601_Matrix);
         Result.Sample_Range := Limited_Range;
         if Result.Primaries = Unknown_Primaries then
            Result.Primaries := BT709_Primaries;
         end if;
         if Result.Transfer = Unknown_Transfer then
            Result.Transfer := SRGB_Transfer;
         end if;
      end if;
      Result.Location := Left_Location;
      return Result;
   end Colours_Of;

   procedure Take (S : in out Still; Frame : Videolib.Frames.Frame) is
      Info    : constant Videolib.Frames.Frame_Info := Frame.Info;
      Storage : constant Buffers.Shared_Buffer := Frame_Bridge.Storage (Frame);
      Shape   : constant Samples.Shape := Samples.Shape_Of (Info.Layout.Format);
      Bits    : constant Positive := (if Shape.Deep then Info.Layout.Bit_Depth else 8);
      Half_W  : constant Positive := (S.Width + 1) / 2;
      Half_H  : constant Positive := (S.Height + 1) / 2;

      --  To 8 bits, rounded.
      function Narrowed (V : Unsigned_16) return Unsigned_8 is
        (if Bits = 8 then Unsigned_8 (V and 255)
         else Unsigned_8
           (Unsigned_32'Min (255, Shift_Right (Unsigned_32 (V) + 2 ** (Bits - 9), Bits - 8))));

      procedure Put_Row (P : Plane_Index; Row : Natural; Values : Pixel_Array) is
         Stride : constant Positive := Stride_Of (S, P);
         First  : constant Natural := Row * Stride;
      begin
         S.Planes (P) (First .. First + Values'Length - 1) := Values;
         S.Planes (P) (First + Values'Length .. First + Stride - 1) := [others => Values (Values'Last)];
      end Put_Row;

      procedure Read (C : Samples.Component; Row : Natural; Into : out Samples.Sample_Row) is
         Count : constant Positive := Samples.Columns (Info, Shape, C);
         Rows  : constant Positive := Samples.Rows (Info, Shape, C);
         Whole : Samples.Sample_Row (0 .. Count - 1);
      begin
         Samples.Read_Row (Storage, Info, Shape, C, Natural'Min (Row, Rows - 1), 0, Whole);
         if Into'Length <= Count then
            Into := Whole (0 .. Into'Length - 1);
         else
            Into (Into'First .. Into'First + Count - 1) := Whole;
            Into (Into'First + Count .. Into'Last) := [others => Whole (Count - 1)];
         end if;
      end Read;

      --  A row of chroma at full resolution to half of it, beside the left one of two samples.
      type Wide_Row is array (Natural range <>) of Integer_32;

      procedure Halve (Row : Wide_Row; Into : out Wide_Row) is
      begin
         for X in Into'Range loop
            Into (X) := Row (Integer'Max (0, 2 * X - 1)) + 2 * Row (2 * X) + Row (Integer'Min (Row'Last, 2 * X + 1));
         end loop;
      end Halve;

      procedure Take_YCbCr is
         Line : Samples.Sample_Row (0 .. S.Width - 1);
         Out_Line : Pixel_Array (0 .. S.Width - 1);
         Thin     : Pixel_Array (0 .. Half_W - 1);
      begin
         for Y in 0 .. S.Height - 1 loop
            Read (1, Y, Line);
            for X in Line'Range loop
               Out_Line (X) := Narrowed (Line (X));
            end loop;
            Put_Row (0, Y, Out_Line);
         end loop;
         for C in 1 .. 2 loop
            for Y in 0 .. Half_H - 1 loop
               if Shape.Model = Samples.Gray then
                  Thin := [others => 128];
               else
                  declare
                     Count : constant Positive :=
                       (case Shape.Log2_H is
                           when 0 => S.Width, when 1 => Half_W, when others => (Half_W + 1) / 2 + 1);
                     Upper, Lower : Samples.Sample_Row (0 .. Count - 1);
                     A, B : Wide_Row (0 .. Count - 1);
                     Up, Down : Wide_Row (0 .. Half_W - 1);
                     Raise_By : constant Integer_32 := 2 ** (Bits - 8 + 3);
                  begin
                     case Shape.Log2_V is
                        when 0 =>
                           Read (C + 1, 2 * Y, Upper);
                           Read (C + 1, Natural'Min (2 * Y + 1, S.Height - 1), Lower);
                        when 1 =>
                           Read (C + 1, Y, Upper);
                           Lower := Upper;
                        when others =>
                           Read (C + 1, Y / 2, Upper);
                           Read (C + 1, (if Y mod 2 = 0 then Integer'Max (0, Y / 2 - 1) else Y / 2 + 1), Lower);
                           --  Three quarters of the nearer row.
                           for X in Upper'Range loop
                              Lower (X) := (Upper (X) + Lower (X) + 1) / 2;
                           end loop;
                     end case;
                     for X in A'Range loop
                        A (X) := Integer_32 (Upper (X));
                        B (X) := Integer_32 (Lower (X));
                     end loop;
                     case Shape.Log2_H is
                        when 0 =>
                           Halve (A, Up);
                           Halve (B, Down);
                        when 1 =>
                           for X in Up'Range loop
                              Up (X) := 4 * A (X);
                              Down (X) := 4 * B (X);
                           end loop;
                        when others =>
                           for X in Up'Range loop
                              Up (X) := 2 * (A (X / 2) + A ((X + 1) / 2));
                              Down (X) := 2 * (B (X / 2) + B ((X + 1) / 2));
                           end loop;
                     end case;
                     for X in Thin'Range loop
                        Thin (X) := Unsigned_8
                          (Integer_32'Min (255, (Up (X) + Down (X) + Raise_By / 2) / Raise_By));
                     end loop;
                  end;
               end if;
               Put_Row (C, Y, Thin);
            end loop;
         end loop;
      end Take_YCbCr;

      procedure Take_RGB is
         Is_709 : constant Boolean := Colours_Of (Info).Matrix = BT709_Matrix;
         Red    : constant Long_Float := (if Is_709 then 0.2126 else 0.299);
         Blue   : constant Long_Float := (if Is_709 then 0.0722 else 0.114);
         Most   : constant Long_Float := Long_Float (2 ** Bits - 1);

         --  Factors in units of 2 ** -20, for levels of the limited range times 1 (luma) and 8 (chroma, two rows of
         --  four).
         function Fixed (V : Long_Float) return Integer_64 is (Integer_64 (V / Most * 2.0 ** 20));
         Y_R  : constant Integer_64 := Fixed (219.0 * Red);
         Y_B  : constant Integer_64 := Fixed (219.0 * Blue);
         Y_G  : constant Integer_64 := Fixed (219.0) - Y_R - Y_B;
         Cb_R : constant Integer_64 := Fixed (-112.0 * Red / (1.0 - Blue));
         Cb_B : constant Integer_64 := Fixed (112.0);
         Cb_G : constant Integer_64 := -Cb_R - Cb_B;
         Cr_B : constant Integer_64 := Fixed (-112.0 * Blue / (1.0 - Red));
         Cr_R : constant Integer_64 := Fixed (112.0);
         Cr_G : constant Integer_64 := -Cr_B - Cr_R;

         type Colour_Rows is array (1 .. 3) of Samples.Sample_Row (0 .. S.Width - 1);
         Line     : Colour_Rows;   --  G, B, R
         Out_Line : Pixel_Array (0 .. S.Width - 1);
         Sums     : array (1 .. 3) of Wide_Row (0 .. Half_W - 1) := [others => [others => 0]];
         Wide     : Wide_Row (0 .. S.Width - 1);
         Thin     : Wide_Row (0 .. Half_W - 1);
         Cb, Cr   : Pixel_Array (0 .. Half_W - 1);
         Again    : Positive;
      begin
         for Y in 0 .. S.Height - 1 loop
            --  The last row of an odd height counts twice for chroma.
            Again := (if Y = S.Height - 1 and then Y mod 2 = 0 then 2 else 1);
            for C in Line'Range loop
               Read (C, Y, Line (C));
               for X in Wide'Range loop
                  Wide (X) := Integer_32 (Line (C) (X));
               end loop;
               Halve (Wide, Thin);
               for X in Thin'Range loop
                  Sums (C) (X) := Sums (C) (X) + Integer_32 (Again) * Thin (X);
               end loop;
            end loop;
            for X in Out_Line'Range loop
               Out_Line (X) := Unsigned_8
                 ((Y_G * Integer_64 (Line (1) (X)) + Y_B * Integer_64 (Line (2) (X)) + Y_R * Integer_64 (Line (3) (X))
                   + 16 * 2 ** 20 + 2 ** 19) / 2 ** 20);
            end loop;
            Put_Row (0, Y, Out_Line);
            if Y mod 2 = 1 or else Again = 2 then
               for X in Cb'Range loop
                  Cb (X) := Unsigned_8
                    ((Cb_G * Integer_64 (Sums (1) (X)) + Cb_B * Integer_64 (Sums (2) (X))
                      + Cb_R * Integer_64 (Sums (3) (X)) + 128 * 2 ** 23 + 2 ** 22) / 2 ** 23);
                  Cr (X) := Unsigned_8
                    ((Cr_G * Integer_64 (Sums (1) (X)) + Cr_B * Integer_64 (Sums (2) (X))
                      + Cr_R * Integer_64 (Sums (3) (X)) + 128 * 2 ** 23 + 2 ** 22) / 2 ** 23);
               end loop;
               Put_Row (1, Y / 2, Cb);
               Put_Row (2, Y / 2, Cr);
               Sums := [others => [others => 0]];
            end if;
         end loop;
      end Take_RGB;
   begin
      if Shape.Model = Samples.RGB then
         Take_RGB;
      else
         Take_YCbCr;
      end if;
      for P in Plane_Index loop
         declare
            Stride : constant Positive := Stride_Of (S, P);
            Rows   : constant Positive := (if P = 0 then S.Height else Half_H);
         begin
            for Row in Rows .. (if P = 0 then S.High else S.High / 2) - 1 loop
               S.Planes (P) (Row * Stride .. Row * Stride + Stride - 1) :=
                 S.Planes (P) ((Rows - 1) * Stride .. Rows * Stride - 1);
            end loop;
         end;
      end loop;
   end Take;

end Videolib.Internal.Encoders.Stills;
