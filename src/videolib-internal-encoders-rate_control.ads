--  @summary
--  Keeping to a number of bits per second: which step of the quantiser a picture is to have.
--  @description
--  The bits that pictures took so far at their steps tell what step gives the wanted number on average, and the
--  difference between what was wanted and what was used moves it. A bucket of a second and a half of the rate bounds
--  how far pictures may run ahead: one that would overflow it is to be coded again with a larger step.
package Videolib.Internal.Encoders.Rate_Control is

   type Controller is private;

   --  Bits and Pictures per second.
   function Start (Bits : Natural_64; Pictures : Ratio) return Controller;

   --  How long the bucket is, in seconds.
   Bucket_Seconds : constant := 1.5;

   --  The step for a picture predicted from an earlier one. Complexity is what remains of it after prediction, in any
   --  unit that stays the same.
   procedure Plan_Step (C : in out Controller; Complexity : Long_Float; Step : out Long_Float);

   --  Whether a picture of so many bits fits into the bucket, and if not how much larger its step should be.
   function Excess (C : Controller; Bits : Natural_64) return Long_Float;

   --  A picture was coded: with the step that Plan_Step gave, times Factor for its kind.
   procedure Note (C : in out Controller; Bits : Natural_64; Step, Factor : Long_Float);

private

   type Controller is record
      Each    : Long_Float := 1.0;    --  bits a picture may take on average
      Full    : Long_Float := 1.0;    --  the size of the bucket
      Level   : Long_Float := 0.0;    --  what is in it
      Used    : Long_Float := 0.0;    --  bits times steps, over their complexity, each picture counting less later
      Wanted  : Long_Float := 0.0;    --  the bits wanted for the same pictures
      Balance : Long_Float := 0.0;    --  bits used and not wanted so far
      Mean    : Long_Float := 0.0;    --  the complexity of the last pictures
      Fade    : Long_Float := 0.99;
      Known   : Boolean := False;
   end record;

end Videolib.Internal.Encoders.Rate_Control;
