with AUnit;
with AUnit.Test_Cases;

--  M28: Ogg and Flash video files made page by page and tag by tag, whole and damaged.
package Videolib.Testing.Test_Ogg_Flash is

   type Test is new AUnit.Test_Cases.Test_Case with null record;

   overriding procedure Register_Tests (T : in out Test);

   overriding function Name (T : Test) return AUnit.Message_String;

end Videolib.Testing.Test_Ogg_Flash;
