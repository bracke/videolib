with Videolib.Colour;
with Videolib.Frames;
with Videolib.Pixel_Formats;

package body Videolib.Internal.Muxing.Matroska is

   use Ada.Strings.Unbounded;
   use type Byte;
   use type Byte_Offset;
   use type Videolib.Tracks.Track_Kind;
   use type Videolib.Tracks.Scan_Type;
   use type Videolib.Colour.Value_Source;
   use type Stream_Forms.PCM_Kind;

   --  Block times are in milliseconds, as WebM demands.
   Scale : constant := 1_000_000;

   --  A cluster ends at a picture that decoding can start at when it is this long, and in any case when it is that
   --  long, in milliseconds, or that large.
   Least_Time : constant := 1_000;
   Most_Time  : constant := 5_000;
   Most_Bytes : constant := 4 * 1024 * 1024;

   --  The room for the element that says where the others are.
   Head_Bytes : constant := 200;

   ---------------------------------------------------------------------------------------------------------------
   --  Elements.

   procedure Add_Id (List : in out Byte_Lists.Byte_List; Id : Unsigned_64) is
   begin
      List.Add_BE (Id, (if Id > 16#FF_FFFF# then 4 elsif Id > 16#FFFF# then 3 elsif Id > 16#FF# then 2 else 1));
   end Add_Id;

   function Id_Bytes (Id : Unsigned_64) return Byte_Array is
      List : Byte_Lists.Byte_List;
   begin
      Add_Id (List, Id);
      return List.Data;
   end Id_Bytes;

   procedure Add_Size (List : in out Byte_Lists.Byte_List; Size : Unsigned_64) is
      Length : Positive := 1;
   begin
      while Length < 8 and then Size >= 2 ** (7 * Length) - 1 loop
         Length := Length + 1;
      end loop;
      List.Add_BE (Size or 2 ** (7 * Length), Length);
   end Add_Size;

   procedure Add_Number (List : in out Byte_Lists.Byte_List; Id : Unsigned_64; Value : Unsigned_64) is
      Length : Positive := 1;
   begin
      while Length < 8 and then Value >= 2 ** (8 * Length) loop
         Length := Length + 1;
      end loop;
      Add_Id (List, Id);
      Add_Size (List, Unsigned_64 (Length));
      List.Add_BE (Value, Length);
   end Add_Number;

   procedure Add_Signed (List : in out Byte_Lists.Byte_List; Id : Unsigned_64; Value : Tick) is
   begin
      Add_Id (List, Id);
      Add_Size (List, 8);
      List.Add_BE (Unsigned_64'Mod (Value), 8);
   end Add_Signed;

   procedure Add_Float (List : in out Byte_Lists.Byte_List; Id : Unsigned_64; Value : Long_Float) is
   begin
      Add_Id (List, Id);
      Add_Size (List, 8);
      List.Add_BE (Float_Bits (Value), 8);
   end Add_Float;

   procedure Add_Text (List : in out Byte_Lists.Byte_List; Id : Unsigned_64; Text : String) is
   begin
      Add_Id (List, Id);
      Add_Size (List, Text'Length);
      List.Add_Text (Text);
   end Add_Text;

   procedure Add_Bytes (List : in out Byte_Lists.Byte_List; Id : Unsigned_64; Data : Byte_Array) is
   begin
      Add_Id (List, Id);
      Add_Size (List, Data'Length);
      List.Add (Data);
   end Add_Bytes;

   --  Begin an element of elements; its size takes four bytes.
   procedure Open (List : in out Byte_Lists.Byte_List; Id : Unsigned_64; Mark : out Byte_Offset) is
   begin
      Add_Id (List, Id);
      Mark := List.Length + 1;
      List.Add_Zeros (4);
   end Open;

   procedure Close (List : in out Byte_Lists.Byte_List; Mark : Byte_Offset) is
   begin
      List.Put_BE (Mark, Unsigned_64 (List.Length - Mark - 3) or 2 ** 28, 4);
   end Close;

   ---------------------------------------------------------------------------------------------------------------
   --  Codecs.

   --  The name of an uncompressed format; empty when it has none here.
   function Raw_Name (V : Videolib.Tracks.Video_Description) return String is
     (if V.Format_Known
        and then V.Native_Format
          in Videolib.Pixel_Formats.RGB_24 | Videolib.Pixel_Formats.BGR_24 | Videolib.Pixel_Formats.RGBX_32
             | Videolib.Pixel_Formats.BGRX_32
      then "RGB" & Character'Val (24)
      elsif not V.Format_Known or else V.Raw_Row_Alignment /= 1 or else V.Raw_Bottom_Up then ""
      else (case V.Native_Format is
               when Videolib.Pixel_Formats.YUV420_8  => (if V.Raw_Swap_Chroma then "YV12" else "I420"),
               when Videolib.Pixel_Formats.YUYV_422  => "YUY2",
               when Videolib.Pixel_Formats.Gray_8    => "Y800",
               when others                           => ""));

   --  The identifier of a codec; empty when Matroska has none, or none that readers know.
   function Name_Of (Track : Stream) return String is
      Form : Stream_Forms.Form renames Track.Form;
      Tag  : constant String := To_String (Track.Info.Codec_Tag);
   begin
      return
        (case Form.Codec is
            when Raw_Video       => (if Raw_Name (Track.Info.Video) = "" then "" else "V_UNCOMPRESSED"),
            when MJPEG           => "V_MJPEG",
            when FFV1            => "V_FFV1",
            when VP8             => "V_VP8",
            when VP9             => "V_VP9",
            when AVC             => "V_MPEG4/ISO/AVC",
            when HEVC            => (if Tag = "V_MPEGH/ISO/HEVC" then Tag else ""),
            when AV1             => (if Tag = "V_AV1" then Tag else ""),
            when MPEG1_Video     => "V_MPEG1",
            when MPEG2_Video     => "V_MPEG2",
            when MPEG4_Part2     => (if Form.Setup.Length > 0 then "V_MPEG4/ISO/ASP" else "V_MS/VFW/FOURCC"),
            when Theora          => "V_THEORA",
            when ProRes          => "V_PRORES",
            when VC3             => "V_QUICKTIME",
            when H263 | Sorenson_H263 | MS_MPEG4_V1 .. MS_MPEG4_V3 | WMV1 | WMV2 | VC1 | VP3 | VP6 | Screen_Video =>
               (if Four_CC (Track) = "" then "" else "V_MS/VFW/FOURCC"),
            when PCM_Audio       =>
               (if Form.Samples in Stream_Forms.A_Law | Stream_Forms.Mu_Law then "A_MS/ACM"
                elsif Form.Samples = Stream_Forms.Float
                then "A_PCM/FLOAT/IEEE"
                elsif Form.Big_Endian and then Form.Bits > 8 then "A_PCM/INT/BIG" else "A_PCM/INT/LIT"),
            when MP1             => "A_MPEG/L1",
            when MP2             => "A_MPEG/L2",
            when MP3             => "A_MPEG/L3",
            when AAC             => "A_AAC",
            when Opus            => "A_OPUS",
            when Vorbis          => "A_VORBIS",
            when FLAC            => "A_FLAC",
            when AC3             => "A_AC3",
            when EAC3            => "A_EAC3",
            when DTS             => "A_DTS",
            when TrueHD          => "A_TRUEHD",
            when MLP             => "A_MLP",
            when ALAC            => "A_ALAC",
            when TTA             => "A_TTA1",
            when WavPack         => "A_WAVPACK4",
            when ADPCM | WMA .. WMA_Voice | Speex | AMR_NB | AMR_WB => (if Has_Wave (Track) then "A_MS/ACM" else ""),
            when Text_UTF8 | Timed_Text => "S_TEXT/UTF8",
            when WebVTT          => (if Tag in "S_TEXT/WEBVTT" | "D_WEBVTT/SUBTITLES" then "S_TEXT/WEBVTT" else ""),
            when Styled_Subtitle => "S_TEXT/ASS",
            when PGS_Subtitle    => "S_HDMV/PGS",
            when DVD_Subtitle    => "S_VOBSUB",
            when DVB_Subtitle    => "S_DVBSUB",
            when others          => "");
   end Name_Of;

   function Support (Track : Stream; Web : Boolean) return Status_Code is
     (if Web and then Track.Form.Codec not in VP8 | VP9 | AV1 | Vorbis | Opus | WebVTT then Unsupported_Codec
      elsif Name_Of (Track) = "" then Unsupported_Codec
      else Ok);

   --  The configuration as Matroska keeps it.
   procedure Add_Private (Track : Stream; List : in out Byte_Lists.Byte_List) is
      Form  : Stream_Forms.Form renames Track.Form;
      Name  : constant String := Name_Of (Track);
      Setup : Byte_Lists.Byte_List;
      V     : Videolib.Tracks.Video_Description renames Track.Info.Video;
   begin
      if Name = "V_MS/VFW/FOURCC" then
         Add_Bitmap_Header (Track, Setup);
      elsif Name = "A_MS/ACM" then
         Add_Wave (Track, Setup);
      elsif Form.Codec = ProRes then
         Setup.Add_Text
           (if Form.Four_CC (1 .. 2) = "ap" then Form.Four_CC
            elsif V.Alpha
              or else (V.Format_Known
                       and then V.Native_Format in Videolib.Pixel_Formats.YUV444_8 | Videolib.Pixel_Formats.YUV444_16)
            then "ap4h"
            else "apcn");
      elsif Form.Codec = VC3 then
         --  The sample description of a QuickTime file (visual sample entry).
         Setup.Add_BE (86, 4);
         Setup.Add_Text
           (if Form.Four_CC (1 .. 2) = "AV" then Form.Four_CC
            elsif V.Coded_Width in 1_280 | 1_440 | 1_920 and then V.Coded_Height in 720 | 1_080 | 1_088
            then "AVdn" else "AVdh");
         Setup.Add_Zeros (6);
         Setup.Add_BE (1, 2);
         Setup.Add_Zeros (16);
         Setup.Add_BE (Unsigned_64 (V.Coded_Width), 2);
         Setup.Add_BE (Unsigned_64 (V.Coded_Height), 2);
         Setup.Add_BE (16#0048_0000#, 4);
         Setup.Add_BE (16#0048_0000#, 4);
         Setup.Add_Zeros (4);
         Setup.Add_BE (1, 2);
         Setup.Add_Zeros (32);
         Setup.Add_BE (24, 2);
         Setup.Add_BE (16#FFFF#, 2);
      elsif Form.Codec not in PCM_Audio | Timed_Text | Raw_Video | MJPEG then
         Setup.Add_List (Form.Setup);
      end if;
      if Setup.Length > 0 then
         Add_Bytes (List, 16#63A2#, Setup.Data);
      end if;
   end Add_Private;

   procedure Add_Colour (V : Videolib.Tracks.Video_Description; List : in out Byte_Lists.Byte_List) is
      use Videolib.Colour;
      C    : Colour_Description renames V.Colour;
      Mark : Byte_Offset;
      Deep : Byte_Offset;

      procedure Add_Point (Id : Unsigned_64; Point : Chromaticity) is
      begin
         Add_Float (List, Id, Long_Float (Point.X) / 50_000.0);
         Add_Float (List, Id + 1, Long_Float (Point.Y) / 50_000.0);
      end Add_Point;
   begin
      Open (List, 16#55B0#, Mark);
      if C.Matrix_Source = From_Container then
         Add_Number (List, 16#55B1#, Unsigned_64 (Code_Of (C.Matrix)));
      end if;
      if C.Range_Source = From_Container then
         Add_Number (List, 16#55B9#, (if C.Sample_Range = Full_Range then 2 else 1));
      end if;
      if C.Transfer_Source = From_Container then
         Add_Number (List, 16#55BA#, Unsigned_64 (Code_Of (C.Transfer)));
      end if;
      if C.Primaries_Source = From_Container then
         Add_Number (List, 16#55BB#, Unsigned_64 (Code_Of (C.Primaries)));
      end if;
      if C.Location_Source = From_Container
        and then C.Location in Left_Location | Center_Location | Top_Left_Location | Top_Location
      then
         Add_Number (List, 16#55B7#, (if C.Location in Left_Location | Top_Left_Location then 1 else 2));
         Add_Number (List, 16#55B8#, (if C.Location in Top_Left_Location | Top_Location then 1 else 2));
      end if;
      if V.Light.Content.Known then
         Add_Number (List, 16#55BC#, Unsigned_64 (V.Light.Content.Maximum_Content));
         Add_Number (List, 16#55BD#, Unsigned_64 (V.Light.Content.Maximum_Average));
      end if;
      if V.Light.Mastering.Known then
         Open (List, 16#55D0#, Deep);
         Add_Point (16#55D1#, V.Light.Mastering.Red);
         Add_Point (16#55D3#, V.Light.Mastering.Green);
         Add_Point (16#55D5#, V.Light.Mastering.Blue);
         Add_Point (16#55D7#, V.Light.Mastering.White);
         Add_Float (List, 16#55D9#, Long_Float (V.Light.Mastering.Maximum) / 10_000.0);
         Add_Float (List, 16#55DA#, Long_Float (V.Light.Mastering.Minimum) / 10_000.0);
         Close (List, Deep);
      end if;
      Close (List, Mark);
   end Add_Colour;

   procedure Add_Track
     (Number : Positive; Track : Stream; State : Track_State; Web : Boolean; List : in out Byte_Lists.Byte_List)
   is
      Mark, Deep : Byte_Offset;
      V          : Videolib.Tracks.Video_Description renames Track.Info.Video;
      A          : Videolib.Tracks.Audio_Description renames Track.Info.Audio;
      Kind       : constant Videolib.Tracks.Track_Kind := Track.Info.Kind;
      Name       : constant String := To_String (Track.Info.Name);
      Language   : constant String := To_String (Track.Info.Language);
      Lead       : constant Tick := Track.Lead + State.Extra;
   begin
      Open (List, 16#AE#, Mark);
      Add_Number (List, 16#D7#, Unsigned_64 (Number));
      Add_Number (List, 16#73C5#, Unsigned_64 (Number));
      Add_Number (List, 16#83#, (if Kind = Videolib.Tracks.Video_Track then 1
                                 elsif Kind = Videolib.Tracks.Audio_Track then 2 else 17));
      if not Track.Info.Enabled then
         Add_Number (List, 16#B9#, 0);
      end if;
      Add_Number (List, 16#88#, (if Track.Info.Default then 1 else 0));
      if Track.Info.Forced then
         Add_Number (List, 16#55AA#, 1);
      end if;
      Add_Number (List, 16#9C#, 0);
      if Track.Steady and then Track.Lasts > 0 and then Kind /= Videolib.Tracks.Subtitle_Track then
         Add_Number (List, 16#23E383#, Unsigned_64 (Track.Lasts));
      end if;
      if Name /= "" then
         Add_Text (List, 16#536E#, Name);
      end if;
      Add_Text (List, 16#22B59C#, Language_Of (Track));
      if Language'Length > 3 and then not Web then
         Add_Text (List, 16#22B59D#, Language);
      end if;
      Add_Text (List, 16#86#, Name_Of (Track));
      Add_Private (Track, List);
      if Lead > 0 and then Kind = Videolib.Tracks.Audio_Track then
         Add_Number (List, 16#56AA#, Unsigned_64 (Lead));
      end if;
      if Track.Form.Codec = Opus then
         Add_Number (List, 16#56BB#, 80_000_000);
      end if;
      if Kind = Videolib.Tracks.Video_Track then
         Open (List, 16#E0#, Deep);
         if V.Scan /= Videolib.Tracks.Unknown_Scan then
            Add_Number (List, 16#9A#, (if V.Scan = Videolib.Tracks.Interlaced then 1 else 2));
            if V.Scan = Videolib.Tracks.Interlaced then
               Add_Number (List, 16#9D#, (if V.Top_First then 1 else 6));
            end if;
         end if;
         if V.Alpha then
            Add_Number (List, 16#53C0#, 1);
         end if;
         Add_Number (List, 16#B0#, Unsigned_64 (V.Coded_Width));
         Add_Number (List, 16#BA#, Unsigned_64 (V.Coded_Height));
         if V.Shown_Width > 0 and then V.Shown_Height > 0 and then V.Shown_Left + V.Shown_Width <= V.Coded_Width
           and then V.Shown_Top + V.Shown_Height <= V.Coded_Height
           and then (V.Shown_Width < V.Coded_Width or else V.Shown_Height < V.Coded_Height)
         then
            Add_Number (List, 16#54AA#, Unsigned_64 (V.Coded_Height - V.Shown_Top - V.Shown_Height));
            Add_Number (List, 16#54BB#, Unsigned_64 (V.Shown_Top));
            Add_Number (List, 16#54CC#, Unsigned_64 (V.Shown_Left));
            Add_Number (List, 16#54DD#, Unsigned_64 (V.Coded_Width - V.Shown_Left - V.Shown_Width));
         end if;
         if V.Display_Known and then V.Display_Width > 0 and then V.Display_Height > 0 then
            Add_Number (List, 16#54B0#, Unsigned_64 (V.Display_Width));
            Add_Number (List, 16#54BA#, Unsigned_64 (V.Display_Height));
         elsif V.Aspect_Known and then V.Sample_Aspect.Numerator /= V.Sample_Aspect.Denominator then
            --  A ratio: the pixels made square by widening them.
            Add_Number (List, 16#54B0#,
                        Unsigned_64 (V.Coded_Width) * Unsigned_64 (V.Sample_Aspect.Numerator)
                        / Unsigned_64 (V.Sample_Aspect.Denominator));
            Add_Number (List, 16#54BA#, Unsigned_64 (V.Coded_Height));
         end if;
         if Track.Form.Codec = Raw_Video then
            Add_Text (List, 16#2EB524#, Raw_Name (V));
         end if;
         if V.Colour.Matrix_Source = Videolib.Colour.From_Container
           or else V.Colour.Range_Source = Videolib.Colour.From_Container
           or else V.Colour.Transfer_Source = Videolib.Colour.From_Container
           or else V.Colour.Primaries_Source = Videolib.Colour.From_Container
           or else V.Light.Content.Known or else V.Light.Mastering.Known
         then
            Add_Colour (V, List);
         end if;
         if V.Display not in Videolib.Frames.Upright then
            declare
               Turn  : constant Natural := Videolib.Frames.Orientation'Pos (V.Display);
               Place : Byte_Offset;
            begin
               --  Turned about the vertical axis first, which mirrors, and then counter-clockwise.
               Open (List, 16#7670#, Place);
               Add_Number (List, 16#7671#, 0);
               if Turn >= 4 then
                  Add_Float (List, 16#7673#, 180.0);
               end if;
               Add_Float (List, 16#7675#,
                          (case Turn mod 4 is when 1 => -90.0, when 2 => 180.0, when 3 => 90.0, when others => 0.0));
               Close (List, Place);
            end;
         end if;
         Close (List, Deep);
      elsif Kind = Videolib.Tracks.Audio_Track then
         Open (List, 16#E1#, Deep);
         Add_Float (List, 16#B5#, Long_Float (A.Sample_Rate));
         Add_Number (List, 16#9F#, Unsigned_64 (Natural'Max (A.Channels, 1)));
         if Track.Form.Codec = PCM_Audio then
            Add_Number (List, 16#6264#, Unsigned_64 (Track.Form.Bits));
         elsif A.Bits_Known then
            Add_Number (List, 16#6264#, Unsigned_64 (A.Bits_Per_Sample));
         end if;
         Close (List, Deep);
      end if;
      Close (List, Mark);
   end Add_Track;

   ---------------------------------------------------------------------------------------------------------------

   --  Milliseconds of a time in nanoseconds.
   function Milliseconds (Value : Tick) return Tick is
     (Convert (Value, Videolib.Timestamps.Nanoseconds, Videolib.Timestamps.Milliseconds));

   overriding procedure Start
     (Item   : in out Matroska_Muxer;
      Target : in out Videolib.Outputs.Output;
      About  : Movie;
      Tracks : Stream_Vectors.Vector;
      Status : out Status_Code)
   is
      List             : Byte_Lists.Byte_List;
      Mark, Deep, Last : Byte_Offset;
      Base             : Byte_Offset;
      Now              : constant Byte_Count := Videolib.Outputs.Size (Target);
      Number           : Unsigned_64 := 0;

      procedure Note (Which : Place) is
      begin
         Item.Places (Which) := Byte_Count (List.Length - Base);
      end Note;

      procedure Add_Tag (Name, Value : String) is
         Inner : Byte_Offset;
      begin
         Open (List, 16#67C8#, Inner);
         Add_Text (List, 16#45A3#, Name);
         Add_Text (List, 16#4487#, Value);
         Close (List, Inner);
      end Add_Tag;
   begin
      Item.Tracks := Tracks;
      Item.States.Clear;
      Item.Cues.Clear;
      Item.Places := [others => 0];
      Item.Opened := False;
      Item.Longest := 0;
      Item.Has_Picture := (for some T of Tracks => T.Info.Kind = Videolib.Tracks.Video_Track);
      for T of Tracks loop
         Item.States.Append
           (Track_State'(Extra => (if T.Info.Kind = Videolib.Tracks.Audio_Track then Tick'Max (0, -T.First_PTS) else 0),
                         Last  => 0));
      end loop;

      Open (List, 16#1A45DFA3#, Mark);
      Add_Number (List, 16#4286#, 1);
      Add_Number (List, 16#42F7#, 1);
      Add_Number (List, 16#42F2#, 4);
      Add_Number (List, 16#42F3#, 8);
      Add_Text (List, 16#4282#, (if Item.Web then "webm" else "matroska"));
      Add_Number (List, 16#4287#, 4);
      Add_Number (List, 16#4285#, 2);
      Close (List, Mark);

      --  The segment; its size stays unknown where the output can't be changed later.
      Add_Id (List, 16#18538067#);
      List.Add_BE (16#01FF_FFFF_FFFF_FFFF#, 8);
      Base := List.Length;
      Item.Segment := Now + Byte_Count (Base);

      --  Room for the SeekHead.
      Item.Head := Now + Byte_Count (List.Length);
      if Videolib.Outputs.Can_Rewrite (Target) then
         Add_Id (List, 16#EC#);
         List.Add_BE (16#4000# + Head_Bytes - 3, 2);
         List.Add_Zeros (Head_Bytes - 3);
      end if;

      Note (Info_Place);
      Open (List, 16#1549A966#, Mark);
      Add_Number (List, 16#2AD7B1#, Scale);
      if Videolib.Outputs.Can_Rewrite (Target) then
         Add_Float (List, 16#4489#, 0.0);
         Item.Duration_At := Now + Byte_Count (List.Length) - 8;
      end if;
      if About.Title /= Null_Unbounded_String then
         Add_Text (List, 16#7BA9#, To_String (About.Title));
      end if;
      Add_Text (List, 16#4D80#, "videolib");
      Add_Text (List, 16#5741#, "videolib");
      Close (List, Mark);

      Note (Tracks_Place);
      Open (List, 16#1654AE6B#, Mark);
      for K in 1 .. Tracks.Last_Index loop
         Add_Track (K, Tracks (K).all, Item.States (K), Item.Web, List);
      end loop;
      Close (List, Mark);

      if not About.Chapters.Is_Empty then
         Note (Chapters_Place);
         Open (List, 16#1043A770#, Mark);
         Open (List, 16#45B9#, Deep);
         for C of About.Chapters loop
            Number := Number + 1;
            Open (List, 16#B6#, Last);
            Add_Number (List, 16#73C4#, Number);
            Add_Number (List, 16#91#, Unsigned_64 (Tick'Max (C.Start.Value, 0)));
            if C.Finish.Known then
               Add_Number (List, 16#92#, Unsigned_64 (Tick'Max (C.Finish.Value, 0)));
            end if;
            declare
               Shown : Byte_Offset;
            begin
               Open (List, 16#80#, Shown);
               Add_Text (List, 16#85#, To_String (C.Title));
               Add_Text (List, 16#437C#, "und");
               Close (List, Shown);
            end;
            Close (List, Last);
         end loop;
         Close (List, Deep);
         Close (List, Mark);
      end if;

      if not About.Files.Is_Empty and then not Item.Web then
         Note (Attachments_Place);
         Number := 0;
         Open (List, 16#1941A469#, Mark);
         for F of About.Files loop
            Number := Number + 1;
            Open (List, 16#61A7#, Deep);
            Add_Text (List, 16#466E#, To_String (F.Name));
            Add_Text (List, 16#4660#, (if F.Media_Type = Null_Unbounded_String then "application/octet-stream"
                                       else To_String (F.Media_Type)));
            Add_Number (List, 16#46AE#, Number);
            Add_Id (List, 16#465C#);
            Add_Size (List, Unsigned_64 (F.Data.Length));
            List.Add_Vector (F.Data);
            Close (List, Deep);
         end loop;
         Close (List, Mark);
      end if;

      if not About.Tags.Is_Empty then
         Note (Tags_Place);
         Open (List, 16#1254C367#, Mark);
         for Track in 0 .. Tracks.Last_Index loop
            if (for some T of About.Tags => Natural (T.Track) = Track) then
               Open (List, 16#7373#, Deep);
               Open (List, 16#63C0#, Last);
               if Track > 0 then
                  Add_Number (List, 16#63C5#, Unsigned_64 (Track));
               end if;
               Close (List, Last);
               for T of About.Tags loop
                  if Natural (T.Track) = Track then
                     Add_Tag (To_String (T.Name), To_String (T.Value));
                  end if;
               end loop;
               Close (List, Deep);
            end if;
         end loop;
         Close (List, Mark);
      end if;
      Send (Target, List, Status);
   end Start;

   --  Write the cluster under way.
   procedure Flush
     (Item : in out Matroska_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code)
   is
      List  : Byte_Lists.Byte_List;
      Place : constant Unsigned_64 := Unsigned_64 (Videolib.Outputs.Size (Target) - Item.Segment);
      Lead  : Byte_Offset;
   begin
      Status := Ok;
      if not Item.Opened then
         return;
      end if;
      Item.Opened := False;
      Add_Number (List, 16#E7#, Unsigned_64 (Item.Time));
      Lead := List.Length;
      List.Clear;
      Add_Id (List, 16#1F43B675#);
      Add_Size (List, Unsigned_64 (Lead + Item.Cluster.Length));
      Add_Number (List, 16#E7#, Unsigned_64 (Item.Time));
      for K in reverse 1 .. Item.Cues.Last_Index loop
         exit when Item.Cues (K).Cluster /= Unsigned_64'Last;
         Item.Cues (K).Cluster := Place;
         Item.Cues (K).Relative := Item.Cues (K).Relative + Unsigned_64 (Lead);
      end loop;
      Send (Target, List, Status);
      if Status = Ok then
         Send (Target, Item.Cluster, Status);
      end if;
      Item.Cluster.Clear;
   end Flush;

   overriding procedure Put
     (Item   : in out Matroska_Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      Track   : Stream renames Item.Tracks (Index).all;
      Info    : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      Kind    : constant Videolib.Tracks.Track_Kind := Track.Info.Kind;
      Shown   : constant Tick := Nanoseconds (Info.PTS.Value, Info.Time_Base);
      Time    : constant Tick := Milliseconds (Shown + Item.States (Index).Extra);
      Lasts   : constant Tick :=
        (if Info.Duration.Known then Nanoseconds (Info.Duration.Value, Info.Time_Base) else 0);
      Picture : constant Boolean := Kind = Videolib.Tracks.Video_Track;
      Added   : constant Boolean := Videolib.Packets.Has_Side_Data (Packet);
      Group   : constant Boolean :=
        Kind = Videolib.Tracks.Subtitle_Track or else Info.Discard_Padding /= 0 or else Added;
      Changed : Byte_Lists.Byte_List;
      Mark, Deep, Last : Byte_Offset;

      --  The payload as Matroska stores it.
      procedure Store (Data : Byte_Array) is
         Whole : constant Boolean :=
           Track.Form.Codec = ProRes and then Data'Length > 8 and then Data (Data'First + 4) = Character'Pos ('i')
           and then Data (Data'First + 5) = Character'Pos ('c');
      begin
         if Track.Form.Codec = AVC then
            Stream_Forms.With_Lengths (Track.Form, Data, Changed, Status);
         elsif Track.Form.Codec = PCM_Audio then
            Add_PCM (Track, Data, Unsigned_8 => True, Result => Changed,
                     Big_Endian => Track.Form.Big_Endian and then Track.Form.Samples /= Stream_Forms.Float);
         elsif Is_Raw_RGB (Track) then
            Add_RGB (Track, Data, Red_First => True, Alignment => 1, Bottom_Up => False, Result => Changed,
                     Status => Status);
         elsif Whole then
            Changed.Add (Data (Data'First + 8 .. Data'Last));
         else
            Changed.Add (Text_Of (Track, Data));
         end if;
      end Store;

      procedure Add_Block (Id : Unsigned_64; Flags : Unsigned_64) is
         Number : Byte_Lists.Byte_List;
      begin
         Add_Size (Number, Unsigned_64 (Index));
         Add_Id (Item.Cluster, Id);
         Add_Size (Item.Cluster, Unsigned_64 (Number.Length + 3 + Changed.Length));
         Item.Cluster.Add_List (Number);
         Item.Cluster.Add_BE (Unsigned_64'Mod (Time - Item.Time) and 16#FFFF#, 2);
         Item.Cluster.Add_BE (Flags, 1);
         Item.Cluster.Add_List (Changed);
      end Add_Block;
   begin
      Status := Ok;
      Videolib.Packets.Read_Payload (Packet, Store'Access);
      if Status /= Ok then
         return;
      end if;
      if Item.Opened
        and then (Time - Item.Time not in -30_000 .. 30_000 or else Item.Cluster.Length > Most_Bytes
                  or else Time - Item.Time >= Most_Time
                  or else (Picture and then Info.Random_Access and then Time - Item.Time >= Least_Time))
      then
         Flush (Item, Target, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      if (Picture and then Info.Random_Access) or else (not Item.Has_Picture and then not Item.Opened) then
         Item.Cues.Append (Cue'(Track    => Index,
                                Time     => Unsigned_64 (Tick'Max (Time, 0)),
                                Cluster  => Unsigned_64'Last,
                                Relative => Unsigned_64 (if Item.Opened then Item.Cluster.Length else 0)));
      end if;
      if not Item.Opened then
         Item.Opened := True;
         Item.Time := Tick'Max (Time, 0);
      end if;
      if Group then
         Open (Item.Cluster, 16#A0#, Mark);
         Add_Block (16#A1#, 0);
         if Lasts > 0 then
            Add_Number (Item.Cluster, 16#9B#, Unsigned_64 (Milliseconds (Lasts)));
         end if;
         if Picture and then not Info.Keyframe then
            Add_Signed (Item.Cluster, 16#FB#, Item.States (Index).Last - Time);
         end if;
         if Info.Discard_Padding /= 0 then
            Add_Signed (Item.Cluster, 16#75A2#, Info.Discard_Padding);
         end if;
         if Added then
            Open (Item.Cluster, 16#75A1#, Deep);
            Open (Item.Cluster, 16#A6#, Last);
            Add_Number (Item.Cluster, 16#EE#, Unsigned_64 (Videolib.Packets.Side_Data_Id (Packet)));
            Add_Bytes (Item.Cluster, 16#A5#, Videolib.Packets.Side_Data (Packet));
            Close (Item.Cluster, Last);
            Close (Item.Cluster, Deep);
         end if;
         Close (Item.Cluster, Mark);
      else
         Add_Block (16#A3#, (if Info.Keyframe or else not Picture then 16#80# else 0)
                            or (if Info.Discardable then 1 else 0));
      end if;
      Item.States (Index).Last := Time;
      Item.Longest := Tick'Max (Item.Longest, Shown + Item.States (Index).Extra + Tick'Max (Lasts, 0));
   end Put;

   overriding procedure Finish
     (Item : in out Matroska_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code)
   is
      List             : Byte_Lists.Byte_List;
      Mark, Deep, Last : Byte_Offset;
      Size             : Byte_Count;
      Ids              : constant array (Place) of Unsigned_64 :=
        [16#1549A966#, 16#1654AE6B#, 16#1043A770#, 16#1941A469#, 16#1254C367#, 16#1C53BB6B#];
   begin
      Flush (Item, Target, Status);
      if Status /= Ok then
         return;
      end if;
      if not Item.Cues.Is_Empty then
         Item.Places (Cues_Place) := Videolib.Outputs.Size (Target) - Item.Segment;
         Open (List, 16#1C53BB6B#, Mark);
         for C of Item.Cues loop
            Open (List, 16#BB#, Deep);
            Add_Number (List, 16#B3#, C.Time);
            Open (List, 16#B7#, Last);
            Add_Number (List, 16#F7#, Unsigned_64 (C.Track));
            Add_Number (List, 16#F1#, C.Cluster);
            Add_Number (List, 16#F0#, C.Relative);
            Close (List, Last);
            Close (List, Deep);
         end loop;
         Close (List, Mark);
         Send (Target, List, Status);
      end if;
      if Status /= Ok or else not Videolib.Outputs.Can_Rewrite (Target) then
         return;
      end if;
      Size := Videolib.Outputs.Size (Target) - Item.Segment;
      List.Clear;
      List.Add_BE (Unsigned_64 (Size) or 2 ** 56, 8);
      Videolib.Outputs.Rewrite (Target, Item.Segment - 8, List.Data, Status);
      if Status = Ok then
         List.Clear;
         List.Add_BE (Float_Bits (Long_Float (Item.Longest) / Long_Float (Scale)), 8);
         Videolib.Outputs.Rewrite (Target, Item.Duration_At, List.Data, Status);
      end if;
      if Status = Ok then
         List.Clear;
         Open (List, 16#114D9B74#, Mark);
         for P in Place loop
            if Item.Places (P) > 0 then
               Open (List, 16#4DBB#, Deep);
               Add_Bytes (List, 16#53AB#, Id_Bytes (Ids (P)));
               Add_Number (List, 16#53AC#, Unsigned_64 (Item.Places (P)));
               Close (List, Deep);
            end if;
         end loop;
         Close (List, Mark);
         --  The rest of the room.
         declare
            Rest : constant Byte_Offset := Head_Bytes - List.Length;
         begin
            Add_Id (List, 16#EC#);
            List.Add_BE (16#4000# + Unsigned_64 (Rest - 3), 2);
            List.Add_Zeros (Natural (Rest - 3));
         end;
         Videolib.Outputs.Rewrite (Target, Item.Head, List.Data, Status);
      end if;
   end Finish;

end Videolib.Internal.Muxing.Matroska;
