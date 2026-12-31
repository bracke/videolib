package body Videolib.Internal.Encoders.AVC_Option is

   function Enabled return Boolean is (False);

   function Create (On_Card : Boolean := False) return Encoder_Access is
      pragma Unreferenced (On_Card);
   begin
      return null;
   end Create;

end Videolib.Internal.Encoders.AVC_Option;
