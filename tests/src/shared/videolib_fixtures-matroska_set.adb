with Videolib_Fixtures.JPEG;

package body Videolib_Fixtures.Matroska_Set is

   use Videolib_Fixtures.Matroska;
   use type Interfaces.Unsigned_64;
   use type Ada.Streams.Stream_Element_Offset;

   Ms : constant := 1_000_000;

   function One (Frame : Builder) return Frame_Vectors.Vector is
      V : Frame_Vectors.Vector;
   begin
      V.Append (Frame);
      return V;
   end One;

   function Digest (Data : Builder) return Interfaces.Unsigned_64 is (FNV (To_Array (Data)));

   function Raw_Picture (Frame : Natural) return Builder is
      B : Builder;
   begin
      for Y in 0 .. Raw_Height - 1 loop
         for X in 0 .. Raw_Width - 1 loop
            B.U8 (Sample (Gradient, 1, X, Y, Frame, Raw_Width));
         end loop;
      end loop;
      for Plane in 2 .. 3 loop
         for Y in 0 .. Raw_Height / 2 - 1 loop
            for X in 0 .. Raw_Width / 2 - 1 loop
               B.U8 (Sample (Gradient, Plane, X, Y, Frame, Raw_Width / 2));
            end loop;
         end loop;
      end loop;
      return B;
   end Raw_Picture;

   --  Audio bytes: Size bytes derived from Seed.
   function Audio (Size : Natural; Seed : Natural) return Builder is
      B : Builder;
   begin
      for I in 0 .. Size - 1 loop
         B.U8 ((Seed * 37 + I * 11) mod 256);
      end loop;
      return B;
   end Audio;

   function Wrap (Doc : String; Children : Builder; Unknown : Boolean := False) return Builder is
     (Header (Doc) & (if Unknown then Unknown_Size (Segment_Id, Children) else Element (Segment_Id, Children)));

   function Basic_Info return Builder is (Element (Info_Id, UInt (Scale_Id, Ms)));

   function Basic_Tracks (Extra : Builder := (others => <>); Codec : String := "V_UNCOMPRESSED") return Builder is
     (Element (Tracks_Id,
               Element (Track_Entry_Id,
                        UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 1) & UInt (Track_Type_Id, 1)
                        & Str (Codec_Id_Id, Codec) & UInt (Default_Duration_Id, 40 * Ms)
                        & Element (Video_Id,
                                   UInt (Pixel_Width_Id, Raw_Width) & UInt (Pixel_Height_Id, Raw_Height)
                                   & Bin (Colour_Space_Id, [16#49#, 16#34#, 16#32#, 16#30#]))
                        & Extra)));

   --  A Seek entry with an 8-byte position.
   function Seek (Id : U32; Position : Natural) return Builder is
      Id_Data : constant Builder := Id_Bytes (Id);
   begin
      return Element (Seek_Id, Element (Seek_ID_Id, Id_Data) & UInt (Seek_Pos_Id, U64 (Position), Width => 8));
   end Seek;

   function Raw_Laced (Options : Raw_Options := (others => <>)) return Fixture is
      Result  : Fixture;
      Pending : Expected_Vectors.Vector renames Result.Packets;

      procedure Expect
        (Track : Positive; PTS_Ms : Long_Long_Integer; Duration_Ms : Long_Long_Integer; Data : Builder;
         Key : Boolean := True; Discardable : Boolean := False) is
      begin
         Pending.Append
           (Expected_Packet'
              (Track => Track, PTS => PTS_Ms * Ms, Duration => (if Duration_Ms < 0 then -1 else Duration_Ms * Ms),
             Key => Key, Discardable => Discardable, Data => Data));
      end Expect;

      Info : constant Builder :=
        With_CRC (Info_Id,
                  UInt (Scale_Id, Ms) & Float_64 (Duration_Id, 200.0) & Str (Title_Id, "videolib fixture")
                  & Str (Muxing_App_Id, "videolib_fixtures") & Str (Writing_App_Id, "videolib_fixtures"));

      Tracks : constant Builder :=
        Element (Tracks_Id,
                 Element (Track_Entry_Id,
                          UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, Raw_Video_UID) & UInt (Track_Type_Id, 1)
                          & Str (Codec_Id_Id, "V_UNCOMPRESSED") & UInt (Default_Duration_Id, 40 * Ms)
                          & Str (Name_Id, "picture") & Str (Language_Id, "und")
                          & Element (Video_Id,
                                     UInt (Pixel_Width_Id, Raw_Width) & UInt (Pixel_Height_Id, Raw_Height)
                                     & UInt (Display_Width_Id, 16) & UInt (Display_Height_Id, 6)
                                     & UInt (Flag_Interlaced_Id, 2)
                                     & Bin (Colour_Space_Id, [16#49#, 16#34#, 16#32#, 16#30#])
                                     & Element (Colour_Id, UInt (Matrix_Id, 1) & UInt (Range_Id, 1)
                                                & UInt (Transfer_Id, 1) & UInt (Primaries_Id, 1))))
                 & Element (Track_Entry_Id,
                            UInt (Track_Number_Id, 2) & UInt (Track_UID_Id, 2) & UInt (Track_Type_Id, 2)
                            & Str (Codec_Id_Id, "A_PCM/INT/LIT") & UInt (Default_Duration_Id, 10 * Ms)
                            & UInt (Flag_Default_Id, 0)
                            & Element (Audio_Id,
                                       Float_64 (Sampling_Id, 8_000.0) & UInt (Channels_Id, 1)
                                       & UInt (Bit_Depth_Id, 16)))
                 & Element (Track_Entry_Id,
                            UInt (Track_Number_Id, 3) & UInt (Track_UID_Id, 3) & UInt (Track_Type_Id, 17)
                            & Str (Codec_Id_Id, "S_TEXT/UTF8") & Str (Language_Id, "dan") & UInt (Flag_Forced_Id, 1))
                 & Element (Track_Entry_Id,
                            UInt (Track_Number_Id, 4) & UInt (Track_UID_Id, 4) & UInt (Track_Type_Id, 1)
                            & Str (Codec_Id_Id, "V_MPEG4/ISO/AVC")
                            & Bin (Codec_Private_Id, [1, 16#42#, 16#C0#, 16#1E#, 16#FF#, 16#E0#, 0])
                            & Element (Video_Id, UInt (Pixel_Width_Id, 16) & UInt (Pixel_Height_Id, 16))));

      Cluster_1, Cluster_2 : Builder;
      Avc : constant Builder := From (Byte_Array'[0, 0, 0, 2, 16#09#, 16#F0#]);
   begin
      --  Cluster 1, timestamp 0, with a CRC-32.
      declare
         Xiph  : Frame_Vectors.Vector;
         Fixed : Frame_Vectors.Vector;
         C     : Builder := UInt (Timestamp_Id, 0);
      begin
         C.Append (Simple (1, 0, Raw_Picture (0)));
         Expect (1, 0, 40, Raw_Picture (0));
         Xiph.Append (Audio (3, 1));
         Xiph.Append (Audio (300, 2));
         Xiph.Append (Audio (5, 3));
         C.Append (Laced (2, 0, Xiph, Xiph_Lacing));
         Expect (2, 0, 10, Audio (3, 1));
         Expect (2, 10, 10, Audio (300, 2));
         Expect (2, 20, 10, Audio (5, 3));
         C.Append (Element (Void_Id, From (Byte_Array'[0, 0, 0])));
         C.Append (Group (3, 30, From ("Hej verden"), Duration => 150));
         Expect (3, 30, 150, From ("Hej verden"));
         for K in 1 .. 4 loop
            Fixed.Append (Audio (6, 10 + K));
         end loop;
         C.Append (Laced (2, 30, Fixed, Fixed_Lacing));
         for K in 1 .. 4 loop
            Expect (2, 30 + 10 * Long_Long_Integer (K - 1), 10, Audio (6, 10 + K));
         end loop;
         C.Append (Simple (1, 40, Raw_Picture (1)));
         Expect (1, 40, 40, Raw_Picture (1));
         C.Append (Simple (4, 0, Avc, Key => False));
         Expect (4, 0, -1, Avc, Key => False);
         Cluster_1 := With_CRC (Cluster_Id, C, Corrupt => Options.Corrupt_Cluster_CRC);
      end;

      --  Cluster 2, timestamp 100.
      declare
         Lace : Frame_Vectors.Vector;
         C    : Builder := UInt (Timestamp_Id, 100);
      begin
         C.Append (Group (1, -20, Raw_Picture (2), Duration => 40));
         Expect (1, 80, 40, Raw_Picture (2));
         Lace.Append (Audio (10, 21));
         Lace.Append (Audio (7, 22));
         Lace.Append (Audio (12, 23));
         Lace.Append (Audio (1, 24));
         C.Append (Laced (2, 0, Lace, EBML_Lacing));
         Expect (2, 100, 10, Audio (10, 21));
         Expect (2, 110, 10, Audio (7, 22));
         Expect (2, 120, 10, Audio (12, 23));
         Expect (2, 130, 10, Audio (1, 24));
         C.Append (Simple (1, 20, Raw_Picture (3)));
         Expect (1, 120, 40, Raw_Picture (3));
         C.Append (Group (1, 60, Raw_Picture (4), Reference => -40));
         Expect (1, 160, 40, Raw_Picture (4), Key => False);
         C.Append (Simple (2, 70, Audio (8, 30), Discardable => True));
         Expect (2, 170, 10, Audio (8, 30), Discardable => True);
         Cluster_2 := Element (Cluster_Id, C);
      end;

      declare
         Tags : constant Builder :=
           Element (Tags_Id,
                    Element (Tag_Id,
                             Element (Targets_Id, Builder'(others => <>))
                             & Element (Simple_Tag_Id, Str (Tag_Name_Id, "ENCODER")
                                        & Str (Tag_String_Id, "videolib fixtures")
                                        & Element (Simple_Tag_Id, Str (Tag_Name_Id, "NESTED")
                                                   & Str (Tag_String_Id, "not reported"))))
                    & Element (Tag_Id,
                               Element (Targets_Id, UInt (Tag_Track_UID_Id, Raw_Video_UID))
                               & Element (Simple_Tag_Id, Str (Tag_Name_Id, "TITLE")
                                          & Str (Tag_String_Id, "raw picture"))));
         Chapters : constant Builder :=
           Element (Chapters_Id,
                    Element (Edition_Id,
                             Element (Atom_Id,
                                      UInt (Chapter_UID_Id, 1) & UInt (Chapter_Start_Id, 0)
                                      & UInt (Chapter_End_Id, 100 * Ms)
                                      & Element (Display_Id, Str (Chap_String_Id, "Opening")))
                             & Element (Atom_Id,
                                        UInt (Chapter_UID_Id, 2) & UInt (Chapter_Start_Id, 100 * Ms)
                                        & Element (Display_Id, Str (Chap_String_Id, "Second")))));
         Attachments : constant Builder :=
           Element (Attachments_Id,
                    Element (Attached_Id,
                             Str (File_Name_Id, "notes.txt") & Str (File_Media_Id, "text/plain")
                             & Bin (File_Data_Id, [104, 101, 106, 33, 10]) & UInt (File_UID_Id, 9)));
         Void : constant Builder := Element (Void_Id, From (Byte_Array'[0, 0, 0, 0, 0, 0, 0, 0]));

         function Head (P_Info, P_Tracks, P_Cues, P_Tags, P_Chapters, P_Attach, P_Second : Natural) return Builder
         is
            C : Builder := Seek (Info_Id, P_Info) & Seek (Tracks_Id, P_Tracks);
         begin
            if Options.Cues then
               C.Append (Seek (Cues_Id, P_Cues));
            end if;
            C.Append (Seek (Tags_Id, P_Tags) & Seek (Chapters_Id, P_Chapters) & Seek (Attachments_Id, P_Attach));
            if Options.Cyclic_Seek_Head then
               C.Append (Seek (Seek_Head_Id, P_Second));
            end if;
            return Element (Seek_Head_Id, C, Size_Length => 2);
         end Head;

         Head_Length : constant Natural := Length (Head (0, 0, 0, 0, 0, 0, 0));
         P_Info      : constant Natural := Head_Length + Length (Void);
         P_Tracks    : constant Natural := P_Info + Length (Info);
         P_Cluster_1 : constant Natural := P_Tracks + Length (Tracks);
         P_Cluster_2 : constant Natural := P_Cluster_1 + Length (Cluster_1);
         P_Cues      : constant Natural := P_Cluster_2 + Length (Cluster_2);

         function Cue (Time : U64; Position : Natural) return Builder is
           (Element (Cue_Point_Id,
                     UInt (Cue_Time_Id, Time)
                     & Element (Cue_Positions_Id,
                                UInt (Cue_Track_Id, 1)
                                & UInt (Cue_Cluster_Id,
                                        U64 (if Options.Bad_Cue_Position then P_Tracks else Position), 8))));

         Cues : constant Builder :=
           (if Options.Cues
            then Element (Cues_Id, Cue (0, P_Cluster_1) & Cue (80, P_Cluster_2) & Cue (120, P_Cluster_2))
            else Builder'(others => <>));
         P_Tags     : constant Natural := P_Cues + Length (Cues);
         P_Chapters : constant Natural := P_Tags + Length (Tags);
         P_Attach   : constant Natural := P_Chapters + Length (Chapters);
         P_Second   : constant Natural := P_Attach + Length (Attachments);
         Body_Data  : Builder :=
           Head (P_Info, P_Tracks, P_Cues, P_Tags, P_Chapters, P_Attach, P_Second) & Void & Info & Tracks & Cluster_1
           & Cluster_2 & Cues & Tags & Chapters & Attachments;
      begin
         if Options.Cyclic_Seek_Head then
            Body_Data.Append (Element (Seek_Head_Id, Seek (Seek_Head_Id, 0) & Seek (Seek_Head_Id, P_Second)));
         end if;
         Result.File := Wrap ("matroska", Body_Data);
      end;
      return Result;
   end Raw_Laced;

   function MJPEG_Unknown_Sizes return Fixture is
      Result   : Fixture;
      Children : Builder :=
        Element (Info_Id, UInt (Scale_Id, Ms))
        & Element (Tracks_Id,
                   Element (Track_Entry_Id,
                            UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 77) & UInt (Track_Type_Id, 1)
                            & Str (Codec_Id_Id, "V_MJPEG") & UInt (Default_Duration_Id, 40 * Ms)
                            & Element (Video_Id, UInt (Pixel_Width_Id, 16) & UInt (Pixel_Height_Id, 16))
                            & Element (Encodings_Id,
                                       Element (Encoding_Id,
                                                UInt (Encoding_Scope_Id, 1) & UInt (Encoding_Type_Id, 0)
                                                & Element (Compression_Id,
                                                           UInt (Comp_Algo_Id, 3)
                                                           & Bin (Comp_Settings_Id, Stripped))))));
   begin
      for Cluster in 0 .. 2 loop
         declare
            C : Builder := UInt (Timestamp_Id, U64 (80 * Cluster));
         begin
            for K in 0 .. 1 loop
               declare
                  Frame   : constant Natural := 2 * Cluster + K;
                  Picture : constant Byte_Array := JPEG.Picture (16, 16, Frame);
               begin
                  C.Append (Simple (1, 40 * K, From (Picture (Picture'First + 3 .. Picture'Last))));
                  Result.Packets.Append
                    (Expected_Packet'
                       (Track => 1, PTS => Long_Long_Integer (40 * Frame) * Ms, Duration => 40 * Ms, Key => True,
                      Discardable => False, Data => From (Picture)));
               end;
            end loop;
            if Cluster = 1 then
               C.Append (Element (Void_Id, From (Byte_Array'[0, 0])));
            end if;
            Children.Append (Unknown_Size (Cluster_Id, C));
         end;
      end loop;
      Children.Append
        (Element (Tags_Id,
                  Element (Tag_Id,
                           Element (Targets_Id, Builder'(others => <>))
                           & Element (Simple_Tag_Id, Str (Tag_Name_Id, "LATE") & Str (Tag_String_Id, "after")))));
      Result.File := Wrap ("matroska", Children, Unknown => True);
      return Result;
   end MJPEG_Unknown_Sizes;

   function WebM_VP8_Opus return Fixture is
      Result : Fixture;
      Opus_Head : constant Byte_Array :=
        [16#4F#, 16#70#, 16#75#, 16#73#, 16#48#, 16#65#, 16#61#, 16#64#, 1, 2, 16#38#, 1, 16#80#, 16#BB#, 0, 0,
         0, 0, 0];
      Key_Frame : constant Builder := From (Byte_Array'[16#B0#, 16#02#, 0, 16#9D#, 16#01#, 16#2A#, 32, 0, 16, 0]);
      Delta_1   : constant Builder := From (Byte_Array'[16#31#, 16#01#, 0, 7, 7]);
      Delta_2   : constant Builder := From (Byte_Array'[16#51#, 16#01#, 0, 8]);
      Tracks : constant Builder :=
        Element (Tracks_Id,
                 Element (Track_Entry_Id,
                          UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 11) & UInt (Track_Type_Id, 1)
                          & Str (Codec_Id_Id, "V_VP8") & UInt (Default_Duration_Id, 40 * Ms)
                          & Element (Video_Id, UInt (Pixel_Width_Id, 32) & UInt (Pixel_Height_Id, 16)))
                 & Element (Track_Entry_Id,
                            UInt (Track_Number_Id, 2) & UInt (Track_UID_Id, 12) & UInt (Track_Type_Id, 2)
                            & Str (Codec_Id_Id, "A_OPUS") & Bin (Codec_Private_Id, Opus_Head)
                            & UInt (Codec_Delay_Id, 6_500_000) & UInt (Seek_Pre_Roll_Id, 80_000_000)
                            & Element (Audio_Id, Float_64 (Sampling_Id, 48_000.0) & UInt (Channels_Id, 2))));
      C : Builder := UInt (Timestamp_Id, 0);
   begin
      C.Append (Simple (1, 0, Key_Frame));
      Result.Packets.Append (Expected_Packet'(1, 0, 40 * Ms, True, False, Key_Frame));
      C.Append (Simple (2, 0, Audio (20, 5)));
      Result.Packets.Append (Expected_Packet'(2, 0, -1, True, False, Audio (20, 5)));
      C.Append (Simple (1, 40, Delta_1, Key => False));
      Result.Packets.Append (Expected_Packet'(1, 40 * Ms, 40 * Ms, False, False, Delta_1));
      C.Append (Simple (2, 20, Audio (18, 6)));
      Result.Packets.Append (Expected_Packet'(2, 20 * Ms, -1, True, False, Audio (18, 6)));
      C.Append (Simple (1, 80, Delta_2, Key => False, Discardable => True));
      Result.Packets.Append (Expected_Packet'(1, 80 * Ms, 40 * Ms, False, True, Delta_2));
      declare
         Info    : constant Builder := Element (Info_Id, UInt (Scale_Id, Ms) & Float_64 (Duration_Id, 120.0));
         Cluster : constant Builder := Element (Cluster_Id, C);
         Head    : constant Builder := Element (Seek_Head_Id, Seek (Cues_Id, 0), Size_Length => 2);
         P_Cluster : constant Natural := Length (Head) + Length (Info) + Length (Tracks);
         P_Cues  : constant Natural := P_Cluster + Length (Cluster);
         Cues    : constant Builder :=
           Element (Cues_Id,
                    Element (Cue_Point_Id,
                             UInt (Cue_Time_Id, 0)
                             & Element (Cue_Positions_Id, UInt (Cue_Track_Id, 1)
                                        & UInt (Cue_Cluster_Id, U64 (P_Cluster), 8))));
      begin
         Result.File := Header ("webm", Doc_Read => 2)
           & Element (Segment_Id,
                      Element (Seek_Head_Id, Seek (Cues_Id, P_Cues), Size_Length => 2) & Info & Tracks & Cluster
                      & Cues);
      end;
      return Result;
   end WebM_VP8_Opus;

end Videolib_Fixtures.Matroska_Set;
