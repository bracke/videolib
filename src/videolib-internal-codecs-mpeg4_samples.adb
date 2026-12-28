package body Videolib.Internal.Codecs.MPEG4_Samples is

   function Clip (Value : Term) return Unsigned_8 is
     (if Value < 0 then 0 elsif Value > 255 then 255 else Unsigned_8 (Value));

   type Long_Term is new Integer_64;
   pragma Provide_Shift_Operators (Long_Term);

   function Floor (Value : Integer_64; Count : Natural) return Integer_64 is
     (Integer_64 (Shift_Right_Arithmetic (Long_Term (Value), Count)));

   ---------------------------------------------------------------------------------------------------------------
   --  Inverse transform: the definition, split into its even and odd parts, in two passes. The constants are
   --  2048 * sqrt (2) * cos (K * pi / 16). No sum can overflow for coefficients of 12 bits: the constants that
   --  meet in one add up to less than 15400.

   C1 : constant := 2_841;
   C2 : constant := 2_676;
   C3 : constant := 2_408;
   C4 : constant := 2_048;
   C5 : constant := 1_609;
   C6 : constant := 1_108;
   C7 : constant := 565;

   type Work_Block is array (Natural range 0 .. 63) of Term;

   procedure Pass
     (Data : in out Work_Block; From : Natural; Step : Positive; Half : Term; Shift : Natural) with Inline;

   procedure Pass
     (Data : in out Work_Block; From : Natural; Step : Positive; Half : Term; Shift : Natural)
   is
      A0 : constant Term := Data (From);
      A1 : constant Term := Data (From + Step);
      A2 : constant Term := Data (From + 2 * Step);
      A3 : constant Term := Data (From + 3 * Step);
      A4 : constant Term := Data (From + 4 * Step);
      A5 : constant Term := Data (From + 5 * Step);
      A6 : constant Term := Data (From + 6 * Step);
      A7 : constant Term := Data (From + 7 * Step);

      Sum  : constant Term := C4 * (A0 + A4) + Half;
      Diff : constant Term := C4 * (A0 - A4) + Half;
      E0   : constant Term := C2 * A2 + C6 * A6;
      E1   : constant Term := C6 * A2 - C2 * A6;
      O0   : constant Term := C1 * A1 + C3 * A3 + C5 * A5 + C7 * A7;
      O1   : constant Term := C3 * A1 - C7 * A3 - C1 * A5 - C5 * A7;
      O2   : constant Term := C5 * A1 - C1 * A3 + C7 * A5 + C3 * A7;
      O3   : constant Term := C7 * A1 - C5 * A3 + C3 * A5 - C1 * A7;

      function Scaled (Value : Term) return Term is (Shift_Right_Arithmetic (Value, Shift));
   begin
      Data (From) := Scaled (Sum + E0 + O0);
      Data (From + 7 * Step) := Scaled (Sum + E0 - O0);
      Data (From + Step) := Scaled (Diff + E1 + O1);
      Data (From + 6 * Step) := Scaled (Diff + E1 - O1);
      Data (From + 2 * Step) := Scaled (Diff - E1 + O2);
      Data (From + 5 * Step) := Scaled (Diff - E1 - O2);
      Data (From + 3 * Step) := Scaled (Sum - E0 + O3);
      Data (From + 4 * Step) := Scaled (Sum - E0 - O3);
   end Pass;

   procedure Transform (Block : Coefficient_Block; Result : out Difference_Block) is
      Data : Work_Block;
      Flat : Boolean := True;
   begin
      for I in Block'Range loop
         Data (I) := Block (I);
         Flat := Flat and (I = 0 or else Block (I) = 0);
      end loop;
      if Flat then
         Result := [others => Shift_Right_Arithmetic (Data (0) + 4, 3)];
         return;
      end if;
      for Row in 0 .. 7 loop
         Pass (Data, 8 * Row, 1, 2 ** 7, 8);
      end loop;
      for Column in 0 .. 7 loop
         Pass (Data, Column, 8, 2 ** 16, 17);
      end loop;
      for I in Result'Range loop
         Result (I) := Data (I);
      end loop;
   end Transform;

   procedure Put (Block : Difference_Block; Plane : in out Pixel_Array; At_Sample : Natural; Stride : Positive) is
   begin
      for Row in 0 .. 7 loop
         for Column in 0 .. 7 loop
            Plane (At_Sample + Row * Stride + Column) := Clip (Block (8 * Row + Column));
         end loop;
      end loop;
   end Put;

   procedure Add (Block : Difference_Block; Plane : in out Pixel_Array; At_Sample : Natural; Stride : Positive) is
   begin
      for Row in 0 .. 7 loop
         for Column in 0 .. 7 loop
            declare
               P : Unsigned_8 renames Plane (At_Sample + Row * Stride + Column);
            begin
               P := Clip (Term (P) + Block (8 * Row + Column));
            end;
         end loop;
      end loop;
   end Add;

   ---------------------------------------------------------------------------------------------------------------
   --  Motion compensation. The samples a block needs are first copied to a window, the ones outside the plane
   --  replaced by the nearest inside.

   Window_Stride : constant := 17;
   subtype Window is Pixel_Array (0 .. 17 * Window_Stride - 1);

   procedure Load
     (Source : Pixel_Array; View : Plane_View; X, Y : Integer; Width, Rows : Positive; Result : out Window)
     with Pre => Width <= 17 and then Rows <= 17;

   procedure Load
     (Source : Pixel_Array; View : Plane_View; X, Y : Integer; Width, Rows : Positive; Result : out Window)
   is
      Inside : constant Boolean := X >= 0 and then X + Width <= View.Width;
   begin
      for Row in 0 .. Rows - 1 loop
         declare
            Line : constant Natural :=
              View.Stride * Integer'Max (0, Integer'Min (View.Height - 1, View.Step * (Y + Row) + View.Parity));
            To   : constant Natural := Row * Window_Stride;
         begin
            if Inside then
               Result (To .. To + Width - 1) := Source (Line + X .. Line + X + Width - 1);
            else
               for Column in 0 .. Width - 1 loop
                  Result (To + Column) :=
                    Source (Line + Integer'Max (0, Integer'Min (View.Width - 1, X + Column)));
               end loop;
            end if;
         end;
      end loop;
   end Load;

   procedure Fetch_Half
     (Source   : Pixel_Array;
      View     : Plane_View;
      X, Y     : Place;
      Width    : Block_Side;
      Rows     : Block_Side;
      Rounding : Natural;
      Result   : in out Prediction;
      To       : Natural := 0)
   is
      Half_X : constant Natural := X mod 2;
      Half_Y : constant Natural := Y mod 2;
      Area   : Window;
      Two    : constant Unsigned_32 := Unsigned_32 (1 - Rounding);
      Four   : constant Unsigned_32 := Unsigned_32 (2 - Rounding);

      function At_Place (I : Natural) return Unsigned_32 is (Unsigned_32 (Area (I)));
   begin
      Load (Source, View, (X - Half_X) / 2, (Y - Half_Y) / 2, Width + Half_X, Rows + Half_Y, Area);
      for Row in 0 .. Rows - 1 loop
         declare
            F : constant Natural := Row * Window_Stride;
            T : constant Natural := To + Row * Prediction_Stride;
         begin
            if Half_X = 0 and then Half_Y = 0 then
               Result (T .. T + Width - 1) := Area (F .. F + Width - 1);
            elsif Half_Y = 0 then
               for I in 0 .. Width - 1 loop
                  Result (T + I) := Unsigned_8 ((At_Place (F + I) + At_Place (F + I + 1) + Two) / 2);
               end loop;
            elsif Half_X = 0 then
               for I in 0 .. Width - 1 loop
                  Result (T + I) := Unsigned_8 ((At_Place (F + I) + At_Place (F + I + Window_Stride) + Two) / 2);
               end loop;
            else
               for I in 0 .. Width - 1 loop
                  Result (T + I) :=
                    Unsigned_8
                      ((At_Place (F + I) + At_Place (F + I + 1) + At_Place (F + I + Window_Stride)
                        + At_Place (F + I + Window_Stride + 1) + Four) / 4);
               end loop;
            end if;
         end;
      end loop;
   end Fetch_Half;

   --  Interpolate one line of Count + 1 samples, Step apart, at a position of Phase quarters: the filter
   --  (-1, 3, -6, 20, 20, -6, 3, -1) / 32 for the half, its mean with the nearer sample for the quarters.
   procedure Filter_Line
     (Area : in out Window; From : Natural; Step : Positive; Count : Block_Side; Phase : Natural; Rounding : Natural)
   is
      type Line is array (Integer range -3 .. 20) of Term;
      L : Line := [others => 0];
   begin
      for I in 0 .. Count loop
         L (I) := Term (Area (From + I * Step));
      end loop;
      for I in 1 .. 3 loop
         L (-I) := L (I - 1);
         L (Count + I) := L (Count + 1 - I);
      end loop;
      for I in 0 .. Count - 1 loop
         declare
            Half : constant Unsigned_8 :=
              Clip (Shift_Right_Arithmetic
                      (20 * (L (I) + L (I + 1)) - 6 * (L (I - 1) + L (I + 2)) + 3 * (L (I - 2) + L (I + 3))
                       - (L (I - 3) + L (I + 4)) + 16 - Term (Rounding), 5));
         begin
            Area (From + I * Step) :=
              (case Phase is
                  when 1      => Unsigned_8 ((L (I) + Term (Half) + 1 - Term (Rounding)) / 2),
                  when 3      => Unsigned_8 ((L (I + 1) + Term (Half) + 1 - Term (Rounding)) / 2),
                  when others => Half);
         end;
      end loop;
   end Filter_Line;

   procedure Fetch_Quarter
     (Source   : Pixel_Array;
      View     : Plane_View;
      X, Y     : Place;
      Width    : Block_Side;
      Rows     : Block_Side;
      Rounding : Natural;
      Result   : in out Prediction;
      To       : Natural := 0)
   is
      Phase_X : constant Natural := X mod 4;
      Phase_Y : constant Natural := Y mod 4;
      More_X  : constant Natural := (if Phase_X > 0 then 1 else 0);
      More_Y  : constant Natural := (if Phase_Y > 0 then 1 else 0);
      Area    : Window;
   begin
      Load (Source, View, (X - Phase_X) / 4, (Y - Phase_Y) / 4, Width + More_X, Rows + More_Y, Area);
      if Phase_X > 0 then
         for Row in 0 .. Rows + More_Y - 1 loop
            Filter_Line (Area, Row * Window_Stride, 1, Width, Phase_X, Rounding);
         end loop;
      end if;
      if Phase_Y > 0 then
         for Column in 0 .. Width - 1 loop
            Filter_Line (Area, Column, Window_Stride, Rows, Phase_Y, Rounding);
         end loop;
      end if;
      for Row in 0 .. Rows - 1 loop
         Result (To + Row * Prediction_Stride .. To + Row * Prediction_Stride + Width - 1) :=
           Area (Row * Window_Stride .. Row * Window_Stride + Width - 1);
      end loop;
   end Fetch_Quarter;

   procedure Fetch_Warped
     (Source   : Pixel_Array;
      View     : Plane_View;
      From     : Warp_Position;
      Side     : Block_Side;
      Rounding : Natural;
      Result   : in out Prediction)
   is
      Unit  : constant Integer_64 := 2 ** From.Accuracy;
      Round : constant Integer_64 := 2 ** (2 * From.Accuracy - 1) - Integer_64 (Rounding);

      function Sample (Column, Row : Integer_64) return Integer_64 is
        (Integer_64
           (Source
              (View.Stride * Natural (Integer_64'Max (0, Integer_64'Min (Integer_64 (View.Height) - 1, Row)))
               + Natural (Integer_64'Max (0, Integer_64'Min (Integer_64 (View.Width) - 1, Column))))));
   begin
      for J in 0 .. Side - 1 loop
         for I in 0 .. Side - 1 loop
            declare
               At_X : constant Integer_64 :=
                 Floor (From.X + From.Dxx * Integer_64 (I) + From.Dxy * Integer_64 (J), From.Shift);
               At_Y : constant Integer_64 :=
                 Floor (From.Y + From.Dyx * Integer_64 (I) + From.Dyy * Integer_64 (J), From.Shift);
               Fx   : constant Integer_64 := At_X mod Unit;
               Fy   : constant Integer_64 := At_Y mod Unit;
               Px   : constant Integer_64 := (At_X - Fx) / Unit;
               Py   : constant Integer_64 := (At_Y - Fy) / Unit;
            begin
               Result (J * Prediction_Stride + I) :=
                 Unsigned_8
                   (((Unit - Fy) * ((Unit - Fx) * Sample (Px, Py) + Fx * Sample (Px + 1, Py))
                     + Fy * ((Unit - Fx) * Sample (Px, Py + 1) + Fx * Sample (Px + 1, Py + 1)) + Round)
                    / (Unit * Unit));
            end;
         end loop;
      end loop;
   end Fetch_Warped;

   procedure Average (Into : in out Prediction; Other : Prediction) is
   begin
      for I in Into'Range loop
         Into (I) := Unsigned_8 ((Unsigned_16 (Into (I)) + Unsigned_16 (Other (I)) + 1) / 2);
      end loop;
   end Average;

end Videolib.Internal.Codecs.MPEG4_Samples;
