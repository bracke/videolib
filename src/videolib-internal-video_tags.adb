with Ada.Characters.Handling;
with Ada.Strings.Unbounded;

package body Videolib.Internal.Video_Tags is

   function Codec_Of (Tag : String) return Codec_Id is
      subtype Code is String (1 .. 4);
      --  MPEG-4 without a name, as a number.
      Numeric_Tag : constant String := [Character'Val (4), Character'Val (0), Character'Val (0)];
      Upper : constant Code := Ada.Characters.Handling.To_Upper (Tag);
   begin
      if Upper = "MJPG" then
         return MJPEG;
      elsif Upper in "H264" | "X264" | "AVC1" | "DAVC" then
         return AVC;
      elsif Upper in "XVID" | "DIVX" | "DX50" | "FMP4" | "MP4V" | "MP4S" | "M4S2" | "ZMP4" | "DIV1" | "BLZ0" | "UMP4"
                   | "WV1F" | "SEDG" | "RMP4" | "3IV2" | "WAWV" | "FFDS" | "FVFW" | "DCOD" | "MVXM" | "PM4V" | "SMP4"
                   | "DXGM" | "VIDM" | "M4T3" | "GEOX" | "HDX4" | "DM4V" | "DMK2" | "DYM4" | "DIGI" | "EPHV" | "EM4A"
                   | "M4CC" | "SN40" | "VSPX" | "ULDX" | "GEOV" | "SIPP" | "SM4V" | "XVIX" | "DREX" | "QMP4" | "PLV1"
                   | "GLV4" | "MNM4" | "GTM4"
        or else Tag in Numeric_Tag & Character'Val (0) | Numeric_Tag & Character'Val (16)
      then
         return MPEG4_Part2;
      elsif Upper in "H263" | "X263" | "T263" | "L263" | "M263" | "U263" | "I263" | "VX1K" | "ZYGO" | "LSVM" then
         return H263;
      elsif Upper in "FLV1" | "S263" then
         return Sorenson_H263;
      elsif Upper in "DIV3" | "DIV4" | "DIV5" | "DIV6" | "MP43" | "MPG3" | "DVX3" | "AP41" | "COL0" | "COL1" then
         return MS_MPEG4_V3;
      elsif Upper in "MP42" | "DIV2" then
         return MS_MPEG4_V2;
      elsif Upper in "MPG4" | "MP41" then
         return MS_MPEG4_V1;
      elsif Upper = "WMV1" then
         return WMV1;
      elsif Upper = "WMV2" then
         return WMV2;
      elsif Upper in "WMV3" | "WVC1" | "WMVA" | "VC-1" then
         return VC1;
      elsif Upper in "APCN" | "APCS" | "APCO" | "APCH" | "AP4H" | "AP4X" then
         return ProRes;
      elsif Upper in "AVDN" | "AVDH" then
         return VC3;
      elsif Upper = "VP31" then
         return VP3;
      elsif Upper in "VP60" | "VP61" | "VP62" | "VP6F" | "VP6A" then
         return VP6;
      elsif Upper in "FSV1" | "FSV2" then
         return Screen_Video;
      elsif Upper = "VP80" then
         return VP8;
      elsif Upper = "VP90" then
         return VP9;
      elsif Upper = "FFV1" then
         return FFV1;
      elsif Upper in "MPG1" | "PIM1" | "BW10" | "XMPG" | "MP1V" | "M1V " | "M1V1"
        or else Tag = [Character'Val (1), Character'Val (0), Character'Val (0), Character'Val (16)]
      then
         return MPEG1_Video;
      elsif Upper in "MPG2" | "MPEG" | "PIM2" | "VCR2" | "DVR " | "MMES" | "LMP2" | "SLIF" | "EM2V" | "M701" | "M702"
                   | "M703" | "M704" | "M705" | "MPGV" | "MP2V" | "M2V1" | "AVMP"
        or else (Upper (1 .. 3) = "HDV" and then Upper (4) in '1' .. '9' | 'A')
        or else (Upper (1 .. 2) = "MX" and then Upper (3) in '3' .. '5' and then Upper (4) in 'N' | 'P')
        or else (Upper (1 .. 3) in "XD5" | "XDV" and then Upper (4) in '1' .. '9' | 'A' .. 'F')
        or else Upper in "XDHD" | "XDH2"
        or else Tag = [Character'Val (2), Character'Val (0), Character'Val (0), Character'Val (16)]
      then
         return MPEG2_Video;
      elsif Upper in "HEVC" | "H265" | "HEV1" then
         return HEVC;
      elsif Upper = "AV01" then
         return AV1;
      end if;
      return Other_Video;
   end Codec_Of;

   function Tag_Of (Format : Videolib.Tracks.Byte_Vectors.Vector) return String is
   begin
      if Natural (Format.Length) < 40 then
         return "";
      end if;
      return Tag : String (1 .. 4) do
         for I in Tag'Range loop
            Tag (I) := Character'Val (Format.Element (15 + I));
         end loop;
      end return;
   end Tag_Of;

   function Letters (Track : Videolib.Tracks.Track_Info) return String is
      Tag : constant String := Ada.Strings.Unbounded.To_String (Track.Codec_Tag);
   begin
      return Ada.Characters.Handling.To_Upper
        (if Tag = "V_MS/VFW/FOURCC" then Tag_Of (Track.Codec_Private) else Tag);
   end Letters;

end Videolib.Internal.Video_Tags;
