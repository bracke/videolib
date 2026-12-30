with Videolib.Internal.Codecs.AVC_Option;
with Videolib.Internal.Codecs.GIF;
with Videolib.Internal.Codecs.MJPEG;
with Videolib.Internal.Codecs.MPEG2;
with Videolib.Internal.Codecs.MPEG4;
with Videolib.Internal.Codecs.Raw;
with Videolib.Internal.Codecs.Screen_Video;
with Videolib.Internal.Codecs.Theora;
with Videolib.Internal.Codecs.ProRes;
with Videolib.Internal.Codecs.VC1;
with Videolib.Internal.Codecs.VC3;
with Videolib.Internal.Codecs.VP6;
with Videolib.Internal.Codecs.VP8;
with Videolib.Internal.Codecs.FFV1;
with Videolib.Internal.Codecs.VP9;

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
         when Videolib.VP8 =>
            return new VP8.VP8_Decoder;
         when Videolib.FFV1 =>
            return new FFV1.FFV1_Decoder;
         when Videolib.VP9 =>
            return new VP9.VP9_Decoder;
         when Videolib.AVC =>
            return AVC_Option.Create;
         when MPEG4_Part2 | Videolib.H263 | Sorenson_H263 | MS_MPEG4_V1 .. MS_MPEG4_V3 | WMV1 | WMV2 =>
            return new MPEG4.MPEG4_Decoder;
         when MPEG1_Video | MPEG2_Video =>
            return new MPEG2.MPEG2_Decoder;
         when Videolib.Theora | Videolib.VP3 =>
            return new Theora.Theora_Decoder;
         when Videolib.VC1 =>
            return new VC1.VC1_Decoder;
         when Videolib.ProRes =>
            return new ProRes.ProRes_Decoder;
         when Videolib.VC3 =>
            return new VC3.VC3_Decoder;
         when Videolib.VP6 =>
            return new VP6.VP6_Decoder;
         when Videolib.Screen_Video =>
            return new Screen_Video.Screen_Decoder;
         when Other_Video =>
            return (if Test_Factory /= null then Test_Factory.all else null);
         when others =>
            return null;
      end case;
   end Create;

   function Has_Implementation (Codec : Codec_Id) return Boolean is
     (Codec in Raw_Video | Videolib.MJPEG | GIF_Animation | Videolib.VP8 | Videolib.VP9 | Videolib.FFV1 | MPEG4_Part2
      | MPEG1_Video | MPEG2_Video | Videolib.H263 | Sorenson_H263 | MS_MPEG4_V1 .. MS_MPEG4_V3
      | Videolib.Theora | Videolib.VP3 | Videolib.VP6 | Videolib.Screen_Video | WMV1 | WMV2 | Videolib.VC1
      | Videolib.ProRes | Videolib.VC3
      or else (Codec = Videolib.AVC and then AVC_Option.Enabled));

end Videolib.Internal.Codecs.Factory;
