with AUnit;
with AUnit.Test_Cases;

--  @summary
--  Tests of what streams are built from: packets supplied by a program, elementary streams, sound frames, and the
--  readers of segment indexes and encrypted segments (M34-01, M34-02).
package Videolib.Testing.Test_Feeds is

   type Test_Case is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Test_Case) return AUnit.Message_String;

   overriding procedure Register_Tests (T : in out Test_Case);

end Videolib.Testing.Test_Feeds;
