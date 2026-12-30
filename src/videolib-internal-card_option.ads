--  @summary
--  Whether this build of the library can use the graphics card.
--  @description
--  The build option VIDEOLIB_VULKAN of videolib.gpr selects one of two bodies.
package Videolib.Internal.Card_Option is

   function Enabled return Boolean;

end Videolib.Internal.Card_Option;
