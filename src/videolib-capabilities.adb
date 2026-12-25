with Ada.Characters.Handling;

package body Videolib.Capabilities is

   --  The support matrix. Keep it in step with docs/FORMAT_SUPPORT.md (check_support compares them).
   type Binding_Entry is record
      Kind  : Container_Kind;
      Codec : Codec_Id;
      Level : Support_Level;
   end record;

   Bindings : constant array (Positive range <>) of Binding_Entry :=
     [(Y4M, Raw_Video, Verified), (AVI, Raw_Video, Verified), (AVI, MJPEG, Verified)];

   function Container_Support (Kind : Container_Kind) return Support_Level is
     (case Kind is
         when Y4M | AVI => Verified,
         when IVF | GIF | Matroska | WebM | MP4 | QuickTime => Planned,
         when Unknown_Container | Ogg | MPEG_TS | MPEG_PS | ASF => Unsupported);

   function Binding_Support (Kind : Container_Kind; Codec : Codec_Id) return Support_Level is
   begin
      for B of Bindings loop
         if B.Kind = Kind and then B.Codec = Codec then
            return B.Level;
         end if;
      end loop;
      return (if Kind in Demuxed_Container and then Codec in Video_Codec then Planned else Unsupported);
   end Binding_Support;

   function Feature_Support (Item : Feature) return Support_Level is
     (case Item is
         when Packet_Reading | Packet_Seeking => Verified,
         when others => Planned);

   function Verified_Profile (Kind : Container_Kind; Codec : Codec_Id) return String is
     (if Binding_Support (Kind, Codec) /= Verified then ""
      else
        (case Codec is
            when Raw_Video =>
              (case Kind is
                  when Y4M => "8-bit planar 4:2:0, 4:2:2, 4:4:4 and mono, progressive",
                  when AVI => "BI_RGB 24 and 32-bit (bottom-up and top-down), YUY2, I420, YV12, Y800",
                  when others => ""),
            when MJPEG =>
              "baseline, extended and progressive JPEG via jpeglib: gray and YCbCr 4:4:4, 4:2:2, 4:2:0 native"
              & " (8 to 12-bit), other samplings as RGB; omitted DHT gets the Annex K tables (sequential only)",
            when others => ""));

   function Level_Image (Level : Support_Level) return String is
     (Ada.Characters.Handling.To_Lower (Support_Level'Image (Level)));

end Videolib.Capabilities;
