--  A build without the AVC decoder has nothing to test here.
package body Videolib.Testing.Test_Layers is

   overriding function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M39 AVC left out of the build"));

   overriding procedure Register_Tests (T : in out Test) is null;

end Videolib.Testing.Test_Layers;
