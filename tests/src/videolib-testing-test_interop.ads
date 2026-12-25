with AUnit;
with AUnit.Test_Cases;

--  M17-04: independent samples of the required container and codec bindings, and the capability table
--  reconciled with them.
package Videolib.Testing.Test_Interop is

   type Test is new AUnit.Test_Cases.Test_Case with null record;

   overriding procedure Register_Tests (T : in out Test);

   overriding function Name (T : Test) return AUnit.Message_String;

end Videolib.Testing.Test_Interop;
