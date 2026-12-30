with AUnit;
with AUnit.Test_Cases;

--  M29: ASF files made packet by packet, VC-1 in every container, whole and damaged.
package Videolib.Testing.Test_Windows is

   type Test is new AUnit.Test_Cases.Test_Case with null record;

   overriding procedure Register_Tests (T : in out Test);

   overriding function Name (T : Test) return AUnit.Message_String;

end Videolib.Testing.Test_Windows;
