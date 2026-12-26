with AUnit;
with AUnit.Test_Cases;

--  M22: audio decoding through audiolib. Independent samples of every audio binding decode to their oracles
--  on the media timeline, the codec delay and the discard padding are honoured, playback delivers decoded
--  samples by audio generation, and unsupported tracks are refused.
package Videolib.Testing.Test_Audio is

   type Test is new AUnit.Test_Cases.Test_Case with null record;

   overriding procedure Register_Tests (T : in out Test);

   overriding function Name (T : Test) return AUnit.Message_String;

end Videolib.Testing.Test_Audio;
