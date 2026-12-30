with Ada.Characters.Handling;
with Ada.Unchecked_Conversion;
with Videolib.Internal.Video_Tags;
with Videolib.Pixel_Formats;

package body Videolib.Internal.Muxing is

   use Ada.Strings.Unbounded;
   use Interfaces;
   use type Byte;
   use type Byte_Offset;
   use type Stream_Forms.PCM_Kind;

   function Convert (Value : Tick; From, To : Videolib.Timestamps.Time_Base) return Tick is
      use type Videolib.Timestamps.Time_Base;
      Result : Tick;
      Status : Status_Code;
   begin
      if From = To then
         return Value;
      end if;
      Videolib.Timestamps.Rescale (Value, From, To, Result, Status, Videolib.Timestamps.Nearest_Half_Down);
      return (if Status = Ok then Result elsif Value < 0 then Tick'First / 4 else Tick'Last / 4);
   end Convert;

   procedure Send (Target : in out Videolib.Outputs.Output; List : Byte_Lists.Byte_List; Status : out Status_Code) is
      procedure Write (Data : Byte_Array) is
      begin
         Videolib.Outputs.Append (Target, Data, Status);
      end Write;
   begin
      List.Read (Write'Access);
   end Send;

   function Four_CC (Track : Stream) return String is
      Given : String renames Track.Form.Four_CC;
   begin
      --  The name a file had, when it is one of this codec.
      if Given /= "    " and then Video_Tags.Codec_Of (Given) = Track.Form.Codec
        and then Track.Form.Codec not in AVC | MPEG1_Video | MPEG2_Video
      then
         return (if Given = "mp4v" then "FMP4" else Given);
      end if;
      return
        (case Track.Form.Codec is
            when MJPEG         => "MJPG",
            when AVC           => "H264",
            when MPEG4_Part2   => "FMP4",
            when H263          => "H263",
            when Sorenson_H263 => "FLV1",
            when MS_MPEG4_V1   => "MPG4",
            when MS_MPEG4_V2   => "MP42",
            when MS_MPEG4_V3   => "MP43",
            when WMV1          => "WMV1",
            when WMV2          => "WMV2",
            when VC1           => (if Track.Form.Setup.Length = 4 then "WMV3" else "WVC1"),
            when VP3           => "VP31",
            when VP6           => "VP6F",
            when VP8           => "VP80",
            when VP9           => "VP90",
            when FFV1          => "FFV1",
            when ProRes        =>
              (if Track.Info.Video.Alpha
                 or else (Track.Info.Video.Format_Known
                          and then Track.Info.Video.Native_Format in Videolib.Pixel_Formats.YUV444_8
                                                                     | Videolib.Pixel_Formats.YUV444_16)
               then "ap4h" else "apcn"),
            when VC3           =>
              (if Track.Info.Video.Coded_Width in 1_280 | 1_440 | 1_920
                 and then Track.Info.Video.Coded_Height in 720 | 1_080 | 1_088
               then "AVdn" else "AVdh"),
            when Screen_Video  => "FSV1",
            when MPEG1_Video   => "mpg1",
            when MPEG2_Video   => "mpg2",
            when others        => "");
   end Four_CC;

   procedure Add_Bitmap_Header (Track : Stream; Result : in out Byte_Lists.Byte_List) is
      Extra : constant Byte_Offset :=
        (if Track.Form.Codec in AVC | MPEG1_Video | MPEG2_Video then 0 else Track.Form.Setup.Length);
      V     : Videolib.Tracks.Video_Description renames Track.Info.Video;
   begin
      Result.Add_LE (40 + Unsigned_64 (Extra), 4);
      Result.Add_LE (Unsigned_64 (V.Coded_Width), 4);
      Result.Add_LE (Unsigned_64 (V.Coded_Height), 4);
      Result.Add_LE (1, 2);
      Result.Add_LE (24, 2);
      Result.Add_Text (Four_CC (Track));
      Result.Add_LE (3 * Unsigned_64 (V.Coded_Width) * Unsigned_64 (V.Coded_Height) mod 2 ** 31, 4);
      Result.Add_Zeros (16);
      if Extra > 0 then
         Result.Add_List (Track.Form.Setup);
      end if;
   end Add_Bitmap_Header;

   function Has_Wave (Track : Stream) return Boolean is
     (Track.Form.Wave.Length >= 16
      or else (Track.Form.Codec = PCM_Audio and then not Track.Form.Big_Endian)
      or else Track.Form.Codec in MP2 | MP3 | AAC | AC3 | DTS | AMR_NB | AMR_WB
      or else (Track.Form.Codec = Speex and then Track.Form.Setup.Length = 80));

   procedure Add_Wave (Track : Stream; Result : in out Byte_Lists.Byte_List) is
      A        : Videolib.Tracks.Audio_Description renames Track.Info.Audio;
      Channels : constant Unsigned_64 := Unsigned_64 (Natural'Max (A.Channels, 1));
      Rate     : constant Unsigned_64 := Unsigned_64 (A.Sample_Rate);
      Form     : Stream_Forms.Form renames Track.Form;

      procedure Add (Tag, Bytes_Per_Second, Align, Bits, Extra : Unsigned_64) is
      begin
         Result.Add_LE (Tag, 2);
         Result.Add_LE (Channels, 2);
         Result.Add_LE (Rate, 4);
         Result.Add_LE (Bytes_Per_Second, 4);
         Result.Add_LE (Align, 2);
         Result.Add_LE (Bits, 2);
         Result.Add_LE (Extra, 2);
      end Add;
   begin
      if Form.Wave.Length >= 16 then
         Result.Add_List (Form.Wave);
         if Form.Wave.Length = 16 then
            Result.Add_Zeros (2);
         end if;
         return;
      end if;
      case Form.Codec is
         when PCM_Audio =>
            declare
               Size : constant Unsigned_64 := Unsigned_64 (Form.Bits) / 8;
            begin
               Add ((case Form.Samples is
                        when Stream_Forms.Float  => 3,
                        when Stream_Forms.A_Law  => 6,
                        when Stream_Forms.Mu_Law => 7,
                        when others              => 1),
                    Rate * Channels * Size, Channels * Size, 8 * Size, 0);
            end;
         when AAC =>
            Add (16#FF#, 16_000, 1, 16, Unsigned_64 (Form.Setup.Length));
            Result.Add_List (Form.Setup);
         when MP3 =>
            --  MPEGLAYER3WAVEFORMAT: an identifier, no padding, a frame's bytes, one frame a block, the delay.
            Add (16#55#, 16_000, 1, 0, 12);
            Result.Add_LE (1, 2);
            Result.Add_LE (2, 4);
            Result.Add_LE (1_152, 2);
            Result.Add_LE (1, 2);
            Result.Add_LE (1_393, 2);
         when AMR_NB =>
            Add (16#38#, 1_525, 1, 16, 0);
         when AMR_WB =>
            Add (16#58#, 2_981, 1, 16, 0);
         when MP2 =>
            Add (16#50#, 32_000, 1, 0, 0);
         when AC3 =>
            Add (16#2000#, 48_000, 1, 0, 0);
         when DTS =>
            Add (16#2001#, 192_000, 1, 0, 0);
         when others =>
            Add (16#A109#, 4_000, 1, 16, Unsigned_64 (Form.Setup.Length));
            Result.Add_List (Form.Setup);
      end case;
   end Add_Wave;

   function Float_Bits (Value : Long_Float) return Unsigned_64 is
      function Bits is new Ada.Unchecked_Conversion (Long_Float, Unsigned_64);
   begin
      return Bits (Value);
   end Float_Bits;

   function Code_Of (Item : Videolib.Colour.Matrix_Coefficients) return Natural is
      use type Videolib.Colour.Matrix_Coefficients;
   begin
      for C in 0 .. 255 loop
         if C /= 2 and then Videolib.Colour.Matrix_From_Code (C) = Item then
            return C;
         end if;
      end loop;
      return 2;
   end Code_Of;

   function Code_Of (Item : Videolib.Colour.Colour_Primaries) return Natural is
      use type Videolib.Colour.Colour_Primaries;
   begin
      for C in 0 .. 255 loop
         if C /= 2 and then Videolib.Colour.Primaries_From_Code (C) = Item then
            return C;
         end if;
      end loop;
      return 2;
   end Code_Of;

   function Code_Of (Item : Videolib.Colour.Transfer_Characteristics) return Natural is
      use type Videolib.Colour.Transfer_Characteristics;
   begin
      for C in 0 .. 255 loop
         if C /= 2 and then Videolib.Colour.Transfer_From_Code (C) = Item then
            return C;
         end if;
      end loop;
      return 2;
   end Code_Of;

   function Period_Of (Track : Stream) return Videolib.Timestamps.Time_Base is
      use Videolib.Timestamps;
      V    : Videolib.Tracks.Video_Description renames Track.Info.Video;
      Time : constant Tick := (if Track.Least > 0 then Track.Least else Track.Lasts);

      --  Rates that times in milliseconds may stand for.
      Usual : constant array (1 .. 12) of Time_Base :=
        [(1, 10), (1, 12), (1, 15), (1_001, 24_000), (1, 24), (1, 25), (1_001, 30_000), (1, 30), (1, 48), (1, 50),
         (1_001, 60_000), (1, 60)];
      Best   : Natural := 0;
      Apart  : Tick := Tick'Last;
      Ticks  : Tick;
      Of_One : Tick;
   begin
      if V.Rate_Known and then V.Frame_Rate.Numerator < 2 ** 31 and then V.Frame_Rate.Denominator < 2 ** 31 then
         return Make (V.Frame_Rate.Denominator, V.Frame_Rate.Numerator);
      elsif Time <= 0 then
         return (1, 25);
      end if;
      Ticks := Convert (Time, Videolib.Timestamps.Nanoseconds, Track.Info.Time_Base);
      if Track.Info.Time_Base.Denominator / Track.Info.Time_Base.Numerator not in 1_000 | 1_000_000_000
        and then Ticks > 0 and then Track.Info.Time_Base.Denominator < 2 ** 31
        and then Natural_64 (Ticks) < 2 ** 31 / Natural_64 (Track.Info.Time_Base.Numerator)
      then
         return Make (Positive_64 (Ticks) * Track.Info.Time_Base.Numerator, Track.Info.Time_Base.Denominator);
      end if;
      for K in Usual'Range loop
         Of_One := Convert (1, Usual (K), Videolib.Timestamps.Nanoseconds);
         if abs (Of_One - Time) < Apart then
            Apart := abs (Of_One - Time);
            Best := K;
         end if;
      end loop;
      return (if Apart <= 1_000_000 then Usual (Best)
              else Make (Positive_64 (Tick'Max (Time / 1_000, 1)), 1_000_000));
   end Period_Of;

   procedure Add_With_Headers
     (Track : Stream; Data : Byte_Array; Key : Boolean; Result : in out Byte_Lists.Byte_List;
      Status : out Status_Code)
   is
      Form  : Stream_Forms.Form renames Track.Form;
      Coded : constant Boolean :=
        Data'Length >= 4 and then Data (Data'First) = 0 and then Data (Data'First + 1) = 0
        and then Data (Data'First + 2) = 1;
   begin
      Status := Ok;
      if Form.Codec = AVC then
         Stream_Forms.With_Start_Codes (Form, Data, Key, Result, Status);
         return;
      end if;
      if Key and then Form.Setup.Length > 0
        and then (Form.Codec in MPEG1_Video | MPEG2_Video | MPEG4_Part2
                  or else (Form.Codec = VC1 and then Form.Setup.Length /= 4))
        and then (not Coded or else Stream_Forms.Leading_Headers (Form.Codec, Data)'Length = 0)
      then
         Result.Add_List (Form.Setup);
      end if;
      if Form.Codec = VC1 and then Form.Setup.Length /= 4 and then not Coded then
         Result.Add ([0, 0, 1, 16#0D#]);
      end if;
      Result.Add (Data);
   end Add_With_Headers;

   function Is_Raw_RGB (Track : Stream) return Boolean is
     (Track.Form.Codec = Raw_Video and then Track.Info.Video.Format_Known
      and then Track.Info.Video.Native_Format
        in Videolib.Pixel_Formats.RGB_24 | Videolib.Pixel_Formats.BGR_24 | Videolib.Pixel_Formats.RGBX_32
           | Videolib.Pixel_Formats.BGRX_32);

   procedure Add_RGB
     (Track     : Stream;
      Data      : Byte_Array;
      Red_First : Boolean;
      Alignment : Positive;
      Bottom_Up : Boolean;
      Result    : in out Byte_Lists.Byte_List;
      Status    : out Status_Code)
   is
      use Videolib.Pixel_Formats;
      V      : Videolib.Tracks.Video_Description renames Track.Info.Video;
      Pixel  : constant Byte_Offset := (if V.Native_Format in RGBX_32 | BGRX_32 then 4 else 3);
      Same   : constant Boolean := (V.Native_Format in RGB_24 | RGBX_32) = Red_First;
      Width  : constant Byte_Offset := Byte_Offset (V.Coded_Width);
      Height : constant Byte_Offset := Byte_Offset (V.Coded_Height);

      function Filled (Size : Byte_Offset; To : Positive) return Byte_Offset is
        ((Size + Byte_Offset (To) - 1) / Byte_Offset (To) * Byte_Offset (To));

      Stride : constant Byte_Offset := Filled (Width * Pixel, V.Raw_Row_Alignment);
      Row    : Byte_Array (1 .. Filled (Width * 3, Alignment)) := [others => 0];
      From   : Byte_Offset;
   begin
      if Data'Length /= Stride * Height then
         Status := Malformed;
         return;
      end if;
      Status := Ok;
      for Y in 0 .. Height - 1 loop
         From := Data'First + (if V.Raw_Bottom_Up = Bottom_Up then Y else Height - 1 - Y) * Stride;
         for X in 0 .. Width - 1 loop
            Row (3 * X + 1) := Data (From + X * Pixel + (if Same then 0 else 2));
            Row (3 * X + 2) := Data (From + X * Pixel + 1);
            Row (3 * X + 3) := Data (From + X * Pixel + (if Same then 2 else 0));
         end loop;
         Result.Add (Row);
      end loop;
   end Add_RGB;

   function Packet_Samples (Track : Stream) return Positive_64 is
      Samples : constant Tick :=
        Convert (Track.Lasts, Videolib.Timestamps.Nanoseconds,
                 (Numerator => 1, Denominator => Positive_64 (Natural_64'Max (Track.Info.Audio.Sample_Rate, 1))));
      Rate    : constant Natural_64 := Track.Info.Audio.Sample_Rate;
   begin
      return
        (case Track.Form.Codec is
            when MP2             => 1_152,
            when MP3             => (if Rate < 32_000 then 576 else 1_152),
            when AC3             => 1_536,
            when AMR_NB          => 160,
            when AMR_WB          => 320,
            --  Times may be rounded, the number of samples is not.
            when AAC             => (if Samples in 1_500 .. 2_500 then 2_048 else 1_024),
            when others          => Positive_64 (Tick'Max (Samples, 1)));
   end Packet_Samples;

   function Heard (Track : Stream; Info : Videolib.Packets.Packet_Info) return Tick is
      Lasts : constant Tick :=
        (if Info.Duration.Known then Nanoseconds (Info.Duration.Value, Info.Time_Base)
         elsif Track.Info.Audio.Sample_Rate > 0
         then Tick (Packet_Samples (Track)) * 1_000_000_000 / Tick (Track.Info.Audio.Sample_Rate)
         else 0);
   begin
      --  Some containers have taken the discarded part off the packet's duration already.
      return (if Info.Discard_Padding <= 0 or else Lasts <= Info.Discard_Padding then Lasts
              elsif Lasts >= Track.Lasts then Lasts - Info.Discard_Padding
              else Tick'Min (Lasts, Track.Lasts - Info.Discard_Padding));
   end Heard;

   procedure Add_PCM
     (Track      : Stream;
      Data       : Byte_Array;
      Big_Endian : Boolean;
      Unsigned_8 : Boolean;
      Result     : in out Byte_Lists.Byte_List)
   is
      Form : Stream_Forms.Form renames Track.Form;
      Size : constant Byte_Offset := Byte_Offset (Form.Bits / 8);
      Turned : Byte_Array := Data;
   begin
      if Size = 1 and then Form.Samples in Stream_Forms.Signed | Stream_Forms.Unsigned
        and then (Form.Samples = Stream_Forms.Unsigned) /= Unsigned_8
      then
         for B of Turned loop
            B := B xor 16#80#;
         end loop;
      elsif Size > 1 and then Form.Big_Endian /= Big_Endian then
         for K in Data'Range loop
            declare
               Place : constant Byte_Offset := (K - Data'First) mod Size;
               Other : constant Byte_Offset := K - Place + (Size - 1 - Place);
            begin
               if Other <= Data'Last then
                  Turned (K) := Data (Other);
               end if;
            end;
         end loop;
      end if;
      Result.Add (Turned);
   end Add_PCM;

   function Text_Of (Track : Stream; Data : Byte_Array) return Byte_Array is
      Length : Byte_Offset;
   begin
      if Track.Form.Codec /= Timed_Text then
         return Data;
      elsif Data'Length < 2 then
         return [1 .. 0 => 0];
      end if;
      Length := Byte_Offset'Min (256 * Byte_Offset (Data (Data'First)) + Byte_Offset (Data (Data'First + 1)),
                                 Data'Length - 2);
      return Data (Data'First + 2 .. Data'First + 1 + Length);
   end Text_Of;

   function Language_Of (Track : Stream) return String is
      Given : constant String := To_String (Track.Info.Language);
   begin
      if Given'Length = 3 and then (for all C of Given => Ada.Characters.Handling.Is_Letter (C)) then
         return Ada.Characters.Handling.To_Lower (Given);
      end if;
      return
        (if Given'Length < 2 then "und"
         else (declare
                  Two : constant String := Ada.Characters.Handling.To_Lower (Given (Given'First .. Given'First + 1));
               begin
                 (if Given'Length > 2 and then Given (Given'First + 2) /= '-' then "und"
                  elsif Two = "en" then "eng" elsif Two = "de" then "ger" elsif Two = "fr" then "fre"
                  elsif Two = "es" then "spa" elsif Two = "it" then "ita" elsif Two = "pt" then "por"
                  elsif Two = "nl" then "dut" elsif Two = "da" then "dan" elsif Two = "sv" then "swe"
                  elsif Two = "no" then "nor" elsif Two = "nb" then "nob" elsif Two = "nn" then "nno"
                  elsif Two = "fi" then "fin" elsif Two = "is" then "ice" elsif Two = "pl" then "pol"
                  elsif Two = "cs" then "cze" elsif Two = "sk" then "slo" elsif Two = "hu" then "hun"
                  elsif Two = "ro" then "rum" elsif Two = "bg" then "bul" elsif Two = "el" then "gre"
                  elsif Two = "ru" then "rus" elsif Two = "uk" then "ukr" elsif Two = "tr" then "tur"
                  elsif Two = "ar" then "ara" elsif Two = "he" then "heb" elsif Two = "hi" then "hin"
                  elsif Two = "ja" then "jpn" elsif Two = "ko" then "kor" elsif Two = "zh" then "chi"
                  elsif Two = "th" then "tha" elsif Two = "vi" then "vie" elsif Two = "id" then "ind"
                  elsif Two = "hr" then "hrv" elsif Two = "sl" then "slv" elsif Two = "sr" then "srp"
                  elsif Two = "et" then "est" elsif Two = "lv" then "lav" elsif Two = "lt" then "lit"
                  elsif Two = "ga" then "gle" elsif Two = "cy" then "wel" elsif Two = "ca" then "cat"
                  elsif Two = "eu" then "baq" elsif Two = "gl" then "glg" elsif Two = "la" then "lat"
                  else "und")));
   end Language_Of;

end Videolib.Internal.Muxing;
