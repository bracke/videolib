with Ada.Containers;
with Ada.Strings.Unbounded;
with Videolib.Capabilities;
with Videolib.Colour;
with Videolib.Diagnostics;
with Videolib.Formats;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Readers.Testing;
with Videolib.Sources;
with Videolib.Thumbnails;
with Videolib.Tracks;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;
with Videolib_Fixtures.AVI;
with Videolib_Fixtures.Matroska;
with Videolib_Fixtures.Matroska_Set;
with Imagelib;

package body Videolib.Testing.Test_Recognition is

   use Videolib.Testing.Support;
   use type Ada.Containers.Count_Type;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Streams.Stream_Element_Offset;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("Recognition and refusals"));

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

   subtype FourCC is String (1 .. 4);
   type Tag_List is array (Positive range <>) of FourCC;
   type Depth_List is array (Positive range <>) of Positive;

   function Bytes (Text : String) return Byte_Array is
     [for I in 1 .. Byte_Offset (Text'Length) => Character'Pos (Text (Text'First + Integer (I) - 1))];

   function Zeros (Count : Byte_Offset) return Byte_Array is ([1 .. Count => 0]);

   procedure Signatures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Expect (Data : Byte_Array; Kind : Container_Kind; Status : Status_Code; Text : String) is
         Got_Kind   : Container_Kind;
         Got_Status : Status_Code;
      begin
         Videolib.Formats.Detect (Data, Got_Kind, Got_Status);
         Check_Status (Got_Status, Status, Text);
         Check (Got_Kind = Kind, Text & ": " & Container_Image (Got_Kind));
      end Expect;

      ASF_Header : constant Byte_Array (1 .. 16) :=
        [16#30#, 16#26#, 16#B2#, 16#75#, 16#8E#, 16#66#, 16#CF#, 16#11#,
         16#A6#, 16#D9#, 16#00#, 16#AA#, 16#00#, 16#62#, 16#CE#, 16#6C#];
      Packets    : Byte_Array (1 .. 377) := [others => 0];
      Partition  : constant Byte_Array (1 .. 16) :=
        [16#06#, 16#0E#, 16#2B#, 16#34#, 2, 5, 1, 1, 16#0D#, 1, 2, 1, 1, 2, 4, 0];
   begin
      Expect (Bytes ("OggS") & Zeros (1), Ogg, Ok, "Ogg page");
      Expect (Bytes ("OggS"), Unknown_Container, Need_Input, "Ogg without its version");
      Expect (Bytes ("OggS") & [1 => 1], Unknown_Container, Unknown_Format, "Ogg version 1");
      Expect (ASF_Header, ASF, Ok, "ASF header object");
      Expect (ASF_Header (1 .. 15), Unknown_Container, Need_Input, "ASF cut short");
      Expect (Partition, MXF, Ok, "MXF header partition");
      Expect (Zeros (100) & Partition, MXF, Ok, "MXF after a run-in");
      Expect (Partition (1 .. 2), Unknown_Container, Need_Input, "MXF cut short");
      Expect (Zeros (100) & Partition (1 .. 15), Unknown_Container, Need_Input, "MXF after a run-in, cut short");
      Expect (Partition (1 .. 13) & [3, 4, 0], Unknown_Container, Unknown_Format, "a body partition is no start");
      Expect ([0, 0, 1], Unknown_Container, Need_Input, "a start code cut short");
      Expect ([0, 0, 1, 16#BA#, 16#44#] & Zeros (8) & [1 => 16#F8#] & [0, 0, 1, 16#BB#], MPEG_PS, Ok,
              "MPEG program stream");
      Packets (1) := 16#47#;
      Packets (189) := 16#47#;
      Expect (Packets, Unknown_Container, Unknown_Format, "two of three transport packets");
      Packets (377) := 16#47#;
      Expect (Packets, MPEG_TS, Ok, "MPEG transport stream");
      Expect (Packets (1 .. 376), Unknown_Container, Need_Input, "transport stream cut short");
      Expect ([0, 0, 0, 16] & Bytes ("free") & Zeros (8) & [0, 0, 0, 99] & Bytes ("moov"), QuickTime, Ok,
              "movie after a free atom");
      Expect ([0, 0, 0, 16] & Bytes ("wide") & Zeros (8), Unknown_Container, Need_Input, "nothing after the atom");
      Expect ([0, 0, 0, 8] & Bytes ("free") & [0, 0, 0, 8] & Bytes ("abcd"), Unknown_Container, Unknown_Format,
              "foreign atom");
      Expect ([0, 0, 0, 0] & Bytes ("free"), Unknown_Container, Unknown_Format, "free atom to the end");
      Expect ([0, 0, 32, 0] & Bytes ("free"), Unknown_Container, Unknown_Format, "atom beyond the window");
      Expect ([1 .. 0 => 0], Unknown_Container, Need_Input, "nothing");
   end Signatures;

   procedure Extensions (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Expect (Extension : String; Kind : Container_Kind) is
      begin
         Check (Videolib.Formats.Extension_Hint (Extension) = Kind, Extension & " is " & Container_Image (Kind));
      end Expect;

      Info   : Videolib.Metadata.Media_Info;
      Status : Status_Code;
   begin
      Expect (".Y4M", Y4M);
      Expect ("ivf", IVF);
      Expect (".avi", AVI);
      Expect ("GIF", GIF);
      Expect ("mkv", Matroska);
      Expect ("mka", Matroska);
      Expect ("webm", WebM);
      Expect ("mp4", MP4);
      Expect (".m4v", MP4);
      Expect ("mov", QuickTime);
      Expect ("ogv", Ogg);
      Expect ("m2ts", MPEG_TS);
      Expect ("vob", MPEG_PS);
      Expect ("wmv", ASF);
      Expect ("mxf", MXF);
      Expect ("", Unknown_Container);
      Expect (".txt", Unknown_Container);
      Videolib.Formats.Probe_File ("fixtures/interop/avi_bgr24_32x24.avi", Info, Status);
      Check_Status (Status, Ok, "probe a file");
      Check (Info.Container = AVI and then Info.Tracks.Length = 1, "the probed file is described");
      Videolib.Formats.Probe_File ("fixtures/interop/no such file.avi", Info, Status);
      Check_Status (Status, Unreadable, "probe a missing file");
      Check (Info.Container = Unknown_Container and then Info.Tracks.Is_Empty, "nothing is described");
   end Extensions;

   procedure Supported_Types (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Ada.Strings.Unbounded;
      use type Videolib.Capabilities.Support_Level;
      use type Videolib.Formats.Name_List;

      function "+" (Text : String) return Unbounded_String renames To_Unbounded_String;

      --  The names of files and media types whose pictures need the formats with patents.
      function Here (Name : Unbounded_String) return Boolean is
        (Build_Options.Patented
         or else To_String (Name) not in "h264" | "264" | "avc" | "vc1" | "rcv" | "video/h264" | "video/vc1");

      function Of_Build (Names : Videolib.Formats.Name_List) return Videolib.Formats.Name_List is
        ([for N of Names when Here (N) => N]);

      Extensions : constant Videolib.Formats.Name_List := Videolib.Formats.Supported_Extensions;
      Types      : constant Videolib.Formats.Name_List := Videolib.Formats.Supported_Media_Types;
      Covered    : array (Container_Kind) of Boolean := [others => False];
   begin
      Check (Extensions = Of_Build
                          ([+"y4m", +"ivf", +"avi", +"gif", +"mkv", +"mk3d", +"webm", +"mp4", +"m4v", +"3gp", +"3g2",
                           +"mov", +"qt", +"ogg", +"ogv", +"flv", +"f4v", +"ts",
                           +"m2ts", +"mts", +"m2t", +"trp", +"tp", +"tod", +"mpg", +"mpeg",
                           +"vob", +"m2p", +"h264", +"264", +"avc", +"m1v", +"m2v", +"mpv",
                           +"vc1", +"rcv", +"evo", +"wmv", +"asf", +"mxf"]),
             "the supported extensions");
      Check (Types = Of_Build
                     ([+"video/x-msvideo", +"video/vnd.avi", +"image/gif", +"video/matroska", +"video/x-matroska",
                      +"video/webm", +"video/mp4", +"video/x-m4v", +"video/3gpp",
                      +"video/3gpp2", +"video/quicktime", +"video/mp2t", +"video/mpeg", +"video/mp2p",
                      +"video/h264", +"video/ogg", +"video/x-flv", +"video/x-f4v",
                      +"video/x-ms-wmv", +"video/x-ms-asf", +"video/vc1",
                      +"application/mxf"]), "the supported media types");
      for E of Extensions loop
         Check (Videolib.Formats.Is_Supported_Extension (To_String (E)), To_String (E) & " is supported");
         Covered (Videolib.Formats.Extension_Hint (To_String (E))) := True;
      end loop;
      --  Both directions: every readable container has an extension, and no other container has one.
      for Kind in Container_Kind loop
         Check (Covered (Kind) = (Videolib.Capabilities.Container_Support (Kind) = Videolib.Capabilities.Verified),
                Container_Image (Kind) & " agrees with the capability table");
      end loop;
      Check (Videolib.Formats.Is_Supported_Extension (".MKV"), "a dot and upper case");
      for E of Videolib.Formats.Name_List'[+"mka", +"m4a", +"mks", +"oga", +"wma", +"mod",
                                           +"txt", +"", +".", +"mp", +"mp4 ", +"..mp4"]
      loop
         Check (not Videolib.Formats.Is_Supported_Extension (To_String (E)), To_String (E) & " is not supported");
      end loop;
   end Supported_Types;

   procedure AVI_Tags (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib_Fixtures.AVI;

      function First_Track (S : Stream) return Videolib.Tracks.Track_Info is
         Chunks : Chunk_Vectors.Vector;
         Item   : Chunk;
         R      : Videolib.Readers.Reader;
         Status : Status_Code;
      begin
         Item.Data := From (Zeros (16));
         Chunks.Append (Item);
         Videolib.Readers.Testing.Accept_Any_Tracks (R);
         Videolib.Readers.Open_Memory
           (R, Build_Bytes ([1 => S], Chunks, (others => <>)), Videolib.Readers.Default_Options, Defaults, Status);
         Check_Status (Status, Ok, "AVI with " & S.Compression & S.Format_Tag'Image);
         Check (Videolib.Readers.Inspect (R).Tracks.Length = 1, "one track");
         return Videolib.Readers.Inspect (R).Tracks.First_Element;
      end First_Track;

      procedure Video (Tag : String; Codec : Codec_Id) is
         Got : constant Videolib.Tracks.Track_Info := First_Track ((Compression => Tag, others => <>));
      begin
         Check (Got.Codec = Codec, Tag & " is " & Codec_Image (Got.Codec));
         Check (Ada.Strings.Unbounded.To_String (Got.Codec_Tag) = Tag, Tag & " is kept as the codec tag");
         if Codec = AVC and then Build_Options.Patented then
            Check (Got.Support = Ok, Tag & " is supported in this build");
         elsif Codec in AVC | HEVC | AV1 | Other_Video then
            Check (Got.Support /= Ok, Tag & " is not advertised as supported");
         end if;
      end Video;

      procedure Audio (Tag : Natural; Codec : Codec_Id) is
         Got : constant Videolib.Tracks.Track_Info :=
           First_Track ((Kind => Audio, Format_Tag => Tag, others => <>));
      begin
         Check (Got.Codec = Codec, "format tag" & Tag'Image & " is " & Codec_Image (Got.Codec));
      end Audio;
   begin
      for Tag of Tag_List'["H264", "x264", "avc1", "DAVC"] loop
         Video (Tag, AVC);
      end loop;
      for Tag of Tag_List'["XVID", "DivX", "DX50", "FMP4", "mp4v"] loop
         Video (Tag, MPEG4_Part2);
      end loop;
      for Tag of Tag_List'["HEVC", "H265", "hev1"] loop
         Video (Tag, HEVC);
      end loop;
      Video ("VP80", VP8);
      Video ("VP90", VP9);
      Video ("FFV1", FFV1);
      Video ("MPG1", MPEG1_Video);
      Video ("mpg2", MPEG2_Video);
      for Tag of Tag_List'["MPEG", "MPG2", "PIM2", "hdv3", "mx5p", "xd5b", "xdvc", "m2v1", "AVmp"] loop
         Video (Tag, MPEG2_Video);
      end loop;
      for Tag of Tag_List'["PIM1", "mp1v", "m1v "] loop
         Video (Tag, MPEG1_Video);
      end loop;
      Video ("hdvx", Other_Video);
      Video ("mx6p", Other_Video);
      Video ("AV01", AV1);
      Video ("ZZZZ", Other_Video);
      Audio (16#0050#, MP2);
      Audio (16#0055#, MP3);
      Audio (16#0038#, AMR_NB);
      Audio (16#0057#, AMR_NB);
      Audio (16#0058#, AMR_WB);
      Audio (16#00FF#, AAC);
      Audio (16#2000#, AC3);
      Audio (16#2001#, DTS);
      Audio (16#F1AC#, FLAC);
      Audio (16#A109#, Speex);
      Audio (16#674F#, Vorbis);
      Audio (16#1234#, Other_Audio);
      for Bits of Depth_List'[1, 4, 8, 16] loop
         declare
            Got : constant Videolib.Tracks.Track_Info :=
              First_Track ((RGB => True, Bit_Count => Bits, others => <>));
         begin
            Check (Got.Codec = Raw_Video, "BI_RGB is raw video");
            Check_Status (Got.Support, Unsupported_Feature, "BI_RGB with" & Bits'Image & " bits");
         end;
      end loop;
   end AVI_Tags;

   --  Media without a playable video track do not open, in any way of opening them.
   procedure Unplayable_Media (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib_Fixtures.AVI;
      use type Videolib.Playback.Playback_State;
      use type Videolib.Readers.Reader_State;

      function File (Streams : Stream_Array) return Byte_Array is
         Chunks : Chunk_Vectors.Vector;
         Item   : Chunk;
      begin
         Item.Data := From (Zeros (16));
         Chunks.Append (Item);
         return Build_Bytes (Streams, Chunks, (others => <>));
      end File;

      Scratch : constant String := Scratch_Path ("unplayable.bin");

      procedure Refused (Data : Byte_Array; Want : Status_Code; Label : String) is
         Input  : aliased Videolib.Sources.Source;
         R      : Videolib.Readers.Reader;
         P      : Videolib.Playback.Session;
         Info   : Videolib.Metadata.Media_Info;
         Image  : Imagelib.Image;
         Report : Videolib.Thumbnails.Thumbnail_Report;
         S      : Status_Code;
         Live   : Byte_Count;
         Peak   : Byte_Count;
         Pick   : Videolib.Readers.Reader_Options := Videolib.Readers.Default_Options;

         procedure Is_Closed (Way : String) is
         begin
            Check_Status (S, Want, Label & ": " & Way);
            Check (Videolib.Readers.State (R) = Videolib.Readers.Closed
                   and then Videolib.Readers.Inspect (R).Tracks.Is_Empty, Label & ": closed after " & Way);
            Check (Videolib.Diagnostics.Contains (Videolib.Readers.Diagnostics (R),
                                                  Videolib.Diagnostics.Generic_Unsupported),
                   Label & ": the reason is recorded after " & Way);
            Videolib.Readers.Accounting (R, Live, Peak);
            Check (Live = 0, Label & ": nothing held after " & Way);
         end Is_Closed;
      begin
         Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Defaults, S);
         Is_Closed ("Open_Memory");
         Pick.Tracks.Append (1);
         Videolib.Readers.Open_Memory (R, Data, Pick, Defaults, S);
         Is_Closed ("naming a track");
         Write_File (Scratch, Data);
         Videolib.Readers.Open_File (R, Scratch, Videolib.Readers.Default_Options, Defaults, S);
         Is_Closed ("Open_File");
         Videolib.Sources.Open_Memory (Input, Data, Defaults, S);
         Videolib.Readers.Open (R, Input, Videolib.Readers.Default_Options, Defaults, S);
         Is_Closed ("Open");
         Videolib.Sources.Close (Input, S);
         Check_Status (S, Ok, Label & ": the borrowed source was given back");
         Videolib.Formats.Probe_Memory (Data, Info, S);
         Check (S = Want and then Info.Tracks.Is_Empty, Label & ": Probe_Memory");
         Videolib.Formats.Probe_File (Scratch, Info, S);
         Check (S = Want and then Info.Tracks.Is_Empty, Label & ": Probe_File");
         Videolib.Playback.Open_Memory (P, Data, S);
         Check (S = Want and then Videolib.Playback.State (P) = Videolib.Playback.Closed, Label & ": Playback");
         Videolib.Thumbnails.Extract_Memory (Data, (others => <>), Image, Report, S);
         Check (S = Want and then Image.Pixels.Is_Empty, Label & ": Thumbnails");
      end Refused;

      R : Videolib.Readers.Reader;
      S : Status_Code;
   begin
      Refused (File ([1 => (Compression => "HEVC", others => <>)]), Unsupported_Codec, "HEVC");
      Refused (File ([(Compression => "HEVC", others => <>), (Kind => Audio, others => <>)]), Unsupported_Codec,
               "HEVC with playable sound");
      Refused (File ([1 => (Kind => Audio, others => <>)]), Unsupported_Codec, "sound only");
      Refused (File ([1 => (RGB => True, Bit_Count => 8, others => <>)]), Unsupported_Feature, "8-bit RGB");
      declare
         use Videolib_Fixtures.Matroska;
      begin
         Refused
           (Videolib_Fixtures.To_Array
              (Videolib_Fixtures.Matroska_Set.Wrap
                 ("matroska", Videolib_Fixtures.Matroska_Set.Basic_Info
                     & Videolib_Fixtures.Matroska_Set.Basic_Tracks
                         (Element (Encodings_Id, Element (Encoding_Id, UInt (Encoding_Type_Id, 1)
                                                          & Element (Encryption_Id, UInt (16#47E1#, 5))))))),
            Protected_Content, "encrypted");
      end;
      --  One playable video track is enough; the default selection takes it and the others are described.
      Videolib.Readers.Open_Memory
        (R, File ([(Compression => "HEVC", others => <>), (others => <>),
                   (Kind => Audio, Format_Tag => 16#1234#, others => <>)]),
         Videolib.Readers.Default_Options, Defaults, S);
      Check_Status (S, Ok, "a playable track beside HEVC");
      declare
         Info : constant Videolib.Metadata.Media_Info := Videolib.Readers.Inspect (R);
      begin
         Check (Info.Tracks.Length = 3 and then Info.Tracks (1).Support = Unsupported_Codec
                and then Videolib.Readers.Selected_Video (R) = Info.Tracks (2).Id,
                "the playable track is selected, the other described");
      end;
   end Unplayable_Media;

   procedure Colour_Codes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Colour;

      --  ITU-T H.273 code points 0 up.
      Matrices : constant array (Natural range <>) of Matrix_Coefficients :=
        [0 => Identity_Matrix, 1 => BT709_Matrix, 2 => Unknown_Matrix, 3 => Other_Matrix, 4 => FCC_Matrix,
         5 => BT470BG_Matrix, 6 => BT601_Matrix, 7 => SMPTE240M_Matrix, 8 => YCgCo_Matrix,
         9 => BT2020_NCL_Matrix, 10 => BT2020_CL_Matrix, 11 => Other_Matrix];
      Primary : constant array (Natural range <>) of Colour_Primaries :=
        [1 => BT709_Primaries, 2 => Unknown_Primaries, 3 => Other_Primaries, 4 => BT470M_Primaries,
         5 => BT470BG_Primaries, 6 => SMPTE170M_Primaries, 7 => SMPTE240M_Primaries, 8 => Film_Primaries,
         9 => BT2020_Primaries, 10 => XYZ_Primaries, 11 => DCI_P3_Primaries, 12 => Display_P3_Primaries];
      Transfers : constant array (Natural range <>) of Transfer_Characteristics :=
        [1 => BT709_Transfer, 2 => Unknown_Transfer, 3 => Other_Transfer, 4 => Gamma22_Transfer,
         5 => Gamma28_Transfer, 6 => SMPTE170M_Transfer, 7 => SMPTE240M_Transfer, 8 => Linear_Transfer,
         9 | 10 => Log_Transfer, 11 => IEC61966_2_4_Transfer, 12 => BT1361_Transfer, 13 => SRGB_Transfer,
         14 | 15 => BT2020_Transfer, 16 => PQ_Transfer, 17 => SMPTE428_Transfer, 18 => HLG_Transfer];
      Locations : constant array (Natural range <>) of Chroma_Location :=
        [0 => Left_Location, 1 => Center_Location, 2 => Top_Left_Location, 3 => Top_Location,
         4 => Bottom_Left_Location, 5 => Bottom_Location, 6 => Unknown_Location];
   begin
      for Code in Matrices'Range loop
         Check (Matrix_From_Code (Code) = Matrices (Code), "matrix code" & Code'Image);
      end loop;
      for Code in Primary'Range loop
         Check (Primaries_From_Code (Code) = Primary (Code), "primaries code" & Code'Image);
      end loop;
      Check (Primaries_From_Code (22) = EBU3213_Primaries, "primaries code 22");
      for Code in Transfers'Range loop
         Check (Transfer_From_Code (Code) = Transfers (Code), "transfer code" & Code'Image);
      end loop;
      for Code in Locations'Range loop
         Check (Location_From_Code (Code) = Locations (Code), "chroma location code" & Code'Image);
      end loop;
   end Colour_Codes;

   procedure Colour_Merge (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Colour;
      Codec     : constant Colour_Description :=
        (Full_Range, BT709_Matrix, BT709_Primaries, BT709_Transfer, Left_Location, others => From_Codec);
      Container : constant Colour_Description :=
        (Limited_Range, BT601_Matrix, SMPTE170M_Primaries, SMPTE170M_Transfer, Center_Location,
         others => From_Container);
      Notes     : Videolib.Diagnostics.Diagnostic_List;
   begin
      Check (Merge (Codec, Unspecified, Notes) = Codec and then Notes.Count = 0, "the codec alone");
      Check (Merge (Unspecified, Container, Notes) = Container and then Notes.Count = 0, "the container alone");
      Check (Merge (Codec, Container, Notes) = Codec, "the codec wins");
      Check_Equal (Long_Long_Integer (Notes.Count), 4, "range, matrix, primaries and transfer conflicts");
      for I in 1 .. Notes.Count loop
         Check (Videolib.Diagnostics."=" (Notes.Items (I).Code, Videolib.Diagnostics.Colour_Conflict),
                "a conflict is reported as one");
      end loop;
   end Colour_Merge;

   procedure Conversions (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Colour;

      function Describe (Matrix : Matrix_Coefficients) return Colour_Description is
        ((Sample_Range => Full_Range, Matrix => Matrix, others => <>));

      --  Full-range 8-bit input, where a matrix is R = Y + 2 (1 - Kr) Cr and so on without scaling.
      procedure Expect (Matrix : Matrix_Coefficients; Y, Cb, Cr : Natural; R, G, B : Byte) is
         C          : Conversion;
         Status     : Status_Code;
         R1, G1, B1 : Byte;
      begin
         Prepare (Describe (Matrix), 8, False, C, Status);
         Check_Status (Status, Ok, Matrix'Image);
         To_RGB (C, Y, Cb, Cr, R1, G1, B1);
         Check (R1 = R and then G1 = G and then B1 = B,
                Matrix'Image & " gives" & R1'Image & G1'Image & B1'Image);
         Check (Is_Identity (C) = (Matrix = Identity_Matrix), Matrix'Image & " identity");
      end Expect;

      procedure Refuse (Item : Colour_Description; Depth : Positive; Want : Status_Code; Text : String) is
         C      : Conversion;
         Status : Status_Code;
      begin
         Prepare (Item, Depth, False, C, Status);
         Check_Status (Status, Want, Text);
      end Refuse;
   begin
      --  Planes G, B, R.
      Expect (Identity_Matrix, 10, 20, 30, R => 30, G => 10, B => 20);
      --  Cg = 10, Co = 20: R = Y - Cg + Co, G = Y + Cg, B = Y - Cg - Co.
      Expect (YCgCo_Matrix, 100, 138, 148, R => 110, G => 110, B => 70);
      --  Cr = 50: R = 100 + 100 (1 - Kr); G = 100 - 100 Kr (1 - Kr) / Kg.
      Expect (FCC_Matrix, 100, 128, 178, R => 170, G => 64, B => 100);
      Expect (SMPTE240M_Matrix, 100, 128, 178, R => 179, G => 76, B => 100);
      Expect (BT2020_NCL_Matrix, 100, 128, 178, R => 174, G => 71, B => 100);
      for Depth of Depth_List'[1, 7, 17, 100] loop
         Refuse (Describe (BT709_Matrix), Depth, Invalid_Argument, "depth" & Depth'Image);
      end loop;
      Refuse (Describe (BT2020_CL_Matrix), 10, Unsupported_Feature, "constant luminance");
      Refuse (Describe (Unknown_Matrix), 8, Unsupported_Feature, "unresolved matrix");
      Refuse ((Describe (BT2020_NCL_Matrix) with delta Transfer => PQ_Transfer), 10, Unsupported_Feature,
              "HDR that was not allowed");
   end Conversions;

   --  An adapter that claims more bytes than the buffer holds.
   type Lying_Adapter is limited new Videolib.Sources.Source_Adapter with null record;

   overriding procedure Read
     (Adapter : in out Lying_Adapter;
      Offset  : Byte_Count;
      Buffer  : out Byte_Array;
      Last    : out Byte_Offset;
      Status  : out Status_Code)
   is
      pragma Unreferenced (Adapter, Offset);
   begin
      Buffer := [others => 0];
      Last := Buffer'Last + 1;
      Status := Ok;
   end Read;

   procedure Source_States (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Sources;
      File_Name  : constant String := "fixtures/interop/avi_bgr24_32x24.avi";
      Small      : constant Videolib.Limits.Limit_Set := (Defaults with delta Max_Session_Memory => 1_024);
      S          : Source;
      Lying      : aliased Lying_Adapter;
      Status     : Status_Code;
      Buffer     : Byte_Array (1 .. 4);
      Last       : Byte_Offset;
      Live, Peak : Byte_Count;
   begin
      Check (Kind (S) = No_Source and then not Can_Seek (S), "nothing is open");
      Read_At (S, 0, Buffer, Last, Status);
      Check_Status (Status, Invalid_State, "reading a closed source");
      Set_Position (S, 0, Status);
      Check_Status (Status, Invalid_State, "positioning a closed source");
      Open_File (S, File_Name, Small, Status);
      Check_Status (Status, Over_Limit, "a file without memory for its window");
      Check (Kind (S) = No_Source, "it stays closed");
      Open_Adapter (S, Lying'Access, (others => <>), Small, Status);
      Check_Status (Status, Over_Limit, "an adapter without memory for its window");

      Open_File (S, File_Name, Defaults, Status);
      Check_Status (Status, Ok, "file opened");
      Check (Kind (S) = File_Source, "a file");
      Open_File (S, File_Name, Defaults, Status);
      Check_Status (Status, Invalid_State, "file opened twice");
      Open_Memory (S, Buffer, Defaults, Status);
      Check_Status (Status, Invalid_State, "memory over an open file");
      Open_Adapter (S, Lying'Access, (others => <>), Defaults, Status);
      Check_Status (Status, Invalid_State, "adapter over an open file");
      Read_Sequential (S, Buffer, Last, Status);
      Check_Status (Status, Ok, "first bytes");
      Check (Buffer = Bytes ("RIFF") and then Position (S) = 4 and then Fetch_Calls (S) = 1, "read in order");
      Read_At (S, 8, Buffer (1 .. 0), Last, Status);
      Check (Status = Ok and then Last = 0, "an empty read");
      Set_Position (S, 8, Status);
      Check_Status (Status, Ok, "position");
      Read_Sequential (S, Buffer, Last, Status);
      Check (Status = Ok and then Buffer = Bytes ("AVI ") and then Position (S) = 12, "read at the position");
      Accounting (S, Live, Peak);
      Check (Live > 0 and then Peak >= Live, "the window is charged");
      Acquire (S);
      Check_Equal (Long_Long_Integer (Leases (S)), 1, "leased");
      Close (S, Status);
      Check_Status (Status, Invalid_State, "closing a leased source");
      Release (S);
      begin
         Release (S);
         Check (False, "a lease released twice raises");
      exception
         when Program_Error => null;
      end;
      Close (S, Status);
      Check_Status (Status, Ok, "closed");

      Open_Adapter (S, Lying'Access, (Seekable => True, others => <>), Defaults, Status);
      Check_Status (Status, Ok, "adapter opened");
      Read_At (S, 0, Buffer, Last, Status);
      Check_Status (Status, Io_Error, "an impossible count");
      Check (Last = 0, "no byte is delivered");
      Close (S, Status);
   end Source_States;

   --  A forward-only source reads on to a distant offset and cannot go back beyond its window.
   procedure Forward_Only (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Sources;
      Input  : aliased Chunked_Adapter (200_000);
      S      : Source;
      Status : Status_Code;
      Buffer : Byte_Array (1 .. 4);
      Last   : Byte_Offset;

      procedure Open (Fail_At : Natural) is
      begin
         Input.Calls := 0;
         Input.Position := 0;
         Input.Fail_At_Call := Fail_At;
         Open_Adapter (S, Input'Access, (others => <>), Defaults, Status);
         Check_Status (Status, Ok, "adapter opened");
      end Open;
   begin
      for I in Input.Data'Range loop
         Input.Data (I) := Byte ((I / 251 + I) mod 256);
      end loop;
      Input.Chunk := 1_000;
      Open (Fail_At => 0);
      Read_Exact_At (S, 0, Buffer, Status);
      Check (Status = Ok and then Buffer = Input.Data (1 .. 4), "the first bytes");
      Read_Exact_At (S, 150_000, Buffer, Status);
      Check (Status = Ok and then Buffer = Input.Data (150_001 .. 150_004), "bytes far ahead");
      Read_At (S, 0, Buffer, Last, Status);
      Check_Status (Status, Not_Seekable, "back to the start");
      Set_Position (S, 150_000, Status);
      Check_Status (Status, Ok, "a position ahead");
      Set_Position (S, 0, Status);
      Check_Status (Status, Not_Seekable, "a position behind the window");
      Check (Position (S) = 150_000, "the position is unchanged");
      Read_Exact_At (S, 900_000, Buffer, Status);
      Check_Status (Status, Truncated, "beyond the end");
      Close (S, Status);

      Open (Fail_At => 20);
      Read_Exact_At (S, 150_000, Buffer, Status);
      Check_Status (Status, Io_Error, "a failure on the way");
      Close (S, Status);
   end Forward_Only;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Signatures'Access, "M1-04 container signatures and near misses");
      Register_Routine (T, Extensions'Access, "M1-04 extension hints and probing by path");
      Register_Routine (T, Supported_Types'Access, "M1-04 supported extensions and media types");
      Register_Routine (T, Source_States'Access, "M1-02 source states, positions, leases and impossible counts");
      Register_Routine (T, Forward_Only'Access, "M1-02 forward-only sources skip ahead and never go back");
      Register_Routine (T, AVI_Tags'Access, "M4-01 AVI codec tags and unsupported DIB depths");
      Register_Routine (T, Unplayable_Media'Access, "M4-01 media without a playable video track do not open");
      Register_Routine (T, Colour_Codes'Access, "M8-01 colour code points");
      Register_Routine (T, Colour_Merge'Access, "M8-01 codec colour wins over the container's");
      Register_Routine (T, Conversions'Access, "M8-01 identity, YCgCo, FCC, 240M and 2020 conversions and refusals");
   end Register_Tests;

end Videolib.Testing.Test_Recognition;
