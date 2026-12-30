with Ada.Numerics.Long_Elementary_Functions;
with Ada.Streams;
with Imagelib;
with Imagelib.Encoding;
with Videolib.Colour;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib.Rendering;
with Videolib.Tracks;
with Videolib.Internal.Buffers;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Memory_Budget;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.GIF;
with Videolib_Fixtures.GIF_Set;

package body Videolib.Testing.Test_Rendering is

   use Videolib.Testing.Support;
   use Videolib.Pixel_Formats;
   use Videolib.Colour;
   use Videolib.Rendering;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element_Array;
   use type Imagelib.Byte_Vectors.Vector;
   use type Imagelib.Outcome;
   use type Videolib.Frames.Orientation;

   type Depth_List is array (Positive range <>) of Positive;
   Depths_8_10_12 : constant Depth_List := [8, 10, 12];
   Depths_8_12    : constant Depth_List := [8, 12];
   type Matrix_List is array (Positive range <>) of Matrix_Coefficients;
   Unconverted : constant Matrix_List := [BT2020_CL_Matrix, Other_Matrix, Unknown_Matrix];

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M8 frame conversion and rendering"));

   Account : constant Videolib.Internal.Memory_Budget.Account :=
     Videolib.Internal.Memory_Budget.Create (1024 * 1024 * 1024);

   function Has (List : Videolib.Diagnostics.Diagnostic_List; Code : Videolib.Diagnostics.Diagnostic_Code)
      return Boolean renames Videolib.Diagnostics.Contains;

   --  The value stored at component Plane, column X, row Y of a test frame (for packed formats Plane counts
   --  the byte within the pixel).
   type Sample_Function is access function (Plane, X, Y : Natural) return Natural;

   --  A frame of Format, W x H coded, every sample from Fill, rows aligned to Alignment bytes.
   function Make_Frame
     (Format    : Pixel_Format;
      W, H      : Positive;
      Fill      : Sample_Function;
      Depth     : Positive := 8;
      Alignment : Positive := 16;
      Colour    : Colour_Description := Unspecified) return Videolib.Frames.Frame
   is
      use Videolib.Internal;
      L       : Frame_Layout;
      S       : Status_Code;
      Storage : Buffers.Shared_Buffer;
      Info    : Videolib.Frames.Frame_Info;
   begin
      Compute_Layout (Format, W, H, Depth, Alignment, L, S);
      Check_Status (S, Ok, "test layout");
      Buffers.Allocate (Storage, Account, L.Total_Bytes, S);
      for P in 1 .. Plane_Count (Format) loop
         declare
            PL : constant Plane_Layout := L.Planes (P);
         begin
            for Y in 0 .. PL.Height - 1 loop
               if Format in Packed_Format then
                  for X in 0 .. Natural (PL.Row_Bytes) - 1 loop
                     Storage.Data (1 + Byte_Offset (PL.Offset + Byte_Count (Y) * PL.Stride + Byte_Count (X))) :=
                       Byte (Fill (X mod PL.Element_Bytes + 1, X / PL.Element_Bytes, Y) mod 256);
                  end loop;
               else
                  for X in 0 .. PL.Width - 1 loop
                     declare
                        V    : constant Natural := Fill (Natural (P), X, Y);
                        Base : constant Byte_Offset :=
                          1 + Byte_Offset (PL.Offset + Byte_Count (Y) * PL.Stride + Byte_Count (X * PL.Element_Bytes));
                     begin
                        if PL.Element_Bytes = 2 then
                           Storage.Data (Base) := Byte (V mod 256);
                           Storage.Data (Base + 1) := Byte (V / 256);
                        else
                           Storage.Data (Base) := Byte (V mod 256);
                        end if;
                     end;
                  end loop;
               end if;
            end loop;
         end;
      end loop;
      Info.Layout := L;
      Info.Visible_Width := W;
      Info.Visible_Height := H;
      Info.Colour := Colour;
      return Frame_Bridge.Make (Info, Storage);
   end Make_Frame;

   --  The frame with its description changed.
   function With_Info (F : Videolib.Frames.Frame; Info : Videolib.Frames.Frame_Info) return Videolib.Frames.Frame
   is
      Copy : Videolib.Frames.Frame := F;
   begin
      Videolib.Internal.Frame_Bridge.Update (Copy, Info);
      return Copy;
   end With_Info;

   --  One pixel of an image.
   function Pixel (Image : Imagelib.Image; X, Y, Component : Natural) return Natural is
     (Natural (Image.Pixels.Element (4 * (Y * Image.Width + X) + Component)));

   procedure Render_Ok
     (F       : Videolib.Frames.Frame;
      Image   : out Imagelib.Image;
      Report  : out Render_Report;
      Label   : String;
      Options : Render_Options := Default_Options)
   is
      S : Status_Code;
   begin
      Render (F, Image, Report, S, Options);
      Check_Status (S, Ok, Label);
   end Render_Ok;

   ----------------------------------------------------------------------------------------------------------
   --  Independent reference: the documented arithmetic, coefficient by coefficient.
   ----------------------------------------------------------------------------------------------------------

   --  Round half up of N / D for D > 0.
   function Round (N, D : Long_Long_Integer) return Long_Long_Integer is
     (if N >= 0 then (2 * N + D) / (2 * D) else -((2 * (-N) + D - 1) / (2 * D)));

   function Floor_Div (N, D : Long_Long_Integer) return Long_Long_Integer is
     (if N >= 0 then N / D else -((-N + D - 1) / D));

   function Clamp (V : Long_Long_Integer) return Natural is
     (if V < 0 then 0 elsif V > 255 then 255 else Natural (V));

   --  The RGB of a YCbCr sample for a matrix with Kr = KR / N, Kb = KB / N: each coefficient is the exact
   --  rational rounded once to 16 fractional bits; the sum is rounded half up and clamped.
   procedure Reference
     (KR, KB, N : Long_Long_Integer;
      Full      : Boolean;
      Depth     : Positive;
      Y, Cb, Cr : Natural;
      R, G, B   : out Natural)
   is
      One   : constant Long_Long_Integer := 65_536;
      Scale : constant Long_Long_Integer := 2 ** (Depth - 8);
      Max   : constant Long_Long_Integer := 2 ** Depth - 1;
      YD    : constant Long_Long_Integer := (if Full then Max else 219 * Scale);
      CD    : constant Long_Long_Integer := (if Full then Max else 224 * Scale);
      KG    : constant Long_Long_Integer := N - KR - KB;
      YS    : constant Long_Long_Integer := Round (One * 255, YD);
      CRR   : constant Long_Long_Integer := Round (One * 510 * (N - KR), N * CD);
      CBB   : constant Long_Long_Integer := Round (One * 510 * (N - KB), N * CD);
      CBG   : constant Long_Long_Integer := Round (One * 510 * KB * (N - KB), N * KG * CD);
      CRG   : constant Long_Long_Integer := Round (One * 510 * KR * (N - KR), N * KG * CD);
      L     : constant Long_Long_Integer := YS * (Long_Long_Integer (Y) - (if Full then 0 else 16 * Scale));
      DB    : constant Long_Long_Integer := Long_Long_Integer (Cb) - 2 ** (Depth - 1);
      DR    : constant Long_Long_Integer := Long_Long_Integer (Cr) - 2 ** (Depth - 1);
   begin
      R := Clamp (Floor_Div (L + CRR * DR + One / 2, One));
      G := Clamp (Floor_Div (L - CBG * DB - CRG * DR + One / 2, One));
      B := Clamp (Floor_Div (L + CBB * DB + One / 2, One));
   end Reference;

   --  The exact real-valued conversion, for the rounding bound.
   procedure Exact
     (Kr, Kb : Long_Float; Full : Boolean; Depth : Positive; Y, Cb, Cr : Natural; R, G, B : out Long_Float)
   is
      Scale : constant Long_Float := 2.0 ** (Depth - 8);
      Max   : constant Long_Float := 2.0 ** Depth - 1.0;
      E_Y   : constant Long_Float :=
        (if Full then Long_Float (Y) / Max else (Long_Float (Y) - 16.0 * Scale) / (219.0 * Scale));
      E_B   : constant Long_Float :=
        (if Full then (Long_Float (Cb) - 2.0 ** (Depth - 1)) / Max
         else (Long_Float (Cb) - 2.0 ** (Depth - 1)) / (224.0 * Scale));
      E_R   : constant Long_Float :=
        (if Full then (Long_Float (Cr) - 2.0 ** (Depth - 1)) / Max
         else (Long_Float (Cr) - 2.0 ** (Depth - 1)) / (224.0 * Scale));
      Kg    : constant Long_Float := 1.0 - Kr - Kb;

      function C (V : Long_Float) return Long_Float is (Long_Float'Max (0.0, Long_Float'Min (255.0, 255.0 * V)));
   begin
      R := C (E_Y + 2.0 * (1.0 - Kr) * E_R);
      B := C (E_Y + 2.0 * (1.0 - Kb) * E_B);
      G := C (E_Y - 2.0 * Kb * (1.0 - Kb) / Kg * E_B - 2.0 * Kr * (1.0 - Kr) / Kg * E_R);
   end Exact;

   ----------------------------------------------------------------------------------------------------------
   --  M8-01
   ----------------------------------------------------------------------------------------------------------

   procedure Conversion_Vectors (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      type Matrix_Case is record
         M          : Matrix_Coefficients;
         KR, KB, N  : Long_Long_Integer;
      end record;
      Matrices : constant array (1 .. 6) of Matrix_Case :=
        [(BT601_Matrix, 299, 114, 1_000), (BT470BG_Matrix, 299, 114, 1_000), (BT709_Matrix, 2_126, 722, 10_000),
         (BT2020_NCL_Matrix, 2_627, 593, 10_000), (FCC_Matrix, 30, 11, 100), (SMPTE240M_Matrix, 212, 87, 1_000)];
      Conv : Conversion;
      S    : Status_Code;
      R, G, B : Byte;
      ER, EG, EB : Natural;
      FR, FG, FB : Long_Float;
      Worst : Long_Float := 0.0;
   begin
      for M of Matrices loop
         for Full in Boolean loop
            for Depth of Depths_8_10_12 loop
               Prepare ((Sample_Range => (if Full then Full_Range else Limited_Range), Matrix => M.M, others => <>),
                        Depth, False, Conv, S);
               Check_Status (S, Ok, M.M'Image & " prepare");
               declare
                  Step : constant Positive := 2 ** (Depth - 8) * 15;
                  Top  : constant Natural := 2 ** Depth - 1;
               begin
                  for Y in 0 .. Top / Step loop
                     for Cb in 0 .. Top / Step loop
                        for Cr in 0 .. Top / Step loop
                           declare
                              YV : constant Natural := Natural'Min (Top, Y * Step);
                              BV : constant Natural := Natural'Min (Top, Cb * Step);
                              RV : constant Natural := Natural'Min (Top, Cr * Step);
                           begin
                              To_RGB (Conv, YV, BV, RV, R, G, B);
                              Reference (M.KR, M.KB, M.N, Full, Depth, YV, BV, RV, ER, EG, EB);
                              Check (Natural (R) = ER and then Natural (G) = EG and then Natural (B) = EB,
                                     M.M'Image & Depth'Image & " documented rounding at" & YV'Image & BV'Image
                                     & RV'Image);
                              Exact (Long_Float (M.KR) / Long_Float (M.N), Long_Float (M.KB) / Long_Float (M.N),
                                     Full, Depth, YV, BV, RV, FR, FG, FB);
                              Worst := Long_Float'Max (Worst, abs (Long_Float (R) - FR));
                              Worst := Long_Float'Max (Worst, abs (Long_Float (G) - FG));
                              Worst := Long_Float'Max (Worst, abs (Long_Float (B) - FB));
                           end;
                        end loop;
                     end loop;
                  end loop;
               end;
            end loop;
         end loop;
      end loop;
      --  Rounding the result costs at most 1/2; each 16-bit coefficient is off by at most 2**-17, times a
      --  colour difference of at most 2048 at 12 bits, for at most two coefficients: 2 * 2048 / 2**17 = 1/32.
      Check (Worst <= 0.5 + 1.0 / 32.0, "within the documented bound of the exact formula:" & Worst'Image);

      --  Anchors: black, white and the limited-range primaries; clamping beyond the nominal range.
      Prepare ((Sample_Range => Limited_Range, Matrix => BT601_Matrix, others => <>), 8, False, Conv, S);
      To_RGB (Conv, 16, 128, 128, R, G, B);
      Check (R = 0 and then G = 0 and then B = 0, "limited black");
      To_RGB (Conv, 235, 128, 128, R, G, B);
      Check (R = 255 and then G = 255 and then B = 255, "limited white");
      To_RGB (Conv, 0, 0, 0, R, G, B);
      Check (R = 0 and then B = 0, "below black clamps");
      To_RGB (Conv, 255, 255, 255, R, G, B);
      Check (R = 255 and then B = 255, "above white clamps");
      To_RGB (Conv, 82, 90, 240, R, G, B);
      Check (R >= 254 and then G <= 1 and then B <= 1, "BT.601 red" & R'Image & G'Image & B'Image);
      Prepare ((Sample_Range => Limited_Range, Matrix => BT709_Matrix, others => <>), 10, False, Conv, S);
      To_RGB (Conv, 64, 512, 512, R, G, B);
      Check (R = 0 and then G = 0 and then B = 0, "10-bit limited black");
      To_RGB (Conv, 940, 512, 512, R, G, B);
      Check (R = 255 and then G = 255 and then B = 255, "10-bit limited white");
      Prepare ((Sample_Range => Full_Range, Matrix => BT709_Matrix, others => <>), 12, False, Conv, S);
      To_RGB (Conv, 4095, 2048, 2048, R, G, B);
      Check (R = 255 and then G = 255 and then B = 255, "12-bit full white");
      Check (Gray_Level (Conv, 2048) = 128, "12-bit full mid gray");

      --  Matrices without a conversion are refused, never given a fallback.
      for M of Unconverted loop
         Prepare ((Sample_Range => Limited_Range, Matrix => M, others => <>), 8, False, Conv, S);
         Check_Status (S, Unsupported_Feature, M'Image & " refused");
      end loop;
   end Conversion_Vectors;

   --  Chroma planes for siting tests: Cr varies by position, Cb neutral, luma mid.
   function Siting_Fill (Plane, X, Y : Natural) return Natural is
     (case Plane is
         when 1 => 126,
         when 2 => 128,
         when others => 40 + 50 * X + 30 * Y);

   procedure Chroma_Siting (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      W : constant := 5;
      H : constant := 3;
      Image  : Imagelib.Image;
      Report : Render_Report;
      Conv   : Conversion;
      S      : Status_Code;
      R, G, B : Byte;

      --  Weights (in quarters) of the lower sample for luma position P when chroma sits at 2C + Q/4.
      procedure Weights (P : Natural; Q : Natural; Count : Positive; I0, I1 : out Natural; W0, W1 : out Natural) is
         Quarter : constant Integer := 4 * P - Q;
      begin
         if Quarter <= 0 then
            I0 := 0;
            I1 := 0;
            W0 := 4;
            W1 := 0;
            if Quarter < 0 then
               --  Before the first sample: clamp, but keep the interpolation weights between C = -1 (= 0) and 0.
               W0 := (-Quarter) / 2;
               W1 := 4 - W0;
            end if;
         else
            I0 := Quarter / 8;
            declare
               Rem8 : constant Natural := Quarter mod 8;
            begin
               I1 := Natural'Min (I0 + (if Rem8 = 0 then 0 else 1), Count - 1);
               W1 := Rem8 / 2;
               W0 := 4 - W1;
            end;
         end if;
         if W1 = 0 then
            I1 := I0;
         end if;
      end Weights;

      type Location_Case is record
         L        : Chroma_Location;
         QX, QY   : Natural;
      end record;
      Cases : constant array (1 .. 7) of Location_Case :=
        [(Unknown_Location, 0, 2), (Left_Location, 0, 2), (Center_Location, 2, 2), (Top_Left_Location, 0, 0),
         (Top_Location, 2, 0), (Bottom_Left_Location, 0, 4), (Bottom_Location, 2, 4)];
   begin
      Prepare ((Sample_Range => Limited_Range, Matrix => BT601_Matrix, others => <>), 8, False, Conv, S);
      for C of Cases loop
         declare
            F : constant Videolib.Frames.Frame :=
              Make_Frame (YUV420_8, W, H, Siting_Fill'Access,
                          Colour => (Sample_Range => Limited_Range, Matrix => BT601_Matrix, Location => C.L,
                                     others => <>));
            All_Ok : Boolean := True;
         begin
            Render_Ok (F, Image, Report, C.L'Image);
            for Y in 0 .. H - 1 loop
               for X in 0 .. W - 1 loop
                  declare
                     XI0, XI1, XW0, XW1, YI0, YI1, YW0, YW1 : Natural;
                  begin
                     Weights (X, C.QX, 3, XI0, XI1, XW0, XW1);
                     Weights (Y, C.QY, 2, YI0, YI1, YW0, YW1);
                     declare
                        Cr : constant Natural :=
                          (YW0 * (XW0 * Siting_Fill (3, XI0, YI0) + XW1 * Siting_Fill (3, XI1, YI0))
                           + YW1 * (XW0 * Siting_Fill (3, XI0, YI1) + XW1 * Siting_Fill (3, XI1, YI1)) + 8) / 16;
                     begin
                        To_RGB (Conv, 126, 128, Cr, R, G, B);
                        All_Ok := All_Ok and then Pixel (Image, X, Y, 0) = Natural (R)
                          and then Pixel (Image, X, Y, 1) = Natural (G) and then Pixel (Image, X, Y, 2) = Natural (B)
                          and then Pixel (Image, X, Y, 3) = 255;
                     end;
                  end;
               end loop;
            end loop;
            Check (All_Ok, C.L'Image & ": interpolated chroma at the signalled siting, odd 5x3");
         end;
      end loop;

      --  Nearest chroma replicates each sample over the luma samples it covers.
      declare
         F : constant Videolib.Frames.Frame :=
           Make_Frame (YUV420_8, W, H, Siting_Fill'Access, Colour => (Sample_Range => Limited_Range,
                                                                     Matrix => BT601_Matrix, others => <>));
         O : Render_Options := Default_Options;
         All_Ok : Boolean := True;
      begin
         O.Chroma := Nearest_Chroma;
         Render_Ok (F, Image, Report, "nearest", O);
         for Y in 0 .. H - 1 loop
            for X in 0 .. W - 1 loop
               To_RGB (Conv, 126, 128, Siting_Fill (3, X / 2, Y / 2), R, G, B);
               All_Ok := All_Ok and then Pixel (Image, X, Y, 0) = Natural (R);
            end loop;
         end loop;
         Check (All_Ok, "nearest chroma");
      end;
   end Chroma_Siting;

   function Gradient_Fill (Plane, X, Y : Natural) return Natural is ((Plane * 61 + X * 37 + Y * 23) mod 256);

   function Deep_Fill (Plane, X, Y : Natural) return Natural is ((Plane * 301 + X * 157 + Y * 89) mod 1024);

   procedure Formats (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Image  : Imagelib.Image;
      Report : Render_Report;
      Conv   : Conversion;
      S      : Status_Code;
      R, G, B : Byte;
      W : constant := 6;
      H : constant := 3;

      procedure Expect_Packed (Format : Pixel_Format; RI, GI, BI : Positive; AI : Natural) is
         F      : constant Videolib.Frames.Frame := Make_Frame (Format, W, H, Gradient_Fill'Access, Alignment => 32);
         All_Ok : Boolean := True;
      begin
         Render_Ok (F, Image, Report, Format'Image);
         Check (Image.Width = W and then Image.Height = H
                and then Natural (Image.Pixels.Length) = 4 * W * H, Format'Image & ": no row padding");
         for Y in 0 .. H - 1 loop
            for X in 0 .. W - 1 loop
               All_Ok := All_Ok and then Pixel (Image, X, Y, 0) = Gradient_Fill (RI, X, Y)
                 and then Pixel (Image, X, Y, 1) = Gradient_Fill (GI, X, Y)
                 and then Pixel (Image, X, Y, 2) = Gradient_Fill (BI, X, Y)
                 and then Pixel (Image, X, Y, 3) = (if AI = 0 then 255 else Gradient_Fill (AI, X, Y));
            end loop;
         end loop;
         Check (All_Ok, Format'Image & ": exact bytes, straight alpha");
      end Expect_Packed;
   begin
      Expect_Packed (RGB_24, 1, 2, 3, 0);
      Expect_Packed (BGR_24, 3, 2, 1, 0);
      Expect_Packed (RGBX_32, 1, 2, 3, 0);
      Expect_Packed (BGRX_32, 3, 2, 1, 0);
      Expect_Packed (RGBA_32, 1, 2, 3, 4);
      Expect_Packed (BGRA_32, 3, 2, 1, 4);

      --  Planar GBR: identity.
      declare
         F : constant Videolib.Frames.Frame := Make_Frame (GBR_8, W, H, Gradient_Fill'Access);
         All_Ok : Boolean := True;
      begin
         Render_Ok (F, Image, Report, "GBR_8");
         for Y in 0 .. H - 1 loop
            for X in 0 .. W - 1 loop
               All_Ok := All_Ok and then Pixel (Image, X, Y, 0) = Gradient_Fill (3, X, Y)
                 and then Pixel (Image, X, Y, 1) = Gradient_Fill (1, X, Y)
                 and then Pixel (Image, X, Y, 2) = Gradient_Fill (2, X, Y);
            end loop;
         end loop;
         Check (All_Ok, "GBR_8 planes as G, B, R");
      end;

      --  Gray at 8 and 12 bits (full range).
      for Depth of Depths_8_12 loop
         declare
            F : constant Videolib.Frames.Frame :=
              Make_Frame ((if Depth = 8 then Gray_8 else Gray_16), W, H,
                          (if Depth = 8 then Gradient_Fill'Access else Deep_Fill'Access), Depth => Depth,
                          Colour => (Sample_Range => Full_Range, others => <>));
            All_Ok : Boolean := True;
         begin
            Render_Ok (F, Image, Report, "gray" & Depth'Image);
            Prepare ((Sample_Range => Full_Range, Matrix => BT601_Matrix, others => <>), Depth, False, Conv, S);
            for Y in 0 .. H - 1 loop
               for X in 0 .. W - 1 loop
                  declare
                     V : constant Natural := (if Depth = 8 then Gradient_Fill (1, X, Y) else Deep_Fill (1, X, Y));
                  begin
                     All_Ok := All_Ok and then Pixel (Image, X, Y, 0) = Natural (Gray_Level (Conv, V))
                       and then Pixel (Image, X, Y, 1) = Pixel (Image, X, Y, 0) and then Pixel (Image, X, Y, 3) = 255;
                  end;
               end loop;
            end loop;
            Check (All_Ok, "gray" & Depth'Image & " levels");
         end;
      end loop;

      --  4:4:4 and 4:2:2 at 8 and 10 bits against the conversion (4:4:4 needs no chroma interpolation).
      for Deep in Boolean loop
         declare
            Depth : constant Positive := (if Deep then 10 else 8);
            F : constant Videolib.Frames.Frame :=
              Make_Frame ((if Deep then YUV444_16 else YUV444_8), W, H,
                          (if Deep then Deep_Fill'Access else Gradient_Fill'Access), Depth => Depth,
                          Colour => (Sample_Range => Limited_Range, Matrix => BT709_Matrix, others => <>));
            All_Ok : Boolean := True;
         begin
            Render_Ok (F, Image, Report, "4:4:4" & Depth'Image);
            Prepare ((Sample_Range => Limited_Range, Matrix => BT709_Matrix, others => <>), Depth, False, Conv, S);
            for Y in 0 .. H - 1 loop
               for X in 0 .. W - 1 loop
                  if Deep then
                     To_RGB (Conv, Deep_Fill (1, X, Y), Deep_Fill (2, X, Y), Deep_Fill (3, X, Y), R, G, B);
                  else
                     To_RGB (Conv, Gradient_Fill (1, X, Y), Gradient_Fill (2, X, Y), Gradient_Fill (3, X, Y), R, G, B);
                  end if;
                  All_Ok := All_Ok and then Pixel (Image, X, Y, 0) = Natural (R)
                    and then Pixel (Image, X, Y, 1) = Natural (G) and then Pixel (Image, X, Y, 2) = Natural (B);
               end loop;
            end loop;
            Check (All_Ok, "4:4:4" & Depth'Image & " exact");
         end;
      end loop;

      --  YUYV: chroma co-sited with the even luma samples, interpolated for the odd ones.
      declare
         F : constant Videolib.Frames.Frame :=
           Make_Frame (YUYV_422, W, H, Gradient_Fill'Access,
                       Colour => (Sample_Range => Limited_Range, Matrix => BT601_Matrix, others => <>));
         All_Ok : Boolean := True;

         --  Bytes: Y0 Cb Y1 Cr per pair; Fill's "plane" is the byte within the 2-byte element.
         function Byte_At (X_Byte, Y : Natural) return Natural is (Gradient_Fill (X_Byte mod 2 + 1, X_Byte / 2, Y));
      begin
         Render_Ok (F, Image, Report, "YUYV");
         Prepare ((Sample_Range => Limited_Range, Matrix => BT601_Matrix, others => <>), 8, False, Conv, S);
         for Y in 0 .. H - 1 loop
            for X in 0 .. W - 1 loop
               declare
                  Pair : constant Natural := X / 2;
                  Next : constant Natural := Natural'Min (Pair + 1, W / 2 - 1);
                  Cb   : constant Natural :=
                    (if X mod 2 = 0 then Byte_At (4 * Pair + 1, Y)
                     else (2 * Byte_At (4 * Pair + 1, Y) + 2 * Byte_At (4 * Next + 1, Y) + 2) / 4);
                  Cr   : constant Natural :=
                    (if X mod 2 = 0 then Byte_At (4 * Pair + 3, Y)
                     else (2 * Byte_At (4 * Pair + 3, Y) + 2 * Byte_At (4 * Next + 3, Y) + 2) / 4);
               begin
                  To_RGB (Conv, Byte_At (2 * X, Y), Cb, Cr, R, G, B);
                  All_Ok := All_Ok and then Pixel (Image, X, Y, 0) = Natural (R)
                    and then Pixel (Image, X, Y, 1) = Natural (G) and then Pixel (Image, X, Y, 2) = Natural (B);
               end;
            end loop;
         end loop;
         Check (All_Ok, "YUYV exact");
      end;

      --  Fallback and caller override.
      declare
         F : constant Videolib.Frames.Frame := Make_Frame (YUV420_8, 4, 4, Gradient_Fill'Access);
         O : Render_Options := Default_Options;
      begin
         Render_Ok (F, Image, Report, "fallback");
         Check (Report.Colour.Matrix = BT601_Matrix and then Report.Colour.Matrix_Source = Assumed
                and then Report.Colour.Sample_Range = Limited_Range, "BT.601 limited assumed for SD");
         Check (Has (Report.Diagnostics, Videolib.Diagnostics.Colour_Assumed), "assumption reported");
         O.Colour.Sample_Range := Full_Range;
         O.Colour.Matrix := BT709_Matrix;
         Render_Ok (F, Image, Report, "override", O);
         Check (Report.Colour.Sample_Range = Full_Range and then Report.Colour.Range_Source = From_Caller
                and then Report.Colour.Matrix = BT709_Matrix, "caller override");
      end;

      --  Rendering is deterministic.
      declare
         F : constant Videolib.Frames.Frame := Make_Frame (YUV420_8, 7, 5, Gradient_Fill'Access);
         Again : Imagelib.Image;
      begin
         Render_Ok (F, Image, Report, "first");
         Render_Ok (F, Again, Report, "second");
         Check (Image.Pixels = Again.Pixels, "same bytes twice");
      end;
   end Formats;

   ----------------------------------------------------------------------------------------------------------
   --  M8-02
   ----------------------------------------------------------------------------------------------------------

   --  A coded 6x5 RGB picture with a unique colour per position.
   function Position_Fill (Plane, X, Y : Natural) return Natural is
     (case Plane is
         when 1 => 10 + 40 * X,
         when 2 => 10 + 45 * Y,
         when others => 7);

   --  The expected pixel of an oriented 4x3 visible region (crop 1, 1) by composing elementary steps.
   procedure Expected_Source
     (T : Videolib.Frames.Orientation; X, Y : Natural; SX, SY : out Natural)
   is
      VW : constant := 4;
      VH : constant := 3;
      Mirrored : constant Boolean := T in Videolib.Frames.Mirror .. Videolib.Frames.Mirror_Rotate_270;
      Turns    : constant Natural :=
        (case T is
            when Videolib.Frames.Upright | Videolib.Frames.Mirror => 0,
            when Videolib.Frames.Rotate_90 | Videolib.Frames.Mirror_Rotate_90 => 1,
            when Videolib.Frames.Rotate_180 | Videolib.Frames.Mirror_Rotate_180 => 2,
            when others => 3);
      --  Undo the turns one quarter (clockwise) at a time, then the mirror.
      CX : Natural := X;
      CY : Natural := Y;
      W  : Natural := (if Turns mod 2 = 1 then VH else VW);
      H  : Natural := (if Turns mod 2 = 1 then VW else VH);
   begin
      for K in 1 .. Turns loop
         --  Output (CX, CY) of a clockwise turn of a W' x H' picture comes from (CY, H' - 1 - CX), where the
         --  picture before the turn is H x W of the current one.
         declare
            Before_W : constant Natural := H;
            Before_H : constant Natural := W;
            NX       : constant Natural := CY;
            NY       : constant Natural := Before_H - 1 - CX;
         begin
            CX := NX;
            CY := NY;
            W := Before_W;
            H := Before_H;
         end;
      end loop;
      if Mirrored then
         CX := W - 1 - CX;
      end if;
      SX := CX + 1;
      SY := CY + 1;
   end Expected_Source;

   function Cropped (F : Videolib.Frames.Frame; T : Videolib.Frames.Orientation; Aspect : Ratio := (1, 1))
      return Videolib.Frames.Frame
   is
      Info : Videolib.Frames.Frame_Info := Videolib.Frames.Info (F);
   begin
      Info.Crop_Left := 1;
      Info.Crop_Top := 1;
      Info.Visible_Width := 4;
      Info.Visible_Height := 3;
      Info.Display := T;
      Info.Aspect_Known := Aspect /= (1, 1);
      Info.Sample_Aspect := Aspect;
      return With_Info (F, Info);
   end Cropped;

   procedure Geometry (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Coded  : constant Videolib.Frames.Frame := Make_Frame (RGB_24, 6, 5, Position_Fill'Access);
      Image  : Imagelib.Image;
      Report : Render_Report;
      S      : Status_Code;
   begin
      for Turn in Videolib.Frames.Orientation loop
         declare
            Swap   : constant Boolean := Videolib.Frames.Swaps_Axes (Turn);
            All_Ok : Boolean := True;
            SX, SY : Natural;
         begin
            Render_Ok (Cropped (Coded, Turn), Image, Report, Turn'Image);
            Check (Image.Width = (if Swap then 3 else 4) and then Image.Height = (if Swap then 4 else 3),
                   Turn'Image & ": oriented size");
            for Y in 0 .. Image.Height - 1 loop
               for X in 0 .. Image.Width - 1 loop
                  Expected_Source (Turn, X, Y, SX, SY);
                  All_Ok := All_Ok and then Pixel (Image, X, Y, 0) = Position_Fill (1, SX, SY)
                    and then Pixel (Image, X, Y, 1) = Position_Fill (2, SX, SY);
               end loop;
            end loop;
            Check (All_Ok, Turn'Image & ": cropped and oriented pixels");
         end;
      end loop;

      --  Orientation can be switched off.
      declare
         O : Render_Options := Default_Options;
      begin
         O.Orient := False;
         Render_Ok (Cropped (Coded, Videolib.Frames.Rotate_90), Image, Report, "not oriented", O);
         Check (Image.Width = 4 and then Pixel (Image, 0, 0, 0) = Position_Fill (1, 1, 1), "stored orientation kept");
      end;

      --  Sample aspect: the width carries it; a quarter turn swaps the sides; the pixels are Imagelib.Scale's.
      declare
         Upright_Image : Imagelib.Image;
         O : Render_Options := Default_Options;
      begin
         O.Correct_Aspect := False;
         Render_Ok (Cropped (Coded, Videolib.Frames.Upright, (2, 1)), Upright_Image, Report, "aspect off", O);
         Check (Upright_Image.Width = 4, "aspect not applied when off");
         Render_Ok (Cropped (Coded, Videolib.Frames.Upright, (2, 1)), Image, Report, "2:1");
         Check (Image.Width = 8 and then Image.Height = 3, "2:1 doubles the width");
         Check (Image.Pixels = Imagelib.Scale (Upright_Image, 8, 3).Pixels, "2:1 scaled by Imagelib.Scale");
         Render_Ok (Cropped (Coded, Videolib.Frames.Upright, (1, 2)), Image, Report, "1:2");
         Check (Image.Width = 2 and then Image.Height = 3, "1:2 halves the width");
         Render_Ok (Cropped (Coded, Videolib.Frames.Upright, (16, 11)), Image, Report, "16:11");
         Check (Image.Width = 6, "16:11 rounds 5.82 to 6");
         Render_Ok (Cropped (Coded, Videolib.Frames.Rotate_90, (2, 1)), Image, Report, "rotated 2:1");
         Check (Image.Width = 3 and then Image.Height = 8, "a quarter turn swaps the corrected sides");
      end;

      --  Fit, no-upscale and exact sizes.
      declare
         O : Render_Options := Default_Options;
         Plain : Imagelib.Image;
      begin
         Render_Ok (Cropped (Coded, Videolib.Frames.Upright), Plain, Report, "plain");
         O.Mode := Fit_Within;
         O.Width := 100;
         O.Height := 100;
         Render_Ok (Cropped (Coded, Videolib.Frames.Upright), Image, Report, "fit, no upscale", O);
         Check (Image.Width = 4 and then Image.Height = 3 and then Image.Pixels = Plain.Pixels, "not enlarged");
         O.Upscale := True;
         Render_Ok (Cropped (Coded, Videolib.Frames.Upright), Image, Report, "fit, upscale", O);
         Check (Image.Width = 100 and then Image.Height = 75, "enlarged to the box");
         Check (Image.Pixels = Imagelib.Scale (Plain, 100, 75).Pixels, "enlarged by Imagelib.Scale");
         O.Upscale := False;
         O.Width := 2;
         O.Height := 10;
         Render_Ok (Cropped (Coded, Videolib.Frames.Upright), Image, Report, "fit, shrink", O);
         Check (Image.Width = 2 and then Image.Height = 2, "width-limited, 1.5 rounds up");
         O.Width := 10;
         O.Height := 1;
         Render_Ok (Cropped (Coded, Videolib.Frames.Upright), Image, Report, "fit, height-limited", O);
         Check (Image.Width = 1 and then Image.Height = 1, "height-limited");
         O.Mode := Exact_Size;
         O.Width := 7;
         O.Height := 5;
         Render_Ok (Cropped (Coded, Videolib.Frames.Upright), Image, Report, "exact", O);
         Check (Image.Width = 7 and then Image.Height = 5 and then Image.Pixels = Imagelib.Scale (Plain, 7, 5).Pixels,
                "exact size");
         declare
            W, H : Natural;
         begin
            Output_Size (Videolib.Frames.Info (Cropped (Coded, Videolib.Frames.Rotate_270, (2, 1))),
                         Default_Options, W, H, S);
            Check (S = Ok and then W = 3 and then H = 8, "Output_Size predicts the render");
         end;
      end;
   end Geometry;

   ----------------------------------------------------------------------------------------------------------
   --  M8-03
   ----------------------------------------------------------------------------------------------------------

   function Alpha_Fill (Plane, X, Y : Natural) return Natural is
     (case Plane is
         when 1 => 200,
         when 2 => 30 + X,
         when 3 => 90 + Y,
         when others => (if X = 0 then 0 elsif X = 1 then 128 else 255));

   procedure Imagelib_Layout (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Image   : Imagelib.Image;
      Back    : Imagelib.Image;
      Report  : Render_Report;
      Outcome : Imagelib.Outcome;
   begin
      --  Straight alpha: a transparent pixel keeps its colour.
      Render_Ok (Make_Frame (RGBA_32, 3, 2, Alpha_Fill'Access), Image, Report, "RGBA");
      Check (Pixel (Image, 0, 0, 3) = 0 and then Pixel (Image, 0, 0, 0) = 200, "transparent keeps its colour");
      Check (Pixel (Image, 1, 1, 3) = 128 and then Pixel (Image, 1, 1, 2) = 91, "half alpha straight");
      --  The image is an Imagelib.Image as imagelib itself makes them: PNG round trip.
      Imagelib.Decode (Imagelib.Encoding.To_PNG (Image), Back, Outcome);
      Check (Outcome = Imagelib.Decoded and then Back.Width = 3 and then Back.Height = 2
             and then Back.Pixels = Image.Pixels, "PNG round trip through imagelib");

      --  Opaque formats are opaque.
      Render_Ok (Make_Frame (YUV420_8, 3, 2, Gradient_Fill'Access), Image, Report, "YUV");
      declare
         Opaque : Boolean := True;
      begin
         for K in 0 .. 5 loop
            Opaque := Opaque and then Image.Pixels.Element (4 * K + 3) = 255;
         end loop;
         Check (Opaque, "alpha 255 for YCbCr");
      end;

      --  A GIF frame end to end: the decoder's RGBA canvas renders unchanged.
      declare
         R : Videolib.Readers.Reader;
         D : Videolib.Decoders.Decoder;
         P : Videolib.Packets.Packet;
         F : Videolib.Frames.Frame;
         S : Status_Code;
         Found : Boolean;
         Data : constant Byte_Array :=
           Videolib_Fixtures.GIF.Encode (Videolib_Fixtures.GIF_Set.Local_Palette_Animation);
      begin
         Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Videolib.Limits.Default_Limits, S);
         Videolib.Decoders.Configure
           (D, Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (R), Videolib.Readers.Selected_Video (R), Found),
            GIF, Videolib.Limits.Default_Limits, S, Workers => 1);
         Videolib.Readers.Next_Packet (R, P, S);
         Videolib.Decoders.Submit (D, P, S);
         Videolib.Decoders.Receive (D, F, S);
         Check_Status (S, Ok, "GIF frame");
         Render_Ok (F, Image, Report, "GIF render");
         declare
            Same : Boolean := True;
            I    : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (F);
         begin
            for Y in 0 .. I.Visible_Height - 1 loop
               for X in 0 .. 4 * I.Visible_Width - 1 loop
                  Same := Same and then Natural (Image.Pixels.Element (4 * I.Visible_Width * Y + X))
                    = Videolib.Frames.Sample (F, 1, X, Y);
               end loop;
            end loop;
            Check (Same, "GIF canvas rendered byte for byte");
         end;
      end;

      --  A decoded Y4M frame end to end.
      declare
         R : Videolib.Readers.Reader;
         D : Videolib.Decoders.Decoder;
         P : Videolib.Packets.Packet;
         F : Videolib.Frames.Frame;
         S : Status_Code;
         Found : Boolean;
         Track : Videolib.Tracks.Track_Info;
      begin
         Videolib.Readers.Open_Memory
           (R, Videolib_Fixtures.Y4M_Stream (32, 24, "420jpeg", 25, 1, 1, Videolib_Fixtures.Bars),
            Videolib.Readers.Default_Options, Videolib.Limits.Default_Limits, S);
         Track := Videolib.Metadata.Find_Track
           (Videolib.Readers.Inspect (R), Videolib.Readers.Selected_Video (R), Found);
         Videolib.Decoders.Configure (D, Track, Y4M, Videolib.Limits.Default_Limits, S, Workers => 1);
         Videolib.Readers.Next_Packet (R, P, S);
         Videolib.Decoders.Submit (D, P, S);
         Videolib.Decoders.Receive (D, F, S);
         Render_Ok (F, Image, Report, "Y4M render");
         Check (Image.Width = 32 and then Image.Height = 24, "Y4M frame size");
      end;
   end Imagelib_Layout;

   procedure Caller_Buffer (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      F      : constant Videolib.Frames.Frame := Make_Frame (RGB_24, 3, 2, Gradient_Fill'Access);
      Image  : Imagelib.Image;
      Report : Render_Report;
      S      : Status_Code;
      Target : Byte_Array (1 .. 40) := [others => 99];
   begin
      Render_Ok (F, Image, Report, "reference");
      Render_To (F, Target, 16, Report, S);
      Check_Status (S, Ok, "Render_To");
      Check (Target (13 .. 16) = [99, 99, 99, 99], "the gap after row 0 untouched");
      declare
         Same : Boolean := True;
      begin
         for Row in 0 .. 1 loop
            for K in 0 .. 11 loop
               Same := Same and then Target (1 + Byte_Offset (16 * Row + K)) = Image.Pixels.Element (12 * Row + K);
            end loop;
         end loop;
         Check (Same, "rows at the caller's stride");
      end;
      Check (Target (29 .. 40) = [29 .. 40 => 99], "bytes after the last row untouched");
      Target := [others => 99];
      Render_To (F, Target, 11, Report, S);
      Check_Status (S, Invalid_Argument, "stride below a row");
      Check (Has (Report.Diagnostics, Videolib.Diagnostics.Render_Bad_Request), "bad stride diagnosed");
      Render_To (F, Target (1 .. 27), 16, Report, S);
      Check_Status (S, Invalid_Argument, "storage too small");
      Check (Target = [1 .. 40 => 99], "nothing written on refusal");
   end Caller_Buffer;

   --  M18-04: Render_To writes 8-bit planar YCbCr and gray frames directly into the caller's rows; every pixel
   --  must equal the general path's (Render) for every size parity, crop, chroma siting, filter, range and
   --  matrix, and the bytes between and after rows stay untouched.
   procedure Direct_Rendering (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      type Format_List is array (Positive range <>) of Pixel_Format;
      Formats  : constant Format_List := [YUV420_8, YUV422_8, YUV444_8, Gray_8];
      type Size is record
         W, H : Positive;
      end record;
      type Size_List is array (Positive range <>) of Size;
      Sizes    : constant Size_List := [(1, 1), (2, 2), (3, 2), (17, 9), (33, 18), (64, 7)];
      Matrices : constant Matrix_List := [BT601_Matrix, BT709_Matrix, YCgCo_Matrix, Unknown_Matrix];
      Checked  : Natural := 0;

      function Busy_Fill (Plane, X, Y : Natural) return Natural is ((Plane * 97 + X * 31 + Y * 57 + X * Y) mod 256);
   begin
      for Format of Formats loop
         for Dimensions of Sizes loop
            for Location in Chroma_Location loop
               for Filter in Chroma_Filter loop
                  for Sample_Range in Limited_Range .. Full_Range loop
                     for Matrix of Matrices loop
                        for Crop in Boolean loop
                           declare
                              Colour : constant Colour_Description :=
                                (Unspecified with delta Sample_Range => Sample_Range, Matrix => Matrix,
                                 Location => Location);
                              F      : Videolib.Frames.Frame :=
                                Make_Frame (Format, Dimensions.W, Dimensions.H, Busy_Fill'Unrestricted_Access,
                                            Colour => Colour);
                              Info   : Videolib.Frames.Frame_Info := Videolib.Frames.Info (F);
                              Options : constant Render_Options := (Default_Options with delta Chroma => Filter);
                              Image  : Imagelib.Image;
                              Report : Render_Report;
                              S      : Status_Code;
                           begin
                              if Crop and then Dimensions.W > 2 and then Dimensions.H > 2 then
                                 Info.Crop_Left := 1;
                                 Info.Crop_Top := 1;
                                 Info.Visible_Width := Dimensions.W - 2;
                                 Info.Visible_Height := Dimensions.H - 2;
                                 F := With_Info (F, Info);
                              end if;
                              Render (F, Image, Report, S, Options);
                              Check_Status (S, Ok, "general render");
                              declare
                                 W      : constant Positive := Image.Width;
                                 H      : constant Positive := Image.Height;
                                 Stride : constant Byte_Count := Byte_Count (4 * W + 5);
                                 Target : Byte_Array (1 .. Byte_Offset (Stride) * Byte_Offset (H) + 3) :=
                                   [others => 77];
                                 Same   : Boolean := True;
                                 Gaps   : Boolean := True;
                              begin
                                 Render_To (F, Target, Stride, Report, S, Options);
                                 Check_Status (S, Ok, "direct render");
                                 for Row in 0 .. H - 1 loop
                                    for K in 0 .. 4 * W - 1 loop
                                       Same := Same and then Target (1 + Byte_Offset (Byte_Count (Row) * Stride
                                                                                    + Byte_Count (K)))
                                         = Image.Pixels.Element (4 * W * Row + K);
                                    end loop;
                                    for K in 4 * W .. Natural (Stride) - 1 loop
                                       Gaps := Gaps and then Target (1 + Byte_Offset (Byte_Count (Row) * Stride
                                                                                    + Byte_Count (K))) = 77;
                                    end loop;
                                 end loop;
                                 Gaps := Gaps and then Target (Target'Last - 2 .. Target'Last) = [77, 77, 77];
                                 Check (Same and then Gaps,
                                        Format'Image & Dimensions.W'Image & "x" & Dimensions.H'Image & " "
                                        & Location'Image & " " & Filter'Image & " " & Sample_Range'Image & " "
                                        & Matrix'Image & (if Crop then " cropped" else "")
                                        & (if Same then "" else ": pixels differ") & (if Gaps then "" else ": gaps"));
                                 Checked := Checked + 1;
                              end;
                           end;
                        end loop;
                     end loop;
                  end loop;
               end loop;
            end loop;
         end loop;
      end loop;
      Check (Checked = 4 * 6 * 7 * 2 * 2 * 4 * 2, "every combination rendered:" & Checked'Image);
   end Direct_Rendering;

   ----------------------------------------------------------------------------------------------------------
   --  M8-04
   ----------------------------------------------------------------------------------------------------------

   procedure Refusals (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      F      : constant Videolib.Frames.Frame := Make_Frame (YUV420_8, 16, 16, Gradient_Fill'Access);
      Image  : Imagelib.Image;
      Report : Render_Report;
      S      : Status_Code;
      O      : Render_Options;
      Info   : Videolib.Frames.Frame_Info;
      Bounds : Videolib.Limits.Limit_Set;

      procedure Expect
        (Item : Videolib.Frames.Frame; Want : Status_Code; Code : Videolib.Diagnostics.Diagnostic_Code;
         Label : String; Options : Render_Options := Default_Options;
         Limits : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits) is
      begin
         Render (Item, Image, Report, S, Options, Limits);
         Check_Status (S, Want, Label);
         Check (Has (Report.Diagnostics, Code), Label & ": diagnosed");
         Check (Image.Width = 0 and then Image.Pixels.Is_Empty, Label & ": no partial image");
      end Expect;
   begin
      --  Invalid geometry and options.
      Info := Videolib.Frames.Info (F);
      Info.Crop_Left := 10;
      Info.Visible_Width := 8;
      Expect (With_Info (F, Info), Invalid_Argument, Videolib.Diagnostics.Render_Bad_Request,
              "crop beyond the picture");
      O := Default_Options;
      O.Mode := Fit_Within;
      Expect (F, Invalid_Argument, Videolib.Diagnostics.Render_Bad_Request, "zero box", O);

      --  HDR and interlace.
      Info := Videolib.Frames.Info (F);
      Info.Colour.Transfer := PQ_Transfer;
      O := Default_Options;
      O.HDR := Refuse_HDR;
      Expect (With_Info (F, Info), Unsupported_Feature, Videolib.Diagnostics.Render_HDR, "PQ refused on request", O);
      O.HDR := Videolib.Rendering.Keep_HDR;
      Render (With_Info (F, Info), Image, Report, S, O);
      Check (S = Ok and then Has (Report.Diagnostics, Videolib.Diagnostics.Render_HDR), "PQ accepted on request");
      Info.Colour.Transfer := HLG_Transfer;
      O.HDR := Refuse_HDR;
      Expect (With_Info (F, Info), Unsupported_Feature, Videolib.Diagnostics.Render_HDR, "HLG refused on request", O);
      Info := Videolib.Frames.Info (F);
      Info.Interlaced := True;
      Render (With_Info (F, Info), Image, Report, S);
      Check (S = Ok and then Has (Report.Diagnostics, Videolib.Diagnostics.Render_Interlaced),
             "interlaced pictures are rendered with their fields interleaved, and reported");
      O := Default_Options;
      O.Interlace := Refuse_Interlaced;
      Render (With_Info (F, Info), Image, Report, S, O);
      Check (S = Unsupported_Feature and then Has (Report.Diagnostics, Videolib.Diagnostics.Render_Interlaced),
             "interlaced pictures are refused on request");

      --  An explicit matrix that is not converted gets no fallback; primaries are reported, not converted.
      Info := Videolib.Frames.Info (F);
      Info.Colour.Matrix := BT2020_CL_Matrix;
      Info.Colour.Matrix_Source := From_Codec;
      Expect (With_Info (F, Info), Unsupported_Feature, Videolib.Diagnostics.Colour_Unsupported, "BT.2020 CL");
      Info := Videolib.Frames.Info (F);
      Info.Colour.Primaries := BT2020_Primaries;
      Render (With_Info (F, Info), Image, Report, S);
      Check (S = Ok and then Has (Report.Diagnostics, Videolib.Diagnostics.Render_Primaries_Kept), "primaries kept");

      --  Limits, budgets and cancellation.
      Bounds := Videolib.Limits.Default_Limits;
      Bounds.Max_Frame_Pixels := 100;
      Expect (F, Over_Limit, Videolib.Diagnostics.Generic_Limit, "picture beyond Max_Frame_Pixels", Limits => Bounds);
      O := Default_Options;
      O.Mode := Exact_Size;
      O.Width := 9_000;
      O.Height := 2;
      Expect (F, Over_Limit, Videolib.Diagnostics.Generic_Limit, "output beyond Max_Side", O);
      Bounds := Videolib.Limits.Default_Limits;
      Bounds.Max_Session_Memory := 1_000;
      Expect (F, Over_Limit, Videolib.Diagnostics.Memory_Limit, "memory budget", Limits => Bounds);
      Bounds := Videolib.Limits.Default_Limits;
      Bounds.Max_Work_Units := 100;
      Expect (F, Over_Limit, Videolib.Diagnostics.Work_Limit, "work budget", Limits => Bounds);
      O := Default_Options;
      O.Mode := Exact_Size;
      O.Width := 64;
      O.Height := 64;
      Bounds := Videolib.Limits.Default_Limits;
      Bounds.Max_Work_Units := 300;
      Expect (F, Over_Limit, Videolib.Diagnostics.Work_Limit, "scaling charged before Imagelib.Scale", O, Bounds);
      O := Default_Options;
      O.Token := Videolib.Limits.New_Token;
      Videolib.Limits.Cancel (O.Token);
      Expect (F, Cancelled, Videolib.Diagnostics.Cancelled_By_Caller, "cancelled", O);
   end Refusals;

   ------------------------------------------------------------------------------------------------------------
   --  M25-02: high dynamic range. The reference is written from the formulas of SMPTE ST 2084, BT.2100, BT.2390 and
   --  IEC 61966-2-1 in floating point and shares nothing with the library, which works in whole numbers.

   type Triple is array (1 .. 3) of Long_Float;
   type Square is array (1 .. 3) of Triple;
   type Points is array (1 .. 3, 1 .. 2) of Long_Float;

   function "**" (Left, Right : Long_Float) return Long_Float renames Ada.Numerics.Long_Elementary_Functions."**";

   --  Light in cd/m2 of a PQ value, and back.
   function PQ_Light (E : Long_Float) return Long_Float is
      P : constant Long_Float := E ** (32.0 / 2523.0);
   begin
      return 10_000.0 * (Long_Float'Max (P - 0.835_937_5, 0.0) / (18.851_562_5 - 18.687_5 * P)) ** (16_384.0 / 2610.0);
   end PQ_Light;

   function PQ_Value (Light : Long_Float) return Long_Float is
      P : constant Long_Float := (Light / 10_000.0) ** (2610.0 / 16_384.0);
   begin
      return ((0.835_937_5 + 18.851_562_5 * P) / (1.0 + 18.687_5 * P)) ** (2523.0 / 32.0);
   end PQ_Value;

   function "*" (Left : Square; Right : Triple) return Triple is
     [for I in 1 .. 3 => Left (I) (1) * Right (1) + Left (I) (2) * Right (2) + Left (I) (3) * Right (3)];

   --  The solution of M * X = Y by Cramer's rule.
   function Solve (M : Square; Y : Triple) return Triple is
      function Det (N : Square) return Long_Float is
        (N (1) (1) * (N (2) (2) * N (3) (3) - N (2) (3) * N (3) (2))
         - N (1) (2) * (N (2) (1) * N (3) (3) - N (2) (3) * N (3) (1))
         + N (1) (3) * (N (2) (1) * N (3) (2) - N (2) (2) * N (3) (1)));
      Result : Triple;
   begin
      for C in 1 .. 3 loop
         declare
            N : Square := M;
         begin
            for I in 1 .. 3 loop
               N (I) (C) := Y (I);
            end loop;
            Result (C) := Det (N) / Det (M);
         end;
      end loop;
      return Result;
   end Solve;

   --  Linear RGB of these primaries, white D65, to CIE XYZ.
   function To_XYZ (P : Points) return Square is
      White  : constant Triple := [0.3127 / 0.3290, 1.0, (1.0 - 0.3127 - 0.3290) / 0.3290];
      Result : Square :=
        [[P (1, 1), P (2, 1), P (3, 1)],
         [P (1, 2), P (2, 2), P (3, 2)],
         [for C in 1 .. 3 => 1.0 - P (C, 1) - P (C, 2)]];
      Scale  : constant Triple := Solve (Result, White);
   begin
      for I in 1 .. 3 loop
         for C in 1 .. 3 loop
            Result (I) (C) := Result (I) (C) * Scale (C);
         end loop;
      end loop;
      return Result;
   end To_XYZ;

   BT709_Points  : constant Points := [[0.640, 0.330], [0.300, 0.600], [0.150, 0.060]];
   P3_Points     : constant Points := [[0.680, 0.320], [0.265, 0.690], [0.150, 0.060]];
   BT2020_Points : constant Points := [[0.708, 0.292], [0.170, 0.797], [0.131, 0.046]];

   --  R'G'B' from 0 to 1 of a limited-range 10-bit sample with the BT.2020 matrix.
   function Signal (Y, U, V : Natural) return Triple is
      L  : constant Long_Float := (Long_Float (Y) - 64.0) / 876.0;
      B  : constant Long_Float := (Long_Float (U) - 512.0) / 896.0;
      R  : constant Long_Float := (Long_Float (V) - 512.0) / 896.0;
      Kr : constant := 0.2627;
      Kb : constant := 0.0593;
      Kg : constant := 1.0 - Kr - Kb;
      E  : constant Triple :=
        [L + 2.0 * (1.0 - Kr) * R,
         L - 2.0 * Kb * (1.0 - Kb) / Kg * B - 2.0 * Kr * (1.0 - Kr) / Kg * R,
         L + 2.0 * (1.0 - Kb) * B];
   begin
      return [for I in 1 .. 3 => Long_Float'Min (Long_Float'Max (E (I), 0.0), 1.0)];
   end Signal;

   --  The sRGB value from 0 to 255 of R'G'B', not rounded.
   function Mapped (E : Triple; HLG : Boolean; From_XYZ, Primaries : Square; Peak : Long_Float) return Triple is
      White  : constant := 203.0;
      Light  : Triple;
      Top    : Long_Float;
      Gain   : Long_Float := 1.0;
      Result : Triple;
   begin
      if HLG then
         declare
            A     : constant := 0.178_832_77;
            B     : constant := 0.284_668_92;
            C     : constant := 0.559_910_73;
            Scene : constant Triple :=
              [for I in 1 .. 3 =>
                 (if E (I) <= 0.5 then E (I) ** 2 / 3.0
                  else (Ada.Numerics.Long_Elementary_Functions.Exp ((E (I) - C) / A) + B) / 12.0)];
            Y     : constant Long_Float := 0.2627 * Scene (1) + 0.6780 * Scene (2) + 0.0593 * Scene (3);
         begin
            Light := [for I in 1 .. 3 => (if Y > 0.0 then 1000.0 * Scene (I) * Y ** 0.2 else 0.0)];
         end;
      else
         Light := [for I in 1 .. 3 => PQ_Light (E (I))];
      end if;
      Light := Solve (From_XYZ, Primaries * Light);
      Light := [for I in 1 .. 3 => Long_Float'Max (Light (I), 0.0)];
      Top := Long_Float'Max (Light (1), Long_Float'Max (Light (2), Light (3)));
      if Top > 0.0 then
         declare
            Source : constant Long_Float := PQ_Value (Peak);
            Limit  : constant Long_Float := PQ_Value (White) / Source;
            Knee   : constant Long_Float := 1.5 * Limit - 0.5;
            Value  : constant Long_Float := PQ_Value (Long_Float'Min (Top, Peak)) / Source;
            T      : constant Long_Float := (if Knee < 1.0 then (Value - Knee) / (1.0 - Knee) else 0.0);
         begin
            if Value >= Knee and then Knee < 1.0 then
               Gain := PQ_Light
                 (Source * ((2.0 * T ** 3 - 3.0 * T ** 2 + 1.0) * Knee + (T ** 3 - 2.0 * T ** 2 + T) * (1.0 - Knee)
                            + (3.0 * T ** 2 - 2.0 * T ** 3) * Limit)) / Top;
            end if;
         end;
      end if;
      for I in 1 .. 3 loop
         declare
            V : constant Long_Float := Long_Float'Min (Light (I) * Gain / White, 1.0);
         begin
            Result (I) := 255.0 * (if V <= 0.003_130_8 then 12.92 * V else 1.055 * V ** (1.0 / 2.4) - 0.055);
         end;
      end loop;
      return Result;
   end Mapped;

   --  Greys along the first row, then colours all over the cube.
   function HDR_Sample (Plane, X, Y : Natural) return Natural is
     (if Y = 0 then (if Plane = 1 then 64 + X * 876 / 95 else 512)
      elsif Plane = 1 then 64 + (X * 61 + Y * 173) mod 877
      elsif Plane = 2 then 512 - 112 + (X * 29 + Y * 7) mod 225
      else 512 - 112 + (X * 11 + Y * 41) mod 225);

   function HDR_Frame
     (Transfer  : Transfer_Characteristics;
      Primaries : Colour_Primaries;
      Light     : Light_Metadata := (others => <>);
      W         : Positive := 96;
      H         : Positive := 64) return Videolib.Frames.Frame
   is
      F    : constant Videolib.Frames.Frame :=
        Make_Frame (YUV444_16, W, H, HDR_Sample'Access, Depth => 10,
                    Colour => (Matrix    => BT2020_NCL_Matrix,
                               Primaries => Primaries,
                               Transfer  => Transfer,
                               Sample_Range => Limited_Range,
                               others    => <>));
      Info : Videolib.Frames.Frame_Info := Videolib.Frames.Info (F);
   begin
      Info.Light := Light;
      return With_Info (F, Info);
   end HDR_Frame;

   Content_4000 : constant Light_Metadata := (Content => (True, 4000, 400), others => <>);
   Mastered_600 : constant Light_Metadata :=
     (Mastering => (Known => True, Maximum => 6_000_000, others => <>), others => <>);

   procedure Tone_Mapping (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      To_709 : constant Square := To_XYZ (BT709_Points);

      procedure Compare
        (Transfer  : Transfer_Characteristics;
         Primaries : Colour_Primaries;
         Source    : Points;
         Light     : Light_Metadata;
         Peak      : Long_Float;
         Label     : String)
      is
         Image  : Imagelib.Image;
         Report : Render_Report;
         XYZ    : constant Square := To_XYZ (Source);
         Worst  : Natural := 0;
         Off    : Natural := 0;
      begin
         Render_Ok (HDR_Frame (Transfer, Primaries, Light), Image, Report, Label);
         Check (Has (Report.Diagnostics, Videolib.Diagnostics.Render_HDR), Label & ": reported");
         for Y in 0 .. 63 loop
            for X in 0 .. 95 loop
               declare
                  Want : constant Triple :=
                    Mapped (Signal (HDR_Sample (1, X, Y), HDR_Sample (2, X, Y), HDR_Sample (3, X, Y)),
                            Transfer = HLG_Transfer, To_709, XYZ, Peak);
               begin
                  for C in 1 .. 3 loop
                     declare
                        Gap : constant Natural := abs (Pixel (Image, X, Y, C - 1) - Integer (Want (C)));
                     begin
                        Worst := Natural'Max (Worst, Gap);
                        Off := Off + Boolean'Pos (Gap > 0);
                     end;
                  end loop;
                  Check (Pixel (Image, X, Y, 3) = 255, Label & ": opaque");
               end;
            end loop;
         end loop;
         Check (Worst <= 1, Label & ": at most one off the formulas, not" & Worst'Image);
         Check (Off * 50 <= 96 * 64 * 3, Label & ": all but one in 50 equal, differing" & Off'Image);
      end Compare;
   begin
      Compare (PQ_Transfer, BT2020_Primaries, BT2020_Points, (others => <>), 1000.0, "PQ without light levels");
      Compare (PQ_Transfer, BT2020_Primaries, BT2020_Points, Content_4000, 4000.0, "PQ, content of 4000 cd/m2");
      Compare (PQ_Transfer, Unknown_Primaries, BT2020_Points, Mastered_600, 600.0, "PQ graded at 600 cd/m2");
      Compare (PQ_Transfer, Display_P3_Primaries, P3_Points, (others => <>), 1000.0, "PQ in P3");
      Compare (PQ_Transfer, BT709_Primaries, BT709_Points, (others => <>), 1000.0, "PQ in BT.709");
      Compare (HLG_Transfer, BT2020_Primaries, BT2020_Points, (others => <>), 1000.0, "HLG");
      Compare (HLG_Transfer, BT2020_Primaries, BT2020_Points, Content_4000, 1000.0, "HLG has a peak of its own");
   end Tone_Mapping;

   --  Every way to render an HDR frame says so, and the number of tasks and the target make no difference.
   procedure HDR_Policies (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      O             : Render_Options;
      Image, Again  : Imagelib.Image;
      Report        : Render_Report;
      Deep          : Videolib.Frames.Frame;
      S             : Status_Code;
   begin
      for Transfer in Transfer_Characteristics when Transfer in PQ_Transfer | HLG_Transfer loop
         declare
            F : constant Videolib.Frames.Frame := HDR_Frame (Transfer, BT2020_Primaries);
         begin
            for Policy in HDR_Policy loop
               O := (Default_Options with delta HDR => Policy);
               Render (F, Image, Report, S, O);
               Check (S = (if Policy = Refuse_HDR then Unsupported_Feature else Ok), Policy'Image & S'Image);
               Check (Has (Report.Diagnostics, Videolib.Diagnostics.Render_HDR), Policy'Image & " is reported");
               if Policy = Keep_HDR then
                  Check (abs (Pixel (Image, 95, 0, 0) - 255) <= 1 and then abs (Pixel (Image, 48, 0, 1) - 129) <= 1,
                         "code values kept" & Pixel (Image, 48, 0, 1)'Image);
               end if;
            end loop;
            Render_Deep (F, Deep, Report, S);
            Check_Status (S, Ok, "deep");
            Check (Videolib.Frames.Info (Deep).Colour.Transfer = Transfer, "deep frames name their transfer");
         end;
      end loop;
      declare
         F      : constant Videolib.Frames.Frame := HDR_Frame (PQ_Transfer, BT2020_Primaries, W => 640, H => 402);
         Target : Byte_Array (1 .. 2600 * 402) := [others => 7];
         Same   : Boolean := True;
      begin
         Render_Ok (F, Image, Report, "one task", (Default_Options with delta Workers => 1));
         for Workers in 2 .. 8 loop
            Render_Ok (F, Again, Report, "tasks", (Default_Options with delta Workers => Workers));
            Check (Again.Pixels = Image.Pixels, Workers'Image & " tasks give the same picture");
         end loop;
         Render_To (F, Target, 2600, Report, S);
         Check_Status (S, Ok, "into caller storage");
         for Y in 0 .. 401 loop
            for X in 0 .. 2599 loop
               Same := Same
                 and then Natural (Target (1 + Byte_Offset (2600 * Y + X)))
                          = (if X < 2560 then Pixel (Image, X / 4, Y, X mod 4) else 7);
            end loop;
         end loop;
         Check (Same, "Render_To gives the picture of Render and leaves the padding");
      end;
   end HDR_Policies;

   --  Component C of pixel (X, Y) of an RGBA_64 frame.
   type Deep_Pixels is array (Natural range <>, Natural range <>, Natural range <>) of Natural;

   function Deep_Values (F : Videolib.Frames.Frame) return Deep_Pixels is
      Info   : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (F);
      Result : Deep_Pixels (0 .. Info.Visible_Width - 1, 0 .. Info.Visible_Height - 1, 0 .. 3);

      procedure Take (Data : Byte_Array; Layout : Plane_Layout) is
      begin
         for Y in Result'Range (2) loop
            for X in Result'Range (1) loop
               for C in 0 .. 3 loop
                  declare
                     At_Byte : constant Byte_Offset :=
                       Data'First + Byte_Offset (Byte_Count (Y) * Layout.Stride) + Byte_Offset (8 * X + 2 * C);
                  begin
                     Result (X, Y, C) := Natural (Data (At_Byte)) + 256 * Natural (Data (At_Byte + 1));
                  end;
               end loop;
            end loop;
         end loop;
      end Take;
   begin
      Check (Info.Layout.Format = RGBA_64, "a deep frame is RGBA_64");
      Videolib.Frames.Read_Plane (F, 1, Take'Access);
      return Result;
   end Deep_Values;

   procedure Deep_Rendering (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      F      : constant Videolib.Frames.Frame := HDR_Frame (PQ_Transfer, BT2020_Primaries, Content_4000);
      Info   : Videolib.Frames.Frame_Info := Videolib.Frames.Info (F);
      Deep   : Videolib.Frames.Frame;
      Report : Render_Report;
      S      : Status_Code;
      type Size_List is array (1 .. 4) of Positive;
      Widths  : constant Size_List := [48, 33, 150, 1];
      Heights : constant Size_List := [32, 50, 100, 1];
   begin
      Render_Deep (F, Deep, Report, S);
      Check_Status (S, Ok, "deep");
      Check (Videolib.Frames.Info (Deep).Light = Content_4000, "light levels stay");
      declare
         Upright : constant Deep_Pixels := Deep_Values (Deep);
         Worst   : Long_Float := 0.0;
      begin
         for Y in 0 .. 63 loop
            for X in 0 .. 95 loop
               declare
                  Want : constant Triple := Signal (HDR_Sample (1, X, Y), HDR_Sample (2, X, Y), HDR_Sample (3, X, Y));
               begin
                  for C in 1 .. 3 loop
                     Worst := Long_Float'Max
                       (Worst, abs (65_535.0 * Want (C) - Long_Float (Upright (X, Y, C - 1))));
                  end loop;
                  Check (Upright (X, Y, 3) = 65_535, "opaque");
               end;
            end loop;
         end loop;
         Check (Worst <= 1.0, "deep values within one of the formula, not" & Worst'Image);
         Info.Display := Videolib.Frames.Rotate_180;
         Render_Deep (With_Info (F, Info), Deep, Report, S);
         Check_Status (S, Ok, "deep, turned");
         declare
            Turned : constant Deep_Pixels := Deep_Values (Deep);
         begin
            Check ((for all X in 0 .. 95 =>
                      (for all Y in 0 .. 63 =>
                         (for all C in 0 .. 3 => Turned (X, Y, C) = Upright (95 - X, 63 - Y, C)))),
                   "the turned picture");
         end;
      end;
      --  Scaling: as Imagelib does for 8 bits, which has code of its own.
      Info := Videolib.Frames.Info (F);
      Info.Colour.Transfer := BT709_Transfer;
      for Turn in 1 .. 4 loop
         declare
            O     : constant Render_Options :=
              (Default_Options with delta
                 Mode   => Exact_Size,
                 Width  => Widths (Turn),
                 Height => Heights (Turn));
            Image : Imagelib.Image;
            Worst : Natural := 0;
         begin
            Render_Ok (With_Info (F, Info), Image, Report, "scaled", O);
            Render_Deep (With_Info (F, Info), Deep, Report, S, O);
            Check_Status (S, Ok, "deep, scaled");
            declare
               Scaled : constant Deep_Pixels := Deep_Values (Deep);
            begin
               Check (Scaled'Length (1) = O.Width and then Scaled'Length (2) = O.Height, "deep size");
               for X in Scaled'Range (1) loop
                  for Y in Scaled'Range (2) loop
                     for C in 0 .. 3 loop
                        Worst := Natural'Max (Worst, abs (Scaled (X, Y, C) - 257 * Pixel (Image, X, Y, C)));
                     end loop;
                  end loop;
               end loop;
            end;
            Check (Worst <= 2 * 257, "scaled as Imagelib scales 8 bits, off by" & Worst'Image);
         end;
      end loop;
   end Deep_Rendering;

   ------------------------------------------------------------------------------------------------------------
   --  M27-01: planar formats with alpha, deep RGB, and a chroma sample for four columns.

   function Mixed (Plane, X, Y : Natural) return Natural is ((X * 53 + Y * 97 + Plane * 71 + X * Y * 13) mod 65_536);

   procedure New_Planar_Formats (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      W : constant := 22;
      H : constant := 14;

      --  Render in the three ways and check that they agree; the 8-bit result.
      function Rendered
        (F : Videolib.Frames.Frame; Label : String; Options : Render_Options := Default_Options) return Imagelib.Image
      is
         Result : Imagelib.Image;
         Report : Render_Report;
         S      : Status_Code;
         Direct : Byte_Array (1 .. W * H * 4) := [others => 7];
      begin
         Render (F, Result, Report, S, Options);
         Check_Status (S, Ok, Label & ": render");
         Render_To (F, Direct, W * 4, Report, S, Options);
         Check_Status (S, Ok, Label & ": render to storage");
         Check ((for all I in Direct'Range => Direct (I) = Result.Pixels.Element (Natural (I) - 1)),
                Label & ": both ways to render agree");
         return Result;
      end Rendered;

      --  The deep result's value C of a pixel.
      function Deep_Value (F : Videolib.Frames.Frame; X, Y, C : Natural) return Natural is
        (Videolib.Frames.Sample (F, 1, 8 * X + 2 * C, Y) + 256 * Videolib.Frames.Sample (F, 1, 8 * X + 2 * C + 1, Y));

      type Pair is record
         Alpha, Plain : Pixel_Format;
         Depth        : Positive;
      end record;
      Pairs : constant array (Positive range <>) of Pair :=
        [(Gray_Alpha_8, Gray_8, 8), (Gray_Alpha_16, Gray_16, 12), (YUVA420_8, YUV420_8, 8), (YUVA422_8, YUV422_8, 8),
         (YUVA444_8, YUV444_8, 8), (YUVA420_16, YUV420_16, 10), (YUVA422_16, YUV422_16, 16),
         (YUVA444_16, YUV444_16, 9), (GBRA_8, GBR_8, 8), (GBRA_16, GBR_16, 14)];
   begin
      --  With alpha the colours are those without, and alpha is the plane's value in the result's range.
      for P of Pairs loop
         declare
            Top   : constant Positive := 2 ** P.Depth - 1;
            Last  : constant Natural := Natural (Plane_Count (P.Alpha));
            function Fill (Plane, X, Y : Natural) return Natural is (Mixed (Plane, X, Y) mod (Top + 1));
            Label : constant String := Format_Image (P.Alpha);
            One   : constant Videolib.Frames.Frame := Make_Frame (P.Alpha, W, H, Fill'Unrestricted_Access, P.Depth);
            Two   : constant Videolib.Frames.Frame := Make_Frame (P.Plain, W, H, Fill'Unrestricted_Access, P.Depth);
            Left  : constant Imagelib.Image := Rendered (One, Label);
            Right : constant Imagelib.Image := Rendered (Two, Format_Image (P.Plain));
            Deep_1, Deep_2 : Videolib.Frames.Frame;
            Report : Render_Report;
            S      : Status_Code;
            Good   : Boolean := True;
         begin
            Render_Deep (One, Deep_1, Report, S);
            Check_Status (S, Ok, Label & ": deep");
            Render_Deep (Two, Deep_2, Report, S);
            Check_Status (S, Ok, Label & ": deep without alpha");
            for Y in 0 .. H - 1 loop
               for X in 0 .. W - 1 loop
                  for C in 0 .. 2 loop
                     Good := Good
                       and then Left.Pixels.Element (4 * (Y * W + X) + C) = Right.Pixels.Element (4 * (Y * W + X) + C)
                       and then Deep_Value (Deep_1, X, Y, C) = Deep_Value (Deep_2, X, Y, C);
                  end loop;
                  declare
                     A : constant Long_Float := Long_Float (Fill (Last, X, Y)) / Long_Float (Top);
                  begin
                     Good := Good
                       and then Natural (Left.Pixels.Element (4 * (Y * W + X) + 3))
                                = Natural (Long_Float'Floor (A * 255.0 + 0.5))
                       and then Deep_Value (Deep_1, X, Y, 3) = Natural (Long_Float'Floor (A * 65_535.0 + 0.5))
                       and then Right.Pixels.Element (4 * (Y * W + X) + 3) = 255;
                  end;
               end loop;
            end loop;
            Check (Good, Label & ": colours as without alpha, and the plane's alpha");
         end;
      end loop;

      --  Deep green, blue and red: each colour in 0 .. 255, rounded with factors of 16 fraction bits.
      for Depth in 9 .. 16 loop
         declare
            Top  : constant Positive := 2 ** Depth - 1;
            function Fill (Plane, X, Y : Natural) return Natural is (Mixed (Plane, X, Y) mod (Top + 1));
            RGB  : constant Imagelib.Image :=
              Rendered (Make_Frame (GBR_16, W, H, Fill'Unrestricted_Access, Depth), "GBR_16" & Depth'Image);
            Good : Boolean := True;
         begin
            for Y in 0 .. H - 1 loop
               for X in 0 .. W - 1 loop
                  for C in 0 .. 2 loop
                     Good := Good
                       and then abs (Long_Float (RGB.Pixels.Element (4 * (Y * W + X) + C))
                                     - Long_Float (Fill ((case C is when 0 => 3, when 1 => 1, when others => 2), X, Y))
                                       * 255.0 / Long_Float (Top)) < 0.54;
                  end loop;
               end loop;
            end loop;
            Check (Good, "GBR_16 of" & Depth'Image & " bits");
         end;
      end loop;

      --  4:1:1 and 4:1:0: as a 4:4:4 picture whose chroma is interpolated here. Chroma lies on the first of four
      --  columns; between rows it is centred.
      for Format in Pixel_Format range YUV411_8 .. YUV410_8 loop
         for Filter in Chroma_Filter loop
            declare
               function Fill (Plane, X, Y : Natural) return Natural is (Mixed (Plane, X, Y) mod 256);
               CW : constant Positive := (W + 3) / 4;
               CH : constant Positive := (if Format = YUV410_8 then (H + 3) / 4 else H);

               function Interpolated (Plane, X, Y : Natural) return Natural is
                  Column : constant Natural := X / 4;
                  Beside : constant Natural := Natural'Min (Column + 1, CW - 1);
                  Right  : constant Natural := (if Filter = Nearest_Chroma then 0 else X mod 4);
                  Row    : constant Natural := (if Format = YUV410_8 then Y / 4 else Y);
                  Other  : constant Natural :=
                    (if Y mod 4 = 0 then Integer'Max (0, Row - 1) else Natural'Min (Row + 1, CH - 1));
                  Part   : constant Natural :=
                    (if Format = YUV410_8 and then Filter /= Nearest_Chroma and then Y mod 4 in 0 | 3 then 1 else 0);

                  function Across (Line : Natural) return Natural is
                    ((4 - Right) * Fill (Plane, Column, Line) + Right * Fill (Plane, Beside, Line));
               begin
                  return (if Plane = 1 then Fill (1, X, Y)
                          else ((4 - Part) * Across (Row) + Part * Across (Other) + 8) / 16);
               end Interpolated;

               Options : constant Render_Options := (Default_Options with delta Chroma => Filter);
               Label   : constant String := Format_Image (Format) & " " & Filter'Image;
            begin
               Check (Rendered (Make_Frame (Format, W, H, Fill'Unrestricted_Access), Label, Options).Pixels
                      = Rendered (Make_Frame (YUV444_8, W, H, Interpolated'Unrestricted_Access), Label, Options).Pixels,
                      Label & ": as interpolated 4:4:4");
            end;
         end loop;
      end loop;
   end New_Planar_Formats;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Conversion_Vectors'Access,
                        "M8-01 matrix and range vectors at 8, 10 and 12 bits, edge clamps, deterministic rounding");
      Register_Routine (T, Chroma_Siting'Access, "M8-01 chroma siting and interpolation, odd dimensions");
      Register_Routine (T, Formats'Access, "M8-01 every native format, depth normalisation, fallback and override");
      Register_Routine (T, Geometry'Access, "M8-02 crop, orientation, sample aspect, fit, no upscale, exact size");
      Register_Routine (T, Imagelib_Layout'Access, "M8-03 straight RGBA Imagelib.Image, alpha, decoded frames");
      Register_Routine (T, Caller_Buffer'Access, "M8-03 caller strides and refused targets");
      Register_Routine (T, Direct_Rendering'Access,
                        "M18-04 direct Render_To of 8-bit planar frames equals the general path");
      Register_Routine (T, Refusals'Access, "M8-04 invalid layout, HDR, interlace, matrix, limits, budgets, cancel");
      Register_Routine (T, Tone_Mapping'Access, "M25-02 PQ and HLG to sRGB within one of the formulas");
      Register_Routine (T, HDR_Policies'Access, "M25-02 every HDR frame is reported, on every number of tasks");
      Register_Routine (T, Deep_Rendering'Access, "M25-03 16-bit pictures: values, turned, scaled");
      Register_Routine (T, New_Planar_Formats'Access,
                        "M27-01 alpha planes, deep RGB, 4:1:1 and 4:1:0 are rendered as defined");
   end Register_Tests;

end Videolib.Testing.Test_Rendering;
