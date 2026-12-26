with Ada.Containers;
with Videolib.Pixel_Formats;
with Interfaces;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Row_Kernels;
with Videolib.Internal.Work_Budget;

package body Videolib.Rendering is

   use Videolib.Pixel_Formats;
   use Videolib.Colour;
   use Videolib.Diagnostics;
   use type Videolib.Frames.Orientation;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Containers.Count_Type;

   package Memory_Budget renames Videolib.Internal.Memory_Budget;
   package Work_Budget renames Videolib.Internal.Work_Budget;

   function Default_Options return Render_Options is (others => <>);

   ----------------------------------------------------------------------------------------------------------
   --  Geometry.
   ----------------------------------------------------------------------------------------------------------

   --  Round A * B / C half up, for positive values.
   function Scaled (A, B, C : Positive_64) return Positive_64 is
     (Positive_64'Max (1, (2 * A * B + C) / (2 * C)));

   --  The visible rectangle lies inside the coded picture, and every size is positive.
   function Valid_Geometry (Info : Videolib.Frames.Frame_Info) return Boolean is
     (Info.Layout.Width > 0 and then Info.Layout.Height > 0
      and then Info.Visible_Width > 0 and then Info.Visible_Height > 0
      and then Info.Crop_Left <= Info.Layout.Width and then Info.Crop_Top <= Info.Layout.Height
      and then Info.Visible_Width <= Info.Layout.Width - Info.Crop_Left
      and then Info.Visible_Height <= Info.Layout.Height - Info.Crop_Top
      and then Info.Sample_Aspect.Numerator <= 65_535 and then Info.Sample_Aspect.Denominator <= 65_535);

   --  The oriented size of the visible picture, before aspect correction.
   procedure Oriented_Size (Info : Videolib.Frames.Frame_Info; Options : Render_Options; W, H : out Positive) is
      Swap : constant Boolean := Options.Orient and then Videolib.Frames.Swaps_Axes (Info.Display);
   begin
      W := (if Swap then Info.Visible_Height else Info.Visible_Width);
      H := (if Swap then Info.Visible_Width else Info.Visible_Height);
   end Oriented_Size;

   procedure Output_Size
     (Info    : Videolib.Frames.Frame_Info;
      Options : Render_Options;
      Width   : out Natural;
      Height  : out Natural;
      Status  : out Status_Code)
   is
      Swap : Boolean;
      DW   : Positive_64;
      DH   : Positive_64;
   begin
      Width := 0;
      Height := 0;
      if not Valid_Geometry (Info)
        or else (Options.Mode in Fit_Within | Exact_Size and then (Options.Width = 0 or else Options.Height = 0))
      then
         Status := Invalid_Argument;
         return;
      end if;
      Swap := Options.Orient and then Videolib.Frames.Swaps_Axes (Info.Display);
      --  The display size in stored orientation: the width carries the sample aspect ratio.
      DW := Positive_64 (Info.Visible_Width);
      DH := Positive_64 (Info.Visible_Height);
      if Options.Correct_Aspect and then Info.Aspect_Known then
         DW := Scaled (DW, Info.Sample_Aspect.Numerator, Info.Sample_Aspect.Denominator);
      end if;
      if Swap then
         declare
            T : constant Positive_64 := DW;
         begin
            DW := DH;
            DH := T;
         end;
      end if;
      case Options.Mode is
         when Display_Size =>
            null;
         when Exact_Size =>
            DW := Positive_64 (Options.Width);
            DH := Positive_64 (Options.Height);
         when Fit_Within =>
            declare
               BW : constant Positive_64 := Positive_64 (Options.Width);
               BH : constant Positive_64 := Positive_64 (Options.Height);
            begin
               if Options.Upscale or else DW > BW or else DH > BH then
                  if DW * BH <= BW * DH then
                     --  Height-limited.
                     DW := Positive_64'Min (BW, Scaled (DW, BH, DH));
                     DH := BH;
                  else
                     DH := Positive_64'Min (BH, Scaled (DH, BW, DW));
                     DW := BW;
                  end if;
               end if;
            end;
      end case;
      if DW > Positive_64 (Positive'Last) or else DH > Positive_64 (Positive'Last) then
         Status := Over_Limit;
         return;
      end if;
      Width := Natural (DW);
      Height := Natural (DH);
      Status := Ok;
   end Output_Size;

   ----------------------------------------------------------------------------------------------------------
   --  Chroma positions.
   ----------------------------------------------------------------------------------------------------------

   --  Where chroma samples sit along one subsampled axis, in luma sample units.
   --  @enum Cosited_First Chroma sample C at luma 2C.
   --  @enum Centred Chroma sample C at luma 2C + 1/2.
   --  @enum Cosited_Second Chroma sample C at luma 2C + 1.
   type Siting is (Cosited_First, Centred, Cosited_Second);

   --  The two chroma samples a luma position reads and their weights in quarters.
   type Tap is record
      I0, I1 : Natural := 0;
      W0, W1 : Natural := 4;
   end record;

   function Tap_For (P : Natural; Shift : Natural; Where : Siting; Count : Positive; Filter : Chroma_Filter)
      return Tap
   is
      K    : constant Natural := P / 2;
      Last : constant Natural := Count - 1;
   begin
      if Shift = 0 then
         return (I0 => P, I1 => P, W0 => 4, W1 => 0);
      elsif Filter = Nearest_Chroma then
         return (I0 => K, I1 => K, W0 => 4, W1 => 0);
      end if;
      case Where is
         when Cosited_First =>
            if P mod 2 = 0 then
               return (I0 => K, I1 => K, W0 => 4, W1 => 0);
            else
               return (I0 => K, I1 => Natural'Min (K + 1, Last), W0 => 2, W1 => 2);
            end if;
         when Centred =>
            if P mod 2 = 0 then
               return (I0 => (if K = 0 then 0 else K - 1), I1 => K, W0 => 1, W1 => 3);
            else
               return (I0 => K, I1 => Natural'Min (K + 1, Last), W0 => 3, W1 => 1);
            end if;
         when Cosited_Second =>
            if P mod 2 = 1 then
               return (I0 => K, I1 => K, W0 => 4, W1 => 0);
            else
               return (I0 => (if K = 0 then 0 else K - 1), I1 => K, W0 => 2, W1 => 2);
            end if;
      end case;
   end Tap_For;

   --  The horizontal and vertical siting of a chroma location (H.273 chroma_sample_loc_type); an unsignalled
   --  location is type 0, the H.273 default.
   procedure Sitings (Location : Chroma_Location; Across, Down : out Siting) is
   begin
      case Location is
         when Unknown_Location | Left_Location =>
            Across := Cosited_First;
            Down := Centred;
         when Center_Location =>
            Across := Centred;
            Down := Centred;
         when Top_Left_Location =>
            Across := Cosited_First;
            Down := Cosited_First;
         when Top_Location =>
            Across := Centred;
            Down := Cosited_First;
         when Bottom_Left_Location =>
            Across := Cosited_First;
            Down := Cosited_Second;
         when Bottom_Location =>
            Across := Centred;
            Down := Cosited_Second;
      end case;
   end Sitings;

   ----------------------------------------------------------------------------------------------------------
   --  Colour.
   ----------------------------------------------------------------------------------------------------------

   --  The frame's metadata with the caller's values in place of its own.
   function Overridden (Own : Colour_Description; Caller : Colour_Description) return Colour_Description is
      R : Colour_Description := Own;
   begin
      if Caller.Sample_Range /= Unknown_Range then
         R.Sample_Range := Caller.Sample_Range;
         R.Range_Source := From_Caller;
      end if;
      if Caller.Matrix /= Unknown_Matrix then
         R.Matrix := Caller.Matrix;
         R.Matrix_Source := From_Caller;
      end if;
      if Caller.Primaries /= Unknown_Primaries then
         R.Primaries := Caller.Primaries;
         R.Primaries_Source := From_Caller;
      end if;
      if Caller.Transfer /= Unknown_Transfer then
         R.Transfer := Caller.Transfer;
         R.Transfer_Source := From_Caller;
      end if;
      if Caller.Location /= Unknown_Location then
         R.Location := Caller.Location;
         R.Location_Source := From_Caller;
      end if;
      return R;
   end Overridden;

   ----------------------------------------------------------------------------------------------------------
   --  Rendering.
   ----------------------------------------------------------------------------------------------------------

   --  One converted picture in stored orientation, or an oriented one: RGBA rows without padding.
   procedure Fail (Report : in out Render_Report; Code : Diagnostic_Code; Detail : String) is
   begin
      Add (Report.Diagnostics, Code, Error, Detail);
   end Fail;

   --  Charge pictures and work, and convert, orient and scale. Result is the final image. With Direct, and when
   --  the frame is 8-bit planar YCbCr or gray, upright and not scaled, the picture is written straight into
   --  Target's rows (Target_Stride apart) instead, Result stays empty and Written is True; the samples are the
   --  same either way.
   procedure Produce
     (Item          : Videolib.Frames.Frame;
      Result        : out Imagelib.Image;
      Report        : in out Render_Report;
      Status        : out Status_Code;
      Options       : Render_Options;
      Bounds        : Videolib.Limits.Limit_Set;
      Direct        : Boolean;
      Target        : in out Byte_Array;
      Target_Stride : Byte_Count;
      Written       : out Boolean)
   is
      Info     : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Item);
      Format   : constant Pixel_Format := Info.Layout.Format;
      VW       : constant Positive := Info.Visible_Width;
      VH       : constant Positive := Info.Visible_Height;
      OW, OH   : Positive;
      FW, FH   : Natural;
      Account  : constant Memory_Budget.Account := Memory_Budget.Create (Bounds.Max_Session_Memory);
      Work     : Work_Budget.Budget := Work_Budget.Start (Bounds.Max_Work_Units, Options.Token);
      Conv     : Conversion;
      Desc     : Colour_Description;
      Picture  : Imagelib.Image;

      function Within (W, H : Positive) return Boolean is
        (W <= Bounds.Max_Side and then H <= Bounds.Max_Side
         and then Positive_64 (W) * Positive_64 (H) <= Bounds.Max_Frame_Pixels);

      procedure Reserve (Pixels : Positive_64; Copies : Positive) is
      begin
         Memory_Budget.Reserve (Account, Byte_Count (Pixels) * 4 * Byte_Count (Copies), Status);
         if Status = Over_Limit then
            Fail (Report, Memory_Limit, "rendering beyond Max_Session_Memory");
         end if;
      end Reserve;

      procedure Charge (Units : Positive_64) is
      begin
         Work_Budget.Charge (Work, Natural_64 (Units), Status);
         if Status = Over_Limit then
            Fail (Report, Work_Limit, "rendering beyond Max_Work_Units");
         elsif Status = Cancelled then
            Fail (Report, Cancelled_By_Caller, "rendering cancelled");
         end if;
      end Charge;

      procedure Check is
      begin
         Work_Budget.Check (Work, Status);
         if Status = Cancelled then
            Fail (Report, Cancelled_By_Caller, "rendering cancelled");
         end if;
      end Check;

      --  Convert the visible rectangle to Picture (VW x VH, stored orientation).
      procedure Convert;

      --  Convert the visible rectangle of an 8-bit planar YCbCr or gray frame into Target. Chroma is
      --  interpolated as by Convert, in two separable passes: V.W0 * (H.W0 * a + H.W1 * b) + V.W1 * (H.W0 * c +
      --  H.W1 * d) = H.W0 * (V.W0 * a + V.W1 * c) + H.W1 * (V.W0 * b + V.W1 * d), so every sum is the same.
      procedure Convert_Direct;

      procedure Convert_Direct is
         SX : constant Natural := Chroma_Shift_X (Format);
         SY : constant Natural := Chroma_Shift_Y (Format);
         Across, Down : Siting;

         procedure Gray (D1 : Byte_Array; L1 : Plane_Layout) is
         begin
            for Row in 0 .. VH - 1 loop
               Check;
               if Status /= Ok then
                  return;
               end if;
               declare
                  From : constant Byte_Offset :=
                    D1'First + Byte_Offset (Byte_Count (Info.Crop_Top + Row) * L1.Stride + Byte_Count (Info.Crop_Left));
                  To   : constant Byte_Offset := Target'First + Byte_Offset (Byte_Count (Row) * Target_Stride);
                  Level : Byte;
               begin
                  for Column in 0 .. VW - 1 loop
                     Level := Gray_Level (Conv, Natural (D1 (From + Byte_Offset (Column))));
                     Target (To + 4 * Byte_Offset (Column) .. To + 4 * Byte_Offset (Column) + 3) :=
                       [Level, Level, Level, 255];
                  end loop;
               end;
            end loop;
         end Gray;

         procedure Colour_Planes (D1, D2, D3 : Byte_Array; L1, L2, L3 : Plane_Layout) is
            package Kernels renames Videolib.Internal.Row_Kernels;
            CW      : constant Byte_Offset := Byte_Offset (L2.Width);
            --  Chroma of the coded picture's width, and where the visible part starts in it.
            Wide    : constant Byte_Offset := (if SX = 1 then 2 * CW else CW);
            Left    : constant Byte_Offset := Byte_Offset (Info.Crop_Left);
            --  Vertically interpolated chroma, its edges repeated on both sides.
            Sum     : Kernels.Word_Array (-1 .. CW);
            Cb, Cr  : Byte_Array (0 .. Wide - 1);
            Rows    : constant Boolean := Has_Rows (Conv);
            Weights : Kernels.Doubling;

            --  The chroma of one plane at every column of luma row V belongs to.
            procedure Interpolate (D : Byte_Array; L : Plane_Layout; V : Tap; Result : out Byte_Array) is
               A : constant Byte_Offset := D'First + Byte_Offset (Byte_Count (V.I0) * L.Stride);
               B : constant Byte_Offset := D'First + Byte_Offset (Byte_Count (V.I1) * L.Stride);
            begin
               Kernels.Blend (D (A .. A + CW - 1), D (B .. B + CW - 1), Interfaces.Unsigned_16 (V.W0),
                              Interfaces.Unsigned_16 (V.W1), Sum (0 .. CW - 1));
               if SX = 1 then
                  Sum (-1) := Sum (0);
                  Sum (CW) := Sum (CW - 1);
                  Kernels.Double (Sum, Weights, Result);
               else
                  Kernels.Settle (Sum (0 .. CW - 1), Result);
               end if;
            end Interpolate;
         begin
            --  The weights Tap_For gives the even and the odd columns.
            Weights :=
              (if Options.Chroma = Nearest_Chroma then (0, 4, 4, 0)
               else (case Across is
                        when Cosited_First  => (0, 4, 2, 2),
                        when Centred        => (1, 3, 3, 1),
                        when Cosited_Second => (2, 2, 4, 0)));
            for Row in 0 .. VH - 1 loop
               Check;
               if Status /= Ok then
                  return;
               end if;
               declare
                  Y    : constant Natural := Info.Crop_Top + Row;
                  V    : constant Tap := Tap_For (Y, SY, Down, L2.Height, Options.Chroma);
                  Luma : constant Byte_Offset := D1'First + Byte_Offset (Byte_Count (Y) * L1.Stride) + Left;
                  To   : constant Byte_Offset := Target'First + Byte_Offset (Byte_Count (Row) * Target_Stride);
                  R, G, B : Byte;
               begin
                  Interpolate (D2, L2, V, Cb);
                  Interpolate (D3, L3, V, Cr);
                  if Rows then
                     To_RGBA (Conv, D1 (Luma .. Luma + Byte_Offset (VW) - 1), Cb (Left .. Left + Byte_Offset (VW) - 1),
                              Cr (Left .. Left + Byte_Offset (VW) - 1), Target (To .. To + 4 * Byte_Offset (VW) - 1));
                  else
                     for Column in 0 .. Byte_Offset (VW) - 1 loop
                        To_RGB (Conv, Natural (D1 (Luma + Column)), Natural (Cb (Left + Column)),
                                Natural (Cr (Left + Column)), R, G, B);
                        Target (To + 4 * Column .. To + 4 * Column + 3) := [R, G, B, 255];
                     end loop;
                  end if;
               end;
            end loop;
         end Colour_Planes;

         procedure Plane_1 (D1 : Byte_Array; L1 : Plane_Layout) is
            procedure Plane_2 (D2 : Byte_Array; L2 : Plane_Layout) is
               procedure Plane_3 (D3 : Byte_Array; L3 : Plane_Layout) is
               begin
                  Colour_Planes (D1, D2, D3, L1, L2, L3);
               end Plane_3;
            begin
               Videolib.Frames.Read_Plane (Item, 3, Plane_3'Access);
            end Plane_2;
         begin
            if Format = Gray_8 then
               Gray (D1, L1);
            else
               Videolib.Frames.Read_Plane (Item, 2, Plane_2'Access);
            end if;
         end Plane_1;
      begin
         Sitings (Desc.Location, Across, Down);
         Videolib.Frames.Read_Plane (Item, 1, Plane_1'Access);
      end Convert_Direct;

      procedure Convert is
         Planes   : constant Plane_Number := Plane_Count (Format);
         Deep     : constant Boolean := Is_Deep (Format);
         SX       : constant Natural := (if Format = YUYV_422 then 1 else Chroma_Shift_X (Format));
         SY       : constant Natural := (if Format = YUYV_422 then 0 else Chroma_Shift_Y (Format));
         Across, Down : Siting;
         Pixels   : Imagelib.Byte_Vectors.Vector renames Picture.Pixels;

         procedure With_Planes (P1, P2, P3 : Byte_Array; L1, L2, L3 : Plane_Layout);

         procedure With_Planes (P1, P2, P3 : Byte_Array; L1, L2, L3 : Plane_Layout) is

            --  A sample of a planar plane.
            function At_Plane (P : Byte_Array; L : Plane_Layout; X, Y : Natural) return Natural is
               Base : constant Byte_Offset :=
                 P'First + Byte_Offset (Byte_Count (Y) * L.Stride + Byte_Count (X * L.Element_Bytes));
            begin
               if Deep then
                  return Natural (P (Base)) + 256 * Natural (P (Base + 1));
               else
                  return Natural (P (Base));
               end if;
            end At_Plane;

            --  An interpolated chroma sample at luma position (X, Y) of the coded picture.
            function Chroma (P : Byte_Array; L : Plane_Layout; X, Y : Natural; Packed_Index : Natural := 0)
               return Natural
            is
               H : constant Tap := Tap_For (X, SX, Across, L.Width, Options.Chroma);
               V : constant Tap := Tap_For (Y, SY, Down, L.Height, Options.Chroma);

               function Get (CX, CY : Natural) return Natural is
                 (if Format = YUYV_422
                  then Natural (P (P'First
                                   + Byte_Offset (Byte_Count (CY) * L.Stride + Byte_Count (4 * CX + Packed_Index))))
                  else At_Plane (P, L, CX, CY));

               Sum : constant Natural :=
                 V.W0 * (H.W0 * Get (H.I0, V.I0) + H.W1 * Get (H.I1, V.I0))
                 + V.W1 * (H.W0 * Get (H.I0, V.I1) + H.W1 * Get (H.I1, V.I1));
            begin
               return (Sum + 8) / 16;
            end Chroma;

            Index : Natural := 0;
            R, G, B, A : Byte;
         begin
            for Row in 0 .. VH - 1 loop
               Check;
               if Status /= Ok then
                  return;
               end if;
               declare
                  Y : constant Natural := Info.Crop_Top + Row;
               begin
                  for Column in 0 .. VW - 1 loop
                     declare
                        X : constant Natural := Info.Crop_Left + Column;
                     begin
                        A := 255;
                        case Format is
                           when Gray_8 | Gray_16 =>
                              R := Gray_Level (Conv, At_Plane (P1, L1, X, Y));
                              G := R;
                              B := R;
                           when YUV420_8 | YUV422_8 | YUV444_8 | YUV420_16 | YUV422_16 | YUV444_16 =>
                              To_RGB (Conv, At_Plane (P1, L1, X, Y), Chroma (P2, L2, X, Y), Chroma (P3, L3, X, Y),
                                      R, G, B);
                           when GBR_8 =>
                              To_RGB (Conv, At_Plane (P1, L1, X, Y), At_Plane (P2, L2, X, Y), At_Plane (P3, L3, X, Y),
                                      R, G, B);
                           when YUYV_422 =>
                              declare
                                 Luma : constant Natural :=
                                   Natural (P1 (P1'First
                                                + Byte_Offset (Byte_Count (Y) * L1.Stride + Byte_Count (2 * X))));
                                 Pairs : constant Plane_Layout :=
                                   (L1 with delta Width => (L1.Width + 1) / 2, Height => L1.Height);
                              begin
                                 To_RGB (Conv, Luma, Chroma (P1, Pairs, X, Y, 1), Chroma (P1, Pairs, X, Y, 3),
                                         R, G, B);
                              end;
                           when RGB_24 | BGR_24 | RGBX_32 | BGRX_32 | RGBA_32 | BGRA_32 =>
                              declare
                                 Base : constant Byte_Offset :=
                                   P1'First
                                   + Byte_Offset (Byte_Count (Y) * L1.Stride + Byte_Count (X * L1.Element_Bytes));
                                 First, Second, Third : Byte;
                              begin
                                 First := P1 (Base);
                                 Second := P1 (Base + 1);
                                 Third := P1 (Base + 2);
                                 if Format in RGB_24 | RGBX_32 | RGBA_32 then
                                    To_RGB (Conv, Natural (Second), Natural (Third), Natural (First), R, G, B);
                                 else
                                    To_RGB (Conv, Natural (Second), Natural (First), Natural (Third), R, G, B);
                                 end if;
                                 if Format in RGBA_32 | BGRA_32 then
                                    A := P1 (Base + 3);
                                 end if;
                              end;
                        end case;
                        Pixels.Replace_Element (Index, R);
                        Pixels.Replace_Element (Index + 1, G);
                        Pixels.Replace_Element (Index + 2, B);
                        Pixels.Replace_Element (Index + 3, A);
                        Index := Index + 4;
                     end;
                  end loop;
               end;
            end loop;
         end With_Planes;

         procedure Plane_1 (D1 : Byte_Array; L1 : Plane_Layout);

         --  The planes are read through nested views, so no plane is copied.
         procedure Plane_1 (D1 : Byte_Array; L1 : Plane_Layout) is
            None : constant Byte_Array (1 .. 0) := [others => 0];

            procedure Plane_2 (D2 : Byte_Array; L2 : Plane_Layout);

            procedure Plane_2 (D2 : Byte_Array; L2 : Plane_Layout) is
               procedure Plane_3 (D3 : Byte_Array; L3 : Plane_Layout);

               procedure Plane_3 (D3 : Byte_Array; L3 : Plane_Layout) is
               begin
                  With_Planes (D1, D2, D3, L1, L2, L3);
               end Plane_3;
            begin
               Videolib.Frames.Read_Plane (Item, 3, Plane_3'Access);
            end Plane_2;
         begin
            if Planes = 1 then
               With_Planes (D1, None, None, L1, (others => <>), (others => <>));
            else
               Videolib.Frames.Read_Plane (Item, 2, Plane_2'Access);
            end if;
         end Plane_1;
      begin
         Sitings (Desc.Location, Across, Down);
         Picture := (Width => VW, Height => VH, Pixels => <>);
         Pixels.Set_Length (Ada.Containers.Count_Type (VW) * Ada.Containers.Count_Type (VH) * 4);
         Videolib.Frames.Read_Plane (Item, 1, Plane_1'Access);
      end Convert;

      --  Orient Picture as the frame says.
      procedure Orient is
         T      : constant Videolib.Frames.Orientation := Info.Display;
         Swap   : constant Boolean := Videolib.Frames.Swaps_Axes (T);
         Out_W  : constant Positive := (if Swap then VH else VW);
         Out_H  : constant Positive := (if Swap then VW else VH);
         Turned : Imagelib.Image := (Width => Out_W, Height => Out_H, Pixels => <>);
         SX, SY : Natural;
      begin
         Turned.Pixels.Set_Length (Picture.Pixels.Length);
         for Y in 0 .. Out_H - 1 loop
            Check;
            if Status /= Ok then
               return;
            end if;
            for X in 0 .. Out_W - 1 loop
               case T is
                  when Videolib.Frames.Upright =>
                     SX := X;
                     SY := Y;
                  when Videolib.Frames.Rotate_90 =>
                     SX := Y;
                     SY := VH - 1 - X;
                  when Videolib.Frames.Rotate_180 =>
                     SX := VW - 1 - X;
                     SY := VH - 1 - Y;
                  when Videolib.Frames.Rotate_270 =>
                     SX := VW - 1 - Y;
                     SY := X;
                  when Videolib.Frames.Mirror =>
                     SX := VW - 1 - X;
                     SY := Y;
                  when Videolib.Frames.Mirror_Rotate_90 =>
                     SX := VW - 1 - Y;
                     SY := VH - 1 - X;
                  when Videolib.Frames.Mirror_Rotate_180 =>
                     SX := X;
                     SY := VH - 1 - Y;
                  when Videolib.Frames.Mirror_Rotate_270 =>
                     SX := Y;
                     SY := X;
               end case;
               declare
                  From : constant Natural := 4 * (SY * VW + SX);
                  To   : constant Natural := 4 * (Y * Out_W + X);
               begin
                  for K in 0 .. 3 loop
                     Turned.Pixels.Replace_Element (To + K, Picture.Pixels.Element (From + K));
                  end loop;
               end;
            end loop;
         end loop;
         Picture := Turned;
      end Orient;

      Is_RGB : constant Boolean := not Is_YCbCr (Format);
   begin
      Result := (others => <>);
      Status := Ok;
      Written := False;
      if Info.Interlaced then
         if Options.Interlace = Refuse_Interlaced then
            Fail (Report, Render_Interlaced, "interlaced picture: videolib does not deinterlace");
            Status := Unsupported_Feature;
            return;
         end if;
         Add (Report.Diagnostics, Render_Interlaced, Warning, "interlaced picture rendered with interleaved fields");
      end if;

      --  Colour.
      Desc := Overridden (Info.Colour, Options.Colour);
      Desc := Resolve (Desc, Info.Layout.Height, Is_RGB, Report.Diagnostics);
      if Is_HDR (Desc.Transfer) then
         if not Options.Allow_HDR then
            Fail (Report, Render_HDR, "HDR transfer: no tone mapping for SDR output");
            Status := Unsupported_Feature;
            return;
         end if;
         Add (Report.Diagnostics, Render_HDR, Warning, "HDR transfer rendered without tone mapping");
      end if;
      if Desc.Primaries not in Unknown_Primaries | BT709_Primaries then
         Add (Report.Diagnostics, Render_Primaries_Kept, Information, "primaries kept: no gamut conversion");
      end if;
      declare
         --  A gray picture has no colour differences: only its range matters.
         For_Prepare : Colour_Description := Desc;
      begin
         if Is_Gray (Format) then
            For_Prepare.Matrix := BT601_Matrix;
         end if;
         Prepare (For_Prepare, Info.Layout.Bit_Depth, True, Conv, Status);
      end;
      if Status /= Ok then
         Fail (Report, Colour_Unsupported, "matrix coefficients not converted");
         Status := Unsupported_Feature;
         return;
      end if;
      Report.Colour := Desc;

      --  Sizes and budgets.
      Oriented_Size (Info, Options, OW, OH);
      Output_Size (Info, Options, FW, FH, Status);
      if Status /= Ok then
         Fail (Report, Render_Bad_Request, "invalid frame geometry or render options");
         return;
      end if;
      if not Within (VW, VH) or else not Within (FW, FH) then
         Fail (Report, Generic_Limit, "render size beyond Max_Side or Max_Frame_Pixels");
         Status := Over_Limit;
         return;
      end if;
      Reserve (Positive_64 (VW) * Positive_64 (VH), (if Options.Orient and then Info.Display /= Videolib.Frames.Upright
                                                      then 2 else 1));
      if Status /= Ok then
         return;
      end if;
      Charge (Positive_64 (VW) * Positive_64 (VH));
      if Status /= Ok then
         return;
      end if;
      if Direct and then Format in YUV420_8 | YUV422_8 | YUV444_8 | Gray_8
        and then (not Options.Orient or else Info.Display = Videolib.Frames.Upright)
        and then FW = OW and then FH = OH and then OW = VW and then OH = VH
      then
         Convert_Direct;
         if Status = Ok then
            Written := True;
            Report.Width := FW;
            Report.Height := FH;
         end if;
         return;
      end if;
      Convert;
      if Status /= Ok then
         return;
      end if;
      if Options.Orient and then Info.Display /= Videolib.Frames.Upright then
         Charge (Positive_64 (VW) * Positive_64 (VH));
         if Status /= Ok then
            return;
         end if;
         Orient;
         if Status /= Ok then
            return;
         end if;
      end if;
      if FW /= OW or else FH /= OH then
         --  Imagelib.Scale keeps a premultiplied copy of the source and its output.
         Reserve (Positive_64 (OW) * Positive_64 (OH) + Positive_64 (FW) * Positive_64 (FH), 1);
         if Status /= Ok then
            return;
         end if;
         Charge (Positive_64 (OW) * Positive_64 (OH) + Positive_64 (FW) * Positive_64 (FH));
         if Status /= Ok then
            return;
         end if;
         Picture := Imagelib.Scale (Picture, FW, FH);
      end if;
      Result := Picture;
      Report.Width := FW;
      Report.Height := FH;
   end Produce;

   procedure Render
     (Item    : Videolib.Frames.Frame;
      Result  : out Imagelib.Image;
      Report  : out Render_Report;
      Status  : out Status_Code;
      Options : Render_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits) is
      None    : Byte_Array (1 .. 0);
      Written : Boolean;
   begin
      Report := (others => <>);
      Produce (Item, Result, Report, Status, Options, Bounds, False, None, 0, Written);
      if Status /= Ok then
         Result := (others => <>);
         Report.Width := 0;
         Report.Height := 0;
      end if;
   end Render;

   procedure Render_To
     (Item          : Videolib.Frames.Frame;
      Target        : in out Byte_Array;
      Target_Stride : Byte_Count;
      Report        : out Render_Report;
      Status        : out Status_Code;
      Options       : Render_Options := Default_Options;
      Bounds        : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
   is
      W, H    : Natural;
      Result  : Imagelib.Image;
      Written : Boolean;
   begin
      Report := (others => <>);
      Output_Size (Videolib.Frames.Info (Item), Options, W, H, Status);
      if Status /= Ok then
         Fail (Report, Render_Bad_Request, "invalid frame geometry or render options");
         return;
      end if;
      if Target_Stride < Byte_Count (W) * 4
        or else Byte_Count (Target'Length) < Byte_Count (H - 1) * Target_Stride + Byte_Count (W) * 4
      then
         Fail (Report, Render_Bad_Request, "target stride or storage too small");
         Status := Invalid_Argument;
         return;
      end if;
      Produce (Item, Result, Report, Status, Options, Bounds, True, Target, Target_Stride, Written);
      if Status /= Ok then
         Report.Width := 0;
         Report.Height := 0;
         return;
      elsif Written then
         return;
      end if;
      for Row in 0 .. H - 1 loop
         declare
            To : constant Byte_Offset := Target'First + Byte_Offset (Byte_Count (Row) * Target_Stride);
         begin
            for K in 0 .. 4 * W - 1 loop
               Target (To + Byte_Offset (K)) := Result.Pixels.Element (4 * W * Row + K);
            end loop;
         end;
      end loop;
   end Render_To;

end Videolib.Rendering;
