with AUnit;
with AUnit.Test_Cases;

--  H.264 video with several views (M39). The body depends on whether the build has the decoder.
package Videolib.Testing.Test_Layers is

   type Test is new AUnit.Test_Cases.Test_Case with null record;

   overriding procedure Register_Tests (T : in out Test);

   overriding function Name (T : Test) return AUnit.Message_String;

end Videolib.Testing.Test_Layers;
