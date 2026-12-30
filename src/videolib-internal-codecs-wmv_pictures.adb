with Videolib.Diagnostics;
with Videolib.Internal.Codecs.H263_Pictures;
with Videolib.Internal.Codecs.MPEG4_Samples;
with Videolib.Internal.Codecs.MPEG4_Tables;
with Videolib.Internal.Codecs.MPEG4_Texture;
with Videolib.Internal.Codecs.MS_Tables;
with Videolib.Internal.Codecs.VC1_Tables;
with Videolib.Internal.Codecs.VC1_Texture;
with Videolib.Internal.Codecs.WMV_Intra;
with Videolib.Internal.Codecs.WMV_Samples;
with Videolib.Internal.Codecs.WMV_Tables;

package body Videolib.Internal.Codecs.WMV_Pictures is

   use Interfaces;
   use MPEG4_Bits;
   use MPEG4_Frames;
   use MPEG4_Pictures;
   use MPEG4_Samples;
   use MPEG4_Tables;
   use WMV_Tables;

   --  0, 10 or 11.
   function Read_Choice (S : in out Bit_Source) return Natural is
     (if not Flag (S) then 0 elsif not Flag (S) then 1 else 2);

   function Read_Division (S : in out Bit_Source) return Division is
     (case Read_Choice (S) is when 0 => Whole, when 1 => Rows_Of_Four, when others => Columns_Of_Four);

   procedure Read_Settings (Word : Interfaces.Unsigned_32; Item : out Settings; Valid : out Boolean) is
      function Is_Set (Bit : Natural) return Boolean is ((Shift_Right (Word, Bit) and 1) = 1);

      Parts : constant Natural := Natural (Shift_Right (Word, 7) and 7);
   begin
      --  The upper half has the picture and the bit rate.
      Item :=
        (Fine_Motion => Is_Set (15), Smooth => Is_Set (14), Divisible => Is_Set (13), Second_Intra => Is_Set (12),
         Vector_Choice => Is_Set (11), Local_Tables => Is_Set (10), others => <>);
      Valid := Parts > 0;
      if Valid then
         Item.Parts := Parts;
      end if;
   end Read_Settings;

   ---------------------------------------------------------------------------------------------------------------
   --  Headers.

   --  Above these rates, in units of 1,024 bits per second, macroblocks may choose tables, and up to that one small
   --  pictures predict intra blocks from samples.
   Table_Rate : constant := 50;
   Mixed_Rate : constant := 128;

   --  Whether all macroblocks are skipped, by whole rows or columns. S stays where it is.
   function Is_Repeated (S : Bit_Source; Columns, Rows : Positive) return Boolean is
      Probe : Bit_Source := S;
      Kind  : constant Natural := Read (Probe, 2);
   begin
      if Kind < 2 then
         return False;
      end if;
      for K in 1 .. (if Kind = 3 then Columns else Rows) loop
         if not Flag (Probe) then
            return False;
         end if;
      end loop;
      return not Probe.Overrun;
   end Is_Repeated;

   procedure Read_Tables (S : in out Bit_Source; Header : in out Picture_Header; Choosable : Boolean) is
   begin
      Header.Local_Tables := Choosable and then Flag (S);
      if not Header.Local_Tables then
         if Header.Intra then
            Header.Chroma_Table := Read_Choice (S);
            Header.Luma_Table := Read_Choice (S);
         else
            Header.Luma_Table := Read_Choice (S);
            Header.Chroma_Table := Header.Luma_Table;
         end if;
      end if;
      Header.Second_DC := Flag (S);
      if not Header.Intra then
         Header.Second_Moves := Flag (S);
      end if;
   end Read_Tables;

   procedure Read_Seven
     (S      : in out Bit_Source;
      Pool   : Store;
      State  : in out Memory;
      Header : in out Picture_Header;
      Valid  : in out Boolean)
   is
      Parts : Natural;
   begin
      if Header.Intra then
         Parts := Read (S, 5);
         if Parts <= 16#16# or else Pool.Rows / (Parts - 16#16#) = 0 then
            Valid := False;
            return;
         end if;
         State.Slice_Rows := Pool.Rows / (Parts - 16#16#);
         --  The picture rate comes first.
         Skip (S, 5);
         State.Bit_Rate := Read (S, 11);
         State.Alternating := Flag (S);
         State.Rounding := 1;
      else
         Header.Skips := Boolean'Pos (Flag (S));
         State.Rounding := (if State.Alternating then 1 - State.Rounding else 0);
         Header.Mixed_Intra := Pool.Width * Pool.Height < 320 * 240 and then State.Bit_Rate <= Mixed_Rate;
      end if;
      Read_Tables (S, Header, State.Bit_Rate > Table_Rate);
   end Read_Seven;

   --  Read which macroblocks are skipped into the target picture.
   procedure Read_Skips (S : in out Bit_Source; F : in out Frame_State; Kind : Natural) is
      States  : State_Grid renames F.Pool.Pool (F.Target).States.all;
      Columns : constant Positive := F.Pool.Columns;
      Skipped : Boolean;
   begin
      for State of States loop
         State.Skipped := False;
      end loop;
      case Kind is
         when 1 =>
            for State of States loop
               State.Skipped := Flag (S);
            end loop;
         when 2 =>
            for Row in 0 .. F.Pool.Rows - 1 loop
               Skipped := Flag (S);
               for Column in 0 .. Columns - 1 loop
                  States (Row * Columns + Column).Skipped := Skipped or else Flag (S);
               end loop;
            end loop;
         when 3 =>
            for Column in 0 .. Columns - 1 loop
               Skipped := Flag (S);
               for Row in 0 .. F.Pool.Rows - 1 loop
                  States (Row * Columns + Column).Skipped := Skipped or else Flag (S);
               end loop;
            end loop;
         when others =>
            null;
      end case;
   end Read_Skips;

   procedure Read_Eight
     (S      : in out Bit_Source;
      F      : in out Frame_State;
      Setup  : Settings;
      State  : in out Memory;
      Header : in out Picture_Header) is
   begin
      State.Slice_Rows := F.Pool.Rows / Setup.Parts;
      if Header.Intra then
         State.Rounding := 1;
         Header.Second_Intra := Setup.Second_Intra and then Flag (S);
         if not Header.Second_Intra then
            Read_Tables (S, Header, Setup.Local_Tables);
         end if;
         return;
      end if;
      if Is_Repeated (S, F.Pool.Columns, F.Pool.Rows) then
         Header.Repeated := True;
         return;
      end if;
      State.Rounding := 1 - State.Rounding;
      Header.Skips := Read (S, 2);
      Read_Skips (S, F, Header.Skips);
      declare
         type Order is array (Natural range 0 .. 2) of Natural range 0 .. 2;
         Orders : constant array (Natural range 0 .. 2) of Order := [[0, 2, 1], [1, 0, 2], [2, 1, 0]];
         Level  : constant Natural := (if Header.Quantizer > 20 then 2 elsif Header.Quantizer > 10 then 1 else 0);
      begin
         Header.Pattern_Table := Orders (Level) (Read_Choice (S));
      end;
      Header.Fine_Motion := Setup.Fine_Motion and then Flag (S);
      if Setup.Divisible then
         Header.Local_Split := not Flag (S);
         if not Header.Local_Split then
            Header.Split := Read_Division (S);
         end if;
      end if;
      Read_Tables (S, Header, Setup.Local_Tables);
   end Read_Eight;

   procedure Read_Header
     (S      : in out MPEG4_Bits.Bit_Source;
      F      : in out MPEG4_Frames.Frame_State;
      Form   : Version;
      Setup  : Settings;
      State  : in out Memory;
      Header : out Picture_Header;
      Valid  : out Boolean)
   is
      Kind, Q : Natural;
   begin
      Header := (others => <>);
      Kind := Read (S, (if Form = Seven then 2 else 1));
      if Form = Eight and then Kind = 0 then
         Skip (S, 7);
      end if;
      Q := Read (S, 5);
      Valid := Kind <= 1 and then Q > 0;
      if not Valid then
         return;
      end if;
      Header.Intra := Kind = 0;
      Header.Quantizer := Q;
      Start_Picture (F);
      if Form = Seven then
         Read_Seven (S, F.Pool, State, Header, Valid);
      else
         Read_Eight (S, F, Setup, State, Header);
      end if;
      Valid := Valid and then not S.Overrun;
   end Read_Header;

   ---------------------------------------------------------------------------------------------------------------

   procedure Decode
     (S      : in out MPEG4_Bits.Bit_Source;
      F      : in out MPEG4_Frames.Frame_State;
      Form   : Version;
      Setup  : Settings;
      Header : Picture_Header;
      State  : Memory;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      Q       : constant Positive := Header.Quantizer;
      Columns : constant Positive := F.Pool.Columns;
      States  : State_Grid renames F.Pool.Pool (F.Target).States.all;
      Planes  : Plane_Set renames F.Pool.Pool (F.Target).Planes;
      Escape  : VC1_Texture.Escape_State := (Conservative => Q < 8, Early => True, others => <>);
      Valid   : Boolean := True;

      --  The tables of the macroblock.
      Luma_Table   : Natural range 0 .. 2 := Header.Luma_Table;
      Chroma_Table : Natural range 0 .. 2 := Header.Chroma_Table;

      --  Where macroblocks of a predicted picture with samples to predict from look for them.
      type Source is (From_Left, Luma_Above, Chroma_Above, From_Above);
      Direction : Source := From_Left;

      function Plane_Of (Block : Block_Number) return Plane_Number is (if Block < 4 then 1 else Block - 2);
      function Stride_Of (P : Plane_Number) return Positive is ((if P = 1 then 16 else 8) * Columns);
      function Step_Of (Block : Block_Number) return Positive is
        (if Block < 4 then Luma_Step (Q) else Chroma_Step (Q));

      --  Bit 5 of a pattern is for block 0.
      function Is_Set (Pattern : Natural; Block : Block_Number) return Boolean is
        ((Pattern / 2 ** (5 - Block)) mod 2 = 1);

      --  The number of a block's first sample.
      function Place_Of (Index : Natural; Block : Block_Number) return Natural is
         Line   : constant Positive := Stride_Of (Plane_Of (Block));
         Side   : constant Positive := (if Block < 4 then 16 else 8);
         Corner : constant Natural := Side * (Index / Columns * Line + Index mod Columns);
      begin
         return (if Block < 4 then Corner + 8 * (Block mod 2) + 8 * (Block / 2) * Line else Corner);
      end Place_Of;

      ------------------------------------------------------------------------------------------------------------
      --  Intra blocks.

      --  The mean, in steps, of the 8 x 8 samples from First on; 128 if there are none.
      function Mean_Steps (Block : Block_Number; There : Boolean; First : Integer) return Natural is
         Step : constant Positive := Step_Of (Block);
         P    : constant Plane_Number := Plane_Of (Block);
         Sum  : Natural := 0;
      begin
         if not There then
            return (1_024 + Step / 2) / Step;
         end if;
         for Y in 0 .. 7 loop
            for X in 0 .. 7 loop
               Sum := Sum + Natural (Planes (P) (First + Y * Stride_Of (P) + X));
            end loop;
         end loop;
         return (Sum + 4 * Step) / (8 * Step);
      end Mean_Steps;

      --  Predict a DC value, in steps; Above says whether from the block above.
      procedure Predict_Steps (Index : Natural; Block : Block_Number; Value : out Natural; Above : out Boolean) is
         Step : constant Positive := Step_Of (Block);

         --  Parts of a picture are no obstacle.
         function DC (Right, Down : Integer; B : Block_Number) return Natural is
           (((if Index mod Columns + Right >= 0 and then Index / Columns + Down >= 0
              then F.Pool.Edges (Index + Right + Down * Columns) (B).DC else 1_024) + Step / 2) / Step);

         A, B, C : Natural;
      begin
         case Block is
            when 0 => A := DC (-1, 0, 1); B := DC (-1, -1, 3); C := DC (0, -1, 2);
            when 1 => A := DC (0, 0, 0); B := DC (0, -1, 2); C := DC (0, -1, 3);
            when 2 => A := DC (-1, 0, 3); B := DC (-1, 0, 1); C := DC (0, 0, 0);
            when 3 => A := DC (0, 0, 2); B := DC (0, 0, 0); C := DC (0, 0, 1);
            when others => A := DC (-1, 0, Block); B := DC (-1, -1, Block); C := DC (0, -1, Block);
         end case;
         if Header.Mixed_Intra and then Block in 0 | 4 | 5 then
            declare
               First : constant Natural := Place_Of (Index, Block);
            begin
               A := Mean_Steps (Block, Index mod Columns > 0, First - 8);
               C := Mean_Steps (Block, Index >= Columns, First - 8 * Stride_Of (Plane_Of (Block)));
            end;
            Above := (case Direction is
                         when From_Left => False, when From_Above => True,
                         when Luma_Above => Block = 0, when Chroma_Above => Block > 0);
         elsif Header.Mixed_Intra and then Block in 1 | 2 then
            Above := Block = 2;
         else
            Above := abs (A - B) < abs (B - C);
         end if;
         Value := (if Above then C else A);
      end Predict_Steps;

      procedure Read_Intra_Block (Index : Natural; Block : Block_Number; Coded, Predicted : Boolean) is
         use VC1_Tables;
         Step   : constant Positive := Step_Of (Block);
         P      : constant Plane_Number := Plane_Of (Block);
         Raw    : VC1_Texture.Level_Block := [others => 0];
         Levels : MPEG4_Texture.Level_Block;
         Values : Coefficient_Block;
         Result : Difference_Block := [others => 0];
         Above  : Boolean;
         Around : Natural;
         Value  : Integer;
         Set    : constant Event_Set :=
           (if Block < 4
            then (case Luma_Table is
                     when 0 => Low_Motion_Intra, when 1 => High_Motion_Intra, when others => Mid_Rate_Intra)
            else (case Chroma_Table is
                     when 0 => Low_Motion_Inter, when 1 => High_Motion_Inter, when others => Mid_Rate_Inter));
      begin
         --  Differences are coded as in version 9 for coarse quantizers.
         VC1_Texture.Read_DC (S, Header.Second_DC, Block > 3, 8, Value, Valid);
         Predict_Steps (Index, Block, Around, Above);
         Value := MPEG4_Texture.Confined (Value + Around);
         if Header.Mixed_Intra then
            Value := Integer'Max (0, Value);
         end if;
         F.Pool.Edges (Index) (Block).DC := Integer'Max (0, Integer'Min (4_095, Value * Step));
         if Coded and then Valid then
            declare
               Scan : constant Scan_Table :=
                 (if not Predicted then WMV_Tables.Intra_Scan elsif Above then Across_Scan else Down_Scan);
            begin
               VC1_Texture.Read_Levels
                 (S, Set, VC1_Texture.Place_List (Scan), 1, Escape, Raw, Valid);
            end;
         end if;
         Levels := [for I in Levels'Range => MPEG4_Texture.Confined (Raw (I))];
         Levels (0) := Value;
         Predict_AC (F, Index, Block, Predicted, Above, Levels, Everywhere => True);
         MPEG4_Texture.Scale_H263 (Levels, Q, Step, Values);
         if Form = Seven then
            WMV_Samples.Transform_Seven (Values, WMV_Samples.Whole, Result);
         else
            WMV_Samples.Transform_Eight (WMV_Samples.Widened (Values), Result);
         end if;
         Put (Result, Planes (P).all, Place_Of (Index, Block), Stride_Of (P));
      end Read_Intra_Block;

      ------------------------------------------------------------------------------------------------------------
      --  Predicted blocks.

      --  Read a block, or one half of it, and add it to the picture.
      procedure Read_Part (Block : Block_Number; Place : Natural; Part : WMV_Samples.Shape) is
         use VC1_Tables;
         use type WMV_Samples.Shape;
         Raw    : VC1_Texture.Level_Block := [others => 0];
         Values : Coefficient_Block;
         Result : Difference_Block := [others => 0];
         P      : constant Plane_Number := Plane_Of (Block);
         Scan   : constant VC1_Texture.Place_List :=
           (case Part is
               when WMV_Samples.Wide => VC1_Texture.Place_List (WMV_Tables.Wide_Scan),
               when WMV_Samples.Tall => VC1_Texture.Place_List (WMV_Tables.Tall_Scan),
               when others           => VC1_Texture.Place_List (WMV_Tables.Inter_Scan));
      begin
         VC1_Texture.Read_Levels
           (S, (case Luma_Table is
                   when 0 => Low_Motion_Inter, when 1 => High_Motion_Inter, when others => Mid_Rate_Inter),
            Scan, 0, Escape, Raw, Valid);
         if not Valid then
            return;
         end if;
         MPEG4_Texture.Scale_H263
           ([for I in Raw'Range => MPEG4_Texture.Confined (Raw (I))], Q, 0, Values);
         if Form = Eight and then Part = WMV_Samples.Whole then
            WMV_Samples.Transform_Eight (WMV_Samples.Widened (Values), Result);
         else
            WMV_Samples.Transform_Seven (Values, Part, Result);
         end if;
         WMV_Samples.Add_Part
           (Result, (if Part = WMV_Samples.Tall then 4 else 8), (if Part = WMV_Samples.Wide then 4 else 8),
            Planes (P).all, Place, Stride_Of (P));
      end Read_Part;

      procedure Read_Inter_Block (Index : Natural; Block : Block_Number; Split : Division) is
         Own   : constant Division := (if Split = Each_Block then Read_Division (S) else Split);
         Place : constant Natural := Place_Of (Index, Block);
         Which : Natural;
      begin
         if Own = Whole then
            Read_Part (Block, Place, WMV_Samples.Whole);
            return;
         end if;
         --  The second half, both or the first.
         Which := Read_Choice (S);
         if Which > 0 then
            Read_Part (Block, Place, (if Own = Rows_Of_Four then WMV_Samples.Wide else WMV_Samples.Tall));
         end if;
         if Which < 2 and then Valid then
            Read_Part
              (Block, Place + (if Own = Rows_Of_Four then 4 * Stride_Of (Plane_Of (Block)) else 4),
               (if Own = Rows_Of_Four then WMV_Samples.Wide else WMV_Samples.Tall));
         end if;
      end Read_Inter_Block;

      ------------------------------------------------------------------------------------------------------------
      --  Motion.

      --  The prediction of a macroblock's vector, which version 8 may tell.
      function Expected_Vector (Index : Natural) return Vector is
         Guess   : constant Vector := Predicted_Vector (F, Index, 0, [others => Zero], Rules_H263);
         A, B    : Vector;
      begin
         if Form = Eight and then Setup.Vector_Choice and then not Header.Fine_Motion
           and then Index mod Columns > 0 and then Near (F, Index, 0, -1)
         then
            A := States (Index - 1).Vectors (1);
            B := States (Index - Columns).Vectors (2);
            if Integer'Max (abs (A.X - B.X), abs (A.Y - B.Y)) >= 8 then
               return (if Flag (S) then B else A);
            end if;
         end if;
         return Guess;
      end Expected_Vector;

      --  A sum of vector components is brought back into range once.
      function Wrapped (Value : Integer) return Component is
        (if Value <= -64 then Value + 64 elsif Value >= 64 then Value - 64 else Value);

      procedure Read_Vector (Guess : Vector; Item : out Vector) is
         use MS_Tables;
         Symbol : Natural;
         Found  : Vector_Code;
      begin
         Read_Code (S, (if Header.Second_Moves then Second_Vector_Book else First_Vector_Book), Symbol, Valid);
         Found := (if Header.Second_Moves then Second_Vectors (Symbol) else First_Vectors (Symbol));
         if Found.X = 0 and then Found.Y = 0 then
            Found.X := Read (S, 6);
            Found.Y := Read (S, 6);
         end if;
         Item := (Wrapped (Guess.X + Found.X - 32), Wrapped (Guess.Y + Found.Y - 32));
      end Read_Vector;

      --  Predict with the finer positions of version 8: a quarter of a sample to the right if Shifted.
      procedure Predict_Fine (Index : Natural; Movement : Vector; Shifted : Boolean; Result : in out Prediction_Set) is
         Pool   : Store renames F.Pool;
         Source : Plane_Set renames Pool.Pool (F.References (Forward)).Planes;
         Luma   : constant Plane_View :=
           (Stride => Stride_Of (1), Width => Pool.Edge_Width, Height => Pool.Edge_Height, others => <>);
         Chroma : constant Plane_View :=
           (Stride => Stride_Of (2), Width => Pool.Edge_Width / 2, Height => Pool.Edge_Height / 2, others => <>);

         --  Blocks far outside lie next to the picture shown, and have no fractions there.
         procedure Hold (Position : in out Integer; Fraction : in out Natural; Low, High : Integer; Both : Boolean) is
         begin
            if Position >= High or else (Both and then Position <= Low) then
               Fraction := 0;
            end if;
            Position := Integer'Max (Low, Integer'Min (High, Position));
         end Hold;

         X         : Integer := 16 * (Index mod Columns) + Integer (Floor (Integer_64 (Movement.X), 1));
         Y         : Integer := 16 * (Index / Columns) + Integer (Floor (Integer_64 (Movement.Y), 1));
         Quarters  : Natural := 2 * (Movement.X mod 2) + Boolean'Pos (Shifted);
         Half_Down : Natural := Movement.Y mod 2;
      begin
         Hold (X, Quarters, -16, Pool.Width, Both => True);
         Hold (Y, Half_Down, -16, Pool.Height, Both => True);
         WMV_Samples.Fetch_Fine (Source (1).all, Luma, X, Y, Quarters, Half_Down = 1, Result (1));

         X := 8 * (Index mod Columns) + Integer (Floor (Integer_64 (Movement.X), 2));
         Y := 8 * (Index / Columns) + Integer (Floor (Integer_64 (Movement.Y), 2));
         Quarters := Boolean'Pos (Movement.X mod 4 > 0);
         Half_Down := Boolean'Pos (Movement.Y mod 4 > 0);
         Hold (X, Quarters, -8, Pool.Width / 2, Both => False);
         Hold (Y, Half_Down, -8, Pool.Height / 2, Both => False);
         for P in 2 .. 3 loop
            Fetch_Half
              (Source (P).all, Chroma, 2 * X + Quarters, 2 * Y + Half_Down, 8, 8, State.Rounding, Result (P));
         end loop;
      end Predict_Fine;

      procedure Move (Index : Natural; Movement : Vector; Shifted, Skipped : Boolean) is
         Item   : constant Motion := (Vectors => [0 => Movement, others => Zero], others => <>);
         Result : Prediction_Set;
      begin
         if Header.Fine_Motion then
            Predict_Fine (Index, Movement, Shifted, Result);
         else
            Predict
              (F.Pool, F.References (Forward), Index mod Columns, Index / Columns, Item,
               (Rounding => State.Rounding, others => <>), Result);
         end if;
         Write (F.Pool, F.Target, Index mod Columns, Index / Columns, Result);
         Note_Motion (F, Index, Item, Skipped);
      end Move;

      ------------------------------------------------------------------------------------------------------------
      --  Macroblocks.

      --  Luma patterns of intra pictures are predicted from the blocks around.
      procedure Settle_Pattern (Index : Natural; Pattern : in out Natural) is
         Own : Quarter_Flags renames States (Index).Coded;

         function Coded (Right, Down : Integer; B : Quarter) return Boolean is
           ((Index mod Columns) + Right >= 0 and then Index + Right + Down * Columns >= 0
            and then States (Index + Right + Down * Columns).Coded (B));

         Left, Corner, Above : Boolean;
      begin
         for Block in Quarter loop
            case Block is
               when 0 => Left := Coded (-1, 0, 1); Corner := Coded (-1, -1, 3); Above := Coded (0, -1, 2);
               when 1 => Left := Own (0); Corner := Coded (0, -1, 2); Above := Coded (0, -1, 3);
               when 2 => Left := Coded (-1, 0, 3); Corner := Coded (-1, 0, 1); Above := Own (0);
               when 3 => Left := Own (2); Corner := Own (0); Above := Own (1);
            end case;
            Own (Block) := Is_Set (Pattern, Block) xor (if Corner = Above then Left else Above);
         end loop;
         Pattern := Pattern mod 4;
         for Block in Quarter loop
            if Own (Block) then
               Pattern := Pattern + 2 ** (5 - Block);
            end if;
         end loop;
      end Settle_Pattern;

      procedure Choose_Tables (Pattern : Natural) is
      begin
         if Header.Local_Tables and then Pattern > 0 then
            Luma_Table := Read_Choice (S);
            Chroma_Table := Luma_Table;
         end if;
      end Choose_Tables;

      procedure Read_Macroblock (Index : Natural) is
         use MS_Tables;
         Symbol    : Natural;
         Pattern   : Natural;
         Predicted : Boolean;
         Item      : Vector;
         Guess     : Vector;
         Shifted   : Boolean := False;
         Split     : Division := Header.Split;
      begin
         if not Header.Intra
           and then (if Form = Eight then States (Index).Skipped else Header.Skips > 0 and then Flag (S))
         then
            Move (Index, Zero, Shifted => False, Skipped => True);
            return;
         end if;
         if Header.Intra then
            Read_Code (S, Intra_Pattern_Book, Symbol, Valid);
            Pattern := Symbol;
         else
            if Form = Eight then
               Read_Code (S, Pattern_Books (Header.Pattern_Table), Symbol, Valid);
            else
               Read_Code (S, Inter_Pattern_Book, Symbol, Valid);
            end if;
            Pattern := Symbol mod 64;
         end if;
         if not Valid then
            return;
         elsif Header.Intra or else Symbol < 64 then
            Note_Intra (F, Index);
            if Header.Intra then
               Settle_Pattern (Index, Pattern);
            end if;
            Predicted := Flag (S);
            if Header.Mixed_Intra then
               --  0, 10, 110 or 111.
               Direction := (if not Flag (S) then From_Left elsif not Flag (S) then Luma_Above
                             elsif not Flag (S) then Chroma_Above else From_Above);
            end if;
            Choose_Tables (Pattern);
            for Block in Block_Number loop
               exit when not Valid;
               Read_Intra_Block (Index, Block, Is_Set (Pattern, Block), Predicted);
            end loop;
         else
            if Form = Seven then
               Choose_Tables (Pattern);
               Guess := Expected_Vector (Index);
            else
               Guess := Expected_Vector (Index);
               Choose_Tables (Pattern);
               if Header.Local_Split and then Pattern > 0 then
                  Split := (if Flag (S) then Each_Block else Read_Division (S));
               end if;
            end if;
            Read_Vector (Guess, Item);
            Shifted := Header.Fine_Motion and then (Item.X mod 2 = 1 or else Item.Y mod 2 = 1) and then Flag (S);
            Move (Index, Item, Shifted, Skipped => False);
            for Block in Block_Number loop
               exit when not Valid;
               if Is_Set (Pattern, Block) then
                  Read_Inter_Block (Index, Block, Split);
               end if;
            end loop;
         end if;
      end Read_Macroblock;

      Index : Natural := 0;
   begin
      Status := Ok;
      F.Quantizer := Q;
      Work_Budget.Charge (Env.Work, Natural_64 (Total (F.Pool)) * 384, Status);
      if Status /= Ok then
         return;
      end if;
      if Header.Second_Intra then
         WMV_Intra.Decode
           (S, Planes (1).all, Planes (2).all, Planes (3).all, Columns, F.Pool.Rows, 2 * Q,
            (if Q mod 2 = 1 then Q else Q - 1), Setup.Smooth, Valid);
      else
         while Index < Total (F.Pool) and then Valid loop
            if Index > 0 and then State.Slice_Rows > 0 and then Index mod (Columns * State.Slice_Rows) = 0 then
               F.Segment := F.Segment + 1;
            end if;
            Read_Macroblock (Index);
            Index := Index + 1;
            Valid := Valid and then not S.Overrun;
         end loop;
         if Setup.Smooth and then Valid then
            H263_Pictures.Filter_Picture (F, Fine_Chroma => False);
         end if;
      end if;
      if not Valid then
         Videolib.Diagnostics.Add
           (Env.Diagnostics, Videolib.Diagnostics.Codec_Bad_Bitstream,
            Detail => "Windows Media Video: damaged at macroblock" & Natural'Image (Natural'Max (Index, 1) - 1));
         Status := Malformed;
      end if;
   end Decode;

end Videolib.Internal.Codecs.WMV_Pictures;
