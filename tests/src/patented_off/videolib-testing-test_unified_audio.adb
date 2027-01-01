--  A build without the formats that patents may cover has nothing to test here; Test_AVC tests that they are refused.
package body Videolib.Testing.Test_Unified_Audio is

   overriding function Name (T : Test) return AUnit.Message_String is
     (AUnit.Format ("Unified_Audio left out of the build"));

   overriding procedure Register_Tests (T : in out Test) is null;

end Videolib.Testing.Test_Unified_Audio;
