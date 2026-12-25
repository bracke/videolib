with Ada.Strings.Unbounded;

package body Videolib_Fixtures.GIF_Set is

   use Videolib_Fixtures.GIF;

   --  An image of the given geometry with pattern pixels.
   function Make
     (Left, Top, Width, Height : Natural;
      Colours                  : Positive;
      Seed                     : Natural;
      Disposal                 : Natural := 0;
      Delay_CS                 : Natural := 10) return Image is
     (Image'(Left              => Left,
       Top               => Top,
       Width             => Width,
       Height            => Height,
       Pixels            => Index_Pattern (Width, Height, Colours, Seed),
       Disposal          => Disposal,
       Delay_CS          => Delay_CS,
       others            => <>));

   function Disposal_Animation return Animation is
      A : Animation := (Width => 12, Height => 8, Global => Ramp (8), Background => 1, Looping => Forever_Loop,
                        others => <>);
      I : Image;
   begin
      A.Images.Append (Make (0, 0, 12, 8, 8, 0, Disposal => 1, Delay_CS => 10));
      I := Make (2, 1, 5, 4, 8, 1, Disposal => 2, Delay_CS => 20);
      I.Transparent := True;
      I.Transparent_Index := 0;
      A.Images.Append (I);
      A.Images.Append (Make (6, 3, 4, 4, 8, 2, Disposal => 3, Delay_CS => 0));
      I := Make (1, 4, 6, 3, 8, 3, Disposal => 0, Delay_CS => 15);
      I.Interlaced := True;
      A.Images.Append (I);
      I := Make (0, 0, 3, 3, 4, 4, Disposal => 1, Delay_CS => 5);
      I.Local := Ramp (4, Seed => 9);
      A.Images.Append (I);
      return A;
   end Disposal_Animation;

   function GIF87_Animation return Animation is
      A : Animation := (GIF87 => True, Width => 5, Height => 5, Global => Ramp (4, Seed => 2), others => <>);
      I : Image := Make (0, 0, 5, 5, 4, 5);
   begin
      I.Control := False;
      A.Images.Append (I);
      I := Make (1, 1, 3, 3, 4, 6);
      I.Control := False;
      A.Images.Append (I);
      return A;
   end GIF87_Animation;

   function Local_Palette_Animation return Animation is
      A : Animation := (Width => 7, Height => 5, Looping => Count_Loop, Loop_Count => 3, others => <>);
      I : Image := Make (0, 0, 7, 5, 16, 7, Disposal => 1, Delay_CS => 8);
   begin
      I.Local := Ramp (16, Seed => 1);
      I.Transparent := True;
      I.Transparent_Index := 3;
      I.Comment := Ada.Strings.Unbounded.To_Unbounded_String ("made by videolib_fixtures");
      A.Images.Append (I);
      I := Make (2, 1, 4, 3, 2, 8, Disposal => 2, Delay_CS => 12);
      I.Local := Ramp (2, Seed => 5);
      I.Application := True;
      A.Images.Append (I);
      I := Make (1, 2, 5, 3, 8, 9, Disposal => 0, Delay_CS => 4);
      I.Local := Ramp (8, Seed => 3);
      I.Transparent := True;
      I.Transparent_Index := 1;
      I.Interlaced := True;
      I.Plain_Text := True;
      A.Images.Append (I);
      return A;
   end Local_Palette_Animation;

   function Keyframe_Animation return Animation is
      A : Animation := (Width => 16, Height => 8, Global => Ramp (16, Seed => 4), Background => 0, others => <>);
      I : Image;
   begin
      A.Images.Append (Make (0, 0, 16, 8, 16, 10, Disposal => 1));
      A.Images.Append (Make (3, 2, 6, 4, 16, 11, Disposal => 2));
      A.Images.Append (Make (8, 0, 8, 8, 16, 12, Disposal => 3));
      A.Images.Append (Make (0, 0, 16, 8, 16, 13, Disposal => 1));
      A.Images.Append (Make (5, 5, 4, 3, 16, 14, Disposal => 0));
      I := Make (0, 0, 16, 8, 16, 15, Disposal => 1);
      I.Transparent := True;
      I.Transparent_Index := 2;
      A.Images.Append (I);
      A.Images.Append (Make (0, 0, 16, 8, 16, 16, Disposal => 3));
      A.Images.Append (Make (2, 2, 12, 4, 16, 17, Disposal => 2));
      return A;
   end Keyframe_Animation;

end Videolib_Fixtures.GIF_Set;
