with Ada.Characters.Handling;

package body Videolib.Tracks is

   function Kind_Image (Kind : Track_Kind) return String is
     (Ada.Characters.Handling.To_Lower (Track_Kind'Image (Kind)));

   function Profile (Track : Track_Info) return String is
      Config renames Track.Codec_Private;
      Size : constant Natural := Natural (Config.Length);
      function B (Index : Natural) return Natural is (Natural (Config.Element (Index)));
      function AVC_Name (Id : Natural) return String is
        (case Id is
            when 66 => "Baseline", when 77 => "Main", when 88 => "Extended",
            when 100 => "High", when 110 => "High 10", when 122 => "High 4:2:2",
            when 244 => "High 4:4:4 Predictive", when others => "profile_idc" & Id'Image);
   begin
      if Track.Codec = AVC and then Size >= 7 and then B (0) = 1 and then B (4) >= 252 then
         return AVC_Name (B (1)) & " level_idc" & B (3)'Image;
      elsif Track.Codec = HEVC and then Size >= 23 and then B (0) = 1 then
         return "profile_idc" & Natural'Image (B (1) mod 32) & " level_idc" & B (12)'Image;
      elsif Track.Codec in VP8 | VP9 and then Size >= 12 and then B (0) = 1 then
         return "P" & B (4)'Image & " L" & B (5)'Image;
      elsif Track.Codec = AV1 and then Size >= 4 and then B (0) = 129 then
         return "seq_profile" & Natural'Image (B (1) / 32) & " level_idx" & Natural'Image (B (1) mod 32);
      elsif Track.Codec = AAC and then Size >= 2 then
         --  A direct AudioSpecificConfig. An MP4 esds full box starts with zero.
         return (case B (0) / 8 is
                    when 1 => "AAC Main", when 2 => "AAC LC", when 3 => "AAC SSR",
                    when 4 => "AAC LTP", when 5 => "HE-AAC", when 29 => "HE-AAC v2", when others => "");
      end if;
      return "";
   end Profile;

end Videolib.Tracks;
