--  For builds without VIDEOLIB_VULKAN.
package body Videolib.Cards is

   function Report return Card_Report is
     (Reason => Ada.Strings.Unbounded.To_Unbounded_String ("this build does not use graphics cards"), others => <>);

end Videolib.Cards;
