with AUnit;
with AUnit.Test_Cases;

--  @summary
--  Tests of MXF files (M30): every way to divide them, with an original writer of such files.
package Videolib.Testing.Test_MXF is

   type Test is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Test) return AUnit.Message_String;

   overriding procedure Register_Tests (T : in out Test);

end Videolib.Testing.Test_MXF;
