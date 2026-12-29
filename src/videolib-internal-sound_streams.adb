with Audiolib.Decoders;
with Audiolib.Diagnostics;
with Audiolib.Limits;

package body Videolib.Internal.Sound_Streams is

   use type Audiolib.Status_Code;

   procedure Learn (Codec : Codec_Id; Frame : Byte_Array; Rate, Channels : out Natural) is
      Config : Audiolib.Decoders.Configuration;
      Diags  : Audiolib.Diagnostics.Diagnostic_List;
      Result : Audiolib.Status_Code;
   begin
      Rate := 0;
      Channels := 0;
      if Frame'Length = 0 then
         return;
      end if;
      Audiolib.Decoders.From_Container
        (Identifier => (case Codec is when DTS => "A_DTS", when MLP => "A_MLP", when others => "A_TRUEHD"),
         Private_Data => Frame, Sample_Rate => 0, Channels => 0, Bits => 0,
         Result => Config, Diags => Diags, Status => Result);
      if Result = Audiolib.Ok then
         Rate := Config.Sample_Rate;
         Channels := Natural'Min (Config.Channels, Audiolib.Limits.Default.Max_Channels);
      end if;
   end Learn;

end Videolib.Internal.Sound_Streams;
