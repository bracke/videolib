with AUnit;
with AUnit.Test_Cases;

--  Recognition tables and refusals: container signatures, extensions, AVI codec tags, colour codes, and the
--  states of sources.
package Videolib.Testing.Test_Recognition is

   type Test is new AUnit.Test_Cases.Test_Case with null record;

   overriding procedure Register_Tests (T : in out Test);

   overriding function Name (T : Test) return AUnit.Message_String;

end Videolib.Testing.Test_Recognition;
