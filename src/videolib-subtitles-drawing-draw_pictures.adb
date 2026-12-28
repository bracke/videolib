with Videolib.Subtitles.Bitmaps;

separate (Videolib.Subtitles.Drawing)
procedure Draw_Pictures
  (Item    : in out Painter;
   Time    : Tick;
   Picture : in out Layer;
   Drawn   : out Boolean;
   Options : Drawing_Options)
is
   package Bitmaps renames Videolib.Subtitles.Bitmaps;

   --  Red, green, blue, each times alpha, and alpha.
   type Tint is array (1 .. 4) of Float;
   type Tint_Array is array (Natural range <>) of Tint;
   type Tint_Access is access Tint_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Tint_Array, Tint_Access);

   procedure Draw_One (Part : Videolib.Subtitles.Pictures.Placed_Bitmap; Canvas_Wide, Canvas_High : Positive) is
      Wide    : constant Natural := Bitmaps.Width (Part.Image);
      High    : constant Natural := Bitmaps.Height (Part.Image);
      Shades  : constant Bitmaps.Palette := Bitmaps.Colours (Part.Image);
      Samples : Sample_Access;

      function Shade (X, Y : Natural) return Bitmaps.Colour is
        (Shades (Samples (Byte_Offset (Y) * Byte_Offset (Wide) + Byte_Offset (X) + 1)));

      procedure Draw_Exact is
      begin
         for Y in 0 .. Integer'Min (High, Picture.Height - Part.Top) - 1 loop
            for X in 0 .. Integer'Min (Wide, Picture.Width - Part.Left) - 1 loop
               declare
                  C : constant Bitmaps.Colour := Shade (X, Y);
               begin
                  Blend (Picture, Part.Left + X, Part.Top + Y,
                         C.Red, C.Green, C.Blue, C.Alpha);
               end;
            end loop;
         end loop;
      end Draw_Exact;

      --  How far a place in the picture is from the middle of a sample decides how much of it is taken; when the
      --  picture is smaller than the canvas, a place takes from all samples that fall on it.
      procedure Draw_Scaled is
         Step_X  : constant Float := Float (Canvas_Wide) / Float (Picture.Width);
         Step_Y  : constant Float := Float (Canvas_High) / Float (Picture.Height);
         Reach_X : constant Float := Float'Max (1.0, Step_X);
         Reach_Y : constant Float := Float'Max (1.0, Step_Y);

         function First_Of (Place : Natural; Step, Reach : Float; Total : Positive) return Natural is
           (Integer'Max (0, Integer'Min (Total, Integer (Float'Floor ((Float (Place) - Reach) / Step)))));
         function Last_Of (Place, Size : Natural; Step, Reach : Float; Total : Positive) return Integer is
           (Integer'Min (Total - 1, Integer (Float'Ceiling ((Float (Place + Size) + Reach) / Step))));

         X0 : constant Natural := First_Of (Part.Left, Step_X, Reach_X, Picture.Width);
         X1 : constant Integer := Last_Of (Part.Left, Wide, Step_X, Reach_X, Picture.Width);
         Y0 : constant Natural := First_Of (Part.Top, Step_Y, Reach_Y, Picture.Height);
         Y1 : constant Integer := Last_Of (Part.Top, High, Step_Y, Reach_Y, Picture.Height);
         --  The rows of the bitmap at the picture's width.
         Rows : Tint_Access;
         Row_Wide : Natural;
      begin
         if X1 < X0 or else Y1 < Y0 then
            return;
         end if;
         Row_Wide := X1 - X0 + 1;
         Rows := new Tint_Array'(0 .. Row_Wide * High - 1 => [others => 0.0]);
         for X in X0 .. X1 loop
            declare
               Middle : constant Float := (Float (X) + 0.5) * Step_X - 0.5 - Float (Part.Left);
               Low    : constant Integer := Integer (Float'Ceiling (Middle - Reach_X));
               Top    : constant Integer := Integer (Float'Floor (Middle + Reach_X));
               Total  : Float := 0.0;
            begin
               for S in Low .. Top loop
                  Total := Total + Float'Max (0.0, 1.0 - abs (Float (S) - Middle) / Reach_X);
               end loop;
               for S in Integer'Max (0, Low) .. Integer'Min (Wide - 1, Top) loop
                  declare
                     Weight : constant Float := Float'Max (0.0, 1.0 - abs (Float (S) - Middle) / Reach_X) / Total;
                  begin
                     for Y in 0 .. High - 1 loop
                        declare
                           C : constant Bitmaps.Colour := Shade (S, Y);
                           A : constant Float := Weight * Float (C.Alpha);
                           T : Tint renames Rows (Y * Row_Wide + X - X0);
                        begin
                           if C.Alpha > 0 then
                              T := [T (1) + A * Float (C.Red), T (2) + A * Float (C.Green),
                                    T (3) + A * Float (C.Blue), T (4) + A];
                           end if;
                        end;
                     end loop;
                  end;
               end loop;
            end;
         end loop;
         for Y in Y0 .. Y1 loop
            declare
               Middle : constant Float := (Float (Y) + 0.5) * Step_Y - 0.5 - Float (Part.Top);
               Low    : constant Integer := Integer (Float'Ceiling (Middle - Reach_Y));
               Top    : constant Integer := Integer (Float'Floor (Middle + Reach_Y));
               Total  : Float := 0.0;
               Sum    : Tint;
            begin
               for S in Low .. Top loop
                  Total := Total + Float'Max (0.0, 1.0 - abs (Float (S) - Middle) / Reach_Y);
               end loop;
               for X in X0 .. X1 loop
                  Sum := [others => 0.0];
                  for S in Integer'Max (0, Low) .. Integer'Min (High - 1, Top) loop
                     declare
                        Weight : constant Float :=
                          Float'Max (0.0, 1.0 - abs (Float (S) - Middle) / Reach_Y) / Total;
                     begin
                        for I in Tint'Range loop
                           Sum (I) := Sum (I) + Weight * Rows (S * Row_Wide + X - X0) (I);
                        end loop;
                     end;
                  end loop;
                  if Sum (4) >= 0.5 then
                     Blend (Picture, X, Y,
                            Byte (Float'Min (255.0, Sum (1) / Sum (4))), Byte (Float'Min (255.0, Sum (2) / Sum (4))),
                            Byte (Float'Min (255.0, Sum (3) / Sum (4))), Byte (Float'Min (255.0, Sum (4))));
                  end if;
               end loop;
            end;
         end loop;
         Free (Rows);
      end Draw_Scaled;
   begin
      if Wide = 0 or else High = 0 then
         return;
      end if;
      Samples := new Byte_Array (1 .. Byte_Offset (Wide) * Byte_Offset (High));
      Bitmaps.Unpack (Part.Image, Samples.all);
      if Canvas_Wide = Picture.Width and then Canvas_High = Picture.Height then
         Draw_Exact;
      else
         Draw_Scaled;
      end if;
      Free (Samples);
   end Draw_One;
begin
   Drawn := False;
   for P of Videolib.Subtitles.Pictures.Active (Item.Pictures, Time) loop
      for Part of P.Parts loop
         if Part.Forced or else not Options.Forced_Only then
            Draw_One (Part, P.Canvas_Width, P.Canvas_Height);
            Drawn := True;
         end if;
      end loop;
   end loop;
end Draw_Pictures;
