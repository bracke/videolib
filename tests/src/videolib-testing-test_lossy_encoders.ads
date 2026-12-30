with AUnit;
with AUnit.Test_Cases;

--  H.264, VP8 and VP9 written by videolib (M37-01, M37-02).
package Videolib.Testing.Test_Lossy_Encoders is

   type Test_Case is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Test_Case) return AUnit.Message_String;
   overriding procedure Register_Tests (T : in out Test_Case);

end Videolib.Testing.Test_Lossy_Encoders;
