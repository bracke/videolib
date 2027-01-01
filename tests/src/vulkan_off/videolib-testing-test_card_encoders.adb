with Videolib.Cards;
with Videolib.Diagnostics;
with Videolib.Encoders;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Pixel_Formats;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;

--  A build without the graphics card: it encodes on the processor, and refuses what requires a card. The tests of the
--  graphics card are in the body for builds that have it (tests/src/vulkan).
package body Videolib.Testing.Test_Card_Encoders is

   use Videolib.Testing.Support;
   use type Videolib.Diagnostics.Diagnostic_Code;

   type Codecs is array (Positive range <>) of Codec_Id;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M38 graphics card left out of the build"));

   procedure Left_Out (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Like   : Videolib.Frames.Frame_Info;
      Coder  : Videolib.Encoders.Encoder;
      Status : Status_Code;
   begin
      Check (not Videolib.Cards.Report.Encodes_AVC, "no card that encodes");
      Videolib.Pixel_Formats.Compute_Layout (Videolib.Pixel_Formats.YUV420_8, 64, 64, 8, 64, Like.Layout, Status);
      Check_Status (Status, Ok, "a layout");
      Like.Visible_Width := 64;
      Like.Visible_Height := 64;
      for Codec of Codecs'[VP8, (if Build_Options.Patented then AVC else FFV1)] loop
         Videolib.Encoders.Configure
           (Coder, Like, (Codec => Codec, others => <>), Videolib.Limits.Default_Limits, Status,
            Card => Videolib.Cards.Prefer);
         Check (Status = Ok and then not Videolib.Encoders.On_Card (Coder), "preferring a card does no harm");
         Check (Videolib.Encoders.Diagnostics (Coder).Count = 1
                and then Videolib.Encoders.Diagnostics (Coder).Items (1).Code
                         = Videolib.Diagnostics.Codec_Card_Not_Used, "a note says why it is not used");
         Videolib.Encoders.Close (Coder);
         Videolib.Encoders.Configure
           (Coder, Like, (Codec => Codec, others => <>), Videolib.Limits.Default_Limits, Status,
            Card => Videolib.Cards.Require);
         Check_Status (Status, Unsupported_Feature, "an encoder that requires a card");
         Videolib.Encoders.Close (Coder);
      end loop;
   end Left_Out;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Left_Out'Access, "M38-02 a build without the graphics card encodes on the processor");
   end Register_Tests;

end Videolib.Testing.Test_Card_Encoders;
