with AUnit;
with AUnit.Test_Cases;

--  The formats added after the first release that decode the files of Videolib_Fixtures.Coded.
package Videolib.Testing.Test_Coded is

   type Test is new AUnit.Test_Cases.Test_Case with null record;

   overriding procedure Register_Tests (T : in out Test);

   overriding function Name (T : Test) return AUnit.Message_String;

end Videolib.Testing.Test_Coded;
