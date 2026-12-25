with Videolib_Fixtures.GIF;

--  @summary
--  The GIF animations of the fixture catalogue and the M5 tests.
package Videolib_Fixtures.GIF_Set is

   --  12x8, global palette of 8 with background index 1, repeating forever: a full first frame (disposal 1),
   --  a transparent partial frame restored to the background (disposal 2), a partial frame restored to the
   --  previous canvas (disposal 3, zero delay), an interlaced partial frame (disposal 0) and a frame with a
   --  local palette. Delays 10, 20, 0, 15 and 5 centiseconds.
   --  @return The animation.
   function Disposal_Animation return Videolib_Fixtures.GIF.Animation;

   --  5x5 GIF87a, global palette of 4, no extensions, two frames.
   --  @return The animation.
   function GIF87_Animation return Videolib_Fixtures.GIF.Animation;

   --  7x5 without a global colour table (transparent background), local palettes and transparency, a comment,
   --  an unknown application extension and a plain text extension, repeating 3 times.
   --  @return The animation.
   function Local_Palette_Animation return Videolib_Fixtures.GIF.Animation;

   --  16x8 with sync points at frames 0 and 3 only: frame 5 is full but transparent, frame 6 full but
   --  disposal 3; every delay is 10 centiseconds.
   --  @return The animation.
   function Keyframe_Animation return Videolib_Fixtures.GIF.Animation;

end Videolib_Fixtures.GIF_Set;
