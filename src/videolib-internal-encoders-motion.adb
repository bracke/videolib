package body Videolib.Internal.Encoders.Motion is

   package Filters renames Videolib.Internal.Sample_Filters;

   procedure Allocate (R : in out Reference_Plane; Width, Height : Positive; With_Halves : Boolean := False) is
   begin
      R.Width := Width;
      R.Height := Height;
      R.Stride := Width + 2 * Border;
      R.Origin := Border * R.Stride + Border;
      R.Data := new Pixel_Array'(0 .. R.Stride * (Height + 2 * Border) - 1 => 128);
      if With_Halves then
         for H of R.Halves loop
            H := new Pixel_Array'(R.Data'Range => 128);
         end loop;
      end if;
   end Allocate;

   procedure Free (R : in out Reference_Plane) is
   begin
      Stills.Release (R.Data);
      for H of R.Halves loop
         Stills.Release (H);
      end loop;
   end Free;

   procedure Take
     (R : in out Reference_Plane; From : Pixel_Array; Stride : Positive; First_Row, Last_Row : Natural)
   is
      F, T : Natural;
   begin
      for Row in First_Row .. Last_Row loop
         F := From'First + Row * Stride;
         T := R.Origin + Row * R.Stride;
         R.Data (T .. T + R.Width - 1) := From (F .. F + R.Width - 1);
         R.Data (T - Border .. T - 1) := [others => From (F)];
         R.Data (T + R.Width .. T + R.Width + Border - 1) := [others => From (F + R.Width - 1)];
      end loop;
   end Take;

   procedure Extend (R : in out Reference_Plane) is
      Top    : constant Natural := R.Origin - Border;
      Bottom : constant Natural := Top + (R.Height - 1) * R.Stride;
   begin
      for Row in 1 .. Border loop
         R.Data (Top - Row * R.Stride .. Top - Row * R.Stride + R.Stride - 1) :=
           R.Data (Top .. Top + R.Stride - 1);
         R.Data (Bottom + Row * R.Stride .. Bottom + Row * R.Stride + R.Stride - 1) :=
           R.Data (Bottom .. Bottom + R.Stride - 1);
      end loop;
   end Extend;

   procedure Fill_Halves (R : Reference_Plane; First_Row, Last_Row : Natural) is
      Count : constant Positive := R.Stride - 5;
      First : Natural;
   begin
      --  The filter needs two rows and columns before a sample and three after it.
      for Row in Natural'Max (2, First_Row) .. Natural'Min (Last_Row, R.Height + 2 * Border - 4) loop
         First := Row * R.Stride + 2;
         Measures.Halves
           (R.Data.all, First, R.Stride, Count, R.Halves (1) (First .. First + Count - 1),
            R.Halves (2) (First .. First + Count - 1), R.Halves (3) (First .. First + Count - 1));
      end loop;
   end Fill_Halves;

   ---------------------------------------------------------------------------------------------------------------

   --  Copy rows, in runs of eight samples or the four that are left.
   procedure Copy_Rows
     (From : Pixel_Array; F : Natural; From_Stride : Positive; Into : in out Pixel_Array; T : Natural;
      To_Stride : Positive; Width, Height : Positive)
   is
      subtype Run is Pixel_Array (0 .. 7);
      subtype Short is Pixel_Array (0 .. 3);
   begin
      for Row in 0 .. Height - 1 loop
         declare
            P : constant Natural := F + Row * From_Stride;
            Q : constant Natural := T + Row * To_Stride;
         begin
            for K in 0 .. Width / 8 - 1 loop
               declare
                  X : constant Run := From (P + 8 * K .. P + 8 * K + 7);
               begin
                  Into (Q + 8 * K .. Q + 8 * K + 7) := X;
               end;
            end loop;
            if Width mod 8 = 4 then
               declare
                  X : constant Short := From (P + Width - 4 .. P + Width - 1);
               begin
                  Into (Q + Width - 4 .. Q + Width - 1) := X;
               end;
            end if;
         end;
      end loop;
   end Copy_Rows;

   --  From names the sample at the whole part of the vector; Phase_X and Phase_Y say whether there is a rest, and
   --  Taps_X and Taps_Y are for it.
   procedure Fetch_At
     (R                : Reference_Plane;
      From             : Natural;
      Phase_X, Phase_Y : Boolean;
      Taps_X, Taps_Y   : Sample_Filters.Tap_Set;
      Width            : Positive;
      Height           : Positive;
      Into             : in out Pixel_Array;
      First            : Natural;
      Stride           : Positive)
   is
      Across : Pixel_Array (0 .. 72 * 64 - 1);
   begin
      if not Phase_X and then not Phase_Y then
         Copy_Rows (R.Data.all, From, R.Stride, Into, First, Stride, Width, Height);
      elsif not Phase_Y then
         Filters.Filter (R.Data.all, From - 3, R.Stride, 1, Taps_X, Width, Height, Into, First, Stride);
      elsif not Phase_X then
         Filters.Filter
           (R.Data.all, From - 3 * R.Stride, R.Stride, R.Stride, Taps_Y, Width, Height, Into, First, Stride);
      else
         Filters.Filter
           (R.Data.all, From - 3 * R.Stride - 3, R.Stride, 1, Taps_X, Width, Height + 7, Across, 0, 64);
         Filters.Filter (Across, 0, 64, 64, Taps_Y, Width, Height, Into, First, Stride);
      end if;
   end Fetch_At;

   procedure Fetch
     (R       : Reference_Plane;
      X, Y    : Natural;
      V       : Vector;
      Width   : Positive;
      Height  : Positive;
      Kernels : Kernel_Set;
      Into    : in out Pixel_Array;
      First   : Natural;
      Stride  : Positive)
   is
      F_X  : constant Natural := Integer (V.Col) mod 8;
      F_Y  : constant Natural := Integer (V.Row) mod 8;
   begin
      Fetch_At
        (R, R.Origin + (Y + (Integer (V.Row) - F_Y) / 8) * R.Stride + X + (Integer (V.Col) - F_X) / 8,
         F_X /= 0, F_Y /= 0, Kernels (F_X), Kernels (F_Y), Width, Height, Into, First, Stride);
   end Fetch;

   procedure Fetch_Fine
     (R        : Reference_Plane;
      X, Y     : Natural;
      Row, Col : Integer;
      Width    : Positive;
      Height   : Positive;
      Kernels  : Fine_Kernel_Set;
      Into     : in out Pixel_Array;
      First    : Natural;
      Stride   : Positive)
   is
      F_X  : constant Natural := Col mod 16;
      F_Y  : constant Natural := Row mod 16;
   begin
      Fetch_At
        (R, R.Origin + (Y + (Row - F_Y) / 16) * R.Stride + X + (Col - F_X) / 16,
         F_X /= 0, F_Y /= 0, Kernels (F_X), Kernels (F_Y), Width, Height, Into, First, Stride);
   end Fetch_Fine;

   ---------------------------------------------------------------------------------------------------------------

   generic
      with function Measure
        (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
         Width, Height : Positive) return Natural;
   function Of_Large
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive) return Natural;

   function Of_Large
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive) return Natural
   is
      Sum : Natural := 0;
   begin
      if Width <= 16 and then Height <= 16 then
         return Measure (A, At_A, Stride_A, B, At_B, Stride_B, Width, Height);
      end if;
      for Row in 0 .. (Height + 15) / 16 - 1 loop
         for Column in 0 .. (Width + 15) / 16 - 1 loop
            Sum := Sum
              + Measure (A, At_A + 16 * (Row * Stride_A + Column), Stride_A,
                         B, At_B + 16 * (Row * Stride_B + Column), Stride_B,
                         Positive'Min (16, Width - 16 * Column), Positive'Min (16, Height - 16 * Row));
         end loop;
      end loop;
      return Sum;
   end Of_Large;

   function Large_Transformed is new Of_Large (Measures.Transformed);
   function Large_Squares is new Of_Large (Measures.Squares);
   function Large_Difference is new Of_Large (Measures.Difference);

   function Difference
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive) return Natural renames Large_Difference;
   function Transformed
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive) return Natural renames Large_Transformed;
   function Squares
     (A : Pixel_Array; At_A : Natural; Stride_A : Positive; B : Pixel_Array; At_B : Natural; Stride_B : Positive;
      Width, Height : Positive) return Natural renames Large_Squares;

   ---------------------------------------------------------------------------------------------------------------

   type Offset is record
      Col, Row : Integer;
   end record;
   type Offset_List is array (Positive range <>) of Offset;
   Hexagon : constant Offset_List := [(-2, 0), (-1, -2), (1, -2), (2, 0), (1, 2), (-1, 2)];
   Around  : constant Offset_List := [(0, -1), (-1, 0), (1, 0), (0, 1), (-1, -1), (1, -1), (-1, 1), (1, 1)];

   procedure Search
     (Source    : Pixel_Array;
      At_Source : Natural;
      Stride    : Positive;
      R         : Reference_Plane;
      X, Y      : Natural;
      Width     : Positive;
      Height    : Positive;
      Kernels   : Kernel_Set;
      Costs     : Difference_Costs;
      Plan      : Search_Plan;
      Guess     : Vector;
      Near      : Vector_List;
      Found     : out Vector;
      Cost      : out Natural)
   is
      Origin : constant Natural := R.Origin + Y * R.Stride + X;
      B_X, B_Y : Integer := 0;           --  the best so far, in whole samples
      Least  : Natural := Natural'Last;

      --  Natural'Last if the vector cannot be coded.
      function Bits (Row, Col : Integer) return Natural is
         D_R : constant Integer := (Row - Integer (Guess.Row)) / Plan.Step;
         D_C : constant Integer := (Col - Integer (Guess.Col)) / Plan.Step;
      begin
         return (if D_R in Costs'Range (2) and then D_C in Costs'Range (2)
                 then (Costs (0, D_R) + Costs (1, D_C)) * Plan.Lambda / 256
                 else Natural'Last);
      end Bits;

      procedure Try (Col, Row : Integer) is
         This : Natural;
      begin
         if Usable (R, X, Y, 8 * Row, 8 * Col, Width, Height) then
            This := Bits (8 * Row, 8 * Col);
            if This < Least then
               This := This
                 + 16 * Difference (Source, At_Source, Stride, R.Data.all, Origin + Row * R.Stride + Col, R.Stride,
                                    Width, Height);
               if This < Least then
                  Least := This;
                  B_X := Col;
                  B_Y := Row;
               end if;
            end if;
         end if;
      end Try;

      procedure Try_Near (V : Vector) is
      begin
         Try ((Integer (V.Col) + 4 + 8 * 4_096) / 8 - 4_096, (Integer (V.Row) + 4 + 8 * 4_096) / 8 - 4_096);
      end Try_Near;

      procedure Descend (Offsets : Offset_List; Turns : Positive) is
         C_X, C_Y : Integer;
      begin
         for Turn in 1 .. Turns loop
            C_X := B_X;
            C_Y := B_Y;
            for D of Offsets loop
               Try (C_X + D.Col, C_Y + D.Row);
            end loop;
            exit when C_X = B_X and then C_Y = B_Y;
         end loop;
      end Descend;

      Block : Pixel_Array (0 .. 64 * 64 - 1);

      --  Nearly the same from the planes of halves: a quarter is the mean of the two samples it lies between.
      function Near_Cost (V : Vector) return Natural is
         F_X  : constant Natural := (Integer (V.Col) mod 8) / 2;
         F_Y  : constant Natural := (Integer (V.Row) mod 8) / 2;
         Base : constant Natural :=
           Origin + (Integer (V.Row) - 2 * F_Y) / 8 * R.Stride + (Integer (V.Col) - 2 * F_X) / 8;
         Right : constant Natural := Base + (if F_X = 3 then 1 else 0);
         Below : constant Natural := Base + (if F_Y = 3 then R.Stride else 0);
         Mean  : Boolean := True;
         A, B  : Natural range 0 .. 3 := 0;        --  planes; 0 is the picture
         At_A, At_B : Natural := Base;
         Strip : constant Positive := Positive'Min (16, Width);

         function Cost_In (P : Pixel_Array) return Natural is
           (16 * Transformed (Source, At_Source, Stride, P, At_A, R.Stride, Width, Height));

         procedure Join (P, Q : Pixel_Array) is
         begin
            for K in 0 .. Width / Strip - 1 loop
               Measures.Average
                 (P, At_A + K * Strip, R.Stride, Q, At_B + K * Strip, R.Stride, Strip, Height, Block, K * Strip, 64);
            end loop;
         end Join;
      begin
         if F_X mod 2 = 0 and then F_Y mod 2 = 0 then
            A := F_X / 2 + F_Y;
            Mean := False;
         elsif F_X mod 2 = 1 and then F_Y mod 2 = 1 then
            A := 1;
            At_A := Below;
            B := 2;
            At_B := Right;
         elsif F_X mod 2 = 1 then
            A := F_Y;
            B := F_Y + 1;
            At_A := Right;
         else
            A := F_X / 2;
            B := F_X / 2 + 2;
            At_A := Below;
         end if;
         if not Mean then
            return (if A = 0 then Cost_In (R.Data.all) else Cost_In (R.Halves (A).all));
         elsif A = 0 then
            Join (R.Data.all, R.Halves (B).all);
         else
            Join (R.Halves (A).all, R.Halves (B).all);
         end if;
         return 16 * Transformed (Source, At_Source, Stride, Block, 0, 64, Width, Height);
      end Near_Cost;

      Exact : Boolean := Stills."=" (R.Halves (1), null);

      function Fine_Cost (V : Vector) return Natural is
         This : constant Natural := Bits (Integer (V.Row), Integer (V.Col));
      begin
         if This = Natural'Last then
            return This;
         elsif not Exact and then V.Row mod 2 = 0 and then V.Col mod 2 = 0 then
            return This + Near_Cost (V);
         end if;
         Fetch (R, X, Y, V, Width, Height, Kernels, Block, 0, 64);
         return This + 16 * Transformed (Source, At_Source, Stride, Block, 0, 64, Width, Height);
      end Fine_Cost;

      Centre : Vector;
      This   : Natural;
      Size   : Positive;
      Sides  : array (1 .. 4) of Natural;

      procedure Try_Fine (D : Offset; Its_Cost : out Natural) is
         V : constant Vector := (Centre.Row + Integer_16 (Size * D.Row), Centre.Col + Integer_16 (Size * D.Col));
      begin
         Its_Cost := Natural'Last;
         if Usable (R, X, Y, Integer (V.Row), Integer (V.Col), Width, Height) then
            Its_Cost := Fine_Cost (V);
            if Its_Cost < Cost then
               Cost := Its_Cost;
               Found := V;
            end if;
         end if;
      end Try_Fine;
   begin
      Found := (0, 0);
      Cost := Natural'Last;
      Try (0, 0);
      Try_Near (Guess);
      for V of Near loop
         Try_Near (V);
      end loop;
      if Least = Natural'Last then
         return;
      end if;
      if Plan.Wide and then Least > 16 * 4 * Width * Height then
         declare
            C_X : constant Integer := B_X;
            C_Y : constant Integer := B_Y;
         begin
            for K in 1 .. (if Plan.How = Best then 5 else 3) loop
               for D of Hexagon loop
                  Try (C_X + D.Col * 2 ** K, C_Y + D.Row * 2 ** K);
               end loop;
            end loop;
         end;
      end if;
      if Plan.Close then
         Descend (Around (1 .. 4), 2);
      else
         Descend (Hexagon, (case Plan.How is when Fast => 6, when Normal => 12, when Best => 24));
         Descend (Around (1 .. (if Plan.How = Fast then 4 else 8)), 1);
      end if;

      Found := (Row => Integer_16 (8 * B_Y), Col => Integer_16 (8 * B_X));
      if Least > Plan.Limit then
         return;
      elsif Plan.Whole then
         Cost := Least;
         return;
      end if;
      Cost := Fine_Cost (Found);
      if (Integer (Guess.Row) mod 8 /= 0 or else Integer (Guess.Col) mod 8 /= 0)
        and then Usable (R, X, Y, Integer (Guess.Row), Integer (Guess.Col), Width, Height)
      then
         This := Fine_Cost (Guess);
         if This < Cost then
            Cost := This;
            Found := Guess;
         end if;
      end if;
      Size := 4;
      loop
         for Turn in 1 .. (if Plan.How = Fast then 1 else 2) loop
            Centre := Found;
            Sides := [others => Natural'Last];
            for K in 1 .. (if Plan.How = Best then 8 else 4) loop
               Try_Fine (Around (K), This);
               if K <= 4 then
                  Sides (K) := This;
               end if;
            end loop;
            if Plan.How = Normal then
               --  Of the corners only the one between the better sides.
               Try_Fine ((Col => (if Sides (2) < Sides (3) then -1 else 1),
                          Row => (if Sides (1) < Sides (4) then -1 else 1)), This);
            end if;
            exit when Found = Centre;
         end loop;
         exit when Size = Plan.Step;
         Size := Size / 2;
         if Size = 1 and then not Exact then
            Exact := True;
            Cost := Fine_Cost (Found);
         end if;
      end loop;
   end Search;

end Videolib.Internal.Encoders.Motion;
