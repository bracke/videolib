with Ada.Numerics.Long_Elementary_Functions;
with Ada.Unchecked_Conversion;

package body Videolib.Internal.Tone_Curves is

   use Videolib.Colour;
   use Ada.Numerics.Long_Elementary_Functions;

   --  The peak of HLG content in cd/m2 and its system gamma there (BT.2100 table 5).
   HLG_Peak  : constant := 1_000.0;
   HLG_Gamma : constant := 1.2;

   --  The scene luminance weights of HLG's OOTF (BT.2020), in ten-thousandths.
   Weight_R : constant := 2_627;
   Weight_G : constant := 6_780;
   Weight_B : constant := 593;

   ---------------------------------------------------------------------------------------------------------------
   --  Transfers.

   M1 : constant := 2_610.0 / 16_384.0;
   M2 : constant := 2_523.0 / 32.0;
   C1 : constant := 3_424.0 / 4_096.0;
   C2 : constant := 2_413.0 / 128.0;
   C3 : constant := 2_392.0 / 128.0;

   --  The light of a PQ value, in cd/m2.
   function PQ_Light (Value : Long_Float) return Long_Float is
      P : constant Long_Float := (if Value <= 0.0 then 0.0 else Value ** (1.0 / M2));
      N : constant Long_Float := Long_Float'Max (P - C1, 0.0);
   begin
      return (if N = 0.0 then 0.0 else 10_000.0 * (N / (C2 - C3 * P)) ** (1.0 / M1));
   end PQ_Light;

   --  The PQ value of a light in cd/m2.
   function PQ_Value (Light : Long_Float) return Long_Float is
      P : constant Long_Float := (if Light <= 0.0 then 0.0 else (Light / 10_000.0) ** M1);
   begin
      return ((C1 + C2 * P) / (1.0 + C3 * P)) ** M2;
   end PQ_Value;

   --  The scene light of an HLG value, 0 .. 1.
   function HLG_Scene (Value : Long_Float) return Long_Float is
      A : constant := 0.178_832_77;
      B : constant := 1.0 - 4.0 * A;
      C : constant := 0.559_910_73;
   begin
      return (if Value <= 0.5 then Value * Value / 3.0 else (Exp ((Value - C) / A) + B) / 12.0);
   end HLG_Scene;

   --  The linear light of an sRGB value, 0 .. 1.
   function SRGB_Light (Value : Long_Float) return Long_Float is
     (if Value <= 0.040_45 then Value / 12.92 else ((Value + 0.055) / 1.055) ** 2.4);

   ---------------------------------------------------------------------------------------------------------------
   --  Primaries.

   type Wide_Matrix is array (1 .. 3, 1 .. 3) of Long_Float;

   type Gamut is record
      XR, YR, XG, YG, XB, YB, XW, YW : Long_Float;
   end record;

   --  The chromaticities of H.273 table 2.
   function Gamut_Of (Primaries : Colour_Primaries) return Gamut is
     (case Primaries is
         when BT470M_Primaries     => (0.67, 0.33, 0.21, 0.71, 0.14, 0.08, 0.310, 0.316),
         when BT470BG_Primaries    => (0.64, 0.33, 0.29, 0.60, 0.15, 0.06, 0.3127, 0.3290),
         when SMPTE170M_Primaries | SMPTE240M_Primaries =>
           (0.630, 0.340, 0.310, 0.595, 0.155, 0.070, 0.3127, 0.3290),
         when Film_Primaries       => (0.681, 0.319, 0.243, 0.692, 0.145, 0.049, 0.310, 0.316),
         when BT2020_Primaries     => (0.708, 0.292, 0.170, 0.797, 0.131, 0.046, 0.3127, 0.3290),
         when DCI_P3_Primaries     => (0.680, 0.320, 0.265, 0.690, 0.150, 0.060, 0.314, 0.351),
         when Display_P3_Primaries => (0.680, 0.320, 0.265, 0.690, 0.150, 0.060, 0.3127, 0.3290),
         when EBU3213_Primaries    => (0.630, 0.340, 0.295, 0.605, 0.155, 0.077, 0.3127, 0.3290),
         when others               => (0.640, 0.330, 0.300, 0.600, 0.150, 0.060, 0.3127, 0.3290));

   function Converts (Primaries : Colour_Primaries) return Boolean is
     (Primaries not in Unknown_Primaries | XYZ_Primaries | Other_Primaries);

   function Inverse (M : Wide_Matrix) return Wide_Matrix is
      --  The cofactor of row I and column J, by cyclic indices.
      function Cofactor (I, J : Positive) return Long_Float is
        (M (I mod 3 + 1, J mod 3 + 1) * M ((I + 1) mod 3 + 1, (J + 1) mod 3 + 1)
         - M (I mod 3 + 1, (J + 1) mod 3 + 1) * M ((I + 1) mod 3 + 1, J mod 3 + 1));

      Determinant : constant Long_Float :=
        M (1, 1) * Cofactor (1, 1) + M (1, 2) * Cofactor (1, 2) + M (1, 3) * Cofactor (1, 3);
   begin
      return [for I in 1 .. 3 => [for J in 1 .. 3 => Cofactor (I => J, J => I) / Determinant]];
   end Inverse;

   function Product (A, B : Wide_Matrix) return Wide_Matrix is
     ([for I in 1 .. 3 => [for J in 1 .. 3 => A (I, 1) * B (1, J) + A (I, 2) * B (2, J) + A (I, 3) * B (3, J)]]);

   --  RGB to CIE XYZ, white having luminance 1.
   function To_XYZ (G : Gamut) return Wide_Matrix is
      P : constant Wide_Matrix :=
        [[G.XR, G.XG, G.XB], [G.YR, G.YG, G.YB], [1.0 - G.XR - G.YR, 1.0 - G.XG - G.YG, 1.0 - G.XB - G.YB]];
      I : constant Wide_Matrix := Inverse (P);
      W : constant array (1 .. 3) of Long_Float := [G.XW / G.YW, 1.0, (1.0 - G.XW - G.YW) / G.YW];
      S : constant array (1 .. 3) of Long_Float :=
        [for K in 1 .. 3 => I (K, 1) * W (1) + I (K, 2) * W (2) + I (K, 3) * W (3)];
   begin
      return [for R in 1 .. 3 => [for C in 1 .. 3 => P (R, C) * S (C)]];
   end To_XYZ;

   --  From Primaries to BT.709, each row scaled so that white stays white.
   function Conversion_To_709 (Primaries : Colour_Primaries) return Matrix is
      M : constant Wide_Matrix :=
        Product (Inverse (To_XYZ (Gamut_Of (BT709_Primaries))), To_XYZ (Gamut_Of (Primaries)));
   begin
      return [for I in 1 .. 3 =>
                [for J in 1 .. 3 =>
                   Integer_64 (M (I, J) / (M (I, 1) + M (I, 2) + M (I, 3)) * 2.0 ** Matrix_Bits)]];
   end Conversion_To_709;

   ---------------------------------------------------------------------------------------------------------------
   --  The curve.

   function Peak_Of
     (Transfer : Videolib.Colour.Transfer_Characteristics; Light : Videolib.Colour.Light_Metadata) return Float
   is
      Signalled : constant Float :=
        (if Transfer = HLG_Transfer then HLG_Peak
         elsif Light.Content.Known and then Light.Content.Maximum_Content > 0
         then Float (Light.Content.Maximum_Content)
         elsif Light.Mastering.Known and then Light.Mastering.Maximum > 0
         then Float (Light.Mastering.Maximum) / 10_000.0
         else 1_000.0);
   begin
      return Float'Max (Reference_White, Float'Min (Signalled, 10_000.0));
   end Peak_Of;

   --  T (Light) for content up to Peak, both in cd/m2 (BT.2390 5.4.1 with no black lift).
   function Compressed (Light, Peak : Long_Float) return Long_Float is
      Source : constant Long_Float := PQ_Value (Peak);
      Limit  : constant Long_Float := PQ_Value (Reference_White) / Source;
      Knee   : constant Long_Float := 1.5 * Limit - 0.5;
      E      : constant Long_Float := PQ_Value (Light) / Source;
      T      : Long_Float;
   begin
      if Light >= Peak then
         return Reference_White;
      elsif E < Knee then
         return Light;
      end if;
      T := (E - Knee) / (1.0 - Knee);
      return PQ_Light
        (Source * ((2.0 * T ** 3 - 3.0 * T ** 2 + 1.0) * Knee + (T ** 3 - 2.0 * T ** 2 + T) * (1.0 - Knee)
                   + (3.0 * T ** 2 - 2.0 * T ** 3) * Limit));
   end Compressed;

   ---------------------------------------------------------------------------------------------------------------
   --  Tables.

   --  The light at an index of a gain table.
   function Light_At (Index : Unsigned_32) return Long_Float is
     ((1.0 + Long_Float (Index mod 128) / 128.0) * 2.0 ** Natural (Index / 128));

   --  The tables that every curve shares, computed when the first one is prepared.
   Shared_Tables : aliased Constant_Tables;

   protected Shared is
      procedure Get (Item : out Constants_Access);
   private
      Ready : Boolean := False;
   end Shared;

   protected body Shared is
      procedure Get (Item : out Constants_Access) is
         Light : Long_Float;
         Level : Natural := 0;
         --  The light where the output passes from Level to Level + 1.
         Next  : Long_Float;
      begin
         if not Ready then
            for C in Linear_Table'Range loop
               Light := Long_Float (C) / Long_Float (Highest_Code);
               Shared_Tables.PQ (C) := Integer_64 (PQ_Light (Light) / Reference_White * 2.0 ** Light_Bits);
               Shared_Tables.HLG (C) := Integer_64 (HLG_Scene (Light) * 2.0 ** Light_Bits);
            end loop;
            for I in Gain_Table'Range loop
               Shared_Tables.OOTF (I) :=
                 Integer_64 (HLG_Peak / Reference_White
                             * (Light_At (I) / 2.0 ** Light_Bits) ** (HLG_Gamma - 1.0) * 2.0 ** Gain_Bits);
            end loop;
            Next := SRGB_Light (0.5 / 255.0);
            for I in Output_Table'Range loop
               while Level < 255 and then Long_Float (I) / 65_536.0 >= Next loop
                  Level := Level + 1;
                  Next := SRGB_Light ((Long_Float (Level) + 0.5) / 255.0);
               end loop;
               Shared_Tables.Output (I) := Byte (Level);
            end loop;
            Ready := True;
         end if;
         Item := Shared_Tables'Access;
      end Get;
   end Shared;

   procedure Prepare
     (Item      : in out Curve;
      Transfer  : Videolib.Colour.Transfer_Characteristics;
      Primaries : Videolib.Colour.Colour_Primaries;
      Peak      : Float) is
   begin
      Shared.Get (Item.Shared);
      Item.Is_HLG := Transfer = HLG_Transfer;
      Item.To_709 := Conversion_To_709 (if Converts (Primaries) then Primaries else BT709_Primaries);
      for I in Item.Gain'Range loop
         declare
            Light : constant Long_Float := Light_At (I) * Reference_White / 2.0 ** Light_Bits;
         begin
            --  Dark light is far below any knee.
            Item.Gain (I) :=
              (if Light < 1.0 then 2 ** Gain_Bits
               else Integer_64 (Compressed (Light, Long_Float (Peak)) / Light * 2.0 ** Gain_Bits));
         end;
      end loop;
   end Prepare;

   function Bits_Of is new Ada.Unchecked_Conversion (IEEE_Float_32, Unsigned_32);

   --  The gain at a light value, 0 .. 2 ** 27 - 1.
   function Look_Up (Table : Gain_Table; Light : Integer_64) return Integer_64 is
      Bits  : constant Unsigned_32 :=
        Bits_Of (IEEE_Float_32 (Integer_32 (Integer_64'Max (1, Light)))) - Bits_Of (1.0);
      First : constant Unsigned_32 := Shift_Right (Bits, Part_Bits);
      Part  : constant Integer_64 := Integer_64 (Bits and (2 ** Part_Bits - 1));
   begin
      return Table (First) + (Table (First + 1) - Table (First)) * Part / 2 ** Part_Bits;
   end Look_Up;
   pragma Inline (Look_Up);

   --  The index of the output table for scaled light.
   function Index_Of (Light, Gain : Integer_64) return Unsigned_16 is
     (Unsigned_16 (Integer_64'Min
        (65_535, (Light * Gain + 2 ** (Gain_Bits + Light_Bits - 17)) / 2 ** (Gain_Bits + Light_Bits - 16))))
     with Inline;

   procedure Map (Item : Curve; Red, Green, Blue : Videolib.Colour.Value_Row; Pixels : out Byte_Array) is
      use type Ada.Streams.Stream_Element_Offset;
      Tables : Constant_Tables renames Item.Shared.all;
      M      : constant Matrix := Item.To_709;
      To     : Byte_Offset := Pixels'First;
   begin
      for X in Red'Range loop
         declare
            In_R : constant Unsigned_16 := Unsigned_16 (Red (X));
            In_G : constant Unsigned_16 := Unsigned_16 (Green (X));
            In_B : constant Unsigned_16 := Unsigned_16 (Blue (X));
            LR   : constant Integer_64 := (if Item.Is_HLG then Tables.HLG (In_R) else Tables.PQ (In_R));
            LG   : constant Integer_64 := (if Item.Is_HLG then Tables.HLG (In_G) else Tables.PQ (In_G));
            LB   : constant Integer_64 := (if Item.Is_HLG then Tables.HLG (In_B) else Tables.PQ (In_B));
            NR   : Integer_64 := Integer_64'Max (0, M (1, 1) * LR + M (1, 2) * LG + M (1, 3) * LB);
            NG   : Integer_64 := Integer_64'Max (0, M (2, 1) * LR + M (2, 2) * LG + M (2, 3) * LB);
            NB   : Integer_64 := Integer_64'Max (0, M (3, 1) * LR + M (3, 2) * LG + M (3, 3) * LB);
            Gain : Integer_64;
         begin
            if Item.Is_HLG then
               Gain := Look_Up (Tables.OOTF, (Weight_R * LR + Weight_G * LG + Weight_B * LB) / 10_000);
               NR := NR / 2 ** Matrix_Bits * Gain / 2 ** Gain_Bits;
               NG := NG / 2 ** Matrix_Bits * Gain / 2 ** Gain_Bits;
               NB := NB / 2 ** Matrix_Bits * Gain / 2 ** Gain_Bits;
            else
               NR := NR / 2 ** Matrix_Bits;
               NG := NG / 2 ** Matrix_Bits;
               NB := NB / 2 ** Matrix_Bits;
            end if;
            Gain := Look_Up (Item.Gain, Integer_64'Max (NR, Integer_64'Max (NG, NB)));
            Pixels (To) := Tables.Output (Index_Of (NR, Gain));
            Pixels (To + 1) := Tables.Output (Index_Of (NG, Gain));
            Pixels (To + 2) := Tables.Output (Index_Of (NB, Gain));
            Pixels (To + 3) := 255;
            To := To + 4;
         end;
      end loop;
   end Map;

   procedure Map (Item : Curve; Red, Green, Blue : Code; R, G, B : out Byte) is
      Pixel : Byte_Array (1 .. 4);
   begin
      Map (Item, [0 => Integer_32 (Red)], [0 => Integer_32 (Green)], [0 => Integer_32 (Blue)], Pixel);
      R := Pixel (1);
      G := Pixel (2);
      B := Pixel (3);
   end Map;

   procedure Export (Item : Curve; Words : out Word_Array) is
      Tables : Constant_Tables renames Item.Shared.all;
      Gains  : constant := Light_Words;
      Shown  : constant := Gains + Gain_Words;
      Codes  : constant := Shown + Gain_Words;
   begin
      Words := [others => 0];
      for K in Linear_Table'Range loop
         Words (Natural (K)) := Unsigned_32 (if Item.Is_HLG then Tables.HLG (K) else Tables.PQ (K));
      end loop;
      for K in Gain_Table'Range loop
         Words (Gains + Natural (K)) := Unsigned_32 (Tables.OOTF (K));
         Words (Shown + Natural (K)) := Unsigned_32 (Item.Gain (K));
      end loop;
      for K in Output_Table'Range loop
         Words (Codes + Natural (K) / 4) :=
           @ or Shift_Left (Unsigned_32 (Tables.Output (K)), 8 * Natural (K mod 4));
      end loop;
   end Export;

   function Is_Scene_Light (Item : Curve) return Boolean is (Item.Is_HLG);
   function To_BT709 (Item : Curve) return Factor_Matrix is
     ([for Row in 1 .. 3 => [for Column in 1 .. 3 => Integer_32 (Item.To_709 (Row, Column))]]);
   function Scene_Weights return Factor_Row is ([Weight_R, Weight_G, Weight_B]);

end Videolib.Internal.Tone_Curves;
