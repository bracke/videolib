with Videolib.Internal.Codecs.MPEG4_Tables;

package body Videolib.Internal.Codecs.MPEG4_Frames is

   use MPEG4_Bits;

   procedure Start_Picture (F : in out Frame_State) is
   begin
      for State of F.Pool.Pool (F.Target).States.all loop
         State.Segment := 0;
      end loop;
      F.Segment := 1;
   end Start_Picture;

   procedure Change_Quantizer (F : in out Frame_State; By : Integer) is
   begin
      F.Quantizer := Integer'Max (1, Integer'Min (31, F.Quantizer + By));
   end Change_Quantizer;

   function Near (F : Frame_State; Index : Natural; Right, Down : Integer) return Boolean is
      Column : constant Integer := Index mod F.Pool.Columns + Right;
      Row    : constant Integer := Index / F.Pool.Columns + Down;
   begin
      return Column in 0 .. F.Pool.Columns - 1 and then Row >= 0
        and then F.Pool.Pool (F.Target).States (Row * F.Pool.Columns + Column).Segment = F.Segment;
   end Near;

   function Median (A, B, C : Integer) return Integer is
     (Integer'Max (Integer'Min (A, B), Integer'Min (Integer'Max (A, B), C)));

   function Median (A, B, C : Vector) return Vector is
     ((X => Median (A.X, B.X, C.X), Y => Median (A.Y, B.Y, C.Y)));

   function Predicted_Vector
     (F : Frame_State; Index : Natural; Block : Quarter; Own : Vector_List; Rules : Prediction_Rules) return Vector
   is
      States : State_Grid renames F.Pool.Pool (F.Target).States.all;
      Left   : Boolean := True;
      A      : Vector := Zero;
   begin
      if Block = 3 then
         return Median (Own (0), Own (1), Own (2));
      elsif Block mod 2 = 1 then
         A := Own (0);
      else
         Left := Near (F, Index, -1, 0);
         if Left then
            A := States (Index - 1).Vectors (Block + 1);
         end if;
      end if;
      if Block = 2 then
         return Median (A, Own (0), Own (1));
      end if;
      declare
         Above : constant Boolean := Near (F, Index, 0, -1);
         Right : constant Boolean := Near (F, Index, 1, -1);
         B     : constant Vector :=
           (if Above then States (Index - F.Pool.Columns).Vectors (Block + 2) else Zero);
         C     : constant Vector :=
           (if Right then States (Index - F.Pool.Columns + 1).Vectors (2) else Zero);
         Count : constant Natural := Boolean'Pos (Left) + Boolean'Pos (Above) + Boolean'Pos (Right);
      begin
         if Rules = Rules_H263 then
            return (if Above then Median (A, B, C) else A);
         elsif Count = 1 then
            return (if Left then A elsif Above then B else C);
         else
            return Median (A, B, C);
         end if;
      end;
   end Predicted_Vector;

   procedure Note_Motion (F : in out Frame_State; Index : Natural; Movement : Motion; Skipped : Boolean := False) is
   begin
      F.Pool.Pool (F.Target).States (Index) :=
        (Segment => F.Segment, Intra => False, Skipped => Skipped, Quantizer => F.Quantizer, Movement => Movement,
         Vectors => Representative (Movement), others => <>);
      F.Pool.Edges (Index) := [others => <>];
   end Note_Motion;

   procedure Note_Intra (F : in out Frame_State; Index : Natural) is
   begin
      F.Pool.Pool (F.Target).States (Index) :=
        (Segment => F.Segment, Intra => True, Quantizer => F.Quantizer, others => <>);
   end Note_Intra;

   procedure Predict_DC
     (F : Frame_State; Index : Natural; Block : Block_Number; Value : out Natural; Above : out Boolean)
   is
      Columns : constant Positive := F.Pool.Columns;

      --  The DC value of block B of the macroblock at an offset.
      function DC (Right, Down : Integer; B : Block_Number) return Natural is
        (if (Right = 0 and then Down = 0) or else Near (F, Index, Right, Down)
         then F.Pool.Edges (Index + Right + Down * Columns) (B).DC else 1_024);

      A, B, C : Natural;
   begin
      case Block is
         when 0 => A := DC (-1, 0, 1); B := DC (-1, -1, 3); C := DC (0, -1, 2);
         when 1 => A := DC (0, 0, 0); B := DC (0, -1, 2); C := DC (0, -1, 3);
         when 2 => A := DC (-1, 0, 3); B := DC (-1, 0, 1); C := DC (0, 0, 0);
         when 3 => A := DC (0, 0, 2); B := DC (0, 0, 0); C := DC (0, 0, 1);
         when others => A := DC (-1, 0, Block); B := DC (-1, -1, Block); C := DC (0, -1, Block);
      end case;
      Above := abs (A - B) < abs (B - C);
      Value := (if Above then C else A);
   end Predict_DC;

   procedure Predict_AC
     (F      : in out Frame_State;
      Index  : Natural;
      Block  : Block_Number;
      Active : Boolean;
      Above  : Boolean;
      Levels : in out Level_Block;
      Everywhere : Boolean := False)
   is
      Edges : Edge_Grid renames F.Pool.Edges.all;
      Own   : constant Boolean := (if Above then Block in 2 | 3 else Block in 1 | 3);
      Other : constant Integer := (if Own then Index elsif Above then Index - F.Pool.Columns else Index - 1);
      From  : constant Block_Number :=
        (if Block > 3 then Block elsif Above then (Block + 2) mod 4 else (if Block mod 2 = 0 then Block + 1
                                                                          else Block - 1));
   begin
      if Active and then (Own or else (if Above then Near (F, Index, 0, -1) else Near (F, Index, -1, 0))
                                or else (Everywhere and then (if Above then Index >= F.Pool.Columns
                                                              else Index mod F.Pool.Columns > 0)))
      then
         declare
            Q     : constant Positive := F.Quantizer;
            Their : constant Natural := (if Own then Q else F.Pool.Pool (F.Target).States (Other).Quantizer);

            --  Rounded to the nearest, halves away from zero.
            function Rescaled (Value : Integer) return Integer is
              (if Their = Q then Value
               elsif Value >= 0 then (Value * Their + Q / 2) / Q
               else (Value * Their - Q / 2) / Q);
         begin
            for K in Edge_Place loop
               if Above then
                  Levels (K) := Confined (Levels (K) + Rescaled (Edges (Other) (From).Top (K)));
               else
                  Levels (8 * K) := Confined (Levels (8 * K) + Rescaled (Edges (Other) (From).Left (K)));
               end if;
            end loop;
         end;
      end if;
      for K in Edge_Place loop
         Edges (Index) (Block).Top (K) := Levels (K);
         Edges (Index) (Block).Left (K) := Levels (8 * K);
      end loop;
   end Predict_AC;

   procedure Finish_Macroblock (F : in out Frame_State; Index : Natural) is
   begin
      Reconstruct
        (F.Pool, F.Target, F.References, Index mod F.Pool.Columns, Index / F.Pool.Columns, F.MB, F.Style);
   end Finish_Macroblock;

   procedure Read_Component
     (S : in out MPEG4_Bits.Bit_Source; Prediction : Integer; Code : Positive; Value : out Component;
      Valid : in out Boolean)
   is
      Size  : Natural;
      Total : Integer;
      Span  : constant Positive := 2 ** (Code + 5);
   begin
      Read_Symbol (S, MPEG4_Tables.Vector_Lookup, 12, Size, Valid);
      if Size > 0 then
         declare
            Minus : constant Boolean := Flag (S);
         begin
            Size := (Size - 1) * 2 ** (Code - 1) + Read (S, Code - 1) + 1;
            Total := Prediction + (if Minus then -Size else Size);
         end;
      else
         Total := Prediction;
      end if;
      Value := (Total + Span / 2) mod Span - Span / 2;
   end Read_Component;

   procedure Read_Vector
     (S : in out MPEG4_Bits.Bit_Source; Prediction : Vector; Code : Positive; Value : out Vector;
      Valid : in out Boolean) is
   begin
      Read_Component (S, Prediction.X, Code, Value.X, Valid);
      Read_Component (S, Prediction.Y, Code, Value.Y, Valid);
   end Read_Vector;

end Videolib.Internal.Codecs.MPEG4_Frames;
