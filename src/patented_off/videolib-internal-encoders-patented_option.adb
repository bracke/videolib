package body Videolib.Internal.Encoders.Patented_Option is

   function Create (Codec : Codec_Id; On_Card : Boolean := False) return Encoder_Access is
      pragma Unreferenced (Codec, On_Card);
   begin
      return null;
   end Create;

end Videolib.Internal.Encoders.Patented_Option;
