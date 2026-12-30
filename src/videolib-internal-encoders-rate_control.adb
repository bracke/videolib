with Ada.Numerics.Long_Elementary_Functions;

package body Videolib.Internal.Encoders.Rate_Control is

   use Ada.Numerics.Long_Elementary_Functions;

   --  A complex picture gets more bits than a simple one, but not as many as the same step would take.
   Evenness : constant := 0.4;

   function Start (Bits : Natural_64; Pictures : Ratio) return Controller is
      Rate : constant Long_Float := Long_Float (Pictures.Numerator) / Long_Float (Pictures.Denominator);
   begin
      return Result : Controller do
         Result.Each := Long_Float'Max (1.0, Long_Float (Bits) / Rate);
         Result.Full := Long_Float (Bits) * Bucket_Seconds;
         --  The past counts for some seconds.
         Result.Fade := 1.0 - 1.0 / Long_Float'Max (30.0, 5.0 * Rate);
      end return;
   end Start;

   procedure Plan_Step (C : in out Controller; Complexity : Long_Float; Step : out Long_Float) is
      This : constant Long_Float := Long_Float'Max (1.0, Complexity);
      Correction : Long_Float;
   begin
      if not C.Known then
         --  A first guess, that counts for ten pictures: a unit of complexity takes a bit at a step of 1.
         C.Known := True;
         C.Mean := This;
         C.Wanted := 10.0 * C.Each;
         C.Used := C.Wanted * (This / C.Each) / This ** Evenness;
      else
         C.Mean := 0.6 * C.Mean + 0.4 * This;
      end if;
      Correction := 1.0 + C.Balance / (C.Full + C.Each);
      Correction := Long_Float'Max (0.5, Long_Float'Min (2.0, Correction));
      --  A bucket more than half full needs more.
      if C.Level > 0.5 * C.Full then
         Correction := Correction * (1.0 + (C.Level / C.Full - 0.5));
      end if;
      Step := C.Mean ** Evenness * C.Used / C.Wanted * Correction;
   end Plan_Step;

   function Excess (C : Controller; Bits : Natural_64) return Long_Float is
      Room : constant Long_Float := Long_Float'Max (0.25 * C.Each, C.Full + C.Each - C.Level);
   begin
      return (if Long_Float (Bits) <= Room then 1.0 else Long_Float (Bits) / Room);
   end Excess;

   procedure Note (C : in out Controller; Bits : Natural_64; Step, Factor : Long_Float) is
      Size : constant Long_Float := Long_Float (Bits);
   begin
      C.Level := Long_Float'Max (0.0, C.Level + Size - C.Each);
      C.Balance := C.Balance + Size - C.Each;
      C.Used := C.Fade * C.Used + Size * Step / Factor / C.Mean ** Evenness;
      C.Wanted := C.Fade * C.Wanted + C.Each;
   end Note;

end Videolib.Internal.Encoders.Rate_Control;
