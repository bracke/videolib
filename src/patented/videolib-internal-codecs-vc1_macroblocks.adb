with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs.MPEG4_Tables;
with Videolib.Internal.Codecs.MS_Tables;

package body Videolib.Internal.Codecs.VC1_Macroblocks is

   use MPEG4_Bits;
   use MPEG4_Samples;
   use VC1_Tables;
   use VC1_Texture;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Buffers.Byte_Array_Access;

   procedure Start_Slice (F : in out Picture_State; Number : Positive; Row : Natural) is
   begin
      F.Slice := Number;
      F.First_Row := Row;
      F.Escape :=
        (Conservative => F.Coding.Quantizer <= 7 or else F.Coding.Scope /= No_Change, others => <>);
   end Start_Slice;

   procedure Read_Plane_Flag
     (S : in out MPEG4_Bits.Bit_Source; F : Picture_State; Which : Plane_Use; Index : Natural; Value : out Boolean)
   is
      P : Bitplane renames F.Planes (Which);
   begin
      if P.Raw then
         Value := Flag (S);
      else
         Value := P.Bits /= null and then P.Bits (P.Bits'First + Byte_Offset (Index)) /= 0;
      end if;
   end Read_Plane_Flag;

   procedure Read_Quantizer
     (S : in out MPEG4_Bits.Bit_Source; F : in out Picture_State; Column, Row : Natural; Valid : in out Boolean)
   is
      C     : Coding_Header renames F.Coding;
      Value : Natural := C.Quantizer;
      --  The half step belongs to the picture's quantizer only, even where the other one has the same number.
      Other : Boolean := C.Scope = By_Value;
   begin
      case C.Scope is
         when No_Change =>
            null;
         when At_Edges =>
            if (C.Edges (Left) and then Column = 0)
              or else (C.Edges (Top) and then Row = 0)
              or else (C.Edges (Right) and then Column = F.Pool.Columns - 1)
              or else (C.Edges (Bottom) and then Row = F.Into.Rows - 1)
            then
               Other := True;
            end if;
         when By_Flag =>
            Other := Flag (S);
         when By_Value =>
            Value := Read (S, 3);
            Value := (if Value = 7 then Read (S, 5) else C.Quantizer + Value);
      end case;
      if Other and then C.Scope /= By_Value then
         Value := C.Other_Quantizer;
      end if;
      if Value not in 1 .. 31 then
         Valid := False;
         Value := 1;
      end if;
      F.Pool.States (Index_Of (F, Column, Row)).Quantizer := Value;
      F.Pool.States (Index_Of (F, Column, Row)).Half := C.Half and then not Other;
   end Read_Quantizer;

   function Set_Of (Index : Natural; Quantizer_Index : Natural; Intra : Boolean) return VC1_Tables.Event_Set is
     (case Index is
         when 0 =>
           (if Quantizer_Index <= 8 then (if Intra then High_Rate_Intra else High_Rate_Inter)
            elsif Intra then Low_Motion_Intra else Low_Motion_Inter),
         when 1      => (if Intra then High_Motion_Intra else High_Motion_Inter),
         when others => (if Intra then Mid_Rate_Intra else Mid_Rate_Inter));

   function Scaling_Of (F : Picture_State; M : Macroblock_State) return Scaling is
     (Double => 2 * M.Quantizer + (if M.Half then 1 else 0),
      Offset => (if F.Coding.Uniform then 0 else M.Quantizer));

   ---------------------------------------------------------------------------------------------------------------
   --  Intra blocks.

   --  A neighbour of a block: macroblock Index (which must be there) and its block.
   type Neighbour is record
      There : Boolean := False;
      Index : Natural := 0;
      Block : Block_Number := 0;
   end record;

   --  The block Right columns and Down rows from a block, if it is in the same slice and intra.
   function Near
     (F : Picture_State; Column, Row : Natural; Block : Block_Number; Right, Down : Integer) return Neighbour
   is
      Side  : constant Positive := (if Block < 4 then 2 else 1);
      X     : constant Integer := Side * Column + (if Block < 4 then Block mod 2 else 0) + Right;
      Y     : constant Integer := Side * Row + (if Block < 4 then Block / 2 else 0) + Down;
      Index : Natural;
      Other : Block_Number;
   begin
      if X < 0 or else Y < Side * F.First_Row then
         return (others => <>);
      end if;
      Index := Index_Of (F, X / Side, Y / Side);
      Other := (if Block < 4 then 2 * (Y mod 2) + X mod 2 else Block);
      return (There => F.Pool.States (Index).Slice = F.Slice and then F.Pool.States (Index).Blocks (Other).Intra,
              Index => Index,
              Block => Other);
   end Near;

   procedure Look_Around
     (F : Picture_State; Column, Row : Natural; Block : Block_Number; Any : out Boolean; Above : out Boolean;
      DC : out VC1_Texture.Level)
   is
      M : Macroblock_State renames F.Pool.States (Index_Of (F, Column, Row));
      A : constant Neighbour := Near (F, Column, Row, Block, 0, -1);
      B : constant Neighbour := Near (F, Column, Row, Block, -1, -1);
      C : constant Neighbour := Near (F, Column, Row, Block, -1, 0);

      --  In the intra pictures of the simple and the main profile a block outside stands for medium grey.
      Default : constant Level :=
        (if F.Stream.Profile = Advanced or else F.Coding.Kind not in Intra | Intra_Bidirectional
           or else F.Smoothing
         then 0
         else (1_024 + DC_Step (M.Quantizer) / 2) / DC_Step (M.Quantizer));

      function Value (N : Neighbour) return Level is
        (if N.There
         then Rescaled (F.Pool.States (N.Index).Blocks (N.Block).DC,
                        DC_Step (F.Pool.States (N.Index).Quantizer), DC_Step (M.Quantizer))
         else Default);
   begin
      Any := A.There or else C.There;
      if A.There and then C.There then
         Above := abs (Value (B) - Value (A)) > abs (Value (B) - Value (C));
      elsif Any then
         Above := A.There;
      else
         Above := False;
      end if;
      if Default /= 0 then
         Above := abs (Value (B) - Value (A)) > abs (Value (B) - Value (C));
      end if;
      DC := (if Above then Value (A) else Value (C));
   end Look_Around;

   --  The scans as places in an 8 x 8 block.
   subtype Whole_Places is Place_List (0 .. 63);
   function Places (Scan : MPEG4_Tables.Scan_Table) return Whole_Places is [for K in 0 .. 63 => Scan (K)];

   Normal_Places     : constant Whole_Places := Places (Intra_Scan);
   Horizontal_Places : constant Whole_Places := Places (Intra_Horizontal_Scan);
   Vertical_Places   : constant Whole_Places := Places (Intra_Vertical_Scan);
   Inter_Places      : constant Whole_Places := Places (Inter_Scan);
   Interlaced_Places : constant Whole_Places := Places (Interlaced_Scan);

   subtype Half_Places is Place_List (0 .. 31);
   function Wide (Scan : Half_Scan) return Half_Places is [for K in 0 .. 31 => Scan (K)];
   function Tall (Scan : Half_Scan) return Half_Places is [for K in 0 .. 31 => 8 * (Scan (K) / 4) + Scan (K) mod 4];
   subtype Quarter_Places is Place_List (0 .. 15);
   function Small (Scan : Quarter_Scan) return Quarter_Places is
     [for K in 0 .. 15 => 8 * (Scan (K) / 4) + Scan (K) mod 4];

   type Half_Set is record
      Wide, Tall : Half_Places;
      Small      : Quarter_Places;
   end record;
   Main_Parts       : constant Half_Set := (Wide (Wide_Scan), Tall (Tall_Scan), Small (Small_Scan));
   Advanced_Parts   : constant Half_Set := (Wide (Advanced_Wide_Scan), Tall (Advanced_Tall_Scan), Small (Small_Scan));
   Interlaced_Parts : constant Half_Set :=
     (Wide (Interlaced_Wide_Scan), Tall (Interlaced_Tall_Scan), Small (Interlaced_Small_Scan));

   procedure Decode_Intra
     (S           : in out MPEG4_Bits.Bit_Source;
      F           : in out Picture_State;
      Column, Row : Natural;
      Block       : Block_Number;
      Predict     : Boolean;
      Has_Levels  : Boolean;
      Interleaved : Boolean;
      Valid       : in out Boolean)
   is
      M         : Macroblock_State renames F.Pool.States (Index_Of (F, Column, Row));
      By        : constant Scaling := Scaling_Of (F, M);
      Is_Intra  : constant Boolean := F.Coding.Kind in Intra | Intra_Bidirectional;
      Any       : Boolean;
      Above     : Boolean;
      DC        : Level;
      Added     : Level;
      Levels    : Level_Block := [others => 0];
      Values    : Coefficient_Block;
      From      : Neighbour;

      function Cut (Value : Integer) return Level is
        (Integer'Max (Level'First, Integer'Min (Level'Last, Value)));
   begin
      Look_Around (F, Column, Row, Block, Any, Above, DC);
      Read_DC (S, F.Coding.Other_DC_Table, Block >= 4, M.Quantizer, Added, Valid);
      if not Valid then
         return;
      end if;
      DC := Cut (DC + Added);
      if Has_Levels then
         declare
            Set : constant Event_Set :=
              Set_Of ((if Block < 4 then F.Coding.Intra_Set else F.Coding.Inter_Set), F.Coding.Quantizer_Index,
                      Block < 4);
         begin
            Read_Levels
              (S, Set,
               (if F.Frame.Mode = Interlaced_Frame and then not (Predict and then Any) then Interlaced_Places
                elsif F.Frame.Mode = Interlaced_Fields and then not Is_Intra then Interlaced_Places
                elsif F.Frame.Mode = Progressive and then not Is_Intra then Inter_Places
                elsif not Predict then Normal_Places
                elsif Above then Horizontal_Places
                else Vertical_Places),
               1, F.Escape, Levels, Valid);
            if not Valid then
               return;
            end if;
         end;
      end if;
      if Predict then
         From := (if Above then Near (F, Column, Row, Block, 0, -1) else Near (F, Column, Row, Block, -1, 0));
         if From.There then
            declare
               O   : Macroblock_State renames F.Pool.States (From.Index);
               B   : Block_State renames O.Blocks (From.Block);
               Old : constant Positive := Scaling_Of (F, O).Double;
            begin
               for K in Edge_Place loop
                  if Above then
                     Levels (K) := Cut (Levels (K) + Rescaled (B.Top (K), Old - 1, By.Double - 1));
                  else
                     Levels (8 * K) := Cut (Levels (8 * K) + Rescaled (B.Left (K), Old - 1, By.Double - 1));
                  end if;
               end loop;
            end;
         end if;
      end if;
      Scale (Levels, By, True, Values);
      Values (0) := Clipped (DC * DC_Step (M.Quantizer));
      declare
         B : Block_State renames M.Blocks (Block);
      begin
         B.Intra := True;
         B.Coded := [others => True];
         B.Split := Undivided;
         B.Movement := Zero;
         B.DC := DC;
         for K in Edge_Place loop
            B.Top (K) := Levels (K);
            B.Left (K) := Levels (8 * K);
         end loop;
      end;
      Put_Block (F.Pool, F.Into, Column, Row, Block, Values, M.Smooth, F.Bias, Interleaved);
   end Decode_Intra;

   ---------------------------------------------------------------------------------------------------------------
   --  Inter blocks.

   --  Which of the tables for transform types holds.
   function Rate_Of (F : Picture_State) return Choice_Of_Three is
     (if F.Coding.Quantizer < 5 then 0 elsif F.Coding.Quantizer < 13 then 1 else 2);

   --  A transform type as VC1_Tables numbers them. Patterns: both parts, the first, the second.
   procedure Take (Symbol : Natural; Kind : in out Transform_State)
     with Pre => Symbol <= 7;

   procedure Take (Symbol : Natural; Kind : in out Transform_State) is
      Part  : constant Natural := (if Symbol >= 2 then (Symbol - 2) mod 3 else 0);
      One   : constant Boolean := Part in 0 | 1;
      Other : constant Boolean := Part in 0 | 2;
   begin
      Kind.Has_Parts := Symbol >= 2;
      case Symbol is
         when 0 =>
            Kind.Split := Undivided;
            Kind.Coded := [others => True];
         when 1 =>
            Kind.Split := Four_Parts;
            Kind.Coded := [others => True];
         when 2 .. 4 =>
            Kind.Split := Two_Rows;
            Kind.Coded := [One, One, Other, Other];
         when others =>
            Kind.Split := Two_Columns;
            Kind.Coded := [One, Other, One, Other];
      end case;
   end Take;

   procedure Read_Transform
     (S : in out MPEG4_Bits.Bit_Source; F : Picture_State; Kind : out Transform_State; Valid : in out Boolean)
   is
      Symbol : Natural;
   begin
      Kind := (others => <>);
      if F.Coding.Transform_Fixed then
         Kind.Split := Division'Val (F.Coding.Transform);
      else
         MS_Tables.Read_Code (S, Macroblock_Transform_Books (Rate_Of (F)), Symbol, Valid);
         if Valid then
            Kind.Per_Block := Symbol < 8;
            Take (Symbol mod 8, Kind);
         end if;
      end if;
   end Read_Transform;

   procedure Read_Parts
     (S : in out MPEG4_Bits.Bit_Source; F : Picture_State; Kind : in out Transform_State; Valid : in out Boolean)
   is
      Symbol     : Natural;
      One, Other : Boolean;
   begin
      if Kind.Split = Four_Parts then
         MS_Tables.Read_Code (S, Part_Pattern_Books (Rate_Of (F)), Symbol, Valid);
         if Valid then
            Kind.Coded := [for K in Quarter => (Symbol + 1) / 2 ** (3 - K) mod 2 = 1];
         end if;
      else
         --  Table 68: 0 both, 10 the second, 11 the first.
         if not Flag (S) then
            One := True;
            Other := True;
         else
            One := Flag (S);
            Other := not One;
         end if;
         Kind.Coded := (if Kind.Split = Two_Rows then [One, One, Other, Other] else [One, Other, One, Other]);
      end if;
   end Read_Parts;

   procedure Decode_Inter
     (S           : in out MPEG4_Bits.Bit_Source;
      F           : in out Picture_State;
      Column, Row : Natural;
      Block       : Block_Number;
      Kind        : in out Transform_State;
      Interleaved : Boolean;
      Valid       : in out Boolean)
   is
      M      : Macroblock_State renames F.Pool.States (Index_Of (F, Column, Row));
      Set    : constant Event_Set := Set_Of (F.Coding.Inter_Set, F.Coding.Quantizer_Index, False);
      Parts  : Half_Set renames
        Half_Set'(if F.Frame.Mode /= Progressive then Interlaced_Parts
                  elsif F.Stream.Profile = Advanced then Advanced_Parts
                  else Main_Parts);
      Symbol : Natural;
      Levels : Level_Block := [others => 0];
      Values : Coefficient_Block;

      --  Read a part whose first place is First.
      procedure Read_Part (Scan : Place_List; First : Natural) is
      begin
         Read_Levels (S, Set, [for K in Scan'Range => Scan (K) + First], 0, F.Escape, Levels, Valid);
      end Read_Part;
   begin
      if Kind.Per_Block and then not Kind.First then
         MS_Tables.Read_Code (S, Block_Transform_Books (Rate_Of (F)), Symbol, Valid);
         if not Valid then
            return;
         end if;
         Take (Symbol, Kind);
      end if;
      if Kind.Split = Four_Parts
        or else (Kind.Split /= Undivided
                 and then (F.Coding.Transform_Fixed or else (not Kind.Per_Block and then not Kind.First)
                           or else (F.Stream.First_Version and then not Kind.First)))
      then
         Read_Parts (S, F, Kind, Valid);
      end if;
      Kind.First := False;
      if not Valid then
         return;
      end if;
      case Kind.Split is
         when Undivided =>
            Read_Levels (S, Set, (if F.Frame.Mode = Progressive then Inter_Places else Interlaced_Places), 0,
                         F.Escape, Levels, Valid);
         when Two_Rows =>
            for K in 0 .. 1 loop
               if Kind.Coded (2 * K) and then Valid then
                  Read_Part (Parts.Wide, 32 * K);
               end if;
            end loop;
         when Two_Columns =>
            for K in 0 .. 1 loop
               if Kind.Coded (K) and then Valid then
                  Read_Part (Parts.Tall, 4 * K);
               end if;
            end loop;
         when Four_Parts =>
            for K in Quarter loop
               if Kind.Coded (K) and then Valid then
                  Read_Part (Parts.Small, 32 * (K / 2) + 4 * (K mod 2));
               end if;
            end loop;
      end case;
      if not Valid then
         return;
      end if;
      Scale (Levels, Scaling_Of (F, M), False, Values);
      M.Blocks (Block).Split := Kind.Split;
      M.Blocks (Block).Coded := (if Kind.Split = Undivided then [others => True] else Kind.Coded);
      Add_Block (F.Pool, F.Into, Column, Row, Block, Kind.Split, Kind.Coded, Values, Interleaved);
   end Decode_Inter;

   procedure Decode_Blocks
     (S           : in out MPEG4_Bits.Bit_Source;
      F           : in out Picture_State;
      Column, Row : Natural;
      Levels      : Coded_Blocks;
      Predict     : Boolean;
      Interleaved : Boolean;
      Valid       : in out Boolean)
   is
      M    : Macroblock_State renames F.Pool.States (Index_Of (F, Column, Row));
      Kind : Transform_State;
   begin
      if (for some B in Block_Number => Levels (B) and then not M.Blocks (B).Intra) then
         Read_Transform (S, F, Kind, Valid);
      end if;
      for B in Block_Number loop
         exit when not Valid;
         if M.Blocks (B).Intra then
            Decode_Intra (S, F, Column, Row, B, Predict, Levels (B), Interleaved, Valid);
         elsif Levels (B) then
            Decode_Inter (S, F, Column, Row, B, Kind, Interleaved, Valid);
         end if;
      end loop;
   end Decode_Blocks;

   procedure Start_Macroblock (F : in out Picture_State; Index : Natural) is
   begin
      F.Pool.States (Index) := (Slice => F.Slice, Quantizer => F.Coding.Quantizer, Half => F.Coding.Half, others => <>);
   end Start_Macroblock;

   function Factor_Of (F : Picture_State) return Natural is
      type Reciprocals is array (Positive range 1 .. 8) of Positive;
      Inverse : constant Reciprocals := [256, 128, 85, 64, 51, 43, 37, 32];
   begin
      return F.Frame.Fraction_Top * Inverse (F.Frame.Fraction_Bottom);
   end Factor_Of;

   function Scaled (F : Picture_State; Value : Vector; By : Integer) return Vector is
      function Down (Item : Integer; Count : Positive) return Integer is
        ((Item - Item mod 2 ** Count) / 2 ** Count);

      function Part (Item : Component) return Component is
        (if F.Coding.Vectors in One_Half | One_Half_Bilinear then 2 * Down (Item * By + 255, 9)
         else Down (Item * By + 128, 8));
   begin
      return (Part (Value.X), Part (Value.Y));
   end Scaled;

   function Median (A, B, C, D : Component) return Component is
      Low  : constant Component := Component'Min (Component'Min (A, B), Component'Min (C, D));
      High : constant Component := Component'Max (Component'Max (A, B), Component'Max (C, D));
   begin
      return (A + B + C + D - Low - High) / 2;
   end Median;

end Videolib.Internal.Codecs.VC1_Macroblocks;
