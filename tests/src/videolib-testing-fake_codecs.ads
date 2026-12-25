--  A fake video codec for the tests that need a decoder with output delay, and Matroska files carrying it.
--  The codec delays every frame by one packet (the last one comes out when the decoder is drained). Payload:
--  'P' and a value for a visible 1x1 gray frame holding the value; 'U' and a value for a frame without a
--  presentation time.
package Videolib.Testing.Fake_Codecs is

   --  Make the fake codec the decoder of Other_Video tracks.
   procedure Install;

   --  Remove it.
   procedure Uninstall;

   --  Block times in milliseconds, in file (decode) order.
   type Millisecond_Array is array (Positive range <>) of Integer;

   --  A Matroska file of fake frames (track 1, CodecID V_FAKE_DELAY, no cues): frame K holds the value K - 1
   --  and is a key frame when (K - 1) mod Key_Every = 0.
   function Timed_File (Times : Millisecond_Array; Kind : Character := 'P'; Key_Every : Positive := 4)
      return Byte_Array;

   --  Eight frames at 40 ms; key frames at 0 and 160 ms.
   function Delayed_File (Kind : Character := 'P') return Byte_Array is
     (Timed_File ([0, 40, 80, 120, 160, 200, 240, 280], Kind));

end Videolib.Testing.Fake_Codecs;
