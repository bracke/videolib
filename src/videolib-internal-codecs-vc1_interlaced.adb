with Videolib.Internal.Codecs.MPEG4_Samples;
with Videolib.Internal.Codecs.MS_Tables;
with Videolib.Internal.Codecs.VC1_Pictures;
with Videolib.Internal.Codecs.VC1_Tables;

package body Videolib.Internal.Codecs.VC1_Interlaced is

   use MPEG4_Bits;
   use VC1_Headers;
   use VC1_Macroblocks;
   use VC1_Pictures;
   use VC1_Tables;

   Stride : constant := MPEG4_Samples.Prediction_Stride;

   --  The number of the largest whole number of 2 ** Count in Value.
   function Down (Value : Integer; Count : Natural) return Integer is ((Value - Value mod 2 ** Count) / 2 ** Count);

   function Half (F : Picture_State) return Boolean is (F.Coding.Vectors in One_Half | One_Half_Bilinear);

   type Usage is (Forward, Backward, Interpolated, Direct);

   ---------------------------------------------------------------------------------------------------------------
   --  Elements of the macroblock layer.

   --  MVDATA (10.3.5.4.2), in quarters of a sample. Other says that the less likely predictor is used; only
   --  pictures with two reference fields code it.
   procedure Read_Difference
     (S : in out Bit_Source; F : Picture_State; Two_Fields : Boolean; Item : out Vector; Other : out Boolean;
      Valid : in out Boolean)
   is
      Unit    : constant Positive := (if Half (F) then 2 else 1);
      Symbol  : Natural;
      Index   : Natural;

      function Part (Size : Natural; Long : Boolean) return Integer is
         Value : constant Natural := Read (S, Size + (if Long then 1 else 0));
         Base  : constant Natural := (if Long then 2 ** Size - 1 else 2 ** (Size - 1));
         Total : constant Natural := Value / 2 + Base;
      begin
         return (if Value mod 2 = 1 then -Total else Total) * Unit;
      end Part;
   begin
      Item := Zero;
      Other := False;
      MS_Tables.Read_Code
        (S,
         (if Two_Fields then Two_Field_Vector_Books (F.Coding.Vector_Table)
          else One_Field_Vector_Books (F.Coding.Vector_Table mod 4)),
         Symbol, Valid);
      if not Valid then
         return;
      end if;
      if Symbol = (if Two_Fields then 125 else 71) then
         Item.X := Read (S, Long_X (F.Coding.Vector_Range)) * Unit;
         Index := Read (S, Long_Y (F.Coding.Vector_Range));
         if Two_Fields then
            Other := Index mod 2 = 1;
            Index := (Index + Index mod 2) / 2;
         end if;
         Item.Y := Index * Unit;
      else
         Index := (Symbol + 1) mod 9;
         if Index > 0 then
            Item.X := Part (Index, F.Coding.Wide_Changes);
         end if;
         Index := (Symbol + 1) / 9;
         if Two_Fields then
            Other := Index mod 2 = 1;
            Index := Index / 2;
         end if;
         if Index > 0 then
            Item.Y := Part (Index, F.Coding.Tall_Changes);
         end if;
      end if;
      Valid := Valid and then not S.Overrun;
   end Read_Difference;

   procedure Read_Pattern
     (S : in out Bit_Source; F : Picture_State; Coded : out Coded_Blocks; Valid : in out Boolean)
   is
      Symbol : Natural;
   begin
      MS_Tables.Read_Code (S, Interlaced_Pattern_Books (F.Coding.Pattern_Table), Symbol, Valid);
      Coded := (if Valid then Blocks_Of (Symbol + 1) else [others => False]);
   end Read_Pattern;

   --  Which vectors of a macroblock have a differential.
   procedure Read_Quarters
     (S : in out Bit_Source; F : Picture_State; Four : Boolean; Which : out Quarter_Flags; Valid : in out Boolean)
   is
      Symbol : Natural;
   begin
      if Four then
         MS_Tables.Read_Code (S, Four_Vector_Pattern_Books (F.Coding.Four_Vector_Table), Symbol, Valid);
      else
         MS_Tables.Read_Code (S, Two_Vector_Pattern_Books (F.Coding.Two_Vector_Table), Symbol, Valid);
         Symbol := 4 * (Symbol mod 4);
      end if;
      Which := [others => False];
      if Valid then
         for B in Quarter loop
            Which (B) := Symbol / 2 ** (3 - B) mod 2 = 1;
         end loop;
      end if;
   end Read_Quarters;

   --  Decode the blocks of an intra macroblock.
   procedure Decode_Intra_Blocks
     (S : in out Bit_Source; F : in out Picture_State; Column, Row : Natural; Coded : Coded_Blocks;
      Predict : Boolean; Valid : in out Boolean)
   is
      M : Macroblock_State renames F.Pool.States (Index_Of (F, Column, Row));
   begin
      for B of M.Blocks loop
         B.Intra := True;
      end loop;
      M.Smooth := F.Smoothing;
      if Valid then
         Decode_Blocks (S, F, Column, Row, Coded, Predict, M.Interleaved, Valid);
      end if;
   end Decode_Intra_Blocks;

   ---------------------------------------------------------------------------------------------------------------
   --  Vectors of interlaced frames.

   type Candidate is record
      There : Boolean := False;
      Value : Vector := Zero;
   end record;
   type Candidate_List is array (1 .. 3) of Candidate;

   --  The vector of a block of another macroblock, as the current one uses it: a macroblock with frame motion takes
   --  the mean of the two fields.
   function Taken (M : Macroblock_State; Block : Quarter; Fields, Back : Boolean) return Vector is
      function Get (B : Quarter) return Vector is (if Back then M.Backward (B) else M.Blocks (B).Movement);
      One   : constant Vector := Get (Block);
      Other : constant Vector := Get ((Block + 2) mod 4);
   begin
      return (if M.Fields and then not Fields then (Down (One.X + Other.X + 1, 1), Down (One.Y + Other.Y + 1, 1))
              else One);
   end Taken;

   --  Predict the vector of block Block (10.7.3.5); a vector for more blocks is that of the first one.
   function Expected_In_Frame
     (F : Picture_State; Column, Row : Natural; Block : Quarter; Back : Boolean) return Vector
   is
      Index : constant Natural := Index_Of (F, Column, Row);
      S     : State_Grid renames F.Pool.States.all;
      M     : Macroblock_State renames S (Index);
      C     : Candidate_List;
      Count : Natural := 0;

      procedure Take (Place : Positive; From : Natural; B : Quarter) is
      begin
         if S (From).Slice = F.Slice and then not S (From).Blocks (0).Intra then
            C (Place) := (True, Taken (S (From), B, M.Fields, Back));
         end if;
      end Take;

      function Own (B : Quarter) return Candidate is
        (True, (if Back then M.Backward (B) else M.Blocks (B).Movement));
   begin
      if Block mod 2 = 1 then
         C (1) := Own (Block - 1);
      elsif Column > 0 then
         Take (1, Index - 1, Block + 1);
      end if;
      if Block >= 2 and then not M.Fields then
         C (2) := Own (1);
         C (3) := Own (0);
      elsif Row > F.First_Row then
         declare
            Above : constant Natural := Index - F.Pool.Columns;
         begin
            Take (2, Above, (if M.Fields and then S (Above).Fields then Block
                             elsif Block < 2 then Block + 2 else Block));
            if Column < F.Pool.Columns - 1 then
               Take (3, Above + 1, (if M.Fields and then S (Above + 1).Fields then 2 * (Block / 2) else 2));
            elsif Column > 0 then
               Take (3, Above - 1, (if M.Fields and then S (Above - 1).Fields then 2 * (Block / 2) + 1 else 3));
            end if;
         end;
      end if;
      for K of C loop
         Count := Count + (if K.There then 1 else 0);
      end loop;
      if Count = 0 then
         return Zero;
      elsif Count = 1 then
         for K of C loop
            if K.There then
               return K.Value;
            end if;
         end loop;
      elsif M.Fields then
         declare
            function Opposite (V : Vector) return Boolean is (V.Y mod 8 >= 4);
            Others_Count : Natural := 0;
         begin
            for K of C loop
               Others_Count := Others_Count + (if K.There and then Opposite (K.Value) then 1 else 0);
            end loop;
            if Count < 3 or else Others_Count in 1 .. 2 then
               for K of C loop
                  if K.There and then Opposite (K.Value) = (Others_Count > Count - Others_Count) then
                     return K.Value;
                  end if;
               end loop;
            end if;
         end;
      end if;
      return (Median (C (1).Value.X, C (2).Value.X, C (3).Value.X),
              Median (C (1).Value.Y, C (2).Value.Y, C (3).Value.Y));
   end Expected_In_Frame;

   --  Predict the vector of block Block, add Difference and store it for all blocks in Which.
   procedure Store_In_Frame
     (F : in out Picture_State; Column, Row : Natural; Block : Quarter; Back : Boolean; Difference : Vector;
      Which : Quarter_Flags)
   is
      M : Macroblock_State renames F.Pool.States (Index_Of (F, Column, Row));
      E : constant Vector := Expected_In_Frame (F, Column, Row, Block, Back);
      V : constant Vector :=
        (Wrapped (E.X + Difference.X, Range_X (F.Coding.Vector_Range)),
         Wrapped (E.Y + Difference.Y, Range_Y (F.Coding.Vector_Range)));
   begin
      for B in Quarter loop
         if Which (B) then
            if Back then
               M.Backward (B) := V;
            else
               M.Blocks (B).Movement := V;
            end if;
         end if;
      end loop;
   end Store_In_Frame;

   All_Four : constant Quarter_Flags := [others => True];
   Upper    : constant Quarter_Flags := [0 | 1 => True, others => False];
   Lower    : constant Quarter_Flags := [2 | 3 => True, others => False];

   ---------------------------------------------------------------------------------------------------------------
   --  Motion compensation in interlaced frames.

   procedure Predict_Whole_In_Frame
     (F : Picture_State; Column, Row : Natural; Source : Slot; V : Vector; Result : in out Prediction_Set)
   is
      From : constant Reference := (Source => Source, others => <>);
   begin
      Predict_Luma (F.Pool, From, 16 * Column, 16 * Row, 16, 16, V, F.Style, Result);
      Predict_Chroma (F.Pool, From, 8 * Column, 8 * Row, 8, 8, Chroma_Vector (V, False), F.Style, Result);
   end Predict_Whole_In_Frame;

   --  Predict a macroblock with four vectors, for blocks or, if Fields, for the halves of the lines of either
   --  field. Top and Bottom are the references of blocks 0 and 1 and of blocks 2 and 3.
   procedure Predict_Parts_In_Frame
     (F : Picture_State; Column, Row : Natural; Fields : Boolean; Top, Bottom : Slot; V : Vector_List;
      Result : in out Prediction_Set)
   is
      type Sixteenths is array (Natural range 0 .. 15) of Natural;
      Rounded : constant Sixteenths := [0, 0, 1, 2, 4, 4, 5, 6, 2, 2, 3, 8, 6, 6, 7, 12];
      Loose   : Prediction_Set := [others => [others => 0]];

      --  A field vector in quarters of lines of the frame, as one in quarters of lines of the field that its
      --  first line lies in. Line is that of the block, and Base the block's row in either field.
      procedure Divide (Y : Component; Line, Base : Natural; Parity : out Natural; Inside : out Component) is
         First : constant Integer := Line + Down (Y, 2);
      begin
         Parity := First mod 2;
         Inside := 4 * (Down (First, 1) - Base) + Y mod 4;
      end Divide;
   begin
      for B in Quarter loop
         declare
            Source : constant Slot := (if B < 2 then Top else Bottom);
            X      : constant Natural := B mod 2;
            Half   : constant Natural := B / 2;
            Colour : Vector := Chroma_Vector (V (B), False);
            From   : Reference := (Source => Source, Field => Fields, Parity => 0);
            Moved  : Vector := V (B);
         begin
            if Fields then
               Colour.Y := 8 * Down (V (B).Y, 4) + Rounded (V (B).Y mod 16);
               Divide (V (B).Y, 16 * Row + Half, 8 * Row, From.Parity, Moved.Y);
               Predict_Luma (F.Pool, From, 16 * Column + 8 * X, 8 * Row, 8, 8, Moved, F.Style, Loose,
                             8 * X + 8 * Stride * Half);
               Moved := Colour;
               Divide (Colour.Y, 8 * Row + Half, 4 * Row, From.Parity, Moved.Y);
               Predict_Chroma (F.Pool, From, 8 * Column + 4 * X, 4 * Row, 4, 4, Moved, F.Style, Loose,
                               4 * X + 4 * Stride * Half);
            else
               Predict_Luma (F.Pool, From, 16 * Column + 8 * X, 16 * Row + 8 * Half, 8, 8, Moved, F.Style, Result,
                             8 * X + 8 * Stride * Half);
               Predict_Chroma (F.Pool, From, 8 * Column + 4 * X, 8 * Row + 4 * Half, 4, 4, Colour, F.Style, Result,
                               4 * X + 4 * Stride * Half);
            end if;
         end;
      end loop;
      if Fields then
         for P in Plane_Number loop
            declare
               Side : constant Positive := (if P = 1 then 16 else 8);
            begin
               for Line in 0 .. Side - 1 loop
                  declare
                     From : constant Natural := Stride * (Line / 2 + Side / 2 * (Line mod 2));
                  begin
                     Result (P) (Stride * Line .. Stride * Line + Side - 1) := Loose (P) (From .. From + Side - 1);
                  end;
               end loop;
            end;
         end loop;
      end if;
   end Predict_Parts_In_Frame;

   procedure Join (First : in out Prediction_Set; Second : Prediction_Set) is
   begin
      for P in Plane_Number loop
         MPEG4_Samples.Average (First (P), Second (P));
      end loop;
   end Join;

   ---------------------------------------------------------------------------------------------------------------
   --  Macroblocks of interlaced frames.

   type Motion_Kind is (One, Two_Fields, Four_Frame, Four_Fields, None);
   type Residue_Kind is (By_Frame, By_Field, Absent);
   type Frame_Choice is record
      Motion  : Motion_Kind := One;
      Coded   : Boolean := False;
      Residue : Residue_Kind := Absent;
   end record;
   type Frame_Choices is array (Natural range 0 .. 14) of Frame_Choice;

   --  Table 249: Coded says that a macroblock with one vector has a differential.
   Choices : constant Frame_Choices :=
     [(One, True, By_Frame), (One, True, By_Field), (One, True, Absent),
      (One, False, By_Frame), (One, False, By_Field),
      (Two_Fields, True, By_Frame), (Two_Fields, True, By_Field), (Two_Fields, True, Absent),
      (Four_Frame, True, By_Frame), (Four_Frame, True, By_Field), (Four_Frame, True, Absent),
      (Four_Fields, True, By_Frame), (Four_Fields, True, By_Field), (Four_Fields, True, Absent),
      (None, False, Absent)];

   procedure Read_Choice
     (S : in out Bit_Source; F : Picture_State; Item : out Frame_Choice; Valid : in out Boolean)
   is
      Symbol : Natural;
   begin
      if F.Coding.Four_Vectors and then F.Coding.Kind = Predicted then
         MS_Tables.Read_Code (S, Four_Vector_Mode_Books (F.Coding.Mode_Table mod 4), Symbol, Valid);
      else
         MS_Tables.Read_Code (S, Two_Vector_Mode_Books (F.Coding.Mode_Table mod 4), Symbol, Valid);
         if Symbol >= 8 then
            Symbol := 14;
         end if;
      end if;
      Item := (if Valid then Choices (Natural'Min (Symbol, 14)) else (others => <>));
   end Read_Choice;

   procedure Decode_Intra_In_Frame
     (S : in out Bit_Source; F : in out Picture_State; Column, Row : Natural; Valid : in out Boolean)
   is
      M       : Macroblock_State renames F.Pool.States (Index_Of (F, Column, Row));
      Coded   : Coded_Blocks := [others => False];
      Predict : Boolean;
   begin
      M.Interleaved := Flag (S);
      if Flag (S) then
         Read_Pattern (S, F, Coded, Valid);
      end if;
      Predict := Flag (S);
      Read_Quantizer (S, F, Column, Row, Valid);
      Decode_Intra_Blocks (S, F, Column, Row, Coded, Predict, Valid);
   end Decode_Intra_In_Frame;

   procedure Decode_Frame_Macroblock
     (S : in out Bit_Source; F : in out Picture_State; Column, Row, Factor : Natural; Valid : in out Boolean)
   is
      Index     : constant Natural := Index_Of (F, Column, Row);
      M         : Macroblock_State renames F.Pool.States (Index);
      Two_Way   : constant Boolean := F.Coding.Kind = Bidirectional;
      Choice    : Frame_Choice;
      Skipped   : Boolean;
      Is_Direct : Boolean := False;
      Switched  : Boolean := False;
      Used      : Usage := Forward;
      Coded     : Coded_Blocks := [others => False];
      Which     : Quarter_Flags := [others => False];
      Result    : Prediction_Set := [others => [others => 0]];

      --  Read the differential of a vector if Present, and store the vector.
      procedure Take (Block : Quarter; Back, Present : Boolean; Blocks : Quarter_Flags) is
         Difference : Vector := Zero;
         Ignored    : Boolean;
      begin
         if Valid and then Present then
            Read_Difference (S, F, False, Difference, Ignored, Valid);
         end if;
         if Valid then
            Store_In_Frame (F, Column, Row, Block, Back, Difference, Blocks);
         end if;
      end Take;

      function Ahead return Vector_List is [for B in Quarter => M.Blocks (B).Movement];

      procedure Take_Direct is
         Kept : Kept_Motion renames F.Pool.Pool (F.After).Motions (Index);
         --  A picture coded as two fields keeps the motion of its fields instead.
         Usable : constant Boolean := not Kept.Intra and then F.Pool.Pool (F.After).Mode /= Interlaced_Fields;
      begin
         for B in Quarter loop
            declare
               From : constant Vector :=
                 (if not Usable then Zero elsif B >= 2 and then M.Fields then Kept.Lower else Kept.Movement);
            begin
               M.Blocks (B).Movement := Scaled (F, From, Factor);
               M.Backward (B) := Scaled (F, From, Factor - 256);
            end;
         end loop;
      end Take_Direct;

      --  The vectors of a bidirectional macroblock, and those that following ones are predicted from.
      procedure Take_Two_Way is
         Back : constant Boolean := Used = Backward;
      begin
         if Used = Interpolated and then M.Fields then
            for B in Quarter loop
               Take (2 * (B / 2), B mod 2 = 1, Which (B), (if B < 2 then Upper else Lower));
            end loop;
         elsif Used = Interpolated then
            Take (0, False, Which (0), All_Four);
            Take (0, True, Which (1), All_Four);
         elsif M.Fields then
            Take (0, Back, Which (0), Upper);
            Take (2, Back xor Switched, Which (1), Lower);
            if Switched and then Back then
               M.Backward := [others => M.Backward (0)];
               for B in Quarter range 0 .. 1 loop
                  M.Blocks (B).Movement := M.Blocks (2).Movement;
               end loop;
            elsif Switched then
               M.Backward := [others => M.Backward (2)];
               for B in Quarter range 2 .. 3 loop
                  M.Blocks (B).Movement := M.Blocks (0).Movement;
               end loop;
            else
               Take (0, not Back, False, Upper);
               Take (2, not Back, False, Lower);
            end if;
         else
            Take (0, Back, Choice.Coded, All_Four);
            --  The other direction is predicted like the vector of a top field.
            M.Fields := True;
            Take (0, not Back, False, All_Four);
            M.Fields := False;
         end if;
      end Take_Two_Way;

      procedure Predict (Back_Top, Back_Bottom : Boolean; Into : in out Prediction_Set) is
         V : Vector_List := Ahead;
      begin
         if Back_Top then
            V (0 .. 1) := M.Backward (0 .. 1);
         end if;
         if Back_Bottom then
            V (2 .. 3) := M.Backward (2 .. 3);
         end if;
         if M.Whole then
            Predict_Whole_In_Frame (F, Column, Row, (if Back_Top then F.After else F.Before), V (0), Into);
         else
            Predict_Parts_In_Frame
              (F, Column, Row, M.Fields, (if Back_Top then F.After else F.Before),
               (if Back_Bottom then F.After else F.Before), V, Into);
         end if;
      end Predict;
   begin
      Start_Macroblock (F, Index);
      Read_Plane_Flag (S, F, Skip_Flags, Index, Skipped);
      if not Skipped then
         Read_Choice (S, F, Choice, Valid);
         if not Valid then
            return;
         end if;
      end if;
      if Choice.Motion = None then
         Decode_Intra_In_Frame (S, F, Column, Row, Valid);
      else
         M.Whole := Choice.Motion = One;
         M.Fields := Choice.Motion in Two_Fields | Four_Fields;
         M.Interleaved := Choice.Residue = By_Field or else (Choice.Residue = Absent and then M.Fields);
         if Two_Way then
            Read_Plane_Flag (S, F, Direct_Flags, Index, Is_Direct);
            if Is_Direct then
               Used := Direct;
            else
               if not Flag (S) then
                  Used := (if Factor >= 128 then Backward else Forward);
               elsif not Flag (S) then
                  Used := (if Factor >= 128 then Forward else Backward);
               else
                  Used := Interpolated;
               end if;
               if M.Fields and then Used /= Interpolated then
                  Switched := Flag (S);
               end if;
            end if;
         end if;
         if Choice.Residue /= Absent then
            Read_Pattern (S, F, Coded, Valid);
         end if;
         if Skipped or else Is_Direct then
            null;
         elsif Choice.Motion in Four_Frame | Four_Fields or else (Used = Interpolated and then M.Fields) then
            Read_Quarters (S, F, True, Which, Valid);
         elsif M.Fields or else Used = Interpolated then
            Read_Quarters (S, F, False, Which, Valid);
         end if;
         if Is_Direct then
            Take_Direct;
         elsif Two_Way then
            Take_Two_Way;
         else
            case Choice.Motion is
               when One =>
                  Take (0, False, Choice.Coded, All_Four);
               when Two_Fields =>
                  Take (0, False, Which (0), Upper);
                  Take (2, False, Which (1), Lower);
               when others =>
                  for B in Quarter loop
                     Take (B, False, Which (B), [for K in Quarter => K = B]);
                  end loop;
            end case;
         end if;
         if not Valid then
            return;
         end if;
         if Used in Interpolated | Direct then
            declare
               Second : Prediction_Set := [others => [others => 0]];
            begin
               Predict (False, False, Result);
               Predict (True, True, Second);
               Join (Result, Second);
            end;
         else
            Predict (Used = Backward, (Used = Backward) xor Switched, Result);
         end if;
         Write (F.Pool, F.Into, Column, Row, Result);
         if (for some C of Coded => C) then
            Read_Quantizer (S, F, Column, Row, Valid);
            if Valid then
               Decode_Blocks (S, F, Column, Row, Coded, False, M.Interleaved, Valid);
            end if;
         end if;
      end if;
      if not Two_Way then
         F.Pool.Pool (F.Into.Target).Motions (Index) :=
           (Movement => M.Blocks (0).Movement,
            Lower    => M.Blocks (2).Movement,
            Opposite => False,
            Intra    => M.Blocks (0).Intra);
      end if;
   end Decode_Frame_Macroblock;

   ---------------------------------------------------------------------------------------------------------------
   --  Vectors of fields.

   type Four_Values is array (Natural range 0 .. 3) of Natural;

   --  How a vector that refers to one field is scaled to refer to the other (Tables 113 to 115), by the distance of
   --  the reference. Simple is for one direction; the others are for the other one: near zero, farther away, where
   --  that begins, and what is added there.
   type Scaling is record
      Simple, Near, Far, Zone_X, Zone_Y, Offset_X, Offset_Y : Four_Values;
   end record;

   First_Field : constant Scaling :=
     (Simple   => [128, 192, 213, 224],
      Near     => [512, 341, 307, 293],
      Far      => [219, 236, 242, 245],
      Zone_X   => [32, 48, 53, 56],
      Zone_Y   => [8, 12, 13, 14],
      Offset_X => [37, 20, 14, 11],
      Offset_Y => [10, 5, 4, 3]);
   Second_Field : constant Scaling :=
     (Simple   => [128, 64, 43, 32],
      Near     => [512, 1_024, 1_536, 2_048],
      Far      => [219, 204, 200, 198],
      Zone_X   => [32, 16, 11, 8],
      Zone_Y   => [8, 4, 3, 2],
      Offset_X => [37, 52, 56, 58],
      Offset_Y => [10, 13, 14, 15]);
   Backward_Field : constant Scaling :=
     (Simple   => [171, 205, 219, 228],
      Near     => [384, 320, 299, 288],
      Far      => [230, 239, 244, 246],
      Zone_X   => [43, 51, 55, 57],
      Zone_Y   => [11, 13, 14, 14],
      Offset_X => [26, 17, 12, 10],
      Offset_Y => [7, 4, 3, 3]);

   --  Value, which refers to the field of the same parity unless Opposite, as a vector to the other field.
   function Rescaled (F : Picture_State; Value : Vector; Opposite, Back : Boolean) return Vector is
      Backward_First : constant Boolean := Back and then not F.Second;
      Item           : constant Scaling :=
        (if Backward_First then Backward_Field elsif F.Second xor Back then Second_Field else First_Field);
      K              : constant Natural := (if Back then F.Behind else F.Ahead);
      Unit           : constant Natural := (if Half (F) then 1 else 0);

      function Zoned (V : Integer; Zone, Limit, Offset : Natural) return Integer is
        (if abs V > Limit then V
         elsif abs V < Zone then Down (V * Item.Near (K), 8)
         elsif V < 0 then Down (V * Item.Far (K), 8) - Offset
         else Down (V * Item.Far (K), 8) + Offset);

      function Clamped (V, Low, High : Integer) return Integer is (Integer'Max (Low, Integer'Min (High, V)));

      X      : constant Integer := Down (Value.X, Unit);
      Y      : constant Integer := Down (Value.Y, Unit);
      Wide   : constant Positive := Range_X (F.Coding.Vector_Range);
      High   : constant Positive := Range_Y (F.Coding.Vector_Range) / 2;
      Raised : constant Natural := (if not Opposite and then F.Into.Parity = 1 then 1 else 0);
   begin
      if Opposite = Backward_First then
         --  To the opposite field, or for the first field and backward to the same.
         return (Down (X * Item.Simple (K), 8) * 2 ** Unit, Down (Y * Item.Simple (K), 8) * 2 ** Unit);
      end if;
      return
        (Clamped (Zoned (X, Item.Zone_X (K), 255, Item.Offset_X (K)), -Wide, Wide - 1) * 2 ** Unit,
         Clamped (Zoned (Y, Item.Zone_Y (K), 63, Item.Offset_Y (K)), Raised - High, High - 1 + Raised) * 2 ** Unit);
   end Rescaled;

   type Field_Candidate is record
      There    : Boolean := False;
      Opposite : Boolean := False;
      Value    : Vector := Zero;
   end record;

   function Candidate_At (F : Picture_State; X, Y : Integer; Back : Boolean) return Field_Candidate is
      Index : Natural;
      B     : Quarter;
   begin
      if X < 0 or else X >= 2 * F.Pool.Columns or else Y < 2 * F.First_Row then
         return (others => <>);
      end if;
      Index := Index_Of (F, X / 2, Y / 2);
      B := 2 * (Y mod 2) + X mod 2;
      declare
         M : Macroblock_State renames F.Pool.States (Index);
      begin
         if M.Slice /= F.Slice or else M.Blocks (B).Intra then
            return (others => <>);
         end if;
         return (There    => True,
                 Opposite => (if Back then M.Back_Opposite (B) else M.Blocks (B).Opposite),
                 Value    => (if Back then M.Backward (B) else M.Blocks (B).Movement));
      end;
   end Candidate_At;

   --  Predict the vector of a block, or of the macroblock if Whole (10.3.5.4.3), add Difference and store it. Other
   --  chooses the less likely of two reference fields.
   procedure Store_In_Field
     (S : in out Bit_Source; F : in out Picture_State; Column, Row : Natural; Block : Quarter; Whole, Back : Boolean;
      Difference : Vector; Other : Boolean)
   is
      Two_Way  : constant Boolean := F.Coding.Kind = Bidirectional;
      Two      : constant Boolean := Two_Way or else F.Coding.Two_References;
      X        : constant Natural := 2 * Column + Block mod 2;
      Y        : constant Natural := 2 * Row + Block / 2;
      Last     : constant Boolean := Column = F.Pool.Columns - 1;
      M        : Macroblock_State renames F.Pool.States (Index_Of (F, Column, Row));
      type Field_List is array (1 .. 3) of Field_Candidate;
      C        : Field_List :=
        [Candidate_At (F, X, Y - 1, Back),
         Candidate_At
           (F,
            (if Whole then (if Last then X - (if F.Coding.Vectors = Mixed then 2 else 1) else X + 2)
             else (case Block is
                      when 0 => (if Column = 0 then X + 1 else X - 1),
                      when 1 => (if Last then X - 1 else X + 1),
                      when 2 => X + 1,
                      when 3 => X - 1)),
            Y - 1, Back),
         Candidate_At (F, X - 1, Y, Back)];
      Same_Count, Other_Count : Natural := 0;
      Opposite : Boolean;
      Expected : Vector := Zero;
      --  The range counts in the resolution of the picture's vectors.
      Unit     : constant Positive := (if Half (F) then 2 else 1);
      High     : Positive := Range_Y (F.Coding.Vector_Range) * Unit;
      Raised   : Natural;

      function Distance (Item : Field_Candidate) return Natural is
        (abs (Expected.X - Item.Value.X) + abs (Expected.Y - Item.Value.Y));
   begin
      for K of C loop
         if K.There and then K.Opposite then
            Other_Count := Other_Count + 1;
         elsif K.There then
            Same_Count := Same_Count + 1;
         end if;
      end loop;
      Opposite := (if not Two then not F.Coding.Second_Reference
                   elsif Same_Count <= Other_Count then not Other
                   else Other);
      for K of C loop
         if K.There and then K.Opposite /= Opposite then
            K.Value := Rescaled (F, K.Value, not Opposite, Back);
         end if;
      end loop;
      if Same_Count + Other_Count > 1 then
         Expected := (Median (C (1).Value.X, C (2).Value.X, C (3).Value.X),
                      Median (C (1).Value.Y, C (2).Value.Y, C (3).Value.Y));
      else
         for K of C loop
            if K.There then
               Expected := K.Value;
            end if;
         end loop;
      end if;
      if not Two_Way and then C (1).There and then C (3).There
        and then (Distance (C (1)) > 32 or else Distance (C (3)) > 32)
      then
         Expected := (if Flag (S) then C (1).Value else C (3).Value);
      end if;
      if Two then
         High := High / 2;
      end if;
      Raised := (if Opposite and then F.Into.Parity = 1 then 1 else 0);
      declare
         V : constant Vector :=
           (Wrapped (Expected.X + Difference.X, Range_X (F.Coding.Vector_Range) * Unit),
            Wrapped (Expected.Y + Difference.Y - Raised, High) + Raised);
      begin
         for B in Quarter loop
            if Whole or else B = Block then
               if Back then
                  M.Backward (B) := V;
                  M.Back_Opposite (B) := Opposite;
               else
                  M.Blocks (B).Movement := V;
                  M.Blocks (B).Opposite := Opposite;
               end if;
            end if;
         end loop;
      end;
   end Store_In_Field;

   ---------------------------------------------------------------------------------------------------------------
   --  Motion compensation in fields.

   function Field_Of (F : Picture_State; Opposite, Back : Boolean) return Reference is
     (Source => (if Back then F.After elsif Opposite and then F.Second then F.Into.Target else F.Before),
      Field  => True,
      Parity => (if Opposite then 1 - F.Into.Parity else F.Into.Parity));

   --  The lines of the other field lie half a line away.
   function Shifted (F : Picture_State; V : Vector; Opposite : Boolean) return Vector is
     (if not Opposite then V else (V.X, V.Y + (if F.Into.Parity = 1 then 2 else -2)));

   --  The vector that stands for those of the four blocks (Figures 122 and 123), and the field it refers to.
   procedure Choose_Common (V : Vector_List; Opposite : Quarter_Flags; Result : out Vector; Other : out Boolean) is
      Count : Natural := 0;
      Taken : Natural := 0;
      List  : Vector_List := [others => Zero];
   begin
      for O of Opposite loop
         Count := Count + (if O then 1 else 0);
      end loop;
      Other := Count > 2;
      for B in Quarter loop
         if Opposite (B) = Other then
            List (Taken) := V (B);
            Taken := Taken + 1;
         end if;
      end loop;
      Result :=
        (case Taken is
            when 4 =>
              (Median (List (0).X, List (1).X, List (2).X, List (3).X),
               Median (List (0).Y, List (1).Y, List (2).Y, List (3).Y)),
            when 3 =>
              (Median (List (0).X, List (1).X, List (2).X), Median (List (0).Y, List (1).Y, List (2).Y)),
            when others =>
              ((List (0).X + List (1).X) / 2, (List (0).Y + List (1).Y) / 2));
   end Choose_Common;

   procedure Predict_In_Field
     (F : in out Picture_State; Column, Row : Natural; Back : Boolean; Result : in out Prediction_Set)
   is
      M        : Macroblock_State renames F.Pool.States (Index_Of (F, Column, Row));
      V        : constant Vector_List :=
        (if Back then M.Backward else [for B in Quarter => M.Blocks (B).Movement]);
      Opposite : constant Quarter_Flags :=
        (if Back then M.Back_Opposite else [for B in Quarter => M.Blocks (B).Opposite]);
      Colour   : Vector;
      Other    : Boolean;
   begin
      if M.Whole then
         Predict_Luma (F.Pool, Field_Of (F, Opposite (0), Back), 16 * Column, 16 * Row, 16, 16,
                       Shifted (F, V (0), Opposite (0)), F.Style, Result);
         Colour := V (0);
         Other := Opposite (0);
      else
         for B in Quarter loop
            Predict_Luma (F.Pool, Field_Of (F, Opposite (B), Back), 16 * Column + 8 * (B mod 2),
                          16 * Row + 8 * (B / 2), 8, 8, Shifted (F, V (B), Opposite (B)), F.Style, Result,
                          8 * (B mod 2) + 8 * Stride * (B / 2));
         end loop;
         Choose_Common (V, Opposite, Colour, Other);
      end if;
      Colour := Chroma_Vector (Colour, F.Style.Fast_Chroma);
      Predict_Chroma (F.Pool, Field_Of (F, Other, Back), 8 * Column, 8 * Row, 8, 8, Shifted (F, Colour, Other),
                      F.Style, Result);
      for B in Block_Number range 4 .. 5 loop
         M.Blocks (B).Movement := Colour;
         M.Blocks (B).Opposite := Other;
      end loop;
   end Predict_In_Field;

   ---------------------------------------------------------------------------------------------------------------
   --  Macroblocks of fields.

   --  Where the motion of a macroblock of this field is kept.
   function Kept_Index (F : Picture_State; Index : Natural) return Natural is
     (Index + F.Into.Parity * F.Pool.Columns * F.Into.Rows);

   procedure Decode_Field_Macroblock
     (S : in out Bit_Source; F : in out Picture_State; Column, Row, Factor : Natural; Valid : in out Boolean)
   is
      Index    : constant Natural := Index_Of (F, Column, Row);
      M        : Macroblock_State renames F.Pool.States (Index);
      Two_Way  : constant Boolean := F.Coding.Kind = Bidirectional;
      Two      : constant Boolean := Two_Way or else F.Coding.Two_References;
      Choice   : Natural;
      Used     : Usage := Forward;
      Also     : Boolean := False;
      Coded    : Coded_Blocks := [others => False];
      Which    : Quarter_Flags := [others => False];
      Result   : Prediction_Set := [others => [others => 0]];

      procedure Take (Block : Quarter; Whole, Back, Present : Boolean) is
         Difference : Vector := Zero;
         Other      : Boolean := False;
      begin
         if Valid and then Present then
            Read_Difference (S, F, Two, Difference, Other, Valid);
         end if;
         if Valid then
            Store_In_Field (S, F, Column, Row, Block, Whole, Back, Difference, Other);
         end if;
      end Take;

      procedure Take_Direct is
         Kept   : Kept_Motion renames F.Pool.Pool (F.After).Motions (Kept_Index (F, Index));
         --  A picture that was not coded as two fields keeps no motion of fields.
         Usable : constant Boolean := not Kept.Intra and then F.Pool.Pool (F.After).Mode = Interlaced_Fields;
         From   : constant Vector := (if Usable then Kept.Movement else Zero);
         Other  : constant Boolean := Usable and then Kept.Opposite;
      begin
         for B in Quarter loop
            M.Blocks (B).Movement := Scaled (F, From, Factor);
            M.Blocks (B).Opposite := Other;
         end loop;
         M.Backward := [others => Scaled (F, From, Factor - 256)];
         M.Back_Opposite := [others => Other];
      end Take_Direct;

      --  Both vectors are read before either is predicted.
      procedure Take_Both is
         First, Second             : Vector := Zero;
         First_Other, Second_Other : Boolean := False;
      begin
         if Choice mod 2 = 1 then
            Read_Difference (S, F, True, First, First_Other, Valid);
         end if;
         if Valid and then Also then
            Read_Difference (S, F, True, Second, Second_Other, Valid);
         end if;
         if Valid then
            Store_In_Field (S, F, Column, Row, 0, True, False, First, First_Other);
            Store_In_Field (S, F, Column, Row, 0, True, True, Second, Second_Other);
         end if;
      end Take_Both;
   begin
      Start_Macroblock (F, Index);
      if F.Coding.Vectors = Mixed then
         MS_Tables.Read_Code (S, Mixed_Mode_Books (F.Coding.Mode_Table), Choice, Valid);
      else
         MS_Tables.Read_Code (S, Single_Mode_Books (F.Coding.Mode_Table), Choice, Valid);
      end if;
      if not Valid then
         return;
      end if;
      if Choice <= 1 then
         declare
            Predict : Boolean;
         begin
            Read_Quantizer (S, F, Column, Row, Valid);
            Predict := Flag (S);
            if Valid and then Choice = 1 then
               Read_Pattern (S, F, Coded, Valid);
            end if;
            Decode_Intra_Blocks (S, F, Column, Row, Coded, Predict, Valid);
         end;
      else
         M.Whole := Choice <= 5;
         if Two_Way then
            declare
               Is_Forward : Boolean;
            begin
               Read_Plane_Flag (S, F, Forward_Flags, Index, Is_Forward);
               if Is_Forward then
                  Used := Forward;
               elsif not M.Whole or else not Flag (S) then
                  Used := Backward;
               elsif not Flag (S) then
                  Used := Direct;
               else
                  Used := Interpolated;
                  Also := Flag (S);
               end if;
            end;
         end if;
         if not M.Whole then
            Read_Quarters (S, F, True, Which, Valid);
            for B in Quarter loop
               Take (B, False, Used = Backward, Which (B));
            end loop;
         elsif Used = Direct then
            Take_Direct;
         elsif Used = Interpolated then
            Take_Both;
         else
            Take (0, True, Used = Backward, Choice mod 2 = 1);
         end if;
         if Two_Way and then Used in Forward | Backward then
            --  What following macroblocks see in the other direction.
            Take (0, True, Used = Forward, False);
         end if;
         if Valid and then (if M.Whole then Choice in 4 .. 5 else Choice = 7) then
            Read_Pattern (S, F, Coded, Valid);
         end if;
         if not Valid then
            return;
         end if;
         Predict_In_Field (F, Column, Row, Used = Backward, Result);
         if Used in Interpolated | Direct then
            declare
               Second : Prediction_Set := [others => [others => 0]];
            begin
               Predict_In_Field (F, Column, Row, True, Second);
               Join (Result, Second);
            end;
         end if;
         Write (F.Pool, F.Into, Column, Row, Result);
         if (for some C of Coded => C) then
            Read_Quantizer (S, F, Column, Row, Valid);
            if Valid then
               Decode_Blocks (S, F, Column, Row, Coded, False, False, Valid);
            end if;
         end if;
      end if;
      if not Two_Way then
         declare
            Kept : Kept_Motion renames F.Pool.Pool (F.Into.Target).Motions (Kept_Index (F, Index));
         begin
            Kept := (Intra => M.Blocks (0).Intra, others => <>);
            if not Kept.Intra then
               Choose_Common
                 ([for B in Quarter => M.Blocks (B).Movement], [for B in Quarter => M.Blocks (B).Opposite],
                  Kept.Movement, Kept.Opposite);
               Kept.Lower := Kept.Movement;
            end if;
         end;
      end if;
   end Decode_Field_Macroblock;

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
            if F.Frame.Mode = Interlaced_Frame then
               Decode_Frame_Macroblock (S, F, Column, Row, Factor, Valid);
            else
               Decode_Field_Macroblock (S, F, Column, Row, Factor, Valid);
            end if;
            if not Valid then
               return;
            end if;
         end loop;
      end loop;
   end Decode_Rows;

end Videolib.Internal.Codecs.VC1_Interlaced;
