with Ada.Containers;
with Videolib.Pixel_Formats;
with Interfaces;
with Videolib.Internal.Buffers;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Image_Scaling;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Row_Kernels;
with Videolib.Internal.Tone_Curves;
with Videolib.Internal.Work_Budget;
with Videolib.Internal.Worker_Pools;

package body Videolib.Rendering is

   use Interfaces;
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

   type Tap_Row is array (Natural range <>) of Tap;

   --  A picture of fewer pixels is not worth the start of tasks.
   Shared_Pixels : constant := 200_000;

   type Codes is array (Positive range <>) of Natural;

   --  A picture of RGBA pixels without padding: Bytes, or with Wide 16-bit little-endian values in Deep.
   type Raster (Wide : Boolean := False) is record
      Width  : Natural := 0;
      Height : Natural := 0;
      case Wide is
         when False =>
            Pixels : Imagelib.Byte_Vectors.Vector;
         when True =>
            Deep   : Videolib.Internal.Buffers.Shared_Buffer;
      end case;
   end record;

   --  Charge pictures and work, and convert, orient and scale. Result is the final image. With Direct, and when
   --  the frame is planar YCbCr or 8-bit gray, upright and not scaled, the picture is written straight into
   --  Target's rows (Target_Stride apart) instead, Result stays empty and Written is True; the samples are the
   --  same either way.
   procedure Produce
     (Item          : Videolib.Frames.Frame;
      Result        : out Raster;
      Report        : in out Render_Report;
      Status        : out Status_Code;
      Options       : Render_Options;
      Bounds        : Videolib.Limits.Limit_Set;
      Wide          : Boolean;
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
      Picture  : Raster (Wide);
      Curve    : Videolib.Internal.Tone_Curves.Curve;
      Mapped   : Boolean := False;

      function Within (W, H : Positive) return Boolean is
        (W <= Bounds.Max_Side and then H <= Bounds.Max_Side
         and then Positive_64 (W) * Positive_64 (H) <= Bounds.Max_Frame_Pixels);

      --  Charge narrow pictures; a wide one is charged as it is allocated.
      procedure Reserve (Pixels : Positive_64; Copies : Positive) is
      begin
         if Wide then
            return;
         end if;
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

      --  Make a picture.
      procedure New_Picture (Item : in out Raster; W, H : Positive) is
      begin
         Item.Width := W;
         Item.Height := H;
         if Item.Wide then
            Videolib.Internal.Buffers.Allocate (Item.Deep, Account, Byte_Count (W) * Byte_Count (H) * 8, Status);
            if Status /= Ok then
               Fail (Report, Memory_Limit, "rendering beyond Max_Session_Memory");
            end if;
         else
            Item.Pixels.Set_Length (Ada.Containers.Count_Type (W) * Ada.Containers.Count_Type (H) * 4);
         end if;
      end New_Picture;

      --  Convert the visible rectangle to Picture (VW x VH, stored orientation).
      procedure Convert;

      --  Convert the visible rectangle of a planar YCbCr or 8-bit gray frame into Target. Chroma is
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

         --  The same for samples of 16 bits, and for tone mapping, a row at a time.
         procedure Value_Planes (D1, D2, D3 : Byte_Array; L1, L2, L3 : Plane_Layout) is
            CW      : constant Natural := L2.Width;
            Columns : constant Tap_Row :=
              [for X in 0 .. VW - 1 => Tap_For (Info.Crop_Left + X, SX, Across, CW, Options.Chroma)];

            --  Convert rows First .. Last.
            procedure Convert_Rows (First, Last : Natural) is
               Rows_1, Rows_2 : Value_Row (0 .. CW - 1);
               Cb, Cr  : Value_Row (0 .. VW - 1);
               Luma    : Value_Row (0 .. VW - 1);
               RR, RG, RB : Value_Row (0 .. VW - 1);

               --  The samples of row Y of a plane from column First on.
               procedure Load (D : Byte_Array; L : Plane_Layout; Y, First : Natural; Result : out Value_Row) is
                  Base : Byte_Offset :=
                    D'First + Byte_Offset (Byte_Count (Y) * L.Stride + Byte_Count (First * L.Element_Bytes));
               begin
                  if L.Element_Bytes = 2 then
                     for Value of Result loop
                        Value := Integer_32 (D (Base)) + 256 * Integer_32 (D (Base + 1));
                        Base := Base + 2;
                     end loop;
                  else
                     for Value of Result loop
                        Value := Integer_32 (D (Base));
                        Base := Base + 1;
                     end loop;
                  end if;
               end Load;

               procedure Interpolate (D : Byte_Array; L : Plane_Layout; V : Tap; Result : out Value_Row) is
                  Upper : constant Integer_32 := Integer_32 (V.W0);
                  Lower : constant Integer_32 := Integer_32 (V.W1);
               begin
                  Load (D, L, V.I0, 0, Rows_1);
                  if V.W1 /= 0 then
                     Load (D, L, V.I1, 0, Rows_2);
                     for X in Rows_1'Range loop
                        Rows_1 (X) := Upper * Rows_1 (X) + Lower * Rows_2 (X);
                     end loop;
                  else
                     for Value of Rows_1 loop
                        Value := 4 * Value;
                     end loop;
                  end if;
                  if SX = 0 then
                     for X in Result'Range loop
                        Result (X) := (Rows_1 (Info.Crop_Left + X) + 2) / 4;
                     end loop;
                     return;
                  end if;
                  for X in Result'Range loop
                     declare
                        H : Tap renames Columns (X);
                     begin
                        Result (X) :=
                          (Integer_32 (H.W0) * Rows_1 (H.I0) + Integer_32 (H.W1) * Rows_1 (H.I1) + 8) / 16;
                     end;
                  end loop;
               end Interpolate;
            begin
               for Row in First .. Last loop
                  exit when Videolib.Limits.Is_Cancelled (Options.Token);
                  declare
                     Y  : constant Natural := Info.Crop_Top + Row;
                     V  : constant Tap := Tap_For (Y, SY, Down, L2.Height, Options.Chroma);
                     To : Byte_Offset := Target'First + Byte_Offset (Byte_Count (Row) * Target_Stride);
                  begin
                     Load (D1, L1, Y, Info.Crop_Left, Luma);
                     Interpolate (D2, L2, V, Cb);
                     Interpolate (D3, L3, V, Cr);
                     To_Codes (Conv, Luma, Cb, Cr, RR, RG, RB);
                     if Mapped then
                        Videolib.Internal.Tone_Curves.Map
                          (Curve, RR, RG, RB, Target (To .. To + 4 * Byte_Offset (VW) - 1));
                     else
                        for X in Luma'Range loop
                           Target (To) := Byte (RR (X));
                           Target (To + 1) := Byte (RG (X));
                           Target (To + 2) := Byte (RB (X));
                           Target (To + 3) := 255;
                           To := To + 4;
                        end loop;
                     end if;
                  end;
               end loop;
            end Convert_Rows;

            --  A band of rows as a part of a job.
            Parts  : constant Positive :=
              (if Positive_64 (VW) * Positive_64 (VH) < Shared_Pixels then 1
               else Positive'Min (VH, Positive'Min (Options.Workers, Bounds.Max_Workers)));

            type Bands is limited new Videolib.Internal.Worker_Pools.Job with null record;
            overriding procedure Run (Item : in out Bands; Part : Natural);
            overriding procedure Run (Item : in out Bands; Part : Natural) is
            begin
               Convert_Rows (Part * VH / Parts, (Part + 1) * VH / Parts - 1);
            end Run;

            Pool : Videolib.Internal.Worker_Pools.Pool;
            Work : aliased Bands;
         begin
            Videolib.Internal.Worker_Pools.Start
              (Pool, Natural'Min (Parts - 1, Videolib.Internal.Worker_Pools.Max_Helpers));
            Videolib.Internal.Worker_Pools.Execute (Pool, Work, Parts);
            Videolib.Internal.Worker_Pools.Stop (Pool);
            Check;
         end Value_Planes;

         procedure Plane_1 (D1 : Byte_Array; L1 : Plane_Layout) is
            procedure Plane_2 (D2 : Byte_Array; L2 : Plane_Layout) is
               procedure Plane_3 (D3 : Byte_Array; L3 : Plane_Layout) is
               begin
                  if Mapped or else Is_Deep (Format) then
                     Value_Planes (D1, D2, D3, L1, L2, L3);
                  else
                     Colour_Planes (D1, D2, D3, L1, L2, L3);
                  end if;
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
         --  A chroma sample without colour, for gray pictures.
         Neutral  : constant Natural := 2 ** (Info.Layout.Bit_Depth - 1);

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

            --  Convert a sample triple and store it as the next pixel. Alpha is in 0 .. 255, or 0 .. 65535 for a
            --  wide picture.
            procedure Put (Luma, Cb, Cr : Natural; Alpha : Natural) is
               CR_Code, CG_Code, CB_Code : Natural;
               R, G, B : Byte;
            begin
               To_Codes (Conv, Luma, Cb, Cr, CR_Code, CG_Code, CB_Code);
               if Wide then
                  declare
                     Data : Byte_Array renames Picture.Deep.Data.all;
                     To   : Byte_Offset := Byte_Offset (Index) * 8 + 1;
                  begin
                     for Value of Codes'(CR_Code, CG_Code, CB_Code, Alpha) loop
                        Data (To) := Byte (Value mod 256);
                        Data (To + 1) := Byte (Value / 256);
                        To := To + 2;
                     end loop;
                  end;
               else
                  if Mapped then
                     Videolib.Internal.Tone_Curves.Map (Curve, CR_Code, CG_Code, CB_Code, R, G, B);
                  else
                     R := Byte (CR_Code);
                     G := Byte (CG_Code);
                     B := Byte (CB_Code);
                  end if;
                  Picture.Pixels.Replace_Element (4 * Index, R);
                  Picture.Pixels.Replace_Element (4 * Index + 1, G);
                  Picture.Pixels.Replace_Element (4 * Index + 2, B);
                  Picture.Pixels.Replace_Element (4 * Index + 3, Byte (Alpha));
               end if;
               Index := Index + 1;
            end Put;

            Opaque : constant Natural := (if Wide then 65_535 else 255);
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
                        case Format is
                           when Gray_8 | Gray_16 =>
                              Put (At_Plane (P1, L1, X, Y), Neutral, Neutral, Opaque);
                           when YUV420_8 .. YUV444_16 =>
                              Put (At_Plane (P1, L1, X, Y), Chroma (P2, L2, X, Y), Chroma (P3, L3, X, Y), Opaque);
                           when GBR_8 =>
                              Put (At_Plane (P1, L1, X, Y), At_Plane (P2, L2, X, Y), At_Plane (P3, L3, X, Y), Opaque);
                           when YUYV_422 =>
                              declare
                                 Luma : constant Natural :=
                                   Natural (P1 (P1'First
                                                + Byte_Offset (Byte_Count (Y) * L1.Stride + Byte_Count (2 * X))));
                                 Pairs : constant Plane_Layout :=
                                   (L1 with delta Width => (L1.Width + 1) / 2, Height => L1.Height);
                              begin
                                 Put (Luma, Chroma (P1, Pairs, X, Y, 1), Chroma (P1, Pairs, X, Y, 3), Opaque);
                              end;
                           when RGB_24 | BGR_24 | RGBX_32 | BGRX_32 | RGBA_32 | BGRA_32 =>
                              declare
                                 Base : constant Byte_Offset :=
                                   P1'First
                                   + Byte_Offset (Byte_Count (Y) * L1.Stride + Byte_Count (X * L1.Element_Bytes));
                                 First  : constant Natural := Natural (P1 (Base));
                                 Second : constant Natural := Natural (P1 (Base + 1));
                                 Third  : constant Natural := Natural (P1 (Base + 2));
                                 Alpha  : constant Natural :=
                                   (if Format in RGBA_32 | BGRA_32
                                    then Natural (P1 (Base + 3)) * (if Wide then 257 else 1) else Opaque);
                              begin
                                 if Format in RGB_24 | RGBX_32 | RGBA_32 then
                                    Put (Second, Third, First, Alpha);
                                 else
                                    Put (Second, First, Third, Alpha);
                                 end if;
                              end;
                           when RGBA_64 =>
                              declare
                                 Base : constant Byte_Offset :=
                                   P1'First + Byte_Offset (Byte_Count (Y) * L1.Stride + Byte_Count (X * 8));

                                 function Get (Part : Byte_Offset) return Natural is
                                   (Natural (P1 (Base + 2 * Part)) + 256 * Natural (P1 (Base + 2 * Part + 1)));
                              begin
                                 Put (Get (1), Get (2), Get (0),
                                      (if Wide then Get (3) else (Get (3) * 255 + 32_767) / 65_535));
                              end;
                        end case;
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
         New_Picture (Picture, VW, VH);
         if Status /= Ok then
            return;
         end if;
         Videolib.Frames.Read_Plane (Item, 1, Plane_1'Access);
      end Convert;

      --  Orient Picture as the frame says.
      procedure Orient is
         T      : constant Videolib.Frames.Orientation := Info.Display;
         Swap   : constant Boolean := Videolib.Frames.Swaps_Axes (T);
         Out_W  : constant Positive := (if Swap then VH else VW);
         Out_H  : constant Positive := (if Swap then VW else VH);
         Turned : Raster (Wide);
         SX, SY : Natural;
      begin
         New_Picture (Turned, Out_W, Out_H);
         if Status /= Ok then
            return;
         end if;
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
                  From : constant Natural := SY * VW + SX;
                  To   : constant Natural := Y * Out_W + X;
               begin
                  if Wide then
                     Turned.Deep.Data (Byte_Offset (To) * 8 + 1 .. Byte_Offset (To) * 8 + 8) :=
                       Picture.Deep.Data (Byte_Offset (From) * 8 + 1 .. Byte_Offset (From) * 8 + 8);
                  else
                     for K in 0 .. 3 loop
                        Turned.Pixels.Replace_Element (4 * To + K, Picture.Pixels.Element (4 * From + K));
                     end loop;
                  end if;
               end;
            end loop;
         end loop;
         Picture := Turned;
      end Orient;

      Is_RGB : constant Boolean := not Is_YCbCr (Format);
   begin
      Status := Ok;
      Written := False;
      if Info.Interlaced then
         if Options.Interlace = Refuse_Interlaced then
            Fail (Report, Render_Interlaced, "interlaced picture: deinterlace it first (Videolib.Filters)");
            Status := Unsupported_Feature;
            return;
         end if;
         Add (Report.Diagnostics, Render_Interlaced, Warning, "interlaced picture rendered with interleaved fields");
      end if;

      --  Colour.
      Desc := Overridden (Info.Colour, Options.Colour);
      Desc := Resolve (Desc, Info.Layout.Height, Is_RGB, Report.Diagnostics);
      if Is_HDR (Desc.Transfer) and then not Wide then
         case Options.HDR is
            when Refuse_HDR =>
               Fail (Report, Render_HDR, "HDR transfer refused by the caller");
               Status := Unsupported_Feature;
               return;
            when Keep_HDR =>
               Add (Report.Diagnostics, Render_HDR, Warning, "HDR transfer rendered without tone mapping");
            when Tone_Map_HDR =>
               Mapped := True;
               Add (Report.Diagnostics, Render_HDR, Information, "HDR transfer tone mapped to standard range");
               if Desc.Primaries = Unknown_Primaries then
                  Desc.Primaries := BT2020_Primaries;
                  Desc.Primaries_Source := Assumed;
                  Add (Report.Diagnostics, Colour_Assumed, Information, "primaries: BT.2020 assumed");
               end if;
               Videolib.Internal.Tone_Curves.Prepare
                 (Curve, Desc.Transfer, Desc.Primaries,
                  Videolib.Internal.Tone_Curves.Peak_Of (Desc.Transfer, Info.Light));
         end case;
      end if;
      if Desc.Primaries not in Unknown_Primaries | BT709_Primaries
        and then not (Mapped and then Videolib.Internal.Tone_Curves.Converts (Desc.Primaries))
      then
         Add (Report.Diagnostics, Render_Primaries_Kept, Information, "primaries kept: no gamut conversion");
      end if;
      declare
         --  A gray picture has no colour differences: only its range matters.
         For_Prepare : Colour_Description := Desc;
      begin
         if Is_Gray (Format) then
            For_Prepare.Matrix := BT601_Matrix;
         end if;
         Prepare (For_Prepare, Info.Layout.Bit_Depth, True, Conv, Status,
                  Peak => (if Wide then 65_535 elsif Mapped then Videolib.Internal.Tone_Curves.Highest_Code
                           else 255));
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
      if Direct and then (Format in YUV420_8 .. YUV444_16 or else (Format = Gray_8 and then not Mapped))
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
         if Wide then
            declare
               Scaled_Up : Raster (True);
            begin
               New_Picture (Scaled_Up, FW, FH);
               if Status /= Ok then
                  return;
               end if;
               Videolib.Internal.Image_Scaling.Scale
                 (Picture.Deep.Data.all, OW, OH, Scaled_Up.Deep.Data.all, FW, FH);
               Picture := Scaled_Up;
            end;
         else
            declare
               Image : constant Imagelib.Image :=
                 Imagelib.Scale ((Width => OW, Height => OH, Pixels => Picture.Pixels), FW, FH);
            begin
               Picture := (Wide => False, Width => FW, Height => FH, Pixels => Image.Pixels);
            end;
         end if;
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
      Picture : Raster (False);
   begin
      Report := (others => <>);
      Result := (others => <>);
      Produce (Item, Picture, Report, Status, Options, Bounds, False, False, None, 0, Written);
      if Status = Ok then
         Result := (Width => Picture.Width, Height => Picture.Height, Pixels => Picture.Pixels);
      else
         Report.Width := 0;
         Report.Height := 0;
      end if;
   end Render;

   procedure Render_Deep
     (Item    : Videolib.Frames.Frame;
      Result  : out Videolib.Frames.Frame;
      Report  : out Render_Report;
      Status  : out Status_Code;
      Options : Render_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
   is
      None    : Byte_Array (1 .. 0);
      Written : Boolean;
      Picture : Raster (True);
      Info    : Videolib.Frames.Frame_Info := Videolib.Frames.Info (Item);
   begin
      Report := (others => <>);
      Result := Videolib.Frames.Null_Frame;
      Produce (Item, Picture, Report, Status, Options, Bounds, True, False, None, 0, Written);
      if Status = Ok then
         Compute_Layout (RGBA_64, Picture.Width, Picture.Height, 16, 1, Info.Layout, Status);
      end if;
      if Status /= Ok then
         Report.Width := 0;
         Report.Height := 0;
         return;
      end if;
      Info.Crop_Left := 0;
      Info.Crop_Top := 0;
      Info.Visible_Width := Picture.Width;
      Info.Visible_Height := Picture.Height;
      if Options.Correct_Aspect or else Options.Mode = Exact_Size then
         Info.Aspect_Known := False;
         Info.Sample_Aspect := (1, 1);
      elsif Options.Orient and then Videolib.Frames.Swaps_Axes (Info.Display) then
         Info.Sample_Aspect := (Info.Sample_Aspect.Denominator, Info.Sample_Aspect.Numerator);
      end if;
      if Options.Orient then
         Info.Display := Videolib.Frames.Upright;
      end if;
      Info.Colour := (Report.Colour with delta Matrix => Identity_Matrix, Sample_Range => Full_Range,
                                               Location => Unknown_Location);
      Result := Videolib.Internal.Frame_Bridge.Make (Info, Picture.Deep);
   end Render_Deep;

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
      Result  : Raster (False);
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
      Produce (Item, Result, Report, Status, Options, Bounds, False, True, Target, Target_Stride, Written);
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
