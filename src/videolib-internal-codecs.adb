with Ada.Unchecked_Deallocation;

package body Videolib.Internal.Codecs is

   procedure Free_Object is new Ada.Unchecked_Deallocation (Codec_Decoder'Class, Codec_Access);

   procedure Free (Codec : in out Codec_Access) is
   begin
      if Codec /= null then
         Codec.Close;
         Free_Object (Codec);
      end if;
   end Free;

end Videolib.Internal.Codecs;
