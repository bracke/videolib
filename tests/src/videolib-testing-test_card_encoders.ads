with AUnit;
with AUnit.Test_Cases;

--  M38: encoding on the graphics card.
package Videolib.Testing.Test_Card_Encoders is

   type Test is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Test) return AUnit.Message_String;
   overriding procedure Register_Tests (T : in out Test);

end Videolib.Testing.Test_Card_Encoders;
