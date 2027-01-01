with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Interfaces;
with Videolib.Capabilities;
with Videolib.Colour;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib.Readers.Testing;
with Videolib.Sources;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.Matroska;
with Videolib_Fixtures.Matroska_Set;

package body Videolib.Testing.Test_Matroska is

   use Videolib.Testing.Support;
   use Videolib_Fixtures.Matroska;
   use Videolib_Fixtures.Matroska_Set;
   use Ada.Strings.Unbounded;
   use type Ada.Containers.Count_Type;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_64;
   use type Videolib.Capabilities.Support_Level;
   use type Videolib.Colour.Matrix_Coefficients;
   use type Videolib.Colour.Colour_Range;
   use type Videolib.Pixel_Formats.Pixel_Format;
   use type Videolib.Pixel_Formats.Plane_Number;
   use type Videolib.Tracks.Track_Kind;
   use type Videolib.Timestamps.Timestamp;
   use type Videolib.Timestamps.Time_Base;
   use type Videolib.Tracks.Scan_Type;
   use type Ada.Streams.Stream_Element_Array;

   subtype Builder is Videolib_Fixtures.Builder;

   package Packet_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Packets.Packet, Videolib.Packets."=");
   subtype Packet_List is Packet_Vectors.Vector;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M6 EBML, Matroska and WebM"));

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
   Ms       : constant := 1_000_000;

   function Has (List : Videolib.Diagnostics.Diagnostic_List; Code : Videolib.Diagnostics.Diagnostic_Code)
      return Boolean renames Videolib.Diagnostics.Contains;

   --  The diagnostic codes of a reader, for failure messages.
   function Codes (R : Videolib.Readers.Reader) return String is
      L : constant Videolib.Diagnostics.Diagnostic_List := Videolib.Readers.Diagnostics (R);
      T : Unbounded_String;
   begin
      for I in 1 .. L.Count loop
         Append (T, " " & L.Items (I).Code'Image);
      end loop;
      return To_String (T);
   end Codes;

   function Bytes (B : Builder) return Byte_Array is (Videolib_Fixtures.To_Array (B));

   --  Options selecting tracks 1 to Count.
   function All_Tracks (Count : Positive) return Videolib.Readers.Reader_Options is
      O : Videolib.Readers.Reader_Options := Videolib.Readers.Default_Options;
   begin
      for K in 1 .. Count loop
         O.Tracks.Append (Track_Id (K));
      end loop;
      return O;
   end All_Tracks;

   --  Read every packet; Status is the final status.
   procedure Drain
     (R       : in out Videolib.Readers.Reader;
      Packets : out Packet_List;
      Status  : out Status_Code)
   is
      P : Videolib.Packets.Packet;
   begin
      Packets.Clear;
      loop
         Videolib.Readers.Next_Packet (R, P, Status);
         exit when Status /= Ok;
         Packets.Append (P);
      end loop;
   end Drain;

   --  Compare packets with the expected list.
   procedure Check_Packets (Got : Packet_List; Want : Expected_Vectors.Vector; Label : String) is
   begin
      Check_Equal (Long_Long_Integer (Got.Length), Long_Long_Integer (Want.Length), Label & ": packet count");
      for K in 1 .. Natural'Min (Natural (Got.Length), Natural (Want.Length)) loop
         declare
            I : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Got (K));
            E : constant Expected_Packet := Want (K);
            L : constant String := Label & ": packet" & K'Image;
         begin
            Check (Natural (I.Track) = E.Track, L & " track");
            Check (Videolib.Packets.Payload (Got (K)) = Bytes (E.Data), L & " payload");
            Check (I.PTS.Known and then Long_Long_Integer (I.PTS.Value) = E.PTS,
                   L & " pts" & (if I.PTS.Known then I.PTS.Value'Image else " unknown") & " want" & E.PTS'Image);
            if E.Duration < 0 then
               Check (not I.Duration.Known, L & " duration unknown");
            else
               Check (I.Duration.Known and then Long_Long_Integer (I.Duration.Value) = E.Duration, L & " duration");
            end if;
            Check (I.Keyframe = E.Key, L & " key flag");
            Check (I.Discardable = E.Discardable, L & " discardable flag");
            Check (I.Time_Base = Videolib.Timestamps.Nanoseconds, L & " nanosecond base");
         end;
      end loop;
   end Check_Packets;

   --  Open bytes with options and bounds.
   procedure Open
     (R       : in out Videolib.Readers.Reader;
      Data    : Byte_Array;
      Status  : out Status_Code;
      Options : Videolib.Readers.Reader_Options := Videolib.Readers.Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Defaults) is
   begin
      Videolib.Readers.Close (R);
      Videolib.Readers.Testing.Accept_Any_Tracks (R);
      Videolib.Readers.Open_Memory (R, Data, Options, Bounds, Status);
   end Open;

   function Track (R : Videolib.Readers.Reader; Id : Positive) return Videolib.Tracks.Track_Info is
      Found : Boolean;
   begin
      return Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (R), Track_Id (Id), Found);
   end Track;

   --  A Cluster at timestamp Time holding Blocks.
   function Cluster (Time : Natural; Blocks : Builder) return Builder is
     (Element (Cluster_Id, UInt (Timestamp_Id, U64 (Time)) & Blocks));

   --  A one-track file around Segment children after Info and Tracks.
   function Simple_File (Rest : Builder; Extra : Builder := (others => <>); Codec : String := "V_UNCOMPRESSED";
                         Doc : String := "matroska") return Byte_Array is
     (Bytes (Wrap (Doc, Basic_Info & Basic_Tracks (Extra, Codec) & Rest)));

   function Picture (Frame : Natural) return Builder renames Raw_Picture;

   ----------------------------------------------------------------------------------------------------------
   --  M6-01
   ----------------------------------------------------------------------------------------------------------

   procedure Structure (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      R    : Videolib.Readers.Reader;
      S    : Status_Code;
      Info : Videolib.Metadata.Media_Info;
   begin
      Open (R, Bytes (Raw_Laced.File), S);
      Check_Status (S, Ok, "open the raw fixture");
      Info := Videolib.Readers.Inspect (R);
      Check (Info.Container = Matroska, "Matroska container");
      Check (To_String (Info.Brand) = "matroska", "DocType reported");
      Check (Info.Seekable, "seekable from memory");
      Check (To_String (Info.Title) = "videolib fixture", "title");
      Check (Info.Duration.Known and then Info.Duration.Value = 200 * Ms, "duration from Info");
      Check_Equal (Long_Long_Integer (Info.Tracks.Length), 4, "four tracks");
      declare
         V : constant Videolib.Tracks.Track_Info := Track (R, 1);
         A : constant Videolib.Tracks.Track_Info := Track (R, 2);
         Sub : constant Videolib.Tracks.Track_Info := Track (R, 3);
         H264 : constant Videolib.Tracks.Track_Info := Track (R, 4);
      begin
         Check (V.Kind = Videolib.Tracks.Video_Track and then V.Codec = Raw_Video and then V.Support = Ok, "raw video");
         Check (V.Container_Number = 1 and then To_String (V.Codec_Tag) = "V_UNCOMPRESSED", "track number and CodecID");
         Check (V.Video.Coded_Width = Raw_Width and then V.Video.Coded_Height = Raw_Height, "pixel size");
         Check (V.Video.Format_Known and then V.Video.Native_Format = Videolib.Pixel_Formats.YUV420_8, "I420");
         Check (V.Video.Aspect_Known and then V.Video.Sample_Aspect.Numerator = 2
                and then V.Video.Sample_Aspect.Denominator = 1, "2:1 samples from the display size");
         Check (V.Video.Rate_Known and then V.Video.Frame_Rate.Numerator = 25
                and then V.Video.Frame_Rate.Denominator = 1, "25 fps from DefaultDuration");
         Check (V.Video.Colour.Matrix = Videolib.Colour.BT709_Matrix and then V.Video.Colour.Sample_Range
                = Videolib.Colour.Limited_Range, "colour from the Colour element");
         Check (V.Video.Scan = Videolib.Tracks.Progressive, "progressive");
         Check (To_String (V.Name) = "picture" and then To_String (V.Language) = "und", "name and language");
         Check (V.Default, "default flag defaults to set");
         Check (A.Kind = Videolib.Tracks.Audio_Track and then A.Codec = PCM_Audio and then A.Support = Ok, "PCM audio");
         Check (A.Audio.Sample_Rate = 8_000 and then A.Audio.Channels = 1 and then A.Audio.Bits_Per_Sample = 16,
                "audio description");
         Check (not A.Default, "FlagDefault 0");
         Check (Sub.Kind = Videolib.Tracks.Subtitle_Track and then Sub.Codec = Text_UTF8 and then Sub.Support = Ok
                and then Sub.Subtitle.Text and then Sub.Forced and then To_String (Sub.Language) = "dan",
                "text subtitle");
         Check (H264.Codec = AVC
                and then H264.Support = (if Build_Options.Patented then Ok else Unsupported_Codec)
                and then H264.Codec_Private.Length = 7,
                "AVC mapped with its CodecPrivate, claimed only when built in");
      end;
      Check_Equal (Long_Long_Integer (Info.Tags.Length), 2, "two tags (the nested SimpleTag is not reported)");
      if Info.Tags.Length = 2 then
         Check (Info.Tags (1).Track = No_Track and then To_String (Info.Tags (1).Name) = "ENCODER", "file tag");
         Check (Info.Tags (2).Track = 1 and then To_String (Info.Tags (2).Value) = "raw picture", "track tag");
      end if;
      Check_Equal (Long_Long_Integer (Info.Chapters.Length), 2, "two chapters");
      if Info.Chapters.Length = 2 then
         Check (Info.Chapters (2).Start.Value = 100 * Ms and then To_String (Info.Chapters (2).Title) = "Second"
                and then not Info.Chapters (2).Finish.Known, "chapter times and title");
         Check (Info.Chapters (1).Finish.Known and then Info.Chapters (1).Finish.Value = 100 * Ms, "chapter end");
      end if;
      Check_Equal (Long_Long_Integer (Info.Attachments.Length), 1, "one attachment");
      if Info.Attachments.Length = 1 then
         Check (To_String (Info.Attachments (1).Name) = "notes.txt"
                and then To_String (Info.Attachments (1).Media_Type) = "text/plain"
                and then Info.Attachments (1).Size = 5, "attachment described, not extracted");
      end if;

      --  Unknown-size Segment and Clusters, each Cluster ended by the next or by a Segment-level element.
      declare
         R2      : Videolib.Readers.Reader;
         Packets : Packet_List;
      begin
         Open (R2, Bytes (MJPEG_Unknown_Sizes.File), S);
         Check_Status (S, Ok, "unknown sizes: open");
         Drain (R2, Packets, S);
         Check_Status (S, End_Of_Stream, "unknown sizes: end");
         Check_Packets (Packets, MJPEG_Unknown_Sizes.Packets, "unknown sizes");
      end;
   end Structure;

   procedure Hostile_Structure (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Expect_Open
        (Data : Byte_Array; Want : Status_Code; Code : Videolib.Diagnostics.Diagnostic_Code; Label : String;
         Bounds : Videolib.Limits.Limit_Set := Defaults)
      is
         R : Videolib.Readers.Reader;
         S : Status_Code;
      begin
         Open (R, Data, S, Bounds => Bounds);
         Check_Status (S, Want, Label);
         Check (Has (Videolib.Readers.Diagnostics (R), Code), Label & ": diagnosed");
      end Expect_Open;

      procedure Expect_Read
        (Data : Byte_Array; Want : Status_Code; Code : Videolib.Diagnostics.Diagnostic_Code; Label : String)
      is
         R       : Videolib.Readers.Reader;
         S       : Status_Code;
         Packets : Packet_List;
      begin
         Open (R, Data, S);
         Check_Status (S, Ok, Label & ": open");
         Drain (R, Packets, S);
         Check_Status (S, Want, Label);
         Check (Has (Videolib.Readers.Diagnostics (R), Code), Label & ": diagnosed");
      end Expect_Read;

      Base   : constant Builder := Basic_Info & Basic_Tracks;
      Nested : Builder := UInt (Pixel_Width_Id, 8);
   begin
      --  Durations that are a NaN (8 bytes) or an infinity (4 bytes) are ignored with a warning (found by
      --  fuzz_video: the value was refused only after an invalid assignment).
      for Bits of Videolib_Fixtures.Matroska.Frame_Vectors."&"
                    (From (Byte_Array'[16#7F#, 16#F8#, 0, 0, 0, 0, 0, 1]), From (Byte_Array'[16#FF#, 16#80#, 0, 0]))
      loop
         declare
            R : Videolib.Readers.Reader;
            S : Status_Code;
         begin
            Open (R, Bytes (Wrap ("matroska", Element (Info_Id, UInt (Scale_Id, Ms) & Element (Duration_Id, Bits))
                                  & Basic_Tracks)), S);
            Check_Status (S, Ok, "non-finite duration: open");
            Check (not Videolib.Readers.Inspect (R).Duration.Known, "non-finite duration ignored");
            Check (Has (Videolib.Readers.Diagnostics (R), Videolib.Diagnostics.Ebml_Bad_Size), "non-finite noted");
         end;
      end loop;
      --  A finite Duration whose scaled value overflows Long_Float is ignored (found by fuzz_video --vp9: the
      --  product was computed before the range check).
      declare
         R : Videolib.Readers.Reader;
         S : Status_Code;
      begin
         Open (R, Bytes (Wrap ("matroska", Element (Info_Id, UInt (Scale_Id, 1_000_000_000_000)
                                                     & Float_64 (Duration_Id, Long_Float'Last / 4.0))
                               & Basic_Tracks)), S);
         Check_Status (S, Ok, "overflowing duration: open");
         Check (not Videolib.Readers.Inspect (R).Duration.Known, "overflowing duration ignored");
      end;
      Expect_Open (Bytes (Wrap ("matroska", From (Byte_Array'[0, 16#81#, 0]) & Base)), Malformed,
                   Videolib.Diagnostics.Ebml_Bad_Vint, "zero ID byte");
      Expect_Open (Bytes (Wrap ("matroska", Id_Bytes (Info_Id) & From (Byte_Array'[0, 0]) & Base)), Malformed,
                   Videolib.Diagnostics.Ebml_Bad_Vint, "zero size byte");
      Expect_Open (Bytes (Wrap ("matroska", Element (Info_Id, Declared (Scale_Id, 100, From ("x"))) & Base)),
                   Malformed, Videolib.Diagnostics.Ebml_Bad_Size, "child beyond its parent");
      Expect_Open (Bytes (Wrap ("matroska", Unknown_Size (Info_Id, UInt (Scale_Id, Ms)) & Basic_Tracks)), Malformed,
                   Videolib.Diagnostics.Ebml_Unknown_Size_Not_Allowed, "unknown-size Info");
      Expect_Open (Bytes (Wrap ("matroska", Basic_Info
                                & Element (Tracks_Id, Unknown_Size (Track_Entry_Id, UInt (Track_Number_Id, 1))))),
                   Malformed, Videolib.Diagnostics.Ebml_Unknown_Size_Not_Allowed, "unknown-size TrackEntry");
      Expect_Open (Bytes (Wrap ("matroska", Basic_Info & Cluster (0, Simple (1, 0, Picture (0))))), Malformed,
                   Videolib.Diagnostics.Mkv_Missing_Tracks, "no Tracks");
      Expect_Open (Bytes (Header ("matroska", Read_Version => 2) & Element (Segment_Id, Base)), Unsupported_Feature,
                   Videolib.Diagnostics.Ebml_Unsupported_Version, "EBMLReadVersion 2");
      Expect_Open (Bytes (Wrap ("matroska", Element (Info_Id, UInt (Scale_Id, 0)) & Basic_Tracks)), Malformed,
                   Videolib.Diagnostics.Mkv_Bad_Timestamp, "zero TimestampScale");
      for K in 1 .. 30 loop
         Nested := Element (Video_Id, Nested);
      end loop;
      Expect_Open (Simple_File (Builder'(others => <>), Extra => Nested), Over_Limit,
                   Videolib.Diagnostics.Depth_Limit, "nesting beyond the depth limit");
      Expect_Open (Bytes (Wrap ("matroska", With_CRC (Info_Id, UInt (Scale_Id, Ms), Corrupt => True) & Basic_Tracks)),
                   Integrity_Error, Videolib.Diagnostics.Ebml_Crc_Mismatch, "Info CRC-32 mismatch");

      Expect_Read (Simple_File (Cluster (0, Simple (1, 0, Picture (0)) & Basic_Info)), Malformed,
                   Videolib.Diagnostics.Ebml_Nesting, "Info inside a sized Cluster");
      Expect_Read (Simple_File (Element (Cluster_Id, UInt (Timestamp_Id, 0)
                                         & Unknown_Size (Block_Group_Id, Builder'(others => <>)))),
                   Malformed, Videolib.Diagnostics.Ebml_Unknown_Size_Not_Allowed, "unknown-size BlockGroup");
      Expect_Read (Simple_File (Cluster (Natural'Last, Simple (1, 0, Picture (0)))
                                & Element (Cluster_Id, UInt (Timestamp_Id, 2 ** 62) & Simple (1, 0, Picture (0)))),
                   Malformed, Videolib.Diagnostics.Mkv_Bad_Timestamp, "Cluster Timestamp out of range");
      Expect_Read (Bytes (Raw_Laced ((Corrupt_Cluster_CRC => True, others => <>)).File), Integrity_Error,
                   Videolib.Diagnostics.Ebml_Crc_Mismatch, "Cluster CRC-32 mismatch");

      --  Every truncation of the raw fixture ends explicitly, never with more packets than the whole file.
      declare
         Whole : constant Byte_Array := Bytes (Raw_Laced.File);
      begin
         for Cut in 1 .. Whole'Length - 1 loop
            declare
               R       : Videolib.Readers.Reader;
               S       : Status_Code;
               Packets : Packet_List;
            begin
               Open (R, Whole (Whole'First .. Whole'First + Byte_Offset (Cut) - 1), S, All_Tracks (4));
               if S = Ok then
                  Drain (R, Packets, S);
                  Check (S in End_Of_Stream | Truncated | Malformed | Integrity_Error,
                         "cut at" & Cut'Image & ": " & S'Image);
                  Check (Natural (Packets.Length) <= Natural (Raw_Laced.Packets.Length), "cut packets");
               else
                  Check (S in Truncated | Malformed | Unknown_Format | Integrity_Error,
                         "cut open at" & Cut'Image & ": " & S'Image);
               end if;
            end;
         end loop;
      end;
   end Hostile_Structure;

   ----------------------------------------------------------------------------------------------------------
   --  M6-02
   ----------------------------------------------------------------------------------------------------------

   procedure Packets_Exact (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      R       : Videolib.Readers.Reader;
      S       : Status_Code;
      Packets : Packet_List;
      Want    : constant Fixture := Raw_Laced;
   begin
      Open (R, Bytes (Want.File), S, All_Tracks (4));
      Check_Status (S, Ok, "open");
      Drain (R, Packets, S);
      Check_Status (S, End_Of_Stream, "end of stream");
      Check_Packets (Packets, Want.Packets, "raw fixture");
      for P of Packets loop
         declare
            I : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
         begin
            if I.Track in 1 .. 3 then
               Check (I.DTS = I.PTS, "intra track: DTS equals PTS");
            else
               Check (not I.DTS.Known, "AVC: DTS unknown");
            end if;
         end;
      end loop;

      --  The raw pictures decode to the bytes written.
      declare
         R2 : Videolib.Readers.Reader;
         D  : Videolib.Decoders.Decoder;
         P  : Videolib.Packets.Packet;
         F  : Videolib.Frames.Frame;
         Count : Natural := 0;
      begin
         Open (R2, Bytes (Want.File), S);
         Videolib.Decoders.Configure (D, Track (R2, 1), Matroska, Defaults, S, Workers => 1);
         Check_Status (S, Ok, "configure the raw decoder");
         loop
            Videolib.Readers.Next_Packet (R2, P, S);
            exit when S /= Ok;
            Videolib.Decoders.Submit (D, P, S);
            exit when S /= Ok;
            Videolib.Decoders.Receive (D, F, S);
            exit when S /= Ok;
            declare
               Pic   : constant Byte_Array := Bytes (Picture (Count));
               Same  : Boolean := True;
               Index : Byte_Offset := Pic'First;
            begin
               for Plane in Videolib.Pixel_Formats.Plane_Number range 1 .. 3 loop
                  for Y in 0 .. (if Plane = 1 then Raw_Height else Raw_Height / 2) - 1 loop
                     for X in 0 .. (if Plane = 1 then Raw_Width else Raw_Width / 2) - 1 loop
                        Same := Same and then Videolib.Frames.Sample (F, Plane, X, Y) = Natural (Pic (Index));
                        Index := Index + 1;
                     end loop;
                  end loop;
               end loop;
               Check (Same, "picture" & Count'Image & " samples");
               Check (Videolib.Frames.Info (F).PTS.Value = Videolib.Packets.Info (P).PTS.Value, "frame time");
            end;
            Count := Count + 1;
         end loop;
         Check_Status (S, End_Of_Stream, "decode to the end");
         Check_Equal (Long_Long_Integer (Count), 5, "five pictures");
      end;

      --  Every ColourSpace FourCC of V_UNCOMPRESSED maps to its layout and decodes.
      declare
         type Space is record
            Tag    : String (1 .. 4);
            Format : Videolib.Pixel_Formats.Pixel_Format;
            Size   : Positive;
         end record;
         Spaces : constant array (1 .. 6) of Space :=
           [("I420", Videolib.Pixel_Formats.YUV420_8, 72), ("IYUV", Videolib.Pixel_Formats.YUV420_8, 72),
            ("YV12", Videolib.Pixel_Formats.YUV420_8, 72), ("YUY2", Videolib.Pixel_Formats.YUYV_422, 96),
            ("Y800", Videolib.Pixel_Formats.Gray_8, 48), ("GREY", Videolib.Pixel_Formats.Gray_8, 48)];
      begin
         for C of Spaces loop
            declare
               Frame : Builder;
               R2    : Videolib.Readers.Reader;
               D     : Videolib.Decoders.Decoder;
               P     : Videolib.Packets.Packet;
               F     : Videolib.Frames.Frame;
               Entry_Data : constant Builder :=
                 Element (Track_Entry_Id,
                          UInt (Track_Number_Id, 1) & UInt (Track_Type_Id, 1) & Str (Codec_Id_Id, "V_UNCOMPRESSED")
                          & Element (Video_Id, UInt (Pixel_Width_Id, Raw_Width) & UInt (Pixel_Height_Id, Raw_Height)
                                     & Str (Colour_Space_Id, C.Tag)));
            begin
               for I in 1 .. C.Size loop
                  Frame.U8 ((I * 7) mod 256);
               end loop;
               Open (R2, Bytes (Wrap ("matroska", Basic_Info & Element (Tracks_Id, Entry_Data)
                                      & Cluster (0, Simple (1, 0, Frame)))), S);
               Check_Status (S, Ok, C.Tag & ": open");
               Check (Track (R2, 1).Video.Native_Format = C.Format, C.Tag & ": format");
               Videolib.Decoders.Configure (D, Track (R2, 1), Matroska, Defaults, S, Workers => 1);
               Videolib.Readers.Next_Packet (R2, P, S);
               Videolib.Decoders.Submit (D, P, S);
               Videolib.Decoders.Receive (D, F, S);
               Check_Status (S, Ok, C.Tag & ": decoded");
               if S = Ok then
                  Check (Videolib.Frames.Info (F).Layout.Format = C.Format, C.Tag & ": frame format");
                  Check (Videolib.Frames.Sample (F, 1, 1, 0) = 14 mod 256 or else C.Tag = "YUY2", C.Tag & ": luma");
                  if C.Tag = "YV12" then
                     Check (Videolib.Frames.Sample (F, 2, 0, 0) = (61 * 7) mod 256, "YV12: Cb after Cr");
                  elsif C.Tag = "I420" then
                     Check (Videolib.Frames.Sample (F, 2, 0, 0) = (49 * 7) mod 256, "I420: Cb first");
                  end if;
               end if;
            end;
         end loop;
         declare
            R2 : Videolib.Readers.Reader;
         begin
            Open (R2, Simple_File (Cluster (0, Simple (1, 0, Picture (0))), Extra => Builder'(others => <>),
                                   Codec => "V_UNCOMPRESSED"), S);
            Check (Track (R2, 1).Support = Ok, "I420 baseline");
         end;
      end;

      --  MJPEG with header stripping: the pictures are restored and decode.
      declare
         R2 : Videolib.Readers.Reader;
         D  : Videolib.Decoders.Decoder;
         P  : Videolib.Packets.Packet;
         F  : Videolib.Frames.Frame;
         Count : Natural := 0;
      begin
         Open (R2, Bytes (MJPEG_Unknown_Sizes.File), S);
         Check (Track (R2, 1).Codec = MJPEG and then Track (R2, 1).Support = Ok, "MJPEG track supported");
         Videolib.Decoders.Configure (D, Track (R2, 1), Matroska, Defaults, S, Workers => 1);
         loop
            Videolib.Readers.Next_Packet (R2, P, S);
            exit when S /= Ok;
            Videolib.Decoders.Submit (D, P, S);
            Check_Status (S, Ok, "MJPEG submit");
            exit when S /= Ok;
            Videolib.Decoders.Receive (D, F, S);
            Check_Status (S, Ok, "MJPEG receive");
            exit when S /= Ok;
            Check (Videolib.Frames.Info (F).Visible_Width = 16 and then Videolib.Frames.Info (F).Visible_Height = 16,
                   "MJPEG picture size");
            Count := Count + 1;
         end loop;
         Check_Equal (Long_Long_Integer (Count), 6, "six MJPEG pictures");
      end;
   end Packets_Exact;

   procedure Hostile_Blocks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Expect
        (Blocks : Builder; Want : Status_Code; Code : Videolib.Diagnostics.Diagnostic_Code; Label : String)
      is
         R       : Videolib.Readers.Reader;
         S       : Status_Code;
         Packets : Packet_List;
      begin
         Open (R, Simple_File (Cluster (0, Blocks)), S);
         Check_Status (S, Ok, Label & ": open");
         Drain (R, Packets, S);
         Check_Status (S, Want, Label);
         Check (Has (Videolib.Readers.Diagnostics (R), Code), Label & ": diagnosed");
      end Expect;

      --  A SimpleBlock with raw data after the track number and timestamp.
      function Raw_Block (Flags : Natural; Tail : Byte_Array) return Builder is
         C : Builder := Size_Bytes (1);
      begin
         C.U16_BE (0);
         C.U8 (Flags);
         C.Bytes (Tail);
         return Element (Simple_Block_Id, C);
      end Raw_Block;
   begin
      Expect (Element (Simple_Block_Id, From (Byte_Array'[16#81#, 0])), Malformed,
              Videolib.Diagnostics.Mkv_Bad_Block, "block header shorter than its fields");
      --  Xiph lacing of 3 frames whose sizes (255 + 200 and 9) exceed the 20 remaining bytes.
      Expect (Raw_Block (16#82#, [2, 255, 200, 9, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19,
                                  20]),
              Malformed, Videolib.Diagnostics.Mkv_Bad_Lacing, "Xiph sizes beyond the block");
      Expect (Raw_Block (16#84#, [2, 1, 2, 3, 4, 5, 6, 7]), Malformed, Videolib.Diagnostics.Mkv_Bad_Lacing,
              "fixed lacing that does not divide");
      --  EBML lacing: first size 2, then a difference of -5.
      Expect (Raw_Block (16#86#, [2, 16#82#, 16#BA#, 1, 2, 3, 4, 5, 6]), Malformed,
              Videolib.Diagnostics.Mkv_Bad_Lacing, "negative EBML lace size");
      Expect (Raw_Block (16#82#, [5]), Malformed, Videolib.Diagnostics.Mkv_Bad_Lacing, "lace count without sizes");
      Expect (Raw_Block (16#86#, [1, 16#40#]), Malformed, Videolib.Diagnostics.Mkv_Bad_Lacing,
              "EBML lace size VINT cut by the block end");

      --  Blocks of unknown tracks are skipped with a warning; a later valid block is still delivered.
      declare
         R       : Videolib.Readers.Reader;
         S       : Status_Code;
         Packets : Packet_List;
      begin
         Open (R, Simple_File (Cluster (5, Simple (9, 0, From ("x")) & Simple (1, -5, Picture (0)))), S);
         Drain (R, Packets, S);
         Check_Status (S, End_Of_Stream, "unknown track: end");
         Check (Packets.Length = 1 and then Videolib.Packets.Info (Packets (1)).PTS.Value = 0,
                "unknown track skipped; negative relative timestamp");
         Check (Has (Videolib.Readers.Diagnostics (R), Videolib.Diagnostics.Mkv_Bad_Block), "unknown track noted");
      end;

      --  A block larger than Max_Packet_Bytes is refused.
      declare
         R       : Videolib.Readers.Reader;
         S       : Status_Code;
         P       : Videolib.Packets.Packet;
         Bounds  : Videolib.Limits.Limit_Set := Defaults;
      begin
         Bounds.Max_Packet_Bytes := 40;
         Open (R, Simple_File (Cluster (0, Simple (1, 0, Picture (0)))), S, Bounds => Bounds);
         Videolib.Readers.Next_Packet (R, P, S);
         Check_Status (S, Over_Limit, "packet limit");
      end;
   end Hostile_Blocks;

   procedure Metadata_Bounds (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Whole_Title : constant String := "videolib fixture";
      R      : Videolib.Readers.Reader;
      S      : Status_Code;
      Bounds : Videolib.Limits.Limit_Set := Defaults;
      Info   : Videolib.Metadata.Media_Info;
   begin
      Bounds.Max_Metadata_Bytes := 150;
      Open (R, Bytes (Raw_Laced.File), S, Bounds => Bounds);
      Check_Status (S, Ok, "small metadata budget: open");
      Info := Videolib.Readers.Inspect (R);
      Check (Natural (Info.Tags.Length) + Natural (Info.Chapters.Length) + Natural (Info.Attachments.Length) < 5,
             "items beyond the budget dropped");
      Check (Has (Info.Diagnostics, Videolib.Diagnostics.Metadata_Limit), "metadata limit noted");

      Bounds := Defaults;
      Bounds.Max_Metadata_Field := 8;
      Open (R, Bytes (Raw_Laced.File), S, Bounds => Bounds);
      Check_Status (S, Ok, "small field bound: open" & Codes (R));
      Info := Videolib.Readers.Inspect (R);
      Check (Length (Info.Title) in 1 .. 8 and then To_String (Info.Title) = Whole_Title (1 .. Length (Info.Title)),
             "title cut at the field bound: " & To_String (Info.Title));
      Check (To_String (Videolib.Readers.Inspect (R).Brand) = "matroska", "DocType never cut");
      Check (Track (R, 1).Support = Ok, "CodecID never cut");
      Check (Has (Info.Diagnostics, Videolib.Diagnostics.Field_Truncated), "field truncation noted");

      Bounds := Defaults;
      Bounds.Max_Tracks := 2;
      Open (R, Bytes (Raw_Laced.File), S, Bounds => Bounds);
      Check_Status (S, Ok, "track bound: open");
      Check_Equal (Long_Long_Integer (Videolib.Readers.Inspect (R).Tracks.Length), 2, "tracks beyond the bound");
   end Metadata_Bounds;

   ----------------------------------------------------------------------------------------------------------
   --  M6-03
   ----------------------------------------------------------------------------------------------------------

   --  Seek, then the next packet's time.
   procedure Seek_To
     (R      : in out Videolib.Readers.Reader;
      Target : Tick;
      Mode   : Videolib.Readers.Seek_Mode;
      Landed : out Tick;
      Next   : out Tick;
      Status : out Status_Code)
   is
      Result : Videolib.Readers.Seek_Result;
      P      : Videolib.Packets.Packet;
   begin
      Landed := -1;
      Next := -1;
      Videolib.Readers.Seek (R, 1, Target, Mode, Result, Status);
      if Status /= Ok then
         return;
      end if;
      Landed := (if Result.Sync_Time.Known then Result.Sync_Time.Value else -1);
      Videolib.Readers.Next_Packet (R, P, Status);
      if Status = Ok then
         Next := Videolib.Packets.Info (P).PTS.Value;
      end if;
   end Seek_To;

   procedure Check_Seek
     (R : in out Videolib.Readers.Reader; Target : Tick; Mode : Videolib.Readers.Seek_Mode; Want : Tick;
      Label : String)
   is
      Landed, Next : Tick;
      S            : Status_Code;
   begin
      Seek_To (R, Target, Mode, Landed, Next, S);
      Check_Status (S, Ok, Label);
      Check (Landed = Want and then Next = Want, Label & ": landed" & Landed'Image & " next" & Next'Image);
   end Check_Seek;

   procedure Cue_Seeking (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Readers;
      R            : Reader;
      S            : Status_Code;
      Landed, Next : Tick;
   begin
      Open (R, Bytes (Raw_Laced.File), S);
      Check_Seek (R, 130 * Ms, Previous_Sync, 120 * Ms, "cue at or before 130 ms");
      Check_Seek (R, 50 * Ms, Previous_Sync, 0, "cue at or before 50 ms");
      Check_Seek (R, 10 * Ms, Next_Sync, 80 * Ms, "cue at or after 10 ms");
      Check_Seek (R, 0, Previous_Sync, 0, "cue at the start");
      Seek_To (R, 125 * Ms, Next_Sync, Landed, Next, S);
      Check_Status (S, End_Of_Stream, "no cue after 125 ms");
      Check (not Has (Videolib.Readers.Diagnostics (R), Videolib.Diagnostics.Mkv_Cue_Invalid), "valid cues used");

      --  Cues that point at the wrong element: verified, rejected and replaced by a scan of key blocks.
      Open (R, Bytes (Raw_Laced ((Bad_Cue_Position => True, others => <>)).File), S);
      Check_Status (S, Ok, "bad cues: open");
      Check_Seek (R, 130 * Ms, Previous_Sync, 120 * Ms, "bad cues: scan at or before 130 ms");
      Check (Has (Videolib.Readers.Diagnostics (R), Videolib.Diagnostics.Mkv_Cue_Invalid), "bad cue noted");
      Check_Seek (R, 50 * Ms, Previous_Sync, 40 * Ms, "bad cues: scan finds the uncued key at 40 ms");

      --  No cues: the lazy key index, in both directions.
      Open (R, Bytes (MJPEG_Unknown_Sizes.File), S);
      Check (Inspect (R).Seekable, "unknown sizes: seekable");
      Check_Seek (R, 130 * Ms, Previous_Sync, 120 * Ms, "scan at or before 130 ms");
      Check_Seek (R, 130 * Ms, Next_Sync, 160 * Ms, "scan at or after 130 ms");
      Check_Seek (R, 30 * Ms, Previous_Sync, 0, "scan back to the start");
      Check_Seek (R, 10_000 * Ms, Previous_Sync, 200 * Ms, "scan beyond the end");
      Seek_To (R, 10_000 * Ms, Next_Sync, Landed, Next, S);
      Check_Status (S, End_Of_Stream, "nothing after the end");
   end Cue_Seeking;

   procedure Index_Bombs (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      R      : Videolib.Readers.Reader;
      S      : Status_Code;
      Bounds : Videolib.Limits.Limit_Set := Defaults;
      Landed, Next : Tick;
   begin
      --  A SeekHead cycle (a second SeekHead pointing back at the first and at itself) ends; nothing twice.
      Open (R, Bytes (Raw_Laced ((Cyclic_Seek_Head => True, others => <>)).File), S);
      Check_Status (S, Ok, "cyclic SeekHead: open");
      Check_Equal (Long_Long_Integer (Videolib.Readers.Inspect (R).Tags.Length), 2, "tags read once");
      Check_Equal (Long_Long_Integer (Videolib.Readers.Inspect (R).Chapters.Length), 2, "chapters read once");

      --  Many cue points: the index is bounded and the rest ignored.
      declare
         Points : Builder;
      begin
         for K in 0 .. 499 loop
            Points.Append (Element (Cue_Point_Id,
                                    UInt (Cue_Time_Id, U64 (K))
                                    & Element (Cue_Positions_Id, UInt (Cue_Track_Id, 1) & UInt (Cue_Cluster_Id, 0))));
         end loop;
         Bounds.Max_Index_Entries := 50;
         Open (R, Bytes (Wrap ("matroska", Basic_Info & Basic_Tracks & Element (Cues_Id, Points)
                               & Cluster (0, Simple (1, 0, Picture (0))))), S, Bounds => Bounds);
         Check_Status (S, Ok, "cue bomb: open");
         Check (Has (Videolib.Readers.Diagnostics (R), Videolib.Diagnostics.Index_Limit), "cue bomb: limit noted");
         --  Every cue points at the Segment start, not a Cluster: the seek falls back to a scan.
         Check_Seek (R, 300 * Ms, Videolib.Readers.Previous_Sync, 0, "cue bomb: seek still lands");
      end;

      --  Many SeekHead entries pointing nowhere.
      declare
         Entries : Builder;
      begin
         for K in 1 .. 400 loop
            Entries.Append (Element (Seek_Id, Element (Seek_ID_Id, Id_Bytes (Tags_Id))
                                     & UInt (Seek_Pos_Id, U64 (1_000_000 + K))));
         end loop;
         Open (R, Bytes (Wrap ("matroska", Element (Seek_Head_Id, Entries) & Basic_Info & Basic_Tracks
                               & Cluster (0, Simple (1, 0, Picture (0))))), S, Bounds => Bounds);
         Check_Status (S, Ok, "SeekHead bomb: open");
         Check (Has (Videolib.Readers.Diagnostics (R), Videolib.Diagnostics.Mkv_Seek_Invalid),
                "SeekHead bomb: entries outside the Segment noted");
      end;

      --  The key index and the scan distance are bounded.
      Bounds := Defaults;
      Bounds.Max_Index_Entries := 2;
      Open (R, Bytes (MJPEG_Unknown_Sizes.File), S, Bounds => Bounds);
      Seek_To (R, 10_000 * Ms, Videolib.Readers.Previous_Sync, Landed, Next, S);
      Check_Status (S, Over_Limit, "key index limit");
      Bounds := Defaults;
      Bounds.Max_Seek_Scan_Bytes := 200;
      Open (R, Bytes (MJPEG_Unknown_Sizes.File), S, Bounds => Bounds);
      Seek_To (R, 10_000 * Ms, Videolib.Readers.Previous_Sync, Landed, Next, S);
      Check_Status (S, Over_Limit, "scan distance limit");
   end Index_Bombs;

   procedure Sequential (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Want    : constant Fixture := Raw_Laced;
      Data    : constant Byte_Array := Bytes (Want.File);
      Adapter : aliased Chunked_Adapter (Data'Length);
      Source  : aliased Videolib.Sources.Source;
      R       : Videolib.Readers.Reader;
      S       : Status_Code;
      Packets : Packet_List;
      Result  : Videolib.Readers.Seek_Result;
   begin
      Adapter.Data := Data;
      Adapter.Chunk := 5;
      Videolib.Sources.Open_Adapter (Source, Adapter'Access, (others => <>), Defaults, S);
      Videolib.Readers.Open (R, Source, All_Tracks (4), Defaults, S);
      Check_Status (S, Ok, "forward-only open");
      Check (not Videolib.Readers.Inspect (R).Seekable, "forward-only is not seekable");
      Check (Videolib.Readers.Inspect (R).Tags.Is_Empty, "metadata after the Clusters is not fetched");
      Drain (R, Packets, S);
      Check_Status (S, End_Of_Stream, "forward-only end");
      Check_Packets (Packets, Want.Packets, "forward-only");
      Videolib.Readers.Seek (R, 1, 0, Videolib.Readers.Previous_Sync, Result, S);
      Check_Status (S, Not_Seekable, "forward-only seek");
   end Sequential;

   ----------------------------------------------------------------------------------------------------------
   --  M6-04
   ----------------------------------------------------------------------------------------------------------

   procedure WebM_Rules (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      R       : Videolib.Readers.Reader;
      S       : Status_Code;
      Packets : Packet_List;
      Want    : constant Fixture := WebM_VP8_Opus;
   begin
      Open (R, Bytes (Want.File), S, All_Tracks (2));
      Check_Status (S, Ok, "WebM: open");
      Check (Videolib.Readers.Inspect (R).Container = WebM, "WebM container");
      Check (To_String (Videolib.Readers.Inspect (R).Brand) = "webm", "webm DocType");
      Check (Track (R, 1).Codec = VP8 and then Track (R, 1).Support = Ok, "VP8 delivered");
      Check (Track (R, 2).Codec = Opus and then Track (R, 2).Support = Ok, "Opus delivered");
      Check (Track (R, 2).Audio.Delay_Known and then Track (R, 2).Audio.Codec_Delay = 6_500_000, "CodecDelay");
      Check (Track (R, 2).Codec_Private.Length = 19 and then Track (R, 2).Audio.Sample_Rate = 48_000
             and then Track (R, 2).Audio.Channels = 2, "Opus description");
      Check (not Has (Videolib.Readers.Diagnostics (R), Videolib.Diagnostics.Mkv_Webm_Violation), "a valid WebM");
      Drain (R, Packets, S);
      Check_Status (S, End_Of_Stream, "WebM: end");
      Check_Packets (Packets, Want.Packets, "WebM");

      --  A codec WebM does not allow.
      Open (R, Simple_File (Cluster (0, Simple (1, 0, Picture (0))), Doc => "webm"), S);
      Check_Status (S, Ok, "WebM with raw video: open");
      Check (Track (R, 1).Support = Unsupported_Codec, "raw video refused in WebM");
      Check (Has (Videolib.Readers.Diagnostics (R), Videolib.Diagnostics.Mkv_Webm_Violation), "violation noted");

      --  Attachments and content compression are not WebM.
      Open (R, Bytes (Wrap ("webm", Basic_Info
                            & Basic_Tracks (Element (Encodings_Id, Element (Encoding_Id, Element (Compression_Id,
                                            UInt (Comp_Algo_Id, 3) & Bin (Comp_Settings_Id, Stripped)))), "V_VP8")
                            & Element (Attachments_Id, Element (Attached_Id, Str (File_Name_Id, "a"))))), S);
      Check_Status (S, Ok, "WebM with compression and attachments: open");
      Check (Track (R, 1).Support = Unsupported_Feature, "compressed WebM track refused");
      Check (Videolib.Readers.Inspect (R).Attachments.Is_Empty, "WebM attachments ignored");
      Check (Has (Videolib.Readers.Diagnostics (R), Videolib.Diagnostics.Mkv_Webm_Violation), "violations noted");
   end WebM_Rules;

   procedure Unsupported_Explicit (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      R       : Videolib.Readers.Reader;
      S       : Status_Code;
      Packets : Packet_List;

      function Encoding (Children : Builder) return Builder is
        (Element (Encodings_Id, Element (Encoding_Id, Children)));
   begin
      --  Encryption.
      Open (R, Simple_File (Cluster (0, Simple (1, 0, Picture (0))),
                            Extra => Encoding (UInt (Encoding_Type_Id, 1)
                                               & Element (Encryption_Id, UInt (16#47E1#, 5)))), S, All_Tracks (1));
      Check_Status (S, Ok, "encrypted: open");
      Check (Track (R, 1).Support = Protected_Content and then Track (R, 1).Encrypted, "encrypted track");
      Check (Has (Videolib.Readers.Diagnostics (R), Videolib.Diagnostics.Mkv_Encrypted), "encryption noted");
      Drain (R, Packets, S);
      Check (Packets.Is_Empty, "no packets of an encrypted track");

      --  bzlib and LZO1X, which the specification calls obsolete.
      for Algo in 1 .. 2 loop
         Open (R, Simple_File (Cluster (0, Simple (1, 0, Picture (0))),
                               Extra => Encoding (Element (Compression_Id, UInt (Comp_Algo_Id, U64 (Algo))))), S);
         Check_Status (S, Ok, "compressed: open");
         Check (Track (R, 1).Support = Unsupported_Feature, "compression" & Algo'Image & " refused");
         Check (Has (Videolib.Readers.Diagnostics (R), Videolib.Diagnostics.Mkv_Content_Encoding_Unsupported),
                "compression noted");
      end loop;

      --  zlib (ContentCompAlgo 0, also the default): a stream of one stored block.
      declare
         Pic  : constant Byte_Array := Bytes (Picture (0));
         A, C : Natural := 0;
         P    : Videolib.Packets.Packet;

         function Coded (Data : Byte_Array; Sum : Natural) return Builder is
           (From ([16#78#, 16#01#, 1, Byte (Data'Length mod 256), Byte (Data'Length / 256),
                   Byte (255 - Data'Length mod 256), Byte (255 - Data'Length / 256)]
                  & Data & [Byte (C / 256), Byte (C mod 256), Byte (Sum / 256), Byte (Sum mod 256)]));
      begin
         A := 1;
         for B of Pic loop
            A := (A + Natural (B)) mod 65_521;
            C := (C + A) mod 65_521;
         end loop;
         for Default in Boolean loop
            Open (R, Simple_File (Cluster (0, Simple (1, 0, Coded (Pic, A)) & Simple (1, 40, Coded (Pic, A / 2 + 1))),
                                  Extra => Encoding (Element (Compression_Id,
                                                              (if Default then Builder'(others => <>)
                                                               else UInt (Comp_Algo_Id, 0))))), S);
            Check_Status (S, Ok, "zlib: open");
            Check (Track (R, 1).Support = Ok, "zlib is read");
            Videolib.Readers.Next_Packet (R, P, S);
            Check_Status (S, Ok, "zlib: packet");
            Check (Videolib.Packets.Payload (P) = Pic, "the bytes before compression");
            Videolib.Readers.Next_Packet (R, P, S);
            Check (S /= Ok, "a wrong checksum is not passed over: " & S'Image);
         end loop;
      end;

      --  A compressed frame larger than the stack of the task that reads it: zeros in stored blocks.
      declare
         Blocks : constant := 40;
         Block  : constant := 65_535;
         Sum    : constant Natural := Blocks * Block mod 65_521;
         Coded  : Builder;
         Seen   : Byte_Count := 0;
         Result : Status_Code := Invalid_State;

         task type Small_Reader is
            pragma Storage_Size (512 * 1024);
         end Small_Reader;

         task body Small_Reader is
            P : Videolib.Packets.Packet;
         begin
            Videolib.Readers.Next_Packet (R, P, Result);
            Seen := Videolib.Packets.Size (P);
         exception
            when Storage_Error =>
               Result := Invalid_State;
         end Small_Reader;
      begin
         Coded.Bytes ([16#78#, 16#01#]);
         for K in 1 .. Blocks loop
            Coded.Bytes ([(if K = Blocks then 1 else 0), 255, 255, 0, 0]);
            for I in 1 .. Block loop
               Coded.U8 (0);
            end loop;
         end loop;
         Coded.Bytes ([Byte (Sum / 256), Byte (Sum mod 256), 0, 1]);
         Open (R, Simple_File (Cluster (0, Simple (1, 0, Coded)),
                               Extra => Encoding (Element (Compression_Id, UInt (Comp_Algo_Id, 0)))), S);
         Check_Status (S, Ok, "a large compressed frame: open");
         declare
            Reader : Small_Reader;
            pragma Unreferenced (Reader);
         begin
            null;
         end;
         Check_Status (Result, Ok, "a large compressed frame, read with a small stack");
         Check (Seen = Blocks * Block, "its size" & Seen'Image);
      end;

      --  Header stripping of a raw track works like any other.
      declare
         Pic : constant Byte_Array := Bytes (Picture (0));
         P   : Videolib.Packets.Packet;
      begin
         Open (R, Simple_File (Cluster (0, Simple (1, 0, From (Pic (Pic'First + 2 .. Pic'Last)))),
                               Extra => Encoding (Element (Compression_Id, UInt (Comp_Algo_Id, 3)
                                                  & Bin (Comp_Settings_Id, Pic (Pic'First .. Pic'First + 1))))), S);
         Videolib.Readers.Next_Packet (R, P, S);
         Check_Status (S, Ok, "stripped raw: packet");
         Check (Videolib.Packets.Payload (P) = Pic, "stripped bytes restored");
      end;

      --  CodecIDs mapped without claiming decode.
      declare
         type Case_Entry is record
            Id   : Unbounded_String;
            Want : Codec_Id;
         end record;
         Cases : constant array (1 .. 3) of Case_Entry :=
           [(To_Unbounded_String ("V_AV1"), AV1), (To_Unbounded_String ("V_MPEGH/ISO/HEVC"), HEVC),
            (To_Unbounded_String ("V_REAL/RV40"), Other_Video)];
      begin
         for C of Cases loop
            Open (R, Simple_File (Cluster (0, Simple (1, 0, From ("x"))), Codec => To_String (C.Id)), S);
            Check_Status (S, Ok, To_String (C.Id) & ": open");
            Check (Track (R, 1).Codec = C.Want, To_String (C.Id) & ": codec");
            Check (Track (R, 1).Support = Unsupported_Codec, To_String (C.Id) & ": not claimed");
         end loop;
      end;
      --  V_FFV1 is mapped and claimed since M11.
      Open (R, Simple_File (Cluster (0, Simple (1, 0, From ("x"))), Codec => "V_FFV1"), S);
      Check (Track (R, 1).Codec = FFV1 and then Track (R, 1).Support = Ok, "V_FFV1 mapped and claimed");
      Open (R, Simple_File (Cluster (0, Simple (1, 0, From ("x"))), Codec => "X_NOTHING"), S);
      Check (Track (R, 1).Codec = Unknown_Codec and then Track (R, 1).Support = Unsupported_Codec, "unknown CodecID");
      Check (Has (Videolib.Readers.Diagnostics (R), Videolib.Diagnostics.Mkv_Unknown_Codec), "unknown CodecID noted");
   end Unsupported_Explicit;

   procedure Capability_Truth (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check (Videolib.Capabilities.Container_Support (Matroska) = Videolib.Capabilities.Verified, "Matroska");
      Check (Videolib.Capabilities.Container_Support (WebM) = Videolib.Capabilities.Verified, "WebM");
      Check (Videolib.Capabilities.Is_Supported (Matroska, Raw_Video), "raw video in Matroska");
      Check (Videolib.Capabilities.Is_Supported (Matroska, MJPEG), "MJPEG in Matroska");
      Check (Videolib.Capabilities.Is_Supported (WebM, VP8), "VP8 in WebM");
      Check (Videolib.Capabilities.Is_Supported (Matroska, VP8), "VP8 in Matroska");
      Check (Videolib.Capabilities.Is_Supported (Matroska, AVC) = Build_Options.Patented,
             "AVC claimed only when built in");
   end Capability_Truth;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Structure'Access,
                        "M6-01 EBML header, Segment metadata, unknown-size Segment and Clusters");
      Register_Routine (T, Hostile_Structure'Access,
                        "M6-01 invalid VINTs, sizes, nesting, essential fields, CRC and every truncation");
      Register_Routine (T, Packets_Exact'Access,
                        "M6-02 lacing, signed relative times, durations, tracks: packets exact and decoded");
      Register_Routine (T, Hostile_Blocks'Access, "M6-02 invalid blocks and lace sizes are refused");
      Register_Routine (T, Metadata_Bounds'Access, "M6-02 metadata, field and track bounds");
      Register_Routine (T, Cue_Seeking'Access, "M6-03 cue validation, key-block scan fallback and seeking");
      Register_Routine (T, Index_Bombs'Access, "M6-03 cyclic SeekHead, cue and SeekHead bombs, scan limits");
      Register_Routine (T, Sequential'Access, "M6-03 non-seekable sequential reading");
      Register_Routine (T, WebM_Rules'Access, "M6-04 WebM differentiation and restrictions");
      Register_Routine (T, Unsupported_Explicit'Access,
                        "M6-04 encryption, compression and codec mappings are explicit");
      Register_Routine (T, Capability_Truth'Access, "M6-04 capability table claims the verified Matroska bindings");
   end Register_Tests;

end Videolib.Testing.Test_Matroska;
