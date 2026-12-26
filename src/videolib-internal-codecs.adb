with Ada.Unchecked_Deallocation;

package body Videolib.Internal.Codecs is

   procedure Free_Object is new Ada.Unchecked_Deallocation (Codec_Decoder'Class, Codec_Access);

   procedure Catch_Up
     (Codec  : in out Codec_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      pragma Unreferenced (Codec, Env, Sink);
   begin
      Status := Ok;
   end Catch_Up;

   procedure Free (Codec : in out Codec_Access) is
   begin
      if Codec /= null then
         Codec.Close;
         Free_Object (Codec);
      end if;
   end Free;

end Videolib.Internal.Codecs;
