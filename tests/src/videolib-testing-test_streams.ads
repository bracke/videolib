with AUnit;
with AUnit.Test_Cases;

--  @summary
--  M24: MPEG transport and program streams that a test writer made: packet sizes, programs, changing tables, loss,
--  scrambling, clock jumps, bounded reads and limits. Samples of other encoders are in Test_Coded and Test_Audio.
package Videolib.Testing.Test_Streams is

   type Test is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Test) return AUnit.Message_String;
   overriding procedure Register_Tests (T : in out Test);

end Videolib.Testing.Test_Streams;
