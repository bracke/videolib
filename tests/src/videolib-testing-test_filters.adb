with Ada.Containers.Vectors;
with Ada.Numerics.Long_Elementary_Functions;
with Imagelib;
with Videolib.Colour;
with Videolib.Diagnostics;
with Videolib.Filters;
with Videolib.Frames;
with Videolib.Internal.Buffers;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Memory_Budget;
with Videolib.Limits;
with Videolib.Pixel_Formats;
with Videolib.Playback;
with Videolib.Players;
with Videolib.Readers;
with Videolib.Testing.Support;
with Videolib.Thumbnails;
with Videolib.Timestamps;

package body Videolib.Testing.Test_Filters is

   use Ada.Numerics.Long_Elementary_Functions;
   use Videolib.Filters;
   use Videolib.Pixel_Formats;
   use Videolib.Testing.Support;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Containers.Count_Type;
   use type Videolib.Colour.Chroma_Location;
   use type Videolib.Timestamps.Time_Base;

   package Frames renames Videolib.Frames;
   package TS renames Videolib.Timestamps;

   ------------------------------------------------------------------------------------------------------------
   --  Pictures.

   function Channels (Format : Pixel_Format) return Positive is
     (case Format is
         when RGB_24 | BGR_24 => 3,
         when RGBX_32 | BGRX_32 | RGBA_32 | BGRA_32 | RGBA_64 => 4,
         when others => 1);

   Account : constant Videolib.Internal.Memory_Budget.Account := Videolib.Internal.Memory_Budget.Create (2 ** 30);

   --  A frame whose samples Paint tells; YUYV_422 is painted as three planes.
   function Painted
     (Format : Pixel_Format;
      W, H   : Positive;
      Depth  : Positive;
      Paint  : not null access function (Plane : Positive; X, Y, Channel : Natural) return Natural)
      return Frames.Frame
   is
      Info    : Frames.Frame_Info;
      Storage : Videolib.Internal.Buffers.Shared_Buffer;
      S       : Status_Code;
   begin
      Compute_Layout (Format, W, H, Depth, 16, Info.Layout, S);
      Check_Status (S, Ok, "layout of a test picture");
      Videolib.Internal.Buffers.Allocate (Storage, Account, Info.Layout.Total_Bytes, S);
      Check_Status (S, Ok, "storage of a test picture");
      Info.Visible_Width := W;
      Info.Visible_Height := H;
      declare
         Data : Byte_Array renames Storage.Data.all;
      begin
         for P in 1 .. Plane_Count (Format) loop
            declare
               L : constant Plane_Layout := Info.Layout.Planes (P);
            begin
               for Y in 0 .. L.Height - 1 loop
                  for X in 0 .. L.Width - 1 loop
                     declare
                        At_Pixel : constant Byte_Offset :=
                          1 + Byte_Offset (L.Offset + Byte_Count (Y) * L.Stride)
                          + Byte_Offset (X * L.Element_Bytes);
                     begin
                        if Format = YUYV_422 then
                           Data (At_Pixel) := Byte (Paint (1, X, Y, 0));
                           Data (At_Pixel + 1) := Byte (Paint ((if X mod 2 = 0 then 2 else 3), X / 2, Y, 0));
                        else
                           for C in 0 .. Channels (Format) - 1 loop
                              declare
                                 V : constant Natural := Paint (Positive (P), X, Y, C);
                              begin
                                 if Is_Deep (Format) then
                                    Data (At_Pixel + 2 * Byte_Offset (C)) := Byte (V mod 256);
                                    Data (At_Pixel + 2 * Byte_Offset (C) + 1) := Byte (V / 256);
                                 else
                                    Data (At_Pixel + Byte_Offset (C)) := Byte (V);
                                 end if;
                              end;
                           end loop;
                        end if;
                     end;
                  end loop;
               end loop;
            end;
         end loop;
      end;
      return Videolib.Internal.Frame_Bridge.Make (Info, Storage);
   end Painted;

   function With_Info (Item : Frames.Frame; Info : Frames.Frame_Info) return Frames.Frame is
   begin
      return Copy : Frames.Frame := Item do
         Videolib.Internal.Frame_Bridge.Update (Copy, Info);
      end return;
   end With_Info;

   --  A value of a frame, whatever its format; outside the picture the nearest inside.
   function Value (F : Frames.Frame; Plane : Positive; X, Y : Integer; Channel : Natural := 0) return Natural is
      Info : constant Frames.Frame_Info := Frames.Info (F);
      Kind : constant Pixel_Format := Info.Layout.Format;
      L    : constant Plane_Layout := Info.Layout.Planes (if Kind = YUYV_422 then 1 else Plane_Number (Plane));
      Wide : constant Positive := (if Kind = YUYV_422 and then Plane > 1 then L.Width / 2 else L.Width);
      XX   : constant Natural := Integer'Max (0, Integer'Min (X, Wide - 1));
      YY   : constant Natural := Integer'Max (0, Integer'Min (Y, L.Height - 1));
   begin
      if Kind = YUYV_422 then
         return Frames.Sample
           (F, 1, (case Plane is when 1 => 2 * XX, when 2 => 4 * XX + 1, when others => 4 * XX + 3), YY);
      elsif Kind = RGBA_64 then
         return Frames.Sample (F, 1, 8 * XX + 2 * Channel, YY)
           + 256 * Frames.Sample (F, 1, 8 * XX + 2 * Channel + 1, YY);
      elsif Kind in Packed_Format then
         return Frames.Sample (F, 1, L.Element_Bytes * XX + Channel, YY);
      else
         return Frames.Sample (F, Plane_Number (Plane), XX, YY);
      end if;
   end Value;

   --  Texture without order, the same every time.
   function Noise (Plane : Positive; X, Y, Channel : Natural) return Natural is
     (((X * 7_919 + Y * 104_729 + Plane * 1_299_709 + Channel * 15_485_863) mod 65_521 * 31_337) mod 65_521);

   type Sample_Format is record
      Format : Pixel_Format;
      Depth  : Positive;
   end record;
   Kinds : constant array (Positive range <>) of Sample_Format :=
     [(Gray_8, 8), (YUV420_8, 8), (YUV422_8, 8), (YUV440_8, 8), (YUV444_8, 8), (YUV420_16, 10), (YUV444_16, 16),
      (GBR_8, 8), (RGB_24, 8), (BGRX_32, 8), (RGBA_32, 8), (RGBA_64, 16), (YUYV_422, 8), (Gray_Alpha_8, 8),
      (Gray_Alpha_16, 12), (YUVA420_8, 8), (YUVA422_16, 10), (YUVA444_8, 8), (YUVA444_16, 12), (GBR_16, 12),
      (GBRA_8, 8), (GBRA_16, 16)];

   --  Whether a value of a frame is alpha, in a plane of its own or in a channel.
   function Holds_Alpha (Format : Pixel_Format; Plane : Positive; Channel : Natural) return Boolean is
     (if Format in Planar_Format then Has_Alpha (Format) and then Plane = Positive (Plane_Count (Format))
      else Has_Alpha (Format) and then Channel = 3);

   --  Whether a plane holds chroma.
   function Holds_Chroma (Format : Pixel_Format; Plane : Positive) return Boolean is
     (Is_YCbCr (Format) and then not Is_Gray (Format) and then Plane in 2 .. 3);

   --  One frame through one filter.
   function Through (Settings : Filter; F : Frames.Frame; Label : String) return Frames.Frame is
      Item : Chain;
      S    : Status_Code;
      R    : Frames.Frame;
   begin
      Configure (Item, [Settings], S);
      Check_Status (S, Ok, Label & ": configure");
      Push (Item, F, S);
      Check_Status (S, Ok, Label & ": push");
      Finish (Item, S);
      Check_Status (S, Ok, Label & ": finish");
      Pull (Item, R, S);
      Check_Status (S, Ok, Label & ": pull");
      return R;
   end Through;

   --  Compare every value of a frame with a definition.
   procedure Compare
     (Got       : Frames.Frame;
      Label     : String;
      Tolerance : Natural;
      Want      : not null access function (Plane : Positive; X, Y, Channel : Natural) return Long_Float;
      Margin    : Natural := 0;
      Planes    : Plane_Number := Plane_Number'Last)
   is
      Info : constant Frames.Frame_Info := Frames.Info (Got);
      Top  : constant Long_Float := Long_Float (2 ** Info.Layout.Bit_Depth - 1);
   begin
      for P in 1 .. Plane_Number'Min (Planes, Plane_Count (Info.Layout.Format)) loop
         declare
            L : constant Plane_Layout := Info.Layout.Planes (P);
         begin
            for Y in Margin .. L.Height - 1 - Margin loop
               for X in Margin .. L.Width - 1 - Margin loop
                  for C in 0 .. Channels (Info.Layout.Format) - 1 loop
                     declare
                        Exact : constant Long_Float :=
                          Long_Float'Max (0.0, Long_Float'Min (Top, Want (Positive (P), X, Y, C)));
                        Have  : constant Natural := Value (Got, Positive (P), X, Y, C);
                     begin
                        if abs (Long_Float (Have) - Long_Float'Floor (Exact + 0.5)) > Long_Float (Tolerance) then
                           Check (False, Label & ": plane" & P'Image & X'Image & Y'Image & C'Image & " is"
                                  & Have'Image & " instead of " & Exact'Image);
                        end if;
                     end;
                  end loop;
               end loop;
            end loop;
         end;
      end loop;
   end Compare;

   function Has_Footroom (Format : Pixel_Format) return Boolean is (Is_YCbCr (Format));

   ------------------------------------------------------------------------------------------------------------
   --  M26-01: geometry.

   procedure Geometry (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      W : constant := 24;
      H : constant := 18;
   begin
      for Kind of Kinds loop
         declare
            Top   : constant Positive := 2 ** Kind.Depth;
            Label : constant String := Format_Image (Kind.Format);
            function Paint (Plane : Positive; X, Y, Channel : Natural) return Natural is
              (Noise (Plane, X, Y, Channel) mod Top);
            Source : constant Frames.Frame := Painted (Kind.Format, W, H, Kind.Depth, Paint'Access);
            function SX (Plane : Positive) return Natural is
              (if Holds_Chroma (Kind.Format, Plane) then Chroma_Shift_X (Kind.Format) else 0);
            function SY (Plane : Positive) return Natural is
              (if Holds_Chroma (Kind.Format, Plane) then Chroma_Shift_Y (Kind.Format) else 0);

            function Cropped (Plane : Positive; X, Y, Channel : Natural) return Long_Float is
              (Long_Float (Value (Source, Plane, X + 4 / 2 ** SX (Plane), Y + 6 / 2 ** SY (Plane), Channel)));
            --  Where chroma is not subsampled along an axis, and for luma always, samples just move.
            function Quarter_Turned (Plane : Positive; X, Y, Channel : Natural) return Long_Float is
              (Long_Float (Value (Source, Plane, Y, H - 1 - X, Channel)));
            function Half_Turned (Plane : Positive; X, Y, Channel : Natural) return Long_Float is
              (Long_Float (Value (Source, Plane, W - 1 - X, H - 1 - Y, Channel)));
            function Back_Turned (Plane : Positive; X, Y, Channel : Natural) return Long_Float is
              (Long_Float (Value (Source, Plane, W - 1 - Y, X, Channel)));
            function Reversed_Columns (Plane : Positive; X, Y, Channel : Natural) return Long_Float is
              (Long_Float (Value (Source, Plane, W - 1 - X, Y, Channel)));
            function Reversed_Rows (Plane : Positive; X, Y, Channel : Natural) return Long_Float is
              (Long_Float (Value (Source, Plane, X, H - 1 - Y, Channel)));
            R : Frames.Frame;
         begin
            R := Through ((Kind => Crop, Left => 4, Top => 6, Width => 10, Height => 8, others => <>), Source, Label);
            Check (Frames.Info (R).Visible_Width = 10 and then Frames.Info (R).Visible_Height = 8,
                   Label & ": crop size");
            Compare (R, Label & " crop", 0, Cropped'Access);
            if SX (2) = 0 and then SY (2) = 0 then
               Compare (Through ((Rotate, Quarter), Source, Label), Label & " quarter", 0, Quarter_Turned'Access);
               Compare (Through ((Rotate, Half), Source, Label), Label & " half", 0, Half_Turned'Access);
               Compare (Through ((Rotate, Three_Quarters), Source, Label), Label & " back", 0, Back_Turned'Access);
               Compare (Through ((Mirror, Left_Right), Source, Label), Label & " mirror", 0, Reversed_Columns'Access);
               Compare (Through ((Mirror, Top_Bottom), Source, Label), Label & " flip", 0, Reversed_Rows'Access);
            else
               --  Luma alone; chroma is checked by position below.
               Compare (Through ((Rotate, Quarter), Source, Label), Label & " quarter", 0, Quarter_Turned'Access,
                        Planes => 1);
               Compare (Through ((Rotate, Half), Source, Label), Label & " half", 0, Half_Turned'Access, Planes => 1);
               Compare (Through ((Rotate, Three_Quarters), Source, Label), Label & " back", 0, Back_Turned'Access,
                        Planes => 1);
               Compare (Through ((Mirror, Left_Right), Source, Label), Label & " mirror", 0, Reversed_Columns'Access,
                        Planes => 1);
               Compare (Through ((Mirror, Top_Bottom), Source, Label), Label & " flip", 0, Reversed_Rows'Access,
                        Planes => 1);
            end if;
         end;
      end loop;
   end Geometry;

   --  Chroma painted by its position in the picture must still tell its position after a filter moved it.
   procedure Chroma_Positions (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Colour;

      procedure Offsets (Place : Chroma_Location; Across, Down : out Long_Float) is
      begin
         Across := (if Place in Center_Location | Top_Location | Bottom_Location then 0.5 else 0.0);
         Down := (case Place is
                     when Top_Left_Location | Top_Location => 0.0,
                     when Bottom_Left_Location | Bottom_Location => 1.0,
                     when others => 0.5);
      end Offsets;

      type Move is (Quarter_Turn, Half_Turn, Back_Turn, Reversed, Flipped, Larger, Smaller);
      type Sample_Formats is array (Positive range <>) of Pixel_Format;
   begin
      for Format of Sample_Formats'[YUV420_16, YUV422_16, YUV440_16] loop
         for Place in Unknown_Location .. Bottom_Location loop
            for Odd in Boolean loop
               for Way in Move loop
                  declare
                     W : constant Positive := (if Odd then 41 else 40);
                     H : constant Positive := (if Odd then 33 else 32);
                     Across, Down : Long_Float;

                     --  The value belonging to a luma position, exact in 16 bits.
                     function Ramp (X, Y : Long_Float) return Long_Float is (4_000.0 + 640.0 * X + 256.0 * Y);

                     function Paint
                       (Plane : Positive; X, Y : Natural; Channel : Natural with Unreferenced) return Natural is
                       (if Plane = 1 then Natural (Ramp (Long_Float (X), Long_Float (Y)))
                        else Natural (Ramp
                          (Long_Float (X * 2 ** Chroma_Shift_X (Format))
                             + (if Chroma_Shift_X (Format) = 1 then Across else 0.0),
                           Long_Float (Y * 2 ** Chroma_Shift_Y (Format))
                             + (if Chroma_Shift_Y (Format) = 1 then Down else 0.0))));

                     Label    : constant String :=
                       Format_Image (Format) & " " & Place'Image & " " & Way'Image & Odd'Image;
                     Settings : constant Filter :=
                       (case Way is
                           when Quarter_Turn => (Rotate, Quarter),
                           when Half_Turn => (Rotate, Half),
                           when Back_Turn => (Rotate, Three_Quarters),
                           when Reversed => (Mirror, Left_Right),
                           when Flipped => (Mirror, Top_Bottom),
                           when Larger => (Scale, 0, 0, 2 * W, 3 * H, Bicubic),
                           when Smaller => (Scale, 0, 0, W / 2, H / 2, Bilinear));
                  begin
                     Offsets (Place, Across, Down);
                     declare
                        Plain  : constant Frames.Frame := Painted (Format, W, H, 16, Paint'Access);
                        Info   : Frames.Frame_Info := Frames.Info (Plain);
                        Result : Frames.Frame;
                        New_Across, New_Down : Long_Float;
                     begin
                        Info.Colour.Location := Place;
                        Result := Through (Settings, With_Info (Plain, Info), Label);
                        Offsets (Frames.Info (Result).Colour.Location, New_Across, New_Down);
                        declare
                           Made : constant Pixel_Format := Frames.Info (Result).Layout.Format;
                           NW   : constant Long_Float := Long_Float (Frames.Info (Result).Visible_Width);
                           NH   : constant Long_Float := Long_Float (Frames.Info (Result).Visible_Height);

                           function Expected
                             (Plane : Positive; X, Y : Natural; Channel : Natural with Unreferenced)
                              return Long_Float
                           is
                              Shift_X : constant Natural := (if Plane > 1 then Chroma_Shift_X (Made) else 0);
                              Shift_Y : constant Natural := (if Plane > 1 then Chroma_Shift_Y (Made) else 0);
                              PX      : constant Long_Float :=
                                Long_Float (X * 2 ** Shift_X) + (if Shift_X = 1 then New_Across else 0.0);
                              PY      : constant Long_Float :=
                                Long_Float (Y * 2 ** Shift_Y) + (if Shift_Y = 1 then New_Down else 0.0);
                              FW      : constant Long_Float := Long_Float (W);
                              FH      : constant Long_Float := Long_Float (H);
                           begin
                              return
                                (case Way is
                                    when Quarter_Turn => Ramp (PY, FH - 1.0 - PX),
                                    when Half_Turn => Ramp (FW - 1.0 - PX, FH - 1.0 - PY),
                                    when Back_Turn => Ramp (FW - 1.0 - PY, PX),
                                    when Reversed => Ramp (FW - 1.0 - PX, PY),
                                    when Flipped => Ramp (PX, FH - 1.0 - PY),
                                    when Larger | Smaller =>
                                      Ramp ((PX + 0.5) * FW / NW - 0.5, (PY + 0.5) * FH / NH - 0.5));
                           end Expected;
                        begin
                           --  At the edges samples are repeated: a margin is left out. A pixel's step is 640; a
                           --  widened triangle follows a slope to a few hundredths of a pixel only.
                           Compare (Result, Label, (if Way = Smaller then 40 else 8), Expected'Access,
                                    Margin => (if Way = Larger then 7 else 2));
                        end;
                     end;
                  end;
               end loop;
            end loop;
         end loop;
      end loop;
   end Chroma_Positions;

   ------------------------------------------------------------------------------------------------------------
   --  M26-01: tones.

   procedure Tones (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Kind of Kinds loop
         declare
            Top    : constant Positive := 2 ** Kind.Depth;
            Unit   : constant Long_Float := Long_Float (Top) / 256.0;
            Black  : constant Long_Float := (if Has_Footroom (Kind.Format) then 16.0 * Unit else 0.0);
            Span   : constant Long_Float :=
              (if Has_Footroom (Kind.Format) then 219.0 * Unit else Long_Float (Top) - 1.0);
            Label  : constant String := Format_Image (Kind.Format);
            function Paint (Plane : Positive; X, Y, Channel : Natural) return Natural is
              (Noise (Plane, X, Y, Channel) mod Top);
            Source : constant Frames.Frame := Painted (Kind.Format, 24, 10, Kind.Depth, Paint'Access);

            function Is_Chroma (Plane : Positive) return Boolean is (Holds_Chroma (Kind.Format, Plane));
            --  Neither alpha nor the unused bytes of BGRX_32 change.
            function Kept (Plane : Positive; Channel : Natural) return Boolean is
              (Channel = 3 or else Holds_Alpha (Kind.Format, Plane, Channel));
            function Whole (V : Long_Float) return Long_Float is (Long_Float'Floor (V + 0.5));

            function Bright (Plane : Positive; X, Y, Channel : Natural) return Long_Float is
               V : constant Long_Float := Long_Float (Value (Source, Plane, X, Y, Channel));
            begin
               return (if Kept (Plane, Channel) or else Is_Chroma (Plane) then V
                       else Black + Whole ((V - Black) * 300.0 / 256.0 + Span * 20.0 / 256.0));
            end Bright;

            function Curved (Plane : Positive; X, Y, Channel : Natural) return Long_Float is
               V : constant Long_Float := Long_Float (Value (Source, Plane, X, Y, Channel));
            begin
               return (if Kept (Plane, Channel) or else Is_Chroma (Plane) or else V <= Black or else V >= Black + Span
                       then V
                       else Black + Span * ((V - Black) / Span) ** (256.0 / 512.0));
            end Curved;

            --  Gray: chroma is neutral, colours become their pixel's BT.709 luma.
            function Colourless (Plane : Positive; X, Y, Channel : Natural) return Long_Float is
               function C (Number : Natural) return Long_Float is
                 (if Kind.Format in GBR_8 .. GBRA_16
                  then Long_Float (Value (Source, (case Number is when 0 => 3, when 1 => 1, when others => 2), X, Y))
                  elsif Kind.Format = BGRX_32 then Long_Float (Value (Source, 1, X, Y, 2 - Number))
                  else Long_Float (Value (Source, 1, X, Y, Number)));
            begin
               if Holds_Alpha (Kind.Format, Plane, Channel) and then Plane > 1 then
                  return Long_Float (Value (Source, Plane, X, Y));
               elsif Is_YCbCr (Kind.Format) then
                  return (if Plane = 1 then Long_Float (Value (Source, 1, X, Y)) else 128.0 * Unit);
               elsif Kept (Plane, Channel) then
                  return Long_Float (Value (Source, 1, X, Y, 3));
               end if;
               return (54.0 * C (0) + 183.0 * C (1) + 19.0 * C (2)) / 256.0;
            end Colourless;

            function Dimmed (Plane : Positive; X, Y, Channel : Natural) return Long_Float is
               V    : constant Long_Float := Long_Float (Value (Source, Plane, X, Y, Channel));
               Zero : constant Long_Float := (if Is_Chroma (Plane) then 128.0 * Unit else Black);
            begin
               return (if Kept (Plane, Channel) then V else Zero + (V - Zero) * 0.25);
            end Dimmed;

            Timed : Frames.Frame_Info := Frames.Info (Source);
         begin
            Compare (Through ((Adjust, 20, 300, 256, 256), Source, Label), Label & " brighter", 0, Bright'Access);
            Compare (Through ((Adjust, 0, 256, 256, 512), Source, Label), Label & " gamma", 0, Curved'Access);
            Compare (Through ((Adjust, 0, 256, 0, 256), Source, Label), Label & " gray", 0, Colourless'Access);
            --  A quarter of a second into a second.
            Timed.PTS := TS.At_Tick (5);
            Timed.Time_Base := (1, 4);
            Compare (Through ((Fade, Fade_In, 1_000_000_000, 1_000_000_000), With_Info (Source, Timed), Label),
                     Label & " fade in", 0, Dimmed'Access);
            Timed.PTS := TS.At_Tick (7);
            Compare (Through ((Fade, Fade_Out, 1_000_000_000, 1_000_000_000), With_Info (Source, Timed), Label),
                     Label & " fade out", 0, Dimmed'Access);
         end;
      end loop;
   end Tones;

   procedure Overlays (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Colour;

      --  Red without transparency on the left, half transparent white on the right.
      function Label_Colour
        (Plane : Positive with Unreferenced; X : Natural; Y : Natural with Unreferenced; Channel : Natural)
         return Natural is
        (if X < 4 then (if Channel in 0 | 3 then 255 else 0) elsif Channel = 3 then 128 else 255);
      function Flat (Plane : Positive; X, Y, Channel : Natural with Unreferenced) return Natural is
        (case Plane is when 1 => 50, when 2 => 100, when others => 150);
      Label  : constant Frames.Frame := Painted (RGBA_32, 8, 4, 8, Label_Colour'Access);
      Plain  : constant Frames.Frame := Painted (YUV420_8, 16, 8, 8, Flat'Access);
      Info   : Frames.Frame_Info := Frames.Info (Plain);
      R      : Frames.Frame;

      function Coloured
        (Plane : Positive with Unreferenced; X, Y : Natural with Unreferenced; Channel : Natural) return Natural is
        (40 * (Channel + 1));
      RGB    : constant Frames.Frame := Painted (RGB_24, 16, 8, 8, Coloured'Access);
   begin
      Info.Colour.Matrix := BT709_Matrix;
      Info.Colour.Sample_Range := Limited_Range;
      R := Through ((Overlay, Label, 4, 2, 256), With_Info (Plain, Info), "overlay");
      --  BT.709 limited red is 63, 102, 240; white 235, 128, 128.
      Check (Value (R, 1, 4, 2) = 63 and then Value (R, 2, 2, 1) = 102 and then Value (R, 3, 2, 1) = 240,
             "red over BT.709" & Value (R, 1, 4, 2)'Image & Value (R, 2, 2, 1)'Image & Value (R, 3, 2, 1)'Image);
      Check (Value (R, 1, 8, 2) = Natural (Long_Float'Floor (50.0 + (235.0 - 50.0) * 128.0 / 255.0 + 0.5))
             and then Value (R, 2, 4, 1) = Natural (Long_Float'Floor (100.0 + 28.0 * 128.0 / 255.0 + 0.5)),
             "half transparent white" & Value (R, 1, 8, 2)'Image & Value (R, 2, 4, 1)'Image);
      Check (Value (R, 1, 3, 2) = 50 and then Value (R, 1, 12, 2) = 50 and then Value (R, 1, 4, 1) = 50
             and then Value (R, 1, 4, 6) = 50 and then Value (R, 2, 1, 1) = 100, "nothing beside the overlay changes");
      --  Half outside, over RGB, at half opacity.
      R := Through ((Overlay, Label, -2, -1, 128), RGB, "overlay on RGB");
      Check (Value (R, 1, 0, 0, 0) = 148 and then Value (R, 1, 0, 0, 1) = 40 and then Value (R, 1, 1, 2, 0) = 148
             and then Value (R, 1, 0, 3, 0) = 40 and then Value (R, 1, 6, 0, 0) = 40,
             "an overlay that begins outside" & Value (R, 1, 0, 0, 0)'Image & Value (R, 1, 0, 0, 1)'Image);
   end Overlays;

   ------------------------------------------------------------------------------------------------------------
   --  M26-01: neighbourhoods.

   procedure Neighbourhoods (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Pi : constant := Ada.Numerics.Pi;

      function Curve (Kernel : Scale_Kernel; X : Long_Float) return Long_Float is
         D : constant Long_Float := abs X;
      begin
         case Kernel is
            when Bilinear =>
               return Long_Float'Max (0.0, 1.0 - D);
            when Bicubic =>
               return (if D < 1.0 then 1.5 * D ** 3 - 2.5 * D ** 2 + 1.0
                       elsif D < 2.0 then -0.5 * D ** 3 + 2.5 * D ** 2 - 4.0 * D + 2.0 else 0.0);
            when Lanczos =>
               return (if D < 1.0E-9 then 1.0 elsif D >= 3.0 then 0.0
                       else Sin (Pi * D) / (Pi * D) * Sin (Pi * D / 3.0) / (Pi * D / 3.0));
         end case;
      end Curve;

      W : constant := 30;
      H : constant := 22;
   begin
      for Kind of Kinds loop
         if Chroma_Shift_X (Kind.Format) = 0 and then Chroma_Shift_Y (Kind.Format) = 0 then
            declare
               Top    : constant Positive := 2 ** Kind.Depth;
               Label  : constant String := Format_Image (Kind.Format);
               --  A deep result may differ by what weights of 14 bits leave open.
               Slack  : constant Natural := (if Kind.Depth > 8 then 24 else 1);
               function Paint (Plane : Positive; X, Y, Channel : Natural) return Natural is
                 (Noise (Plane, X, Y, Channel) mod Top);
               Source : constant Frames.Frame := Painted (Kind.Format, W, H, Kind.Depth, Paint'Access);
            begin
               for Kernel in Scale_Kernel loop
                  for Larger in Boolean loop
                     declare
                        NW : constant Positive := (if Larger then 47 else 13);
                        NH : constant Positive := (if Larger then 31 else 9);

                        --  The sum over all samples near a position, by definition.
                        function Scaled (Plane : Positive; X, Y, Channel : Natural) return Long_Float is
                           RX : constant Long_Float := Long_Float (W) / Long_Float (NW);
                           RY : constant Long_Float := Long_Float (H) / Long_Float (NH);
                           CX : constant Long_Float := (Long_Float (X) + 0.5) * RX - 0.5;
                           CY : constant Long_Float := (Long_Float (Y) + 0.5) * RY - 0.5;
                           Sum, Weights : Long_Float := 0.0;
                        begin
                           for V in Integer (CY) - 10 .. Integer (CY) + 10 loop
                              for U in Integer (CX) - 10 .. Integer (CX) + 10 loop
                                 declare
                                    Weight : constant Long_Float :=
                                      Curve (Kernel, (Long_Float (U) - CX) / Long_Float'Max (1.0, RX))
                                      * Curve (Kernel, (Long_Float (V) - CY) / Long_Float'Max (1.0, RY));
                                 begin
                                    if Weight /= 0.0 then
                                       Sum := Sum + Weight * Long_Float (Value (Source, Plane, U, V, Channel));
                                       Weights := Weights + Weight;
                                    end if;
                                 end;
                              end loop;
                           end loop;
                           return Sum / Weights;
                        end Scaled;
                     begin
                        Compare (Through ((Scale, 0, 0, NW, NH, Kernel), Source, Label),
                                 Label & " " & Kernel'Image & Larger'Image, Slack, Scaled'Access);
                     end;
                  end loop;
               end loop;

               declare
                  Deviation : constant := 1.5;

                  function Blurred (Plane : Positive; X, Y, Channel : Natural) return Long_Float is
                     Sum, Weights : Long_Float := 0.0;
                  begin
                     for V in Y - 5 .. Y + 5 loop
                        for U in X - 5 .. X + 5 loop
                           declare
                              Weight : constant Long_Float :=
                                Exp (-Long_Float ((U - X) ** 2 + (V - Y) ** 2) / (2.0 * Deviation ** 2));
                           begin
                              Sum := Sum + Weight * Long_Float (Value (Source, Plane, U, V, Channel));
                              Weights := Weights + Weight;
                           end;
                        end loop;
                     end loop;
                     return Sum / Weights;
                  end Blurred;

                  function Sharper (Plane : Positive; X, Y, Channel : Natural) return Long_Float is
                     Own : constant Long_Float := Long_Float (Value (Source, Plane, X, Y, Channel));
                  begin
                     return (if Holds_Alpha (Kind.Format, Plane, Channel)
                               or else Holds_Chroma (Kind.Format, Plane) then Own
                             else Own + (Own - Blurred (Plane, X, Y, Channel)) * 0.75);
                  end Sharper;

                  function Quieter (Plane : Positive; X, Y, Channel : Natural) return Long_Float is
                     Own   : constant Integer := Value (Source, Plane, X, Y, Channel);
                     Most  : constant Integer := Integer (Long_Long_Integer (60) * Long_Long_Integer (Top - 1) / 256);
                     Sum   : Long_Float := 0.0;
                     Count : Natural := 0;
                     Info  : constant Plane_Layout := Frames.Info (Source).Layout.Planes (Plane_Number (Plane));
                  begin
                     for V in Integer'Max (0, Y - 1) .. Integer'Min (Info.Height - 1, Y + 1) loop
                        for U in Integer'Max (0, X - 1) .. Integer'Min (Info.Width - 1, X + 1) loop
                           if abs (Value (Source, Plane, U, V, Channel) - Own) <= Most then
                              Sum := Sum + Long_Float (Value (Source, Plane, U, V, Channel));
                              Count := Count + 1;
                           end if;
                        end loop;
                     end loop;
                     return Sum / Long_Float (Count);
                  end Quieter;
               begin
                  Compare (Through ((Blur, 24, 0), Source, Label), Label & " blur", Slack, Blurred'Access);
                  Compare (Through ((Sharpen, 24, 192), Source, Label), Label & " sharpen", Slack, Sharper'Access);
                  Compare (Through ((Denoise, 60), Source, Label), Label & " denoise", 0, Quieter'Access);
               end;
            end;
         end if;
      end loop;
   end Neighbourhoods;

   ------------------------------------------------------------------------------------------------------------
   --  M27-01: pictures with alpha planes and with a chroma sample for four columns.

   function Alike (Left, Right : Frames.Frame) return Boolean is
      A : constant Frames.Frame_Info := Frames.Info (Left);
      B : constant Frames.Frame_Info := Frames.Info (Right);
   begin
      return A.Layout.Format = B.Layout.Format and then A.Layout.Width = B.Layout.Width
        and then A.Layout.Height = B.Layout.Height
        and then (for all P in 1 .. Plane_Count (A.Layout.Format) =>
                    (for all Y in 0 .. A.Layout.Planes (P).Height - 1 =>
                       (for all X in 0 .. A.Layout.Planes (P).Width - 1 =>
                          Frames.Sample (Left, P, X, Y) = Frames.Sample (Right, P, X, Y))));
   end Alike;

   procedure Alpha_And_Few_Chroma (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      function Paint (Plane : Positive; X, Y, Channel : Natural) return Natural is
        (Noise (Plane, X, Y, Channel) mod 256);
      function Channel_Paint (Plane : Positive; X, Y, Channel : Natural) return Natural is
        (Paint ((case Channel is when 0 => 3, when 1 => 1, when 2 => 2, when others => 4), X, Y, Plane - 1));

      Planes_4 : constant Frames.Frame := Painted (GBRA_8, 24, 18, 8, Paint'Access);
      Packed   : constant Frames.Frame := Painted (RGBA_32, 24, 18, 8, Channel_Paint'Access);

      function Logo
        (Plane : Positive with Unreferenced; X, Y, Channel : Natural) return Natural is
        (if Channel = 3 then (X * 37 + Y * 11) mod 256 else (X * 50 + Y * 30 + Channel * 90) mod 256);
      Picture : constant Frames.Frame := Painted (RGBA_32, 9, 7, 8, Logo'Access);

      --  Every filter that makes one frame of one.
      Settings : constant Filter_List :=
        [(Kind => Crop, Left => 4, Top => 4, Width => 13, Height => 9, others => <>),
         (Scale, 0, 0, 31, 11, Bicubic), (Rotate, Quarter), (Rotate, Half), (Mirror, Left_Right),
         (Adjust, 20, 300, 200, 300), (Blur, 24, 0), (Sharpen, 24, 192), (Denoise, 60),
         (Overlay, Picture, 5, 3, 200)];
   begin
      --  The same picture with its colours in planes and in pixels gives the same results.
      for Item of Settings loop
         declare
            Left  : constant Frames.Frame := Through (Item, Planes_4, "GBRA_8 " & Item.Kind'Image);
            Right : constant Frames.Frame := Through (Item, Packed, "RGBA_32 " & Item.Kind'Image);

            function Want (Plane : Positive; X, Y, Channel : Natural) return Long_Float is
              (Long_Float (Value (Right, 1, X, Y, (case Plane is when 1 => 1 + Channel, when 2 => 2, when 3 => 0,
                                                                 when others => 3))));
         begin
            Compare (Left, "GBRA_8 as RGBA_32: " & Item.Kind'Image, 0, Want'Access);
         end;
      end loop;

      --  4:1:1 and 4:1:0 are filtered as 4:2:2 and 4:2:0 with every chroma sample repeated.
      for Format in Pixel_Format range YUV411_8 .. YUV410_8 loop
         declare
            Few  : constant Frames.Frame := Painted (Format, 26, 18, 8, Paint'Access);
            Down : constant Positive := (if Format = YUV410_8 then 2 else 1);

            function Repeated (Plane : Positive; X, Y, Channel : Natural) return Natural is
              (if Plane = 1 then Paint (1, X, Y, Channel) else Paint (Plane, X / 2, Y / Down, Channel));
            More : constant Frames.Frame :=
              Painted ((if Format = YUV411_8 then YUV422_8 else YUV420_8), 26, 18, 8, Repeated'Access);
         begin
            for Item of Settings loop
               Check (Alike (Through (Item, Few, Format_Image (Format)), Through (Item, More, "repeated")),
                      Format_Image (Format) & " as its repeated samples: " & Item.Kind'Image);
            end loop;
         end;
      end loop;

      --  Turned 4:2:2 with alpha has chroma for every sample: smooth chroma stays where it was.
      declare
         function Ramp (Plane : Positive; X, Y : Natural; Channel : Natural with Unreferenced) return Natural is
           (if Plane in 2 .. 3 then 400 + 2 * X * 16 + 8 * Y else (X * 31 + Y * 7) mod 1_024);
         Source : constant Frames.Frame := Painted (YUVA422_16, 24, 18, 10, Ramp'Access);
         Result : constant Frames.Frame := Through ((Rotate, Quarter), Source, "YUVA422_16 turned");

         function Want (Plane : Positive; X, Y : Natural; Channel : Natural with Unreferenced) return Long_Float is
           (if Plane in 2 .. 3 then Long_Float (400 + Natural'Min (Y, 22) * 16 + 8 * (17 - X))
            else Long_Float (Value (Source, Plane, Y, 17 - X)));
      begin
         Check (Frames.Info (Result).Layout.Format = YUVA444_16, "turned 4:2:2 with alpha becomes 4:4:4 with alpha");
         Compare (Result, "YUVA422_16 turned", 0, Want'Access);
      end;

      --  An overlay on 4:2:0 with alpha: the frame counts for its alpha times what the overlay leaves.
      declare
         function Flat (Plane : Positive; X, Y, Channel : Natural with Unreferenced) return Natural is
           (case Plane is when 1 => 50, when 2 => 100, when 3 => 150, when others => 51);
         function White
           (Plane : Positive with Unreferenced; X, Y : Natural with Unreferenced; Channel : Natural) return Natural is
           (if Channel = 3 then 102 else 255);
         R : constant Frames.Frame :=
           Through ((Overlay, Painted (RGBA_32, 4, 4, 8, White'Access), 2, 2, 256),
                    Painted (YUVA420_8, 12, 8, 8, Flat'Access), "overlay on 4:2:0 with alpha");
         --  Cover 0.4, under it 0.6 * 0.2 = 0.12, together 0.52.
      begin
         Check (Value (R, 4, 3, 3) = 133 and then Value (R, 4, 0, 0) = 51, "alpha under an overlay"
                & Value (R, 4, 3, 3)'Image);
         Check (Value (R, 1, 3, 3) = Natural (Long_Float'Floor ((50.0 * 0.12 + 235.0 * 0.4) / 0.52 + 0.5))
                and then Value (R, 2, 1, 1) = Natural (Long_Float'Floor ((100.0 * 0.12 + 128.0 * 0.4) / 0.52 + 0.5)),
                "colours under an overlay" & Value (R, 1, 3, 3)'Image & Value (R, 2, 1, 1)'Image);
      end;
   end Alpha_And_Few_Chroma;

   ------------------------------------------------------------------------------------------------------------
   --  M26-02: fields.

   Wide : constant := 64;
   High : constant := 36;

   --  A flat block that moves to the right over a smooth ground, at a time counted in fields.
   function Scene (Time : Natural; Plane : Positive; X, Y : Natural) return Natural is
      Luma_X : constant Natural := (if Plane = 1 then X else 2 * X);
      Luma_Y : constant Natural := (if Plane = 1 then Y else 2 * Y);
      Left   : constant Natural := 4 + 3 * Time;
   begin
      return (if Luma_X in Left .. Left + 15 and then Luma_Y in 8 .. 27 then (if Plane = 1 then 210 else 180)
              elsif Plane = 1 then 40 + Luma_X else 110);
   end Scene;

   --  The frame of the fields at two times.
   function Woven (Upper, Lower : Natural; Number : Natural; Top_First : Boolean; Marked : Boolean := True)
      return Frames.Frame
   is
      function Paint (Plane : Positive; X, Y : Natural; Channel : Natural with Unreferenced) return Natural is
        (Scene ((if Y mod 2 = 0 then Upper else Lower), Plane, X, Y));
      Plain : constant Frames.Frame := Painted (YUV420_8, Wide, High, 8, Paint'Access);
      Info  : Frames.Frame_Info := Frames.Info (Plain);
   begin
      Info.Interlaced := Marked;
      Info.Top_First := Top_First;
      Info.PTS := TS.At_Tick (Tick (Number) * 1_001);
      Info.Duration := TS.At_Tick (1_001);
      Info.Time_Base := (1, 30_000);
      return With_Info (Plain, Info);
   end Woven;

   --  Rows that stand out from both beside them: what is seen of two fields where something moved.
   function Combed (F : Frames.Frame) return Natural is
      Count : Natural := 0;
   begin
      for P in 1 .. 3 loop
         for Y in 1 .. Frames.Info (F).Layout.Planes (Plane_Number (P)).Height - 2 loop
            for X in 0 .. Frames.Info (F).Layout.Planes (Plane_Number (P)).Width - 1 loop
               declare
                  Up   : constant Integer := Value (F, P, X, Y) - Value (F, P, X, Y - 1);
                  Down : constant Integer := Value (F, P, X, Y) - Value (F, P, X, Y + 1);
               begin
                  if (Up > 10 and then Down > 10) or else (Up < -10 and then Down < -10) then
                     Count := Count + 1;
                  end if;
               end;
            end loop;
         end loop;
      end loop;
      return Count;
   end Combed;

   function Same_Picture (Left, Right : Frames.Frame) return Boolean is
   begin
      for P in 1 .. 3 loop
         for Y in 0 .. Frames.Info (Left).Layout.Planes (Plane_Number (P)).Height - 1 loop
            for X in 0 .. Frames.Info (Left).Layout.Planes (Plane_Number (P)).Width - 1 loop
               if Value (Left, P, X, Y) /= Value (Right, P, X, Y) then
                  return False;
               end if;
            end loop;
         end loop;
      end loop;
      return Frames.Info (Left).Layout.Height = Frames.Info (Right).Layout.Height;
   end Same_Picture;

   package Frame_Vectors is new Ada.Containers.Vectors (Positive, Frames.Frame, Frames."=");
   subtype Frame_List is Frame_Vectors.Vector;

   --  All frames through filters.
   function Filtered (Filters : Filter_List; Input : Frame_List; Workers : Positive := 4) return Frame_List is
      Item   : Chain;
      Output : Frame_List;
      S      : Status_Code;

      procedure Take is
         F : Frames.Frame;
      begin
         loop
            Pull (Item, F, S);
            exit when S /= Ok;
            Output.Append (F);
         end loop;
      end Take;
   begin
      Configure (Item, Filters, S, Workers => Workers);
      Check_Status (S, Ok, "filters");
      for F of Input loop
         Push (Item, F, S);
         Check_Status (S, Ok, "push");
         Take;
         Check_Status (S, Need_Input, "all taken");
      end loop;
      Finish (Item, S);
      Check_Status (S, Ok, "finish");
      Take;
      Check_Status (S, End_Of_Stream, "end");
      return Output;
   end Filtered;

   procedure Moving_Fields (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Top_First in Boolean loop
         declare
            Input : Frame_List;
         begin
            for N in 0 .. 7 loop
               Input.Append (Woven (Upper     => 2 * N + (if Top_First then 0 else 1),
                                    Lower     => 2 * N + (if Top_First then 1 else 0),
                                    Number    => N,
                                    Top_First => Top_First));
            end loop;
            Check ((for all F of Input => Combed (F) > 30), "the fields differ where the block moves");
            for Method in Deinterlace_Method loop
               for Rate in Deinterlace_Rate loop
                  declare
                     Output : constant Frame_List := Filtered ([Filter'(Deinterlace, Method, Rate)], Input);
                     Label  : constant String := Method'Image & " " & Rate'Image & " " & Top_First'Image;
                     Each   : constant Positive := (if Rate = Field_Rate and then Method /= Blend then 2 else 1);
                  begin
                     Check (Natural (Output.Length) = 8 * Each, Label & ": pictures" & Output.Length'Image);
                     for I in 1 .. Natural (Output.Length) loop
                        declare
                           Info : constant Frames.Frame_Info := Frames.Info (Output (I));
                           Time : constant Natural := (if Each = 2 then I - 1 else 2 * (I - 1));
                           Truth : constant Frames.Frame := Woven (Time, Time, 0, True);
                        begin
                           Check (not Info.Interlaced, Label & ": told progressive");
                           Check (Combed (Output (I)) = 0,
                                  Label & ": combing in picture" & I'Image & Combed (Output (I))'Image);
                           Check (TS.Compare (Info.PTS.Value, Info.Time_Base, Tick (I - 1) * 1_001,
                                              (1, 30_000 * Positive_64 (Each))) = 0
                                  and then TS.Compare (Info.Duration.Value, Info.Time_Base, 1_001,
                                                       (1, 30_000 * Positive_64 (Each))) = 0,
                                  Label & ": time of picture" & I'Image);
                           if Method /= Blend then
                              --  Away from the upper and lower edge of the block the picture is that of its moment.
                              for Y in 10 .. 25 loop
                                 for X in 0 .. Wide - 1 loop
                                    Check (Value (Output (I), 1, X, Y) = Value (Truth, 1, X, Y),
                                           Label & ": picture" & I'Image & " at" & X'Image & Y'Image);
                                 end loop;
                              end loop;
                           end if;
                        end;
                     end loop;
                  end;
               end loop;
            end loop;
         end;
      end loop;
   end Moving_Fields;

   procedure Still_Fields (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      function Paint (Plane : Positive; X, Y, Channel : Natural) return Natural is
        (Noise (Plane, X, Y, Channel) mod 256);
      Still  : constant Frames.Frame := Painted (YUV422_8, Wide, High, 8, Paint'Access);
      Info   : Frames.Frame_Info := Frames.Info (Still);
      Input  : Frame_List;
      Moving : Frame_List;
   begin
      Info.Interlaced := True;
      for N in 0 .. 4 loop
         Info.PTS := TS.At_Tick (Tick (N));
         Info.Duration := TS.At_Tick (1);
         Info.Time_Base := (1, 25);
         Input.Append (With_Info (Still, Info));
      end loop;
      for F of Filtered ([Filter'(Deinterlace, Adaptive, Field_Rate)], Input) loop
         Check (Same_Picture (F, Still) and then not Frames.Info (F).Interlaced, "a still picture stays as it is");
      end loop;
      Check (not Same_Picture (Filtered ([Filter'(Deinterlace, One_Field, Frame_Rate)], Input).First_Element, Still),
             "one field alone loses detail");
      --  Progressive frames are handed on themselves.
      Moving.Append (Woven (3, 3, 0, True, Marked => False));
      Check (Same_Picture (Filtered (Deinterlaced, Moving).First_Element, Moving.First_Element),
             "progressive pictures pass");
      --  Alone, as for a thumbnail, movement is seen by the rows themselves.
      Moving := [Woven (0, 3, 0, True)];
      Check (Combed (Moving.First_Element) > 0 and then Combed (Filtered (Deinterlaced, Moving).First_Element) = 0,
             "a single frame has no combing left");
   end Still_Fields;

   procedure Film (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Pictures : constant := 24;
   begin
      for Top_First in Boolean loop
         for Skipped in 0 .. 4 loop
            declare
               Fields : array (0 .. 5 * Pictures / 2 - 1) of Natural;
               Next   : Natural := 0;
               Input  : Frame_List;
               Output : Frame_List;
               Seen   : Natural := 0;
               Label  : constant String := "film" & Skipped'Image & " " & Top_First'Image;
            begin
               --  Two fields of one picture, three of the next.
               for P in 0 .. Pictures - 1 loop
                  for Copy in 1 .. (if P mod 2 = 0 then 2 else 3) loop
                     Fields (Next) := P;
                     Next := Next + 1;
                  end loop;
               end loop;
               for N in Skipped .. Next / 2 - 1 loop
                  Input.Append
                    (Woven (Upper     => Fields (if Top_First then 2 * N else 2 * N + 1),
                            Lower     => Fields (if Top_First then 2 * N + 1 else 2 * N),
                            Number    => N,
                            Top_First => Top_First));
               end loop;
               Output := Filtered ([Filter'(Kind => Restore_Film)], Input);
               for F of Output loop
                  if not Frames.Info (F).Interlaced then
                     declare
                        Info   : constant Frames.Frame_Info := Frames.Info (F);
                        --  The number of the picture by its time: each takes 5/4 of a frame.
                        Number : constant Natural := Natural (Info.PTS.Value / (5 * 1_001));
                     begin
                        Seen := Seen + 1;
                        Check (Info.Time_Base = (1, 120_000) and then Info.PTS.Value mod (5 * 1_001) = 0
                               and then Info.Duration.Value = 5 * 1_001, Label & ": film times");
                        Check (Same_Picture (F, Woven (Number, Number, 0, True)),
                               Label & ": picture" & Number'Image);
                     end;
                  end if;
               end loop;
               --  Whole groups of five frames become four; what is before the first and after the last passes.
               Check (Seen >= 4 * ((Natural (Input.Length) - 4) / 5)
                      and then Natural (Output.Length) = Natural (Input.Length) - Seen / 4,
                      Label & ": pictures" & Seen'Image & " of" & Output.Length'Image);
               Output := Filtered ([Filter'(Kind => Restore_Film), Filter'(Deinterlace, others => <>)], Input);
               Check ((for all F of Output => Combed (F) = 0), Label & ": no combing with a deinterlacer after it");
            end;
         end loop;
      end loop;
      --  Real 60-field video is not film.
      declare
         Input : Frame_List;
      begin
         for N in 0 .. 11 loop
            Input.Append (Woven (2 * N mod 13, (2 * N + 1) mod 13, N, True));
         end loop;
         Check ((for all F of Filtered ([Filter'(Kind => Restore_Film)], Input) => Frames.Info (F).Interlaced),
                "interlaced video passes");
      end;
   end Film;

   ------------------------------------------------------------------------------------------------------------
   --  M26-03: chains.

   function Many_Filters return Filter_List is
      function Paint (Plane : Positive with Unreferenced; X, Y : Natural; Channel : Natural) return Natural is
        (if Channel = 3 then 200 else (X * 9 + Y * 5 + Channel * 60) mod 256);
   begin
      return
        [Filter'(Deinterlace, Adaptive, Field_Rate),
         Filter'(Denoise, 4),
         Filter'(Scale, 0, 0, 90, 50, Lanczos),
         Filter'(Rotate, Quarter),
         Filter'(Sharpen, 12, 100),
         Filter'(Adjust, 5, 270, 300, 230),
         Filter'(Overlay, Painted (RGBA_32, 20, 10, 8, Paint'Access), 7, 9, 200),
         Filter'(Blur, 9, 0),
         Filter'(Fade, Fade_In, 0, 200_000_000),
         Filter'(Change_Rate, 25, 1)];
   end Many_Filters;

   function Moving_Input (Count : Positive) return Frame_List is
     ([for N in 1 .. Count => Woven (2 * N - 2, 2 * N - 1, N - 1, True)]);

   procedure Chains (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Input  : constant Frame_List := Moving_Input (10);
      Serial : constant Frame_List := Filtered (Many_Filters, Input, Workers => 1);
   begin
      --  Ten frames of 1001/30000 s are 333.7 ms: 25 frames a second begin at 0, 40 .. 320.
      Check (Natural (Serial.Length) = 9, "frames at 25 a second:" & Serial.Length'Image);
      for I in 1 .. Natural (Serial.Length) loop
         Check (Frames.Info (Serial (I)).PTS.Value = Tick (I - 1) * 40_000_000
                and then Frames.Info (Serial (I)).Duration.Value = 40_000_000
                and then Frames.Info (Serial (I)).Visible_Width = 50
                and then Frames.Info (Serial (I)).Visible_Height = 90, "time and size of picture" & I'Image);
      end loop;
      for Workers in 2 .. 5 loop
         declare
            Parallel : constant Frame_List := Filtered (Many_Filters, Input, Workers);
         begin
            Check (Natural (Parallel.Length) = Natural (Serial.Length)
                   and then (for all I in 1 .. Natural (Serial.Length) => Same_Picture (Serial (I), Parallel (I))),
                   "the same pictures with" & Workers'Image & " workers");
         end;
      end loop;
      --  Repeating and dropping.
      declare
         Doubled : constant Frame_List := Filtered ([Filter'(Change_Rate, 60_000, 1_001)], Input);
         Thinned : constant Frame_List := Filtered ([Filter'(Change_Rate, 10_000, 1_001)], Input);
      begin
         Check (Natural (Doubled.Length) = 20 and then Natural (Thinned.Length) = 4,
                "changed rates" & Doubled.Length'Image & Thinned.Length'Image);
         Check ((for all I in 1 .. 20 => Same_Picture (Doubled (I), Input ((I + 1) / 2)))
                and then (for all I in 1 .. 4 => Same_Picture (Thinned (I), Input (3 * I - 2))),
                "the picture shown at each time");
      end;
   end Chains;

   function Painted_Large return Frames.Frame is
      function Paint (Plane : Positive; X, Y, Channel : Natural) return Natural is
        (Noise (Plane, X, Y, Channel) mod 256);
   begin
      return Painted (YUV420_8, 120, 12, 8, Paint'Access);
   end Painted_Large;

   procedure Limits (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Item       : Chain;
      F          : Frames.Frame;
      S          : Status_Code;
      Live, Peak : Byte_Count;
      Bounds     : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token      : constant Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
      Input      : constant Frame_List := Moving_Input (3);
      Small      : constant Filter := (Scale, 0, 0, 32, 18, Bilinear);
      Too_Many   : constant Filter_List := [for I in 1 .. 17 => Filter'(Mirror, Left_Right)];
   begin
      Push (Item, Input (1), S);
      Check_Status (S, Invalid_State, "push before configuration");
      Pull (Item, F, S);
      Check_Status (S, Invalid_State, "pull before configuration");
      Configure (Item, Too_Many, S);
      Check_Status (S, Invalid_Argument, "too many filters");
      Configure (Item, [Filter'(Scale, 0, 0, 9_000, 10, Bilinear)], S);
      Check_Status (S, Over_Limit, "too large a size");
      Configure (Item, [Filter'(Kind => Overlay, others => <>)], S);
      Check_Status (S, Invalid_Argument, "an overlay without a picture");
      Configure (Item, [Filter'(Fade, Fade_In, 0, 0)], S);
      Check_Status (S, Invalid_Argument, "a fade without length");
      Configure (Item, [Small], S, Workers => 9);
      Check_Status (S, Over_Limit, "too many workers");
      Check (not Is_Configured (Item), "a refused chain is not configured");

      Configure (Item, [Small], S, Token => Token);
      Check_Status (S, Ok, "configured");
      Push (Item, Frames.Null_Frame, S);
      Check_Status (S, Invalid_Argument, "the null frame");
      Pull (Item, F, S);
      Check_Status (S, Need_Input, "nothing yet");
      Push (Item, Input (1), S);
      Check_Status (S, Ok, "first frame");
      Push (Item, Input (2), S);
      Check_Status (S, Need_Output, "a result waits");
      Pull (Item, F, S);
      Check_Status (S, Ok, "the result");
      Accounting (Item, Live, Peak);
      Check (Live > 0 and then Peak >= Live, "the result is charged");
      Frames.Release (F);
      Accounting (Item, Live, Peak);
      Check (Live = 0, "nothing stays charged" & Live'Image);
      Videolib.Limits.Cancel (Token);
      Push (Item, Input (2), S);
      Check_Status (S, Cancelled, "cancelled");
      Pull (Item, F, S);
      Check_Status (S, Cancelled, "the failure stays");
      Push (Item, Input (2), S);
      Check_Status (S, Invalid_State, "no more input after a failure");

      Bounds.Max_Session_Memory := 1_000;
      Configure (Item, [Small, Filter'(Blur, 16, 0)], S, Bounds);
      Check_Status (S, Ok, "little memory");
      Push (Item, Input (1), S);
      Check_Status (S, Over_Limit, "the memory limit");
      Accounting (Item, Live, Peak);
      Check (Live = 0 and then Peak <= 1_000, "a refused frame leaves nothing");
      Bounds := Videolib.Limits.Default_Limits;
      Bounds.Max_Work_Units := 500;
      Configure (Item, [Small], S, Bounds);
      Push (Item, Input (1), S);
      Check_Status (S, Over_Limit, "the work limit");

      --  A chain starts anew after a failure.
      Configure (Item, [Filter'(Crop, 0, 0, 100, 10, Bilinear)], S);
      Push (Item, Input (1), S);
      Check_Status (S, Invalid_Argument, "a rectangle outside the picture");
      Reset (Item);
      Push (Item, Painted_Large, S);
      Check_Status (S, Ok, "after a reset");
      Finish (Item, S);
      Check_Status (S, Ok, "finish");
      Push (Item, Input (1), S);
      Check_Status (S, Invalid_State, "nothing after the end");
      Pull (Item, F, S);
      Check (S = Ok and then Frames.Info (F).Visible_Width = 100, "the last result");
      Pull (Item, F, S);
      Check_Status (S, End_Of_Stream, "the end");
      Close (Item);
      Close (Item);
      Pull (Item, F, S);
      Check_Status (S, Invalid_State, "closed");
   end Limits;

   --  A session's frames, one step after another.
   function Stepped (Path : String; Options : Videolib.Playback.Session_Options) return Frame_List is
      Item   : Videolib.Playback.Session;
      F      : Frames.Frame;
      S      : Status_Code;
      Event  : Videolib.Playback.Event;
      Told   : Status_Code;
      Output : Frame_List;
   begin
      Videolib.Playback.Open_File (Item, Path, S, Options);
      Check_Status (S, Ok, Path);
      Videolib.Playback.Play (Item, S);
      Videolib.Playback.Pause (Item, S);
      Check_Status (S, Ok, "pause");
      loop
         Videolib.Playback.Step_Forward (Item, F, S);
         exit when S /= Ok;
         Output.Append (F);
         loop
            Videolib.Playback.Next_Event (Item, Event, Told);
            exit when Told /= Ok;
         end loop;
      end loop;
      Check_Status (S, End_Of_Stream, Path & ": steps");
      --  Back over the last pictures.
      Videolib.Playback.Seek (Item, 0, Videolib.Readers.Exact_At_Or_After, F, S);
      Check (S = Ok and then Same_Picture (F, Output.First_Element), Path & ": back at the first picture");
      Videolib.Playback.Close (Item);
      return Output;
   end Stepped;

   procedure In_Use (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Videolib.Playback.Execution_Mode;
      type Name_Access is not null access constant String;
      type Name_List is array (Positive range <>) of Name_Access;
      MPEG2 : aliased constant String := "fixtures/coded/mpeg2_fields.mkv";
      MPEG4 : aliased constant String := "fixtures/coded/mpeg4_fields.avi";
   begin
      for Path of Name_List'[MPEG2'Access, MPEG4'Access] loop
         declare
            Plain  : constant Frame_List := Stepped (Path.all, (others => <>));
            Single : constant Frame_List := Stepped (Path.all, (Filters => Deinterlaced, others => <>));
            Fields : constant Filter_List := [Filter'(Deinterlace, Adaptive, Field_Rate)];
            Double : constant Frame_List := Stepped (Path.all, (Filters => Fields, others => <>));
            Ahead  : constant Frame_List :=
              Stepped (Path.all, (Mode => Videolib.Playback.Asynchronous, Filters => Fields, others => <>));
            Direct : constant Frame_List := Filtered (Fields, Plain);
            Image  : Imagelib.Image;
            Report : Videolib.Thumbnails.Thumbnail_Report;
            S      : Status_Code;
         begin
            --  As FFmpeg tells it: every frame interlaced, the lower field first.
            Check ((for all F of Plain => Frames.Info (F).Interlaced and then not Frames.Info (F).Top_First),
                   Path.all & ": field order");
            Check (Single.Length = Plain.Length
                   and then (for all F of Single => not Frames.Info (F).Interlaced),
                   Path.all & ": a session deinterlaces");
            Check (Double.Length = Direct.Length and then Double.Length > Plain.Length
                   and then Ahead.Length = Direct.Length,
                   Path.all & ": pictures at the field rate" & Double.Length'Image);
            Check ((for all I in 1 .. Natural (Direct.Length) =>
                      Same_Picture (Direct (I), Double (I)) and then Same_Picture (Direct (I), Ahead (I))),
                   Path.all & ": the pictures of the chain itself");
            Videolib.Thumbnails.Extract_File (Path.all, (others => <>), Image, Report, S);
            Check (S = Ok and then not Videolib.Diagnostics.Contains
                     (Report.Render.Diagnostics, Videolib.Diagnostics.Render_Interlaced), Path.all & ": thumbnail");
            Videolib.Thumbnails.Extract_File (Path.all, (Filters => No_Filters, others => <>), Image, Report, S);
            Check (S = Ok and then Videolib.Diagnostics.Contains
                     (Report.Render.Diagnostics, Videolib.Diagnostics.Render_Interlaced), Path.all & ": as it is");
         end;
         declare
            Player : Videolib.Players.Player;
            F      : Frames.Frame;
            S      : Status_Code;
         begin
            Videolib.Players.Play_File (Player, Path.all, S, Sound => False);
            Check_Status (S, Ok, Path.all & ": play");
            for Try in 1 .. 500 loop
               Videolib.Players.Current_Frame (Player, F);
               exit when not Frames.Is_Null (F);
               delay 0.01;
            end loop;
            Check (not Frames.Is_Null (F) and then not Frames.Info (F).Interlaced,
                   Path.all & ": a player deinterlaces");
            Videolib.Players.Stop (Player);
         end;
      end loop;
   end In_Use;

   ------------------------------------------------------------------------------------------------------------

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Geometry'Access, "M26-01 crop, rotate and mirror move every sample as defined");
      Register_Routine (T, Chroma_Positions'Access, "M26-01 chroma keeps its place when turned, mirrored and scaled");
      Register_Routine (T, Tones'Access, "M26-01 adjust and fade equal their formulas");
      Register_Routine (T, Overlays'Access, "M26-01 overlays mix by alpha in the frame's colours");
      Register_Routine (T, Neighbourhoods'Access, "M26-01 scale, blur, sharpen and denoise equal their sums");
      Register_Routine (T, Alpha_And_Few_Chroma'Access, "M27-01 filters keep to alpha planes, 4:1:1 and 4:1:0");
      Register_Routine (T, Moving_Fields'Access, "M26-02 no combing is left of moving pictures");
      Register_Routine (T, Still_Fields'Access, "M26-02 still and progressive pictures stay unchanged");
      Register_Routine (T, Film'Access, "M26-02 film is restored from 2:3 pulldown");
      Register_Routine (T, Chains'Access, "M26-03 chains keep times and do not depend on the workers");
      Register_Routine (T, Limits'Access, "M26-03 budgets, cancellation and states of a chain");
      Register_Routine (T, In_Use'Access, "M26-03 sessions, players and thumbnails use filters");
   end Register_Tests;

   overriding function Name (T : Test) return AUnit.Message_String is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("M26 filters");
   end Name;

end Videolib.Testing.Test_Filters;
