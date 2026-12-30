with Videolib.Internal.Codecs.MPEG4_Samples;
with Videolib.Internal.Codecs.MS_Tables;
with Videolib.Internal.Codecs.VC1_Headers;
with Videolib.Internal.Codecs.VC1_Pictures;
with Videolib.Internal.Codecs.VC1_Tables;
with Videolib.Internal.Codecs.VC1_Texture;

package body Videolib.Internal.Codecs.VC1_Progressive is

   use MPEG4_Bits;
   use VC1_Headers;
   use VC1_Macroblocks;
   use VC1_Pictures;
   use VC1_Tables;

   ---------------------------------------------------------------------------------------------------------------
   --  Intra pictures.

   procedure Decode_Intra_Macroblock
     (S : in out Bit_Source; F : in out Picture_State; Column, Row : Natural; Valid : in out Boolean)
   is
      Index       : constant Natural := Index_Of (F, Column, Row);
      M           : Macroblock_State renames F.Pool.States (Index);
      Symbol      : Natural;
      Coded       : Coded_Blocks;
      Predict     : Boolean;
      Smooth      : Boolean := True;
      Interleaved : Boolean := False;

      --  The flag of the luma block in block column X and block row Y.
      function Levels_At (X, Y : Integer) return Boolean is
        (X >= 0 and then Y >= 2 * F.First_Row
         and then F.Pool.States (Index_Of (F, X / 2, Y / 2)).Slice = F.Slice
         and then F.Pool.States (Index_Of (F, X / 2, Y / 2)).Has_Levels (2 * (Y mod 2) + X mod 2));
   begin
      Start_Macroblock (F, Index);
      if F.Frame.Mode = Interlaced_Frame then
         Read_Plane_Flag (S, F, Field_Flags, Index, Interleaved);
         M.Interleaved := Interleaved;
      end if;
      MS_Tables.Read_Code (S, MS_Tables.Intra_Pattern_Book, Symbol, Valid);
      if not Valid then
         return;
      end if;
      Coded := Blocks_Of (Symbol);
      for B in Quarter loop
         declare
            X : constant Integer := 2 * Column + B mod 2;
            Y : constant Integer := 2 * Row + B / 2;
         begin
            Coded (B) := Coded (B)
              xor (if Levels_At (X - 1, Y - 1) = Levels_At (X, Y - 1) then Levels_At (X - 1, Y)
                   else Levels_At (X, Y - 1));
            M.Has_Levels (B) := Coded (B);
         end;
      end loop;
      if F.Stream.Profile = Advanced then
         Read_Plane_Flag (S, F, Prediction_Flags, Index, Predict);
         if F.Coding.Overlap = By_Macroblock then
            Read_Plane_Flag (S, F, Overlap_Flags, Index, Smooth);
         end if;
         Read_Quantizer (S, F, Column, Row, Valid);
      else
         Predict := Flag (S);
      end if;
      M.Smooth := F.Smoothing and then Smooth;
      for B in Block_Number loop
         exit when not Valid;
         Decode_Intra (S, F, Column, Row, B, Predict, Coded (B), Interleaved, Valid);
      end loop;
   end Decode_Intra_Macroblock;

   ---------------------------------------------------------------------------------------------------------------
   --  Vectors.

   type Coded_Vector is record
      Difference : Vector := Zero;
      Intra      : Boolean := False;
      More       : Boolean := False;
   end record;

   --  MVDATA (8.3.5.2.1), in quarters of a sample.
   procedure Read_Difference
     (S : in out Bit_Source; F : Picture_State; Item : out Coded_Vector; Valid : in out Boolean)
   is
      type Six is array (Natural range 0 .. 5) of Natural;
      Sizes   : constant Six := [0, 2, 3, 4, 5, 8];
      Offsets : constant Six := [0, 1, 3, 7, 15, 31];
      Half    : constant Natural := (if F.Coding.Vectors in One_Half | One_Half_Bilinear then 1 else 0);
      Index   : Natural;

      function Part (Kind : Natural) return Integer is
         Value : constant Natural := Read (S, Sizes (Kind) - (if Kind = 5 then Half else 0));
         Size  : constant Natural := Value / 2 + Offsets (Kind);
      begin
         return (if Value mod 2 = 1 then -Size else Size) * 2 ** Half;
      end Part;
   begin
      Item := (others => <>);
      MS_Tables.Read_Code (S, Vector_Books (F.Coding.Vector_Table), Index, Valid);
      if not Valid then
         return;
      end if;
      Index := Index + 1;
      if Index >= 37 then
         Item.More := True;
         Index := Index - 37;
      end if;
      if Index = 35 then
         Item.Difference.X := Read (S, Long_X (F.Coding.Vector_Range) - Half) * 2 ** Half;
         Item.Difference.Y := Read (S, Long_Y (F.Coding.Vector_Range) - Half) * 2 ** Half;
      elsif Index = 36 then
         Item.Intra := True;
      elsif Index > 0 then
         Item.Difference.X := Part (Index mod 6);
         Item.Difference.Y := Part (Index / 6);
      end if;
      Valid := Valid and then not S.Overrun;
   end Read_Difference;

   function Sum (F : Picture_State; Prediction, Difference : Vector) return Vector is
     (X => Wrapped (Prediction.X + Difference.X, Range_X (F.Coding.Vector_Range)),
      Y => Wrapped (Prediction.Y + Difference.Y, Range_Y (F.Coding.Vector_Range)));

   type Candidate is record
      There : Boolean := False;
      Intra : Boolean := False;
      Value : Vector := Zero;
   end record;

   --  The vector of the luma block in block column X and block row Y.
   function Candidate_At (F : Picture_State; X, Y : Integer; Backward : Boolean) return Candidate is
      Index : Natural;
   begin
      if X < 0 or else X >= 2 * F.Pool.Columns or else Y < 2 * F.First_Row then
         return (others => <>);
      end if;
      Index := Index_Of (F, X / 2, Y / 2);
      declare
         M : Macroblock_State renames F.Pool.States (Index);
         B : Block_State renames M.Blocks (2 * (Y mod 2) + X mod 2);
      begin
         return (There => M.Slice = F.Slice,
                 Intra => B.Intra,
                 Value => (if B.Intra then Zero
                           elsif Backward then M.Backward (2 * (Y mod 2) + X mod 2)
                           else B.Movement));
      end;
   end Candidate_At;

   --  Value moved so that a block at Place, Size quarters large, still touches a picture of Extent quarters.
   function Pulled (Value : Component; Place, Size, Extent : Integer) return Component is
     (if Place + Value < 4 - Size then 4 - Size - Place
      elsif Place + Value > Extent - 4 then Extent - 4 - Place
      else Value);

   function Pulled (F : Picture_State; Value : Vector; X, Y, Size : Integer) return Vector is
     (X => Pulled (Value.X, X, Size, 64 * F.Pool.Columns),
      Y => Pulled (Value.Y, Y, Size, 64 * F.Into.Rows));

   --  Predict the vector of a macroblock (Block is 0 and Whole set) or of one of its blocks. A bidirectional picture
   --  has no choice between neighbours, and its pull-back in the main profile works with half the coordinates.
   procedure Predict_Vector
     (S           : in out Bit_Source;
      F           : Picture_State;
      Column, Row : Natural;
      Block       : Quarter;
      Whole       : Boolean;
      Backward    : Boolean;
      Result      : out Vector)
   is
      Two_Way : constant Boolean := F.Coding.Kind = Bidirectional;
      X       : constant Natural := 2 * Column + Block mod 2;
      Y       : constant Natural := 2 * Row + Block / 2;
      Last    : constant Boolean := Column = F.Pool.Columns - 1;
      A       : constant Candidate := Candidate_At (F, X, Y - 1, Backward);
      C       : constant Candidate := Candidate_At (F, X - 1, Y, Backward);
      B       : constant Candidate :=
        (if F.Stream.First_Version and then not Whole and then Block = 0 and then Column = 0 and then Row > F.First_Row
         then Candidate_At (F, 2 * F.Pool.Columns - 1, Y - 2, Backward)
         else Candidate_At
          (F,
           (if Whole then (if Last then X - 1 else X + 2)
            else (case Block is
                     when 0 => (if Column = 0 then X + 1 else X - 1),
                     when 1 => (if Last then X - 1 else X + 1),
                     when 2 => X + 1,
                     when 3 => X - 1)),
           Y - 1, Backward));

      function Distance (Other : Candidate) return Natural is
        (abs (Result.X - Other.Value.X) + abs (Result.Y - Other.Value.Y));
   begin
      if A.There then
         if not B.There and then not C.There then
            Result := A.Value;
         else
            Result := (Median (A.Value.X, B.Value.X, C.Value.X), Median (A.Value.Y, B.Value.Y, C.Value.Y));
         end if;
      elsif C.There then
         Result := C.Value;
      else
         Result := Zero;
      end if;
      if Two_Way and then F.Stream.Profile /= Advanced then
         Result := (X => Pulled (Result.X, 32 * Column, 32, 32 * F.Pool.Columns),
                    Y => Pulled (Result.Y, 32 * Row, 32, 32 * F.Into.Rows));
      elsif Whole then
         Result := Pulled (F, Result, 64 * Column, 64 * Row, 64);
      else
         Result := Pulled (F, Result, 32 * X, 32 * Y, 32);
      end if;
      if not Two_Way and then A.There and then C.There
        and then (Distance (A) > 32 or else Distance (C) > 32)
      then
         Result := (if Flag (S) then A.Value else C.Value);
      end if;
   end Predict_Vector;

   ---------------------------------------------------------------------------------------------------------------
   --  Motion compensation.

   --  The simple and the main profile keep blocks near the picture (Figures 61 and 62): Place is the macroblock's
   --  position, Size its side and Extent the picture's, in samples.
   function Near_Picture (Value : Component; Place, Size, Extent : Integer) return Component is
      Part : constant Natural := Value mod 4;
      Full : constant Integer := Place + (Value - Part) / 4;
   begin
      return (if Full < -Size then 4 * (-Size - Place) + Part
              elsif Full > Extent then 4 * (Extent - Place) + Part
              else Value);
   end Near_Picture;

   function Near_Picture (F : Picture_State; Value : Vector; Column, Row : Natural; Size : Positive) return Vector is
     (if F.Stream.Profile = Advanced then Value
      else (X => Near_Picture (Value.X, Size * Column, Size, Size * F.Pool.Columns),
            Y => Near_Picture (Value.Y, Size * Row, Size, Size * F.Into.Rows)));

   procedure Predict_Whole
     (F : in out Picture_State; Column, Row : Natural; Source : Slot; Movement : Vector;
      Result : in out Prediction_Set)
   is
      From    : constant Reference := (Source => Source, others => <>);
      Luma    : constant Vector := Near_Picture (F, Movement, Column, Row, 16);
      Two_Way : constant Boolean := F.Coding.Kind = Bidirectional;
      Colour  : Vector := Chroma_Vector ((if Two_Way then Luma else Movement), F.Style.Fast_Chroma);
   begin
      if not Two_Way then
         Colour := Near_Picture (F, Colour, Column, Row, 8);
      end if;
      Predict_Luma (F.Pool, From, 16 * Column, 16 * Row, 16, 16, Luma, F.Style, Result);
      Predict_Chroma (F.Pool, From, 8 * Column, 8 * Row, 8, 8, Colour, F.Style, Result);
      for B in Block_Number range 4 .. 5 loop
         F.Pool.States (Index_Of (F, Column, Row)).Blocks (B).Movement := Colour;
      end loop;
   end Predict_Whole;

   --  The vector that stands for the vectors of the inter blocks; Count is their number.
   function Common_Vector (M : Macroblock_State) return Vector is
      V     : Vector_List := [others => Zero];
      Count : Natural := 0;
   begin
      for B in Quarter loop
         if not M.Blocks (B).Intra then
            V (Count) := M.Blocks (B).Movement;
            Count := Count + 1;
         end if;
      end loop;
      case Count is
         when 4 =>
            return (Median (V (0).X, V (1).X, V (2).X, V (3).X), Median (V (0).Y, V (1).Y, V (2).Y, V (3).Y));
         when 3 =>
            return (Median (V (0).X, V (1).X, V (2).X), Median (V (0).Y, V (1).Y, V (2).Y));
         when 2 =>
            return ((V (0).X + V (1).X) / 2, (V (0).Y + V (1).Y) / 2);
         when others =>
            return Zero;
      end case;
   end Common_Vector;

   procedure Predict_Quarters
     (F : in out Picture_State; Column, Row : Natural; Result : in out Prediction_Set)
   is
      From   : constant Reference := (Source => F.Before, others => <>);
      M      : Macroblock_State renames F.Pool.States (Index_Of (F, Column, Row));
      Colour : Vector;
   begin
      for B in Quarter loop
         if not M.Blocks (B).Intra then
            Predict_Luma (F.Pool, From, 16 * Column + 8 * (B mod 2), 16 * Row + 8 * (B / 2), 8, 8,
                          Near_Picture (F, M.Blocks (B).Movement, Column, Row, 16), F.Style, Result,
                          8 * (B mod 2) + 8 * MPEG4_Samples.Prediction_Stride * (B / 2));
         end if;
      end loop;
      if not M.Blocks (4).Intra then
         Colour := Near_Picture
           (F, Chroma_Vector (Common_Vector (M), F.Style.Fast_Chroma), Column, Row, 8);
         Predict_Chroma (F.Pool, From, 8 * Column, 8 * Row, 8, 8, Colour, F.Style, Result);
         M.Blocks (4).Movement := Colour;
         M.Blocks (5).Movement := Colour;
      end if;
   end Predict_Quarters;

   ---------------------------------------------------------------------------------------------------------------
   --  Blocks of predicted pictures.

   procedure Read_Pattern
     (S : in out Bit_Source; F : Picture_State; Coded : out Coded_Blocks; Valid : in out Boolean)
   is
      Symbol : Natural;
   begin
      MS_Tables.Read_Code (S, Pattern_Books (F.Coding.Pattern_Table), Symbol, Valid);
      Coded := (if Valid then Blocks_Of (Symbol) else [others => False]);
   end Read_Pattern;

   procedure Decode_Predicted_Macroblock
     (S : in out Bit_Source; F : in out Picture_State; Column, Row : Natural; Valid : in out Boolean)
   is
      Index    : constant Natural := Index_Of (F, Column, Row);
      M        : Macroblock_State renames F.Pool.States (Index);
      Four     : Boolean := False;
      Skipped  : Boolean;
      Predict  : Boolean := False;
      Coded    : Coded_Blocks := [others => False];
      Item     : Coded_Vector;
      Expected : Vector;
      Result   : Prediction_Set := [others => [others => 0]];

      procedure Decode_Whole is
      begin
         if not Skipped then
            Read_Difference (S, F, Item, Valid);
            if not Valid then
               return;
            end if;
         end if;
         if Item.Intra then
            for B of M.Blocks loop
               B.Intra := True;
            end loop;
         else
            Predict_Vector (S, F, Column, Row, 0, True, False, Expected);
            for B in Quarter loop
               M.Blocks (B).Movement := Sum (F, Expected, Item.Difference);
            end loop;
         end if;
         if Skipped then
            null;
         elsif Item.Intra and then not Item.More then
            Read_Quantizer (S, F, Column, Row, Valid);
            Predict := Flag (S);
         elsif Item.More then
            if Item.Intra then
               Predict := Flag (S);
            end if;
            Read_Pattern (S, F, Coded, Valid);
            Read_Quantizer (S, F, Column, Row, Valid);
         end if;
         if not Item.Intra then
            Predict_Whole (F, Column, Row, F.Before, M.Blocks (0).Movement, Result);
            Write (F.Pool, F.Into, Column, Row, Result);
         end if;
      end Decode_Whole;

      procedure Decode_Quarters is
         Count     : Natural := 0;
         Any       : Boolean;
         Ignored   : Boolean;
         DC        : VC1_Texture.Level;
         Neighbour : Boolean := False;
      begin
         M.Whole := False;
         if not Skipped then
            Read_Pattern (S, F, Coded, Valid);
         end if;
         for B in Quarter loop
            exit when not Valid;
            Item := (others => <>);
            if Coded (B) then
               Read_Difference (S, F, Item, Valid);
            end if;
            if Item.Intra then
               M.Blocks (B).Intra := True;
               Count := Count + 1;
            else
               Predict_Vector (S, F, Column, Row, B, False, False, Expected);
               M.Blocks (B).Movement := Sum (F, Expected, Item.Difference);
            end if;
            Coded (B) := Item.More;
         end loop;
         if not Valid then
            return;
         end if;
         M.Blocks (4).Intra := Count >= 3;
         M.Blocks (5).Intra := Count >= 3;
         if Count < 4 then
            Predict_Quarters (F, Column, Row, Result);
            Write (F.Pool, F.Into, Column, Row, Result);
         end if;
         if Skipped or else (Count = 0 and then not (for some C of Coded => C)) then
            return;
         end if;
         Read_Quantizer (S, F, Column, Row, Valid);
         for B in Block_Number loop
            if M.Blocks (B).Intra then
               Look_Around (F, Column, Row, B, Any, Ignored, DC);
               Neighbour := Neighbour or else Any;
            end if;
         end loop;
         if Neighbour then
            Predict := Flag (S);
         end if;
      end Decode_Quarters;
   begin
      Start_Macroblock (F, Index);
      M.Smooth := F.Smoothing;
      if F.Coding.Vectors = Mixed then
         Read_Plane_Flag (S, F, Vector_Flags, Index, Four);
      end if;
      Read_Plane_Flag (S, F, Skip_Flags, Index, Skipped);
      if Four then
         Decode_Quarters;
      else
         Decode_Whole;
      end if;
      if Valid and then not Skipped then
         Decode_Blocks (S, F, Column, Row, Coded, Predict, False, Valid);
      end if;
      F.Pool.Pool (F.Into.Target).Motions (Index) :=
        (Movement => Common_Vector (M),
         Intra    => M.Blocks (4).Intra,
         others   => <>);
      if F.Stream.Profile /= Advanced then
         declare
            V : Vector renames F.Pool.Pool (F.Into.Target).Motions (Index).Movement;
         begin
            V := (Near_Picture (V.X, 8 * Column, 8, 8 * F.Pool.Columns),
                  Near_Picture (V.Y, 8 * Row, 8, 8 * F.Into.Rows));
         end;
      end if;
      F.Pool.Pool (F.Into.Target).Motions (Index).Lower := F.Pool.Pool (F.Into.Target).Motions (Index).Movement;
   end Decode_Predicted_Macroblock;

   ---------------------------------------------------------------------------------------------------------------
   --  Bidirectional pictures.

   procedure Decode_Bidirectional_Macroblock
     (S : in out Bit_Source; F : in out Picture_State; Column, Row : Natural; Factor : Natural;
      Valid : in out Boolean)
   is
      type Usage is (Forward, Backward, Interpolated, Direct);

      Index   : constant Natural := Index_Of (F, Column, Row);
      M       : Macroblock_State renames F.Pool.States (Index);
      Kept    : Kept_Motion renames F.Pool.Pool (F.After).Motions (Index);
      Is_Direct, Skipped : Boolean;
      Used    : Usage := Direct;
      Predict : Boolean := False;
      Coded   : Coded_Blocks := [others => False];
      Item    : Coded_Vector;
      Other   : Coded_Vector;
      More    : Boolean := True;
      Ahead   : Vector := Zero;
      Behind  : Vector := Zero;
      First, Second : Prediction_Set := [others => [others => 0]];

      function Scaled (By : Integer) return Vector is
        (Pulled (F, Scaled (F, Kept.Movement, By), 64 * Column, 64 * Row, 64));

      procedure Code (Coming_Back : Boolean; Difference : Vector; Result : out Vector) is
         Expected : Vector;
      begin
         Predict_Vector (S, F, Column, Row, 0, True, Coming_Back, Expected);
         Result := Sum (F, Expected, Difference);
      end Code;
   begin
      Start_Macroblock (F, Index);
      Read_Plane_Flag (S, F, Direct_Flags, Index, Is_Direct);
      Read_Plane_Flag (S, F, Skip_Flags, Index, Skipped);
      if not Is_Direct then
         if not Skipped then
            Read_Difference (S, F, Item, Valid);
            if not Valid then
               return;
            end if;
            More := Item.More;
         end if;
         if not Item.Intra then
            --  BMVTYPE: the shorter code is for the nearer reference.
            if not Flag (S) then
               Used := (if Factor >= 128 then Backward else Forward);
            elsif not Flag (S) then
               Used := (if Factor >= 128 then Forward else Backward);
            else
               Used := Interpolated;
            end if;
         end if;
      end if;
      if Item.Intra then
         for B of M.Blocks loop
            B.Intra := True;
         end loop;
         if not More then
            Read_Quantizer (S, F, Column, Row, Valid);
            Predict := Flag (S);
         else
            Predict := Flag (S);
            Read_Pattern (S, F, Coded, Valid);
            Read_Quantizer (S, F, Column, Row, Valid);
         end if;
      else
         if Used = Interpolated and then not Skipped and then More then
            Read_Difference (S, F, Other, Valid);
            if not Valid or else Other.Intra then
               Valid := False;
               return;
            end if;
            More := Other.More;
         end if;
         if not Kept.Intra and then F.Pool.Pool (F.After).Mode /= Interlaced_Fields then
            Ahead := Scaled (Factor);
            Behind := Scaled (Factor - 256);
         else
            Ahead := Pulled (F, Zero, 64 * Column, 64 * Row, 64);
            Behind := Ahead;
         end if;
         case Used is
            when Direct =>
               null;
            when Forward =>
               Code (False, Item.Difference, Ahead);
            when Backward =>
               Code (True, Item.Difference, Behind);
            when Interpolated =>
               Code (True, Item.Difference, Behind);
               Code (False, Other.Difference, Ahead);
         end case;
         for B in Quarter loop
            M.Blocks (B).Movement := Ahead;
         end loop;
         M.Backward := [others => Behind];
         if not Skipped and then More then
            Read_Pattern (S, F, Coded, Valid);
            Read_Quantizer (S, F, Column, Row, Valid);
         end if;
         if Used /= Backward then
            Predict_Whole (F, Column, Row, F.Before, Ahead, First);
            if Used /= Forward then
               Predict_Whole (F, Column, Row, F.After, Behind, Second);
               for P in Plane_Number loop
                  MPEG4_Samples.Average (First (P), Second (P));
               end loop;
            end if;
         else
            Predict_Whole (F, Column, Row, F.After, Behind, First);
         end if;
         Write (F.Pool, F.Into, Column, Row, First);
      end if;
      if Valid and then not Skipped then
         Decode_Blocks (S, F, Column, Row, Coded, Predict, False, Valid);
      end if;
   end Decode_Bidirectional_Macroblock;

   ---------------------------------------------------------------------------------------------------------------

   procedure Decode_Rows
     (S           : in out MPEG4_Bits.Bit_Source;
      F           : in out VC1_Macroblocks.Picture_State;
      First, Last : Natural;
      Valid       : out Boolean)
   is
      Factor : constant Natural := Factor_Of (F);
   begin
      Valid := True;
      for Row in First .. Last loop
         for Column in 0 .. F.Pool.Columns - 1 loop
            case F.Coding.Kind is
               when Intra | Intra_Bidirectional =>
                  Decode_Intra_Macroblock (S, F, Column, Row, Valid);
               when Predicted | Skipped =>
                  Decode_Predicted_Macroblock (S, F, Column, Row, Valid);
               when Bidirectional =>
                  Decode_Bidirectional_Macroblock (S, F, Column, Row, Factor, Valid);
            end case;
            if not Valid then
               return;
            end if;
         end loop;
      end loop;
   end Decode_Rows;

end Videolib.Internal.Codecs.VC1_Progressive;
