with Ada.Numerics.Elementary_Functions;
with Interfaces;
with Videolib.Internal.Codecs.AVC_Entropy;
with Videolib.Internal.Codecs.AVC_Planes;
with Videolib.Internal.Encoders.AVC_Transforms;
with Videolib.Internal.Encoders.Measures;
with Videolib.Internal.Sample_Filters;

package body Videolib.Internal.Encoders.AVC_Search is

   use Interfaces;
   use Videolib.Internal.Codecs;
   use Videolib.Internal.Encoders.AVC_Pictures;
   use Videolib.Internal.Encoders.AVC_Slices;
   use Videolib.Internal.Encoders.AVC_Transforms;
   use type Worker_Pools.Pool_Access;

   package Pixels renames AVC_Planes.Pixel_Samples;

   subtype Pixel_Array is AVC_Pictures.Pixel_Array;
   subtype QP_Range is AVC_Pictures.QP_Range;
   subtype Level_Array is AVC_Writing.Level_Array;
   subtype Luma_Block is Pixel_Array (0 .. 255);     --  16 rows of 16
   subtype Chroma_Block is Pixel_Array (0 .. 63);    --  8 rows of 8
   type Chroma_Pair is array (1 .. 2) of Chroma_Block;

   --  A macroblock coded in one way: what it needs in the stream, what a decoder will show and what both cost.
   type Candidate is record
      M      : Macroblock;
      Levels : Macroblock_Levels;
      Luma   : Luma_Block;
      Chroma : Chroma_Pair;
      J      : Integer_64 := Integer_64'Last;
   end record;

   --  A vector and what it costs: 16 times the transformed difference and the bits.
   type Found is record
      Reference : Integer := No_Reference;
      V         : Vector;
      Cost      : Natural := Natural'Last;
   end record;
   type Found_Pair is array (List_Id) of Found;

   --  Neighbours of a macroblock and room to work: rows of 32 samples, the block from Inner on.
   Work_Stride : constant := 32;
   Inner       : constant := Work_Stride + 8;
   subtype Work_Area is Pixel_Array (0 .. 17 * Work_Stride - 1);

   ---------------------------------------------------------------------------------------------------------------
   --  What a difference to the predicted vector costs, in bits.

   type Vector_Bits is array (Natural range 0 .. 2_047) of Natural range 0 .. 63;
   function Build_Bits return Vector_Bits is
     ([for D in Vector_Bits'Range => (if D = 0 then 1 else AVC_Writing.SE_Bits (D))]);
   Bits_Of : constant Vector_Bits := Build_Bits;

   type Size_List is array (Positive range <>) of Positive;

   type Step is record
      X, Y : Integer;
   end record;
   type Step_List is array (Positive range <>) of Step;
   Hexagon : constant Step_List := [(-2, 0), (-1, -2), (1, -2), (2, 0), (1, 2), (-1, 2)];
   Around  : constant Step_List := [(0, -1), (-1, 0), (1, 0), (0, 1), (-1, -1), (1, -1), (-1, 1), (1, 1)];

   type Row_Job
     (S : not null access constant Slice; From : not null access constant Stills.Still;
      Costs : not null access constant AVC_Writing.Bin_Costs; Levels : not null access Level_Store;
      Last_Row : Natural) is limited new Worker_Pools.Job with
   record
      How          : Effort := Normal;
      Lambda       : Natural := 1;          --  16 times what a bit is worth in transformed differences
      Square       : Integer_64 := 1;       --  16 times what it is worth in squared differences
      Highest      : Natural := 512;        --  a vector's vertical part, in whole samples
      Position     : Worker_Pools.Progress (Last_Row);
   end record;

   overriding procedure Run (Item : in out Row_Job; Part : Natural);

   overriding procedure Run (Item : in out Row_Job; Part : Natural) is
      S     : Slice renames Item.S.all;
      P     : Picture renames S.Current.all;
      From  : Stills.Still renames Item.From.all;
      Costs : AVC_Writing.Bin_Costs renames Item.Costs.all;
      Wide  : constant Positive := From.Wide;
      C_Wide : constant Positive := Wide / 2;
      Y_0   : constant Natural := 16 * Part;

      X_0     : Natural := 0;        --  of the macroblock
      Address : Natural := 0;
      At_Luma, At_Chroma : Natural := 0;     --  its first samples in the source
      Has_A, Has_B, Has_C, Has_D : Boolean := False;
      Near    : Neighbourhood;
      Work    : Work_Area := [others => 128];
      Work_C  : array (1 .. 2) of Work_Area := [others => [others => 128]];
      C_QP    : constant QP_Range := Chroma_QP (S.QP);
      Best    : Candidate;
      Trial   : Candidate;

      Inter_Choice : constant Choice := (Item.How /= Fast, False, Item.Square);
      Intra_Choice : constant Choice := (Item.How /= Fast, True, Item.Square);

      function Src return Stills.Pixel_Access is (From.Planes (0))
        with Inline;

      ------------------------------------------------------------------------------------------------------------
      --  Residuals

      procedure Clear (C : in out Candidate) is
      begin
         C.M := (others => <>);
         C.Levels := [others => 0];
         C.J := Integer_64'Last;
      end Clear;

      --  Cost of squared error and of 256ths of bits.
      function Joint (Error : Natural; Bits : Natural) return Integer_64 is
        (16 * Integer_64 (Error) + Item.Square * Integer_64 (Bits) / 256)
        with Inline;

      --  Code the chroma of the macroblock from the prediction in C.Chroma; Error is what is left.
      procedure Code_Chroma (C : in out Candidate; Error : out Natural) is
         Intra : constant Boolean := C.M.Kind /= Inter;
         How   : constant Choice := (if Intra then Intra_Choice else Inter_Choice);
      begin
         Error := 0;
         for K in 1 .. 2 loop
            declare
               Data   : Pixel_Array renames From.Planes (K).all;
               Pred   : Chroma_Block renames C.Chroma (K);
               DC     : Quad;
               DC_Levels : Level_Array renames
                 C.Levels (Chroma_DC_Levels + 4 * (K - 1) .. Chroma_DC_Levels + 4 * (K - 1) + 3);
               Blocks : array (Quarter_Index) of Small_Block;
               Any    : array (Quarter_Index) of Boolean := [others => False];
               Any_DC : Boolean;
               First  : constant Natural := Chroma_Levels + 64 * (K - 1);
               R      : Residual (0 .. 15);
               Plain  : Natural;
               Kept   : Chroma_Block;
               Bits   : Natural := 0;
               After  : Natural;
            begin
               Plain := Measures.Squares (Data, At_Chroma, C_Wide, Pred, 0, 8, 8, 8);
               for Q in Quarter_Index loop
                  Forward_4x4 (Data, At_Chroma + (Q / 2) * 4 * C_Wide + 4 * (Q mod 2), C_Wide,
                               Pred, (Q / 2) * 32 + 4 * (Q mod 2), 8, Blocks (Q));
                  DC (Q) := Blocks (Q) (0);
               end loop;
               Quantise_Chroma_DC (DC, C_QP, Intra, DC_Levels, Any_DC);
               for Q in Quarter_Index loop
                  Quantise_4x4 (Blocks (Q), C_QP, 1, AVC_Entropy.Chroma_AC, How, Costs,
                                C.Levels (First + 16 * Q .. First + 16 * Q + 15), Any (Q));
                  if Any (Q) then
                     Bits := Bits + AVC_Writing.Level_Costs
                       (Costs, AVC_Entropy.Chroma_AC, C.Levels (First + 16 * Q + 1 .. First + 16 * Q + 15));
                  end if;
               end loop;
               if Any_DC or else (for some A of Any => A) then
                  Bits := Bits + AVC_Writing.Level_Costs (Costs, AVC_Entropy.Chroma_DC, DC_Levels) + 512;
                  Scale_Chroma_DC (DC_Levels, C_QP, DC);
                  Kept := Pred;
                  for Q in Quarter_Index loop
                     if Any (Q) or else DC (Q) /= 0 then
                        R := [others => 0];
                        Scale_4x4 (C.Levels (First + 16 * Q .. First + 16 * Q + 15), C_QP, 1, R, 0);
                        R (0) := Pixels.Coefficient (DC (Q));
                        Pixels.Add_4x4 (R, 0, Pred, (Q / 2) * 32 + 4 * (Q mod 2), 8, 8);
                     end if;
                  end loop;
                  After := Measures.Squares (Data, At_Chroma, C_Wide, Pred, 0, 8, 8, 8);
                  if Joint (After, Bits) >= Joint (Plain, 0) then
                     Pred := Kept;
                     DC_Levels := [others => 0];
                     C.Levels (First .. First + 63) := [others => 0];
                     After := Plain;
                  end if;
                  Error := Error + After;
               else
                  Error := Error + Plain;
               end if;
            end;
         end loop;
      end Code_Chroma;

      --  Code luma from the prediction in C.Luma for a macroblock that is not Intra_4x4 or Intra_8x8.
      procedure Code_Inter_Luma (C : in out Candidate; Error : out Natural) is
         Pred  : Luma_Block renames C.Luma;
      begin
         Error := 0;
         for Q in Quarter_Index loop
            declare
               Corner : constant Natural := (Q / 2) * 128 + 8 * (Q mod 2);
               Place  : constant Natural := At_Luma + (Q / 2) * 8 * Wide + 8 * (Q mod 2);
               Plain  : constant Natural := Measures.Squares (Src.all, Place, Wide, Pred, Corner, 16, 8, 8);
               First  : constant Natural := Luma_Levels + 64 * Q;
               Kept   : Pixel_Array (0 .. 63);
               Any    : Boolean := False;
               Bits   : Natural := 0;
               After  : Natural;
            begin
               if C.M.Transform_8x8 then
                  declare
                     Block : Large_Block;
                     R     : Residual (0 .. 63) := [others => 0];
                  begin
                     Forward_8x8 (Src.all, Place, Wide, Pred, Corner, 16, Block);
                     Quantise_8x8 (Block, S.QP, Inter_Choice, Costs, C.Levels (First .. First + 63), Any);
                     if Any then
                        Bits := AVC_Writing.Level_Costs
                          (Costs, AVC_Entropy.Luma_8x8, C.Levels (First .. First + 63));
                        Scale_8x8 (C.Levels (First .. First + 63), S.QP, R, 0);
                        Measures.Copy (Pred, Corner, 16, 8, 8, Kept, 0, 8);
                        Pixels.Add_8x8 (R, 0, Pred, Corner, 16, 8);
                     end if;
                  end;
               else
                  Measures.Copy (Pred, Corner, 16, 8, 8, Kept, 0, 8);
                  for I in Quarter_Index loop
                     declare
                        Block  : Small_Block;
                        R      : Residual (0 .. 15) := [others => 0];
                        Offset : constant Natural := (I / 2) * 4 * Wide + 4 * (I mod 2);
                        Inside : constant Natural := Corner + (I / 2) * 64 + 4 * (I mod 2);
                        F      : constant Natural := First + 16 * I;
                        This   : Boolean;
                     begin
                        Forward_4x4 (Src.all, Place + Offset, Wide, Pred, Inside, 16, Block);
                        Quantise_4x4 (Block, S.QP, 0, AVC_Entropy.Luma_4x4, Inter_Choice, Costs,
                                      C.Levels (F .. F + 15), This);
                        if This then
                           Any := True;
                           Bits := Bits + AVC_Writing.Level_Costs
                             (Costs, AVC_Entropy.Luma_4x4, C.Levels (F .. F + 15));
                           Scale_4x4 (C.Levels (F .. F + 15), S.QP, 0, R, 0);
                           Pixels.Add_4x4 (R, 0, Pred, Inside, 16, 8);
                        end if;
                     end;
                  end loop;
                  Bits := Bits + 4 * AVC_Writing.One_Bit / 2;
               end if;
               if Any then
                  After := Measures.Squares (Src.all, Place, Wide, Pred, Corner, 16, 8, 8);
                  if Joint (After, Bits) >= Joint (Plain, 0) then
                     Measures.Copy (Kept, 0, 8, 8, 8, Pred, Corner, 16);
                     C.Levels (First .. First + 63) := [others => 0];
                     After := Plain;
                  end if;
                  Error := Error + After;
               else
                  Error := Error + Plain;
               end if;
            end;
         end loop;
      end Code_Inter_Luma;

      --  Take the pattern from the levels, and the cost of everything.
      procedure Finish (C : in out Candidate; Error : Natural) is
      begin
         Note_Levels (C.M, C.Levels);
         if C.M.Pattern mod 16 = 0 and then C.M.Kind = Inter then
            C.M.Transform_8x8 := False;
         end if;
         if C.M.Pattern = 0 and then C.M.Kind = Inter
           and then (C.M.Direct
                     or else (S.Kind = P_Slice and then C.M.Shape = Whole and then C.M.References (0) (0) = 0
                              and then C.M.Vectors (0) (0) = Skip_Vector (Near)))
         then
            C.M.Skipped := True;
            C.M.Differences := [others => [others => (0, 0)]];
         end if;
         C.J := Joint (Error, Cost_Of (S, Address, C.M, C.Levels, Costs));
      end Finish;

      procedure Keep_Better is
      begin
         if Trial.J < Best.J then
            Best := Trial;
         end if;
      end Keep_Better;

      ------------------------------------------------------------------------------------------------------------
      --  Intra prediction

      procedure Load_Work is
         F      : constant Natural := P.Origin + Y_0 * P.Stride + X_0;
         C_Step : constant Positive := 8 * P.Width_MBs;
         G      : constant Natural := (Y_0 / 2) * C_Step + X_0 / 2;
      begin
         if Has_B then
            Work (Inner - 33 .. Inner - 33 + 24) := P.Luma (0) (F - P.Stride - 1 .. F - P.Stride + 23);
            for K in Work_C'Range loop
               Work_C (K) (Inner - 32 .. Inner - 25) := P.Chroma (K) (G - C_Step .. G - C_Step + 7);
            end loop;
         end if;
         if Has_A then
            for Row in 0 .. 15 loop
               Work (Inner + Row * Work_Stride - 1) := P.Luma (0) (F + Row * P.Stride - 1);
            end loop;
            for K in Work_C'Range loop
               for Row in 0 .. 7 loop
                  Work_C (K) (Inner + Row * Work_Stride - 1) := P.Chroma (K) (G + Row * C_Step - 1);
               end loop;
               if Has_D then
                  Work_C (K) (Inner - 33) := P.Chroma (K) (G - C_Step - 1);
               end if;
            end loop;
         end if;
      end Load_Work;

      function Allowed (Mode : Pixels.Block_Mode) return Boolean is
        (case Mode is
            when Pixels.Vertical   => Has_B,
            when Pixels.Horizontal => Has_A,
            when Pixels.DC         => True,
            when Pixels.Planar     => Has_A and then Has_B);

      --  The chroma part of an intra macroblock, found once for all its kinds.
      Chroma_Ready : Boolean := False;
      Chroma_Part  : Candidate;
      Chroma_Error : Natural := 0;

      procedure Choose_Chroma is
         --  In the order of intra_chroma_pred_mode.
         Modes : constant array (0 .. 3) of Pixels.Block_Mode :=
           [Pixels.DC, Pixels.Horizontal, Pixels.Vertical, Pixels.Planar];
         Least : Natural := Natural'Last;
         This  : Natural;
      begin
         if Chroma_Ready then
            return;
         end if;
         Clear (Chroma_Part);
         Chroma_Part.M.Kind := Intra_16x16;
         for K in Modes'Range loop
            if Allowed (Modes (K)) then
               This := Item.Lambda * (case K is when 0 => 1, when 1 => 2, when others => 3);
               for C in Work_C'Range loop
                  Pixels.Predict_Block (Modes (K), 8, 8, Has_A, Has_B, Work_C (C), Inner, Work_Stride, Has_A, 8);
                  This := This + 16 * Measures.Transformed
                    (From.Planes (C).all, At_Chroma, C_Wide, Work_C (C), Inner, Work_Stride, 8, 8);
               end loop;
               if This < Least then
                  Least := This;
                  Chroma_Part.M.Chroma_Mode := K;
                  for C in Work_C'Range loop
                     Measures.Copy (Work_C (C), Inner, Work_Stride, 8, 8, Chroma_Part.Chroma (C), 0, 8);
                  end loop;
               end if;
            end if;
         end loop;
         Code_Chroma (Chroma_Part, Chroma_Error);
         Chroma_Ready := True;
      end Choose_Chroma;

      procedure Take_Chroma (C : in out Candidate) is
      begin
         Choose_Chroma;
         C.M.Chroma_Mode := Chroma_Part.M.Chroma_Mode;
         C.Chroma := Chroma_Part.Chroma;
         C.Levels (Chroma_DC_Levels .. 407) := Chroma_Part.Levels (Chroma_DC_Levels .. 407);
      end Take_Chroma;

      --  The best mode of Intra_16x16, its prediction in Into and its cost.
      procedure Choose_16x16 (Into : out Luma_Block; Mode : out Natural; Cost : out Natural) is
         Modes : constant array (0 .. 3) of Pixels.Block_Mode :=
           [Pixels.Vertical, Pixels.Horizontal, Pixels.DC, Pixels.Planar];
         This  : Natural;
      begin
         Cost := Natural'Last;
         Mode := 2;
         Into := [others => 128];
         for K in Modes'Range loop
            if Allowed (Modes (K)) then
               Pixels.Predict_Block (Modes (K), 16, 16, Has_A, Has_B, Work, Inner, Work_Stride, Has_A, 8);
               This := 16 * Measures.Transformed (Src.all, At_Luma, Wide, Work, Inner, Work_Stride, 16, 16)
                 + 5 * Item.Lambda;
               if This < Cost then
                  Cost := This;
                  Mode := K;
                  Measures.Copy (Work, Inner, Work_Stride, 16, 16, Into, 0, 16);
               end if;
            end if;
         end loop;
      end Choose_16x16;

      procedure Code_16x16 (C : in out Candidate; Error : out Natural) is
         Blocks : array (Block_Index) of Small_Block;
         DC     : Small_Block;
         Any    : array (Block_Index) of Boolean;
         Any_DC : Boolean;
         R      : Residual (0 .. 15);
         B      : Block_Index;
      begin
         for I in Block_Index loop
            B := Raster (I);
            Forward_4x4 (Src.all, At_Luma + (B / 4) * 4 * Wide + 4 * (B mod 4), Wide,
                         C.Luma, (B / 4) * 64 + 4 * (B mod 4), 16, Blocks (I));
            DC (B) := Blocks (I) (0);
            Quantise_4x4 (Blocks (I), S.QP, 1, AVC_Entropy.Luma_AC, Intra_Choice, Costs,
                          C.Levels (Luma_Levels + 16 * I .. Luma_Levels + 16 * I + 15), Any (I));
         end loop;
         Quantise_Luma_DC (DC, S.QP, C.Levels (Luma_DC_Levels .. Luma_DC_Levels + 15), Any_DC);
         if Any_DC then
            Scale_Luma_DC (C.Levels (Luma_DC_Levels .. Luma_DC_Levels + 15), S.QP, DC);
         else
            DC := [others => 0];
         end if;
         for I in Block_Index loop
            B := Raster (I);
            if Any (I) or else DC (B) /= 0 then
               R := [others => 0];
               Scale_4x4 (C.Levels (Luma_Levels + 16 * I .. Luma_Levels + 16 * I + 15), S.QP, 1, R, 0);
               R (0) := Pixels.Coefficient (DC (B));
               Pixels.Add_4x4 (R, 0, C.Luma, (B / 4) * 64 + 4 * (B mod 4), 16, 8);
            end if;
         end loop;
         Error := Measures.Squares (Src.all, At_Luma, Wide, C.Luma, 0, 16, 16, 16);
      end Code_16x16;

      --  Code luma as 4x4 or 8x8 blocks, each predicted from those before it, choosing their modes. Gives up when
      --  the transformed differences exceed Limit.
      procedure Code_Blocks (C : in out Candidate; Size : Positive; Limit : Natural; Error : out Natural;
                             Given_Up : out Boolean)
      is
         Large : constant Boolean := Size = 8;
         Sum   : Natural := 0;
         Edge  : Pixels.Edge_Samples := [others => 128];
         Count : constant Positive := (if Large then 4 else 16);
      begin
         Error := 0;
         Given_Up := False;
         for I in 0 .. Count - 1 loop
            declare
               B : constant Block_Index := (if Large then (I / 2) * 8 + 2 * (I mod 2) else Raster (I));
               X : constant Natural := 4 * (B mod 4);
               Y : constant Natural := (B / 4) * 4;
               W : constant Natural := Inner + Y * Work_Stride + X;
               Place  : constant Natural := At_Luma + Y * Wide + X;
               Left   : constant Boolean := X > 0 or else Has_A;
               Above  : constant Boolean := Y > 0 or else Has_B;
               Corner : constant Boolean :=
                 (if X > 0 and then Y > 0 then True elsif X > 0 then Has_B elsif Y > 0 then Has_A else Has_D);
               Right  : constant Boolean :=
                 (if Y = 0 then (if X + Size < 16 then Has_B else Has_C)
                  elsif X + Size >= 16 then False
                  elsif Large then True
                  else Raster (B - 3) < I);
               Guess  : constant Natural := Predicted_Mode (S, Address, C.M, B);
               First  : constant Natural := Luma_Levels + Size * Size * I;
               Pred   : Pixel_Array (0 .. 63);
               type Mode_Costs is array (Pixels.Directional_Mode) of Natural;
               Cost_Of_Mode : Mode_Costs := [others => Natural'Last];
               Chosen : Pixels.Directional_Mode := 2;

               function May (Mode : Pixels.Directional_Mode) return Boolean is
                 (not ((Mode in 0 | 3 .. 7 and then not Above) or else (Mode in 1 | 4 .. 6 | 8 and then not Left)
                       or else (Mode in 4 .. 6 and then not Corner)));

               procedure Try (Mode : Pixels.Directional_Mode) is
               begin
                  if May (Mode) and then Cost_Of_Mode (Mode) = Natural'Last then
                     Pixels.Predict_Directional (Mode, Size, Edge, Left, Above, Pred, 0, 8, 8);
                     Cost_Of_Mode (Mode) :=
                       16 * Measures.Transformed (Src.all, Place, Wide, Pred, 0, 8, Size, Size)
                       + Item.Lambda * (if Mode = Guess then 1 else 4);
                     if Cost_Of_Mode (Mode) < Cost_Of_Mode (Chosen) then
                        Chosen := Mode;
                     end if;
                  end if;
               end Try;

               --  Code the block with a mode into Levels and, over its prediction, into Pred.
               procedure Code
                 (Mode : Pixels.Directional_Mode; Levels : out Level_Array; Squared : out Natural;
                  Bits : out Natural)
               is
                  Any : Boolean;
               begin
                  Pixels.Predict_Directional (Mode, Size, Edge, Left, Above, Pred, 0, 8, 8);
                  if Large then
                     declare
                        Block : Large_Block;
                        R     : Residual (0 .. 63) := [others => 0];
                     begin
                        Forward_8x8 (Src.all, Place, Wide, Pred, 0, 8, Block);
                        Quantise_8x8 (Block, S.QP, Intra_Choice, Costs, Levels, Any);
                        if Any then
                           Scale_8x8 (Levels, S.QP, R, 0);
                           Pixels.Add_8x8 (R, 0, Pred, 0, 8, 8);
                        end if;
                     end;
                  else
                     declare
                        Block : Small_Block;
                        R     : Residual (0 .. 15) := [others => 0];
                     begin
                        Forward_4x4 (Src.all, Place, Wide, Pred, 0, 8, Block);
                        Quantise_4x4 (Block, S.QP, 0, AVC_Entropy.Luma_4x4, Intra_Choice, Costs, Levels, Any);
                        if Any then
                           Scale_4x4 (Levels, S.QP, 0, R, 0);
                           Pixels.Add_4x4 (R, 0, Pred, 0, 8, 8);
                        end if;
                     end;
                  end if;
                  Squared := Measures.Squares (Src.all, Place, Wide, Pred, 0, 8, Size, Size);
                  Bits := (if Mode = Guess then 1 else 4) * AVC_Writing.One_Bit
                    + AVC_Writing.Level_Costs
                        (Costs, (if Large then AVC_Entropy.Luma_8x8 else AVC_Entropy.Luma_4x4), Levels);
               end Code;

               Squared, Bits : Natural;
            begin
               if Left then
                  for K in 0 .. Size - 1 loop
                     Edge (Size - 1 - K) := Natural (Work (W + K * Work_Stride - 1));
                  end loop;
               end if;
               if Corner then
                  Edge (Size) := Natural (Work (W - Work_Stride - 1));
               end if;
               if Above then
                  for K in 0 .. Size - 1 loop
                     Edge (Size + 1 + K) := Natural (Work (W - Work_Stride + K));
                  end loop;
                  for K in Size .. 2 * Size - 1 loop
                     Edge (Size + 1 + K) := (if Right then Natural (Work (W - Work_Stride + K)) else Edge (2 * Size));
                  end loop;
               end if;
               if Large then
                  Pixels.Smooth_Edge (Edge, Left, Above, Corner);
               end if;
               Try (2);
               Try (Guess);
               Try (0);
               Try (1);
               if Item.How = Fast then
                  --  The directions beside the better one.
                  if Cost_Of_Mode (0) < Cost_Of_Mode (1) then
                     Try (5);
                     Try (7);
                  else
                     Try (6);
                     Try (8);
                  end if;
               else
                  for Mode in 3 .. 8 loop
                     Try (Mode);
                  end loop;
               end if;
               if Item.How = Encoders.Best then
                  --  Code the most promising ones.
                  declare
                     Levels : Level_Array (0 .. Size * Size - 1);
                     Least  : Integer_64 := Integer_64'Last;
                     Bound  : constant Natural := Cost_Of_Mode (Chosen) + Cost_Of_Mode (Chosen) / 8 + Item.Lambda;
                     Winner : Pixels.Directional_Mode := Chosen;
                  begin
                     for Mode in Cost_Of_Mode'Range loop
                        if Cost_Of_Mode (Mode) <= Bound then
                           Code (Mode, Levels, Squared, Bits);
                           if Joint (Squared, Bits) < Least then
                              Least := Joint (Squared, Bits);
                              Winner := Mode;
                           end if;
                        end if;
                     end loop;
                     Chosen := Winner;
                  end;
               end if;
               Code (Chosen, C.Levels (First .. First + Size * Size - 1), Squared, Bits);
               Measures.Copy (Pred, 0, 8, Size, Size, Work, W, Work_Stride);
               if Large then
                  C.M.Modes (B) := Integer_8 (Chosen);
                  C.M.Modes (B + 1) := Integer_8 (Chosen);
                  C.M.Modes (B + 4) := Integer_8 (Chosen);
                  C.M.Modes (B + 5) := Integer_8 (Chosen);
               else
                  C.M.Modes (B) := Integer_8 (Chosen);
               end if;
               Error := Error + Squared;
               Sum := Sum + Cost_Of_Mode (Chosen);
               if Sum > Limit then
                  Given_Up := True;
                  return;
               end if;
            end;
         end loop;
         Measures.Copy (Work, Inner, Work_Stride, 16, 16, C.Luma, 0, 16);
      end Code_Blocks;

      --  Try the kinds of intra macroblocks whose difference stays below Limit.
      procedure Try_Intra (Limit : Natural) is
         Pred     : Luma_Block;
         Mode     : Natural;
         Cost     : Natural;
         Error    : Natural;
         Given_Up : Boolean;
         Bound    : Natural;
      begin
         Choose_16x16 (Pred, Mode, Cost);
         Bound := Natural'Min (Limit, Cost + Cost / 4);
         if Cost <= Limit then
            Clear (Trial);
            Trial.M.Kind := Intra_16x16;
            Trial.M.Block_Mode := Mode;
            Trial.Luma := Pred;
            Take_Chroma (Trial);
            Code_16x16 (Trial, Error);
            Finish (Trial, Error + Chroma_Error);
            Keep_Better;
         end if;
         --  Smaller blocks do not pay where hardly anything is left.
         if Cost < 40 * Item.Lambda and then Item.How /= Encoders.Best then
            return;
         end if;
         for Size of Size_List'[8, 4] loop
            if Size = 4 or else S.Large then
               Clear (Trial);
               Trial.M.Kind := (if Size = 8 then Intra_8x8 else Intra_4x4);
               Trial.M.Transform_8x8 := Size = 8;
               Code_Blocks (Trial, Size, Bound, Error, Given_Up);
               if not Given_Up then
                  Take_Chroma (Trial);
                  Finish (Trial, Error + Chroma_Error);
                  Keep_Better;
               end if;
            end if;
         end loop;
      end Try_Intra;

      ------------------------------------------------------------------------------------------------------------
      --  Inter prediction

      function Reference (List : List_Id; Index : Integer) return Picture_Access is
        (if List = 0 then S.Lists (Index) else S.Later (Index))
        with Inline;

      --  Whether a block of W x H 4x4 blocks at (X, Y) of the macroblock may have the vector.
      function Usable (R : Picture; X, Y : Natural; W, H : Positive; V_X, V_Y : Integer) return Boolean is
        (abs V_Y <= 4 * Item.Highest - 8 and then abs V_X <= 8_000
         and then Within (R, X_0 + 4 * X, Y_0 + 4 * Y, V_X, V_Y, 4 * W, 4 * H))
        with Inline;

      procedure Fetch
        (R : Picture; X, Y : Natural; W, H : Positive; V : Vector; Into : in out Pixel_Array; At_First : Natural;
         Stride : Positive)
      is
         L : constant Source := Locate (R, X_0 + 4 * X, Y_0 + 4 * Y, Integer (V.X), Integer (V.Y));
      begin
         if L.Two then
            Measures.Average (R.Luma (L.Plane_A).all, L.First_A, R.Stride, R.Luma (L.Plane_B).all, L.First_B, R.Stride,
                              4 * W, 4 * H, Into, At_First, Stride);
         else
            Measures.Copy (R.Luma (L.Plane_A).all, L.First_A, R.Stride, 4 * W, 4 * H, Into, At_First, Stride);
         end if;
      end Fetch;

      --  The mean of two predictions, or as far apart from it as their times are.
      procedure Blend
        (A, B : Pixel_Array; Weight : Integer; At_Block : Natural; Stride, Width, Height : Positive;
         Into : in out Pixel_Array) is
      begin
         if Weight = 32 and then Width >= 4 then
            Measures.Average (A, At_Block, Stride, B, At_Block, Stride, Width, Height, Into, At_Block, Stride);
         else
            for Row in 0 .. Height - 1 loop
               for K in At_Block + Row * Stride .. At_Block + Row * Stride + Width - 1 loop
                  declare
                     V : constant Integer :=
                       (Integer (A (K)) * (64 - Weight) + Integer (B (K)) * Weight + 32 + 64 * 1_024) / 64 - 1_024;
                  begin
                     Into (K) := Unsigned_8 (Integer'Max (0, Integer'Min (255, V)));
                  end;
               end loop;
            end loop;
         end if;
      end Blend;

      function Motion_Bits (V, Guess : Vector) return Natural is
        (Bits_Of (Natural'Min (2_047, abs (Integer (V.X) - Integer (Guess.X))))
         + Bits_Of (Natural'Min (2_047, abs (Integer (V.Y) - Integer (Guess.Y)))))
        with Inline;

      function Reference_Bits (Count, Index : Natural) return Natural is
        (if Count < 2 then 0 else 2 * Index + 1);

      --  What was found for the whole macroblock and its quarters, to start other searches from.
      type Hint_Array is array (List_Id, Reference_Index, 0 .. 4) of Vector;
      Hints : Hint_Array;
      Hinted : Natural := 0;    --  how many of the last dimension are there

      procedure Search
        (List : List_Id; Index : Reference_Index; X, Y : Natural; W, H : Positive; Guess : Vector; Result : out Found)
      is
         R      : Picture renames Reference (List, Index).all;
         Data   : Pixel_Array renames R.Luma (0).all;
         Width  : constant Positive := 4 * W;
         Height : constant Positive := 4 * H;
         Place  : constant Natural := At_Luma + 4 * Y * Wide + 4 * X;
         Origin : constant Natural := P.Origin + (Y_0 + 4 * Y) * P.Stride + X_0 + 4 * X;
         B_X, B_Y : Integer := 0;            --  the best, in whole samples
         Least  : Natural := Natural'Last;
         Base   : constant Natural :=
           Item.Lambda * Reference_Bits ((if List = 0 then S.Count else S.Later_Count), Index);

         procedure Try (V_X, V_Y : Integer) is
            Cost : Natural;
         begin
            if Usable (R, X, Y, W, H, 4 * V_X, 4 * V_Y) then
               Cost := Item.Lambda
                 * (Bits_Of (Natural'Min (2_047, abs (4 * V_X - Integer (Guess.X))))
                    + Bits_Of (Natural'Min (2_047, abs (4 * V_Y - Integer (Guess.Y)))));
               if Cost < Least then
                  Cost := Cost
                    + 16 * Measures.Difference
                             (Src.all, Place, Wide, Data, Origin + V_Y * P.Stride + V_X, P.Stride, Width, Height);
                  if Cost < Least then
                     Least := Cost;
                     B_X := V_X;
                     B_Y := V_Y;
                  end if;
               end if;
            end if;
         end Try;

         procedure Try_Near (V : Vector) is
         begin
            Try ((Integer (V.X) + 2 + 4 * 4_096) / 4 - 4_096, (Integer (V.Y) + 2 + 4 * 4_096) / 4 - 4_096);
         end Try_Near;

         procedure Descend (Steps : Step_List; Scale, Turns : Positive) is
            C_X, C_Y : Integer;
         begin
            for Turn in 1 .. Turns loop
               C_X := B_X;
               C_Y := B_Y;
               for D of Steps loop
                  Try (C_X + Scale * D.X, C_Y + Scale * D.Y);
               end loop;
               exit when C_X = B_X and then C_Y = B_Y;
            end loop;
         end Descend;

         Block : Pixel_Array (0 .. 255);

         function Fine_Cost (V : Vector) return Natural is
            L : constant Source := Locate (R, X_0 + 4 * X, Y_0 + 4 * Y, Integer (V.X), Integer (V.Y));
         begin
            if L.Two then
               Measures.Average (R.Luma (L.Plane_A).all, L.First_A, R.Stride, R.Luma (L.Plane_B).all, L.First_B,
                                 R.Stride, Width, Height, Block, 0, 16);
               return 16 * Measures.Transformed (Src.all, Place, Wide, Block, 0, 16, Width, Height)
                 + Item.Lambda * Motion_Bits (V, Guess);
            else
               return 16 * Measures.Transformed
                 (Src.all, Place, Wide, R.Luma (L.Plane_A).all, L.First_A, R.Stride, Width, Height)
                 + Item.Lambda * Motion_Bits (V, Guess);
            end if;
         end Fine_Cost;

         Fine, Centre : Vector;
         Cost         : Natural;
      begin
         Try (0, 0);
         Try_Near (Guess);
         for K in 0 .. Hinted - 1 loop
            Try_Near (Hints (List, Index, K));
         end loop;
         if W = 4 and then H = 4 then
            --  What neighbours and the reference itself moved by.
            if Near.References (List, 0, -1) >= 0 then
               Try_Near (Near.Vectors (List, 0, -1));
            end if;
            if Near.References (List, -1, 0) >= 0 then
               Try_Near (Near.Vectors (List, -1, 0));
            end if;
            if Near.References (List, -1, 4) >= 0 then
               Try_Near (Near.Vectors (List, -1, 4));
            end if;
            Try_Near (R.Macroblocks (Address).Vectors (0) (5));
            if Address + P.Width_MBs + 1 in R.Macroblocks'Range then
               Try_Near (R.Macroblocks (Address + 1).Vectors (0) (5));
               Try_Near (R.Macroblocks (Address + P.Width_MBs).Vectors (0) (5));
            end if;
            if Item.How /= Fast and then Least > 16 * 4 * 256 then
               declare
                  C_X : constant Integer := B_X;
                  C_Y : constant Integer := B_Y;
                  Far : constant Positive := (if Item.How = Encoders.Best then 5 else 3);
               begin
                  for K in 1 .. Far loop
                     for D of Hexagon loop
                        Try (C_X + D.X * 2 ** K, C_Y + D.Y * 2 ** K);
                     end loop;
                  end loop;
               end;
            end if;
         end if;
         Result := (No_Reference, (0, 0), Natural'Last);
         if Least = Natural'Last then
            return;
         end if;
         Descend (Hexagon, 1, (case Item.How is when Fast => 6, when Normal => 12, when Encoders.Best => 24));
         Descend (Around (1 .. (if Item.How = Fast then 4 else 8)), 1, 1);
         Fine := (Integer_16 (4 * B_X), Integer_16 (4 * B_Y));
         Least := Fine_Cost (Fine);
         if (Integer (Guess.X) mod 4 /= 0 or else Integer (Guess.Y) mod 4 /= 0)
           and then Usable (R, X, Y, W, H, Integer (Guess.X), Integer (Guess.Y))
         then
            Cost := Fine_Cost (Guess);
            if Cost < Least then
               Least := Cost;
               Fine := Guess;
            end if;
         end if;
         for Size of Size_List'[2, 1] loop
            for Turn in 1 .. (if Item.How = Fast then 1 else 2) loop
               Centre := Fine;
               for D of Around (1 .. (if Item.How = Fast then 4 else 8)) loop
                  if Usable (R, X, Y, W, H, Integer (Centre.X) + Size * D.X, Integer (Centre.Y) + Size * D.Y) then
                     declare
                        V : constant Vector :=
                          (Centre.X + Integer_16 (Size * D.X), Centre.Y + Integer_16 (Size * D.Y));
                     begin
                        Cost := Fine_Cost (V);
                        if Cost < Least then
                           Least := Cost;
                           Fine := V;
                        end if;
                     end;
                  end if;
               end loop;
               exit when Fine = Centre;
            end loop;
         end loop;
         Result := (Index, Fine, Least + Base);
      end Search;

      --  Choose lists, references and vectors for a partition, given what precedes it in N, and note them in M and N.
      --  Only references up to Last are looked at, or only Only if it is not negative.
      procedure Choose_Motion
        (N : in out Neighbourhood; M : in out Macroblock; Shape : Partition_Shape; X, Y : Natural; W, H : Positive;
         Only : Reference_Pair; Cost : out Natural)
      is
         Lists : constant List_Id := (if S.Kind = B_Slice then 1 else 0);
         Good  : Found_Pair;
         This  : Found;
         Both  : Natural := Natural'Last;
         Used  : array (List_Id) of Boolean := [True, False];
      begin
         for List in 0 .. Lists loop
            for Index in 0 .. (if List = 0 then S.Count else S.Later_Count) - 1 loop
               if Only (List) < 0 or else Only (List) = Index then
                  Search (List, Index, X, Y, W, H, Predicted (N, List, Shape, X, Y, W, Index), This);
                  if W = 4 and then H = 4 and then This.Reference >= 0 then
                     Hints (List, Index, 0) := This.V;
                  elsif W = 2 and then H = 2 and then This.Reference >= 0 and then Shape = Quarters then
                     Hints (List, Index, 1 + Y / 2 * 2 + X / 2) := This.V;
                  end if;
                  if This.Cost < Good (List).Cost then
                     Good (List) := This;
                  end if;
               end if;
            end loop;
         end loop;
         if Lists = 1 and then Good (0).Reference >= 0 and then Good (1).Reference >= 0 then
            declare
               A, B, C : Pixel_Array (0 .. 255);
               Place   : constant Natural := At_Luma + 4 * Y * Wide + 4 * X;

               function Bits (List : List_Id) return Natural is
                 (Motion_Bits (Good (List).V, Predicted (N, List, Shape, X, Y, W, Good (List).Reference))
                  + Reference_Bits ((if List = 0 then S.Count else S.Later_Count), Good (List).Reference));

               procedure Fetch_One (List : List_Id; F : Found) is
               begin
                  if List = 0 then
                     Fetch (S.Lists (F.Reference).all, X, Y, W, H, F.V, A, 0, 16);
                  else
                     Fetch (S.Later (F.Reference).all, X, Y, W, H, F.V, B, 0, 16);
                  end if;
               end Fetch_One;

               function Cost_Of_Both return Natural is
               begin
                  Blend (A, B, S.Weights (Good (0).Reference, Good (1).Reference), 0, 16, 4 * W, 4 * H, C);
                  return 16 * Measures.Transformed (Src.all, Place, Wide, C, 0, 16, 4 * W, 4 * H)
                    + Item.Lambda * (Bits (0) + Bits (1) + 1);
               end Cost_Of_Both;
            begin
               Fetch_One (0, Good (0));
               Fetch_One (1, Good (1));
               Both := Cost_Of_Both;
               if Item.How = Encoders.Best and then Both < Natural'Min (Good (0).Cost, Good (1).Cost) * 5 / 4 then
                  --  Move each a little for the sake of their mean.
                  declare
                     Kept   : Found_Pair := Good;
                     Better : Boolean;
                     Try    : Natural;
                  begin
                     for Turn in 1 .. 2 loop
                        Better := False;
                        for List in List_Id loop
                           for D of Around (1 .. 4) loop
                              if Usable (Reference (List, Kept (List).Reference).all, X, Y, W, H,
                                         Integer (Kept (List).V.X) + D.X, Integer (Kept (List).V.Y) + D.Y)
                              then
                                 Good := Kept;
                                 Good (List).V :=
                                   (Kept (List).V.X + Integer_16 (D.X), Kept (List).V.Y + Integer_16 (D.Y));
                                 Fetch_One (List, Good (List));
                                 Try := Cost_Of_Both;
                                 if Try < Both then
                                    Both := Try;
                                    Kept := Good;
                                    Better := True;
                                 end if;
                              end if;
                           end loop;
                           Fetch_One (List, Kept (List));
                        end loop;
                        exit when not Better;
                     end loop;
                     Good := Kept;
                  end;
               end if;
            end;
         end if;
         if Both <= Good (0).Cost and then Both <= Good (1).Cost and then Both < Natural'Last then
            Used := [True, True];
            Cost := Both;
         elsif Good (0).Cost <= Good (1).Cost then
            Cost := Good (0).Cost;
         else
            Used := [False, True];
            Cost := Good (1).Cost;
         end if;
         for List in 0 .. Lists loop
            declare
               R : constant Integer := (if Used (List) then Good (List).Reference else No_Reference);
               V : constant Vector := (if R >= 0 then Good (List).V else (0, 0));
            begin
               for Row in Y .. Y + H - 1 loop
                  for Column in X .. X + W - 1 loop
                     M.References (List) (Quarter_Of (4 * Row + Column)) := Integer_8 (R);
                     M.Vectors (List) (4 * Row + Column) := V;
                  end loop;
               end loop;
               Assign (N, List, X, Y, W, H, R, V);
            end;
         end loop;
      end Choose_Motion;

      --  Predict the partition at block (X, Y) into C.
      procedure Predict (C : in out Candidate; X, Y : Natural; W, H : Positive) is
         B : constant Block_Index := 4 * Y + X;
         Q : constant Quarter_Index := Quarter_Of (B);
         First : constant Natural := 64 * Y + 4 * X;
         First_C : constant Natural := 16 * Y + 2 * X;
         Used  : constant array (List_Id) of Boolean :=
           [C.M.References (0) (Q) >= 0, C.M.References (1) (Q) >= 0];
         Other : Luma_Block;

         procedure Fetch_Chroma (List : List_Id; K : Positive; Into : in out Chroma_Block) is
            R      : Picture renames Reference (List, Integer (C.M.References (List) (Q))).all;
            V      : constant Vector := C.M.Vectors (List) (B);
            Window : Pixels.Window;
            View   : constant Pixels.Plane_View :=
              (Data   => R.Chroma (K).all'Unchecked_Access,
               First  => 0,
               Stride => 8 * R.Width_MBs,
               Width  => 8 * R.Width_MBs,
               Height => 8 * R.Height_MBs);
         begin
            Pixels.Interpolate_Chroma
              (View, 8 * (X_0 / 2 + 2 * X) + Integer (V.X), 8 * (Y_0 / 2 + 2 * Y) + Integer (V.Y), 2 * W, 2 * H,
               Window);
            for Row in 0 .. 2 * H - 1 loop
               Into (First_C + 8 * Row .. First_C + 8 * Row + 2 * W - 1) :=
                 Window (Row * Sample_Filters.Stride .. Row * Sample_Filters.Stride + 2 * W - 1);
            end loop;
         end Fetch_Chroma;

         Weight : Integer := 32;
         Other_C : Chroma_Block;
         Only   : constant List_Id := (if Used (0) then 0 else 1);
      begin
         Fetch (Reference (Only, Integer (C.M.References (Only) (Q))).all, X, Y, W, H, C.M.Vectors (Only) (B),
                C.Luma, First, 16);
         for K in 1 .. 2 loop
            Fetch_Chroma (Only, K, C.Chroma (K));
         end loop;
         if Used (0) and then Used (1) then
            Weight := S.Weights (Natural (C.M.References (0) (Q)), Natural (C.M.References (1) (Q)));
            Fetch (Reference (1, Integer (C.M.References (1) (Q))).all, X, Y, W, H, C.M.Vectors (1) (B),
                   Other, First, 16);
            declare
               A : constant Luma_Block := C.Luma;
            begin
               Blend (A, Other, Weight, First, 16, 4 * W, 4 * H, C.Luma);
            end;
            for K in 1 .. 2 loop
               Fetch_Chroma (1, K, Other_C);
               declare
                  A : constant Chroma_Block := C.Chroma (K);
               begin
                  Blend (A, Other_C, Weight, First_C, 8, 2 * W, 2 * H, C.Chroma (K));
               end;
            end loop;
         end if;
      end Predict;

      procedure Predict_All (C : in out Candidate) is
         M : Macroblock renames C.M;
         Uniform : constant Boolean :=
           (for all List in List_Id =>
              (for all Q in 1 .. 3 => M.References (List) (Q) = M.References (List) (0))
              and then (for all B in 1 .. 15 => M.Vectors (List) (B) = M.Vectors (List) (0)));
      begin
         if Uniform then
            Predict (C, 0, 0, 4, 4);
         elsif M.Shape = Rows then
            Predict (C, 0, 0, 4, 2);
            Predict (C, 0, 2, 4, 2);
         elsif M.Shape = Columns then
            Predict (C, 0, 0, 2, 4);
            Predict (C, 2, 0, 2, 4);
         else
            for Q in Quarter_Index loop
               declare
                  X : constant Natural := 2 * (Q mod 2);
                  Y : constant Natural := 2 * (Q / 2);
               begin
                  case M.Subs (Q) is
                     when Whole | Direct =>
                        Predict (C, X, Y, 2, 2);
                     when Rows =>
                        Predict (C, X, Y, 2, 1);
                        Predict (C, X, Y + 1, 2, 1);
                     when Columns =>
                        Predict (C, X, Y, 1, 2);
                        Predict (C, X + 1, Y, 1, 2);
                     when Blocks =>
                        for I in 0 .. 3 loop
                           Predict (C, X + I mod 2, Y + I / 2, 1, 1);
                        end loop;
                  end case;
               end;
            end loop;
         end if;
      end Predict_All;

      --  Code Trial, whose prediction is there, and keep it if it is better than what was found.
      procedure Try_Coding is
         Error, More : Natural;
      begin
         Code_Inter_Luma (Trial, Error);
         Code_Chroma (Trial, More);
         Finish (Trial, Error + More);
         Keep_Better;
      end Try_Coding;

      --  Try a macroblock with its motion.
      procedure Try_Motion (M : Macroblock) is
         Pred_L : Luma_Block;
         Pred_C : Chroma_Pair;
         Small  : constant Boolean :=
           M.Shape = Quarters and then (for some Sub of M.Subs => Sub in Rows | Columns | Blocks);
      begin
         Clear (Trial);
         Trial.M := M;
         Predict_All (Trial);
         if S.Large and then not Small then
            if Item.How /= Fast then
               Pred_L := Trial.Luma;
               Pred_C := Trial.Chroma;
            end if;
            Trial.M.Transform_8x8 := True;
            Try_Coding;
            if Item.How = Fast then
               return;
            end if;
            Clear (Trial);
            Trial.M := M;
            Trial.Luma := Pred_L;
            Trial.Chroma := Pred_C;
         end if;
         Trial.M.Transform_8x8 := False;
         Try_Coding;
      end Try_Motion;

      --  The macroblock with the motion that needs no bits. Done says that nothing better needs to be looked for;
      --  Cost is its transformed difference.
      Quiet      : Macroblock;
      Quiet_Cost : Natural := Natural'Last;

      procedure Try_Quiet (Done : out Boolean) is
         Error, More : Natural;
         References  : Reference_Pair;
         Vectors     : Quarter_Vectors;
         V           : Vector;
      begin
         Done := False;
         Quiet_Cost := Natural'Last;
         Quiet := (others => <>);
         if S.Kind = P_Slice then
            V := Skip_Vector (Near);
            if not Usable (S.Lists (0).all, 0, 0, 4, 4, Integer (V.X), Integer (V.Y)) then
               return;
            end if;
            Quiet.References (0) := [others => 0];
            Quiet.Vectors (0) := [others => V];
         else
            Predict_Direct (Near, S, Address, References, Vectors);
            Quiet.Direct := True;
            for List in List_Id loop
               if References (List) >= (if List = 0 then S.Count else S.Later_Count) then
                  return;
               end if;
               for Q in Quarter_Index loop
                  V := Vectors (Q) (List);
                  Quiet.References (List) (Q) := Integer_8 (References (List));
                  if References (List) >= 0
                    and then not Usable (Reference (List, References (List)).all, 2 * (Q mod 2), 2 * (Q / 2), 2, 2,
                                         Integer (V.X), Integer (V.Y))
                  then
                     return;
                  end if;
                  for B in Block_Index loop
                     if Quarter_Of (B) = Q then
                        Quiet.Vectors (List) (B) := V;
                     end if;
                  end loop;
               end loop;
            end loop;
         end if;
         Clear (Trial);
         Trial.M := Quiet;
         Predict_All (Trial);
         Quiet_Cost := 16 * Measures.Transformed (Src.all, At_Luma, Wide, Trial.Luma, 0, 16, 16, 16);
         declare
            Pred_L : constant Luma_Block := Trial.Luma;
            Pred_C : constant Chroma_Pair := Trial.Chroma;
            Plain  : Natural;
         begin
            Trial.M.Transform_8x8 := S.Large;
            Code_Inter_Luma (Trial, Error);
            Code_Chroma (Trial, More);
            Finish (Trial, Error + More);
            if Trial.M.Skipped then
               Best := Trial;
               Done := True;
               return;
            end if;
            if S.Kind = B_Slice then
               --  With its levels it is a macroblock of a kind of its own.
               Keep_Better;
            end if;
            Plain := Measures.Squares (Src.all, At_Luma, Wide, Pred_L, 0, 16, 16, 16);
            for K in 1 .. 2 loop
               Plain := Plain + Measures.Squares (From.Planes (K).all, At_Chroma, C_Wide, Pred_C (K), 0, 8, 8, 8);
            end loop;
            Clear (Trial);
            Trial.M := Quiet;
            Trial.Luma := Pred_L;
            Trial.Chroma := Pred_C;
            Finish (Trial, Plain);
            Keep_Better;
         end;
      end Try_Quiet;

      --  A kind of macroblock with what its motion and prediction cost.
      type Option is record
         M    : Macroblock;
         Cost : Natural := Natural'Last;
      end record;

      procedure Weigh (O : in out Option; Difference : Natural) is
      begin
         Settle (O.M, S, Address);
         O.Cost := Difference + Item.Lambda * (Header_Cost (S, Address, O.M, Costs) / 256);
      end Weigh;

      Any_Reference : constant Reference_Pair := [-1, -1];

      procedure Choose_Whole (O : in out Option) is
         N    : Neighbourhood := Near;
         Cost : Natural;
      begin
         Hinted := 0;
         Choose_Motion (N, O.M, Whole, 0, 0, 4, 4, Any_Reference, Cost);
         Hinted := 1;
         if Cost < Natural'Last then
            Weigh (O, Cost - Natural'Min (Cost, Item.Lambda * 3));
         end if;
      end Choose_Whole;

      --  What to look at for parts of a macroblock: everything, or what the whole was predicted from.
      function References_Like (M : Macroblock) return Reference_Pair is
        (if Item.How = Encoders.Best then Any_Reference
         else [(if M.References (0) (0) >= 0 then Integer (M.References (0) (0)) else 0),
               (if M.References (1) (0) >= 0 then Integer (M.References (1) (0)) else 0)]);

      procedure Choose_Quarters (O : in out Option; Like : Macroblock) is
         N     : Neighbourhood := Near;
         Cost  : Natural;
         Sum   : Natural := 0;
         Limit : constant Reference_Pair := References_Like (Like);
      begin
         O.M.Shape := Quarters;
         Hinted := 1;
         for Q in Quarter_Index loop
            declare
               X : constant Natural := 2 * (Q mod 2);
               Y : constant Natural := 2 * (Q / 2);
               Before : constant Neighbourhood := N;
               Place  : constant Natural := At_Luma + 4 * Y * Wide + 4 * X;
               This   : Natural;
            begin
               Choose_Motion (N, O.M, Quarters, X, Y, 2, 2, Limit, Cost);
               Cost := Cost + Item.Lambda * 2;
               if S.Kind = B_Slice and then Quiet_Cost < Natural'Last then
                  --  Its motion for nothing.
                  declare
                     C : Candidate;
                  begin
                     C.M := Quiet;
                     Predict (C, X, Y, 2, 2);
                     This := 16 * Measures.Transformed
                       (Src.all, Place, Wide, C.Luma, 64 * Y + 4 * X, 16, 8, 8) + Item.Lambda;
                  end;
                  if This <= Cost then
                     Cost := This;
                     O.M.Subs (Q) := Direct;
                     N := Before;
                     for List in List_Id loop
                        O.M.References (List) (Q) := Quiet.References (List) (Q);
                        for Row in Y .. Y + 1 loop
                           for Column in X .. X + 1 loop
                              O.M.Vectors (List) (4 * Row + Column) := Quiet.Vectors (List) (4 * Row + Column);
                           end loop;
                        end loop;
                        Assign (N, List, X, Y, 2, 2, Integer (Quiet.References (List) (Q)),
                                Quiet.Vectors (List) (4 * Y + X));
                     end loop;
                  end if;
               elsif S.Kind = P_Slice and then Item.How = Encoders.Best and then Cost > 12 * Item.Lambda then
                  --  Smaller parts, all from the same reference.
                  declare
                     Only : constant Reference_Pair := [Integer (O.M.References (0) (Q)), -1];
                     M    : Macroblock;
                     T    : Neighbourhood;
                     Sub_Sum, One : Natural;
                  begin
                     for Sub in Rows .. Blocks loop
                        M := O.M;
                        T := Before;
                        Sub_Sum := Item.Lambda * 3;
                        for I in 0 .. (if Sub = Blocks then 3 else 1) loop
                           Choose_Motion
                             (T, M, Quarters, X + (if Sub = Rows then 0 else I mod 2),
                              Y + (if Sub = Rows then I elsif Sub = Columns then 0 else I / 2),
                              (if Sub = Rows then 2 else 1), (if Sub = Columns then 2 else 1), Only, One);
                           Sub_Sum := (if One = Natural'Last then Natural'Last / 2 else Sub_Sum + One);
                           exit when Sub_Sum > Cost;
                        end loop;
                        if Sub_Sum < Cost then
                           Cost := Sub_Sum;
                           M.Subs (Q) := Sub;
                           O.M := M;
                           N := T;
                        end if;
                     end loop;
                  end;
               end if;
               if Cost = Natural'Last then
                  return;
               end if;
               Sum := Sum + Cost;
            end;
         end loop;
         Hinted := 5;
         O.Cost := Sum;
      end Choose_Quarters;

      procedure Choose_Halves (O : in out Option; Shape : Partition_Shape; Like : Macroblock; Bound : Natural) is
         N     : Neighbourhood := Near;
         Cost  : Natural;
         Sum   : Natural := 0;
         Limit : constant Reference_Pair := References_Like (Like);
      begin
         O.M.Shape := Shape;
         for I in 0 .. 1 loop
            Choose_Motion (N, O.M, Shape, (if Shape = Columns then 2 * I else 0), (if Shape = Rows then 2 * I else 0),
                           (if Shape = Rows then 4 else 2), (if Shape = Rows then 2 else 4), Limit, Cost);
            if Cost = Natural'Last then
               return;
            end if;
            Sum := Sum + Cost;
            if Sum > Bound then
               return;
            end if;
         end loop;
         Weigh (O, Sum - Natural'Min (Sum, Item.Lambda * 6));
      end Choose_Halves;

      procedure Choose_Inter is
         Options : array (Partition_Shape) of Option;
         First, Second : Partition_Shape := Whole;
         Done    : Boolean;
         Limit   : Natural;
      begin
         Try_Quiet (Done);
         if Done then
            return;
         end if;
         Choose_Whole (Options (Whole));
         if Options (Whole).Cost < Natural'Last
           and then Options (Whole).Cost > (if Item.How = Fast then 40 else 20) * Item.Lambda
         then
            Choose_Quarters (Options (Quarters), Options (Whole).M);
            declare
               Bound : constant Natural := Options (Whole).Cost + Options (Whole).Cost / 16;
            begin
               if Item.How = Encoders.Best or else Options (Quarters).Cost < Bound then
                  Choose_Halves (Options (Rows), Rows, Options (Whole).M, Bound);
                  Choose_Halves (Options (Columns), Columns, Options (Whole).M, Bound);
               end if;
            end;
            if Options (Quarters).Cost < Natural'Last then
               Weigh (Options (Quarters), Options (Quarters).Cost
                      - Natural'Min (Options (Quarters).Cost, Item.Lambda * 16));
            end if;
         end if;
         for Shape in Partition_Shape loop
            if Options (Shape).Cost < Options (First).Cost then
               Second := First;
               First := Shape;
            elsif Shape /= First and then (Second = First or else Options (Shape).Cost < Options (Second).Cost) then
               Second := Shape;
            end if;
         end loop;
         if Options (First).Cost < Natural'Last then
            Try_Motion (Options (First).M);
            if Second /= First and then Options (Second).Cost < Natural'Last
              and then (Item.How = Encoders.Best
                        or else (Item.How = Normal
                                 and then Options (Second).Cost < Options (First).Cost + Options (First).Cost / 32))
            then
               Try_Motion (Options (Second).M);
            end if;
         end if;
         Limit := Natural'Min (Options (First).Cost, Quiet_Cost);
         if Limit > 40 * Item.Lambda then
            Try_Intra ((if Limit > Natural'Last / 4 then Natural'Last
                        elsif Item.How = Fast then Limit else Limit + Limit / 4));
         end if;
         if Best.J = Integer_64'Last then
            Try_Intra (Natural'Last);
         end if;
      end Choose_Inter;

      ------------------------------------------------------------------------------------------------------------

      procedure Store is
         F      : constant Natural := P.Origin + Y_0 * P.Stride + X_0;
         C_Step : constant Positive := 8 * P.Width_MBs;
      begin
         Measures.Copy (Best.Luma, 0, 16, 16, 16, P.Luma (0).all, F, P.Stride);
         for K in 1 .. 2 loop
            Measures.Copy (Best.Chroma (K), 0, 8, 8, 8, P.Chroma (K).all, (Y_0 / 2) * C_Step + X_0 / 2, C_Step);
         end loop;
         P.Macroblocks (Address) := Best.M;
         Item.Levels (Address) := Best.Levels;
      end Store;

      Above : Natural := 0;
   begin
      for Column in 0 .. P.Width_MBs - 1 loop
         if Part > 0 and then Above < Natural'Min (Column + 2, P.Width_MBs) then
            Worker_Pools.Wait (Item.Position, Part - 1, Natural'Min (Column + 2, P.Width_MBs), Above);
         end if;
         X_0 := 16 * Column;
         Address := Part * P.Width_MBs + Column;
         At_Luma := Y_0 * Wide + X_0;
         At_Chroma := (Y_0 / 2) * C_Wide + X_0 / 2;
         Has_A := Column > 0;
         Has_B := Part > 0;
         Has_C := Has_B and then Column < P.Width_MBs - 1;
         Has_D := Has_A and then Has_B;
         Chroma_Ready := False;
         Best.J := Integer_64'Last;
         Load_Work;
         if S.Kind = I_Slice then
            Try_Intra (Natural'Last);
         else
            Load (Near, S, Address);
            Choose_Inter;
         end if;
         Store;
         Worker_Pools.Publish (Item.Position, Part, Column + 1);
      end loop;
   exception
      when others =>
         Worker_Pools.Publish (Item.Position, Part, P.Width_MBs);
         raise;
   end Run;

   procedure Analyse
     (S      : aliased Slice;
      From   : aliased Stills.Still;
      How    : Effort;
      Costs  : aliased AVC_Writing.Bin_Costs;
      Levels : aliased in out Level_Store;
      Pool   : Worker_Pools.Pool_Access)
   is
      use Ada.Numerics.Elementary_Functions;
      Rows   : constant Positive := S.Current.Height_MBs;
      Work   : aliased Row_Job (S'Unchecked_Access, From'Unchecked_Access, Costs'Unchecked_Access,
                                Levels'Unchecked_Access, Rows - 1);
      Square : constant Float := 0.85 * 2.0 ** ((Float (S.QP) - 12.0) / 3.0);
   begin
      Work.How := How;
      Work.Square := Integer_64'Max (1, Integer_64 (16.0 * Square));
      Work.Lambda := Natural'Max (1, Natural (16.0 * Sqrt (Square)));
      Work.Highest := (if S.Current.Width_MBs * Rows >= 1_620 then 512 else 128);
      if Pool = null then
         for Part in 0 .. Rows - 1 loop
            Work.Run (Part);
         end loop;
      else
         Worker_Pools.Execute (Pool.all, Work, Rows);
      end if;
   end Analyse;

end Videolib.Internal.Encoders.AVC_Search;
