with Videolib.Internal.Containers.ASF;
with Videolib.Internal.Containers.AVI;
with Videolib.Internal.Containers.FLV;
with Videolib.Internal.Containers.GIF;
with Videolib.Internal.Containers.IVF;
with Videolib.Internal.Containers.Matroska;
with Videolib.Internal.Containers.MP4;
with Videolib.Internal.Containers.MXF;
with Videolib.Internal.Containers.MPEG;
with Videolib.Internal.Containers.Ogg;
with Videolib.Internal.Containers.RCV;
with Videolib.Internal.Containers.Y4M;

package body Videolib.Internal.Containers.Factory is

   function Create (Kind : Container_Kind) return Demuxer_Access is
   begin
      case Kind is
         when Videolib.Y4M =>
            return new Containers.Y4M.Y4M_Demuxer;
         when Videolib.AVI =>
            return new Containers.AVI.AVI_Demuxer;
         when Videolib.GIF =>
            return new Containers.GIF.GIF_Demuxer;
         when Videolib.IVF =>
            return new Containers.IVF.IVF_Demuxer;
         when Videolib.Matroska | Videolib.WebM =>
            return new Containers.Matroska.Matroska_Demuxer;
         when Videolib.MP4 | Videolib.QuickTime =>
            return new Containers.MP4.MP4_Demuxer;
         when Videolib.MPEG_TS | Videolib.MPEG_PS | Videolib.Elementary_Video =>
            return new Containers.MPEG.MPEG_Demuxer;
         when Videolib.Ogg =>
            return new Containers.Ogg.Ogg_Demuxer;
         when Videolib.FLV =>
            return new Containers.FLV.FLV_Demuxer;
         when Videolib.RCV =>
            return new Containers.RCV.RCV_Demuxer;
         when Videolib.ASF =>
            return new Containers.ASF.ASF_Demuxer;
         when Videolib.MXF =>
            return new Containers.MXF.MXF_Demuxer;
         when others =>
            return null;
      end case;
   end Create;

end Videolib.Internal.Containers.Factory;
