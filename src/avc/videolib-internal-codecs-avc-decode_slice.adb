separate (Videolib.Internal.Codecs.AVC)
procedure Decode_Slice
  (Codec  : in out AVC_Decoder;
   Source : in out Bit_Source;
   Header : Slice_Header;
   Lists  : Reference_Lists;
   Result : out Outcome)
is
   use AVC_Entropy;
   use AVC_Samples;

   PPS       : Picture_Parameters renames Codec.Picture_Sets (Header.Picture_Set);
   Pic       : Picture renames Codec.Pool (Codec.Current);
   MBs       : Macroblock_Array renames Codec.Macroblocks.all;
   Contexts  : Context_Array renames Codec.Contexts.all;
   Motions   : Motion_Array renames Pic.Motions.all;
   Width     : constant Positive := Codec.Active.Width_MBs;
   Total     : constant Positive := Width * Codec.Active.Height_MBs;
   Slice     : constant Positive := Codec.Slices;
   Luma      : Pixel_Array renames Pic.Planes (0).Data.all;
   Luma_Stride   : constant Positive := Pic.Planes (0).Stride;
   Chroma_Stride : constant Positive := Pic.Planes (1).Stride;
   Arithmetic    : constant Boolean := PPS.Arithmetic;

   Engine    : Arithmetic_Decoder;

   ---------------------------------------------------------------------------------------------------------------
   --  Block geometry.

   --  6.4.3: luma4x4BlkIdx to raster order and back; the mapping is its own inverse.
   type Block_Map is array (Block_Index) of Block_Index;
   Raster : constant Block_Map := [0, 1, 4, 5, 2, 3, 6, 7, 8, 9, 12, 13, 10, 11, 14, 15];

   --  Clauses 8.5.6 and 8.5.7: the zig-zag scans to raster order.
   Zig_Zag_4x4 : constant Block_Map := [0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15];
   type Scan_Map is array (Natural range 0 .. 63) of Natural range 0 .. 63;
   Zig_Zag_8x8 : constant Scan_Map :=
     [0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7,
      14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46,
      53, 60, 61, 54, 47, 55, 62, 63];

   ---------------------------------------------------------------------------------------------------------------
   --  Scaling (8.5.9).

   type Scale_4x4 is array (Natural range 0 .. 5, Natural range 0 .. 5, Block_Index) of Natural;
   type Scale_8x8 is array (Natural range 0 .. 1, Natural range 0 .. 5, Natural range 0 .. 63) of Natural;
   Level_Scale_4x4 : Scale_4x4;
   Level_Scale_8x8 : Scale_8x8;

   procedure Prepare_Scales is
      Weights : constant Scaling_Lists := Active_Lists (Codec.Active, PPS);
      type Small_Adjust is array (Natural range 0 .. 5, Natural range 0 .. 2) of Positive;
      Adjust_4x4 : constant Small_Adjust :=
        [[10, 16, 13], [11, 18, 14], [13, 20, 16], [14, 23, 18], [16, 25, 20], [18, 29, 23]];
      type Large_Adjust is array (Natural range 0 .. 5, Natural range 0 .. 5) of Positive;
      Adjust_8x8 : constant Large_Adjust :=
        [[20, 18, 32, 19, 25, 24], [22, 19, 35, 21, 28, 26], [26, 23, 42, 24, 33, 31], [28, 25, 45, 26, 35, 33],
         [32, 28, 51, 30, 40, 38], [36, 32, 58, 34, 46, 43]];
      I, J, Kind : Natural;
   begin
      for K in Block_Index loop
         I := Zig_Zag_4x4 (K) / 4;
         J := Zig_Zag_4x4 (K) mod 4;
         Kind := (if I mod 2 = 0 and then J mod 2 = 0 then 0 elsif I mod 2 = 1 and then J mod 2 = 1 then 1 else 2);
         for List in 0 .. 5 loop
            for M in 0 .. 5 loop
               Level_Scale_4x4 (List, M, Zig_Zag_4x4 (K)) := Weights (List) (K) * Adjust_4x4 (M, Kind);
            end loop;
         end loop;
      end loop;
      for K in 0 .. 63 loop
         I := Zig_Zag_8x8 (K) / 8;
         J := Zig_Zag_8x8 (K) mod 8;
         Kind :=
           (if I mod 4 = 0 and then J mod 4 = 0 then 0
            elsif I mod 2 = 1 and then J mod 2 = 1 then 1
            elsif I mod 4 = 2 and then J mod 4 = 2 then 2
            elsif (I mod 4 = 0 and then J mod 2 = 1) or else (I mod 2 = 1 and then J mod 4 = 0) then 3
            elsif (I mod 4 = 0 and then J mod 4 = 2) or else (I mod 4 = 2 and then J mod 4 = 0) then 4
            else 5);
         for List in 0 .. 1 loop
            for M in 0 .. 5 loop
               Level_Scale_8x8 (List, M, Zig_Zag_8x8 (K)) := Weights (6 + List) (K) * Adjust_8x8 (M, Kind);
            end loop;
         end loop;
      end loop;
   end Prepare_Scales;

   --  Level * Scale * 2 ** (QP / 6) / 2 ** Bits, rounded: the form of equations 8-321, 8-322, 8-336, 8-337,
   --  8-356 and 8-357.
   function Scaled (Level : Integer; Scale, QP, Bits : Natural) return Coefficient is
      Product : constant Integer_64 := Integer_64 (Level) * Integer_64 (Scale);
      Up      : constant Integer := QP / 6 - Bits;
   begin
      if Up >= 0 then
         return Confined (Product * 2 ** Up);
      else
         declare
            Rounded : constant Integer_64 := Product + 2 ** (-Up - 1);
         begin
            return Confined ((Rounded - Rounded mod 2 ** (-Up)) / 2 ** (-Up));
         end;
      end if;
   end Scaled;

   ---------------------------------------------------------------------------------------------------------------
   --  The macroblock being decoded.

   Address    : Natural := Header.First_MB;
   MB_X, MB_Y : Natural := 0;
   Has_A, Has_B, Has_C, Has_D : Boolean := False;
   QP         : Integer range 0 .. 51 := Header.QP;
   Changed_QP : Boolean := False;

   Coefficients : Residual (0 .. 255) := [others => 0];
   Chroma_Coefficients : Residual (0 .. 127) := [others => 0];
   --  The blocks of Coefficients (by raster order, or 0, 4, 8, 12 for 8x8 blocks) and of
   --  Chroma_Coefficients (Cb then Cr) that hold anything.
   type Block_Flags is array (Natural range <>) of Boolean;
   Luma_Filled   : Block_Flags (Block_Index) := [others => False];
   Chroma_Filled : Block_Flags (0 .. 7) := [others => False];

   Block : Coefficient_Block;

   procedure Bad (Detail : String; Kind : Verdict := Malformed) is
   begin
      if Result.Kind = Fine then
         Result := Failure (Kind, Detail & " in macroblock" & Address'Image);
      end if;
   end Bad;

   function In_Slice (Other : Integer) return Boolean is (Other >= 0 and then MBs (Other).Slice = Slice);

   procedure Locate is
   begin
      MB_X := Address mod Width;
      MB_Y := Address / Width;
      Has_A := MB_X > 0 and then In_Slice (Address - 1);
      Has_B := In_Slice (Address - Width);
      Has_C := MB_X < Width - 1 and then In_Slice (Address - Width + 1);
      Has_D := MB_X > 0 and then In_Slice (Address - Width - 1);
   end Locate;

   procedure Begin_Macroblock is
   begin
      Locate;
      MBs (Address) :=
        (Slice        => Slice,
         QP           => QP,
         Filter       => Header.Deblocking,
         Alpha_Offset => Header.Alpha_Offset,
         Beta_Offset  => Header.Beta_Offset,
         Cb_Offset    => PPS.Cb_Offset,
         Cr_Offset    => PPS.Cr_Offset,
         others       => <>);
      if Arithmetic then
         Contexts (Address) := (others => <>);
      end if;
   end Begin_Macroblock;

   function Bit (Value : Unsigned_32; Index : Natural) return Natural is
     (Natural (Shift_Right (Value, Index) and 1));

   ---------------------------------------------------------------------------------------------------------------
   --  Motion prediction (8.4.1). References and vectors of the macroblock and its neighbours, for both lists:
   --  row and column -1 hold blocks of A, B, C (column 4) and D.

   Not_Available : constant := -2;

   subtype Near is Integer range -1 .. 4;
   type Near_References is array (List_Id, Near range -1 .. 3, Near) of Integer range -2 .. 31;
   type Near_Vectors is array (List_Id, Near range -1 .. 3, Near) of Motion_Vector;
   Refs    : Near_References;
   Vectors : Near_Vectors;

   procedure Load_Neighbours (Last_List : List_Id) is

      procedure Load (List : List_Id; Row, Column : Near; There : Boolean; Other : Integer; B : Block_Index) is
      begin
         if not There then
            Refs (List, Row, Column) := Not_Available;
            Vectors (List, Row, Column) := (0, 0);
         else
            Refs (List, Row, Column) :=
              Integer (Motions (Other).References (List, (B / 8) * 2 + (B mod 4) / 2));
            Vectors (List, Row, Column) := Motions (Other).Vectors (List, B);
         end if;
      end Load;
   begin
      for List in 0 .. Last_List loop
         for I in 0 .. 3 loop
            Load (List, I, -1, Has_A, Address - 1, I * 4 + 3);
            Load (List, -1, I, Has_B, Address - Width, 12 + I);
            for J in 0 .. 4 loop
               Refs (List, I, J) := Not_Available;
            end loop;
         end loop;
         Load (List, -1, 4, Has_C, Address - Width + 1, 12);
         Load (List, -1, -1, Has_D, Address - Width - 1, 15);
      end loop;
   end Load_Neighbours;

   function Middle (A, B, C : Integer_16) return Integer_16 is
     (Integer_16'Max (Integer_16'Min (A, B), Integer_16'Min (Integer_16'Max (A, B), C)));

   type Neighbour is record
      Reference : Integer := Not_Available;
      Vector    : Motion_Vector;
   end record;

   function At_Block (List : List_Id; Row, Column : Near) return Neighbour is
     ((Reference => Refs (List, Row, Column), Vector => Vectors (List, Row, Column)));

   --  Neighbour C, or D in its place (8.4.1.3.2).
   function Corner (List : List_Id; X, Y : Block_Index; W : Positive) return Neighbour is
     (if Refs (List, Y - 1, X + W) /= Not_Available then At_Block (List, Y - 1, X + W)
      else At_Block (List, Y - 1, X - 1));

   --  Median prediction for the partition at block (X, Y), W blocks wide (8.4.1.3.1).
   function Predicted (List : List_Id; X, Y : Block_Index; W : Positive; Reference : Integer) return Motion_Vector
   is
      A : constant Neighbour := At_Block (List, Y, X - 1);
      B : constant Neighbour := At_Block (List, Y - 1, X);
      C : constant Neighbour := Corner (List, X, Y, W);
      Same_A : constant Boolean := A.Reference = Reference;
      Same_B : constant Boolean := B.Reference = Reference;
      Same_C : constant Boolean := C.Reference = Reference;
   begin
      if B.Reference = Not_Available and then C.Reference = Not_Available and then A.Reference /= Not_Available
      then
         return A.Vector;
      elsif Same_A and then not Same_B and then not Same_C then
         return A.Vector;
      elsif Same_B and then not Same_A and then not Same_C then
         return B.Vector;
      elsif Same_C and then not Same_A and then not Same_B then
         return C.Vector;
      else
         return (Middle (A.Vector.X, B.Vector.X, C.Vector.X), Middle (A.Vector.Y, B.Vector.Y, C.Vector.Y));
      end if;
   end Predicted;

   --  Give the blocks of a partition their reference and vector.
   procedure Assign
     (List : List_Id; X, Y : Block_Index; W, H : Positive; Reference : Integer; Vector : Motion_Vector) is
   begin
      for Row in Y .. Y + H - 1 loop
         for Column in X .. X + W - 1 loop
            Refs (List, Row, Column) := Reference;
            Vectors (List, Row, Column) := Vector;
            Motions (Address).Vectors (List, Row * 4 + Column) := Vector;
         end loop;
      end loop;
   end Assign;

   ---------------------------------------------------------------------------------------------------------------
   --  Direct prediction (8.4.1.2).

   type Reference_Pair is array (List_Id) of Integer;
   type Quarter_References is array (Quarter_Index) of Reference_Pair;
   Direct_References : Quarter_References;
   Direct_Vectors    : Vector_Set;
   --  8x8 blocks whose co-located block refers to a picture that is not in list 0.
   Direct_Lost       : array (Quarter_Index) of Boolean := [others => False];

   type Scale_Factors is array (Reference_Index) of Integer;
   Distance_Scale    : Scale_Factors := [others => 256];
   Long_Reference    : Block_Flags (Reference_Index) := [others => False];

   function Bounded (Low, High, Value : Integer) return Integer is
     (Integer'Max (Low, Integer'Min (High, Value)));

   --  DistScaleFactor (8-197, 8-201, 8-202) between list 0 picture First and list 1 picture Second.
   function Scale_Factor (First, Second : Picture_Index) return Integer is
      POC_0 : constant Integer := Codec.Pool (First).POC;
      T_B   : constant Integer := Bounded (-128, 127, Pic.POC - POC_0);
      T_D   : constant Integer := Bounded (-128, 127, Codec.Pool (Second).POC - POC_0);
      T_X   : Integer;
      Value : Integer;
   begin
      if T_D = 0 then
         return 256;
      end if;
      T_X := (16_384 + abs (T_D / 2)) / T_D;
      Value := T_B * T_X + 32;
      return Bounded (-1_024, 1_023, (Value - Value mod 64) / 64);
   end Scale_Factor;

   procedure Prepare_Direct is
      Col_Index : constant Picture_Count := Lists (1, 0);
      Inference : constant Boolean := Codec.Active.Direct_8x8;

      function Lowest (A, B : Integer) return Integer is
        (if A >= 0 and then B >= 0 then Integer'Min (A, B) else Integer'Max (A, B));

      --  The block whose motion stands for block B.
      function Source_Block (B : Block_Index) return Block_Index is
        (if not Inference then B else (B / 8) * 12 + ((B mod 4) / 2) * 3);

      --  The list whose motion the co-located block gives.
      function Used_List (Col : Motion; Quarter : Quarter_Index) return List_Id is
        (if Col.References (0, Quarter) >= 0 then 0 else 1);
   begin
      Direct_Lost := [others => False];
      if Col_Index = No_Picture or else Codec.Pool (Col_Index).Motions = null
        or else Codec.Pool (Col_Index).Non_Existing
      then
         Bad ("direct prediction without its reference picture", Missing_Reference);
         Direct_References := [others => [0, 0]];
         Direct_Vectors := [others => [others => (0, 0)]];
         return;
      end if;
      declare
         Col : Motion renames Codec.Pool (Col_Index).Motions (Address);
      begin
         if Header.Spatial_Direct then
            declare
               Reference : Reference_Pair;
               Vector    : array (List_Id) of Motion_Vector := [others => (0, 0)];
               Both_Zero : Boolean := False;
               Still     : constant Boolean := Codec.Pool (Col_Index).Marking = Short_Term;
            begin
               for List in List_Id loop
                  Reference (List) :=
                    Lowest (Refs (List, 0, -1),
                            Lowest (Refs (List, -1, 0), Corner (List, 0, 0, 4).Reference));
               end loop;
               if Reference (0) < 0 and then Reference (1) < 0 then
                  Reference := [0, 0];
                  Both_Zero := True;
               else
                  for List in List_Id loop
                     if Reference (List) >= 0 then
                        Vector (List) := Predicted (List, 0, 0, 4, Reference (List));
                     else
                        Reference (List) := No_Reference;
                     end if;
                  end loop;
               end if;
               Direct_References := [others => Reference];
               for B in Block_Index loop
                  declare
                     C       : constant Block_Index := Source_Block (B);
                     Quarter : constant Quarter_Index := (C / 8) * 2 + (C mod 4) / 2;
                     Used    : constant List_Id := Used_List (Col, Quarter);
                     Zero    : constant Boolean :=
                       Still and then not Col.Intra and then Col.References (Used, Quarter) = 0
                       and then Col.Vectors (Used, C).X in -1 .. 1 and then Col.Vectors (Used, C).Y in -1 .. 1;
                  begin
                     for List in List_Id loop
                        Direct_Vectors (List, B) :=
                          (if Both_Zero or else Reference (List) < 0 or else (Reference (List) = 0 and then Zero)
                           then (0, 0) else Vector (List));
                     end loop;
                  end;
               end loop;
            end;
         else
            for B in Block_Index loop
               declare
                  C       : constant Block_Index := Source_Block (B);
                  Quarter : constant Quarter_Index := (C / 8) * 2 + (C mod 4) / 2;
                  Used    : constant List_Id := Used_List (Col, Quarter);
                  Target  : Integer := 0;
                  V       : Motion_Vector;
                  Down    : Motion_Vector;

                  function Stretched (Value : Integer_16) return Integer_16 is
                     Product : constant Integer := Distance_Scale (Target) * Integer (Value) + 128;
                  begin
                     return Integer_16 (Bounded (-32_768, 32_767, (Product - Product mod 256) / 256));
                  end Stretched;

                  function Minus (A, B : Integer_16) return Integer_16 is
                    (Integer_16 (Bounded (-32_768, 32_767, Integer (A) - Integer (B))));
               begin
                  if not Col.Intra then
                     V := Col.Vectors (Used, C);
                     Target := -1;
                     for I in 0 .. Header.Active (0) - 1 loop
                        if Lists (0, I) /= No_Picture
                          and then Codec.Pool (Lists (0, I)).Identity = Col.Identities (Used, Quarter)
                        then
                           Target := I;
                           exit;
                        end if;
                     end loop;
                     if Target < 0 then
                        Direct_Lost ((B / 8) * 2 + (B mod 4) / 2) := True;
                        Target := 0;
                     end if;
                  end if;
                  Direct_References ((B / 8) * 2 + (B mod 4) / 2) := [Target, 0];
                  if Long_Reference (Target) then
                     Direct_Vectors (0, B) := V;
                     Direct_Vectors (1, B) := (0, 0);
                  else
                     Down := (Stretched (V.X), Stretched (V.Y));
                     Direct_Vectors (0, B) := Down;
                     Direct_Vectors (1, B) := (Minus (Down.X, V.X), Minus (Down.Y, V.Y));
                  end if;
               end;
            end loop;
         end if;
      end;
   end Prepare_Direct;

   ---------------------------------------------------------------------------------------------------------------
   --  Inter prediction (8.4.2).

   type Implicit_Table is array (Natural range 0 .. 15, Natural range 0 .. 15) of Integer range -1_023 .. 1_023;
   Implicit_Weights : Implicit_Table := [others => [others => 32]];
   Explicit : constant Boolean :=
     (Header.Kind = P_Slice and then PPS.Weighted_P) or else (Header.Kind = B_Slice and then PPS.Weighted_B = 1);
   Implicit : constant Boolean := Header.Kind = B_Slice and then PPS.Weighted_B = 2;

   procedure Prepare_References is
      Factor : Integer;
   begin
      if Header.Kind /= B_Slice or else Lists (1, 0) = No_Picture then
         return;
      end if;
      for I in 0 .. Header.Active (0) - 1 loop
         if Lists (0, I) /= No_Picture then
            Distance_Scale (I) := Scale_Factor (Lists (0, I), Lists (1, 0));
            Long_Reference (I) := Codec.Pool (Lists (0, I)).Marking = Long_Term
              or else Codec.Pool (Lists (1, 0)).POC = Codec.Pool (Lists (0, I)).POC;
            if Implicit then
               for J in 0 .. Header.Active (1) - 1 loop
                  if Lists (1, J) /= No_Picture
                    and then Codec.Pool (Lists (1, J)).POC /= Codec.Pool (Lists (0, I)).POC
                    and then Codec.Pool (Lists (0, I)).Marking = Short_Term
                    and then Codec.Pool (Lists (1, J)).Marking = Short_Term
                  then
                     Factor := Scale_Factor (Lists (0, I), Lists (1, J));
                     Factor := (Factor - Factor mod 4) / 4;
                     if Factor in -64 .. 128 then
                        Implicit_Weights (I, J) := Factor;
                     end if;
                  end if;
               end loop;
            end if;
         end if;
      end loop;
   end Prepare_References;

   type Window_Pair is array (List_Id) of AVC_Samples.Window;
   Windows : Window_Pair;

   --  Predict the partition at block (X, Y) of W x H blocks, whose blocks share one motion.
   procedure Predict_Partition (X, Y : Block_Index; W, H : Positive) is
      M       : Motion renames Motions (Address);
      B       : constant Block_Index := Y * 4 + X;
      Quarter : constant Quarter_Index := (Y / 2) * 2 + X / 2;
      Used    : array (List_Id) of Boolean;
      Ref     : array (List_Id) of Natural := [0, 0];

      procedure Combine (P : Plane_Index; Width, Height : AVC_Samples.Block_Width; At_Sample : Natural) is
         Target : Plane renames Pic.Planes (P);
         Log_WD : constant Natural := (if P = 0 then Header.Luma_Denominator else Header.Chroma_Denominator);
      begin
         if Used (0) and then Used (1) then
            if Explicit then
               declare
                  W_0 : Weight_Entry renames Header.Weights (0, Ref (0), P);
                  W_1 : Weight_Entry renames Header.Weights (1, Ref (1), P);
               begin
                  Store_Weighted (Windows (0), Windows (1), W_0.Weight, W_1.Weight, W_0.Offset, W_1.Offset, Log_WD,
                                  Width, Height, Target.Data.all, At_Sample, Target.Stride);
               end;
            elsif Implicit and then Implicit_Weights (Ref (0), Ref (1)) /= 32 then
               Store_Weighted (Windows (0), Windows (1), 64 - Implicit_Weights (Ref (0), Ref (1)),
                               Implicit_Weights (Ref (0), Ref (1)), 0, 0, 5, Width, Height, Target.Data.all,
                               At_Sample, Target.Stride);
            else
               Store_Average (Windows (0), Windows (1), Width, Height, Target.Data.all, At_Sample, Target.Stride);
            end if;
         else
            declare
               List : constant List_Id := (if Used (0) then 0 else 1);
            begin
               if Explicit then
                  Store_Weighted (Windows (List), Header.Weights (List, Ref (List), P).Weight,
                                  Header.Weights (List, Ref (List), P).Offset, Log_WD, Width, Height,
                                  Target.Data.all, At_Sample, Target.Stride);
               else
                  Store (Windows (List), Width, Height, Target.Data.all, At_Sample, Target.Stride);
               end if;
            end;
         end if;
      end Combine;
   begin
      for List in List_Id loop
         Used (List) := M.References (List, Quarter) >= 0;
         if Used (List) then
            Ref (List) := Natural (M.References (List, Quarter));
         end if;
      end loop;
      for P in Plane_Index loop
         declare
            Size : constant Positive := (if P = 0 then 4 else 2);
         begin
            for List in List_Id loop
               if Used (List) then
                  declare
                     Reference : Plane renames Codec.Pool (Lists (List, Ref (List))).Planes (P);
                     View : constant Plane_View :=
                       (Data   => Reference.Data,
                        Stride => Reference.Stride,
                        Width  => Width * 4 * Size,
                        Height => Codec.Active.Height_MBs * 4 * Size);
                     --  Quarter samples for luma, eighths for chroma.
                     Column : constant Integer :=
                       (MB_X * 4 + X) * Size * (if P = 0 then 4 else 8) + Integer (M.Vectors (List, B).X);
                     Line   : constant Integer :=
                       (MB_Y * 4 + Y) * Size * (if P = 0 then 4 else 8) + Integer (M.Vectors (List, B).Y);
                  begin
                     if P = 0 then
                        Interpolate_Luma (View, Column, Line, W * Size, H * Size, Windows (List));
                     else
                        Interpolate_Chroma (View, Column, Line, W * Size, H * Size, Windows (List));
                     end if;
                  end;
               end if;
            end loop;
            Combine (P, W * Size, H * Size,
                     (MB_Y * 4 + Y) * Size * Pic.Planes (P).Stride + (MB_X * 4 + X) * Size);
         end;
      end loop;
   end Predict_Partition;

   --  Whether the blocks (X, Y) .. (X + Side - 1, Y + Side - 1) share their vectors in both lists.
   function Uniform (X, Y : Block_Index; Side : Positive) return Boolean is
      M : Motion renames Motions (Address);
   begin
      for List in List_Id loop
         for Row in Y .. Y + Side - 1 loop
            for Column in X .. X + Side - 1 loop
               if M.Vectors (List, Row * 4 + Column) /= M.Vectors (List, Y * 4 + X) then
                  return False;
               end if;
            end loop;
         end loop;
      end loop;
      return True;
   end Uniform;

   --  Check the references of the macroblock and note the pictures they are.
   procedure Identify_References is
      M : Motion renames Motions (Address);
   begin
      for List in List_Id loop
         for Quarter in Quarter_Index loop
            if M.References (List, Quarter) >= 0 then
               declare
                  Which : constant Picture_Count := Lists (List, Natural (M.References (List, Quarter)));
               begin
                  if Which = No_Picture or else Codec.Pool (Which).Non_Existing then
                     Bad ("reference to a picture that is not there", Missing_Reference);
                     return;
                  end if;
                  M.Identities (List, Quarter) := Codec.Pool (Which).Identity;
               end;
            else
               M.Identities (List, Quarter) := No_Reference;
            end if;
         end loop;
      end loop;
   end Identify_References;

   type Partition_Shape is (Whole, Rows, Columns, Quarters);
   type Sub_Shape is (Whole, Rows, Columns, Blocks, Direct);
   type Sub_Shapes is array (Quarter_Index) of Sub_Shape;

   procedure Predict_Inter (Shape : Partition_Shape; Subs : Sub_Shapes) is
   begin
      Identify_References;
      if Result.Kind /= Fine then
         return;
      end if;
      case Shape is
         when Whole =>
            Predict_Partition (0, 0, 4, 4);
         when Rows =>
            Predict_Partition (0, 0, 4, 2);
            Predict_Partition (0, 2, 4, 2);
         when Columns =>
            Predict_Partition (0, 0, 2, 4);
            Predict_Partition (2, 0, 2, 4);
         when Quarters =>
            for Q in Quarter_Index loop
               declare
                  X : constant Block_Index := 2 * (Q mod 2);
                  Y : constant Block_Index := (Q / 2) * 2;
               begin
                  case Subs (Q) is
                     when Whole =>
                        Predict_Partition (X, Y, 2, 2);
                     when Rows =>
                        Predict_Partition (X, Y, 2, 1);
                        Predict_Partition (X, Y + 1, 2, 1);
                     when Columns =>
                        Predict_Partition (X, Y, 1, 2);
                        Predict_Partition (X + 1, Y, 1, 2);
                     when Direct | Blocks =>
                        if Subs (Q) = Direct and then Uniform (X, Y, 2) then
                           Predict_Partition (X, Y, 2, 2);
                        else
                           for I in 0 .. 3 loop
                              Predict_Partition (X + I mod 2, Y + I / 2, 1, 1);
                           end loop;
                        end if;
                  end case;
               end;
            end loop;
      end case;
   end Predict_Inter;

   --  Take the motion of 8x8 block Q in List from direct prediction.
   procedure Assign_Direct (List : List_Id; Q : Quarter_Index) is
      X : constant Block_Index := 2 * (Q mod 2);
      Y : constant Block_Index := (Q / 2) * 2;
   begin
      if Direct_Lost (Q) then
         Bad ("temporal direct prediction from a picture that is not in list 0", Missing_Reference);
      end if;
      Motions (Address).References (List, Q) := Integer_8 (Direct_References (Q) (List));
      for I in 0 .. 3 loop
         Assign (List, X + I mod 2, Y + I / 2, 1, 1, Direct_References (Q) (List),
                 Direct_Vectors (List, (Y + I / 2) * 4 + X + I mod 2));
      end loop;
   end Assign_Direct;

   --  B_Skip and B_Direct_16x16.
   procedure Predict_Direct_Macroblock is
   begin
      Motions (Address) := (Intra => False, others => <>);
      Load_Neighbours (1);
      Prepare_Direct;
      for List in List_Id loop
         for Q in Quarter_Index loop
            Assign_Direct (List, Q);
         end loop;
      end loop;
      if Uniform (0, 0, 4)
        and then (for all Q in Quarter_Index => Direct_References (Q) = Direct_References (0))
      then
         Predict_Inter (Whole, [others => Whole]);
      else
         Predict_Inter (Quarters, [others => Direct]);
      end if;
   end Predict_Direct_Macroblock;

   --  P_Skip (8.4.1.1).
   procedure Predict_Skipped is
      M      : Motion renames Motions (Address);
      Vector : Motion_Vector := (0, 0);
   begin
      M := (Intra => False, others => <>);
      M.References := [0 => [others => 0], 1 => [others => No_Reference]];
      Load_Neighbours (0);
      if Refs (0, 0, -1) /= Not_Available and then Refs (0, -1, 0) /= Not_Available
        and then not (Refs (0, 0, -1) = 0 and then Vectors (0, 0, -1) = (0, 0))
        and then not (Refs (0, -1, 0) = 0 and then Vectors (0, -1, 0) = (0, 0))
      then
         Vector := Predicted (0, 0, 0, 4, 0);
      end if;
      M.Vectors := [0 => [others => Vector], 1 => [others => (0, 0)]];
      Predict_Inter (Whole, [others => Whole]);
   end Predict_Skipped;

   ---------------------------------------------------------------------------------------------------------------
   --  Syntax elements with CABAC (9.3.2.5 and 9.3.3.1).

   function Next (Context : Context_Index) return Natural is (Decision (Engine, Context));

   function Skip_Flag return Boolean is
      Increment : constant Natural :=
        Boolean'Pos (Has_A and then not MBs (Address - 1).Skipped)
        + Boolean'Pos (Has_B and then not MBs (Address - Width).Skipped);
   begin
      return Next ((if Header.Kind = P_Slice then 11 else 24) + Increment) = 1;
   end Skip_Flag;

   --  The bins of an I macroblock type after the first (Table 9-36): 1 .. 25. The contexts are First + 1 for
   --  the third bin and so on; Suffix says that they are those of a suffix in P and B slices.
   function Intra_Type_Rest (First : Context_Index; Suffix : Boolean) return Natural is
      Value : Natural := 1;
      Two   : constant Natural := (if Suffix then 1 else 3);
   begin
      if Terminate_Bin (Engine) then
         return 25;
      end if;
      if Next (First + Two) = 1 then
         Value := Value + 12;
      end if;
      if Next (First + Two + 1) = 1 then
         Value := Value + 4 + 4 * Next (First + (if Suffix then 2 else 5));
         Value := Value + 2 * Next (First + (if Suffix then 3 else 6));
         return Value + Next (First + (if Suffix then 3 else 7));
      end if;
      Value := Value + 2 * Next (First + (if Suffix then 3 else 6));
      return Value + Next (First + (if Suffix then 3 else 7));
   end Intra_Type_Rest;

   --  mb_type with the numbers of tables 7-11, 7-13 and 7-14; intra types follow the inter types.
   function Macroblock_Type_CABAC return Natural is
      Increment : Natural;
      Value     : Natural;
   begin
      case Header.Kind is
         when I_Slice =>
            Increment := Boolean'Pos (Has_A and then MBs (Address - 1).Kind /= Intra_NxN)
              + Boolean'Pos (Has_B and then MBs (Address - Width).Kind /= Intra_NxN);
            return (if Next (3 + Increment) = 0 then 0 else Intra_Type_Rest (3, False));
         when P_Slice =>
            if Next (14) = 1 then
               return 5 + (if Next (17) = 0 then 0 else Intra_Type_Rest (17, True));
            elsif Next (15) = 0 then
               return (if Next (16) = 0 then 0 else 3);
            else
               return (if Next (17) = 0 then 2 else 1);
            end if;
         when B_Slice =>
            Increment := Boolean'Pos (Has_A and then not MBs (Address - 1).Direct)
              + Boolean'Pos (Has_B and then not MBs (Address - Width).Direct);
            if Next (27 + Increment) = 0 then
               return 0;
            elsif Next (30) = 0 then
               return 1 + Next (32);
            end if;
            Value := Next (31);
            for I in 1 .. 3 loop
               Value := Value * 2 + Next (32);
            end loop;
            case Value is
               when 0 .. 7  => return 3 + Value;
               when 13      => return 23 + (if Next (32) = 0 then 0 else Intra_Type_Rest (32, True));
               when 14      => return 11;
               when 15      => return 22;
               when others  => return 12 + (Value - 8) * 2 + Next (32);
            end case;
      end case;
   end Macroblock_Type_CABAC;

   function Sub_Type_CABAC return Natural is
      Value : Natural;
   begin
      if Header.Kind = P_Slice then
         if Next (21) = 1 then
            return 0;
         elsif Next (22) = 0 then
            return 1;
         else
            return (if Next (23) = 1 then 2 else 3);
         end if;
      end if;
      if Next (36) = 0 then
         return 0;
      elsif Next (37) = 0 then
         return 1 + Next (39);
      elsif Next (38) = 0 then
         Value := 2 * Next (39);
         return 3 + Value + Next (39);
      elsif Next (39) = 1 then
         return 11 + Next (39);
      else
         Value := 2 * Next (39);
         return 7 + Value + Next (39);
      end if;
   end Sub_Type_CABAC;

   function Reference_CABAC (List : List_Id; Q : Quarter_Index) return Natural is
      Here : Coding_Context renames Contexts (Address);
      A    : constant Boolean :=
        (if Q mod 2 = 1 then Here.Beyond_Zero (List, Q - 1)
         else Has_A and then Contexts (Address - 1).Beyond_Zero (List, Q + 1));
      B    : constant Boolean :=
        (if Q >= 2 then Here.Beyond_Zero (List, Q - 2)
         else Has_B and then Contexts (Address - Width).Beyond_Zero (List, Q + 2));
      Value : Natural := 0;
   begin
      if Next (54 + Boolean'Pos (A) + 2 * Boolean'Pos (B)) = 1 then
         Value := 1;
         if Next (58) = 1 then
            Value := 2;
            while Value < 32 and then Next (59) = 1 loop
               Value := Value + 1;
            end loop;
         end if;
      end if;
      return Value;
   end Reference_CABAC;

   --  One component of mvd_lX (UEG3, signed, uCoff 9); Sum is that of the magnitudes of A and B.
   function Difference_CABAC (First : Context_Index; Sum : Natural) return Integer is
      Value    : Natural := 0;
      Exponent : Natural := 3;
   begin
      if Next (First + (if Sum > 32 then 2 elsif Sum > 2 then 1 else 0)) = 0 then
         return 0;
      end if;
      Value := 1;
      while Value < 9 and then Next (First + Natural'Min (6, 2 + Value)) = 1 loop
         Value := Value + 1;
      end loop;
      if Value = 9 then
         while Exponent < 16 and then Bypass (Engine) = 1 loop
            Value := Value + 2 ** Exponent;
            Exponent := Exponent + 1;
         end loop;
         for B in reverse 0 .. Exponent - 1 loop
            Value := Value + Bypass (Engine) * 2 ** B;
         end loop;
      end if;
      return (if Bypass (Engine) = 1 then -Value else Value);
   end Difference_CABAC;

   function Coded_Pattern_CABAC return Natural is
      Luma_Bits : Natural := 0;
      Pattern_A : constant Natural := (if Has_A then MBs (Address - 1).Coded_Pattern else 15);
      Pattern_B : constant Natural := (if Has_B then MBs (Address - Width).Coded_Pattern else 15);

      function Unset (Pattern, Index : Natural) return Natural is (1 - (Pattern / 2 ** Index) mod 2);

      Chroma_A  : constant Natural := (if Has_A then Pattern_A / 16 else 0);
      Chroma_B  : constant Natural := (if Has_B then Pattern_B / 16 else 0);
      A, B      : Natural;
   begin
      for Q in Quarter_Index loop
         A := (if Q mod 2 = 1 then Unset (Luma_Bits, Q - 1) else Unset (Pattern_A, Q + 1));
         B := (if Q >= 2 then Unset (Luma_Bits, Q - 2) else Unset (Pattern_B, Q + 2));
         Luma_Bits := Luma_Bits + Next (73 + A + 2 * B) * 2 ** Q;
      end loop;
      if Next (77 + Boolean'Pos (Chroma_A > 0) + 2 * Boolean'Pos (Chroma_B > 0)) = 0 then
         return Luma_Bits;
      end if;
      return Luma_Bits + 16 + 16 * Next (81 + Boolean'Pos (Chroma_A = 2) + 2 * Boolean'Pos (Chroma_B = 2));
   end Coded_Pattern_CABAC;

   function QP_Delta_CABAC return Integer is
      Value : Natural := 0;
   begin
      if Next (60 + Boolean'Pos (Changed_QP)) = 1 then
         Value := 1;
         if Next (62) = 1 then
            Value := 2;
            while Value < 128 and then Next (63) = 1 loop
               Value := Value + 1;
            end loop;
         end if;
      end if;
      return (if Value mod 2 = 1 then Value / 2 + 1 else -(Value / 2));
   end QP_Delta_CABAC;

   ---------------------------------------------------------------------------------------------------------------
   --  Syntax elements of either kind.

   function Truncated (Max : Positive) return Natural is
     (if Max = 1 then 1 - Read (Source, 1) else Read_UE (Source, Max));

   --  Read ref_idx_lX for the 8x8 blocks First .. First + Span - 1 step Step.
   procedure Read_Reference (List : List_Id; Q : Quarter_Index; Value : out Natural) is
      Active : constant Natural := Header.Active (List);
   begin
      if Active <= 1 then
         Value := 0;
      elsif Arithmetic then
         Value := Reference_CABAC (List, Q);
         if Value >= Active then
            Bad ("reference index out of range");
            Value := 0;
         end if;
      else
         Value := Truncated (Active - 1);
      end if;
   end Read_Reference;

   --  Read mvd_lX of the partition at (X, Y) of W x H blocks, and give it its vector.
   procedure Read_Vector (List : List_Id; X, Y : Block_Index; W, H : Positive; Reference : Natural;
                          Prediction : Motion_Vector)
   is
      Here   : Coding_Context renames Contexts (Address);
      Across, Down : Integer;
      New_X, New_Y : Integer;
   begin
      if Arithmetic then
         declare
            B     : constant Block_Index := Y * 4 + X;
            Left  : constant Difference :=
              (if X > 0 then Here.Differences (List, B - 1)
               elsif Has_A then Contexts (Address - 1).Differences (List, B + 3) else (0, 0));
            Above : constant Difference :=
              (if Y > 0 then Here.Differences (List, B - 4)
               elsif Has_B then Contexts (Address - Width).Differences (List, B + 12) else (0, 0));
            Kept  : Difference;
         begin
            Across := Difference_CABAC (40, Natural (Left.X) + Natural (Above.X));
            Down := Difference_CABAC (47, Natural (Left.Y) + Natural (Above.Y));
            Kept := (Unsigned_8 (Integer'Min (255, abs Across)), Unsigned_8 (Integer'Min (255, abs Down)));
            for Row in Y .. Y + H - 1 loop
               for Column in X .. X + W - 1 loop
                  Here.Differences (List, Row * 4 + Column) := Kept;
               end loop;
            end loop;
         end;
      else
         Across := Read_SE (Source, -65_536, 65_536);
         Down := Read_SE (Source, -65_536, 65_536);
      end if;
      New_X := Integer (Prediction.X) + Across;
      New_Y := Integer (Prediction.Y) + Down;
      if New_X not in -16_384 .. 16_383 or else New_Y not in -16_384 .. 16_383 then
         Bad ("motion vector out of range");
         New_X := 0;
         New_Y := 0;
      end if;
      Assign (List, X, Y, W, H, Reference, (Integer_16 (New_X), Integer_16 (New_Y)));
   end Read_Vector;

   ---------------------------------------------------------------------------------------------------------------
   --  Macroblocks predicted between pictures (7.3.5.1 and 7.3.5.2).

   type List_Use is array (List_Id) of Boolean;
   type Use_Table is array (Natural range <>) of List_Use;
   First_Only  : constant List_Use := [True, False];
   Second_Only : constant List_Use := [False, True];
   Both        : constant List_Use := [True, True];

   --  Table 7-14, types 4 .. 21, which come in pairs of 16x8 and 8x16.
   Upper_Use : constant Use_Table (0 .. 8) :=
     [First_Only, Second_Only, First_Only, Second_Only, First_Only, Second_Only, Both, Both, Both];
   Lower_Use : constant Use_Table (0 .. 8) :=
     [First_Only, Second_Only, Second_Only, First_Only, Both, Both, First_Only, Second_Only, Both];
   --  Table 7-18.
   Sub_Use : constant Use_Table (0 .. 12) :=
     [Both, First_Only, Second_Only, Both, First_Only, First_Only, Second_Only, Second_Only, Both, Both, First_Only,
      Second_Only, Both];
   type Shape_Table is array (Natural range <>) of Sub_Shape;
   Sub_Shape_B : constant Shape_Table (0 .. 12) :=
     [Direct, Whole, Whole, Whole, Rows, Columns, Rows, Columns, Rows, Columns, Blocks, Blocks, Blocks];
   Sub_Shape_P : constant Shape_Table (0 .. 3) := [Whole, Rows, Columns, Blocks];

   Shape     : Partition_Shape := Whole;
   Subs      : Sub_Shapes := [others => Whole];

   procedure Read_Partitions (Uses : Use_Table; Count : Positive) is
      M : Motion renames Motions (Address);
      type Partition_References is array (List_Id, Natural range 0 .. 1) of Natural;
      Chosen : Partition_References := [others => [others => 0]];

      procedure Mark (List : List_Id; Part : Natural) is
      begin
         for Q in Quarter_Index loop
            if (case Shape is
                   when Rows    => Q / 2 = Part,
                   when Columns => Q mod 2 = Part,
                   when others  => True)
            then
               M.References (List, Q) := Integer_8 (Chosen (List, Part));
               if Arithmetic then
                  Contexts (Address).Beyond_Zero (List, Q) := Chosen (List, Part) > 0;
               end if;
            end if;
         end loop;
      end Mark;
   begin
      for List in List_Id loop
         for Part in 0 .. Count - 1 loop
            if Uses (Part) (List) then
               Read_Reference (List, (if Shape = Rows then 2 * Part else Part), Chosen (List, Part));
               Mark (List, Part);
            end if;
         end loop;
      end loop;
      for List in List_Id loop
         for Part in 0 .. Count - 1 loop
            declare
               X : constant Block_Index := (if Shape = Columns then 2 * Part else 0);
               Y : constant Block_Index := (if Shape = Rows then 2 * Part else 0);
               W : constant Positive := (if Shape = Columns then 2 else 4);
               H : constant Positive := (if Shape = Rows then 2 else 4);
               Reference : constant Natural := Chosen (List, Part);
               --  The neighbour that predicts a 16x8 or 8x16 partition alone (8.4.1.3).
               Guide : Neighbour;
            begin
               if Uses (Part) (List) then
                  case Shape is
                     when Rows =>
                        Guide := (if Part = 0 then At_Block (List, -1, 0) else At_Block (List, 2, -1));
                     when Columns =>
                        Guide := (if Part = 0 then At_Block (List, 0, -1) else Corner (List, 2, 0, 2));
                     when others =>
                        null;
                  end case;
                  Read_Vector (List, X, Y, W, H, Reference,
                               (if Guide.Reference = Reference then Guide.Vector
                                else Predicted (List, X, Y, W, Reference)));
               else
                  Assign (List, X, Y, W, H, No_Reference, (0, 0));
               end if;
            end;
         end loop;
      end loop;
   end Read_Partitions;

   procedure Read_Quarters (Zero_References : Boolean) is
      M      : Motion renames Motions (Address);
      Types  : array (Quarter_Index) of Natural := [others => 0];
      Limit  : constant Natural := (if Header.Kind = P_Slice then 3 else 12);
      Chosen : array (List_Id, Quarter_Index) of Natural := [others => [others => 0]];

      function Used (Q : Quarter_Index; List : List_Id) return Boolean is
        (if Header.Kind = P_Slice then List = 0 else Sub_Use (Types (Q)) (List));
   begin
      for Q in Quarter_Index loop
         Types (Q) := (if Arithmetic then Sub_Type_CABAC else Read_UE (Source, Limit));
         Subs (Q) := (if Header.Kind = P_Slice then Sub_Shape_P (Types (Q)) else Sub_Shape_B (Types (Q)));
      end loop;
      if (for some Q in Quarter_Index => Subs (Q) = Direct) then
         Prepare_Direct;
      end if;
      for List in List_Id loop
         for Q in Quarter_Index loop
            if Subs (Q) /= Direct and then Used (Q, List) then
               if not Zero_References then
                  Read_Reference (List, Q, Chosen (List, Q));
               end if;
               M.References (List, Q) := Integer_8 (Chosen (List, Q));
               if Arithmetic then
                  Contexts (Address).Beyond_Zero (List, Q) := Chosen (List, Q) > 0;
               end if;
            end if;
         end loop;
      end loop;
      for List in List_Id loop
         for Q in Quarter_Index loop
            declare
               X : constant Block_Index := 2 * (Q mod 2);
               Y : constant Block_Index := (Q / 2) * 2;
               R : constant Natural := Chosen (List, Q);

               procedure Part (Right, Down : Natural; W, H : Positive) is
               begin
                  Read_Vector (List, X + Right, Y + Down, W, H, R, Predicted (List, X + Right, Y + Down, W, R));
               end Part;
            begin
               if Subs (Q) = Direct then
                  Assign_Direct (List, Q);
               elsif not Used (Q, List) then
                  Assign (List, X, Y, 2, 2, No_Reference, (0, 0));
               else
                  case Subs (Q) is
                     when Whole =>
                        Part (0, 0, 2, 2);
                     when Rows =>
                        Part (0, 0, 2, 1);
                        Part (0, 1, 2, 1);
                     when Columns =>
                        Part (0, 0, 1, 2);
                        Part (1, 0, 1, 2);
                     when Blocks | Direct =>
                        for I in 0 .. 3 loop
                           Part (I mod 2, I / 2, 1, 1);
                        end loop;
                  end case;
               end if;
            end;
         end loop;
      end loop;
   end Read_Quarters;

   ---------------------------------------------------------------------------------------------------------------
   --  Residuals (7.3.5.3).

   --  QPc for a luma quantiser and a chroma offset (Table 8-15).
   function Chroma_QP (Luma_QP, Offset : Integer) return Natural is
     (Chroma_Quantiser (Bounded (0, 51, Luma_QP + Offset)));

   --  nC for a luma block and a chroma AC block (9.2.1).
   function Average_Total (There_A, There_B : Boolean; A, B : Unsigned_8) return Natural is
     (if There_A and then There_B then (Natural (A) + Natural (B) + 1) / 2
      elsif There_A then Natural (A) elsif There_B then Natural (B) else 0);

   function Luma_Total_Context (B : Block_Index) return Natural is
     (Average_Total
        (B mod 4 > 0 or else Has_A,
         B >= 4 or else Has_B,
         (if B mod 4 > 0 then MBs (Address).Luma (B - 1)
          elsif Has_A then MBs (Address - 1).Luma (B + 3) else 0),
         (if B >= 4 then MBs (Address).Luma (B - 4)
          elsif Has_B then MBs (Address - Width).Luma (B + 12) else 0)));

   function Chroma_Total_Context (P : Positive; Q : Quarter_Index) return Natural is
     (Average_Total
        (Q mod 2 > 0 or else Has_A,
         Q >= 2 or else Has_B,
         (if Q mod 2 > 0 then MBs (Address).Chroma (P, Q - 1)
          elsif Has_A then MBs (Address - 1).Chroma (P, Q + 1) else 0),
         (if Q >= 2 then MBs (Address).Chroma (P, Q - 2)
          elsif Has_B then MBs (Address - Width).Chroma (P, Q + 2) else 0)));

   --  coded_block_flag with its context (9.3.3.1.1.9): Flag is the bit of the block in Macroblock.Coded,
   --  Left and Above the bits of its neighbours, in this macroblock when Inside_A or Inside_B.
   function Is_Coded
     (Category : Block_Category; Flag, Left, Above : Natural; Inside_A, Inside_B : Boolean) return Boolean
   is
      Here    : Macroblock renames MBs (Address);
      Missing : constant Natural := Boolean'Pos (Here.Kind /= Inter);
      A : constant Natural :=
        (if Inside_A then Bit (Here.Coded, Left)
         elsif Has_A then Bit (MBs (Address - 1).Coded, Left) else Missing);
      B : constant Natural :=
        (if Inside_B then Bit (Here.Coded, Above)
         elsif Has_B then Bit (MBs (Address - Width).Coded, Above) else Missing);
   begin
      if Next (85 + 4 * Category + A + 2 * B) = 0 then
         return False;
      end if;
      Here.Coded := Here.Coded or Shift_Left (1, Flag);
      return True;
   end Is_Coded;

   --  Read a luma block of the category into Block; Block.Count is 0 when nothing is coded.
   procedure Read_Luma (Category : Block_Category; B : Block_Index) is
   begin
      if not Arithmetic then
         Read_Block (Source, (if Category = Luma_AC then 15 else 16), Luma_Total_Context (B), Block);
         MBs (Address).Luma (B) := (if Category = Luma_DC then 0 else Total_Count (Block.Count));
      elsif Category = Luma_DC then
         Block.Count := 0;
         if Is_Coded (Luma_DC, 24, 24, 24, False, False) then
            Read_Block (Engine, Luma_DC, Block);
         end if;
      else
         Block.Count := 0;
         if Is_Coded (Category, B, (if B mod 4 > 0 then B - 1 else B + 3), (if B >= 4 then B - 4 else B + 12),
                      B mod 4 > 0, B >= 4)
         then
            Read_Block (Engine, Category, Block);
         end if;
      end if;
   end Read_Luma;

   procedure Read_Residual is
      Here    : Macroblock renames MBs (Address);
      Pattern : constant Natural := Here.Coded_Pattern;
      Is_Inter : constant Natural := Boolean'Pos (Here.Kind = Inter);
      List    : constant Natural := 3 * Is_Inter;
      M       : constant Natural := Here.QP mod 6;
      B       : Block_Index;
   begin
      if Here.Kind = Intra_16x16 then
         Read_Luma (Luma_DC, 0);
         if Block.Count > 0 then
            declare
               C : array (Block_Index) of Integer := [others => 0];
               S : array (Block_Index) of Integer;
               P, Q : Integer;
            begin
               for K in 1 .. Block.Count loop
                  C (Zig_Zag_4x4 (Block.Positions (K))) := Block.Levels (K);
               end loop;
               --  Equation 8-320.
               for I in 0 .. 3 loop
                  P := C (4 * I) + C (4 * I + 1);
                  Q := C (4 * I + 2) + C (4 * I + 3);
                  S (4 * I) := P + Q;
                  S (4 * I + 1) := P - Q;
                  P := C (4 * I) - C (4 * I + 1);
                  Q := C (4 * I + 2) - C (4 * I + 3);
                  S (4 * I + 2) := P - Q;
                  S (4 * I + 3) := P + Q;
               end loop;
               for J in 0 .. 3 loop
                  P := S (J) + S (4 + J);
                  Q := S (8 + J) + S (12 + J);
                  C (J) := P + Q;
                  C (4 + J) := P - Q;
                  P := S (J) - S (4 + J);
                  Q := S (8 + J) - S (12 + J);
                  C (8 + J) := P - Q;
                  C (12 + J) := P + Q;
               end loop;
               for K in Block_Index loop
                  --  dcY is laid out as the blocks are (6.4.3 with Figure 6-10).
                  Coefficients (16 * K) := Scaled (C (K), Level_Scale_4x4 (0, M, 0), Here.QP, 6);
                  Luma_Filled (K) := Coefficients (16 * K) /= 0;
               end loop;
            end;
         end if;
      end if;
      for Q in Quarter_Index loop
         if (Pattern / 2 ** Q) mod 2 = 1 then
            if Here.Transform_8x8 then
               declare
                  First : constant Natural := 64 * Q;

                  procedure Keep (Position : Natural; Level : Integer) is
                     Place : constant Natural := Zig_Zag_8x8 (Position);
                  begin
                     Coefficients (First + Place) := Scaled (Level, Level_Scale_8x8 (Is_Inter, M, Place), Here.QP, 6);
                  end Keep;

                  Any : Boolean := False;
               begin
                  if Arithmetic then
                     Read_Block (Engine, Luma_8x8, Block);
                     for K in 1 .. Block.Count loop
                        Keep (Block.Positions (K), Block.Levels (K));
                     end loop;
                     Any := True;
                     for I in 0 .. 3 loop
                        Here.Coded := Here.Coded or Shift_Left (1, Raster (4 * Q + I));
                     end loop;
                  else
                     for I in 0 .. 3 loop
                        Read_Luma (Luma_4x4, Raster (4 * Q + I));
                        for K in 1 .. Block.Count loop
                           Keep (4 * Block.Positions (K) + I, Block.Levels (K));
                        end loop;
                        Any := Any or else Block.Count > 0;
                     end loop;
                  end if;
                  if Any then
                     Luma_Filled (4 * Q) := True;
                     for I in 0 .. 3 loop
                        Here.Nonzero := Here.Nonzero or Shift_Left (Unsigned_16 (1), Raster (4 * Q + I));
                     end loop;
                  end if;
               end;
            else
               for I in 0 .. 3 loop
                  B := Raster (4 * Q + I);
                  Read_Luma ((if Here.Kind = Intra_16x16 then Luma_AC else Luma_4x4), B);
                  if Block.Count > 0 then
                     Luma_Filled (B) := True;
                     Here.Nonzero := Here.Nonzero or Shift_Left (Unsigned_16 (1), B);
                     for K in 1 .. Block.Count loop
                        declare
                           Place : constant Block_Index :=
                             Zig_Zag_4x4 (Block.Positions (K) + (if Here.Kind = Intra_16x16 then 1 else 0));
                        begin
                           Coefficients (16 * B + Place) :=
                             Scaled (Block.Levels (K), Level_Scale_4x4 (List, M, Place), Here.QP, 4);
                        end;
                     end loop;
                  end if;
               end loop;
            end if;
         end if;
      end loop;

      if Pattern >= 16 then
         for P in 1 .. 2 loop
            Block.Count := 0;
            if not Arithmetic then
               Read_Block (Source, 4, 0, Block);
            elsif Is_Coded (Chroma_DC, 24 + P, 24 + P, 24 + P, False, False) then
               Read_Block (Engine, Chroma_DC, Block);
            end if;
            if Block.Count > 0 then
               declare
                  QP_C  : constant Natural :=
                    Chroma_QP (Here.QP, (if P = 1 then PPS.Cb_Offset else PPS.Cr_Offset));
                  Scale : constant Natural := Level_Scale_4x4 (List + P, QP_C mod 6, 0);
                  C     : array (Quarter_Index) of Integer := [others => 0];

                  --  Equation 8-326.
                  function DC (F : Integer) return Coefficient is
                     Product : constant Integer_64 := Integer_64 (F) * Integer_64 (Scale) * 2 ** (QP_C / 6);
                  begin
                     return Confined ((Product - Product mod 32) / 32);
                  end DC;
               begin
                  for K in 1 .. Block.Count loop
                     C (Block.Positions (K)) := Block.Levels (K);
                  end loop;
                  Chroma_Coefficients (64 * P - 64) := DC (C (0) + C (1) + C (2) + C (3));
                  Chroma_Coefficients (64 * P - 48) := DC (C (0) - C (1) + C (2) - C (3));
                  Chroma_Coefficients (64 * P - 32) := DC (C (0) + C (1) - C (2) - C (3));
                  Chroma_Coefficients (64 * P - 16) := DC (C (0) - C (1) - C (2) + C (3));
                  Chroma_Filled (4 * P - 4 .. 4 * P - 1) := [others => True];
               end;
            end if;
         end loop;
      end if;
      if Pattern >= 32 then
         for P in 1 .. 2 loop
            for Q in Quarter_Index loop
               Block.Count := 0;
               if not Arithmetic then
                  Read_Block (Source, 15, Chroma_Total_Context (P, Q), Block);
                  Here.Chroma (P, Q) := Total_Count (Block.Count);
               else
                  declare
                     First : constant Natural := 12 + 4 * P;
                  begin
                     if Is_Coded (Chroma_AC, First + Q, First + (if Q mod 2 = 1 then Q - 1 else Q + 1),
                                  First + (if Q >= 2 then Q - 2 else Q + 2), Q mod 2 = 1, Q >= 2)
                     then
                        Read_Block (Engine, Chroma_AC, Block);
                     end if;
                  end;
               end if;
               if Block.Count > 0 then
                  declare
                     QP_C  : constant Natural :=
                       Chroma_QP (Here.QP, (if P = 1 then PPS.Cb_Offset else PPS.Cr_Offset));
                     First : constant Natural := 64 * (P - 1) + 16 * Q;
                     Place : Block_Index;
                  begin
                     Chroma_Filled (4 * (P - 1) + Q) := True;
                     for K in 1 .. Block.Count loop
                        Place := Zig_Zag_4x4 (Block.Positions (K) + 1);
                        Chroma_Coefficients (First + Place) :=
                          Scaled (Block.Levels (K), Level_Scale_4x4 (List + P, QP_C mod 6, Place), QP_C, 4);
                     end loop;
                  end;
               end if;
            end loop;
         end loop;
      end if;
   end Read_Residual;

   function Luma_Place (X, Y : Natural) return Natural is
     ((MB_Y * 16 + Y) * Luma_Stride + MB_X * 16 + X);

   procedure Add_Luma is
   begin
      if MBs (Address).Transform_8x8 then
         for Q in Quarter_Index loop
            if Luma_Filled (4 * Q) then
               Add_8x8 (Coefficients, 64 * Q, Luma, Luma_Place (8 * (Q mod 2), (Q / 2) * 8), Luma_Stride);
               Luma_Filled (4 * Q) := False;
            end if;
         end loop;
      else
         for B in Block_Index loop
            if Luma_Filled (B) then
               Add_4x4 (Coefficients, 16 * B, Luma, Luma_Place ((B mod 4) * 4, (B / 4) * 4), Luma_Stride);
               Luma_Filled (B) := False;
            end if;
         end loop;
      end if;
   end Add_Luma;

   procedure Add_Chroma is
   begin
      for B in Chroma_Filled'Range loop
         if Chroma_Filled (B) then
            Add_4x4 (Chroma_Coefficients, 16 * B, Pic.Planes (1 + B / 4).Data.all,
                     (MB_Y * 8 + ((B mod 4) / 2) * 4) * Chroma_Stride + MB_X * 8 + 4 * (B mod 2), Chroma_Stride);
            Chroma_Filled (B) := False;
         end if;
      end loop;
   end Add_Chroma;

   ---------------------------------------------------------------------------------------------------------------
   --  Intra macroblocks (8.3).

   function Usable (There : Boolean; Other : Integer) return Boolean is
     (There and then not (PPS.Constrained_Intra and then MBs (Other).Kind = Inter));

   type Mode_List is array (Block_Index) of Directional_Mode;
   Modes : Mode_List := [others => 2];

   procedure Read_Intra_Modes (Large : Boolean) is
      Here      : Macroblock renames MBs (Address);
      Step      : constant Positive := (if Large then 4 else 1);
      B         : Block_Index;
      A_There, B_There : Boolean;
      A_Mode, B_Mode, Mode : Natural;
      Rest      : Natural;

      procedure Look (Inside, There : Boolean; Other : Integer; Inner, Outer : Integer; Mode : out Natural;
                      Usable_Mode : out Boolean) is
      begin
         Mode := 2;
         Usable_Mode := True;
         if Inside then
            Mode := Natural (Here.Intra_Modes (Inner));
         elsif not Usable (There, Other) then
            Usable_Mode := False;
         else
            Mode := Natural (MBs (Other).Intra_Modes (Outer));
         end if;
      end Look;

      Use_Predicted : Boolean;
      Count : constant Natural := 16 / Step;
   begin
      for I in 0 .. Count - 1 loop
         B := Raster (I * Step);
         Look (B mod 4 > 0, Has_A, Address - 1, B - 1, (B + 3) mod 16, A_Mode, A_There);
         Look (B >= 4, Has_B, Address - Width, B - 4, (B + 12) mod 16, B_Mode, B_There);
         Mode := (if A_There and then B_There then Natural'Min (A_Mode, B_Mode) else 2);
         Use_Predicted := (if Arithmetic then Next (68) = 1 else Read_Flag (Source));
         if not Use_Predicted then
            if Arithmetic then
               Rest := Next (69);
               Rest := Rest + 2 * Next (69);
               Rest := Rest + 4 * Next (69);
            else
               Rest := Read (Source, 3);
            end if;
            Mode := (if Rest < Mode then Rest else Rest + 1);
         end if;
         Modes (I) := Mode;
         for K in 0 .. Step - 1 loop
            Here.Intra_Modes (Raster (I * Step + K)) := Integer_8 (Mode);
         end loop;
      end loop;
   end Read_Intra_Modes;

   procedure Reconstruct_NxN is
      Here  : Macroblock renames MBs (Address);
      Large : constant Boolean := Here.Transform_8x8;
      Size  : constant Positive := (if Large then 8 else 4);
      Edge  : Edge_Samples := [others => 128];
      From_A : constant Boolean := Usable (Has_A, Address - 1);
      From_B : constant Boolean := Usable (Has_B, Address - Width);
      From_C : constant Boolean := Usable (Has_C, Address - Width + 1);
      From_D : constant Boolean := Usable (Has_D, Address - Width - 1);
   begin
      for I in 0 .. (if Large then 3 else 15) loop
         declare
            B : constant Block_Index := (if Large then (I / 2) * 8 + 2 * (I mod 2) else Raster (I));
            X : constant Natural := (B mod 4) * 4;
            Y : constant Natural := (B / 4) * 4;
            P : constant Natural := Luma_Place (X, Y);
            Left   : constant Boolean := X > 0 or else From_A;
            Above  : constant Boolean := Y > 0 or else From_B;
            Corner : constant Boolean :=
              (if X > 0 and then Y > 0 then True elsif X > 0 then From_B elsif Y > 0 then From_A else From_D);
            --  Whether the blocks above and to the right are decoded already.
            Right  : constant Boolean :=
              (if Y = 0 then (if X + Size < 16 then From_B else From_C)
               elsif X + Size >= 16 then False
               elsif Large then True
               else Raster (B - 3) < I);
            Mode   : constant Directional_Mode := Modes (I);
            Filled : constant Natural := (if Large then 4 * I else B);
         begin
            if (Mode in 0 | 3 .. 7 and then not Above) or else (Mode in 1 | 4 .. 6 | 8 and then not Left)
              or else (Mode in 4 .. 6 and then not Corner)
            then
               Bad ("intra prediction from samples that are not available");
               return;
            end if;
            if Left then
               for K in 0 .. Size - 1 loop
                  Edge (Size - 1 - K) := Natural (Luma (P + K * Luma_Stride - 1));
               end loop;
            end if;
            if Corner then
               Edge (Size) := Natural (Luma (P - Luma_Stride - 1));
            end if;
            if Above then
               for K in 0 .. Size - 1 loop
                  Edge (Size + 1 + K) := Natural (Luma (P - Luma_Stride + K));
               end loop;
               for K in Size .. 2 * Size - 1 loop
                  Edge (Size + 1 + K) :=
                    (if Right then Natural (Luma (P - Luma_Stride + K)) else Edge (2 * Size));
               end loop;
            end if;
            if Large then
               Smooth_Edge (Edge, Left, Above, Corner);
            end if;
            Predict_Directional (Mode, Size, Edge, Left, Above, Luma, P, Luma_Stride);
            if Luma_Filled (Filled) then
               if Large then
                  Add_8x8 (Coefficients, 64 * I, Luma, P, Luma_Stride);
               else
                  Add_4x4 (Coefficients, 16 * B, Luma, P, Luma_Stride);
               end if;
               Luma_Filled (Filled) := False;
            end if;
         end;
      end loop;
   end Reconstruct_NxN;

   --  A block mode that uses samples that are not there.
   function Impossible (Mode : Block_Mode; Left, Above, Corner : Boolean) return Boolean is
     (case Mode is
         when Vertical   => not Above,
         when Horizontal => not Left,
         when DC         => False,
         when Planar     => not (Left and then Above and then Corner));

   procedure Reconstruct_Intra_Blocks (Mode_16x16 : Natural) is
      Here  : Macroblock renames MBs (Address);
      Left  : constant Boolean := Usable (Has_A, Address - 1);
      Above : constant Boolean := Usable (Has_B, Address - Width);
      Corner : constant Boolean := Usable (Has_D, Address - Width - 1);
      Luma_Mode : constant Block_Mode :=
        (case Mode_16x16 is when 0 => Vertical, when 1 => Horizontal, when 2 => DC, when others => Planar);
      Chroma_Mode : constant Block_Mode :=
        (case Here.Chroma_Mode is when 0 => DC, when 1 => Horizontal, when 2 => Vertical, when 3 => Planar);
   begin
      if (Here.Kind = Intra_16x16 and then Impossible (Luma_Mode, Left, Above, Corner))
        or else Impossible (Chroma_Mode, Left, Above, Corner)
      then
         Bad ("intra prediction from samples that are not available");
         return;
      end if;
      if Here.Kind = Intra_16x16 then
         Predict_Block (Luma_Mode, 16, Left, Above, Luma, Luma_Place (0, 0), Luma_Stride);
         Add_Luma;
      else
         Reconstruct_NxN;
      end if;
      for P in 1 .. 2 loop
         Predict_Block (Chroma_Mode, 8, Left, Above, Pic.Planes (P).Data.all,
                        MB_Y * 8 * Chroma_Stride + MB_X * 8, Chroma_Stride);
      end loop;
      Add_Chroma;
   end Reconstruct_Intra_Blocks;

   procedure Read_PCM is
      Here : Macroblock renames MBs (Address);
   begin
      if Arithmetic then
         Source.Position := Natural_64'Min (Source.Stop, Consumed (Engine, Source));
      end if;
      if Source.Position mod 8 /= 0 then
         Skip (Source, Natural (8 - Source.Position mod 8));
      end if;
      if Source.Stop - Source.Position < 384 * 8 then
         Bad ("pcm samples run past the slice");
         return;
      end if;
      for Y in 0 .. 15 loop
         for X in 0 .. 15 loop
            Luma (Luma_Place (X, Y)) := Unsigned_8 (Read (Source, 8));
         end loop;
      end loop;
      for P in 1 .. 2 loop
         for Y in 0 .. 7 loop
            for X in 0 .. 7 loop
               Pic.Planes (P).Data ((MB_Y * 8 + Y) * Chroma_Stride + MB_X * 8 + X) := Unsigned_8 (Read (Source, 8));
            end loop;
         end loop;
      end loop;
      Here.QP := 0;
      Here.Coded_Pattern := 47;
      Here.Luma := [others => 16];
      Here.Chroma := [others => [others => 16]];
      Here.Coded := 16#07FF_FFFF#;
      Changed_QP := False;
      if Arithmetic then
         AVC_Entropy.Start (Engine, Source);
      end if;
   end Read_PCM;

   ---------------------------------------------------------------------------------------------------------------
   --  macroblock_layer (7.3.5).

   procedure Read_Transform_Flag is
      Here : Macroblock renames MBs (Address);
   begin
      Here.Transform_8x8 :=
        (if Arithmetic
         then Next (399 + Boolean'Pos (Has_A and then MBs (Address - 1).Transform_8x8)
                    + Boolean'Pos (Has_B and then MBs (Address - Width).Transform_8x8)) = 1
         else Read_Flag (Source));
   end Read_Transform_Flag;

   procedure Read_Pattern_And_Residual (Transform_Choice : Boolean) is
      Here  : Macroblock renames MBs (Address);
      Change : Integer;
   begin
      if Here.Kind /= Intra_16x16 then
         if Arithmetic then
            Here.Coded_Pattern := Coded_Pattern_CABAC;
         else
            declare
               Code : constant Natural := Read_UE (Source, 47);
            begin
               Here.Coded_Pattern :=
                 (if Here.Kind = Inter then AVC_Tables.Inter_Coded_Block_Pattern (Code)
                  else AVC_Tables.Intra_Coded_Block_Pattern (Code));
            end;
         end if;
         if Transform_Choice and then Here.Coded_Pattern mod 16 > 0 then
            Read_Transform_Flag;
         end if;
      end if;
      if Here.Coded_Pattern > 0 or else Here.Kind = Intra_16x16 then
         Change := (if Arithmetic then QP_Delta_CABAC else Read_SE (Source));
         if Change not in -26 .. 25 then
            Bad ("quantiser change out of range");
            return;
         end if;
         Changed_QP := Change /= 0;
         QP := (QP + Change + 52) mod 52;
         Here.QP := QP;
         Read_Residual;
      else
         Changed_QP := False;
      end if;
   end Read_Pattern_And_Residual;

   procedure Read_Intra_Macroblock (Kind : Natural) is
      Here : Macroblock renames MBs (Address);
   begin
      Motions (Address) := (Intra => True, others => <>);
      if Kind > 25 then
         Bad ("reserved macroblock type");
         return;
      elsif Kind = 25 then
         Here.Kind := Intra_PCM;
         Read_PCM;
         return;
      end if;
      Here.Kind := (if Kind = 0 then Intra_NxN else Intra_16x16);
      if Kind = 0 then
         if PPS.Transform_8x8 then
            Read_Transform_Flag;
         end if;
         Read_Intra_Modes (Here.Transform_8x8);
      else
         Here.Coded_Pattern := (((Kind - 1) / 4) mod 3) * 16 + (if Kind >= 13 then 15 else 0);
      end if;
      if Arithmetic then
         if Next (64 + Boolean'Pos (Has_A and then MBs (Address - 1).Chroma_Mode > 0)
                  + Boolean'Pos (Has_B and then MBs (Address - Width).Chroma_Mode > 0)) = 1
         then
            Here.Chroma_Mode := 1;
            while Here.Chroma_Mode < 3 and then Next (67) = 1 loop
               Here.Chroma_Mode := Here.Chroma_Mode + 1;
            end loop;
         end if;
      else
         Here.Chroma_Mode := Read_UE (Source, 3);
      end if;
      Read_Pattern_And_Residual (False);
      if Result.Kind = Fine then
         Reconstruct_Intra_Blocks ((if Kind = 0 then 0 else (Kind - 1) mod 4));
      end if;
   end Read_Intra_Macroblock;

   procedure Read_Inter_Macroblock (Kind : Natural) is
      Here  : Macroblock renames MBs (Address);
      Small : Boolean := False;
   begin
      Shape := Whole;
      Subs := [others => Whole];
      if Header.Kind = B_Slice and then Kind = 0 then
         Here.Direct := True;
         Predict_Direct_Macroblock;
         if Result.Kind = Fine then
            Read_Pattern_And_Residual (PPS.Transform_8x8 and then Codec.Active.Direct_8x8);
         end if;
      else
         Motions (Address) := (Intra => False, others => <>);
         Load_Neighbours (1);
         if Header.Kind = P_Slice then
            case Kind is
               when 0 =>
                  Read_Partitions ([0 => First_Only], 1);
               when 1 | 2 =>
                  Shape := (if Kind = 1 then Rows else Columns);
                  Read_Partitions ([0 .. 1 => First_Only], 2);
               when others =>
                  Shape := Quarters;
                  Read_Quarters (Zero_References => Kind = 4);
            end case;
         else
            case Kind is
               when 1 .. 3 =>
                  Read_Partitions
                    ([0 => (if Kind = 1 then First_Only elsif Kind = 2 then Second_Only else Both)], 1);
               when 22 =>
                  Shape := Quarters;
                  Read_Quarters (Zero_References => False);
               when others =>
                  Shape := (if Kind mod 2 = 0 then Rows else Columns);
                  Read_Partitions ([Upper_Use ((Kind - 4) / 2), Lower_Use ((Kind - 4) / 2)], 2);
            end case;
         end if;
         if Shape = Quarters then
            Small := (for some Q in Quarter_Index =>
                        Subs (Q) in Rows | Columns | Blocks
                        or else (Subs (Q) = Direct and then not Codec.Active.Direct_8x8));
         end if;
         if Result.Kind /= Fine then
            return;
         end if;
         Predict_Inter (Shape, Subs);
         if Result.Kind = Fine then
            Read_Pattern_And_Residual (PPS.Transform_8x8 and then not Small);
         end if;
      end if;
      Add_Luma;
      Add_Chroma;
   end Read_Inter_Macroblock;

   procedure Read_Macroblock is
      Kind        : Natural;
      First_Intra : constant Natural :=
        (case Header.Kind is when I_Slice => 0, when P_Slice => 5, when B_Slice => 23);
   begin
      Kind := (if Arithmetic then Macroblock_Type_CABAC else Read_UE (Source, First_Intra + 25));
      if Kind >= First_Intra then
         Read_Intra_Macroblock (Kind - First_Intra);
      else
         Read_Inter_Macroblock (Kind);
      end if;
   end Read_Macroblock;

   procedure Skip_Macroblock is
      Here : Macroblock renames MBs (Address);
   begin
      Here.Skipped := True;
      Changed_QP := False;
      if Header.Kind = P_Slice then
         Predict_Skipped;
      else
         Here.Direct := True;
         Predict_Direct_Macroblock;
      end if;
   end Skip_Macroblock;

   Run : Natural;
begin
   Result := (others => <>);
   Prepare_Scales;
   Prepare_References;
   if Arithmetic then
      if Source.Position mod 8 /= 0 then
         Skip (Source, Natural (8 - Source.Position mod 8));
      end if;
      AVC_Entropy.Set_Contexts (Engine, Header.Init_Column, Header.QP);
      AVC_Entropy.Start (Engine, Source);
      loop
         if Address >= Total then
            Address := Total - 1;
            Bad ("slice runs past the picture");
            exit;
         end if;
         Begin_Macroblock;
         if Header.Kind /= I_Slice and then Skip_Flag then
            Skip_Macroblock;
         else
            Read_Macroblock;
         end if;
         if Exhausted (Engine) or else Source.Failed then
            Bad ("slice data ends early");
         end if;
         exit when Result.Kind /= Fine;
         Address := Address + 1;
         exit when Terminate_Bin (Engine);
      end loop;
   else
      Macroblocks : loop
         if Header.Kind /= I_Slice then
            Run := Read_UE (Source, Total - Address);
            for I in 1 .. Run loop
               Begin_Macroblock;
               Skip_Macroblock;
               exit Macroblocks when Result.Kind /= Fine;
               Address := Address + 1;
            end loop;
            exit Macroblocks when Run > 0 and then not More_Data (Source);
         end if;
         if Address >= Total then
            Address := Total - 1;
            Bad ("slice runs past the picture");
            exit Macroblocks;
         end if;
         Begin_Macroblock;
         Read_Macroblock;
         if Source.Failed then
            Bad ("invalid or truncated slice data");
         end if;
         exit Macroblocks when Result.Kind /= Fine;
         Address := Address + 1;
         exit Macroblocks when not More_Data (Source);
      end loop Macroblocks;
      if Source.Failed then
         Bad ("invalid or truncated slice data");
      end if;
   end if;
   Codec.Next_MB := Address;
end Decode_Slice;
