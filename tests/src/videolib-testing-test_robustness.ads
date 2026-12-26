with AUnit;
with AUnit.Test_Cases;

--  Systematic damage to files of every container: a read failure at every call, truncation at every length,
--  every header field overwritten, and every memory, work and cancellation bound.
package Videolib.Testing.Test_Robustness is

   type Test is new AUnit.Test_Cases.Test_Case with null record;

   overriding procedure Register_Tests (T : in out Test);

   overriding function Name (T : Test) return AUnit.Message_String;

end Videolib.Testing.Test_Robustness;
