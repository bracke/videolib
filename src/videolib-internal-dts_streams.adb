with Audiolib.Decoders;
with Audiolib.Diagnostics;
with Audiolib.Limits;

package body Videolib.Internal.DTS_Streams is

   use type Audiolib.Status_Code;

   procedure Learn (Frame : Byte_Array; Rate, Channels : out Natural) is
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
        (Identifier => "A_DTS", Private_Data => Frame, Sample_Rate => 0, Channels => 0, Bits => 0,
         Result => Config, Diags => Diags, Status => Result);
      if Result = Audiolib.Ok then
         Rate := Config.Sample_Rate;
         Channels := Natural'Min (Config.Channels, Audiolib.Limits.Default.Max_Channels);
      end if;
   end Learn;

end Videolib.Internal.DTS_Streams;
