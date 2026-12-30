with AUnit;
with AUnit.Test_Cases;

--  @summary
--  Tests of the formats of production: ProRes, VC-3 (DNxHD and DNxHR) and MXF (M30).
package Videolib.Testing.Test_Professional is

   type Test is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Test) return AUnit.Message_String;

   overriding procedure Register_Tests (T : in out Test);

end Videolib.Testing.Test_Professional;
