package body Videolib.Internal.Codecs.AVC_Samples is

   function Clip (Value : Coefficient; Limit : Coefficient) return Sample is
     (if Value < 0 then 0 elsif Value > Limit then Sample (Limit) else Sample (Value));
   function Clip (Value : Integer; Limit : Integer) return Sample is
     (if Value < 0 then 0 elsif Value > Limit then Sample (Limit) else Sample (Value));

   --  X / 2 ** N, rounded down.
   function Shift (X : Integer; N : Natural) return Integer is
     (Integer (Shift_Right_Arithmetic (Coefficient (X), N)));

   ---------------------------------------------------------------------------------------------------------------
   --  Transforms.

   function Half (X : Coefficient) return Coefficient is (Shift_Right_Arithmetic (X, 1));
   function Quarter (X : Coefficient) return Coefficient is (Shift_Right_Arithmetic (X, 2));

   procedure Add_4x4
     (Blocks : in out Residual; From : Natural; Plane : in out Sample_Array; At_Sample : Natural; Stride : Positive;
      Depth : Positive)
   is
      Limit : constant Coefficient := Coefficient (Top (Depth));
      subtype Block is Residual (0 .. 15);
      D : Block := Block (Blocks (From .. From + 15));
      E0, E1, E2, E3 : Coefficient;
   begin
      Blocks (From .. From + 15) := [others => 0];
      --  Rows, then columns (8.5.12.2).
      for I in 0 .. 3 loop
         E0 := D (4 * I) + D (4 * I + 2);
         E1 := D (4 * I) - D (4 * I + 2);
         E2 := Half (D (4 * I + 1)) - D (4 * I + 3);
         E3 := D (4 * I + 1) + Half (D (4 * I + 3));
         D (4 * I) := E0 + E3;
         D (4 * I + 1) := E1 + E2;
         D (4 * I + 2) := E1 - E2;
         D (4 * I + 3) := E0 - E3;
      end loop;
      for J in 0 .. 3 loop
         E0 := D (J) + D (8 + J);
         E1 := D (J) - D (8 + J);
         E2 := Half (D (4 + J)) - D (12 + J);
         E3 := D (4 + J) + Half (D (12 + J));
         D (J) := E0 + E3 + 32;
         D (4 + J) := E1 + E2 + 32;
         D (8 + J) := E1 - E2 + 32;
         D (12 + J) := E0 - E3 + 32;
      end loop;
      for I in 0 .. 3 loop
         declare
            subtype Line is Natural range At_Sample + I * Stride .. At_Sample + I * Stride + 3;
            To : Sample_Array renames Plane (Line);
         begin
            for J in 0 .. 3 loop
               To (Line'First + J) :=
                 Clip (Coefficient (To (Line'First + J)) + Shift_Right_Arithmetic (D (4 * I + J), 6), Limit);
            end loop;
         end;
      end loop;
   end Add_4x4;

   procedure Add_8x8
     (Blocks : in out Residual; From : Natural; Plane : in out Sample_Array; At_Sample : Natural; Stride : Positive;
      Depth : Positive)
   is
      Limit : constant Coefficient := Coefficient (Top (Depth));
      subtype Block is Residual (0 .. 63);
      D : Block := Block (Blocks (From .. From + 63));

      --  The one-dimensional transform (8.5.13.2) of the eight values Step apart.
      procedure Transform (First : Natural; Step : Positive; Rounding : Coefficient)
        with Inline_Always;

      procedure Transform (First : Natural; Step : Positive; Rounding : Coefficient) is
         I0 : constant Coefficient := D (First);
         I1 : constant Coefficient := D (First + Step);
         I2 : constant Coefficient := D (First + 2 * Step);
         I3 : constant Coefficient := D (First + 3 * Step);
         I4 : constant Coefficient := D (First + 4 * Step);
         I5 : constant Coefficient := D (First + 5 * Step);
         I6 : constant Coefficient := D (First + 6 * Step);
         I7 : constant Coefficient := D (First + 7 * Step);
         A0 : constant Coefficient := I0 + I4;
         A1 : constant Coefficient := I5 - I3 - I7 - Half (I7);
         A2 : constant Coefficient := I0 - I4;
         A3 : constant Coefficient := I1 + I7 - I3 - Half (I3);
         A4 : constant Coefficient := Half (I2) - I6;
         A5 : constant Coefficient := I7 - I1 + I5 + Half (I5);
         A6 : constant Coefficient := I2 + Half (I6);
         A7 : constant Coefficient := I3 + I5 + I1 + Half (I1);
         B0 : constant Coefficient := A0 + A6 + Rounding;
         B1 : constant Coefficient := A1 + Quarter (A7);
         B2 : constant Coefficient := A2 + A4 + Rounding;
         B3 : constant Coefficient := A3 + Quarter (A5);
         B4 : constant Coefficient := A2 - A4 + Rounding;
         B5 : constant Coefficient := Quarter (A3) - A5;
         B6 : constant Coefficient := A0 - A6 + Rounding;
         B7 : constant Coefficient := A7 - Quarter (A1);
      begin
         D (First) := B0 + B7;
         D (First + Step) := B2 + B5;
         D (First + 2 * Step) := B4 + B3;
         D (First + 3 * Step) := B6 + B1;
         D (First + 4 * Step) := B6 - B1;
         D (First + 5 * Step) := B4 - B3;
         D (First + 6 * Step) := B2 - B5;
         D (First + 7 * Step) := B0 - B7;
      end Transform;
   begin
      Blocks (From .. From + 63) := [others => 0];
      for I in 0 .. 7 loop
         Transform (8 * I, 1, 0);
      end loop;
      for J in 0 .. 7 loop
         Transform (J, 8, 32);
      end loop;
      for I in 0 .. 7 loop
         declare
            First : constant Natural := At_Sample + I * Stride;
            To    : Sample_Array renames Plane (First .. First + 7);
         begin
            for J in 0 .. 7 loop
               To (First + J) :=
                 Clip (Coefficient (To (First + J)) + Shift_Right_Arithmetic (D (8 * I + J), 6), Limit);
            end loop;
         end;
      end loop;
   end Add_8x8;

   procedure Add_Plain
     (Blocks : in out Residual; From : Natural; Size : Positive; Plane : in out Sample_Array; At_Sample : Natural;
      Stride : Positive; Depth : Positive)
   is
      Limit : constant Coefficient := Coefficient (Top (Depth));
   begin
      for Y in 0 .. Size - 1 loop
         for X in 0 .. Size - 1 loop
            declare
               To : Sample renames Plane (At_Sample + Y * Stride + X);
            begin
               To := Clip (Coefficient (To) + Blocks (From + Y * Size + X), Limit);
            end;
         end loop;
      end loop;
      Blocks (From .. From + Size * Size - 1) := [others => 0];
   end Add_Plain;

   ---------------------------------------------------------------------------------------------------------------
   --  Intra prediction.

   procedure Predict_Directional
     (Mode       : Directional_Mode;
      Size       : Positive;
      Edge       : Edge_Samples;
      Has_Left   : Boolean;
      Has_Above  : Boolean;
      Plane      : in out Sample_Array;
      At_Sample  : Natural;
      Stride     : Positive;
      Depth      : Positive)
   is
      N : constant Positive := Size;

      --  (E (I - 1) + 2 E (I) + E (I + 1) + 2) / 4 and (E (I) + E (I + 1) + 1) / 2.
      function Third (I : Edge_Index) return Sample is
        (Sample ((Edge (I - 1) + 2 * Edge (I) + Edge (I + 1) + 2) / 4));
      function Mean (I : Edge_Index) return Sample is
        (Sample ((Edge (I) + Edge (I + 1) + 1) / 2));

      procedure Put (X, Y : Natural; Value : Sample)
        with Inline_Always;
      procedure Put (X, Y : Natural; Value : Sample) is
      begin
         Plane (At_Sample + Y * Stride + X) := Value;
      end Put;

      Sum   : Natural := 0;
      Z, K  : Integer;
      Value : Sample;
   begin
      case Mode is
         when 0 =>
            for Y in 0 .. N - 1 loop
               for X in 0 .. N - 1 loop
                  Put (X, Y, Sample (Edge (N + 1 + X)));
               end loop;
            end loop;
         when 1 =>
            for Y in 0 .. N - 1 loop
               for X in 0 .. N - 1 loop
                  Put (X, Y, Sample (Edge (N - 1 - Y)));
               end loop;
            end loop;
         when 2 =>
            if Has_Left then
               for I in 0 .. N - 1 loop
                  Sum := Sum + Edge (I);
               end loop;
            end if;
            if Has_Above then
               for I in N + 1 .. 2 * N loop
                  Sum := Sum + Edge (I);
               end loop;
            end if;
            Value := Sample
              (if Has_Left and then Has_Above then (Sum + N) / (2 * N)
               elsif Has_Left or else Has_Above then (Sum + N / 2) / N
               else 2 ** (Depth - 1));
            for Y in 0 .. N - 1 loop
               for X in 0 .. N - 1 loop
                  Put (X, Y, Value);
               end loop;
            end loop;
         when 3 =>
            --  Diagonal down left.
            for Y in 0 .. N - 1 loop
               for X in 0 .. N - 1 loop
                  if X + Y = 2 * N - 2 then
                     Put (X, Y, Sample ((Edge (3 * N - 1) + 3 * Edge (3 * N) + 2) / 4));
                  else
                     Put (X, Y, Third (N + 2 + X + Y));
                  end if;
               end loop;
            end loop;
         when 4 =>
            --  Diagonal down right.
            for Y in 0 .. N - 1 loop
               for X in 0 .. N - 1 loop
                  Put (X, Y, Third (N + X - Y));
               end loop;
            end loop;
         when 5 =>
            --  Vertical right.
            for Y in 0 .. N - 1 loop
               for X in 0 .. N - 1 loop
                  Z := 2 * X - Y;
                  K := X - Y / 2;
                  if Z >= 0 then
                     Put (X, Y, (if Z mod 2 = 0 then Mean (N + K) else Third (N + K)));
                  elsif Z = -1 then
                     Put (X, Y, Third (N));
                  else
                     Put (X, Y, Third (N + 1 - Y + 2 * X));
                  end if;
               end loop;
            end loop;
         when 6 =>
            --  Horizontal down.
            for Y in 0 .. N - 1 loop
               for X in 0 .. N - 1 loop
                  Z := 2 * Y - X;
                  K := Y - X / 2;
                  if Z >= 0 then
                     Put (X, Y, (if Z mod 2 = 0 then Mean (N - 1 - K) else Third (N - K)));
                  elsif Z = -1 then
                     Put (X, Y, Third (N));
                  else
                     Put (X, Y, Third (N - 1 + X - 2 * Y));
                  end if;
               end loop;
            end loop;
         when 7 =>
            --  Vertical left.
            for Y in 0 .. N - 1 loop
               for X in 0 .. N - 1 loop
                  K := N + 1 + X + Y / 2;
                  Put (X, Y, (if Y mod 2 = 0 then Mean (K) else Third (K + 1)));
               end loop;
            end loop;
         when 8 =>
            --  Horizontal up.
            for Y in 0 .. N - 1 loop
               for X in 0 .. N - 1 loop
                  Z := X + 2 * Y;
                  K := Y + X / 2;
                  if Z > 2 * N - 3 then
                     Put (X, Y, Sample (Edge (0)));
                  elsif Z = 2 * N - 3 then
                     Put (X, Y, Sample ((Edge (1) + 3 * Edge (0) + 2) / 4));
                  else
                     Put (X, Y, (if Z mod 2 = 0 then Mean (N - 2 - K) else Third (N - 2 - K)));
                  end if;
               end loop;
            end loop;
      end case;
   end Predict_Directional;

   procedure Smooth_Edge (Edge : in out Edge_Samples; Has_Left, Has_Above, Has_Corner : Boolean) is
      Old : constant Edge_Samples := Edge;
      N   : constant := 8;

      function Third (I : Edge_Index) return Natural is ((Old (I - 1) + 2 * Old (I) + Old (I + 1) + 2) / 4);
   begin
      if Has_Above then
         Edge (N + 1) := (if Has_Corner then Third (N + 1) else (3 * Old (N + 1) + Old (N + 2) + 2) / 4);
         for I in N + 2 .. 3 * N - 1 loop
            Edge (I) := Third (I);
         end loop;
         Edge (3 * N) := (Old (3 * N - 1) + 3 * Old (3 * N) + 2) / 4;
      end if;
      if Has_Corner then
         Edge (N) :=
           (if Has_Above and then Has_Left then Third (N)
            elsif Has_Above then (3 * Old (N) + Old (N + 1) + 2) / 4
            elsif Has_Left then (3 * Old (N) + Old (N - 1) + 2) / 4
            else Old (N));
      end if;
      if Has_Left then
         Edge (N - 1) := (if Has_Corner then Third (N - 1) else (3 * Old (N - 1) + Old (N - 2) + 2) / 4);
         for I in 1 .. N - 2 loop
            Edge (I) := Third (I);
         end loop;
         Edge (0) := (Old (1) + 3 * Old (0) + 2) / 4;
      end if;
   end Smooth_Edge;

   procedure Predict_Block
     (Mode      : Block_Mode;
      Width     : Positive;
      Height    : Positive;
      Has_Left  : Boolean;
      Has_Above : Boolean;
      Plane     : in out Sample_Array;
      At_Sample : Natural;
      Stride    : Positive;
      Has_Lower_Left : Boolean;
      Depth     : Positive)
   is
      function Above (X : Integer) return Natural is (Natural (Plane (At_Sample - Stride + X)));
      function Left (Y : Integer) return Natural is (Natural (Plane (At_Sample + Y * Stride - 1)));

      procedure Fill (X0, Y0, Side : Natural; Value : Natural) is
      begin
         for Y in Y0 .. Y0 + Side - 1 loop
            Plane (At_Sample + Y * Stride + X0 .. At_Sample + Y * Stride + X0 + Side - 1) :=
              [others => Sample (Value)];
         end loop;
      end Fill;

      --  The mean of Side samples of each neighbour in use.
      function Mean (X0, Y0, Side : Natural; Use_Left, Use_Above : Boolean) return Natural is
         Sum : Natural := 0;
      begin
         if Use_Left then
            for Y in Y0 .. Y0 + Side - 1 loop
               Sum := Sum + Left (Y);
            end loop;
         end if;
         if Use_Above then
            for X in X0 .. X0 + Side - 1 loop
               Sum := Sum + Above (X);
            end loop;
         end if;
         return
           (if Use_Left and then Use_Above then (Sum + Side) / (2 * Side)
            elsif Use_Left or else Use_Above then (Sum + Side / 2) / Side
            else 2 ** (Depth - 1));
      end Mean;
   begin
      case Mode is
         when Vertical =>
            for Y in 0 .. Height - 1 loop
               Plane (At_Sample + Y * Stride .. At_Sample + Y * Stride + Width - 1) :=
                 Plane (At_Sample - Stride .. At_Sample - Stride + Width - 1);
            end loop;
         when Horizontal =>
            for Y in 0 .. Height - 1 loop
               Plane (At_Sample + Y * Stride .. At_Sample + Y * Stride + Width - 1) :=
                 [others => Plane (At_Sample + Y * Stride - 1)];
            end loop;
         when DC =>
            if Width = 16 then
               Fill (0, 0, 16, Mean (0, 0, 16, Has_Left, Has_Above));
            else
               for R in 0 .. Height / 4 - 1 loop
                  declare
                     Beside : constant Boolean := (if R < Height / 8 then Has_Left else Has_Lower_Left);
                  begin
                     if R = 0 then
                        Fill (0, 0, 4, Mean (0, 0, 4, Beside, Has_Above));
                        Fill (4, 0, 4, Mean (4, 0, 4, Beside and then not Has_Above, Has_Above));
                     else
                        Fill (0, 4 * R, 4, Mean (0, 4 * R, 4, Beside, Has_Above and then not Beside));
                        Fill (4, 4 * R, 4, Mean (4, 4 * R, 4, Beside, Has_Above));
                     end if;
                  end;
               end loop;
            end if;
         when Planar =>
            declare
               Half_X  : constant Positive := Width / 2;
               Half_Y  : constant Positive := Height / 2;
               H, V    : Integer := 0;
               A, B, C : Integer;

               --  5 for 16 samples (8-118 and 8-147), 34 for 8.
               function Slope (Sum : Integer; Size : Positive) return Integer is
                 (Shift ((if Size = 16 then 5 else 34) * Sum + 32, 6));
            begin
               for I in 1 .. Half_X loop
                  H := H + I * (Above (Half_X - 1 + I) - Above (Half_X - 1 - I));
               end loop;
               for I in 1 .. Half_Y loop
                  V := V + I * (Left (Half_Y - 1 + I) - (if I = Half_Y then Above (-1) else Left (Half_Y - 1 - I)));
               end loop;
               A := 16 * (Left (Height - 1) + Above (Width - 1));
               B := Slope (H, Width);
               C := Slope (V, Height);
               for Y in 0 .. Height - 1 loop
                  for X in 0 .. Width - 1 loop
                     Plane (At_Sample + Y * Stride + X) :=
                       Clip (Shift (A + B * (X - Half_X + 1) + C * (Y - Half_Y + 1) + 16, 5), Top (Depth));
                  end loop;
               end loop;
            end;
      end case;
   end Predict_Block;

   ---------------------------------------------------------------------------------------------------------------
   --  Inter prediction.

   --  Copy the block at (X, Y) to Result, replacing samples outside the picture by the nearest inside.
   procedure Fetch (Source : Plane_View; X, Y : Integer; Width, Height : Positive; Result : in out Window) is
   begin
      if X >= 0 and then Y >= 0 and then X + Width <= Source.Width and then Y + Height <= Source.Height then
         for R in 0 .. Height - 1 loop
            declare
               From : constant Natural := Source.First + (Y + R) * Source.Stride + X;
            begin
               Result (R * Row .. R * Row + Width - 1) := Source.Data (From .. From + Width - 1);
            end;
         end loop;
      else
         for R in 0 .. Height - 1 loop
            declare
               Line : constant Natural :=
                 Source.First + Integer'Max (0, Integer'Min (Source.Height - 1, Y + R)) * Source.Stride;
            begin
               for C in 0 .. Width - 1 loop
                  Result (R * Row + C) :=
                    Source.Data (Line + Integer'Max (0, Integer'Min (Source.Width - 1, X + C)));
               end loop;
            end;
         end loop;
      end if;
   end Fetch;

   --  The sample j in the middle of four: both filters without rounding in between.
   procedure Filter_Middle
     (Source : Window; Width, Height : Block_Width; Depth : Positive; Result : in out Window)
   is
      Limit : constant Coefficient := Coefficient (Top (Depth));
      subtype Column is Natural range 0 .. 20;
      type Sum_Line is array (Column) of Integer_32;
      Sums : Sum_Line;

      function Value (P : Natural) return Integer_32 is (Integer_32 (Source (P)));
   begin
      for R in 0 .. Height - 1 loop
         for C in 0 .. Width + 4 loop
            declare
               P : constant Natural := R * Row + C;
            begin
               Sums (C) := Value (P) + Value (P + 5 * Row) - 5 * (Value (P + Row) + Value (P + 4 * Row))
                 + 20 * (Value (P + 2 * Row) + Value (P + 3 * Row));
            end;
         end loop;
         for C in 0 .. Width - 1 loop
            Result (R * Row + C) :=
              Clip (Shift_Right_Arithmetic
                      (Coefficient (Sums (C) + Sums (C + 5) - 5 * (Sums (C + 1) + Sums (C + 4))
                                    + 20 * (Sums (C + 2) + Sums (C + 3)) + 512), 10), Limit);
         end loop;
      end loop;
   end Filter_Middle;

   procedure Interpolate_Luma
     (Source : Plane_View; X, Y : Integer; Width, Height : Block_Width; Depth : Positive;
      Result : in out Window)
   is
      X_Fraction : constant Natural := X mod 4;
      Y_Fraction : constant Natural := Y mod 4;
      X_Whole    : constant Integer := (X - X_Fraction) / 4;
      Y_Whole    : constant Integer := (Y - Y_Fraction) / 4;
      --  Area (2 * Row + 2) is the sample G.
      Area, First, Second : Window;
      G : constant Positive := 2 * Row + 2;

      procedure Half_Across (Down : Natural; Into : in out Window) is
      begin
         Filter (Area, (2 + Down) * Row, 1, Depth, Width, Height, Into);
      end Half_Across;

      procedure Half_Down (Right : Natural; Into : in out Window) is
      begin
         Filter (Area, 2 + Right, Row, Depth, Width, Height, Into);
      end Half_Down;
   begin
      if X_Fraction = 0 and then Y_Fraction = 0 then
         Fetch (Source, X_Whole, Y_Whole, Width, Height, Result);
         return;
      end if;
      Fetch (Source, X_Whole - 2, Y_Whole - 2, Width + 5, Height + 5, Area);
      if Y_Fraction = 0 then
         if X_Fraction = 2 then
            Half_Across (0, Result);
         else
            Half_Across (0, First);
            Average (Area, First, G + X_Fraction / 2, 0, Width, Height, Result);
         end if;
      elsif X_Fraction = 0 then
         if Y_Fraction = 2 then
            Half_Down (0, Result);
         else
            Half_Down (0, First);
            Average (Area, First, G + (Y_Fraction / 2) * Row, 0, Width, Height, Result);
         end if;
      elsif X_Fraction = 2 and then Y_Fraction = 2 then
         Filter_Middle (Area, Width, Height, Depth, Result);
      else
         if X_Fraction = 2 then
            Filter_Middle (Area, Width, Height, Depth, First);
            Half_Across (Y_Fraction / 2, Second);
         elsif Y_Fraction = 2 then
            Filter_Middle (Area, Width, Height, Depth, First);
            Half_Down (X_Fraction / 2, Second);
         else
            Half_Across (Y_Fraction / 2, First);
            Half_Down (X_Fraction / 2, Second);
         end if;
         Average (First, Second, 0, 0, Width, Height, Result);
      end if;
   end Interpolate_Luma;

   procedure Interpolate_Chroma
     (Source : Plane_View; X, Y : Integer; Width, Height : Block_Width; Result : in out Window)
   is
      X_Fraction : constant Natural := X mod 8;
      Y_Fraction : constant Natural := Y mod 8;
      Area       : Window;
      W_A : constant Unsigned_32 := Unsigned_32 ((8 - X_Fraction) * (8 - Y_Fraction));
      W_B : constant Unsigned_32 := Unsigned_32 (X_Fraction * (8 - Y_Fraction));
      W_C : constant Unsigned_32 := Unsigned_32 ((8 - X_Fraction) * Y_Fraction);
      W_D : constant Unsigned_32 := Unsigned_32 (X_Fraction * Y_Fraction);
   begin
      if X_Fraction = 0 and then Y_Fraction = 0 then
         Fetch (Source, X / 8, Y / 8, Width, Height, Result);
         return;
      end if;
      Fetch (Source, (X - X_Fraction) / 8, (Y - Y_Fraction) / 8, Width + 1, Height + 1, Area);
      for R in 0 .. Height - 1 loop
         declare
            subtype Line is Sample_Array (0 .. 8);
            Upper : constant Line := Area (R * Row .. R * Row + 8);
            Lower : constant Line := Area ((R + 1) * Row .. (R + 1) * Row + 8);
            To    : Sample_Array (0 .. 7);
         begin
            for C in 0 .. 7 loop
               To (C) := Sample
                 (Shift_Right (W_A * Unsigned_32 (Upper (C)) + W_B * Unsigned_32 (Upper (C + 1))
                               + W_C * Unsigned_32 (Lower (C)) + W_D * Unsigned_32 (Lower (C + 1)) + 32, 6));
            end loop;
            Result (R * Row .. R * Row + 7) := To;
         end;
      end loop;
   end Interpolate_Chroma;

   procedure Store
     (Block : Window; Width, Height : Block_Width; Plane : in out Sample_Array; At_Sample : Natural;
      Stride : Positive) is
   begin
      for R in 0 .. Height - 1 loop
         Plane (At_Sample + R * Stride .. At_Sample + R * Stride + Width - 1) :=
           Block (R * Row .. R * Row + Width - 1);
      end loop;
   end Store;

   procedure Store_Average
     (A, B : Window; Width, Height : Block_Width; Plane : in out Sample_Array; At_Sample : Natural;
      Stride : Positive)
   is
      Mean : Window;
   begin
      Average (A, B, 0, 0, Width, Height, Mean);
      Store (Mean, Width, Height, Plane, At_Sample, Stride);
   end Store_Average;

   procedure Store_Weighted
     (Block : Window; W : Weight; O : Offset; Log_WD : Denominator; Width, Height : Block_Width;
      Plane : in out Sample_Array; At_Sample : Natural; Stride : Positive; Depth : Positive)
   is
      Rounding : constant Integer := (if Log_WD >= 1 then 2 ** (Log_WD - 1) else 0);
   begin
      for R in 0 .. Height - 1 loop
         for C in 0 .. Width - 1 loop
            Plane (At_Sample + R * Stride + C) :=
              Clip (Shift (Integer (Block (R * Row + C)) * W + Rounding, Log_WD) + O, Top (Depth));
         end loop;
      end loop;
   end Store_Weighted;

   procedure Store_Weighted
     (A, B : Window; W_A, W_B : Weight; O_A, O_B : Offset; Log_WD : Denominator; Width, Height : Block_Width;
      Plane : in out Sample_Array; At_Sample : Natural; Stride : Positive; Depth : Positive)
   is
      Middle : constant Integer := Shift (O_A + O_B + 1, 1);
   begin
      for R in 0 .. Height - 1 loop
         for C in 0 .. Width - 1 loop
            Plane (At_Sample + R * Stride + C) :=
              Clip (Shift (Integer (A (R * Row + C)) * W_A + Integer (B (R * Row + C)) * W_B + 2 ** Log_WD,
                           Log_WD + 1) + Middle, Top (Depth));
         end loop;
      end loop;
   end Store_Weighted;

   ---------------------------------------------------------------------------------------------------------------
   --  Deblocking.

   procedure Filter_Edge
     (Plane    : in out Sample_Array;
      Q0       : Natural;
      Across   : Positive;
      Along    : Positive;
      Count    : Positive;
      Luma     : Boolean;
      Strength : Positive;
      Alpha    : Natural;
      Beta     : Natural;
      Clip     : Natural;
      Depth    : Positive)
   is
      Limit : constant Integer := Top (Depth);

      function Value (P : Natural) return Integer is (Integer (Plane (P)))
        with Inline_Always;
      function Bound (Low, High, Item : Integer) return Integer is
        (Integer'Max (Low, Integer'Min (High, Item)));

      Q, P : Natural;
   begin
      for I in 0 .. Count - 1 loop
         Q := Q0 + I * Along;
         P := Q - Across;
         declare
            P_0 : constant Integer := Value (P);
            P_1 : constant Integer := Value (P - Across);
            Q_0 : constant Integer := Value (Q);
            Q_1 : constant Integer := Value (Q + Across);
         begin
            if abs (P_0 - Q_0) < Alpha and then abs (P_1 - P_0) < Beta and then abs (Q_1 - Q_0) < Beta then
               if not Luma then
                  if Strength = 4 then
                     Plane (P) := Sample ((2 * P_1 + P_0 + Q_1 + 2) / 4);
                     Plane (Q) := Sample ((2 * Q_1 + Q_0 + P_1 + 2) / 4);
                  else
                     declare
                        Change : constant Integer :=
                          Bound (-(Clip + 1), Clip + 1, Shift ((Q_0 - P_0) * 4 + (P_1 - Q_1) + 4, 3));
                     begin
                        Plane (P) := AVC_Samples.Clip (P_0 + Change, Limit);
                        Plane (Q) := AVC_Samples.Clip (Q_0 - Change, Limit);
                     end;
                  end if;
               else
                  declare
                     P_2    : constant Integer := Value (P - 2 * Across);
                     Q_2    : constant Integer := Value (Q + 2 * Across);
                     P_Flat : constant Boolean := abs (P_2 - P_0) < Beta;
                     Q_Flat : constant Boolean := abs (Q_2 - Q_0) < Beta;
                  begin
                     if Strength = 4 then
                        declare
                           Small : constant Boolean := abs (P_0 - Q_0) < Alpha / 4 + 2;
                        begin
                           if P_Flat and then Small then
                              Plane (P) := Sample ((P_2 + 2 * P_1 + 2 * P_0 + 2 * Q_0 + Q_1 + 4) / 8);
                              Plane (P - Across) := Sample ((P_2 + P_1 + P_0 + Q_0 + 2) / 4);
                              Plane (P - 2 * Across) := Sample
                                ((2 * Value (P - 3 * Across) + 3 * P_2 + P_1 + P_0 + Q_0 + 4) / 8);
                           else
                              Plane (P) := Sample ((2 * P_1 + P_0 + Q_1 + 2) / 4);
                           end if;
                           if Q_Flat and then Small then
                              Plane (Q) := Sample ((P_1 + 2 * P_0 + 2 * Q_0 + 2 * Q_1 + Q_2 + 4) / 8);
                              Plane (Q + Across) := Sample ((P_0 + Q_0 + Q_1 + Q_2 + 2) / 4);
                              Plane (Q + 2 * Across) := Sample
                                ((2 * Value (Q + 3 * Across) + 3 * Q_2 + Q_1 + Q_0 + P_0 + 4) / 8);
                           else
                              Plane (Q) := Sample ((2 * Q_1 + Q_0 + P_1 + 2) / 4);
                           end if;
                        end;
                     else
                        declare
                           Reach  : constant Natural := Clip + Boolean'Pos (P_Flat) + Boolean'Pos (Q_Flat);
                           Change : constant Integer :=
                             Bound (-Reach, Reach, Shift ((Q_0 - P_0) * 4 + (P_1 - Q_1) + 4, 3));
                           Mean   : constant Integer := (P_0 + Q_0 + 1) / 2;
                        begin
                           Plane (P) := AVC_Samples.Clip (P_0 + Change, Limit);
                           Plane (Q) := AVC_Samples.Clip (Q_0 - Change, Limit);
                           if P_Flat then
                              Plane (P - Across) := Sample
                                (P_1 + Bound (-Clip, Clip, Shift (P_2 + Mean - 2 * P_1, 1)));
                           end if;
                           if Q_Flat then
                              Plane (Q + Across) := Sample
                                (Q_1 + Bound (-Clip, Clip, Shift (Q_2 + Mean - 2 * Q_1, 1)));
                           end if;
                        end;
                     end if;
                  end;
               end if;
            end if;
         end;
      end loop;
   end Filter_Edge;

end Videolib.Internal.Codecs.AVC_Samples;
