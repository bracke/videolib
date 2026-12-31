with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;
with Videolib.Internal.Video_Tags;
with Videolib.Internal.Wave_Formats;
with Videolib.Colour;
with Videolib.Frames;
with Videolib.Pixel_Formats;
with Videolib.Internal.Audio_Lead;
with Videolib.Internal.Ebml;
with Videolib.Internal.Packet_Bridge;
with Zlib;

package body Videolib.Internal.Containers.Matroska is

   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;
   use type Interfaces.Integer_64;
   use type Videolib.Tracks.Track_Kind;
   use Ada.Strings.Unbounded;
   use Videolib.Diagnostics;

   subtype U32 is Interfaces.Unsigned_32;
   subtype U64 is Interfaces.Unsigned_64;
   subtype Integer_64 is Interfaces.Integer_64;

   ----------------------------------------------------------------------------------------------------------
   --  Element IDs (RFC 8794 section 11, RFC 9559 section 5).
   ----------------------------------------------------------------------------------------------------------

   EBML_Header          : constant U32 := 16#1A45DFA3#;
   EBML_Version         : constant U32 := 16#4286#;
   EBML_Read_Version    : constant U32 := 16#42F7#;
   EBML_Max_Id_Length   : constant U32 := 16#42F2#;
   EBML_Max_Size_Length : constant U32 := 16#42F3#;
   Doc_Type             : constant U32 := 16#4282#;
   Doc_Type_Read        : constant U32 := 16#4285#;
   Void_Id              : constant U32 := 16#EC#;
   CRC_Id               : constant U32 := 16#BF#;

   Segment_Id     : constant U32 := 16#18538067#;
   Seek_Head_Id   : constant U32 := 16#114D9B74#;
   Seek_Id        : constant U32 := 16#4DBB#;
   Seek_ID_Id     : constant U32 := 16#53AB#;
   Seek_Pos_Id    : constant U32 := 16#53AC#;
   Info_Id        : constant U32 := 16#1549A966#;
   Scale_Id       : constant U32 := 16#2AD7B1#;
   Duration_Id    : constant U32 := 16#4489#;
   Title_Id       : constant U32 := 16#7BA9#;
   Tracks_Id      : constant U32 := 16#1654AE6B#;
   Track_Entry_Id : constant U32 := 16#AE#;
   Cluster_Id     : constant U32 := 16#1F43B675#;
   Cues_Id        : constant U32 := 16#1C53BB6B#;
   Chapters_Id    : constant U32 := 16#1043A770#;
   Tags_Id        : constant U32 := 16#1254C367#;
   Attachments_Id : constant U32 := 16#1941A469#;

   --  Cluster children.
   Timestamp_Id      : constant U32 := 16#E7#;
   Simple_Block_Id   : constant U32 := 16#A3#;
   Block_Group_Id    : constant U32 := 16#A0#;
   Block_Id          : constant U32 := 16#A1#;
   Block_Duration_Id : constant U32 := 16#9B#;
   Discard_Padding_Id : constant U32 := 16#75A2#;
   Reference_Id      : constant U32 := 16#FB#;
   Encrypted_Id      : constant U32 := 16#AF#;
   Additions_Id      : constant U32 := 16#75A1#;
   Block_More_Id     : constant U32 := 16#A6#;
   Add_Id_Id         : constant U32 := 16#EE#;
   Additional_Id     : constant U32 := 16#A5#;

   --  The deepest element the parsers descend to (Segment, Tracks, TrackEntry, ContentEncodings,
   --  ContentEncoding, ContentCompression, leaf).
   Deepest : constant := 7;

   --  Bytes charged per index entry, and per kept metadata item besides its text.
   Entry_Cost   : constant := 48;
   Tag_Overhead : constant := 64;

   function Is_Segment_Level (Id : U32) return Boolean is
     (Id in Seek_Head_Id | Info_Id | Tracks_Id | Cluster_Id | Cues_Id | Chapters_Id | Tags_Id | Attachments_Id
          | EBML_Header | Segment_Id);

   ----------------------------------------------------------------------------------------------------------
   --  CRC-32 (RFC 8794 section 11.3.1: ISO 3309, reflected polynomial 16#EDB88320#, stored little-endian).
   ----------------------------------------------------------------------------------------------------------

   type CRC_Table is array (U32 range 0 .. 255) of U32;

   function Make_Table return CRC_Table is
      T : CRC_Table;
      C : U32;
   begin
      for N in T'Range loop
         C := N;
         for K in 1 .. 8 loop
            C := (if (C and 1) = 1 then 16#EDB88320# xor Interfaces.Shift_Right (C, 1)
                  else Interfaces.Shift_Right (C, 1));
         end loop;
         T (N) := C;
      end loop;
      return T;
   end Make_Table;

   Table : constant CRC_Table := Make_Table;

   procedure Update_CRC (CRC : in out U32; Data : Byte_Array) is
   begin
      for B of Data loop
         CRC := Table ((CRC xor U32 (B)) and 16#FF#) xor Interfaces.Shift_Right (CRC, 8);
      end loop;
   end Update_CRC;

   ----------------------------------------------------------------------------------------------------------
   --  Element headers.
   ----------------------------------------------------------------------------------------------------------

   --  One element.
   --  @field Id Its ID with marker bits.
   --  @field Start The offset of its ID.
   --  @field Data The offset of its data.
   --  @field Size The data size (0 when unknown).
   --  @field Unknown Whether the size is unknown.
   --  @field Stop The end of its data (for an unknown size, the parent's end).
   type Element is record
      Id      : U32 := 0;
      Start   : Byte_Count := 0;
      Data    : Byte_Count := 0;
      Size    : Byte_Count := 0;
      Unknown : Boolean := False;
      Stop    : Byte_Count := 0;
   end record;

   --  The byte at Offset through the cache; End_Of_Stream at the end of the source.
   procedure Fetch
     (D      : in out Matroska_Demuxer;
      Env    : in out Environment;
      Offset : Byte_Count;
      Value  : out Byte;
      Status : out Status_Code)
   is
      C : Read_Cache renames D.Cache;
   begin
      Value := 0;
      if Offset < C.Start or else Offset >= C.Start + Byte_Count (C.Length) then
         declare
            Last : Byte_Offset;
         begin
            Read_Some (Env, Offset, C.Data, Last, Status);
            if Status /= Ok then
               C.Length := 0;
               return;
            end if;
            C.Start := Offset;
            C.Length := Last;
            if Last < C.Data'First then
               Status := End_Of_Stream;
               return;
            end if;
         end;
      end if;
      Value := C.Data (C.Data'First + Byte_Offset (Offset - C.Start));
      Status := Ok;
   end Fetch;

   function Source_End (Env : Environment) return Byte_Count is
     (if Videolib.Sources.Size_Known (Env.Source.all) then Videolib.Sources.Size (Env.Source.all)
      else Byte_Count'Last);

   --  Read the element header at Offset inside a parent ending at Limit. Status is End_Of_Stream when the
   --  source ends exactly at Offset.
   procedure Read_Element
     (D             : in out Matroska_Demuxer;
      Env           : in out Environment;
      Offset        : Byte_Count;
      Limit         : Byte_Count;
      Item          : out Element;
      Status        : out Status_Code;
      Depth         : Positive;
      Allow_Unknown : Boolean := False)
   is
      Head   : Byte_Array (1 .. 12);
      Count  : Byte_Offset := 0;
      Id_Len, Size_Len : Natural;
      Size   : U64;
      Unknown : Boolean;

      procedure Bad (Code : Diagnostic_Code; Detail : String) is
      begin
         Add (Env.Diagnostics, Code, Detail => Detail, Offset => Long_Long_Integer (Offset));
         Status := Malformed;
      end Bad;

      procedure Take (Need : Byte_Offset) is
      begin
         while Count < Need loop
            if Offset + Byte_Count (Count) >= Limit then
               Bad (Ebml_Bad_Size, "element header crosses its parent's end");
               return;
            end if;
            Fetch (D, Env, Offset + Byte_Count (Count), Head (Count + 1), Status);
            if Status = End_Of_Stream then
               Status := (if Count = 0 then End_Of_Stream else Truncated);
               if Status = Truncated then
                  Add (Env.Diagnostics, Generic_Truncated, Detail => "element header incomplete",
                       Offset => Long_Long_Integer (Offset));
               end if;
               return;
            elsif Status /= Ok then
               return;
            end if;
            Count := Count + 1;
         end loop;
      end Take;
   begin
      Item := (Start => Offset, others => <>);
      Status := Ok;
      if Depth > Natural'Min (Env.Bounds.Max_Parse_Depth, Deepest + 1) then
         Add (Env.Diagnostics, Depth_Limit, Detail => "EBML nesting beyond the limit",
              Offset => Long_Long_Integer (Offset));
         Status := Over_Limit;
         return;
      end if;
      Work_Budget.Charge (Env.Work, 1, Status);
      if Status /= Ok then
         return;
      end if;
      Take (1);
      if Status /= Ok then
         return;
      end if;
      Id_Len := Ebml.Vint_Length (Head (1));
      if Id_Len = 0 or else Id_Len > 4 then
         Bad (Ebml_Bad_Vint, "invalid element ID");
         return;
      end if;
      Take (Byte_Offset (Id_Len) + 1);
      if Status /= Ok then
         return;
      end if;
      Size_Len := Ebml.Vint_Length (Head (Byte_Offset (Id_Len) + 1));
      if Size_Len = 0 then
         Bad (Ebml_Bad_Vint, "invalid element size");
         return;
      end if;
      Take (Byte_Offset (Id_Len + Size_Len));
      if Status /= Ok then
         return;
      end if;
      declare
         Id     : U32 := 0;
         Length : Natural;
         Complete : Boolean;
      begin
         Ebml.Read_Id (Head (1 .. Byte_Offset (Id_Len)), 1, Id, Length, Complete);
         if not Complete or else Length /= Id_Len then
            Bad (Ebml_Bad_Vint, "invalid element ID");
            return;
         end if;
         Item.Id := Id;
      end;
      Ebml.Decode_Size (Head (Byte_Offset (Id_Len) + 1 .. Byte_Offset (Id_Len + Size_Len)), Size, Unknown);
      Item.Data := Offset + Byte_Count (Id_Len + Size_Len);
      if Unknown then
         if not Allow_Unknown then
            Add (Env.Diagnostics, Ebml_Unknown_Size_Not_Allowed, Detail => "unknown size on a sized element",
                 Offset => Long_Long_Integer (Offset));
            Status := Malformed;
            return;
         end if;
         Item.Unknown := True;
         Item.Stop := Limit;
         return;
      end if;
      if Size > U64 (Byte_Count'Last / 2) or else Item.Data + Byte_Count (Size) > Limit then
         if Limit >= Source_End (Env) and then Item.Data + Byte_Count'Min (Byte_Count (Size), Byte_Count'Last / 2)
           > Source_End (Env)
         then
            Add (Env.Diagnostics, Generic_Truncated, Detail => "element continues beyond the end of the source",
                 Offset => Long_Long_Integer (Offset));
            Status := Truncated;
         else
            Bad (Ebml_Bad_Size, "element exceeds its parent");
         end if;
         return;
      end if;
      Item.Size := Byte_Count (Size);
      Item.Stop := Item.Data + Item.Size;
   end Read_Element;

   ----------------------------------------------------------------------------------------------------------
   --  Leaf values.
   ----------------------------------------------------------------------------------------------------------

   procedure Unsigned_Of (Env : in out Environment; E : Element; Value : out U64; Status : out Status_Code) is
   begin
      Value := 0;
      if E.Size > 8 then
         Add (Env.Diagnostics, Ebml_Bad_Size, Detail => "integer element longer than 8 bytes",
              Offset => Long_Long_Integer (E.Start));
         Status := Malformed;
         return;
      end if;
      declare
         Buf : Byte_Array (1 .. Byte_Offset (E.Size));
      begin
         Read_Exact (Env, E.Data, Buf, Status);
         if Status = Ok then
            Value := Ebml.Unsigned_Value (Buf);
         end if;
      end;
   end Unsigned_Of;

   --  A signed integer element (two's complement, big-endian, RFC 8794 §7.1).
   procedure Signed_Of (Env : in out Environment; E : Element; Value : out Tick; Status : out Status_Code) is
      Raw : U64;
   begin
      Value := 0;
      Unsigned_Of (Env, E, Raw, Status);
      if Status /= Ok or else E.Size = 0 then
         return;
      end if;
      declare
         Bits : constant Natural := 8 * Natural (E.Size);
      begin
         if Bits = 64 and then Raw = 2 ** 63 then
            --  -2**63 lies outside Tick, whose range is symmetric.
            Add (Env.Diagnostics, Ebml_Bad_Size, Detail => "signed integer -2**63 out of range",
                 Offset => Long_Long_Integer (E.Start));
            Status := Malformed;
         elsif Bits = 64 then
            Value := (if Raw > 2 ** 63 then -Tick (not Raw) - 1 else Tick (Raw));
         elsif Raw >= U64 (2) ** (Bits - 1) then
            Value := Tick (Raw) - Tick (U64 (2) ** Bits);
         else
            Value := Tick (Raw);
         end if;
      end;
   end Signed_Of;

   procedure Float_Of (Env : in out Environment; E : Element; Value : out Long_Float; Status : out Status_Code) is
      Valid : Boolean;
   begin
      Value := 0.0;
      if E.Size not in 0 | 4 | 8 then
         Add (Env.Diagnostics, Ebml_Bad_Size, Detail => "float element of invalid length",
              Offset => Long_Long_Integer (E.Start));
         Status := Malformed;
         return;
      end if;
      declare
         Buf : Byte_Array (1 .. Byte_Offset (E.Size));
      begin
         Read_Exact (Env, E.Data, Buf, Status);
         if Status /= Ok then
            return;
         end if;
         Ebml.Float_Value (Buf, Value, Valid);
         if not Valid then
            Add (Env.Diagnostics, Ebml_Bad_Size, Warning, "float element not finite; ignored",
                 Offset => Long_Long_Integer (E.Start));
            Value := 0.0;
         end if;
      end;
   end Float_Of;

   --  How a flat picture is turned: the pose turns it about the vertical axis first, which mirrors it, and then
   --  counter-clockwise (RFC 9559, ProjectionPoseRoll). Upright for a pose that isn't one of ours.
   function Turn_Of (Projection : U64; Yaw, Pitch, Roll : Long_Float) return Videolib.Frames.Orientation is
      use Videolib.Frames;
      Clockwise : constant Long_Float := (if Roll > 0.0 then 360.0 - Roll else -Roll);
      Quarters  : Natural;
   begin
      if Projection /= 0 or else Pitch /= 0.0 or else abs Yaw not in 0.0 | 180.0 or else abs Roll > 360.0 then
         return Upright;
      end if;
      Quarters := Natural (Clockwise / 90.0);
      if abs (Clockwise - 90.0 * Long_Float (Quarters)) > 0.5 then
         return Upright;
      end if;
      return Orientation'Val (Quarters mod 4 + (if Yaw = 0.0 then 0 else 4));
   end Turn_Of;

   --  Essential strings (DocType, CodecID) are never cut: longer ones are refused instead.
   Essential_Length : constant := 128;

   --  A string element, bounded by Max_Metadata_Field (or, when Essential, refused beyond Essential_Length)
   --  and validated as UTF-8.
   procedure Text_Of
     (Env       : in out Environment;
      E         : Element;
      Text      : out Unbounded_String;
      Status    : out Status_Code;
      Essential : Boolean := False)
   is
      Length : constant Byte_Count :=
        (if Essential then E.Size else Byte_Count'Min (E.Size, Env.Bounds.Max_Metadata_Field));
   begin
      if Essential and then E.Size > Essential_Length then
         Text := Null_Unbounded_String;
         Add (Env.Diagnostics, Ebml_Bad_Size, Detail => "identifier string too long",
              Offset => Long_Long_Integer (E.Start));
         Status := Malformed;
         return;
      end if;
      Text := Null_Unbounded_String;
      Status := Ok;
      if Length = 0 then
         return;
      end if;
      declare
         Buf  : Byte_Array (1 .. Byte_Offset (Length));
         Last : Byte_Offset := Buf'Last;
      begin
         Read_Exact (Env, E.Data, Buf, Status);
         if Status /= Ok then
            return;
         end if;
         while Last >= Buf'First and then Buf (Last) = 0 loop
            Last := Last - 1;
         end loop;
         declare
            Raw : String (1 .. Natural (Last));
         begin
            for I in Raw'Range loop
               Raw (I) := Character'Val (Buf (Byte_Offset (I)));
               if Essential and then Buf (Byte_Offset (I)) not in 16#20# .. 16#7E# then
                  Add (Env.Diagnostics, Ebml_Bad_Size, Detail => "identifier string not printable ASCII",
                       Offset => Long_Long_Integer (E.Start));
                  Status := Malformed;
                  return;
               end if;
            end loop;
            Text := To_Unbounded_String (if Essential then Raw else Clean_Text (Env, Raw));
         end;
      end;
      if E.Size > Length then
         Add (Env.Diagnostics, Field_Truncated, Warning, "text longer than Max_Metadata_Field",
              Offset => Long_Long_Integer (E.Start));
      end if;
   end Text_Of;

   --  A binary element of at most Max bytes; Too_Long when it is longer (nothing is read then).
   procedure Binary_Of
     (Env      : in out Environment;
      E        : Element;
      Max      : Byte_Count;
      Data     : out Byte_Vectors.Vector;
      Too_Long : out Boolean;
      Status   : out Status_Code) is
   begin
      Data.Clear;
      Too_Long := E.Size > Max;
      Status := Ok;
      if Too_Long or else E.Size = 0 then
         return;
      end if;
      declare
         Buf : Byte_Array (1 .. Byte_Offset (E.Size));
      begin
         Read_Exact (Env, E.Data, Buf, Status);
         if Status = Ok then
            for B of Buf loop
               Data.Append (B);
            end loop;
         end if;
      end;
   end Binary_Of;

   --  Verify a CRC-32 element that is the first child of Parent, when Parent's remaining data is at most
   --  Bound bytes.
   procedure Verify_CRC
     (Env    : in out Environment;
      Parent : Element;
      C      : Element;
      Bound  : Byte_Count;
      Status : out Status_Code)
   is
      Stored : U64;
      CRC    : U32 := 16#FFFF_FFFF#;
      Pos    : Byte_Count := C.Stop;
   begin
      Status := Ok;
      if C.Size /= 4 then
         Add (Env.Diagnostics, Ebml_Bad_Size, Detail => "CRC-32 element not 4 bytes",
              Offset => Long_Long_Integer (C.Start));
         Status := Malformed;
         return;
      elsif Parent.Unknown or else Parent.Stop - C.Stop > Bound then
         Add (Env.Diagnostics, Ebml_Crc_Mismatch, Information, "CRC-32 not verified: element beyond the bound",
              Offset => Long_Long_Integer (C.Start));
         return;
      end if;
      declare
         Buf : Byte_Array (1 .. 4);
      begin
         Read_Exact (Env, C.Data, Buf, Status);
         if Status /= Ok then
            return;
         end if;
         --  Little-endian.
         Stored := U64 (Buf (1)) + 256 * U64 (Buf (2)) + 65_536 * U64 (Buf (3)) + 16_777_216 * U64 (Buf (4));
      end;
      while Pos < Parent.Stop loop
         declare
            N   : constant Byte_Count := Byte_Count'Min (65_536, Parent.Stop - Pos);
            Buf : Byte_Array (1 .. Byte_Offset (N));
         begin
            Work_Budget.Charge (Env.Work, Natural_64 (N), Status);
            if Status /= Ok then
               return;
            end if;
            Read_Exact (Env, Pos, Buf, Status);
            if Status /= Ok then
               return;
            end if;
            Update_CRC (CRC, Buf);
            Pos := Pos + N;
         end;
      end loop;
      if U64 (CRC xor 16#FFFF_FFFF#) /= Stored then
         Add (Env.Diagnostics, Ebml_Crc_Mismatch, Detail => "CRC-32 mismatch", Offset => Long_Long_Integer (C.Start));
         Status := Integrity_Error;
      end if;
   end Verify_CRC;

   ----------------------------------------------------------------------------------------------------------
   --  Metadata parsing.
   ----------------------------------------------------------------------------------------------------------

   --  What Open collects before building the description.
   type Pending_Tag is record
      UID   : U64 := 0;
      Name  : Unbounded_String;
      Value : Unbounded_String;
   end record;

   package Pending_Tag_Vectors is new Ada.Containers.Vectors (Positive, Pending_Tag);

   --  A SeekHead entry.
   type Seek_Entry is record
      Id       : U32 := 0;
      Position : Byte_Count := 0;
   end record;

   package Seek_Vectors is new Ada.Containers.Vectors (Positive, Seek_Entry);

   package Offset_Vectors is new Ada.Containers.Vectors (Positive, Byte_Count);

   type Collection is record
      Info_Seen, Tracks_Seen, Tags_Seen, Chapters_Seen, Attachments_Seen, Cues_Seen : Boolean := False;
      Tags          : Pending_Tag_Vectors.Vector;
      Seeks         : Seek_Vectors.Vector;
      Visited       : Offset_Vectors.Vector;
      Metadata_Used : Byte_Count := 0;
      Metadata_Full : Boolean := False;
      Duration      : Long_Float := 0.0;
      Has_Duration  : Boolean := False;
   end record;

   --  Charge one metadata item; False (with a warning, once) when Max_Metadata_Bytes is exhausted.
   function Admit (Env : in out Environment; G : in out Collection; Bytes : Natural) return Boolean is
   begin
      if G.Metadata_Full then
         return False;
      elsif G.Metadata_Used + Byte_Count (Bytes) + Tag_Overhead > Env.Bounds.Max_Metadata_Bytes then
         G.Metadata_Full := True;
         Add (Env.Diagnostics, Metadata_Limit, Warning, "Matroska metadata beyond Max_Metadata_Bytes ignored");
         return False;
      end if;
      G.Metadata_Used := G.Metadata_Used + Byte_Count (Bytes) + Tag_Overhead;
      return True;
   end Admit;

   --  The codec of a CodecID.
   function Codec_Of (Id : String; Codec_Data : Byte_Vectors.Vector) return Codec_Id is
      function Starts (Prefix : String) return Boolean is
        (Id'Length >= Prefix'Length and then Id (Id'First .. Id'First + Prefix'Length - 1) = Prefix);
   begin
      if Id = "V_UNCOMPRESSED" then
         return Raw_Video;
      elsif Id = "V_MJPEG" then
         return MJPEG;
      elsif Id = "V_VP8" then
         return VP8;
      elsif Id = "V_VP9" then
         return VP9;
      elsif Id = "V_AV1" then
         return AV1;
      elsif Id = "V_PRORES" then
         return ProRes;
      elsif Id = "V_FFV1" then
         return FFV1;
      elsif Id = "V_MPEG1" then
         return MPEG1_Video;
      elsif Id = "V_MPEG2" then
         return MPEG2_Video;
      elsif Id = "V_MPEG4/ISO/AVC" then
         return AVC;
      elsif Id = "V_MPEGH/ISO/HEVC" then
         return HEVC;
      elsif Id = "V_THEORA" then
         return Theora;
      elsif Id = "V_MPEG4/MS/V3" then
         return MS_MPEG4_V3;
      elsif Starts ("V_MPEG4/ISO/") then
         return MPEG4_Part2;
      elsif Id = "V_MS/VFW/FOURCC" then
         declare
            Tag : constant String := Videolib.Internal.Video_Tags.Tag_Of (Codec_Data);
         begin
            if Tag /= "" then
               return Videolib.Internal.Video_Tags.Codec_Of (Tag);
            end if;
         end;
         return Other_Video;
      elsif Id = "V_QUICKTIME" then
         --  The sample description of a QuickTime file: its size, then the name of the format. Only formats that need
         --  no more than their name are taken.
         declare
            From   : constant Natural := (if Natural (Codec_Data.Length) >= 86 then 4 else 0);
            Tag    : String (1 .. 4);
            Result : Codec_Id;
         begin
            if Natural (Codec_Data.Length) >= From + 4 then
               for K in Tag'Range loop
                  Tag (K) := Character'Val (Codec_Data.Element (From + K - 1));
               end loop;
               Result := Videolib.Internal.Video_Tags.Codec_Of (Tag);
               if Result in Videolib.ProRes | Videolib.VC3 | MJPEG | H263 | MPEG1_Video | MPEG2_Video then
                  return Result;
               end if;
            end if;
         end;
         return Other_Video;
      elsif Starts ("V_") then
         return Other_Video;
      elsif Starts ("A_PCM/") then
         return PCM_Audio;
      elsif Id = "A_AAC" or else Starts ("A_AAC/") then
         return AAC;
      elsif Id = "A_MPEG/L3" then
         return MP3;
      elsif Id = "A_MPEG/L2" then
         return MP2;
      elsif Id = "A_MPEG/L1" then
         return MP1;
      elsif Id = "A_OPUS" then
         return Opus;
      elsif Id = "A_VORBIS" then
         return Vorbis;
      elsif Id = "A_FLAC" then
         return FLAC;
      elsif Id = "A_AC3" then
         return AC3;
      elsif Id = "A_EAC3" then
         return EAC3;
      elsif Id = "A_DTS" or else Starts ("A_DTS/") then
         return DTS;
      elsif Id = "A_TRUEHD" then
         return TrueHD;
      elsif Id = "A_MLP" then
         return MLP;
      elsif Id = "A_ALAC" then
         return ALAC;
      elsif Id = "A_TTA1" then
         return TTA;
      elsif Id = "A_WAVPACK4" then
         return WavPack;
      elsif Id = "A_MS/ACM" then
         return Videolib.Internal.Wave_Formats.Codec_Of (Codec_Data);
      elsif Starts ("A_") then
         return Other_Audio;
      elsif Id = "S_TEXT/UTF8" then
         return Text_UTF8;
      elsif Id = "S_TEXT/WEBVTT" or else Starts ("D_WEBVTT/") then
         return WebVTT;
      elsif Id in "S_TEXT/SSA" | "S_TEXT/ASS" | "S_SSA" | "S_ASS" then
         return Styled_Subtitle;
      elsif Id = "S_HDMV/PGS" then
         return PGS_Subtitle;
      elsif Id = "S_VOBSUB" then
         return DVD_Subtitle;
      elsif Id = "S_DVBSUB" then
         return DVB_Subtitle;
      elsif Starts ("S_") then
         return Other_Subtitle;
      end if;
      return Unknown_Codec;
   end Codec_Of;

   --  Whether WebM allows a codec (WebM container guidelines: VP8, VP9, AV1, Vorbis, Opus, WebVTT).
   function WebM_Allows (Codec : Codec_Id) return Boolean is
     (Codec in VP8 | VP9 | AV1 | Vorbis | Opus | WebVTT);

   --  Parse one TrackEntry.
   procedure Parse_Track
     (D      : in out Matroska_Demuxer;
      Env    : in out Environment;
      Entry_E : Element;
      Info   : in out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      Track  : Videolib.Tracks.Track_Info;
      State  : Track_State;
      Number : U64 := 0;
      Kind_Code : U64 := 0;
      Codec_Text : Unbounded_String;
      Language   : Unbounded_String := To_Unbounded_String ("eng");
      BCP47      : Unbounded_String;
      Enabled, Default : U64 := 1;
      Forced     : U64 := 0;
      Pixel_W, Pixel_H : U64 := 0;
      Display_W, Display_H : U64 := 0;
      Display_Unit : U64 := 0;
      Crop_L, Crop_R, Crop_T, Crop_B : U64 := 0;
      Colour_Space : Unbounded_String;
      Space_Given : Boolean := False;
      Interlace  : U64 := 0;
      Order      : U64 := 2;
      Alpha_Mode : U64 := 0;
      Matrix, Primaries, Transfer : U64 := 2;
      Range_Code : U64 := 0;
      Siting_H, Siting_V : U64 := 0;
      Max_Content, Max_Average : U64 := 0;
      Content_Given   : Boolean := False;
      Mastering       : array (0 .. 9) of Long_Float := [others => 0.0];
      Mastering_Given : array (0 .. 9) of Boolean := [others => False];
      Projection : U64 := 0;
      Pose       : array (0 .. 2) of Long_Float := [others => 0.0];   --  yaw, pitch and roll in degrees
      Bits       : U64 := 0;
      Sampling   : Long_Float := 8_000.0;
      Channels   : U64 := 1;
      Bit_Depth  : U64 := 0;
      Is_Audio_Given : Boolean := False;
      Encodings  : Natural := 0;
      Compressed, Encrypted, Unsupported_Encoding : Boolean := False;
      Too_Long   : Boolean;
      Private_Too_Long : Boolean := False;

      procedure Children (Parent : Element; Depth : Positive);

      procedure Children (Parent : Element; Depth : Positive) is
         Pos : Byte_Count := Parent.Data;
         C   : Element;
         V   : U64;
      begin
         while Pos < Parent.Stop loop
            Read_Element (D, Env, Pos, Parent.Stop, C, Status, Depth);
            if Status /= Ok then
               if Status = End_Of_Stream then
                  Status := Truncated;
               end if;
               return;
            end if;
            case C.Id is
               when 16#D7# =>
                  Unsigned_Of (Env, C, Number, Status);
               when 16#73C5# =>
                  Unsigned_Of (Env, C, State.UID, Status);
               when 16#83# =>
                  Unsigned_Of (Env, C, Kind_Code, Status);
               when 16#B9# =>
                  Unsigned_Of (Env, C, Enabled, Status);
               when 16#88# =>
                  Unsigned_Of (Env, C, Default, Status);
               when 16#55AA# =>
                  Unsigned_Of (Env, C, Forced, Status);
               when 16#23E383# =>
                  Unsigned_Of (Env, C, V, Status);
                  if Status = Ok then
                     State.Default_Duration := (if V > U64 (Natural_64'Last) then 0 else Natural_64 (V));
                  end if;
               when 16#536E# =>
                  Text_Of (Env, C, Track.Name, Status);
               when 16#22B59C# =>
                  Text_Of (Env, C, Language, Status);
               when 16#22B59D# =>
                  Text_Of (Env, C, BCP47, Status);
               when 16#86# =>
                  Text_Of (Env, C, Codec_Text, Status, Essential => True);
               when 16#63A2# =>
                  Binary_Of (Env, C, Env.Bounds.Max_Metadata_Field, Track.Codec_Private, Too_Long, Status);
                  if Too_Long then
                     Private_Too_Long := True;
                     Add (Env.Diagnostics, Metadata_Limit, Warning, "CodecPrivate beyond Max_Metadata_Field",
                          Offset => Long_Long_Integer (C.Start));
                  end if;
               when 16#56AA# =>
                  Unsigned_Of (Env, C, V, Status);
                  if Status = Ok and then V <= U64 (Tick'Last) then
                     Track.Audio.Delay_Known := True;
                     Track.Audio.Codec_Delay := Tick (V);
                  end if;
               when 16#E0# | 16#55B0# | 16#55D0# | 16#7670# | 16#E1# | 16#6D80# | 16#6240# | 16#5034# =>
                  --  Video, Colour, MasteringMetadata, Projection, Audio, ContentEncodings, ContentEncoding,
                  --  ContentCompression.
                  if C.Id = 16#E1# then
                     Is_Audio_Given := True;
                  elsif C.Id = 16#6240# then
                     Encodings := Encodings + 1;
                  elsif C.Id = 16#5034# then
                     --  Without a ContentCompAlgo it is zlib.
                     Compressed := True;
                     State.Deflated := True;
                  end if;
                  Children (C, Depth + 1);
               when 16#B0# =>
                  Unsigned_Of (Env, C, Pixel_W, Status);
               when 16#BA# =>
                  Unsigned_Of (Env, C, Pixel_H, Status);
               when 16#54B0# =>
                  Unsigned_Of (Env, C, Display_W, Status);
               when 16#54BA# =>
                  Unsigned_Of (Env, C, Display_H, Status);
               when 16#54B2# =>
                  Unsigned_Of (Env, C, Display_Unit, Status);
               when 16#54AA# =>
                  Unsigned_Of (Env, C, Crop_B, Status);
               when 16#54BB# =>
                  Unsigned_Of (Env, C, Crop_T, Status);
               when 16#54CC# =>
                  Unsigned_Of (Env, C, Crop_L, Status);
               when 16#54DD# =>
                  Unsigned_Of (Env, C, Crop_R, Status);
               when 16#9A# =>
                  Unsigned_Of (Env, C, Interlace, Status);
               when 16#9D# =>
                  Unsigned_Of (Env, C, Order, Status);
               when 16#2EB524# =>
                  Space_Given := True;
                  if C.Size = 4 then
                     declare
                        Buf : Byte_Array (1 .. 4);
                     begin
                        Read_Exact (Env, C.Data, Buf, Status);
                        if Status = Ok then
                           for B of Buf loop
                              Append (Colour_Space, Character'Val (B));
                           end loop;
                        end if;
                     end;
                  end if;
               when 16#53C0# =>
                  Unsigned_Of (Env, C, Alpha_Mode, Status);
               when 16#55B1# =>
                  Unsigned_Of (Env, C, Matrix, Status);
               when 16#55B2# =>
                  Unsigned_Of (Env, C, Bits, Status);
               when 16#55B7# =>
                  Unsigned_Of (Env, C, Siting_H, Status);
               when 16#55B8# =>
                  Unsigned_Of (Env, C, Siting_V, Status);
               when 16#55B9# =>
                  Unsigned_Of (Env, C, Range_Code, Status);
               when 16#55BA# =>
                  Unsigned_Of (Env, C, Transfer, Status);
               when 16#55BB# =>
                  Unsigned_Of (Env, C, Primaries, Status);
               when 16#55BC# =>
                  Unsigned_Of (Env, C, Max_Content, Status);
                  Content_Given := True;
               when 16#55BD# =>
                  Unsigned_Of (Env, C, Max_Average, Status);
                  Content_Given := True;
               when 16#55D1# .. 16#55DA# =>
                  --  Red, green, blue and white as x and y, then the highest and the lowest luminance.
                  Float_Of (Env, C, Mastering (Natural (C.Id - 16#55D1#)), Status);
                  Mastering_Given (Natural (C.Id - 16#55D1#)) := Status = Ok;
               when 16#7671# =>
                  Unsigned_Of (Env, C, Projection, Status);
               when 16#7673# .. 16#7675# =>
                  Float_Of (Env, C, Pose (Natural (C.Id - 16#7673#)), Status);
               when 16#B5# =>
                  Float_Of (Env, C, Sampling, Status);
               when 16#9F# =>
                  Unsigned_Of (Env, C, Channels, Status);
               when 16#6264# =>
                  Unsigned_Of (Env, C, Bit_Depth, Status);
               when 16#5033# =>
                  --  ContentEncodingType: 0 compression, 1 encryption.
                  Unsigned_Of (Env, C, V, Status);
                  if Status = Ok then
                     if V = 1 then
                        Encrypted := True;
                     elsif V /= 0 then
                        Unsupported_Encoding := True;
                     end if;
                  end if;
               when 16#5032# =>
                  --  ContentEncodingScope: only frame contents (1) is supported.
                  Unsigned_Of (Env, C, V, Status);
                  if Status = Ok and then V /= 1 then
                     Unsupported_Encoding := True;
                  end if;
               when 16#5035# =>
                  Encrypted := True;
               when 16#4254# =>
                  --  ContentCompAlgo: 0 is zlib and 3 header stripping; 1 bzlib and 2 lzo are not supported.
                  Unsigned_Of (Env, C, V, Status);
                  if Status = Ok then
                     State.Deflated := V = 0;
                     if V not in 0 | 3 then
                        Unsupported_Encoding := True;
                     end if;
                  end if;
               when 16#4255# =>
                  Binary_Of (Env, C, Env.Bounds.Max_Metadata_Field, State.Strip, Too_Long, Status);
                  if Too_Long then
                     Unsupported_Encoding := True;
                  end if;
               when CRC_Id =>
                  if C.Start = Parent.Data then
                     Verify_CRC (Env, Parent, C, Env.Bounds.Max_Metadata_Bytes, Status);
                  end if;
               when others =>
                  null;
            end case;
            if Status /= Ok then
               return;
            end if;
            Pos := C.Stop;
         end loop;
      end Children;

      Codec : Codec_Id;
   begin
      Status := Ok;
      Children (Entry_E, 3);
      if Status /= Ok then
         return;
      end if;
      if Encodings > 1 or else (Encodings = 1 and then not Compressed and then not Encrypted) then
         Unsupported_Encoding := True;
      end if;
      if Number = 0 or else Number > U64 (Natural_64'Last) then
         Add (Env.Diagnostics, Mkv_Bad_Track, Warning, "track without a valid TrackNumber ignored",
              Offset => Long_Long_Integer (Entry_E.Start));
         return;
      end if;
      for T of D.Tracks loop
         if T.Number = Number then
            Add (Env.Diagnostics, Mkv_Bad_Track, Warning, "duplicate TrackNumber ignored",
                 Offset => Long_Long_Integer (Entry_E.Start));
            return;
         end if;
      end loop;
      if Natural (D.Tracks.Length) >= Env.Bounds.Max_Tracks then
         Add (Env.Diagnostics, Track_Limit, Warning, "tracks beyond Max_Tracks ignored");
         return;
      end if;

      Codec := Codec_Of (To_String (Codec_Text), Track.Codec_Private);
      Track.Id := Track_Id (Natural (D.Tracks.Length) + 1);
      Track.Container_Number := Natural_64 (Number);
      Track.Codec := Codec;
      Track.Codec_Tag := Codec_Text;
      if Codec = FFV1 and then To_String (Codec_Text) = "V_MS/VFW/FOURCC" then
         --  The FFV1 configuration record follows the 40-byte BITMAPINFOHEADER; biSize counts the header with
         --  the extra bytes, as the codec mapping V_MS/VFW/FOURCC carries them.
         declare
            Header : constant Natural :=
              Natural (Track.Codec_Private.Element (0)) + 256 * Natural (Track.Codec_Private.Element (1))
              + 65_536 * Natural (Track.Codec_Private.Element (2));
            Rest   : Byte_Vectors.Vector;
         begin
            if Track.Codec_Private.Element (3) = 0 and then Header >= 40
              and then Header <= Natural (Track.Codec_Private.Length)
            then
               for I in 40 .. Header - 1 loop
                  Rest.Append (Track.Codec_Private.Element (I));
               end loop;
            else
               Add (Env.Diagnostics, Mkv_Bad_Track, Warning, "BITMAPINFOHEADER size out of range",
                    Track => Track.Id);
            end if;
            Track.Codec_Private := Rest;
         end;
      end if;
      Track.Language := (if Length (BCP47) > 0 then BCP47 else Language);
      Track.Enabled := Enabled /= 0;
      Track.Default := Default /= 0;
      Track.Forced := Forced /= 0;
      Track.Time_Base := Videolib.Timestamps.Nanoseconds;
      Track.Kind :=
        (case Kind_Code is
            when 1 => Videolib.Tracks.Video_Track,
            when 2 => Videolib.Tracks.Audio_Track,
            when 17 => Videolib.Tracks.Subtitle_Track,
            when others => Videolib.Tracks.Other_Track);
      State.Number := Number;
      State.Id := Track.Id;
      State.Intra := Track.Kind in Videolib.Tracks.Audio_Track | Videolib.Tracks.Subtitle_Track
        or else Codec in Raw_Video | MJPEG | FFV1 | Videolib.ProRes | Videolib.VC3;

      Track.Support := Ok;
      if Codec = Unknown_Codec then
         Add (Env.Diagnostics, Mkv_Unknown_Codec, Warning, "unknown CodecID " & To_String (Codec_Text),
              Track => Track.Id);
         Track.Support := Unsupported_Codec;
      end if;

      case Track.Kind is
         when Videolib.Tracks.Video_Track =>
            if Pixel_W = 0 or else Pixel_H = 0 or else Pixel_W > 65_535 or else Pixel_H > 65_535 then
               Add (Env.Diagnostics, Mkv_Bad_Track, Detail => "video track without a valid pixel size",
                    Track => Track.Id);
               Track.Support := Malformed;
            else
               declare
                  V : Videolib.Tracks.Video_Description renames Track.Video;
                  W : constant Natural := Natural (Pixel_W);
                  H : constant Natural := Natural (Pixel_H);
                  Vis_W : constant U64 := (if Crop_L + Crop_R < Pixel_W then Pixel_W - Crop_L - Crop_R else Pixel_W);
                  Vis_H : constant U64 := (if Crop_T + Crop_B < Pixel_H then Pixel_H - Crop_T - Crop_B else Pixel_H);
               begin
                  V.Size_Known := True;
                  V.Coded_Width := W;
                  V.Coded_Height := H;
                  if Display_W > 0 and then Display_H > 0 and then Display_W <= 65_535 and then Display_H <= 65_535
                  then
                     if Display_Unit = 0 then
                        V.Display_Known := True;
                        V.Display_Width := Natural (Display_W);
                        V.Display_Height := Natural (Display_H);
                     end if;
                     if Display_Unit in 0 | 3 then
                        declare
                           N : constant Positive_64 := Positive_64 (Display_W) * Positive_64 (Vis_H);
                           M : constant Positive_64 := Positive_64 (Display_H) * Positive_64 (Vis_W);
                           K : constant Positive_64 := Videolib.Timestamps.GCD (N, M);
                        begin
                           V.Aspect_Known := True;
                           V.Sample_Aspect := (N / K, M / K);
                        end;
                     end if;
                  end if;
                  V.Scan := (case Interlace is
                                when 1 => Videolib.Tracks.Interlaced,
                                when 2 => Videolib.Tracks.Progressive,
                                when others => Videolib.Tracks.Unknown_Scan);
                  --  FieldOrder: 6 and 14 for the lower field displayed first.
                  V.Top_First := Order not in 6 | 14;
                  V.Alpha := Alpha_Mode = 1;
                  if Bits in 1 .. 16 then
                     V.Bit_Depth := Natural (Bits);
                  end if;
                  if Matrix /= 2 and then Matrix <= 255 then
                     V.Colour.Matrix := Videolib.Colour.Matrix_From_Code (Natural (Matrix));
                     V.Colour.Matrix_Source := Videolib.Colour.From_Container;
                  end if;
                  if Primaries /= 2 and then Primaries <= 255 then
                     V.Colour.Primaries := Videolib.Colour.Primaries_From_Code (Natural (Primaries));
                     V.Colour.Primaries_Source := Videolib.Colour.From_Container;
                  end if;
                  if Transfer /= 2 and then Transfer <= 255 then
                     V.Colour.Transfer := Videolib.Colour.Transfer_From_Code (Natural (Transfer));
                     V.Colour.Transfer_Source := Videolib.Colour.From_Container;
                  end if;
                  if Range_Code in 1 | 2 then
                     V.Colour.Sample_Range :=
                       (if Range_Code = 1 then Videolib.Colour.Limited_Range else Videolib.Colour.Full_Range);
                     V.Colour.Range_Source := Videolib.Colour.From_Container;
                  end if;
                  if Content_Given then
                     V.Light.Content :=
                       (True, Natural (U64'Min (Max_Content, 65_535)), Natural (U64'Min (Max_Average, 65_535)));
                  end if;
                  if (for all Given of Mastering_Given => Given)
                    and then (for all I in 0 .. 7 => Mastering (I) in 0.0 .. 1.0)
                    and then Mastering (8) in 0.0 .. 100_000.0 and then Mastering (9) in 0.0 .. 100_000.0
                  then
                     declare
                        function Point (I : Natural) return Videolib.Colour.Chromaticity is
                          (X => Natural (Mastering (I) * 50_000.0), Y => Natural (Mastering (I + 1) * 50_000.0));
                     begin
                        V.Light.Mastering :=
                          (Known   => True,
                           Red     => Point (0),
                           Green   => Point (2),
                           Blue    => Point (4),
                           White   => Point (6),
                           Maximum => Natural_64 (Mastering (8) * 10_000.0),
                           Minimum => Natural_64 (Mastering (9) * 10_000.0));
                     end;
                  end if;
                  V.Display := Turn_Of (Projection, Pose (0), Pose (1), Pose (2));
                  if Siting_H in 1 | 2 and then Siting_V in 1 | 2 then
                     V.Colour.Location :=
                       (if Siting_H = 1 and then Siting_V = 2 then Videolib.Colour.Left_Location
                        elsif Siting_H = 2 and then Siting_V = 2 then Videolib.Colour.Center_Location
                        elsif Siting_H = 1 then Videolib.Colour.Top_Left_Location
                        else Videolib.Colour.Top_Location);
                     V.Colour.Location_Source := Videolib.Colour.From_Container;
                  end if;
                  if State.Default_Duration > 0 then
                     declare
                        K : constant Positive_64 :=
                          Videolib.Timestamps.GCD (1_000_000_000, Positive_64 (State.Default_Duration));
                     begin
                        V.Rate_Known := True;
                        V.Frame_Rate := (1_000_000_000 / K, Positive_64 (State.Default_Duration) / K);
                     end;
                  end if;
                  if Codec = Raw_Video then
                     declare
                        S : constant String := To_String (Colour_Space);
                     begin
                        V.Raw_Row_Alignment := 1;
                        if S in "I420" | "IYUV" | "YV12" then
                           V.Native_Format := Videolib.Pixel_Formats.YUV420_8;
                           V.Raw_Swap_Chroma := S = "YV12";
                        elsif S in "YUY2" | "YUYV" then
                           V.Native_Format := Videolib.Pixel_Formats.YUYV_422;
                        elsif S in "RGB" & Character'Val (24) | "BGR" & Character'Val (24) then
                           V.Native_Format :=
                             (if S (S'First) = 'R' then Videolib.Pixel_Formats.RGB_24
                              else Videolib.Pixel_Formats.BGR_24);
                        elsif S in "Y800" | "GREY" | "Y8  " then
                           V.Native_Format := Videolib.Pixel_Formats.Gray_8;
                        else
                           Add (Env.Diagnostics, Mkv_Bad_Track,
                                Detail => (if Space_Given then "unsupported ColourSpace " & S
                                           else "V_UNCOMPRESSED without ColourSpace"),
                                Track => Track.Id);
                           Track.Support := Unsupported_Feature;
                        end if;
                        if Track.Support = Ok then
                           V.Format_Known := True;
                           V.Bit_Depth := 8;
                        end if;
                     end;
                  end if;
               end;
            end if;
         when Videolib.Tracks.Audio_Track =>
            if Is_Audio_Given or else Kind_Code = 2 then
               if Sampling > 0.0 and then Sampling < 1.0E12 then
                  Track.Audio.Rate_Known := True;
                  Track.Audio.Sample_Rate := Natural_64 (Long_Float'Rounding (Sampling));
               end if;
               if Channels in 1 .. 65_535 then
                  Track.Audio.Channels_Known := True;
                  Track.Audio.Channels := Natural (Channels);
               end if;
               if Bit_Depth in 1 .. 64 then
                  Track.Audio.Bits_Known := True;
                  Track.Audio.Bits_Per_Sample := Natural (Bit_Depth);
               end if;
            end if;
         when Videolib.Tracks.Subtitle_Track =>
            Track.Subtitle.Text := Codec in Text_UTF8 | WebVTT | Styled_Subtitle;
            Track.Subtitle.Styled := Codec = Styled_Subtitle;
            if Codec not in Picture_Subtitle_Codec | Text_UTF8 | WebVTT | Styled_Subtitle then
               Track.Support := Unsupported_Codec;
            end if;
         when Videolib.Tracks.Other_Track =>
            Track.Support := Unsupported_Codec;
      end case;

      if Private_Too_Long and then Track.Support = Ok and then Codec not in Raw_Video | MJPEG then
         Track.Support := Over_Limit;
      end if;
      if D.WebM and then not WebM_Allows (Codec) then
         Add (Env.Diagnostics, Mkv_Webm_Violation, Warning, "codec not allowed in WebM: " & To_String (Codec_Text),
              Track => Track.Id);
         Track.Support := Unsupported_Codec;
      end if;
      if Encrypted then
         Add (Env.Diagnostics, Mkv_Encrypted, Warning, "encrypted track", Track => Track.Id);
         Track.Encrypted := True;
         Track.Support := Protected_Content;
      elsif Unsupported_Encoding or else (Compressed and then D.WebM) then
         Add (Env.Diagnostics, Mkv_Content_Encoding_Unsupported, Warning,
              (if D.WebM and then Compressed then "WebM does not allow content compression"
               else "content encoding other than zlib or header stripping of frames"),
              Track => Track.Id);
         if D.WebM and then Compressed then
            Add (Env.Diagnostics, Mkv_Webm_Violation, Warning, "content compression in WebM", Track => Track.Id);
         end if;
         Track.Support := Unsupported_Feature;
      end if;
      if not Compressed or else State.Deflated then
         State.Strip.Clear;
      end if;
      State.Usable := Track.Support = Ok;
      State.History := Audio_Lead.History (Track);
      State.Seldom := Audio_Lead.Starts_Seldom (Track);
      if Track.Codec = WavPack and then Track.Audio.Rate_Known and then Track.Audio.Sample_Rate in 1 .. 768_000 then
         State.Counted_Rate := Positive (Track.Audio.Sample_Rate);
      end if;
      if Track.Codec /= WavPack and then State.History > 1 and then State.Default_Duration = 0
        and then Track.Audio.Rate_Known and then Track.Audio.Sample_Rate > 0
      then
         --  Every packet is one block of AAC, one unit of TrueHD, or one frame of DTS, which mostly has 512
         --  samples, or has a known length.
         State.Default_Duration :=
           Natural_64 (Audio_Lead.Packet_Samples (Track)) * 1_000_000_000 / Track.Audio.Sample_Rate;
      end if;
      if State.History > 1 and then State.Default_Duration < 2_000_000_000 then
         State.Reach := Natural_64 (State.History) * State.Default_Duration;
      end if;
      if State.Counted_Rate > 0 then
         State.Reach := Natural_64'Min
           (20_000_000_000,
            Natural_64 (Audio_Lead.Packet_Samples (Track)) * 1_000_000_000 / Natural_64 (State.Counted_Rate));
      end if;
      D.Tracks.Append (State);
      Info.Tracks.Append (Track);
   end Parse_Track;

   --  Parse a metadata element of the Segment.
   procedure Parse_Master
     (D      : in out Matroska_Demuxer;
      Env    : in out Environment;
      E      : Element;
      Info   : in out Videolib.Metadata.Media_Info;
      G      : in out Collection;
      Status : out Status_Code)
   is
      --  Walk E's children; Each is called for every child at depth 2.
      Pos : Byte_Count := E.Data;
      C   : Element;
   begin
      Status := Ok;
      while Pos < E.Stop loop
         Read_Element (D, Env, Pos, E.Stop, C, Status, 2);
         if Status /= Ok then
            if Status = End_Of_Stream then
               Status := Truncated;
            end if;
            return;
         end if;
         if C.Id = CRC_Id and then C.Start = E.Data then
            Verify_CRC (Env, E, C, Env.Bounds.Max_Metadata_Bytes, Status);
         elsif E.Id = Info_Id then
            case C.Id is
               when Scale_Id =>
                  declare
                     V : U64;
                  begin
                     Unsigned_Of (Env, C, V, Status);
                     if Status = Ok then
                        if V = 0 or else V > 1_000_000_000_000 then
                           Add (Env.Diagnostics, Mkv_Bad_Timestamp, Detail => "TimestampScale out of range");
                           Status := Malformed;
                        else
                           D.Scale := Natural_64 (V);
                        end if;
                     end if;
                  end;
               when Duration_Id =>
                  Float_Of (Env, C, G.Duration, Status);
                  G.Has_Duration := Status = Ok and then G.Duration > 0.0;
               when Title_Id =>
                  Text_Of (Env, C, Info.Title, Status);
               when others =>
                  null;
            end case;
         elsif E.Id = Tracks_Id then
            if C.Id = Track_Entry_Id then
               Parse_Track (D, Env, C, Info, Status);
            end if;
         elsif E.Id = Seek_Head_Id then
            if C.Id = Seek_Id then
               declare
                  P : Byte_Count := C.Data;
                  S : Element;
                  Item : Seek_Entry;
                  Have_Id, Have_Pos : Boolean := False;
               begin
                  while P < C.Stop and then Status = Ok loop
                     Read_Element (D, Env, P, C.Stop, S, Status, 3);
                     exit when Status /= Ok;
                     if S.Id = Seek_ID_Id and then S.Size in 1 .. 4 then
                        declare
                           V : U64;
                        begin
                           Unsigned_Of (Env, S, V, Status);
                           Item.Id := U32 (V);
                           Have_Id := True;
                        end;
                     elsif S.Id = Seek_Pos_Id then
                        declare
                           V : U64;
                        begin
                           Unsigned_Of (Env, S, V, Status);
                           if V < U64 (Byte_Count'Last / 2) then
                              Item.Position := D.Segment_Data + Byte_Count (V);
                              Have_Pos := True;
                           end if;
                        end;
                     end if;
                     P := S.Stop;
                  end loop;
                  if Status = Ok then
                     if not (Have_Id and then Have_Pos) or else Item.Position >= D.Segment_End then
                        Add (Env.Diagnostics, Mkv_Seek_Invalid, Warning, "SeekHead entry outside the Segment",
                             Offset => Long_Long_Integer (C.Start));
                     elsif Natural_64 (G.Seeks.Length) >= Env.Bounds.Max_Index_Entries then
                        if Natural_64 (G.Seeks.Length) = Env.Bounds.Max_Index_Entries then
                           Add (Env.Diagnostics, Index_Limit, Warning, "SeekHead entries beyond the index limit");
                        end if;
                     else
                        G.Seeks.Append (Item);
                     end if;
                  end if;
               end;
            end if;
         elsif E.Id = Cues_Id then
            if C.Id = 16#BB# then
               declare
                  P    : Byte_Count := C.Data;
                  S    : Element;
                  Time : U64 := 0;
                  Have_Time : Boolean := False;
                  Positions : Cue_Vectors.Vector;
               begin
                  while P < C.Stop and then Status = Ok loop
                     Read_Element (D, Env, P, C.Stop, S, Status, 3);
                     exit when Status /= Ok;
                     if S.Id = 16#B3# then
                        Unsigned_Of (Env, S, Time, Status);
                        Have_Time := Status = Ok;
                     elsif S.Id = 16#B7# then
                        declare
                           Q : Byte_Count := S.Data;
                           R : Element;
                           Item : Cue_Entry;
                           V : U64;
                           Have_Track, Have_Cluster : Boolean := False;
                        begin
                           while Q < S.Stop and then Status = Ok loop
                              Read_Element (D, Env, Q, S.Stop, R, Status, 4);
                              exit when Status /= Ok;
                              if R.Id = 16#F7# then
                                 Unsigned_Of (Env, R, Item.Track, Status);
                                 Have_Track := True;
                              elsif R.Id = 16#F1# then
                                 Unsigned_Of (Env, R, V, Status);
                                 if V < U64 (Byte_Count'Last / 2) then
                                    Item.Cluster := D.Segment_Data + Byte_Count (V);
                                    Have_Cluster := True;
                                 end if;
                              end if;
                              Q := R.Stop;
                           end loop;
                           if Have_Track and then Have_Cluster then
                              Positions.Append (Item);
                           end if;
                        end;
                     end if;
                     P := S.Stop;
                  end loop;
                  if Status = Ok then
                     if not Have_Time or else Time > U64 (Tick'Last) / U64 (D.Scale) then
                        Add (Env.Diagnostics, Mkv_Cue_Invalid, Warning, "cue point without a usable time",
                             Offset => Long_Long_Integer (C.Start));
                     else
                        for Item of Positions loop
                           if Natural_64 (D.Cues.Length) >= Env.Bounds.Max_Index_Entries then
                              Add (Env.Diagnostics, Index_Limit, Warning, "cue points beyond the index limit");
                              exit;
                           end if;
                           Memory_Budget.Reserve (D.Account, Entry_Cost, Status);
                           exit when Status /= Ok;
                           D.Charged := D.Charged + Entry_Cost;
                           D.Cues.Append (Cue_Entry'(Track   => Item.Track,
                                                     Time    => Tick (Time) * Tick (D.Scale),
                                                     Cluster => Item.Cluster));
                        end loop;
                     end if;
                  end if;
               end;
            end if;
         elsif E.Id = Tags_Id then
            if C.Id = 16#7373# then
               declare
                  P   : Byte_Count := C.Data;
                  S   : Element;
                  UID : U64 := 0;
               begin
                  while P < C.Stop and then Status = Ok loop
                     Read_Element (D, Env, P, C.Stop, S, Status, 3);
                     exit when Status /= Ok;
                     if S.Id = 16#63C0# then
                        declare
                           Q : Byte_Count := S.Data;
                           R : Element;
                        begin
                           while Q < S.Stop and then Status = Ok loop
                              Read_Element (D, Env, Q, S.Stop, R, Status, 4);
                              exit when Status /= Ok;
                              if R.Id = 16#63C5# then
                                 Unsigned_Of (Env, R, UID, Status);
                              end if;
                              Q := R.Stop;
                           end loop;
                        end;
                     elsif S.Id = 16#67C8# then
                        --  A SimpleTag: TagName and TagString (nested SimpleTags are not reported).
                        declare
                           Q : Byte_Count := S.Data;
                           R : Element;
                           Item : Pending_Tag := (UID => UID, others => <>);
                        begin
                           while Q < S.Stop and then Status = Ok loop
                              Read_Element (D, Env, Q, S.Stop, R, Status, 4);
                              exit when Status /= Ok;
                              if R.Id = 16#45A3# then
                                 Text_Of (Env, R, Item.Name, Status);
                              elsif R.Id = 16#4487# then
                                 Text_Of (Env, R, Item.Value, Status);
                              end if;
                              Q := R.Stop;
                           end loop;
                           if Status = Ok and then Length (Item.Name) > 0
                             and then Admit (Env, G, Length (Item.Name) + Length (Item.Value))
                           then
                              G.Tags.Append (Item);
                           end if;
                        end;
                     end if;
                     P := S.Stop;
                  end loop;
               end;
            end if;
         elsif E.Id = Chapters_Id then
            if C.Id = 16#45B9# then
               --  EditionEntry: its top-level ChapterAtoms (nested atoms are not reported).
               declare
                  P : Byte_Count := C.Data;
                  S : Element;
               begin
                  while P < C.Stop and then Status = Ok loop
                     Read_Element (D, Env, P, C.Stop, S, Status, 3);
                     exit when Status /= Ok;
                     if S.Id = 16#B6# then
                        declare
                           Q : Byte_Count := S.Data;
                           R : Element;
                           Item : Videolib.Metadata.Chapter;
                           V : U64;
                        begin
                           while Q < S.Stop and then Status = Ok loop
                              Read_Element (D, Env, Q, S.Stop, R, Status, 4);
                              exit when Status /= Ok;
                              if R.Id in 16#91# | 16#92# then
                                 Unsigned_Of (Env, R, V, Status);
                                 if Status = Ok and then V <= U64 (Tick'Last) then
                                    if R.Id = 16#91# then
                                       Item.Start := Videolib.Timestamps.At_Tick (Tick (V));
                                    else
                                       Item.Finish := Videolib.Timestamps.At_Tick (Tick (V));
                                    end if;
                                 end if;
                              elsif R.Id = 16#80# and then Length (Item.Title) = 0 then
                                 declare
                                    X : Byte_Count := R.Data;
                                    Y : Element;
                                 begin
                                    while X < R.Stop and then Status = Ok loop
                                       Read_Element (D, Env, X, R.Stop, Y, Status, 5);
                                       exit when Status /= Ok;
                                       if Y.Id = 16#85# then
                                          Text_Of (Env, Y, Item.Title, Status);
                                       end if;
                                       X := Y.Stop;
                                    end loop;
                                 end;
                              end if;
                              Q := R.Stop;
                           end loop;
                           if Status = Ok and then Item.Start.Known and then Admit (Env, G, Length (Item.Title))
                           then
                              Info.Chapters.Append (Item);
                           end if;
                        end;
                     end if;
                     P := S.Stop;
                  end loop;
               end;
            end if;
         elsif E.Id = Attachments_Id then
            if C.Id = 16#61A7# then
               declare
                  P : Byte_Count := C.Data;
                  S : Element;
                  Item : Videolib.Metadata.Attachment;
               begin
                  while P < C.Stop and then Status = Ok loop
                     Read_Element (D, Env, P, C.Stop, S, Status, 3);
                     exit when Status /= Ok;
                     if S.Id = 16#466E# then
                        Text_Of (Env, S, Item.Name, Status);
                     elsif S.Id = 16#4660# then
                        Text_Of (Env, S, Item.Media_Type, Status);
                     elsif S.Id = 16#465C# then
                        --  FileData: where it is; Read_Attachment reads it when asked to.
                        Item.Size := S.Size;
                        Item.Position := S.Data;
                     end if;
                     P := S.Stop;
                  end loop;
                  if Status = Ok and then Admit (Env, G, Length (Item.Name) + Length (Item.Media_Type)) then
                     Info.Attachments.Append (Item);
                  end if;
               end;
            end if;
         end if;
         if Status /= Ok then
            return;
         end if;
         Pos := C.Stop;
      end loop;
   end Parse_Master;

   --  Parse a Segment-level metadata element unless one of its kind was parsed.
   procedure Take_Master
     (D      : in out Matroska_Demuxer;
      Env    : in out Environment;
      E      : Element;
      Info   : in out Videolib.Metadata.Media_Info;
      G      : in out Collection;
      Status : out Status_Code)
   is
      Seen : Boolean;
   begin
      Status := Ok;
      Seen := (case E.Id is
                  when Info_Id => G.Info_Seen,
                  when Tracks_Id => G.Tracks_Seen,
                  when Tags_Id => G.Tags_Seen,
                  when Chapters_Id => G.Chapters_Seen,
                  when Attachments_Id => G.Attachments_Seen,
                  when Cues_Id => G.Cues_Seen,
                  when others => False);
      if Seen then
         return;
      end if;
      for V of G.Visited loop
         if V = E.Start then
            return;
         end if;
      end loop;
      G.Visited.Append (E.Start);
      if E.Id = Attachments_Id and then D.WebM then
         Add (Env.Diagnostics, Mkv_Webm_Violation, Warning, "Attachments are not allowed in WebM; ignored");
         G.Attachments_Seen := True;
         return;
      end if;
      Parse_Master (D, Env, E, Info, G, Status);
      case E.Id is
         when Info_Id => G.Info_Seen := True;
         when Tracks_Id => G.Tracks_Seen := True;
         when Tags_Id => G.Tags_Seen := True;
         when Chapters_Id => G.Chapters_Seen := True;
         when Attachments_Id => G.Attachments_Seen := True;
         when Cues_Id => G.Cues_Seen := True;
         when others => null;
      end case;
   end Take_Master;

   overriding procedure Open
     (D      : in out Matroska_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      Head     : Element;
      Seg      : Element;
      Pos      : Byte_Count;
      G        : Collection;
      Can_Seek : constant Boolean := Videolib.Sources.Can_Seek (Env.Source.all);
      Doc      : Unbounded_String;
   begin
      Info := (others => <>);
      Close (D);
      D.Account := Env.Account;
      D.Tracks.Clear;
      D.Cache.Length := 0;
      D.Scale := 1_000_000;
      D.First_Cluster := 0;
      D.Read := (others => <>);
      D.Scan := (others => <>);
      D.Keys_Track := 0;
      D.Unknown_Track_Seen := False;

      --  EBML header (RFC 8794 section 11.2).
      Read_Element (D, Env, 0, Source_End (Env), Head, Status, 1);
      if Status = End_Of_Stream then
         Status := Truncated;
      end if;
      if Status /= Ok then
         return;
      elsif Head.Id /= EBML_Header then
         Add (Env.Diagnostics, Ebml_Bad_Header, Detail => "missing EBML header");
         Status := Malformed;
         return;
      end if;
      Pos := Head.Data;
      while Pos < Head.Stop loop
         declare
            C : Element;
            V : U64;
         begin
            Read_Element (D, Env, Pos, Head.Stop, C, Status, 2);
            if Status = End_Of_Stream then
               Status := Truncated;
            end if;
            if Status /= Ok then
               return;
            end if;
            case C.Id is
               when EBML_Version | EBML_Read_Version | EBML_Max_Id_Length | EBML_Max_Size_Length | Doc_Type_Read =>
                  Unsigned_Of (Env, C, V, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  if (C.Id = EBML_Read_Version and then V /= 1)
                    or else (C.Id = EBML_Max_Id_Length and then V > 4)
                    or else (C.Id = EBML_Max_Size_Length and then V > 8)
                    or else (C.Id = Doc_Type_Read and then V not in 1 .. 4)
                  then
                     Add (Env.Diagnostics, Ebml_Unsupported_Version,
                          Detail => "EBML header requires an unsupported reader version or field length");
                     Status := Unsupported_Feature;
                     return;
                  end if;
               when Doc_Type =>
                  Text_Of (Env, C, Doc, Status, Essential => True);
                  if Status /= Ok then
                     return;
                  end if;
               when others =>
                  null;
            end case;
            Pos := C.Stop;
         end;
      end loop;
      if To_String (Doc) = "webm" then
         D.WebM := True;
      elsif To_String (Doc) = "matroska" then
         D.WebM := False;
      else
         Add (Env.Diagnostics, Ebml_Bad_Header, Detail => "DocType is neither matroska nor webm");
         Status := Malformed;
         return;
      end if;
      Info.Brand := Doc;

      --  The first Segment (RFC 9559 section 5.1), after any Void elements.
      Pos := Head.Stop;
      loop
         Read_Element (D, Env, Pos, Source_End (Env), Seg, Status, 1, Allow_Unknown => True);
         if Status = End_Of_Stream then
            Status := Truncated;
         end if;
         if Status /= Ok then
            return;
         end if;
         exit when Seg.Id = Segment_Id;
         if Seg.Id /= Void_Id or else Seg.Unknown then
            Add (Env.Diagnostics, Ebml_Nesting, Detail => "expected a Segment after the EBML header");
            Status := Malformed;
            return;
         end if;
         Pos := Seg.Stop;
      end loop;
      D.Segment_Data := Seg.Data;
      D.Segment_End := Seg.Stop;

      --  Segment children up to the first Cluster.
      Pos := Seg.Data;
      while Pos < D.Segment_End loop
         declare
            C : Element;
         begin
            Read_Element (D, Env, Pos, D.Segment_End, C, Status, 2, Allow_Unknown => True);
            exit when Status = End_Of_Stream;
            if Status /= Ok then
               return;
            end if;
            if C.Id = Cluster_Id then
               D.First_Cluster := C.Start;
               exit;
            elsif C.Id in EBML_Header | Segment_Id then
               exit;
            elsif C.Unknown then
               Add (Env.Diagnostics, Ebml_Unknown_Size_Not_Allowed, Detail => "unknown size outside a Cluster",
                    Offset => Long_Long_Integer (C.Start));
               Status := Malformed;
               return;
            elsif C.Id = Seek_Head_Id then
               G.Visited.Append (C.Start);
               Parse_Master (D, Env, C, Info, G, Status);
            elsif C.Id in Info_Id | Tracks_Id | Tags_Id | Chapters_Id | Attachments_Id | Cues_Id then
               Take_Master (D, Env, C, Info, G, Status);
            end if;
            if Status /= Ok then
               return;
            end if;
            Pos := C.Stop;
         end;
      end loop;
      Status := Ok;

      --  What the SeekHead points to beyond the first Cluster (seekable sources only), each element once.
      if Can_Seek then
         declare
            K : Positive := 1;
         begin
            while K <= Natural (G.Seeks.Length) loop
               declare
                  S  : constant Seek_Entry := G.Seeks (K);
                  C  : Element;
                  Repeated : Boolean := False;
               begin
                  for V of G.Visited loop
                     Repeated := Repeated or else V = S.Position;
                  end loop;
                  if S.Id in Info_Id | Tracks_Id | Tags_Id | Chapters_Id | Attachments_Id | Cues_Id | Seek_Head_Id
                    and then not Repeated
                  then
                     Read_Element (D, Env, S.Position, D.Segment_End, C, Status, 2);
                     if Status in Cancelled | Timed_Out | Io_Error | Out_Of_Memory then
                        return;
                     elsif Status /= Ok or else C.Id /= S.Id then
                        Add (Env.Diagnostics, Mkv_Seek_Invalid, Warning,
                             "SeekHead position does not hold the element it names",
                             Offset => Long_Long_Integer (S.Position));
                        Status := Ok;
                     elsif C.Id = Seek_Head_Id then
                        G.Visited.Append (C.Start);
                        Parse_Master (D, Env, C, Info, G, Status);
                     else
                        Take_Master (D, Env, C, Info, G, Status);
                     end if;
                     if Status /= Ok then
                        return;
                     end if;
                  elsif Repeated and then S.Id = Seek_Head_Id then
                     Add (Env.Diagnostics, Mkv_Seek_Invalid, Warning, "SeekHead reached twice (cycle) ignored",
                          Offset => Long_Long_Integer (S.Position));
                  end if;
               end;
               K := K + 1;
            end loop;
         end;
      end if;

      if not G.Tracks_Seen or else Info.Tracks.Is_Empty then
         Add (Env.Diagnostics, Mkv_Missing_Tracks, Detail => "no Tracks element with a track");
         Status := Malformed;
         return;
      end if;

      --  Tags apply to the track whose TrackUID they name, or to the file.
      for T of G.Tags loop
         declare
            Target : Track_Id := No_Track;
         begin
            if T.UID /= 0 then
               for S of D.Tracks loop
                  if S.UID = T.UID then
                     Target := S.Id;
                  end if;
               end loop;
            end if;
            Info.Tags.Append (Videolib.Metadata.Tag'(Track => Target, Name => T.Name, Value => T.Value));
         end;
      end loop;

      --  A finite Duration can still overflow when scaled: compare before multiplying.
      if G.Has_Duration and then G.Duration < Long_Float (Tick'Last) / 2.0 / Long_Float (D.Scale) then
         Info.Duration :=
           Videolib.Timestamps.At_Tick (Tick (Long_Float'Rounding (G.Duration * Long_Float (D.Scale))));
      end if;
      D.Cues_Valid := not D.Cues.Is_Empty;
      Info.Seekable := Can_Seek;
      if D.First_Cluster = 0 then
         D.Read.Done := True;
      else
         D.Read.Pos := D.First_Cluster;
      end if;
      Status := Ok;
   end Open;

   ----------------------------------------------------------------------------------------------------------
   --  Clusters and blocks.
   ----------------------------------------------------------------------------------------------------------

   --  A block found by Next_Block.
   type Block_Header is record
      Element_Start : Byte_Count := 0;
      Data          : Byte_Count := 0;
      Size          : Byte_Count := 0;
      Track_Index   : Natural := 0;
      Relative      : Integer := 0;
      Flags         : Byte := 0;
      Header_Length : Byte_Count := 0;
      Simple        : Boolean := True;
      Key           : Boolean := False;
      Has_Duration  : Boolean := False;
      Duration      : U64 := 0;
      Has_Addition  : Boolean := False;
      Add_Data      : Byte_Count := 0;
      Add_Size      : Byte_Count := 0;
      Discard_Padding : Tick := 0;
   end record;

   --  The BlockAdditional with BlockAddID 1 (the default) of a BlockAdditions element (RFC 9559 §5.1.3.5.2);
   --  other BlockMore elements are ignored.
   procedure Parse_Additions
     (D      : in out Matroska_Demuxer;
      Env    : in out Environment;
      E      : Element;
      H      : in out Block_Header;
      Status : out Status_Code)
   is
      P : Byte_Count := E.Data;
      M : Element;
   begin
      Status := Ok;
      while P < E.Stop loop
         Read_Element (D, Env, P, E.Stop, M, Status, 5);
         if Status = End_Of_Stream then
            Status := Truncated;
         end if;
         if Status /= Ok then
            return;
         end if;
         if M.Id = Block_More_Id then
            declare
               Q       : Byte_Count := M.Data;
               F       : Element;
               Id      : U64 := 1;
               Have    : Boolean := False;
               At_Data : Byte_Count := 0;
               Size    : Byte_Count := 0;
            begin
               while Q < M.Stop loop
                  Read_Element (D, Env, Q, M.Stop, F, Status, 6);
                  if Status = End_Of_Stream then
                     Status := Truncated;
                  end if;
                  if Status /= Ok then
                     return;
                  end if;
                  if F.Id = Add_Id_Id then
                     Unsigned_Of (Env, F, Id, Status);
                     if Status /= Ok then
                        return;
                     end if;
                  elsif F.Id = Additional_Id and then not Have then
                     Have := True;
                     At_Data := F.Data;
                     Size := F.Size;
                  end if;
                  Q := F.Stop;
               end loop;
               if Have and then Id = 1 and then not H.Has_Addition then
                  if Size > Env.Bounds.Max_Metadata_Field then
                     Add (Env.Diagnostics, Packet_Limit, Detail => "BlockAdditional larger than Max_Metadata_Field",
                          Offset => Long_Long_Integer (M.Start));
                     Status := Over_Limit;
                     return;
                  end if;
                  H.Has_Addition := True;
                  H.Add_Data := At_Data;
                  H.Add_Size := Size;
               end if;
            end;
         end if;
         P := M.Stop;
      end loop;
   end Parse_Additions;

   --  Parse the track number, relative timestamp and flags at the start of a block's data.
   procedure Parse_Block_Header
     (D      : in out Matroska_Demuxer;
      Env    : in out Environment;
      H      : in out Block_Header;
      Status : out Status_Code)
   is
      First : Byte;
      Len   : Natural;
   begin
      Fetch (D, Env, H.Data, First, Status);
      if Status = End_Of_Stream then
         Status := Truncated;
      end if;
      if Status /= Ok then
         return;
      end if;
      Len := Ebml.Vint_Length (First);
      if Len = 0 or else Byte_Count (Len) + 3 > H.Size then
         Add (Env.Diagnostics, Mkv_Bad_Block, Detail => "block header invalid", Offset => Long_Long_Integer (H.Data));
         Status := Malformed;
         return;
      end if;
      declare
         Bytes : Byte_Array (1 .. Byte_Offset (Len) + 3);
         Number : U64;
         Unknown : Boolean;
      begin
         for I in Bytes'Range loop
            Fetch (D, Env, H.Data + Byte_Count (I - 1), Bytes (I), Status);
            if Status = End_Of_Stream then
               Status := Truncated;
            end if;
            if Status /= Ok then
               return;
            end if;
         end loop;
         Ebml.Decode_Size (Bytes (1 .. Byte_Offset (Len)), Number, Unknown);
         if Unknown then
            Number := 0;
         end if;
         H.Track_Index := 0;
         for K in 1 .. Natural (D.Tracks.Length) loop
            if D.Tracks (K).Number = Number then
               H.Track_Index := K;
            end if;
         end loop;
         declare
            Raw : constant Natural :=
              256 * Natural (Bytes (Byte_Offset (Len) + 1)) + Natural (Bytes (Byte_Offset (Len) + 2));
         begin
            H.Relative := (if Raw >= 32_768 then Raw - 65_536 else Raw);
         end;
         H.Flags := Bytes (Bytes'Last);
         H.Header_Length := Byte_Count (Len) + 3;
         if H.Simple then
            H.Key := (H.Flags and 16#80#) /= 0;
         end if;
      end;
   end Parse_Block_Header;

   --  The next block of the cluster sequence at C.
   procedure Next_Block
     (D      : in out Matroska_Demuxer;
      Env    : in out Environment;
      C      : in out Cursor;
      H      : out Block_Header;
      Found  : out Boolean;
      Status : out Status_Code)
   is
      E : Element;
   begin
      H := (others => <>);
      Found := False;
      Status := Ok;
      loop
         Work_Budget.Check (Env.Work, Status);
         if Status /= Ok then
            return;
         end if;
         if C.Done then
            return;
         end if;
         if not C.In_Cluster then
            if C.Pos >= D.Segment_End then
               C.Done := True;
               return;
            end if;
            Read_Element (D, Env, C.Pos, D.Segment_End, E, Status, 2, Allow_Unknown => True);
            if Status = End_Of_Stream then
               C.Done := True;
               Status := Ok;
               return;
            elsif Status /= Ok then
               return;
            end if;
            if E.Id = Cluster_Id then
               C.In_Cluster := True;
               C.Cluster_Start := E.Start;
               C.Cluster_End := E.Stop;
               C.Cluster_Unknown := E.Unknown;
               C.Time_Known := False;
               C.Pos := E.Data;
               --  A CRC-32 first child covers the Cluster's data.
               if not E.Unknown and then E.Data < E.Stop then
                  declare
                     F : Element;
                  begin
                     Read_Element (D, Env, E.Data, E.Stop, F, Status, 3);
                     if Status = End_Of_Stream then
                        Status := Truncated;
                     end if;
                     if Status /= Ok then
                        return;
                     end if;
                     if F.Id = CRC_Id then
                        Verify_CRC (Env, E, F, Env.Bounds.Max_Packet_Bytes, Status);
                        if Status /= Ok then
                           return;
                        end if;
                     end if;
                  end;
               end if;
            elsif E.Id in EBML_Header | Segment_Id then
               C.Done := True;
               return;
            elsif E.Unknown then
               Add (Env.Diagnostics, Ebml_Unknown_Size_Not_Allowed, Detail => "unknown size outside a Cluster",
                    Offset => Long_Long_Integer (E.Start));
               Status := Malformed;
               return;
            else
               C.Pos := E.Stop;
            end if;
         elsif C.Pos >= C.Cluster_End then
            C.In_Cluster := False;
            if C.Cluster_Unknown then
               C.Done := True;
               return;
            end if;
         else
            Read_Element (D, Env, C.Pos, C.Cluster_End, E, Status, 3, Allow_Unknown => True);
            if Status = End_Of_Stream then
               C.Done := True;
               Status := Ok;
               return;
            elsif Status /= Ok then
               return;
            end if;
            if Is_Segment_Level (E.Id) then
               if C.Cluster_Unknown then
                  --  The unknown-sized Cluster ends here; the element is read at Segment level.
                  C.In_Cluster := False;
               else
                  Add (Env.Diagnostics, Ebml_Nesting, Detail => "Segment-level element inside a Cluster",
                       Offset => Long_Long_Integer (E.Start));
                  Status := Malformed;
                  return;
               end if;
            elsif E.Unknown then
               Add (Env.Diagnostics, Ebml_Unknown_Size_Not_Allowed, Detail => "unknown size inside a Cluster",
                    Offset => Long_Long_Integer (E.Start));
               Status := Malformed;
               return;
            else
               case E.Id is
                  when Timestamp_Id =>
                     declare
                        V : U64;
                     begin
                        Unsigned_Of (Env, E, V, Status);
                        if Status /= Ok then
                           return;
                        end if;
                        if V > U64 (Tick'Last) / U64 (D.Scale) then
                           Add (Env.Diagnostics, Mkv_Bad_Timestamp, Detail => "Cluster Timestamp out of range",
                                Offset => Long_Long_Integer (E.Start));
                           Status := Malformed;
                           return;
                        end if;
                        C.Cluster_Time := Tick (V);
                        C.Time_Known := True;
                     end;
                     C.Pos := E.Stop;
                  when Simple_Block_Id =>
                     H.Element_Start := E.Start;
                     H.Data := E.Data;
                     H.Size := E.Size;
                     H.Simple := True;
                     Parse_Block_Header (D, Env, H, Status);
                     if Status /= Ok then
                        return;
                     end if;
                     C.Pos := E.Stop;
                     Found := True;
                     return;
                  when Block_Group_Id =>
                     declare
                        P : Byte_Count := E.Data;
                        F : Element;
                        Have_Block : Boolean := False;
                        Referenced : Boolean := False;
                     begin
                        while P < E.Stop loop
                           Read_Element (D, Env, P, E.Stop, F, Status, 4);
                           if Status = End_Of_Stream then
                              Status := Truncated;
                           end if;
                           if Status /= Ok then
                              return;
                           end if;
                           if F.Id = Block_Id and then not Have_Block then
                              Have_Block := True;
                              H.Data := F.Data;
                              H.Size := F.Size;
                           elsif F.Id = Block_Duration_Id then
                              Unsigned_Of (Env, F, H.Duration, Status);
                              H.Has_Duration := Status = Ok;
                           elsif F.Id = Reference_Id then
                              Referenced := True;
                           elsif F.Id = Discard_Padding_Id then
                              Signed_Of (Env, F, H.Discard_Padding, Status);
                           elsif F.Id = Additions_Id then
                              Parse_Additions (D, Env, F, H, Status);
                           end if;
                           if Status /= Ok then
                              return;
                           end if;
                           P := F.Stop;
                        end loop;
                        if not Have_Block then
                           Add (Env.Diagnostics, Mkv_Bad_Block, Detail => "BlockGroup without a Block",
                                Offset => Long_Long_Integer (E.Start));
                           Status := Malformed;
                           return;
                        end if;
                        H.Element_Start := E.Start;
                        H.Simple := False;
                        H.Key := not Referenced;
                        Parse_Block_Header (D, Env, H, Status);
                        if Status /= Ok then
                           return;
                        end if;
                        C.Pos := E.Stop;
                        Found := True;
                        return;
                     end;
                  when Encrypted_Id =>
                     Add (Env.Diagnostics, Mkv_Encrypted, Warning, "EncryptedBlock skipped",
                          Offset => Long_Long_Integer (E.Start));
                     C.Pos := E.Stop;
                  when CRC_Id =>
                     C.Pos := E.Stop;
                  when others =>
                     C.Pos := E.Stop;
               end case;
            end if;
         end if;
      end loop;
   end Next_Block;

   --  The presentation time of a block's first frame in nanoseconds.
   procedure Block_Time
     (D      : Matroska_Demuxer;
      Env    : in out Environment;
      C      : Cursor;
      H      : Block_Header;
      Time   : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code)
   is
      Ticks : constant Tick := C.Cluster_Time + Tick (H.Relative);
   begin
      Status := Ok;
      Time := Videolib.Timestamps.Unknown;
      if not C.Time_Known then
         return;
      elsif abs Ticks > Tick'Last / Tick (D.Scale) then
         Add (Env.Diagnostics, Mkv_Bad_Timestamp, Detail => "block timestamp out of range",
              Offset => Long_Long_Integer (H.Element_Start));
         Status := Malformed;
         return;
      end if;
      Time := Videolib.Timestamps.At_Tick (Ticks * Tick (D.Scale));
   end Block_Time;

   --  Expand a frame of a track whose ContentCompAlgo is zlib. One that is damaged gives no buffer.
   procedure Expand
     (Env : in out Environment; Coded : Byte_Array; Result : out Buffers.Shared_Buffer; Status : out Status_Code)
   is
      use type Zlib.Status_Code;
      type Input_Access is access Zlib.Byte_Array;
      procedure Free is new Ada.Unchecked_Deallocation (Zlib.Byte_Array, Input_Access);
      Input : Input_Access;
      Code  : Zlib.Status_Code;
   begin
      --  A frame can be larger than the stack of the task that reads.
      Memory_Budget.Reserve (Env.Account, Coded'Length, Status);
      if Status /= Ok then
         return;
      end if;
      Input := new Zlib.Byte_Array (1 .. Coded'Length);
      for I in Input'Range loop
         Input (I) := Zlib.Byte (Coded (Coded'First + Byte_Offset (I) - 1));
      end loop;
      declare
         Output : constant Zlib.Byte_Array :=
           Zlib.Inflate_Limited (Input.all, Zlib.Zlib_Header, Natural (Env.Bounds.Max_Packet_Bytes), Code);
      begin
         Free (Input);
         if Code = Zlib.Insufficient_Memory then
            Add (Env.Diagnostics, Packet_Limit, Detail => "compressed frame larger than Max_Packet_Bytes");
            Status := Over_Limit;
         elsif Code /= Zlib.Ok then
            Add (Env.Diagnostics, Mkv_Bad_Block, Warning, "damaged zlib stream of a frame; the frame is left out");
         elsif Output'Length > 0 then
            Work_Budget.Charge (Env.Work, Output'Length, Status);
            if Status = Ok then
               Buffers.Allocate (Result, Env.Account, Byte_Count (Output'Length), Status);
            end if;
            if Status = Ok then
               for I in Output'Range loop
                  Result.Data (Byte_Offset (I - Output'First + 1)) := Byte (Output (I));
               end loop;
            end if;
         end if;
      end;
      Memory_Budget.Release (Env.Account, Coded'Length);
   exception
      when Storage_Error =>
         Free (Input);
         Memory_Budget.Release (Env.Account, Coded'Length);
         Status := Out_Of_Memory;
   end Expand;

   overriding procedure Next_Packet
     (D      : in out Matroska_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      H     : Block_Header;
      Found : Boolean;

      procedure Deliver is
         F  : constant Lace_Frame := D.Pending.First_Element;
         T  : constant Track_State := D.Tracks (D.Pending_Track);
         PI : Videolib.Packets.Packet_Info;
      begin
         PI.Track := T.Id;
         PI.Time_Base := Videolib.Timestamps.Nanoseconds;
         PI.PTS := F.PTS;
         PI.DTS := (if T.Intra then F.PTS else Videolib.Timestamps.Unknown);
         PI.Duration := F.Duration;
         if T.Counted_Rate > 0 and then F.Last - F.First >= 3 then
            --  A WavPack packet begins with the number of its samples.
            declare
               Data    : constant Byte_Array := F.Storage.Data (F.First .. F.First + 3);
               Samples : constant Tick :=
                 Tick (Data (Data'First)) + 256 * (Tick (Data (Data'First + 1))
                                                   + 256 * (Tick (Data (Data'First + 2))
                                                            + 256 * Tick (Data (Data'First + 3))));
            begin
               if Samples in 1 .. 2 ** 24 then
                  PI.Duration := Videolib.Timestamps.At_Tick (Samples * 1_000_000_000 / Tick (T.Counted_Rate));
               end if;
            end;
         end if;
         PI.Keyframe := D.Pending_Key;
         PI.Random_Access := D.Pending_Key;
         PI.Discardable := D.Pending_Discardable;
         PI.Discard_Padding := F.Discard_Padding;
         PI.Offset_Known := True;
         PI.Source_Offset := F.Offset;
         Item := Packet_Bridge.Make (PI, F.Storage, F.First, F.Last);
         if not F.Side.Is_Null then
            Packet_Bridge.Attach_Side (Item, 1, F.Side);
         end if;
         D.Pending.Delete_First;
         Status := Ok;
      end Deliver;
   begin
      Item := Videolib.Packets.Null_Packet;
      loop
         if not D.Pending.Is_Empty then
            Deliver;
            return;
         end if;
         Next_Block (D, Env, D.Read, H, Found, Status);
         if Status /= Ok then
            return;
         elsif not Found then
            Status := End_Of_Stream;
            return;
         end if;
         if H.Track_Index = 0 then
            if not D.Unknown_Track_Seen then
               D.Unknown_Track_Seen := True;
               Add (Env.Diagnostics, Mkv_Bad_Block, Warning, "block of an unknown track skipped",
                    Offset => Long_Long_Integer (H.Element_Start));
            end if;
         elsif D.Tracks (H.Track_Index).Usable
           and then (H.Element_Start >= D.Shown_From or else D.Tracks (H.Track_Index).History > 1)
         then
            declare
               T       : constant Track_State := D.Tracks (H.Track_Index);
               Lacing  : constant Natural := Natural ((H.Flags / 2) and 3);
               Pos     : Byte_Count := H.Data + H.Header_Length;
               Stop    : constant Byte_Count := H.Data + H.Size;
               Count   : Positive := 1;
               Sizes   : array (1 .. 256) of Byte_Count := [others => 0];
               Base    : Videolib.Timestamps.Timestamp;
               Storage : Buffers.Shared_Buffer;
               Side    : Buffers.Shared_Buffer;

               procedure Lace_Error (Detail : String) is
               begin
                  Add (Env.Diagnostics, Mkv_Bad_Lacing, Detail => Detail,
                       Offset => Long_Long_Integer (H.Element_Start));
                  Status := Malformed;
               end Lace_Error;

               procedure Get (Value : out Byte) is
               begin
                  if Pos >= Stop then
                     Value := 0;
                     Lace_Error ("lace header beyond the block");
                     return;
                  end if;
                  Fetch (D, Env, Pos, Value, Status);
                  if Status = End_Of_Stream then
                     Status := Truncated;
                  end if;
                  Pos := Pos + 1;
               end Get;

               --  An EBML lace size VINT (RFC 9559 section 10.3.3).
               procedure Get_Vint (Value : out U64; Length : out Natural) is
                  First : Byte;
               begin
                  Value := 0;
                  Length := 0;
                  Get (First);
                  if Status /= Ok then
                     return;
                  end if;
                  Length := Ebml.Vint_Length (First);
                  if Length = 0 then
                     Lace_Error ("invalid EBML lace size");
                     return;
                  end if;
                  declare
                     Bytes : Byte_Array (1 .. Byte_Offset (Length));
                     Unknown : Boolean;
                  begin
                     Bytes (1) := First;
                     for I in 2 .. Bytes'Last loop
                        Get (Bytes (I));
                        if Status /= Ok then
                           return;
                        end if;
                     end loop;
                     Ebml.Decode_Size (Bytes, Value, Unknown);
                     if Unknown then
                        Lace_Error ("reserved EBML lace size");
                     end if;
                  end;
               end Get_Vint;

               Sum : Byte_Count := 0;
            begin
               Status := Ok;
               Block_Time (D, Env, D.Read, H, Base, Status);
               if Status /= Ok then
                  return;
               end if;
               if Lacing /= 0 then
                  declare
                     N : Byte;
                  begin
                     Get (N);
                     if Status /= Ok then
                        return;
                     end if;
                     Count := Natural (N) + 1;
                  end;
                  case Lacing is
                     when 1 =>
                        --  Xiph lacing: each size but the last as a run of 255s and a final byte.
                        for K in 1 .. Count - 1 loop
                           loop
                              declare
                                 B : Byte;
                              begin
                                 Get (B);
                                 if Status /= Ok then
                                    return;
                                 end if;
                                 Sizes (K) := Sizes (K) + Byte_Count (B);
                                 exit when B /= 255;
                              end;
                           end loop;
                        end loop;
                     when 3 =>
                        --  EBML lacing: the first size, then signed differences.
                        declare
                           V   : U64;
                           Len : Natural;
                           Previous : Integer_64;
                        begin
                           Get_Vint (V, Len);
                           if Status /= Ok then
                              return;
                           end if;
                           if Count > 1 then
                              if V > U64 (Stop - H.Data) then
                                 Lace_Error ("EBML lace size beyond the block");
                                 return;
                              end if;
                              Sizes (1) := Byte_Count (V);
                              Previous := Integer_64 (V);
                              for K in 2 .. Count - 1 loop
                                 Get_Vint (V, Len);
                                 if Status /= Ok then
                                    return;
                                 end if;
                                 declare
                                    Bias  : constant Integer_64 := 2 ** (7 * Len - 1) - 1;
                                    Value : constant Integer_64 := Previous + (Integer_64 (V) - Bias);
                                 begin
                                    if Value < 0 or else Value > Integer_64 (Stop - H.Data) then
                                       Lace_Error ("EBML lace size out of range");
                                       return;
                                    end if;
                                    Sizes (K) := Byte_Count (Value);
                                    Previous := Value;
                                 end;
                              end loop;
                           end if;
                        end;
                     when others =>
                        --  Fixed-size lacing.
                        if (Stop - Pos) mod Byte_Count (Count) /= 0 then
                           Lace_Error ("fixed lacing does not divide the block");
                           return;
                        end if;
                        for K in 1 .. Count - 1 loop
                           Sizes (K) := (Stop - Pos) / Byte_Count (Count);
                        end loop;
                  end case;
                  for K in 1 .. Count - 1 loop
                     Sum := Sum + Sizes (K);
                  end loop;
                  if Pos > Stop or else Sum > Stop - Pos then
                     Lace_Error ("lace sizes exceed the block");
                     return;
                  end if;
               end if;
               Sizes (Count) := Stop - Pos - Sum;
               if Stop - Pos > Env.Bounds.Max_Packet_Bytes then
                  Add (Env.Diagnostics, Packet_Limit, Detail => "block larger than Max_Packet_Bytes",
                       Offset => Long_Long_Integer (H.Element_Start));
                  Status := Over_Limit;
                  return;
               end if;
               Read_Payload (Env, Pos, Stop - Pos, Storage, Status);
               if Status /= Ok then
                  return;
               end if;
               if H.Has_Addition and then H.Add_Size > 0 then
                  Read_Payload (Env, H.Add_Data, H.Add_Size, Side, Status);
                  if Status /= Ok then
                     return;
                  end if;
               end if;
               declare
                  First : Byte_Offset := 1;
               begin
                  for K in 1 .. Count loop
                     declare
                        F : Lace_Frame;
                        Size : constant Byte_Count := Sizes (K);
                     begin
                        F.Offset := Pos + Byte_Count (First - 1);
                        --  DiscardPadding (RFC 9559 §5.1.3.5.7) trims the end of the block when positive and
                        --  its start when negative: the last or the first of its frames.
                        if (H.Discard_Padding > 0 and then K = Count) or else (H.Discard_Padding < 0 and then K = 1)
                        then
                           F.Discard_Padding := H.Discard_Padding;
                        end if;
                        if K = 1 then
                           F.Side := Side;
                           F.PTS := Base;
                        elsif Base.Known and then T.Default_Duration > 0
                          and then Tick (T.Default_Duration) <= (Tick'Last - abs Base.Value) / Tick (K)
                        then
                           F.PTS := Videolib.Timestamps.At_Tick (Base.Value + Tick (K - 1) * Tick (T.Default_Duration));
                        end if;
                        if Count = 1 and then H.Has_Duration and then H.Duration <= U64 (Tick'Last) / U64 (D.Scale)
                        then
                           F.Duration := Videolib.Timestamps.At_Tick (Tick (H.Duration) * Tick (D.Scale));
                        elsif T.Default_Duration > 0 then
                           F.Duration := Videolib.Timestamps.At_Tick (Tick (T.Default_Duration));
                        end if;
                        if Size > 0 then
                           if T.Deflated then
                              Expand (Env, Storage.Data (First .. First + Byte_Offset (Size) - 1), F.Storage, Status);
                              if Status = Ok and then not Buffers.Is_Null (F.Storage) then
                                 F.First := 1;
                                 F.Last := Byte_Offset (F.Storage.Length);
                              elsif Status /= Ok then
                                 D.Pending.Clear;
                                 return;
                              end if;
                           elsif T.Strip.Is_Empty then
                              F.Storage := Storage;
                              F.First := First;
                              F.Last := First + Byte_Offset (Size) - 1;
                           else
                              --  Header stripping: the removed bytes come back before the frame.
                              declare
                                 Whole : Buffers.Shared_Buffer;
                                 Prefix : constant Natural := Natural (T.Strip.Length);
                              begin
                                 Buffers.Allocate (Whole, Env.Account, Byte_Count (Prefix) + Size, Status);
                                 if Status /= Ok then
                                    D.Pending.Clear;
                                    return;
                                 end if;
                                 for I in 0 .. Prefix - 1 loop
                                    Whole.Data (Byte_Offset (I + 1)) := T.Strip (I);
                                 end loop;
                                 Whole.Data (Byte_Offset (Prefix) + 1 .. Byte_Offset (Prefix) + Byte_Offset (Size)) :=
                                   Storage.Data (First .. First + Byte_Offset (Size) - 1);
                                 F.Storage := Whole;
                                 F.First := 1;
                                 F.Last := Byte_Offset (Prefix) + Byte_Offset (Size);
                              end;
                           end if;
                           --  A frame that could not be expanded is left out.
                           if not Buffers.Is_Null (F.Storage) then
                              D.Pending.Append (F);
                           end if;
                        end if;
                        First := First + Byte_Offset (Size);
                     end;
                  end loop;
               end;
               D.Pending_Track := H.Track_Index;
               D.Pending_Key := H.Key;
               D.Pending_Discardable := H.Simple and then (H.Flags and 1) = 1;
            end;
         end if;
      end loop;
   end Next_Packet;

   overriding procedure Seek
     (D      : in out Matroska_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code)
   is
      Index  : Natural := 0;
      Number : U64 := 0;

      --  Position the packet cursor at the first key block of the track at or after Time in the Cluster at
      --  Cluster_Pos; Found is False when the Cluster holds none.
      procedure At_Cue (Cluster_Pos : Byte_Count; Time : Tick; Found : out Boolean) is
         C : Cursor := (Pos => Cluster_Pos, others => <>);
         E : Element;
         H : Block_Header;
         Got : Boolean;
         Steps : Natural_64 := 0;
         When_T : Videolib.Timestamps.Timestamp;
      begin
         Found := False;
         Read_Element (D, Env, Cluster_Pos, D.Segment_End, E, Status, 2, Allow_Unknown => True);
         if Status /= Ok or else E.Id /= Cluster_Id then
            Status := (if Status in Cancelled | Timed_Out | Io_Error then Status else Ok);
            return;
         end if;
         loop
            Next_Block (D, Env, C, H, Got, Status);
            exit when Status /= Ok or else not Got or else C.Cluster_Start /= Cluster_Pos;
            Steps := Steps + 1;
            exit when Steps > Env.Bounds.Max_Seek_Scan_Packets;
            if H.Track_Index = Index and then H.Key then
               Block_Time (D, Env, C, H, When_T, Status);
               exit when Status /= Ok;
               if When_T.Known and then When_T.Value >= Time then
                  C.Pos := H.Element_Start;
                  D.Read := C;
                  Landed := When_T;
                  Found := True;
                  return;
               end if;
            end if;
         end loop;
         if Status = Malformed or else Status = Truncated then
            Status := Ok;
         end if;
      end At_Cue;

      --  After landing: go back to where the packets start that the decoders of other tracks need before the time
      --  reached, by the cues of any track or the keys scanned. Next_Packet gives nothing else before the landing.
      procedure Step_Back is
         Need  : Natural_64 := 0;
         Goal  : Tick;
         Early : Cursor := (Pos => D.First_Cluster, others => <>);
         Best  : Tick := Tick'First;

         --  The blocks looked at for one that decoding can start at.
         Looked : Natural_64 := 0;

         --  Whether every track whose decoding can start at certain packets only has one from Early to Goal. Laced and
         --  compressed blocks count as having none, which takes the search further back than needed.
         function Startable return Boolean is
            Missing : array (1 .. Natural (D.Tracks.Length)) of Boolean := [others => False];
            C    : Cursor := Early;
            H    : Block_Header;
            Got  : Boolean;
            Time : Videolib.Timestamps.Timestamp;
            Head : Byte_Array (0 .. 0);
         begin
            for K in Missing'Range loop
               Missing (K) := K /= Index and then D.Tracks (K).Usable and then D.Tracks (K).Seldom;
            end loop;
            while (for some M of Missing => M) loop
               Looked := Looked + 1;
               if Looked > Env.Bounds.Max_Seek_Scan_Packets then
                  return True;
               end if;
               Next_Block (D, Env, C, H, Got, Status);
               if Status /= Ok then
                  return True;
               elsif not Got then
                  return False;
               end if;
               if H.Track_Index > 0 and then Missing (H.Track_Index) then
                  Block_Time (D, Env, C, H, Time, Status);
                  if Status /= Ok then
                     return True;
                  elsif Time.Known and then Time.Value > Goal then
                     return False;
                  elsif (H.Flags / 2) mod 4 = 0 and then not D.Tracks (H.Track_Index).Deflated
                    and then D.Tracks (H.Track_Index).Strip.Is_Empty
                  then
                     Read_Exact (Env, H.Data + H.Header_Length, Head, Status);
                     if Status /= Ok then
                        return True;
                     end if;
                     Missing (H.Track_Index) := not Audio_Lead.Starts (Head (0));
                  end if;
               end if;
            end loop;
            return True;
         end Startable;

         --  Early becomes the last known place at or before a time, the first cluster when there is none.
         procedure Choose (Time : Tick) is
         begin
            Early := (Pos => D.First_Cluster, others => <>);
            Best := Tick'First;
            if D.Cues_Valid then
               for Q of D.Cues loop
                  if Q.Time <= Time and then Q.Time > Best then
                     Best := Q.Time;
                     Early := (Pos => Q.Cluster, others => <>);
                  end if;
               end loop;
            elsif not Key_Indexes.Is_Empty (D.Keys) then
               declare
                  Key : constant Natural := Key_Indexes.Locate (D.Keys, Time, Key_Indexes.At_Or_Before);
               begin
                  if Key > 0 then
                     Early := Key_Indexes.Point (D.Keys, Key).Where;
                     Best := Key_Indexes.Point (D.Keys, Key).Time;
                  end if;
               end;
            end if;
         end Choose;
      begin
         for K in 1 .. Natural (D.Tracks.Length) loop
            if K /= Index and then D.Tracks (K).Usable then
               Need := Natural_64'Max (Need, D.Tracks (K).Reach);
            end if;
         end loop;
         if Need = 0 or else not Landed.Known or else Landed.Value < Tick'First + Tick (Need) then
            return;
         end if;
         Goal := Landed.Value - Tick (Need);
         Choose (Goal);
         while Best > Tick'First and then not Startable loop
            Choose (Best - 1);
         end loop;
         if Status in Cancelled | Timed_Out then
            return;
         end if;
         Status := Ok;
         if Early.Pos in 1 .. D.Read.Pos - 1 then
            D.Shown_From := D.Read.Pos;
            D.Read := Early;
         end if;
      end Step_Back;
   begin
      Landed := Videolib.Timestamps.Unknown;
      Status := Ok;
      for K in 1 .. Natural (D.Tracks.Length) loop
         if D.Tracks (K).Id = Track then
            Index := K;
            Number := D.Tracks (K).Number;
         end if;
      end loop;
      if Index = 0 then
         Status := Invalid_Argument;
         return;
      elsif not Videolib.Sources.Can_Seek (Env.Source.all) then
         Status := Not_Seekable;
         return;
      end if;
      D.Pending.Clear;
      D.Shown_From := 0;

      --  Cues first.
      if D.Cues_Valid then
         declare
            Best : Natural := 0;
         begin
            for K in 1 .. Natural (D.Cues.Length) loop
               declare
                  Q : constant Cue_Entry := D.Cues (K);
               begin
                  if Q.Track = Number then
                     if Choice = At_Or_Before then
                        if Q.Time <= Target and then (Best = 0 or else Q.Time >= D.Cues (Best).Time) then
                           Best := K;
                        end if;
                     elsif Q.Time >= Target and then (Best = 0 or else Q.Time < D.Cues (Best).Time) then
                        Best := K;
                     end if;
                  end if;
               end;
            end loop;
            if Best = 0 and then Choice = At_Or_Before then
               --  Before every cue: the earliest one.
               for K in 1 .. Natural (D.Cues.Length) loop
                  if D.Cues (K).Track = Number and then (Best = 0 or else D.Cues (K).Time < D.Cues (Best).Time) then
                     Best := K;
                  end if;
               end loop;
            end if;
            if Best > 0 then
               declare
                  Found : Boolean;
               begin
                  At_Cue (D.Cues (Best).Cluster, D.Cues (Best).Time, Found);
                  if Status /= Ok then
                     return;
                  elsif Found then
                     Step_Back;
                     return;
                  end if;
                  Add (Env.Diagnostics, Mkv_Cue_Invalid, Warning,
                       "cue does not lead to a key block; using a scan instead",
                       Offset => Long_Long_Integer (D.Cues (Best).Cluster));
                  D.Cues_Valid := False;
               end;
            elsif Choice = At_Or_After then
               declare
                  Any : Boolean := False;
               begin
                  for Q of D.Cues loop
                     Any := Any or else Q.Track = Number;
                  end loop;
                  if Any then
                     Status := End_Of_Stream;
                     return;
                  end if;
               end;
            end if;
         end;
      end if;

      --  A lazy index of the track's key blocks.
      if D.Keys_Track /= Number then
         Key_Indexes.Start (D.Keys, D.Account, Env.Bounds.Max_Index_Entries, Entry_Cost);
         D.Keys_Track := Number;
         D.Scan := (Pos => D.First_Cluster, Done => D.First_Cluster = 0, others => <>);
      end if;
      declare
         Start : constant Byte_Count := D.Scan.Pos;
         H     : Block_Header;
         Got   : Boolean;
         T     : Videolib.Timestamps.Timestamp;

         function Enough return Boolean is
           (not Key_Indexes.Is_Empty (D.Keys)
            and then (if Choice = At_Or_Before then Key_Indexes.Last_Time (D.Keys) > Target
                      else Key_Indexes.Last_Time (D.Keys) >= Target));
      begin
         while not D.Scan.Done and then not Enough loop
            declare
               Before : constant Cursor := D.Scan;
            begin
               Next_Block (D, Env, D.Scan, H, Got, Status);
               if Status /= Ok then
                  return;
               end if;
               exit when not Got;
               if H.Track_Index = Index and then H.Key then
                  Block_Time (D, Env, D.Scan, H, T, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  if T.Known then
                     declare
                        At_Block : Cursor := D.Scan;
                     begin
                        At_Block.Pos := H.Element_Start;
                        Key_Indexes.Append (D.Keys, T.Value, At_Block, Status);
                     end;
                     if Status /= Ok then
                        if Status = Over_Limit then
                           Add (Env.Diagnostics, Index_Limit, Detail => "Matroska key index limit reached");
                        end if;
                        D.Scan := Before;
                        return;
                     end if;
                  end if;
               end if;
               if D.Scan.Pos - Start > Env.Bounds.Max_Seek_Scan_Bytes then
                  Add (Env.Diagnostics, Index_Limit, Detail => "seek scan beyond Max_Seek_Scan_Bytes");
                  Status := Over_Limit;
                  return;
               end if;
            end;
         end loop;
      end;
      if Key_Indexes.Is_Empty (D.Keys) then
         Add (Env.Diagnostics, Seek_No_Sync_Point, Detail => "no key block of the track");
         Status := Not_Seekable;
         return;
      end if;
      declare
         Chosen : Natural :=
           Key_Indexes.Locate (D.Keys, Target,
                               (if Choice = At_Or_Before then Key_Indexes.At_Or_Before else Key_Indexes.At_Or_After));
      begin
         if Chosen = 0 then
            if Choice = At_Or_Before then
               Chosen := 1;
            else
               Status := End_Of_Stream;
               D.Read := (Done => True, others => <>);
               return;
            end if;
         end if;
         D.Read := Key_Indexes.Point (D.Keys, Chosen).Where;
         Landed := Videolib.Timestamps.At_Tick (Key_Indexes.Point (D.Keys, Chosen).Time);
         Status := Ok;
         Step_Back;
      end;
   end Seek;

   overriding procedure Close (D : in out Matroska_Demuxer) is
   begin
      D.Cues.Clear;
      Key_Indexes.Clear (D.Keys);
      D.Pending.Clear;
      if D.Charged > 0 then
         Memory_Budget.Release (D.Account, D.Charged);
         D.Charged := 0;
      end if;
      D.Cues_Valid := False;
   end Close;

end Videolib.Internal.Containers.Matroska;
