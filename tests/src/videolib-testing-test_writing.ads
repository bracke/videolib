with AUnit;
with AUnit.Test_Cases;

--  @summary
--  Tests of writing files without encoding: every container read back, cuts and joins, added tracks, and outputs that
--  fail (M35-01, M35-02).
package Videolib.Testing.Test_Writing is

   type Test_Case is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Test_Case) return AUnit.Message_String;

   overriding procedure Register_Tests (T : in out Test_Case);

end Videolib.Testing.Test_Writing;
