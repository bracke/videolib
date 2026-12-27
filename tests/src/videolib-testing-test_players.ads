with AUnit;
with AUnit.Test_Cases;

--  Videolib.Players: a video played with its sound, the pictures timed by the sound heard.
package Videolib.Testing.Test_Players is

   type Test is new AUnit.Test_Cases.Test_Case with null record;

   overriding procedure Register_Tests (T : in out Test);

   overriding function Name (T : Test) return AUnit.Message_String;

end Videolib.Testing.Test_Players;
