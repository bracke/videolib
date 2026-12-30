with Ada.Numerics.Long_Elementary_Functions;
with Interfaces;
with Videolib.Colour;
with Videolib.Diagnostics;
with Videolib.Internal.Matrix_Weights;
with Videolib.Internal.Picture_Filters;
with Videolib.Pixel_Formats;

package body Videolib.Internal.Picture_Tones is

   use Ada.Numerics.Long_Elementary_Functions;
   use Filter_Rows;
   use Videolib.Colour;
   use Videolib.Pixel_Formats;
   use type Interfaces.Integer_32;
   use type Interfaces.Integer_64;

   --  How a frame's samples stand for colours.
   --  @field Colours Whether they are red, green and blue.
   --  @field Black The code of black.
   --  @field Span From black to white.
   --  @field Neutral The chroma code of gray.
   --  @field Chroma From the lowest to the highest chroma code.
   type Scale_Of_Codes is record
      Colours : Boolean := False;
      Black   : Sample := 0;
      Span    : Sample := 255;
      Neutral : Sample := 128;
      Chroma  : Sample := 255;
      Matrix  : Matrix_Coefficients := BT709_Matrix;
   end record;

   function Codes_Of (Info : Videolib.Frames.Frame_Info) return Scale_Of_Codes is
      Notes    : Videolib.Diagnostics.Diagnostic_List := Videolib.Diagnostics.Empty;
      Is_RGB   : constant Boolean := not Is_YCbCr (Info.Layout.Format);
      Resolved : constant Colour_Description := Resolve (Info.Colour, Info.Layout.Height, Is_RGB, Notes);
      Unit     : constant Sample := 2 ** (Info.Layout.Bit_Depth - 8);
      Full     : constant Boolean := Resolved.Sample_Range = Full_Range;
   begin
      return
        (Colours => Is_RGB or else (Resolved.Matrix = Identity_Matrix and then not Is_Gray (Info.Layout.Format)),
         Black   => (if Full then 0 else 16 * Unit),
         Span    => (if Full then 256 * Unit - 1 else 219 * Unit),
         Neutral => 128 * Unit,
         Chroma  => (if Full then 256 * Unit - 1 else 224 * Unit),
         Matrix  => Resolved.Matrix);
   end Codes_Of;

   --  What a value of a row stands for.
   type Part is (Luma, Blue_Difference, Red_Difference, Red, Green, Blue, Alpha, Unused);

   function Part_Of (Kind : Pixel_Format; Colours : Boolean; Plane : Plane_Number; Channel : Natural) return Part is
     (case Kind is
         when RGB_24 | RGBX_32 | RGBA_32 | RGBA_64 =>
           (case Channel is when 0 => Red, when 1 => Green, when 2 => Blue,
                            when others => (if Has_Alpha (Kind) then Alpha else Unused)),
         when BGR_24 | BGRX_32 | BGRA_32 =>
           (case Channel is when 0 => Blue, when 1 => Green, when 2 => Red,
                            when others => (if Has_Alpha (Kind) then Alpha else Unused)),
         when others =>
           (if Is_Alpha (Kind, Plane) then Alpha
            elsif Colours then (case Plane is when 1 => Green, when 2 => Blue, when others => Red)
            else (case Plane is when 1 => Luma, when 2 => Blue_Difference, when others => Red_Difference)));

   --  Value / 256, to nearest, halves up.
   function Shared (Value : Interfaces.Integer_64) return Sample is
     (if Value >= 0 then Sample ((Value + 128) / 256) else -Sample ((-Value + 127) / 256));

   ---------------------------------------------------------------------------------------------------------------
   --  Adjusting and fading.

   type Table is array (Natural range <>) of Sample;

   type Tone_Maker (Highest : Natural) is new Row_Maker with record
      Source     : View;
      Codes      : Scale_Of_Codes;
      Curve      : Table (0 .. Highest);   --  what luma, or a colour, becomes
      Saturation : Sample := 256;
   end record;
   overriding procedure Make (Item : Tone_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row);
   overriding procedure Make (Item : Tone_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row) is
      Kind : constant Pixel_Format := Format (Item.Source);
      Step : constant Positive := Channels (Kind);

      function Curved (V : Sample) return Sample is
        (Item.Curve (Natural (Sample'Max (0, Sample'Min (V, Sample (Item.Highest))))));

      --  A colour moved towards or away from the luma of its pixel (BT.709 weights), then curved.
      function Coloured (Own, R, G, B : Sample) return Sample is
         use Interfaces;
         Gray : constant Integer_64 := 54 * Integer_64 (R) + 183 * Integer_64 (G) + 19 * Integer_64 (B);
         Moved : constant Integer_64 :=
           Gray * 256 + (256 * Integer_64 (Own) - Gray) * Integer_64 (Item.Saturation);
      begin
         return Curved (if Moved >= 0 then Sample (Integer_64'Min ((Moved + 32_768) / 65_536, 65_535)) else 0);
      end Coloured;
   begin
      Load (Item.Source, Plane, Row, Target);
      if Is_Alpha (Kind, Plane) then
         return;
      elsif not Item.Codes.Colours then
         if Plane = 1 then
            for V of Target loop
               V := Curved (V);
            end loop;
         elsif Item.Saturation /= 256 then
            for V of Target loop
               V := Item.Codes.Neutral
                 + Shared (Interfaces.Integer_64 (V - Item.Codes.Neutral) * Interfaces.Integer_64 (Item.Saturation));
            end loop;
         end if;
      elsif Kind in Packed_Format then
         for I in 0 .. Target'Length / Step - 1 loop
            declare
               At_Pixel : constant Natural := Target'First + I * Step;
               First    : constant Sample := Target (At_Pixel);
               G        : constant Sample := Target (At_Pixel + 1);
               Third    : constant Sample := Target (At_Pixel + 2);
               Red_First : constant Boolean := Part_Of (Kind, True, 1, 0) = Red;
               R        : constant Sample := (if Red_First then First else Third);
               B        : constant Sample := (if Red_First then Third else First);
            begin
               for C in 0 .. 2 loop
                  Target (At_Pixel + C) := Coloured (Target (At_Pixel + C), R, G, B);
               end loop;
            end;
         end loop;
      elsif Item.Saturation = 256 then
         for V of Target loop
            V := Curved (V);
         end loop;
      else
         declare
            G, B, R : Sample_Row (Target'Range);
         begin
            Load (Item.Source, 1, Row, G);
            Load (Item.Source, 2, Row, B);
            Load (Item.Source, 3, Row, R);
            for I in Target'Range loop
               Target (I) := Coloured (Target (I), R (I), G (I), B (I));
            end loop;
         end;
      end if;
   end Make;

   procedure Adjust
     (Item       : Videolib.Frames.Frame;
      Brightness : Integer;
      Contrast   : Videolib.Filters.Factor;
      Saturation : Videolib.Filters.Factor;
      Gamma      : Positive;
      Space      : in out Workspace;
      Result     : out Videolib.Frames.Frame;
      Status     : out Status_Code)
   is
      Info  : constant Videolib.Frames.Frame_Info := Picture_Filters.Info_Of (Item);
      Codes : constant Scale_Of_Codes := Codes_Of (Info);

      function New_Code (Code : Natural) return Sample is
         V : constant Sample :=
           Shared (Interfaces.Integer_64 (Sample (Code) - Codes.Black) * Interfaces.Integer_64 (Contrast)
                   + Interfaces.Integer_64 (Codes.Span) * Interfaces.Integer_64 (Brightness));
      begin
         if Gamma = 256 or else V <= 0 or else V >= Codes.Span then
            return Codes.Black + V;
         end if;
         return Codes.Black
           + Sample (Long_Float'Rounding
                       (Long_Float (Codes.Span)
                        * (Long_Float (V) / Long_Float (Codes.Span)) ** (256.0 / Long_Float (Gamma))));
      end New_Code;

      Highest : constant Natural := 2 ** Info.Layout.Bit_Depth - 1;
      Maker   : Tone_Maker (Highest);
   begin
      Maker.Source := Open (Item);
      Maker.Codes := Codes;
      Maker.Saturation := Sample (Saturation);
      for Code in Maker.Curve'Range loop
         Maker.Curve (Code) := New_Code (Code);
      end loop;
      Make_Frame (Maker, Info, 1, Space, Result, Status);
   end Adjust;

   type Fade_Maker is new Row_Maker with record
      Source : View;
      Codes  : Scale_Of_Codes;
      Level  : Sample := 256;
   end record;
   overriding procedure Make (Item : Fade_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row);
   overriding procedure Make (Item : Fade_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row) is
      Kind : constant Pixel_Format := Format (Item.Source);
      Step : constant Positive := Channels (Kind);
   begin
      Load (Item.Source, Plane, Row, Target);
      for C in 0 .. Step - 1 loop
         declare
            Use_Of : constant Part := Part_Of (Kind, Item.Codes.Colours, Plane, C);
            Zero   : constant Sample :=
              (if Use_Of in Blue_Difference | Red_Difference then Item.Codes.Neutral else Item.Codes.Black);
         begin
            if Use_Of not in Alpha | Unused then
               for I in 0 .. Target'Length / Step - 1 loop
                  declare
                     V : Sample renames Target (Target'First + I * Step + C);
                  begin
                     V := Zero + Shared (Interfaces.Integer_64 ((V - Zero) * Item.Level));
                  end;
               end loop;
            end if;
         end;
      end loop;
   end Make;

   procedure Fade
     (Item   : Videolib.Frames.Frame;
      Level  : Videolib.Filters.Share;
      Space  : in out Workspace;
      Result : out Videolib.Frames.Frame;
      Status : out Status_Code)
   is
      Info  : constant Videolib.Frames.Frame_Info := Picture_Filters.Info_Of (Item);
      Maker : constant Fade_Maker := (Open (Item), Codes_Of (Info), Sample (Level));
   begin
      Make_Frame (Maker, Info, 1, Space, Result, Status);
   end Fade;

   ---------------------------------------------------------------------------------------------------------------
   --  Overlays.

   --  A colour value of the frame is Base plus these shares of red, green and blue from 0 to 1.
   type Mix is record
      Base, R, G, B : Long_Float := 0.0;
   end record;
   type Mix_List is array (Part) of Mix;

   type Overlay_Maker is new Row_Maker with record
      Source, Picture : View;
      Codes           : Scale_Of_Codes;
      Mixes           : Mix_List;
      X, Y            : Integer := 0;
      Opacity         : Long_Float := 1.0;
      Highest         : Long_Float := 255.0;
   end record;
   overriding procedure Make (Item : Overlay_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row);
   overriding procedure Make (Item : Overlay_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row) is
      Kind    : constant Pixel_Format := Format (Item.Source);
      Step    : constant Positive := Channels (Kind);
      Chroma  : constant Boolean := Is_Chroma (Kind, Plane);
      Cells_X : constant Positive := 2 ** (if Chroma then Chroma_Shift_X (Kind) else 0);
      Cells_Y : constant Positive := 2 ** (if Chroma then Chroma_Shift_Y (Kind) else 0);
      Wide    : constant Positive := Width (Item.Picture, 1);
      High    : constant Positive := Height (Item.Picture, 1);
      Lines   : array (0 .. Cells_Y - 1) of Sample_Row (0 .. 4 * Wide - 1);
      Used    : array (0 .. Cells_Y - 1) of Boolean := [others => False];
      --  The rows of an alpha plane that this row covers.
      Planar  : constant Boolean := Kind in Planar_Format and then Has_Alpha (Kind);
      Across  : constant Positive := (if Planar then Width (Item.Source, 1) else 1);
      Alphas  : array (0 .. (if Planar then Cells_Y - 1 else 0)) of Sample_Row (0 .. Across - 1) :=
        [others => [others => 0]];

      --  The frame's own alpha for the value at position I of Target, from 0 to 1.
      function Own_Alpha (I : Natural) return Long_Float is
         Sum, Count : Sample := 0;
      begin
         if not Has_Alpha (Kind) then
            return 1.0;
         elsif not Planar then
            return Long_Float (Target (Target'First + I * Step + 3)) / Item.Highest;
         end if;
         for L in Alphas'Range loop
            for X in I * Cells_X .. Natural'Min (I * Cells_X + Cells_X, Across) - 1 loop
               Sum := Sum + Alphas (L) (X);
               Count := Count + 1;
            end loop;
         end loop;
         return Long_Float (Sum) / Long_Float (Count) / Item.Highest;
      end Own_Alpha;
   begin
      Load (Item.Source, Plane, Row, Target);
      for L in Lines'Range loop
         if Row * Cells_Y + L - Item.Y in 0 .. High - 1 then
            Used (L) := True;
            Load (Item.Picture, 1, Row * Cells_Y + L - Item.Y, Lines (L));
         end if;
      end loop;
      if not (for some U of Used => U) then
         return;
      end if;
      if Planar then
         for L in Alphas'Range loop
            Load (Item.Source, Plane_Count (Kind), Row * Cells_Y + L, Alphas (L));
         end loop;
      end if;
      for I in 0 .. Target'Length / Step - 1 loop
         declare
            --  The sums over the luma samples this one stands for.
            Cover, R, G, B : Long_Float := 0.0;
         begin
            for L in Lines'Range loop
               for C in 0 .. Cells_X - 1 loop
                  if Used (L) and then I * Cells_X + C - Item.X in 0 .. Wide - 1 then
                     declare
                        From  : constant Natural := 4 * (I * Cells_X + C - Item.X);
                        Share : constant Long_Float :=
                          Long_Float (Lines (L) (From + 3)) / 255.0 * Item.Opacity
                          / Long_Float (Cells_X * Cells_Y);
                     begin
                        Cover := Cover + Share;
                        R := R + Share * Long_Float (Lines (L) (From)) / 255.0;
                        G := G + Share * Long_Float (Lines (L) (From + 1)) / 255.0;
                        B := B + Share * Long_Float (Lines (L) (From + 2)) / 255.0;
                     end;
                  end if;
               end loop;
            end loop;
            if Cover > 0.0 then
               declare
                  First : constant Natural := Target'First + I * Step;
                  --  With alpha of its own the frame counts for what the overlay leaves of it.
                  Under : constant Long_Float :=
                    (1.0 - Cover) * Own_Alpha (I);
                  Whole : constant Long_Float := Cover + Under;
               begin
                  for C in 0 .. Step - 1 loop
                     declare
                        Use_Of : constant Part := Part_Of (Kind, Item.Codes.Colours, Plane, C);
                        M      : Mix renames Item.Mixes (Use_Of);
                        V      : Sample renames Target (First + C);
                     begin
                        if Use_Of = Alpha then
                           V := Sample (Long_Float'Floor (Whole * Item.Highest + 0.5));
                        elsif Use_Of /= Unused then
                           V := Sample
                             (Long_Float'Floor
                                ((Long_Float (V) * Under + M.Base * Cover + M.R * R + M.G * G + M.B * B) / Whole
                                 + 0.5));
                        end if;
                     end;
                  end loop;
               end;
            end if;
         end;
      end loop;
   end Make;

   procedure Overlay
     (Item    : Videolib.Frames.Frame;
      Picture : Videolib.Frames.Frame;
      X, Y    : Integer;
      Opacity : Videolib.Filters.Share;
      Space   : in out Workspace;
      Result  : out Videolib.Frames.Frame;
      Status  : out Status_Code)
   is
      Info  : constant Videolib.Frames.Frame_Info := Picture_Filters.Info_Of (Item);
      Codes : constant Scale_Of_Codes := Codes_Of (Info);
      Maker : Overlay_Maker;
      Black : constant Long_Float := Long_Float (Codes.Black);
      Span  : constant Long_Float := Long_Float (Codes.Span);
      Gray  : constant Long_Float := Long_Float (Codes.Neutral);
      Swing : constant Long_Float := Long_Float (Codes.Chroma);
   begin
      Result := Videolib.Frames.Null_Frame;
      Maker.Source := Open (Item);
      Maker.Picture := Open (Picture);
      Maker.Codes := Codes;
      Maker.X := X;
      Maker.Y := Y;
      Maker.Opacity := Long_Float (Opacity) / 256.0;
      Maker.Highest := Long_Float (2 ** Info.Layout.Bit_Depth - 1);
      Maker.Mixes (Red) := (Black, Span, 0.0, 0.0);
      Maker.Mixes (Green) := (Black, 0.0, Span, 0.0);
      Maker.Mixes (Blue) := (Black, 0.0, 0.0, Span);
      if not Codes.Colours then
         if Codes.Matrix = YCgCo_Matrix then
            Maker.Mixes (Luma) := (Black, Span / 4.0, Span / 2.0, Span / 4.0);
            Maker.Mixes (Blue_Difference) := (Gray, -Swing / 4.0, Swing / 2.0, -Swing / 4.0);
            Maker.Mixes (Red_Difference) := (Gray, Swing / 2.0, 0.0, -Swing / 2.0);
         else
            declare
               Whole_R, Whole_B, Whole : Long_Long_Integer;
               Kr, Kg, Kb              : Long_Float;
            begin
               Matrix_Weights.Weights (Codes.Matrix, Whole_R, Whole_B, Whole);
               if Whole_R = 0 then
                  Status := Unsupported_Feature;
                  return;
               end if;
               Kr := Long_Float (Whole_R) / Long_Float (Whole);
               Kb := Long_Float (Whole_B) / Long_Float (Whole);
               Kg := 1.0 - Kr - Kb;
               Maker.Mixes (Luma) := (Black, Kr * Span, Kg * Span, Kb * Span);
               Maker.Mixes (Blue_Difference) :=
                 (Gray, -Kr / (2.0 * (1.0 - Kb)) * Swing, -Kg / (2.0 * (1.0 - Kb)) * Swing, Swing / 2.0);
               Maker.Mixes (Red_Difference) :=
                 (Gray, Swing / 2.0, -Kg / (2.0 * (1.0 - Kr)) * Swing, -Kb / (2.0 * (1.0 - Kr)) * Swing);
            end;
         end if;
      end if;
      Make_Frame (Maker, Info, 2, Space, Result, Status);
   end Overlay;

end Videolib.Internal.Picture_Tones;
