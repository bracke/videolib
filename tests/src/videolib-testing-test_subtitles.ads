with AUnit;
with AUnit.Test_Cases;

--  M16: subtitle cues and the audio integration boundary.
package Videolib.Testing.Test_Subtitles is

   type Test is new AUnit.Test_Cases.Test_Case with null record;

   overriding procedure Register_Tests (T : in out Test);

   overriding function Name (T : Test) return AUnit.Message_String;

end Videolib.Testing.Test_Subtitles;
