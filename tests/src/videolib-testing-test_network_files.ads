with AUnit;
with AUnit.Test_Cases;

--  @summary
--  Addresses, rules, transfers and files over HTTP.
package Videolib.Testing.Test_Network_Files is

   type Test_Case is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Test_Case) return AUnit.Message_String;

   overriding procedure Register_Tests (T : in out Test_Case);

end Videolib.Testing.Test_Network_Files;
