with Ada.Characters.Handling;
with Ada.Unchecked_Deallocation;
with Audiolib.Descriptions;
with Videolib.Colour;
with Videolib.Frames;
with Videolib.Internal.MPEG_Audio_Frames;
with Videolib.Internal.Speaker_Layouts;
with Videolib.Pixel_Formats;

package body Videolib.Internal.Muxing.MP4 is

   use Ada.Strings.Unbounded;
   use type Byte;
   use type Byte_Offset;
   use type Videolib.Tracks.Track_Kind;
   use type Videolib.Tracks.Scan_Type;
   use type Videolib.Colour.Value_Source;
   use type Videolib.Pixel_Formats.Pixel_Format;
   use type Stream_Forms.PCM_Kind;

   subtype List_Type is Byte_Lists.Byte_List;

   procedure Free is new Ada.Unchecked_Deallocation (Track_State, State_Access);

   --  The clock of the movie.
   Movie_Scale : constant := 90_000;

   --  A fragment ends at a picture that decoding can start at when it is this long, and in any case when it is that
   --  long, in nanoseconds, or that large.
   Least_Time : constant Tick := Second;
   Most_Time  : constant Tick := 10 * Second;
   Most_Bytes : constant := 16 * 1024 * 1024;

   --  The bytes of PCM in a chunk at most.
   Most_Chunk : constant := 1024 * 1024;

   ---------------------------------------------------------------------------------------------------------------
   --  Codecs.

   --  A number of a WAVEFORMATEX.
   function Wave_Number (Track : Stream; At_Byte : Byte_Offset) return Natural is
     (if Track.Form.Wave.Length < At_Byte + 1 then 0
      else Natural (Track.Form.Wave.Data (At_Byte)) + 256 * Natural (Track.Form.Wave.Data (At_Byte + 1)));

   --  ADPCM as Windows has it is named by its format tag; Apple's has blocks of 34 bytes for 64 samples.
   function ADPCM_Name (Track : Stream) return String is
     (if To_String (Track.Info.Codec_Tag) = "ima4" then "ima4"
      elsif Wave_Number (Track, 1) in 2 | 16#11# and then Wave_Number (Track, 13) > 0
        and then Wave_Number (Track, 19) > 1
      then "ms" & Character'Val (0) & Character'Val (Wave_Number (Track, 1)) else "");

   --  The bytes of a block of ADPCM with all its channels.
   function Block_Bytes (Track : Stream) return Natural is
     (if Track.Form.Wave.Length > 0 then Wave_Number (Track, 13)
      else 34 * Natural'Max (Track.Info.Audio.Channels, 1));

   --  The samples that a block has for each channel.
   function Block_Samples (Track : Stream) return Natural is
     (if Track.Form.Wave.Length > 0 then Wave_Number (Track, 19) else 64);

   --  The name of the sample entry; empty when the container has none.
   function Entry_Name (Track : Stream; Quick_Time : Boolean) return String is
      Form   : Stream_Forms.Form renames Track.Form;
      V      : Videolib.Tracks.Video_Description renames Track.Info.Video;
      Tag    : constant String := To_String (Track.Info.Codec_Tag);
      Record_First : constant Boolean := Form.Setup.Length >= 7;

      function QT (Name : String) return String is (if Quick_Time then Name else "");
   begin
      case Form.Codec is
         when AVC =>
            return "avc1";
         when HEVC =>
            return (if Tag in "V_MPEGH/ISO/HEVC" | "hvc1" | "hev1" and then Record_First then "hvc1" else "");
         when AV1 =>
            return (if not Quick_Time and then Tag in "V_AV1" | "av01" then "av01" else "");
         when MPEG4_Part2 | MPEG1_Video | MPEG2_Video =>
            return "mp4v";
         when MJPEG =>
            return (if Quick_Time then "jpeg" else "mp4v");
         when VP8 =>
            return (if Quick_Time then "" else "vp08");
         when VP9 =>
            return (if Quick_Time then "" else "vp09");
         when H263 =>
            return "s263";
         when VC1 =>
            return "vc-1";
         when FFV1 =>
            return "FFV1";
         when ProRes =>
            return QT (if Form.Four_CC (1 .. 2) = "ap" then Form.Four_CC
                       elsif V.Alpha
                         or else (V.Format_Known and then V.Native_Format = Videolib.Pixel_Formats.YUV444_16)
                       then "ap4h" else "apcn");
         when VC3 =>
            return QT (if Form.Four_CC (1 .. 2) = "AV" then Form.Four_CC
                       elsif V.Coded_Width in 1_280 | 1_440 | 1_920 and then V.Coded_Height in 720 | 1_080 | 1_088
                       then "AVdn" else "AVdh");
         when MS_MPEG4_V1 .. MS_MPEG4_V3 | Sorenson_H263 | VP3 =>
            return QT (Four_CC (Track));
         when Raw_Video =>
            return QT (if Is_Raw_RGB (Track) then "raw " else "");
         when AAC =>
            return "mp4a";
         when MP3 | MP2 =>
            return (if Quick_Time then (if Form.Codec = MP3 then ".mp3" else ".mp2") else "mp4a");
         when Opus =>
            return "Opus";
         when FLAC =>
            return "fLaC";
         when ALAC =>
            return "alac";
         when AC3 =>
            return "ac-3";
         when EAC3 =>
            return "ec-3";
         when DTS =>
            return "dtsc";
         when TrueHD =>
            return "mlpa";
         when AMR_NB =>
            return "samr";
         when AMR_WB =>
            return "sawb";
         when PCM_Audio =>
            return
              (case Form.Samples is
                  when Stream_Forms.A_Law    => "alaw",
                  when Stream_Forms.Mu_Law   => "ulaw",
                  when Stream_Forms.Float    =>
                     (if not Quick_Time then "fpcm" elsif Form.Bits = 32 then "fl32" else "fl64"),
                  when Stream_Forms.Unsigned => QT ("raw "),
                  when others                =>
                     (if not Quick_Time then (if Form.Bits = 8 then "" else "ipcm")
                      elsif Form.Bits <= 16 then (if Form.Big_Endian then "twos" else "sowt")
                      elsif Form.Bits = 24 then "in24" elsif Form.Bits = 32 then "in32" else ""));
         when ADPCM =>
            return QT (ADPCM_Name (Track));
         when Text_UTF8 | Timed_Text =>
            return "tx3g";
         when others =>
            return "";
      end case;
   end Entry_Name;

   function Support (Track : Stream; Quick_Time : Boolean) return Status_Code is
     (if Entry_Name (Track, Quick_Time) = "" then Unsupported_Codec else Ok);

   --  A box with nothing but these bytes.
   procedure Add_Box (List : in out List_Type; Name : String; Data : Byte_Array) is
      Mark : Byte_Offset;
   begin
      List.Open_Box (Name, Mark);
      List.Add (Data);
      List.Close_Box (Mark);
   end Add_Box;

   function Bytes_Of (Name : String) return Byte_Array is
      Result : Byte_Array (1 .. Name'Length);
   begin
      for K in Result'Range loop
         Result (K) := Character'Pos (Name (Name'First + Natural (K) - 1));
      end loop;
      return Result;
   end Bytes_Of;

   --  A descriptor of ISO/IEC 14496-1; its length has four bytes.
   procedure Add_Descriptor (List : in out List_Type; Tag : Unsigned_64; Data : Byte_Array) is
      Length : constant Unsigned_64 := Data'Length;
   begin
      List.Add_BE (Tag, 1);
      List.Add_BE (16#80# or Shift_Right (Length, 21), 1);
      List.Add_BE (16#80# or (Shift_Right (Length, 14) and 127), 1);
      List.Add_BE (16#80# or (Shift_Right (Length, 7) and 127), 1);
      List.Add_BE (Length and 127, 1);
      List.Add (Data);
   end Add_Descriptor;

   procedure Add_Stream_Descriptor (Track : Stream; List : in out List_Type) is
      Form    : Stream_Forms.Form renames Track.Form;
      Sound   : constant Boolean := Track.Info.Kind = Videolib.Tracks.Audio_Track;
      Decoder : List_Type;
      Whole   : List_Type;
      Mark    : Byte_Offset;
   begin
      Decoder.Add_BE
        ((case Form.Codec is
             when MPEG4_Part2 => 16#20#,
             when MPEG2_Video => 16#61#,
             when MPEG1_Video => 16#6A#,
             when MJPEG       => 16#6C#,
             when AAC         => 16#40#,
             when others      => (if Track.Info.Audio.Sample_Rate < 32_000 then 16#69# else 16#6B#)), 1);
      Decoder.Add_BE ((if Sound then 16#15# else 16#11#), 1);
      Decoder.Add_Zeros (11);
      if Form.Setup.Length > 0 then
         Add_Descriptor (Decoder, 5, Form.Setup.Data);
      end if;
      Whole.Add_Zeros (3);
      Add_Descriptor (Whole, 4, Decoder.Data);
      Add_Descriptor (Whole, 6, [2]);
      List.Open_Box ("esds", 0, 0, Mark);
      Add_Descriptor (List, 3, Whole.Data);
      List.Close_Box (Mark);
   end Add_Stream_Descriptor;

   --  Bits put together, the first one the most significant.
   type Bit_Writer is record
      Value : Unsigned_64 := 0;
      Count : Natural := 0;
   end record;

   procedure Add (Bits : in out Bit_Writer; Value : Unsigned_64; Count : Positive) is
   begin
      Bits.Value := Shift_Left (Bits.Value, Count) or (Value and (2 ** Count - 1));
      Bits.Count := Bits.Count + Count;
   end Add;

   --  Bits of a packet.
   function Field (Data : Byte_Array; First : Natural; Count : Positive) return Unsigned_64 is
      Result : Unsigned_64 := 0;
      Index  : Byte_Offset;
   begin
      for K in First .. First + Count - 1 loop
         Index := Data'First + Byte_Offset (K / 8);
         Result := 2 * Result
           + (if Index <= Data'Last then Unsigned_64 (Data (Index) / 2 ** (7 - K mod 8)) and 1 else 0);
      end loop;
      return Result;
   end Field;

   --  AC3SpecificBox (ETSI TS 102 366 Annex F.4).
   procedure Add_AC3 (Data : Byte_Array; List : in out List_Type) is
      Mode : constant Unsigned_64 := Field (Data, 48, 3);
      Skip : constant Natural :=
        (if Mode in 3 | 5 | 7 then 2 else 0) + (if (Mode and 4) /= 0 then 2 else 0) + (if Mode = 2 then 2 else 0);
      Bits : Bit_Writer;
      Mark : Byte_Offset;
   begin
      Add (Bits, Field (Data, 32, 2), 2);
      Add (Bits, Field (Data, 40, 5), 5);
      Add (Bits, Field (Data, 45, 3), 3);
      Add (Bits, Mode, 3);
      Add (Bits, Field (Data, 51 + Skip, 1), 1);
      Add (Bits, Field (Data, 34, 5), 5);
      Add (Bits, 0, 5);
      List.Open_Box ("dac3", Mark);
      List.Add_BE (Bits.Value, 3);
      List.Close_Box (Mark);
   end Add_AC3;

   --  EC3SpecificBox (Annex F.6): one independent substream with its dependent ones, all in the first packet.
   procedure Add_EAC3 (Track : Stream; Data : Byte_Array; List : in out List_Type) is
      Bits       : Bit_Writer;
      Mark       : Byte_Offset;
      From       : Byte_Offset := Data'First;
      Size       : Byte_Offset;
      Dependents : Unsigned_64 := 0;
      Locations  : Unsigned_64 := 0;
      Lasts      : constant Unsigned_64 := Unsigned_64 (Tick'Max (Track.Lasts, 1_000_000));
   begin
      while Data'Last - From >= 7 and then Data (From) = 16#0B# and then Data (From + 1) = 16#77# loop
         declare
            Frame : Byte_Array renames Data (From .. Data'Last);
            Place : Natural := 45 + 5;    --  behind bsid and dialnorm
            Map   : Unsigned_64;
         begin
            Size := 2 * (Byte_Offset (Field (Frame, 21, 11)) + 1);
            if Field (Frame, 16, 2) = 1 then
               Dependents := Dependents + 1;
               Place := Place + (if Field (Frame, Place, 1) = 1 then 9 else 1);
               if Field (Frame, Place, 1) = 1 then
                  Map := Field (Frame, Place + 1, 16);
                  for K in 0 .. 7 loop
                     if (Shift_Right (Map, 15 - (5 + K)) and 1) = 1 then
                        Locations := Locations or 2 ** K;
                     end if;
                  end loop;
                  if (Map and 2) /= 0 then
                     Locations := Locations or 2 ** 8;
                  end if;
               end if;
            end if;
         end;
         From := From + Size;
      end loop;
      Add (Bits, Unsigned_64'Min (Unsigned_64 (Data'Length) * 8_000_000 / Lasts, 8_191), 13);
      Add (Bits, 0, 3);
      Add (Bits, Field (Data, 32, 2), 2);
      Add (Bits, Field (Data, 40, 5), 5);
      Add (Bits, 0, 5);
      Add (Bits, Field (Data, 36, 3), 3);
      Add (Bits, Field (Data, 39, 1), 1);
      Add (Bits, 0, 3);
      Add (Bits, Dependents, 4);
      if Dependents > 0 then
         Add (Bits, Locations, 9);
      else
         Add (Bits, 0, 1);
      end if;
      List.Open_Box ("dec3", Mark);
      List.Add_BE (Bits.Value, Bits.Count / 8);
      List.Close_Box (Mark);
   end Add_EAC3;

   --  DTSSpecificBox (ETSI TS 102 114 Annex E.2.2.3).
   procedure Add_DTS (Track : Stream; Data : Byte_Array; List : in out List_Type) is
      Shape : constant MPEG_Audio_Frames.Frame_Shape :=
        MPEG_Audio_Frames.Read_Frame (MPEG_Audio_Frames.DTS, Data);
      Rate  : constant Unsigned_64 := Unsigned_64 (Track.Info.Audio.Sample_Rate);
      Each  : constant Unsigned_64 := Unsigned_64 (Natural'Max (Shape.Samples, 512));
      Core  : constant Boolean := Data'Length >= 12 and then Data (Data'First) = 16#7F#;
      Bits  : Bit_Writer;
      Mark  : Byte_Offset;
   begin
      List.Open_Box ("ddts", Mark);
      List.Add_BE (Rate, 4);
      List.Add_BE (Unsigned_64 (Data'Length) * 8 * Rate / Each, 4);
      List.Add_BE (Unsigned_64 (Data'Length) * 8 * Rate / Each, 4);
      List.Add_BE ((if Track.Info.Audio.Bits_Known and then Track.Info.Audio.Bits_Per_Sample = 24 then 24 else 16), 1);
      Add (Bits, (if Each >= 4_096 then 3 elsif Each >= 2_048 then 2 elsif Each >= 1_024 then 1 else 0), 2);
      Add (Bits, (if Core and then Shape.Bytes >= Data'Length then 1 else 0), 5);
      Add (Bits, (if Core and then Field (Data, 85, 2) /= 0 then 1 else 0), 1);
      Add (Bits, (if Core then Field (Data, 60, 6) else 0), 6);
      Add (Bits, (if Core then Field (Data, 46, 14) else 0), 14);
      Add (Bits, 0, 1);
      Add (Bits, 0, 3);
      Add (Bits, 0, 16);
      Add (Bits, 0, 8);
      List.Add_BE (Bits.Value, 7);
      List.Close_Box (Mark);
   end Add_DTS;

   --  VPCodecConfigurationBox. What VP9 pictures are is told by the first one.
   procedure Add_VP (Track : Stream; Data : Byte_Array; List : in out List_Type) is
      V        : Videolib.Tracks.Video_Description renames Track.Info.Video;
      Profile  : Unsigned_64 := 0;
      Depth    : Unsigned_64 := 8;
      Chroma   : Unsigned_64 := 1;
      Full     : Unsigned_64 := 0;
      At_Bit   : Natural := 4;
      Size     : constant Natural := V.Coded_Width * V.Coded_Height;
      Mark     : Byte_Offset;
   begin
      if Track.Form.Codec = VP9 and then Data'Length > 6 and then Field (Data, 0, 2) = 2 then
         Profile := Field (Data, 2, 1) + 2 * Field (Data, 3, 1);
         if Profile = 3 then
            At_Bit := 5;
         end if;
         --  A key picture that is not a repetition: then its sync code and the colour configuration.
         if Field (Data, At_Bit, 2) = 0 then
            At_Bit := At_Bit + 4 + 24;
            if Profile >= 2 then
               Depth := (if Field (Data, At_Bit, 1) = 1 then 12 else 10);
               At_Bit := At_Bit + 1;
            end if;
            if Field (Data, At_Bit, 3) = 7 then
               Full := 1;
               Chroma := 3;
            else
               Full := Field (Data, At_Bit + 3, 1);
               if Profile in 1 | 3 then
                  Chroma := (case Field (Data, At_Bit + 4, 2) is when 3 => 1, when 2 => 2, when others => 3);
               end if;
            end if;
         end if;
      end if;
      List.Open_Box ("vpcC", 1, 0, Mark);
      List.Add_BE (Profile, 1);
      List.Add_BE ((if Size <= 36_864 then 10 elsif Size <= 73_728 then 11 elsif Size <= 122_880 then 20
                    elsif Size <= 245_760 then 21 elsif Size <= 552_960 then 30 elsif Size <= 983_040 then 31
                    elsif Size <= 2_228_224 then 41 elsif Size <= 8_912_896 then 51 else 61), 1);
      List.Add_BE (16 * Depth + 2 * Chroma + Full, 1);
      List.Add_BE (Unsigned_64 (Code_Of (V.Colour.Primaries)), 1);
      List.Add_BE (Unsigned_64 (Code_Of (V.Colour.Transfer)), 1);
      List.Add_BE (Unsigned_64 (Code_Of (V.Colour.Matrix)), 1);
      List.Add_BE (0, 2);
      List.Close_Box (Mark);
   end Add_VP;

   --  What a picture track's entry says of the pictures.
   procedure Add_Picture_Boxes (Track : Stream; Quick_Time : Boolean; List : in out List_Type) is
      use Videolib.Colour;
      V    : Videolib.Tracks.Video_Description renames Track.Info.Video;
      C    : Colour_Description renames V.Colour;
      Mark : Byte_Offset;

      procedure Add_Point (Point : Chromaticity) is
      begin
         List.Add_BE (Unsigned_64 (Point.X), 2);
         List.Add_BE (Unsigned_64 (Point.Y), 2);
      end Add_Point;
   begin
      if Quick_Time and then V.Scan /= Videolib.Tracks.Unknown_Scan then
         List.Open_Box ("fiel", Mark);
         List.Add_BE ((if V.Scan = Videolib.Tracks.Interlaced then 2 else 1), 1);
         List.Add_BE ((if V.Scan /= Videolib.Tracks.Interlaced then 0 elsif V.Top_First then 9 else 14), 1);
         List.Close_Box (Mark);
      end if;
      if V.Aspect_Known and then V.Sample_Aspect.Numerator < 2 ** 31 and then V.Sample_Aspect.Denominator < 2 ** 31 then
         List.Open_Box ("pasp", Mark);
         List.Add_BE (Unsigned_64 (V.Sample_Aspect.Numerator), 4);
         List.Add_BE (Unsigned_64 (V.Sample_Aspect.Denominator), 4);
         List.Close_Box (Mark);
      end if;
      if C.Matrix_Source = From_Container or else C.Primaries_Source = From_Container
        or else C.Transfer_Source = From_Container
      then
         List.Open_Box ("colr", Mark);
         List.Add_Text (if Quick_Time then "nclc" else "nclx");
         List.Add_BE (Unsigned_64 (Code_Of (C.Primaries)), 2);
         List.Add_BE (Unsigned_64 (Code_Of (C.Transfer)), 2);
         List.Add_BE (Unsigned_64 (Code_Of (C.Matrix)), 2);
         if not Quick_Time then
            List.Add_BE ((if C.Sample_Range = Full_Range then 128 else 0), 1);
         end if;
         List.Close_Box (Mark);
      end if;
      if V.Light.Mastering.Known then
         List.Open_Box ("mdcv", Mark);
         Add_Point (V.Light.Mastering.Green);
         Add_Point (V.Light.Mastering.Blue);
         Add_Point (V.Light.Mastering.Red);
         Add_Point (V.Light.Mastering.White);
         List.Add_BE (Unsigned_64 (V.Light.Mastering.Maximum), 4);
         List.Add_BE (Unsigned_64 (V.Light.Mastering.Minimum), 4);
         List.Close_Box (Mark);
      end if;
      if V.Light.Content.Known then
         List.Open_Box ("clli", Mark);
         List.Add_BE (Unsigned_64 (V.Light.Content.Maximum_Content), 2);
         List.Add_BE (Unsigned_64 (V.Light.Content.Maximum_Average), 2);
         List.Close_Box (Mark);
      end if;
   end Add_Picture_Boxes;

   procedure Add_Picture_Entry (Track : Stream; Quick_Time : Boolean; List : in out List_Type) is
      Form  : Stream_Forms.Form renames Track.Form;
      V     : Videolib.Tracks.Video_Description renames Track.Info.Video;
      Setup : constant Byte_Array := Form.Setup.Data;
      Mark  : Byte_Offset;
      Deep  : Byte_Offset;
      Views : Byte_Offset;
   begin
      List.Open_Box (Entry_Name (Track, Quick_Time), Mark);
      List.Add_Zeros (6);
      List.Add_BE (1, 2);
      List.Add_Zeros (16);
      List.Add_BE (Unsigned_64 (V.Coded_Width) mod 65_536, 2);
      List.Add_BE (Unsigned_64 (V.Coded_Height) mod 65_536, 2);
      List.Add_BE (16#0048_0000#, 4);
      List.Add_BE (16#0048_0000#, 4);
      List.Add_Zeros (4);
      List.Add_BE (1, 2);
      List.Add_Zeros (32);
      List.Add_BE ((if V.Alpha then 32 else 24), 2);
      List.Add_BE (16#FFFF#, 2);
      case Form.Codec is
         when AVC =>
            --  Units are given lengths of four bytes.
            List.Open_Box ("avcC", Deep);
            List.Add (Setup (1 .. 4));
            List.Add_BE (Unsigned_64 (Setup (5) or 3), 1);
            Views := Stream_Forms.Views_Setup (Setup);
            List.Add (Setup (6 .. Views - 1));
            List.Close_Box (Deep);
            if Views + 12 <= Setup'Last then
               --  The setup of the other views or higher layers, in a box of its own.
               List.Add (Setup (Views .. Views + 11));
               List.Add_BE (Unsigned_64 (Setup (Views + 12) or 3), 1);
               List.Add (Setup (Views + 13 .. Setup'Last));
            end if;
         when HEVC =>
            Add_Box (List, "hvcC", Setup);
         when AV1 =>
            Add_Box (List, "av1C", Setup);
         when MPEG4_Part2 | MPEG1_Video | MPEG2_Video =>
            Add_Stream_Descriptor (Track, List);
         when MJPEG =>
            if not Quick_Time then
               Add_Stream_Descriptor (Track, List);
            end if;
         when VP8 | VP9 =>
            Add_VP (Track, Track.First.Data, List);
         when H263 =>
            --  H263SpecificBox (3GPP TS 26.244): vendor, version, level and profile.
            List.Open_Box ("d263", Deep);
            List.Add_Text ("vlib");
            List.Add ([0, 10, 0]);
            List.Close_Box (Deep);
         when VC1 =>
            --  VC1SpecificBox (SMPTE RP 2025).
            List.Open_Box ("dvc1", Deep);
            if Setup'Length = 4 then
               List.Add_BE (16#46#, 1);
               List.Add (Setup);
            else
               List.Add ([16#C6#, 16#60#, 0, 16#FF#, 16#FF#, 16#FF#, 16#FF#]);
               List.Add (Setup);
            end if;
            List.Close_Box (Deep);
         when FFV1 =>
            if Setup'Length > 0 then
               Add_Box (List, "glbl", Setup);
            end if;
         when others =>
            null;
      end case;
      Add_Picture_Boxes (Track, Quick_Time, List);
      List.Close_Box (Mark);
   end Add_Picture_Entry;

   --  The loudspeakers of PCM channels, when they are known: "chan" in QuickTime files, "chnl" in others.
   procedure Add_Speakers (Track : Stream; Quick_Time : Boolean; List : in out List_Type) is
      use Audiolib.Descriptions;
      A         : Videolib.Tracks.Audio_Description renames Track.Info.Audio;
      Mark      : Byte_Offset;
      Positions : Position_Array := A.Positions;
      Codes     : List_Type;

      --  The number of a loudspeaker: the one that the reader takes for it, asked with a layout of a single channel.
      function Number (Position : Speaker_Position) return Integer is
         Found : Position_Array;
         Known : Boolean;
         Ask   : List_Type;
      begin
         for Code in 0 .. 60 loop
            Ask.Clear;
            if Quick_Time then
               Ask.Add_Zeros (12);
               Ask.Add_BE (1, 4);
               Ask.Add_BE (Unsigned_64 (Code), 4);
               Ask.Add_Zeros (16);
               Speaker_Layouts.Read_QuickTime (Ask.Data, 1, Found, Known);
            else
               Ask.Add_Zeros (4);
               Ask.Add ([1, 0]);
               Ask.Add_BE (Unsigned_64 (Code), 1);
               Speaker_Layouts.Read_ISO (Ask.Data, 1, Found, Known);
            end if;
            if Known and then Found (1) = Position and then Position /= Unassigned then
               return Code;
            end if;
         end loop;
         return -1;
      end Number;
   begin
      if not A.Positions_Known then
         if Quick_Time or else A.Channels not in 1 .. 2 then
            return;
         end if;
         --  ipcm must say it.
         Positions (1 .. 2) := (if A.Channels = 1 then [Front_Center, Unassigned] else [Front_Left, Front_Right]);
      end if;
      for K in 1 .. A.Channels loop
         declare
            Code : constant Integer := Number (Positions (K));
         begin
            if Code < 0 then
               return;
            end if;
            Codes.Add_BE (Unsigned_64 (Code), (if Quick_Time then 4 else 1));
            if Quick_Time then
               Codes.Add_Zeros (16);
            end if;
         end;
      end loop;
      List.Open_Box ((if Quick_Time then "chan" else "chnl"), 0, 0, Mark);
      if Quick_Time then
         List.Add_Zeros (8);
         List.Add_BE (Unsigned_64 (A.Channels), 4);
      else
         List.Add ([1, 0]);
      end if;
      List.Add_List (Codes);
      List.Close_Box (Mark);
   end Add_Speakers;

   procedure Add_Sound_Entry (Track : Stream; Quick_Time : Boolean; List : in out List_Type) is
      Form   : Stream_Forms.Form renames Track.Form;
      A      : Videolib.Tracks.Audio_Description renames Track.Info.Audio;
      Name   : constant String := Entry_Name (Track, Quick_Time);
      Setup  : constant Byte_Array := Form.Setup.Data;
      Rate   : constant Unsigned_64 := (if Form.Codec = Opus then 48_000 else Unsigned_64 (A.Sample_Rate));
      Little : constant Boolean := not Form.Big_Endian;
      Mark   : Byte_Offset;
      Deep   : Byte_Offset;
      Last   : Byte_Offset;

      --  QuickTime tells how many samples a packet has.
      Packed : constant Unsigned_64 :=
        (if not Quick_Time then 0
         else (case Form.Codec is
                  when AAC       => 1_024,
                  when MP2 | MP3 => 1_152,
                  when ALAC      => 4_096,
                  when ADPCM     => Unsigned_64 (Block_Samples (Track)),
                  when others    => 0));

      --  Rates that have no place in the older descriptions, and big ones, need the second version.
      High   : constant Boolean := Quick_Time and then Form.Codec = PCM_Audio and then Rate > 65_535
        and then Form.Samples in Stream_Forms.Signed | Stream_Forms.Float;
   begin
      if High then
         List.Open_Box ("lpcm", Mark);
         List.Add_Zeros (6);
         List.Add_BE (1, 2);
         List.Add_BE (2, 2);
         List.Add_Zeros (6);
         List.Add_BE (3, 2);
         List.Add_BE (16, 2);
         List.Add_BE (16#FFFE#, 2);
         List.Add_Zeros (2);
         List.Add_BE (65_536, 4);
         List.Add_BE (72, 4);
         List.Add_BE (Float_Bits (Long_Float (Rate)), 8);
         List.Add_BE (Unsigned_64 (A.Channels), 4);
         List.Add_BE (16#7F00_0000#, 4);
         List.Add_BE (Unsigned_64 (Form.Bits), 4);
         List.Add_BE ((if Form.Samples = Stream_Forms.Float then 1 else 4) + (if Little then 0 else 2) + 8, 4);
         List.Add_BE (Unsigned_64 (Form.Bits / 8 * A.Channels), 4);
         List.Add_BE (1, 4);
         Add_Speakers (Track, Quick_Time, List);
         List.Close_Box (Mark);
         return;
      end if;
      List.Open_Box (Name, Mark);
      List.Add_Zeros (6);
      List.Add_BE (1, 2);
      List.Add_BE ((if Packed > 0 then 1 else 0), 2);
      List.Add_Zeros (6);
      List.Add_BE (Unsigned_64 (Natural'Min (Natural'Max (A.Channels, 1), 65_535)), 2);
      List.Add_BE ((if Form.Codec = PCM_Audio and then Form.Samples not in Stream_Forms.A_Law | Stream_Forms.Mu_Law
                    then Unsigned_64 (Form.Bits)
                    elsif Form.Codec in FLAC | ALAC and then A.Bits_Known then Unsigned_64 (A.Bits_Per_Sample)
                    else 16), 2);
      --  Packets of varying size are told by the compression identifier -2.
      List.Add_BE ((if Packed > 0 and then Form.Codec /= ADPCM then 16#FFFE# else 0), 2);
      List.Add_Zeros (2);
      if Form.Codec = TrueHD then
         List.Add_BE (Rate, 4);
      else
         List.Add_BE ((if Rate < 65_536 then Rate * 65_536 else 0), 4);
      end if;
      if Packed > 0 then
         List.Add_BE (Packed, 4);
         if Form.Codec = ADPCM then
            List.Add_BE (Unsigned_64 (Block_Bytes (Track) / Natural'Max (A.Channels, 1)), 4);
            List.Add_BE (Unsigned_64 (Block_Bytes (Track)), 4);
         else
            List.Add_Zeros (8);
         end if;
         List.Add_BE (2, 4);
      end if;
      case Form.Codec is
         when ADPCM =>
            if Form.Wave.Length > 0 then
               List.Open_Box ("wave", Deep);
               Add_Box (List, "frma", Bytes_Of (Name));
               Add_Box (List, Name, Form.Wave.Data);
               List.Add_BE (8, 4);
               List.Add_Zeros (4);
               List.Close_Box (Deep);
            end if;
         when AAC =>
            if Quick_Time then
               List.Open_Box ("wave", Deep);
               Add_Box (List, "frma", Bytes_Of (Name));
               Add_Box (List, "mp4a", [0, 0, 0, 0]);
               Add_Stream_Descriptor (Track, List);
               List.Add_BE (8, 4);
               List.Add_Zeros (4);
               List.Close_Box (Deep);
            else
               Add_Stream_Descriptor (Track, List);
            end if;
         when MP2 | MP3 =>
            if not Quick_Time then
               Add_Stream_Descriptor (Track, List);
            end if;
         when Opus =>
            --  The numbers of OpusHead in the other order of bytes.
            List.Open_Box ("dOps", Deep);
            List.Add ([0, Setup (10), Setup (12), Setup (11), Setup (16), Setup (15), Setup (14), Setup (13),
                       Setup (18), Setup (17)]);
            List.Add (Setup (19 .. Setup'Last));
            List.Close_Box (Deep);
         when FLAC =>
            List.Open_Box ("dfLa", 0, 0, Deep);
            List.Add (Setup (5 .. Setup'Last));
            List.Close_Box (Deep);
         when ALAC =>
            List.Open_Box ("alac", 0, 0, Deep);
            List.Add (Setup);
            List.Close_Box (Deep);
         when AC3 =>
            Add_AC3 (Track.First.Data, List);
         when EAC3 =>
            Add_EAC3 (Track, Track.First.Data, List);
         when DTS =>
            Add_DTS (Track, Track.First.Data, List);
         when TrueHD =>
            --  MLPSpecificBox: format_info and the peak data rate of the major sync.
            declare
               First : constant Byte_Array := Track.First.Data;
            begin
               List.Open_Box ("dmlp", Deep);
               List.Add_BE (Field (First, 64, 32), 4);
               List.Add_BE (2 * Field (First, 145, 15), 2);
               List.Add_Zeros (4);
               List.Close_Box (Deep);
            end;
         when AMR_NB | AMR_WB =>
            --  AMRSpecificBox: vendor, version, all modes, no change of mode told, one frame in a sample.
            List.Open_Box ("damr", Deep);
            List.Add_Text ("vlib");
            List.Add ([0, (if Form.Codec = AMR_NB then 16#81# else 16#83#), 16#FF#, 0, 1]);
            List.Close_Box (Deep);
         when PCM_Audio =>
            if Name in "ipcm" | "fpcm" then
               List.Open_Box ("pcmC", 0, 0, Deep);
               List.Add_BE ((if Little then 1 else 0), 1);
               List.Add_BE (Unsigned_64 (Form.Bits), 1);
               List.Close_Box (Deep);
            elsif Little and then Name in "in24" | "in32" | "fl32" | "fl64" then
               List.Open_Box ("wave", Deep);
               Add_Box (List, "frma", Bytes_Of (Name));
               List.Open_Box ("enda", Last);
               List.Add_BE (1, 2);
               List.Close_Box (Last);
               List.Add_BE (8, 4);
               List.Add_Zeros (4);
               List.Close_Box (Deep);
            end if;
            Add_Speakers (Track, Quick_Time, List);
         when others =>
            null;
      end case;
      List.Close_Box (Mark);
   end Add_Sound_Entry;

   procedure Add_Text_Entry (Track : Stream; List : in out List_Type) is
      Setup : constant Byte_Array := Track.Form.Setup.Data;
      Mark  : Byte_Offset;
      Deep  : Byte_Offset;
      Name  : constant String := "Sans-Serif";
   begin
      List.Open_Box ("tx3g", Mark);
      List.Add_Zeros (6);
      List.Add_BE (1, 2);
      if Track.Form.Codec = Timed_Text and then Setup'Length >= 30
        and then To_String (Track.Info.Codec_Tag) = "tx3g"
      then
         List.Add (Setup);
      else
         --  TextSampleEntry (3GPP TS 26.245): centred at the bottom, no background, white letters.
         List.Add_Zeros (4);
         List.Add ([1, 16#FF#]);
         List.Add_Zeros (4);
         List.Add_Zeros (8);
         List.Add_Zeros (4);
         List.Add ([0, 1, 0, 18, 16#FF#, 16#FF#, 16#FF#, 16#FF#]);
         List.Open_Box ("ftab", Deep);
         List.Add ([0, 1, 0, 1, Name'Length]);
         List.Add_Text (Name);
         List.Close_Box (Deep);
      end if;
      List.Close_Box (Mark);
   end Add_Text_Entry;

   ---------------------------------------------------------------------------------------------------------------
   --  The movie box.

   function Scale_Base (Scale : Positive_64) return Videolib.Timestamps.Time_Base is
     (Numerator => 1, Denominator => Scale);

   --  From a track's clock to that of the movie.
   function In_Movie (Value : Tick; State : Track_State) return Unsigned_64 is
     (Unsigned_64 (Tick'Max (0, Convert (Value, Scale_Base (State.Scale), Scale_Base (Movie_Scale)))));

   --  How the track's clock counts from the start of the movie: the time of presentation that its first sample would
   --  have were it shown when it is decoded. Packets of sound come Lead later than they are heard.
   function Lead_Ticks (Track : Stream; State : Track_State) return Tick is
     (Convert (Track.Lead, Videolib.Timestamps.Nanoseconds, Scale_Base (State.Scale)));

   procedure Add_Matrix (Turn : Videolib.Frames.Orientation; List : in out List_Type) is
      use Videolib.Frames;
      One  : constant Unsigned_64 := 16#0001_0000#;
      Less : constant Unsigned_64 := 16#FFFF_0000#;
      type Four is array (1 .. 4) of Unsigned_64;
      M    : constant Four :=
        (case Turn is
            when Upright           => [One, 0, 0, One],
            when Rotate_90         => [0, One, Less, 0],
            when Rotate_180        => [Less, 0, 0, Less],
            when Rotate_270        => [0, Less, One, 0],
            when Mirror            => [Less, 0, 0, One],
            when Mirror_Rotate_90  => [0, Less, Less, 0],
            when Mirror_Rotate_180 => [One, 0, 0, Less],
            when Mirror_Rotate_270 => [0, One, One, 0]);
   begin
      List.Add_BE (M (1), 4);
      List.Add_BE (M (2), 4);
      List.Add_Zeros (4);
      List.Add_BE (M (3), 4);
      List.Add_BE (M (4), 4);
      List.Add_Zeros (12);
      List.Add_BE (16#4000_0000#, 4);
   end Add_Matrix;

   --  The tables that say where the samples are, how large, and when. Moved is how far the media data moves.
   procedure Add_Tables (State : Track_State; Fragments : Boolean; Moved : Unsigned_64; List : in out List_Type) is
      Mark    : Byte_Offset;
      Count   : Unsigned_64;
      At_Count : Byte_Offset;
      Total   : Unsigned_64 := 0;

      procedure Begin_Table (Name : String; Version : Natural := 0) is
      begin
         List.Open_Box (Name, Version, 0, Mark);
         List.Add_Zeros (4);
         At_Count := List.Length - 3;
         Count := 0;
      end Begin_Table;

      procedure End_Table is
      begin
         List.Put_BE (At_Count, Count, 4);
         List.Close_Box (Mark);
      end End_Table;

      Run      : Unsigned_64;
      Same     : Unsigned_64;
      Shifted  : Boolean := False;
      Below    : Boolean := False;
      All_Keys : Boolean := True;
      Number   : Unsigned_64;
      Wide     : Boolean := False;
   begin
      if not Fragments then
         for S of State.Samples loop
            Shifted := Shifted or else S.Shift /= 0;
            Below := Below or else S.Shift < 0;
            All_Keys := All_Keys and then S.Key;
            Total := Total + Unsigned_64 (S.Count);
         end loop;
         for C of State.Chunks loop
            Wide := Wide or else C.Offset + Moved > 16#FFFF_FFFF#;
         end loop;
      end if;
      Begin_Table ("stts");
      if not Fragments then
         Run := 0;
         Same := 0;
         for S of State.Samples loop
            if State.Frame > 0 then
               --  PCM: every frame lasts one tick; what a gap adds is at the last one.
               if S.Lasts > 1 then
                  Run := Run + Unsigned_64 (S.Count) - 1;
                  if Run > 0 then
                     List.Add_BE (Run, 4);
                     List.Add_BE (1, 4);
                     Count := Count + 1;
                  end if;
                  List.Add_BE (1, 4);
                  List.Add_BE (Unsigned_64 (S.Lasts), 4);
                  Count := Count + 1;
                  Run := 0;
               else
                  Run := Run + Unsigned_64 (S.Count);
               end if;
               Same := 1;
            elsif Run > 0 and then Unsigned_64 (S.Lasts) = Same then
               Run := Run + 1;
            else
               if Run > 0 then
                  List.Add_BE (Run, 4);
                  List.Add_BE (Same, 4);
                  Count := Count + 1;
               end if;
               Run := 1;
               Same := Unsigned_64 (S.Lasts);
            end if;
         end loop;
         if Run > 0 then
            List.Add_BE (Run, 4);
            List.Add_BE (Same, 4);
            Count := Count + 1;
         end if;
      end if;
      End_Table;
      if Shifted then
         Begin_Table ("ctts", (if Below then 1 else 0));
         Run := 0;
         Same := 0;
         for S of State.Samples loop
            if Run > 0 and then Unsigned_64 (Unsigned_32'Mod (S.Shift)) = Same then
               Run := Run + 1;
            else
               if Run > 0 then
                  List.Add_BE (Run, 4);
                  List.Add_BE (Same, 4);
                  Count := Count + 1;
               end if;
               Run := 1;
               Same := Unsigned_64 (Unsigned_32'Mod (S.Shift));
            end if;
         end loop;
         List.Add_BE (Run, 4);
         List.Add_BE (Same, 4);
         Count := Count + 1;
         End_Table;
      end if;
      if not All_Keys then
         Begin_Table ("stss");
         Number := 0;
         for S of State.Samples loop
            Number := Number + 1;
            if S.Key then
               List.Add_BE (Number, 4);
               Count := Count + 1;
            end if;
         end loop;
         End_Table;
      end if;
      Begin_Table ("stsc");
      if not Fragments then
         Same := 0;
         Number := 0;
         for C of State.Chunks loop
            Number := Number + 1;
            if Unsigned_64 (C.Count) /= Same then
               Same := Unsigned_64 (C.Count);
               List.Add_BE (Number, 4);
               List.Add_BE (Same, 4);
               List.Add_BE (1, 4);
               Count := Count + 1;
            end if;
         end loop;
      end if;
      End_Table;
      List.Open_Box ("stsz", 0, 0, Mark);
      if Fragments then
         List.Add_Zeros (8);
      elsif State.Frame > 0 then
         List.Add_BE ((if State.Packed > 1 then 1 else Unsigned_64 (State.Frame)), 4);
         List.Add_BE (Total, 4);
      else
         List.Add_BE (0, 4);
         List.Add_BE (Total, 4);
         for S of State.Samples loop
            List.Add_BE (Unsigned_64 (S.Size), 4);
         end loop;
      end if;
      List.Close_Box (Mark);
      Begin_Table ((if Wide then "co64" else "stco"));
      if not Fragments then
         for C of State.Chunks loop
            List.Add_BE (C.Offset + Moved, (if Wide then 8 else 4));
            Count := Count + 1;
         end loop;
      end if;
      End_Table;
   end Add_Tables;

   procedure Add_Track
     (Item : MP4_Muxer; Index : Positive; Fragments : Boolean; Moved : Unsigned_64; List : in out List_Type)
   is
      Track   : Stream renames Item.Tracks (Index).all;
      State   : Track_State renames Item.States (Index).all;
      V       : Videolib.Tracks.Video_Description renames Track.Info.Video;
      Kind    : constant Videolib.Tracks.Track_Kind := Track.Info.Kind;
      Picture : constant Boolean := Kind = Videolib.Tracks.Video_Track;
      Lead    : constant Tick := Lead_Ticks (Track, State);
      Begins  : constant Tick := State.First - Lead;
      Shown   : constant Tick := Tick'Max (0, State.Ends - Lead - Tick'Max (0, Begins));
      Media   : constant Tick := State.Last - State.Origin
        + (if State.Samples.Is_Empty then 0 else Tick (State.Samples.Last_Element.Lasts))
        --  With frames of a fixed size Lasts is that of the last frame only.
        + (if State.Samples.Is_Empty or else State.Frame = 0 then 0
           else Tick (State.Samples.Last_Element.Count) - 1);
      Empty   : constant Unsigned_64 := (if Begins > 0 then In_Movie (Begins, State) else 0);
      From    : constant Tick := (if Begins > 0 then State.First - State.Origin else Lead - State.Origin);
      Mark, Edits, Deep, Inner, Table, Refs : Byte_Offset;
      Width   : Unsigned_64 := 0;
      Height  : Unsigned_64 := 0;
      Name    : constant String := To_String (Track.Info.Name);
      Code    : constant String := Language_Of (Track);

      function Wide (Value : Unsigned_64) return Boolean is (Value > 16#FFFF_FFFF#);

      Lasting : constant Unsigned_64 := (if Fragments then 0 else Empty + In_Movie (Shown, State));
   begin
      if Picture then
         Width := Unsigned_64 (V.Coded_Width) * 65_536;
         Height := Unsigned_64 (V.Coded_Height) * 65_536;
         if V.Aspect_Known then
            Width := Width * Unsigned_64 (V.Sample_Aspect.Numerator) / Unsigned_64 (V.Sample_Aspect.Denominator);
         end if;
      elsif Kind = Videolib.Tracks.Subtitle_Track then
         Width := Unsigned_64 (Track.Info.Subtitle.Width) * 65_536;
         Height := Unsigned_64 (Track.Info.Subtitle.Height) * 65_536;
      end if;
      List.Open_Box ("trak", Mark);
      List.Open_Box ("tkhd", (if Wide (Lasting) then 1 else 0), (if Track.Info.Enabled then 7 else 6), Deep);
      List.Add_Zeros (if Wide (Lasting) then 16 else 8);
      List.Add_BE (Unsigned_64 (Index), 4);
      List.Add_Zeros (4);
      List.Add_BE (Lasting, (if Wide (Lasting) then 8 else 4));
      List.Add_Zeros (8);
      List.Add_Zeros (2);
      List.Add_BE ((if Picture then 0 elsif Kind = Videolib.Tracks.Audio_Track then 1 else 2), 2);
      List.Add_BE ((if Kind = Videolib.Tracks.Audio_Track then 16#0100# else 0), 2);
      List.Add_Zeros (2);
      Add_Matrix ((if Picture then V.Display else Videolib.Frames.Upright), List);
      List.Add_BE (Width, 4);
      List.Add_BE (Height, 4);
      List.Close_Box (Deep);

      if Empty > 0 or else From /= 0
        or else (not Fragments and then Kind = Videolib.Tracks.Audio_Track
                 and then State.Ends < State.Last + State.Lasts)
      then
         List.Open_Box ("edts", Edits);
         List.Open_Box ("elst", 1, 0, Deep);
         List.Add_BE ((if Empty > 0 then 2 else 1), 4);
         if Empty > 0 then
            List.Add_BE (Empty, 8);
            List.Add_BE (Unsigned_64'Last, 8);
            List.Add_BE (16#0001_0000#, 4);
         end if;
         List.Add_BE ((if Fragments then 0 else In_Movie (Shown, State)), 8);
         List.Add_BE (Unsigned_64 (Tick'Max (From, 0)), 8);
         List.Add_BE (16#0001_0000#, 4);
         List.Close_Box (Deep);
         List.Close_Box (Edits);
      end if;

      List.Open_Box ("mdia", Edits);
      declare
         Long : constant Boolean := not Fragments and then Wide (Unsigned_64 (Media));
      begin
         List.Open_Box ("mdhd", (if Long then 1 else 0), 0, Deep);
         List.Add_Zeros (if Long then 16 else 8);
         List.Add_BE (Unsigned_64 (State.Scale), 4);
         List.Add_BE ((if Fragments then 0 else Unsigned_64 (Media)), (if Long then 8 else 4));
         List.Add_BE
           (Unsigned_64 (Character'Pos (Code (Code'First)) - 16#60#) * 1_024
            + Unsigned_64 (Character'Pos (Code (Code'First + 1)) - 16#60#) * 32
            + Unsigned_64 (Character'Pos (Code (Code'First + 2)) - 16#60#), 2);
         List.Add_Zeros (2);
         List.Close_Box (Deep);
      end;
      List.Open_Box ("hdlr", 0, 0, Deep);
      if Item.Quick_Time then
         List.Add_Text ("mhlr");
      else
         List.Add_Zeros (4);
      end if;
      List.Add_Text (if Picture then "vide" elsif Kind = Videolib.Tracks.Audio_Track then "soun" else "sbtl");
      List.Add_Zeros (12);
      declare
         Shown_Name : constant String :=
           (if Name /= "" then Name (Name'First .. Integer'Min (Name'Last, Name'First + 254))
            elsif Picture then "Video" elsif Kind = Videolib.Tracks.Audio_Track then "Sound" else "Subtitles");
      begin
         if Item.Quick_Time then
            List.Add_BE (Shown_Name'Length, 1);
            List.Add_Text (Shown_Name);
         else
            List.Add_Text (Shown_Name);
            List.Add_Zeros (1);
         end if;
      end;
      List.Close_Box (Deep);

      List.Open_Box ("minf", Deep);
      if Picture then
         List.Open_Box ("vmhd", 0, 1, Inner);
         List.Add_Zeros (8);
      elsif Kind = Videolib.Tracks.Audio_Track then
         List.Open_Box ("smhd", 0, 0, Inner);
         List.Add_Zeros (4);
      else
         List.Open_Box ("nmhd", 0, 0, Inner);
      end if;
      List.Close_Box (Inner);
      List.Open_Box ("dinf", Inner);
      List.Open_Box ("dref", 0, 0, Refs);
      List.Add_BE (1, 4);
      List.Open_Box ("url ", 0, 1, Table);
      List.Close_Box (Table);
      List.Close_Box (Refs);
      List.Close_Box (Inner);
      List.Open_Box ("stbl", Inner);
      List.Open_Box ("stsd", 0, 0, Table);
      List.Add_BE (1, 4);
      if Picture then
         Add_Picture_Entry (Track, Item.Quick_Time, List);
      elsif Kind = Videolib.Tracks.Audio_Track then
         Add_Sound_Entry (Track, Item.Quick_Time, List);
      else
         Add_Text_Entry (Track, List);
      end if;
      List.Close_Box (Table);
      Add_Tables (State, Fragments, Moved, List);
      List.Close_Box (Inner);
      List.Close_Box (Deep);
      List.Close_Box (Edits);
      List.Close_Box (Mark);
   end Add_Track;

   --  The title, tags and chapters.
   procedure Add_Words (About : Movie; List : in out List_Type) is
      Mark, Deep, Inner, Last, Data : Byte_Offset;

      procedure Add_Value (Text : String) is
      begin
         List.Open_Box ("data", Data);
         List.Add_BE (1, 4);
         List.Add_Zeros (4);
         List.Add_Text (Text);
         List.Close_Box (Data);
      end Add_Value;

      procedure Add_Fact (Name, Value : String) is
         Upper : constant String := Ada.Characters.Handling.To_Upper (Name);
         Sign  : constant Character := Character'Val (16#A9#);
         Known : constant String :=
           (if Upper = "TITLE" then Sign & "nam" elsif Upper = "ARTIST" then Sign & "ART"
            elsif Upper = "ALBUM" then Sign & "alb" elsif Upper = "COMMENT" then Sign & "cmt"
            elsif Upper in "DATE" | "DATE_RELEASED" then Sign & "day" elsif Upper = "GENRE" then Sign & "gen"
            elsif Upper = "COMPOSER" then Sign & "wrt" elsif Upper = "ENCODER" then Sign & "too"
            elsif Upper = "COPYRIGHT" then "cprt" elsif Upper = "DESCRIPTION" then "desc" else "");
      begin
         if Known /= "" then
            List.Open_Box (Known, Last);
         else
            List.Open_Box ("----", Last);
            List.Open_Box ("mean", 0, 0, Data);
            List.Add_Text ("com.apple.iTunes");
            List.Close_Box (Data);
            List.Open_Box ("name", 0, 0, Data);
            List.Add_Text (Name);
            List.Close_Box (Data);
         end if;
         Add_Value (Value);
         List.Close_Box (Last);
      end Add_Fact;

      Count : constant Natural := Natural'Min (Natural (About.Chapters.Length), 255);
   begin
      if About.Title = Null_Unbounded_String and then About.Tags.Is_Empty and then Count = 0 then
         return;
      end if;
      List.Open_Box ("udta", Mark);
      if About.Title /= Null_Unbounded_String or else not About.Tags.Is_Empty then
         List.Open_Box ("meta", 0, 0, Deep);
         List.Open_Box ("hdlr", 0, 0, Inner);
         List.Add_Zeros (4);
         List.Add_Text ("mdirappl");
         List.Add_Zeros (9);
         List.Close_Box (Inner);
         List.Open_Box ("ilst", Inner);
         if About.Title /= Null_Unbounded_String then
            Add_Fact ("TITLE", To_String (About.Title));
         end if;
         for T of About.Tags loop
            if T.Track = No_Track
              and then not (About.Title /= Null_Unbounded_String
                            and then Ada.Characters.Handling.To_Upper (To_String (T.Name)) = "TITLE")
            then
               Add_Fact (To_String (T.Name), To_String (T.Value));
            end if;
         end loop;
         List.Close_Box (Inner);
         List.Close_Box (Deep);
      end if;
      if Count > 0 then
         --  Nero's list: times in units of 100 ns.
         List.Open_Box ("chpl", 1, 0, Deep);
         List.Add_Zeros (4);
         List.Add_BE (Unsigned_64 (Count), 1);
         for K in 1 .. Count loop
            declare
               Text : constant String := To_String (About.Chapters (K).Title);
               Size : constant Natural := Natural'Min (Text'Length, 255);
            begin
               List.Add_BE (Unsigned_64 (Tick'Max (About.Chapters (K).Start.Value, 0)) / 100, 8);
               List.Add_BE (Unsigned_64 (Size), 1);
               List.Add_Text (Text (Text'First .. Text'First + Size - 1));
            end;
         end loop;
         List.Close_Box (Deep);
      end if;
      List.Close_Box (Mark);
   end Add_Words;

   procedure Add_Movie (Item : MP4_Muxer; Fragments : Boolean; Moved : Unsigned_64; List : in out List_Type) is
      Mark, Deep, Inner : Byte_Offset;
      Longest           : Unsigned_64 := 0;
   begin
      if not Fragments then
         for K in 1 .. Item.States.Last_Index loop
            Longest := Unsigned_64'Max
              (Longest, In_Movie (Item.States (K).Ends - Lead_Ticks (Item.Tracks (K).all, Item.States (K).all),
                                  Item.States (K).all));
         end loop;
      end if;
      List.Open_Box ("moov", Mark);
      declare
         Long : constant Boolean := Longest > 16#FFFF_FFFF#;
      begin
         List.Open_Box ("mvhd", (if Long then 1 else 0), 0, Deep);
         List.Add_Zeros (if Long then 16 else 8);
         List.Add_BE (Movie_Scale, 4);
         List.Add_BE (Longest, (if Long then 8 else 4));
         List.Add_BE (16#0001_0000#, 4);
         List.Add_BE (16#0100#, 2);
         List.Add_Zeros (10);
         Add_Matrix (Videolib.Frames.Upright, List);
         List.Add_Zeros (24);
         List.Add_BE (Unsigned_64 (Item.Tracks.Length) + 1, 4);
         List.Close_Box (Deep);
      end;
      for K in 1 .. Item.Tracks.Last_Index loop
         Add_Track (Item, K, Fragments, Moved, List);
      end loop;
      if Fragments then
         List.Open_Box ("mvex", Deep);
         for K in 1 .. Item.Tracks.Last_Index loop
            List.Open_Box ("trex", 0, 0, Inner);
            List.Add_BE (Unsigned_64 (K), 4);
            List.Add_BE (1, 4);
            List.Add_Zeros (12);
            List.Close_Box (Inner);
         end loop;
         List.Close_Box (Deep);
      end if;
      Add_Words (Item.About, List);
      List.Close_Box (Mark);
   end Add_Movie;

   ---------------------------------------------------------------------------------------------------------------

   --  The clock of a track: the one its packets are timed with, or one that suits it.
   function Scale_Of (Track : Stream) return Natural_64 is
      Base  : constant Videolib.Timestamps.Time_Base := Track.Info.Time_Base;
      Rate  : constant Natural_64 := Track.Info.Audio.Sample_Rate;
      Sound : constant Boolean := Track.Info.Kind = Videolib.Tracks.Audio_Track;
   begin
      if Sound and then Rate > 0
        and then (Track.Form.Codec = PCM_Audio or else Rate > 65_535
                  or else Natural_64 (Base.Denominator) mod Rate /= 0)
      then
         return Rate;
      elsif Track.Form.Codec = Opus then
         return 48_000;
      elsif Base.Denominator in 10 .. 1_000_000 and then (Base.Denominator /= 1_000 or else not Sound) then
         return (if Base.Denominator = 1_000 then 90_000 else Natural_64 (Base.Denominator));
      elsif Sound then
         return (if Rate > 0 then Rate else 48_000);
      end if;
      return 90_000;
   end Scale_Of;

   overriding procedure Start
     (Item   : in out MP4_Muxer;
      Target : in out Videolib.Outputs.Output;
      About  : Movie;
      Tracks : Stream_Vectors.Vector;
      Status : out Status_Code)
   is
      List : List_Type;
      Mark : Byte_Offset;
      S    : State_Access;
   begin
      Item.About := About;
      Item.Tracks := Tracks;
      for Old of Item.States loop
         Free (Old);
      end loop;
      Item.States.Clear;
      Item.Current := 0;
      Item.Sequence := 0;
      Item.Empty := True;
      Item.Has_Picture := (for some T of Tracks => T.Info.Kind = Videolib.Tracks.Video_Track);
      for T of Tracks loop
         S := new Track_State;
         S.Scale := Positive_64 (Scale_Of (T.all));
         S.Frame := (if T.Form.Codec = PCM_Audio then T.Form.Bits / 8 * Natural'Max (T.Info.Audio.Channels, 1)
                     elsif T.Form.Codec = ADPCM then Block_Bytes (T.all) else 0);
         S.Packed := (if T.Form.Codec = ADPCM then Block_Samples (T.all) else 1);
         if T.Info.Kind /= Videolib.Tracks.Subtitle_Track then
            S.First := Convert (T.First_PTS + T.Skipped, Videolib.Timestamps.Nanoseconds, Scale_Base (S.Scale));
            S.Origin := Convert (T.First_DTS, Videolib.Timestamps.Nanoseconds, Scale_Base (S.Scale));
         end if;
         Item.States.Append (S);
      end loop;
      if About.Layout /= Fragments and then not Videolib.Outputs.Can_Rewrite (Target) then
         Status := Not_Seekable;
         return;
      elsif About.Layout = Index_First and then not Videolib.Outputs.Can_Insert (Target) then
         Status := Not_Seekable;
         return;
      end if;
      List.Open_Box ("ftyp", Mark);
      if Item.Quick_Time then
         List.Add_Text ("qt  ");
         List.Add_BE (512, 4);
         List.Add_Text ("qt  ");
      else
         List.Add_Text ("isom");
         List.Add_BE (512, 4);
         List.Add_Text ("isomiso2");
         if About.Layout = Fragments then
            List.Add_Text ("iso6");
         end if;
         if (for some T of Tracks => T.Form.Codec = AVC) then
            List.Add_Text ("avc1");
         end if;
         List.Add_Text ("mp41");
      end if;
      List.Close_Box (Mark);
      if About.Layout = Fragments then
         Add_Movie (Item, True, 0, List);
      else
         --  The media data's box has a size of eight bytes, told at the end.
         Item.Media_At := Videolib.Outputs.Size (Target) + Byte_Count (List.Length);
         List.Add_BE (1, 4);
         List.Add_Text ("mdat");
         List.Add_BE (16, 8);
      end if;
      Send (Target, List, Status);
   end Start;

   --  Write the fragment under way.
   procedure Flush (Item : in out MP4_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code) is
      List              : List_Type;
      Mark, Deep, Inner : Byte_Offset;
      Offsets           : array (1 .. Item.States.Last_Index) of Byte_Offset := [others => 0];
      Total             : Byte_Offset := 0;
      Place             : Byte_Offset;
      Count             : Unsigned_64;
   begin
      Status := Ok;
      if Item.Empty then
         return;
      end if;
      Item.Empty := True;
      Item.Sequence := Item.Sequence + 1;
      List.Open_Box ("moof", Mark);
      List.Open_Box ("mfhd", 0, 0, Deep);
      List.Add_BE (Item.Sequence, 4);
      List.Close_Box (Deep);
      for K in 1 .. Item.States.Last_Index loop
         declare
            S : Track_State renames Item.States (K).all;
         begin
            if not S.Samples.Is_Empty then
               Count := 0;
               for P of S.Samples loop
                  Count := Count + Unsigned_64 (P.Count);
               end loop;
               List.Open_Box ("traf", Deep);
               --  Offsets count from the fragment's own box.
               List.Open_Box ("tfhd", 0, 16#02_0000# + (if S.Frame > 0 then 16#18# else 0), Inner);
               List.Add_BE (Unsigned_64 (K), 4);
               if S.Frame > 0 then
                  List.Add_BE (1, 4);
                  List.Add_BE (Unsigned_64 (S.Frame), 4);
               end if;
               List.Close_Box (Inner);
               List.Open_Box ("tfdt", 1, 0, Inner);
               List.Add_BE (Unsigned_64 (Tick'Max (S.Base - S.Origin, 0)), 8);
               List.Close_Box (Inner);
               List.Open_Box ("trun", 1, (if S.Frame > 0 then 1 else 16#F01#), Inner);
               List.Add_BE (Count, 4);
               Offsets (K) := List.Length + 1;
               List.Add_Zeros (4);
               if S.Frame = 0 then
                  for P of S.Samples loop
                     List.Add_BE (Unsigned_64 (P.Lasts), 4);
                     List.Add_BE (Unsigned_64 (P.Size), 4);
                     List.Add_BE ((if P.Key then 16#0200_0000# else 16#0101_0000#), 4);
                     List.Add_BE (Unsigned_64 (Unsigned_32'Mod (P.Shift)), 4);
                  end loop;
               end if;
               List.Close_Box (Inner);
               List.Close_Box (Deep);
            end if;
         end;
      end loop;
      List.Close_Box (Mark);
      Place := List.Length + 8;
      for K in Offsets'Range loop
         if Offsets (K) > 0 then
            List.Put_BE (Offsets (K), Unsigned_64 (Place + Total), 4);
            Total := Total + Item.States (K).Data.Length;
         end if;
      end loop;
      List.Add_BE (Unsigned_64 (Total) + 8, 4);
      List.Add_Text ("mdat");
      Send (Target, List, Status);
      for S of Item.States loop
         if Status = Ok and then S.Data.Length > 0 then
            Send (Target, S.Data, Status);
         end if;
         S.Data.Clear;
         S.Samples.Clear;
      end loop;
   end Flush;

   --  Settle how long the last sample of a track lasts: until the next, which is decoded at Next, or as long as it is
   --  shown when Next is not after it.
   procedure Settle (S : in out Track_State; Next : Tick) is
      Lasts : Tick;
   begin
      if S.Samples.Is_Empty then
         return;
      end if;
      declare
         Last : Sample := S.Samples.Last_Element;
      begin
         if S.Frame > 0 then
            --  The last of its frames lasts longer when a gap follows.
            Lasts := (if Next > S.Last then Next - S.Last - Tick (Last.Count) + 1 else 1);
         else
            Lasts := (if Next > S.Last then Next - S.Last elsif S.Lasts > 0 then S.Lasts
                      elsif S.Samples.Last_Index > 1
                      then Tick (S.Samples (S.Samples.Last_Index - 1).Lasts) else 1);
         end if;
         Last.Lasts := Unsigned_32 (Tick'Min (Tick'Max (Lasts, 1), 2 ** 31));
         S.Samples.Replace_Element (S.Samples.Last_Index, Last);
      end;
   end Settle;

   overriding procedure Put
     (Item   : in out MP4_Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      Track   : Stream renames Item.Tracks (Index).all;
      S       : Track_State renames Item.States (Index).all;
      Info    : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      Kind    : constant Videolib.Tracks.Track_Kind := Track.Info.Kind;
      Base    : constant Videolib.Timestamps.Time_Base := Scale_Base (S.Scale);
      Pieces  : constant Boolean := Item.About.Layout = Fragments;
      Shown   : Tick := Convert (Info.PTS.Value, Info.Time_Base, Base);
      Decoded : Tick := Convert (Info.DTS.Value, Info.Time_Base, Base);
      Lasts   : Tick :=
        (if Kind = Videolib.Tracks.Audio_Track and then Info.Discard_Padding > 0
         then Convert (Heard (Track, Info) + Info.Discard_Padding, Videolib.Timestamps.Nanoseconds, Base)
         elsif Info.Duration.Known then Convert (Info.Duration.Value, Info.Time_Base, Base)
         elsif Kind = Videolib.Tracks.Audio_Track and then Track.Info.Audio.Sample_Rate > 0
         then Convert (Tick (Packet_Samples (Track)),
                       Videolib.Timestamps.Make (1, Positive_64 (Track.Info.Audio.Sample_Rate)), Base)
         else 0);
      Changed : List_Type;

      procedure Store (Data : Byte_Array) is
      begin
         case Track.Form.Codec is
            when AVC =>
               Stream_Forms.With_Lengths (Track.Form, Data, Changed, Status);
            when Raw_Video =>
               Add_RGB (Track, Data, Red_First => True, Alignment => 2, Bottom_Up => False, Result => Changed,
                        Status => Status);
            when PCM_Audio =>
               Add_PCM (Track, Data, Track.Form.Big_Endian, Track.Form.Samples = Stream_Forms.Unsigned, Changed);
            when ProRes =>
               if Data'Length < 8 or else Data (Data'First + 4) /= Character'Pos ('i')
                 or else Data (Data'First + 5) /= Character'Pos ('c')
               then
                  --  Matroska leaves the size and name of the frame out.
                  Changed.Add_BE (Data'Length + 8, 4);
                  Changed.Add_Text ("icpf");
               end if;
               Changed.Add (Data);
            when Timed_Text | Text_UTF8 =>
               if Track.Form.Codec = Timed_Text and then To_String (Track.Info.Codec_Tag) = "tx3g" then
                  Changed.Add (Data);
               else
                  declare
                     Text : constant Byte_Array := Text_Of (Track, Data);
                     Size : constant Byte_Offset := Byte_Offset'Min (Text'Length, 65_535);
                  begin
                     Changed.Add_BE (Unsigned_64 (Size), 2);
                     Changed.Add (Text (Text'First .. Text'First + Size - 1));
                  end;
               end if;
            when others =>
               Changed.Add (Data);
         end case;
      end Store;

      --  Add a sample, whose bytes are in Changed.
      procedure Add_Sample (At_Time, Shift, Length : Tick; Count : Unsigned_32) is
         Here : constant Unsigned_64 := Unsigned_64 (Videolib.Outputs.Size (Target));
      begin
         if S.Samples.Is_Empty then
            S.Base := At_Time;
         end if;
         S.Last := At_Time;
         S.Lasts := Length;
         S.Samples.Append
           (Sample'(Size  => Unsigned_32 (Changed.Length),
                    Lasts => Unsigned_32 (Tick'Min (Tick'Max (Length, 1), 2 ** 31)),
                    Shift => Integer_32 (Tick'Max (Tick'Min (Shift, 2 ** 31 - 1), -(2 ** 31))),
                    Count => Count,
                    Key   => Info.Keyframe or else Info.Random_Access or else Kind /= Videolib.Tracks.Video_Track));
         if Pieces then
            S.Data.Add_List (Changed);
         else
            if Item.Current = Index
              and then (S.Frame = 0
                        or else Unsigned_64 (S.Chunks.Last_Element.Count) * Unsigned_64 (S.Frame) < Most_Chunk)
            then
               S.Chunks (S.Chunks.Last_Index).Count := S.Chunks (S.Chunks.Last_Index).Count + Count;
            else
               S.Chunks.Append (Chunk'(Offset => Here, Count => Count));
               Item.Current := Index;
            end if;
            Send (Target, Changed, Status);
         end if;
      end Add_Sample;
   begin
      Status := Ok;
      Videolib.Packets.Read_Payload (Packet, Store'Access);
      if Status /= Ok then
         return;
      elsif Changed.Length > 2 ** 31 then
         Status := Over_Limit;
         return;
      end if;

      if Pieces and then not Item.Empty then
         declare
            Now : constant Tick := Nanoseconds (Info.DTS.Value, Info.Time_Base);
            Sum : Byte_Offset := 0;
         begin
            for T of Item.States loop
               Sum := Sum + T.Data.Length;
            end loop;
            if Sum > Most_Bytes or else Now - Item.Began >= Most_Time
              or else (Now - Item.Began >= Least_Time
                       and then (not Item.Has_Picture
                                 or else (Kind = Videolib.Tracks.Video_Track and then Info.Random_Access)))
            then
               if S.Frame = 0 and then Kind /= Videolib.Tracks.Subtitle_Track then
                  Settle (S, Decoded);
               end if;
               Flush (Item, Target, Status);
               if Status /= Ok then
                  return;
               end if;
            end if;
         end;
      end if;
      if Item.Empty then
         Item.Empty := False;
         Item.Began := Nanoseconds (Info.DTS.Value, Info.Time_Base);
      end if;

      if Kind = Videolib.Tracks.Subtitle_Track then
         --  Text samples follow each other without a gap: an empty one stands for the time without text.
         Shown := Tick'Max (Shown, 0);
         declare
            Until_Then : constant Tick := (if S.Started then S.Last + Tick'Max (S.Lasts, 1) else 0);
            Text       : constant Byte_Array := Changed.Data;
         begin
            Shown := Tick'Max (Shown, (if S.Started then S.Last + 1 else 0));
            if Shown > Until_Then then
               Settle (S, Until_Then);
               Changed.Clear;
               Changed.Add_Zeros (2);
               Add_Sample (Until_Then, 0, Shown - Until_Then, 1);
               Changed.Clear;
               Changed.Add (Text);
            else
               Settle (S, Shown);
            end if;
            if Status = Ok then
               Add_Sample (Shown, 0, Lasts, 1);
            end if;
         end;
         S.Started := True;
         S.Ends := Tick'Max (S.Ends, Shown + Lasts);
         return;
      end if;

      if S.Frame > 0 then
         if S.Packed > 1 and then Changed.Length mod Byte_Offset (S.Frame) /= 0 then
            --  Every block has its full size.
            Changed.Add_Zeros (Natural (Byte_Offset (S.Frame) - Changed.Length mod Byte_Offset (S.Frame)));
         end if;
         Lasts := Tick (Changed.Length) / Tick (S.Frame) * Tick (S.Packed);
         if Lasts = 0 then
            return;
         end if;
      end if;
      if S.Started and then Kind = Videolib.Tracks.Audio_Track then
         --  Times in milliseconds are rounded: sound that follows without a gap goes on where the last ended.
         if abs (Decoded - (S.Last + S.Lasts)) <= Tick (S.Scale) / 500 + 1 and then S.Lasts > 0 then
            Decoded := S.Last + S.Lasts;
         end if;
         Decoded := Tick'Max (Decoded, S.Last + (if S.Frame > 0 then S.Lasts else 1));
         Shown := Decoded;
      elsif S.Started then
         Decoded := Tick'Max (Decoded, S.Last + 1);
      end if;
      if Pieces and then S.Frame > 0 and then not S.Samples.Is_Empty and then Decoded > S.Last + S.Lasts then
         --  Frames of a fixed size have no durations in a fragment: after a gap another one begins, with its own time.
         Flush (Item, Target, Status);
         if Status /= Ok then
            return;
         end if;
         Item.Empty := False;
         Item.Began := Nanoseconds (Info.DTS.Value, Info.Time_Base);
      end if;
      if not S.Started then
         S.Started := True;
         S.Origin := (if Pieces then Tick'Min (S.Origin, Decoded) else Decoded);
         --  Where a packet says that its beginning is not heard, the edit list begins after that.
         S.First :=
           (if Pieces then S.First
            else Shown + Convert (Tick'Max (0, -Info.Discard_Padding), Videolib.Timestamps.Nanoseconds, Base));
         S.Ends := Shown;
      end if;
      Settle (S, Decoded);
      Add_Sample (Decoded, Shown - Decoded, Lasts, (if S.Frame > 0 then Unsigned_32 (Lasts) else 1));
      if not Pieces and then Kind = Videolib.Tracks.Video_Track then
         S.First := Tick'Min (S.First, Shown);
      end if;
      --  The edit list ends before what is to be discarded.
      S.Ends := Tick'Max
        (S.Ends,
         (if Kind = Videolib.Tracks.Audio_Track and then Info.Discard_Padding > 0
          then Shown + Lasts - Convert (Info.Discard_Padding, Videolib.Timestamps.Nanoseconds, Base)
          else Shown + Tick'Max (Lasts, 1)));
   end Put;

   overriding procedure Finish
     (Item : in out MP4_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code)
   is
      List : List_Type;
      Size : List_Type;
   begin
      for S of Item.States loop
         Settle (S.all, S.Last);
      end loop;
      if Item.About.Layout = Fragments then
         Flush (Item, Target, Status);
      else
         Size.Add_BE (Unsigned_64 (Videolib.Outputs.Size (Target) - Item.Media_At), 8);
         Videolib.Outputs.Rewrite (Target, Item.Media_At + 8, Size.Data, Status);
         if Status = Ok then
            Add_Movie (Item, False, 0, List);
            if Item.About.Layout = Index_Last then
               Send (Target, List, Status);
            else
               --  The tables say where the data is once they stand before it. Longer offsets make them longer.
               declare
                  Before : Byte_Offset := 0;
               begin
                  while Before /= List.Length loop
                     Before := List.Length;
                     List.Clear;
                     Add_Movie (Item, False, Unsigned_64 (Before), List);
                  end loop;
               end;
               Videolib.Outputs.Insert (Target, Item.Media_At, List.Data, Status);
            end if;
         end if;
      end if;
      for S of Item.States loop
         Free (S);
      end loop;
      Item.States.Clear;
   end Finish;

end Videolib.Internal.Muxing.MP4;
