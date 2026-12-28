with AUnit;
with AUnit.Test_Cases;

--  M31: styled and picture subtitles, read and drawn.
package Videolib.Testing.Test_Styled is

   type Test is new AUnit.Test_Cases.Test_Case with null record;

   overriding procedure Register_Tests (T : in out Test);

   overriding function Name (T : Test) return AUnit.Message_String;

end Videolib.Testing.Test_Styled;
