with Videolib.Internal.Build_Options;
with Videolib.Internal.Vulkan.Devices;

package body Videolib.Cards is

   function Report return Card_Report is
      use Videolib.Internal.Vulkan;
      use type Devices.Device_Access;
      Card   : Devices.Device_Access;
      Answer : Card_Report;
      Other  : Ada.Strings.Unbounded.Unbounded_String;
   begin
      Devices.Acquire (Card, Answer.Reason);
      if Card = null then
         --  One that does not decode may still draw.
         Devices.Acquire (Card, Other, Devices.Painting);
      end if;
      if Card = null then
         Devices.Acquire (Card, Other, Devices.Encoding);
      end if;
      if Card /= null then
         Answer.Found := True;
         Answer.Name := Card.Name;
         Answer.Driver := Card.Driver;
         Answer.Decodes_AVC := Card.Codecs (Devices.H264) and then Videolib.Internal.Build_Options.Patented_Formats;
         Answer.Decodes_VP9 := Card.Codecs (Devices.VP9) and then Videolib.Internal.Build_Options.Patented_Formats;
         Answer.Encodes_AVC := Card.Encodes and then Videolib.Internal.Build_Options.Patented_Formats;
         Answer.Renders := Card.Paints;
         Answer.Shares_Images := Card.Paints and then Card.Shares;
         Devices.Release (Card);
      end if;
      return Answer;
   end Report;

end Videolib.Cards;
