with AUnit;
with AUnit.Test_Cases;

--  @summary
--  Tests of the encoders for raw video, FFV1, Motion JPEG and GIF (M36-01, M36-02).
package Videolib.Testing.Test_Encoders is

   type Test_Case is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Test_Case) return AUnit.Message_String;

   overriding procedure Register_Tests (T : in out Test_Case);

end Videolib.Testing.Test_Encoders;
