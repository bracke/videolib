package body Videolib.Internal.Codecs.VC1_Samples is

   ---------------------------------------------------------------------------------------------------------------
   --  Transforms.

   type Line is array (Natural range 0 .. 7) of Term;

   --  One line times the matrix of 8 points; the caller rounds and shifts. The odd part is antisymmetric.
   procedure Eight (D : Line; R : out Line) is
      A : constant Term := 12 * (D (0) + D (4));
      B : constant Term := 12 * (D (0) - D (4));
      C : constant Term := 16 * D (2) + 6 * D (6);
      E : constant Term := 6 * D (2) - 16 * D (6);
      Even : constant Line := [A + C, B + E, B - E, A - C, others => 0];
      Odd  : constant Line :=
        [16 * D (1) + 15 * D (3) + 9 * D (5) + 4 * D (7),
         15 * D (1) - 4 * D (3) - 16 * D (5) - 9 * D (7),
         9 * D (1) - 16 * D (3) + 4 * D (5) + 15 * D (7),
         4 * D (1) - 9 * D (3) + 15 * D (5) - 16 * D (7),
         others => 0];
   begin
      for K in 0 .. 3 loop
         R (K) := Even (K) + Odd (K);
         R (7 - K) := Even (K) - Odd (K);
      end loop;
   end Eight;

   procedure Four (D : Line; R : out Line) is
      A : constant Term := 17 * (D (0) + D (2));
      B : constant Term := 17 * (D (0) - D (2));
      C : constant Term := 22 * D (1) + 10 * D (3);
      E : constant Term := 10 * D (1) - 22 * D (3);
   begin
      R := [A + C, B + E, B - E, A - C, others => 0];
   end Four;

   procedure Transform
     (Block : Coefficient_Block; First : Natural; Columns, Rows : Positive; Result : in out Difference_Block)
   is
      Middle : array (Natural range 0 .. 7) of Line := [others => [others => 0]];
      Input  : Line := [others => 0];
      Output : Line;
   begin
      for Row in 0 .. Rows - 1 loop
         for Column in 0 .. Columns - 1 loop
            Input (Column) := Block (First + 8 * Row + Column);
         end loop;
         if Columns = 8 then
            Eight (Input, Output);
         else
            Four (Input, Output);
         end if;
         for Column in 0 .. Columns - 1 loop
            Middle (Row) (Column) := Shift_Right_Arithmetic (Output (Column) + 4, 3);
         end loop;
      end loop;
      Input := [others => 0];
      for Column in 0 .. Columns - 1 loop
         for Row in 0 .. Rows - 1 loop
            Input (Row) := Middle (Row) (Column);
         end loop;
         if Rows = 8 then
            Eight (Input, Output);
            for Row in 4 .. 7 loop
               Output (Row) := Output (Row) + 1;
            end loop;
         else
            Four (Input, Output);
         end if;
         for Row in 0 .. Rows - 1 loop
            Result (First + 8 * Row + Column) := Shift_Right_Arithmetic (Output (Row) + 64, 7);
         end loop;
      end loop;
   end Transform;

   ---------------------------------------------------------------------------------------------------------------
   --  Motion compensation.

   --  The samples around a block, from one row and column before it to two after it.
   subtype Reach is Integer range -1 .. 17;
   type Work_Row is array (Reach) of Term;
   type Work_Area is array (Reach) of Work_Row;

   function Clip (Value : Term) return Unsigned_8 is (Unsigned_8 (Term'Max (0, Term'Min (255, Value))));

   --  The bicubic filter without rounding, for a shift of Part quarters.
   function Cubic (P1, P2, P3, P4 : Term; Part : Natural) return Term is
     (case Part is
         when 1      => 53 * P2 + 18 * P3 - 4 * P1 - 3 * P4,
         when 2      => 9 * (P2 + P3) - P1 - P4,
         when 3      => 18 * P2 + 53 * P3 - 3 * P1 - 4 * P4,
         when others => P2)
   with Inline;

   procedure Fetch
     (Source   : Pixel_Array;
      View     : Source_View;
      Maps     : Map_Pair;
      X, Y     : Place;
      Width    : Block_Side;
      Rows     : Block_Side;
      Bilinear : Boolean;
      Rounding : Natural;
      Result   : in out Prediction;
      To       : Natural := 0)
   is
      Part_X : constant Natural := X mod 4;
      Part_Y : constant Natural := Y mod 4;
      Left   : constant Integer := (X - Part_X) / 4;
      Top    : constant Integer := (Y - Part_Y) / 4;
      RND    : constant Term := Term (Rounding);
      Area   : Work_Area;

      --  The line that stands for line L.
      function Nearest (L : Integer) return Natural is
        (if View.Every_Other then Integer'Max (0, Integer'Min (View.Height - 1, 2 * L + View.Parity))
         elsif L in 0 .. View.Height - 1 then L
         elsif not View.Interleaved or else View.Height < 2 then (if L < 0 then 0 else View.Height - 1)
         elsif L < 0 then L mod 2
         elsif L mod 2 = (View.Height - 1) mod 2 then View.Height - 1
         else View.Height - 2);

      procedure Gather is
      begin
         for Row in Reach range -1 .. Rows + 1 loop
            declare
               L    : constant Natural := Nearest (Top + Row);
               From : constant Natural := View.First + L * View.Stride;
               Map  : Sample_Map renames Maps (L mod 2);
            begin
               if Left >= 1 and then Left + Width + 1 < View.Width then
                  for Column in Reach range -1 .. Width + 1 loop
                     Area (Row) (Column) := Term (Source (From + Left + Column));
                  end loop;
               else
                  for Column in Reach range -1 .. Width + 1 loop
                     Area (Row) (Column) :=
                       Term (Source (From + Integer'Max (0, Integer'Min (View.Width - 1, Left + Column))));
                  end loop;
               end if;
               if View.Mapped then
                  for Column in Reach range -1 .. Width + 1 loop
                     Area (Row) (Column) := Term (Map (Unsigned_8 (Area (Row) (Column))));
                  end loop;
               end if;
            end;
         end loop;
      end Gather;

      procedure Put (Row, Column : Natural; Value : Unsigned_8) with Inline;

      procedure Put (Row, Column : Natural; Value : Unsigned_8) is
      begin
         Result (To + Row * Prediction_Stride + Column) := Value;
      end Put;

      --  The rounding of the vertical filter before the horizontal one follows.
      Shift : constant Natural :=
        (if Part_X = 2 and then Part_Y = 2 then 1 elsif Part_X = 2 or else Part_Y = 2 then 3 else 5);
   begin
      Gather;
      if Part_X = 0 and then Part_Y = 0 then
         for Row in 0 .. Rows - 1 loop
            for Column in 0 .. Width - 1 loop
               Put (Row, Column, Unsigned_8 (Area (Row) (Column)));
            end loop;
         end loop;
      elsif Bilinear then
         declare
            GX : constant Term := Term (Part_X);
            GY : constant Term := Term (Part_Y);
         begin
            for Row in 0 .. Rows - 1 loop
               for Column in 0 .. Width - 1 loop
                  Put (Row, Column,
                       Unsigned_8 (Shift_Right_Arithmetic
                         ((4 - GY) * ((4 - GX) * Area (Row) (Column) + GX * Area (Row) (Column + 1))
                          + GY * ((4 - GX) * Area (Row + 1) (Column) + GX * Area (Row + 1) (Column + 1)) + 8 - RND,
                          4)));
               end loop;
            end loop;
         end;
      elsif Part_X = 0 then
         for Row in 0 .. Rows - 1 loop
            for Column in 0 .. Width - 1 loop
               declare
                  S : constant Term :=
                    Cubic (Area (Row - 1) (Column), Area (Row) (Column), Area (Row + 1) (Column),
                           Area (Row + 2) (Column), Part_Y);
               begin
                  Put (Row, Column,
                       Clip (if Part_Y = 2 then Shift_Right_Arithmetic (S + 7 + RND, 4)
                             else Shift_Right_Arithmetic (S + 31 + RND, 6)));
               end;
            end loop;
         end loop;
      elsif Part_Y = 0 then
         for Row in 0 .. Rows - 1 loop
            for Column in 0 .. Width - 1 loop
               declare
                  S : constant Term :=
                    Cubic (Area (Row) (Column - 1), Area (Row) (Column), Area (Row) (Column + 1),
                           Area (Row) (Column + 2), Part_X);
               begin
                  Put (Row, Column,
                       Clip (if Part_X = 2 then Shift_Right_Arithmetic (S + 8 - RND, 4)
                             else Shift_Right_Arithmetic (S + 32 - RND, 6)));
               end;
            end loop;
         end loop;
      else
         for Row in 0 .. Rows - 1 loop
            declare
               Between : Work_Row;
            begin
               for Column in Reach range -1 .. Width + 1 loop
                  Between (Column) :=
                    Shift_Right_Arithmetic
                      (Cubic (Area (Row - 1) (Column), Area (Row) (Column), Area (Row + 1) (Column),
                              Area (Row + 2) (Column), Part_Y) + 2 ** (Shift - 1) - 1 + RND,
                       Shift);
               end loop;
               for Column in 0 .. Width - 1 loop
                  Put (Row, Column,
                       Clip (Shift_Right_Arithmetic
                         (Cubic (Between (Column - 1), Between (Column), Between (Column + 1), Between (Column + 2),
                                 Part_X) + 64 - RND, 7)));
               end loop;
            end;
         end loop;
      end if;
   end Fetch;

   ---------------------------------------------------------------------------------------------------------------
   --  Smoothing.

   procedure Smooth (A0, A1, B1, B0 : in out Difference; Odd : Boolean) is
      R0 : constant Term := (if Odd then 4 else 3);
      R1 : constant Term := 7 - R0;
      X0 : constant Term := A0;
      X1 : constant Term := A1;
      X2 : constant Term := B1;
      X3 : constant Term := B0;
   begin
      A0 := Shift_Right_Arithmetic (7 * X0 + X3 + R0, 3);
      A1 := Shift_Right_Arithmetic (7 * X1 - X0 + X2 + X3 + R1, 3);
      B1 := Shift_Right_Arithmetic (X0 + X1 + 7 * X2 - X3 + R0, 3);
      B0 := Shift_Right_Arithmetic (X0 + 7 * X3 + R1, 3);
   end Smooth;

   --  Filter one pair; Rest tells whether the rest of its segment is filtered too.
   procedure Filter_Pair
     (Plane : in out Pixel_Array; Here : Natural; Across : Positive; Quantizer : Positive; Rest : out Boolean)
   is
      function P (K : Positive) return Term is (Term (Plane (Here + (K - 5) * Across))) with Inline;

      P4 : constant Term := P (4);
      P5 : constant Term := P (5);
      A0 : constant Term := Shift_Right_Arithmetic (2 * (P (3) - P (6)) - 5 * (P4 - P5) + 4, 3);
      A3 : Term;
      D  : Term;
      C  : constant Term := (P4 - P5) / 2;
   begin
      Rest := False;
      if abs A0 >= Term (Quantizer) or else C = 0 then
         return;
      end if;
      A3 := Term'Min (abs Shift_Right_Arithmetic (2 * (P (1) - P4) - 5 * (P (2) - P (3)) + 4, 3),
                      abs Shift_Right_Arithmetic (2 * (P5 - P (8)) - 5 * (P (6) - P (7)) + 4, 3));
      if A3 >= abs A0 then
         return;
      end if;
      D := 5 * ((if A0 < 0 then -A3 else A3) - A0) / 8;
      D := (if C > 0 then Term'Max (0, Term'Min (D, C)) else Term'Min (0, Term'Max (D, C)));
      Plane (Here - Across) := Unsigned_8 (P4 - D);
      Plane (Here) := Unsigned_8 (P5 + D);
      Rest := True;
   end Filter_Pair;

   procedure Filter_Segment
     (Plane : in out Pixel_Array; At_Sample : Natural; Across, Along : Positive; Quantizer : Positive)
   is
      Go_On, Ignored : Boolean;
   begin
      Filter_Pair (Plane, At_Sample + 2 * Along, Across, Quantizer, Go_On);
      if Go_On then
         Filter_Pair (Plane, At_Sample, Across, Quantizer, Ignored);
         Filter_Pair (Plane, At_Sample + Along, Across, Quantizer, Ignored);
         Filter_Pair (Plane, At_Sample + 3 * Along, Across, Quantizer, Ignored);
      end if;
   end Filter_Segment;

end Videolib.Internal.Codecs.VC1_Samples;
