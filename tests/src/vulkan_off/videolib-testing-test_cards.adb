with Ada.Strings.Unbounded;
with Videolib.Capabilities;
with Videolib.Card_Rendering;
with Videolib.Cards;
with Videolib.Decoders;
with Videolib.Limits;
with Videolib.Tracks;
with Videolib.Testing.Support;

--  A build without the graphics card: it says so, decodes on the processor, and refuses what requires a card.
--  The tests of the graphics card are in the body for builds that have it (tests/src/vulkan).
package body Videolib.Testing.Test_Cards is

   use Videolib.Testing.Support;
   use type Videolib.Capabilities.Support_Level;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M33 graphics card left out of the build"));

   procedure Left_Out (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Report : constant Videolib.Cards.Card_Report := Videolib.Cards.Report;
      Track  : Videolib.Tracks.Track_Info;
      D      : Videolib.Decoders.Decoder;
      R      : Videolib.Card_Rendering.Renderer;
      S      : Status_Code;
   begin
      Check (not Report.Found and then Ada.Strings.Unbounded.Length (Report.Reason) > 0, "no card, with a reason");
      Check (Videolib.Capabilities.Feature_Support (Videolib.Capabilities.Card_Decoding)
             = Videolib.Capabilities.Optional
             and then Videolib.Capabilities.Card_Support (AVC) = Videolib.Capabilities.Optional, "a build option");
      Track.Kind := Videolib.Tracks.Video_Track;
      Track.Codec := VP8;
      Track.Support := Ok;
      Videolib.Decoders.Configure
        (D, Track, WebM, Videolib.Limits.Default_Limits, S, Card => Videolib.Cards.Prefer);
      Check (S = Ok and then not Videolib.Decoders.On_Card (D), "preferring a card does no harm");
      Videolib.Decoders.Close (D);
      Videolib.Card_Rendering.Open (R, S, Videolib.Cards.Require);
      Check_Status (S, Unsupported_Feature, "a renderer that requires a card");
      Videolib.Card_Rendering.Open (R, S);
      Check (S = Ok and then not Videolib.Card_Rendering.On_Card (R), "a renderer that prefers one");
   end Left_Out;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Left_Out'Access, "M33-02 a build without the graphics card works on the processor");
   end Register_Tests;

end Videolib.Testing.Test_Cards;
