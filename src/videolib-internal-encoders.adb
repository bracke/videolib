with Ada.Numerics.Long_Elementary_Functions;

package body Videolib.Internal.Encoders is

   function Quality_Step (Quality : Positive) return Long_Float is
      use Ada.Numerics.Long_Elementary_Functions;
      --  In the scale of the quantiser of H.264, where 6 more are twice the step and 4 is a step of one.
      QP : constant Long_Float := 10.0 + 41.0 * (Long_Float (100 - Natural'Min (100, Quality)) / 100.0) ** 0.6;
   begin
      return 2.0 ** ((QP - 4.0) / 6.0);
   end Quality_Step;

end Videolib.Internal.Encoders;
