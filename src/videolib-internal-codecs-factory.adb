with Videolib.Internal.Codecs.GIF;
with Videolib.Internal.Codecs.MJPEG;
with Videolib.Internal.Codecs.Raw;

package body Videolib.Internal.Codecs.Factory is

   function Create (Codec : Codec_Id; Container : Container_Kind) return Codec_Access is
      pragma Unreferenced (Container);
   begin
      case Codec is
         when Raw_Video =>
            return new Raw.Raw_Decoder;
         when Videolib.MJPEG =>
            return new MJPEG.MJPEG_Decoder;
         when GIF_Animation =>
            return new GIF.GIF_Decoder;
         when Other_Video =>
            return (if Test_Factory /= null then Test_Factory.all else null);
         when others =>
            return null;
      end case;
   end Create;

   function Has_Implementation (Codec : Codec_Id) return Boolean is
     (Codec in Raw_Video | Videolib.MJPEG | GIF_Animation);

end Videolib.Internal.Codecs.Factory;
