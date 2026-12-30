with Ada.Characters.Handling;
with Ada.Containers.Ordered_Sets;
with Ada.Strings.Unbounded;
with Interfaces;
with Videolib.Internal.Video_Tags;
with Videolib.Internal.Wave_Formats;
with Videolib.Pixel_Formats;
with Videolib.Tracks;
with Videolib.Internal.Byte_Readers;
with Videolib.Internal.Packet_Bridge;

package body Videolib.Internal.Containers.AVI is

   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;
   use type Videolib.Tracks.Track_Kind;
   use type Ada.Containers.Count_Type;
   use type Interfaces.Unsigned_32;
   use Ada.Strings.Unbounded;
   use Videolib.Diagnostics;

   --  The memory charged for one packet list entry (the entry and the vector's slack).
   Entry_Charge : constant Byte_Count := 48;

   --  idx1 flags (AVI 1.0 AVIINDEXENTRY).
   Flag_List     : constant Interfaces.Unsigned_32 := 16#0000_0001#;
   Flag_Keyframe : constant Interfaces.Unsigned_32 := 16#0000_0010#;

   --  strh flag AVISF_DISABLED.
   Flag_Disabled : constant Interfaces.Unsigned_32 := 16#0000_0001#;

   --  OpenDML standard index entry: bit 31 of the size marks a chunk that is not a key frame.
   Not_Key_Bit : constant Interfaces.Unsigned_32 := 16#8000_0000#;

   --  OpenDML index types and sub-types.
   Index_Of_Indexes : constant := 16#00#;
   Index_Of_Chunks  : constant := 16#01#;
   Two_Field_Index  : constant := 16#01#;

   --  Index entries read at a time.
   Block_Entries : constant := 4_096;

   --  The longest strf prefix that is parsed; the rest is codec private data.
   Max_Format_Header : constant := 64;

   subtype FCC is String (1 .. 4);

   package Offset_Sets is new Ada.Containers.Ordered_Sets (Byte_Count);

   function To_FCC (Data : Byte_Array; Index : Byte_Offset) return FCC is
      Result : FCC;
   begin
      for I in Result'Range loop
         Result (I) := Character'Val (Data (Index + Byte_Offset (I - 1)));
      end loop;
      return Result;
   end To_FCC;

   function U8 (Data : Byte_Array; Index : Byte_Offset) return Natural is (Natural (Data (Index)));

   function U16 (Data : Byte_Array; Index : Byte_Offset) return Natural_64 is
     (Natural_64 (Byte_Readers.LE_16 (Data, Index)));

   function U32 (Data : Byte_Array; Index : Byte_Offset) return Natural_64 is
     (Natural_64 (Byte_Readers.LE_32 (Data, Index)));

   function Bits (Data : Byte_Array; Index : Byte_Offset) return Interfaces.Unsigned_32 is
     (Byte_Readers.LE_32 (Data, Index));

   function S32 (Data : Byte_Array; Index : Byte_Offset) return Long_Long_Integer is
      Value : constant Natural_64 := U32 (Data, Index);
   begin
      return (if Value >= 2 ** 31 then Long_Long_Integer (Value) - 2 ** 32 else Long_Long_Integer (Value));
   end S32;

   --  A 64-bit little-endian offset; Valid is False beyond Byte_Count.
   procedure U64 (Data : Byte_Array; Index : Byte_Offset; Value : out Byte_Count; Valid : out Boolean) is
      Low  : constant Natural_64 := U32 (Data, Index);
      High : constant Natural_64 := U32 (Data, Index + 4);
   begin
      Valid := High < 2 ** 31;
      Value := (if Valid then Byte_Count (High) * 2 ** 32 + Byte_Count (Low) else 0);
   end U64;

   function Padded (Size : Byte_Count) return Byte_Count is (Size + Size mod 2);

   --  Whether Size bytes from Start end at or before Limit.
   function Fits (Start, Size, Limit : Byte_Count) return Boolean is (Start <= Limit and then Size <= Limit - Start);

   --  The stream a chunk identifier such as "01wb" names, or -1.
   function Stream_Of (Id : FCC) return Integer is
     (if Id (1) in '0' .. '9' and then Id (2) in '0' .. '9'
      then (Character'Pos (Id (1)) - Character'Pos ('0')) * 10 + Character'Pos (Id (2)) - Character'Pos ('0')
      else -1);

   --  Whether a chunk identifier names stream data: compressed or DIB video, audio or text.
   function Is_Data_Chunk (Id : FCC) return Boolean is
     (Stream_Of (Id) >= 0 and then Id (3 .. 4) /= "pc");

   function Reduce (Numerator, Denominator : Positive_64) return Ratio is
      A : Positive_64 := Numerator;
      B : Natural_64 := Natural_64 (Denominator);
      T : Natural_64;
   begin
      while B /= 0 loop
         T := Natural_64 (A) mod B;
         A := Positive_64 (B);
         B := T;
      end loop;
      return (Numerator / A, Denominator / A);
   end Reduce;

   procedure Chunk_Header
     (Env    : in out Environment;
      Offset : Byte_Count;
      Id     : out FCC;
      Size   : out Byte_Count;
      Status : out Status_Code)
   is
      Head : Byte_Array (1 .. 8);
   begin
      Id := "    ";
      Size := 0;
      Read_Exact (Env, Offset, Head, Status);
      if Status = Ok then
         Id := To_FCC (Head, 1);
         Size := Byte_Count (U32 (Head, 5));
      end if;
   end Chunk_Header;

   procedure List_Type
     (Env    : in out Environment;
      Offset : Byte_Count;
      Id     : out FCC;
      Status : out Status_Code)
   is
      Head : Byte_Array (1 .. 4);
   begin
      Id := "    ";
      Read_Exact (Env, Offset, Head, Status);
      if Status = Ok then
         Id := To_FCC (Head, 1);
      end if;
   end List_Type;

   procedure Overflow (Env : in out Environment; Offset : Byte_Count; Status : out Status_Code) is
   begin
      Add (Env.Diagnostics, Avi_Chunk_Overflow, Detail => "chunk extends beyond its parent",
           Offset => Long_Long_Integer (Offset));
      Status := Malformed;
   end Overflow;

   ----------------------------------------------------------------------------------------------------------
   --  Packet list.
   ----------------------------------------------------------------------------------------------------------

   procedure Clear_Entries (D : in out AVI_Demuxer) is
   begin
      D.Entries.Clear;
      for S of D.Streams loop
         S.Latest := 0;
      end loop;
      if D.Charged > 0 then
         Memory_Budget.Release (D.Account, D.Charged);
         D.Charged := 0;
      end if;
   end Clear_Entries;

   --  Append an entry; Added is False (and Status Ok) when Max_Index_Entries is reached.
   procedure Add_Entry
     (D      : in out AVI_Demuxer;
      Env    : in out Environment;
      Item   : Chunk_Entry;
      Added  : out Boolean;
      Status : out Status_Code) is
   begin
      Added := False;
      Status := Ok;
      if Natural_64 (D.Entries.Length) >= Env.Bounds.Max_Index_Entries
        or else D.Entries.Length = Ada.Containers.Count_Type'Last
      then
         return;
      end if;
      Memory_Budget.Reserve (D.Account, Entry_Charge, Status);
      if Status /= Ok then
         return;
      end if;
      D.Charged := D.Charged + Entry_Charge;
      if D.Streams (Item.Stream).Kind = Audio_Stream then
         --  Chunks without data, which are not listed, prolong the one before them.
         declare
            Latest : Natural renames D.Streams (Item.Stream).Latest;
         begin
            if Latest > 0 then
               declare
                  Before : Chunk_Entry renames D.Entries (Latest - 1);
               begin
                  Before.Duration := Tick'Max (Before.Duration, Item.Time - Before.Time);
               end;
            end if;
            Latest := Natural (D.Entries.Length) + 1;
         end;
      end if;
      D.Entries.Append (Item);
      Added := True;
   end Add_Entry;

   --  How many ticks a chunk of a stream lasts. An empty chunk repeats a picture; for sound it counts only where the
   --  header gives no size of a block, as in files whose clock is finer than their packets are long.
   function Ticks_Of (S : Stream_State; Size : Byte_Count) return Tick is
     (if S.Kind /= Audio_Stream then 1
      elsif S.Sample_Size > 0 then Tick (Natural_64 (Size) / S.Sample_Size)
      elsif S.Block > 0 then Tick ((Natural_64 (Size) + S.Block - 1) / S.Block)
      else 1);

   --  Advance a stream's tick counter, refusing an overflow.
   procedure Advance (Counter : in out Tick; By : Tick; Status : out Status_Code) is
   begin
      if Counter > Tick'Last - By then
         Status := Malformed;
      else
         Counter := Counter + By;
         Status := Ok;
      end if;
   end Advance;

   ----------------------------------------------------------------------------------------------------------
   --  Header parsing.
   ----------------------------------------------------------------------------------------------------------

   --  Codec and raw layout of a video stream from its BITMAPINFOHEADER.
   procedure Map_Video
     (Compression : FCC;
      Numeric     : Natural_64;
      Bit_Count   : Natural_64;
      Negative_H  : Boolean;
      Track       : in out Videolib.Tracks.Track_Info;
      Intra       : out Boolean)
   is
      use Videolib.Pixel_Formats;
      Upper : constant FCC := Ada.Characters.Handling.To_Upper (Compression);
      V     : Videolib.Tracks.Video_Description renames Track.Video;

      procedure Raw (Format : Pixel_Format; Alignment : Positive; Bottom_Up : Boolean; Swap : Boolean := False) is
      begin
         Track.Codec := Raw_Video;
         V.Format_Known := True;
         V.Native_Format := Format;
         V.Bit_Depth := 8;
         V.Raw_Row_Alignment := Alignment;
         V.Raw_Bottom_Up := Bottom_Up;
         V.Raw_Swap_Chroma := Swap;
         Intra := True;
      end Raw;
   begin
      Intra := False;
      Track.Support := Ok;
      if Numeric = 0 then
         --  BI_RGB: rows padded to four bytes, bottom-up unless the height is negative.
         Track.Codec_Tag := To_Unbounded_String ("BI_RGB" & Natural_64'Image (Bit_Count));
         case Bit_Count is
            when 24 => Raw (BGR_24, 4, not Negative_H);
            when 32 => Raw (BGRX_32, 4, not Negative_H);
            when others =>
               Track.Codec := Raw_Video;
               Intra := True;
               Track.Support := Unsupported_Feature;
         end case;
         return;
      end if;
      Track.Codec_Tag := To_Unbounded_String (Compression);
      if Upper in "YUY2" | "YUYV" then
         Raw (YUYV_422, 1, False);
      elsif Upper in "I420" | "IYUV" then
         Raw (YUV420_8, 1, False);
      elsif Upper = "YV12" then
         Raw (YUV420_8, 1, False, Swap => True);
      elsif Upper in "Y800" | "Y8  " | "GREY" then
         Raw (Gray_8, 1, False);
      elsif Upper = "MJPG" then
         Track.Codec := MJPEG;
         V.Bit_Depth := 8;
         Intra := True;
      else
         Track.Codec := Videolib.Internal.Video_Tags.Codec_Of (Compression);
      end if;
   end Map_Video;

   --  The text of a NUL-padded string chunk, at most Max bytes of it.
   procedure Read_Text
     (Env    : in out Environment;
      Offset : Byte_Count;
      Size   : Byte_Count;
      Text   : out Unbounded_String;
      Status : out Status_Code)
   is
      Length : constant Byte_Count := Byte_Count'Min (Size, Env.Bounds.Max_Metadata_Field);
   begin
      Text := Null_Unbounded_String;
      Status := Ok;
      if Length = 0 then
         return;
      end if;
      declare
         Data : Byte_Array (1 .. Byte_Offset (Length));
         Last : Byte_Offset := Data'Last;
      begin
         Read_Exact (Env, Offset, Data, Status);
         if Status /= Ok then
            return;
         end if;
         while Last >= Data'First and then Data (Last) = 0 loop
            Last := Last - 1;
         end loop;
         declare
            Raw : String (1 .. Natural (Last));
         begin
            for I in Raw'Range loop
               Raw (I) := Character'Val (Data (Byte_Offset (I)));
            end loop;
            Text := To_Unbounded_String (Clean_Text (Env, Raw));
         end;
         if Size > Length then
            Add (Env.Diagnostics, Field_Truncated, Warning, "text longer than Max_Metadata_Field",
                 Offset => Long_Long_Integer (Offset));
         end if;
      end;
   end Read_Text;

   --  Time a stream of ADPCM blocks by its sample rate: the header states a byte rate rounded to whole bytes, which
   --  strays over a long file. Each block of Align bytes holds Frames frames, and a time unit is Sample_Size bytes.
   procedure Time_Blocks (S : in out Stream_State; Rate, Align, Frames : Natural_64) is
   begin
      if S.Rate_Known and then Rate > 0 and then Align > 0 and then Frames > 0 and then S.Sample_Size > 0 then
         S.Base := Videolib.Timestamps.Make
           (Positive_64 (Frames * S.Sample_Size), Positive_64 (Rate * Align));
      end if;
   end Time_Blocks;

   procedure Parse_Strl
     (D      : in out AVI_Demuxer;
      Env    : in out Environment;
      First  : Byte_Count;
      Last   : Byte_Count;
      Number : Stream_Number;
      Info   : in out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      S          : Stream_State renames D.Streams (Number);
      Pos        : Byte_Count := First;
      Id         : FCC;
      Size       : Byte_Count;
      Strh       : Byte_Array (1 .. 56) := [others => 0];
      Have_Strh  : Boolean := False;
      Strf       : Byte_Array (1 .. Max_Format_Header) := [others => 0];
      Strf_Size  : Byte_Count := 0;
      Strf_At    : Byte_Count := 0;
      Have_Strf  : Boolean := False;
      Vprp       : Byte_Array (1 .. 36) := [others => 0];
      Have_Vprp  : Boolean := False;
      Track      : Videolib.Tracks.Track_Info;
      Name       : Unbounded_String;
   begin
      S := (others => <>);
      Status := Ok;
      while Last >= 8 and then Pos <= Last - 8 loop
         Chunk_Header (Env, Pos, Id, Size, Status);
         if Status /= Ok then
            return;
         elsif not Fits (Pos + 8, Size, Last) then
            Overflow (Env, Pos, Status);
            return;
         end if;
         declare
            Data : constant Byte_Count := Pos + 8;
         begin
            if Id = "strh" then
               if Size < 48 then
                  Add (Env.Diagnostics, Avi_Bad_Stream_Header, Detail => "strh shorter than 48 bytes",
                       Offset => Long_Long_Integer (Pos));
                  Status := Malformed;
                  return;
               end if;
               Read_Exact (Env, Data, Strh (1 .. Byte_Offset (Byte_Count'Min (Size, 56))), Status);
               Have_Strh := True;
            elsif Id = "strf" then
               Strf_Size := Size;
               Strf_At := Data;
               Read_Exact (Env, Data, Strf (1 .. Byte_Offset (Byte_Count'Min (Size, Max_Format_Header))), Status);
               Have_Strf := True;
            elsif Id = "strn" then
               Read_Text (Env, Data, Size, Name, Status);
            elsif Id = "indx" then
               S.Has_Super := True;
               S.Super_Offset := Data;
               S.Super_Size := Size;
            elsif Id = "vprp" and then Size >= 36 then
               Read_Exact (Env, Data, Vprp, Status);
               Have_Vprp := True;
            end if;
            if Status /= Ok then
               return;
            end if;
            Pos := Data + Padded (Size);
         end;
      end loop;

      if not Have_Strh then
         Add (Env.Diagnostics, Avi_Missing_Header, Detail => "stream list without strh",
              Offset => Long_Long_Integer (First));
         Status := Malformed;
         return;
      end if;

      declare
         Kind_Code : constant FCC := To_FCC (Strh, 1);
         Handler   : constant FCC := To_FCC (Strh, 5);
         Flags     : constant Interfaces.Unsigned_32 := Bits (Strh, 9);
         Scale     : constant Natural_64 := U32 (Strh, 21);
         Rate      : constant Natural_64 := U32 (Strh, 25);
         Start     : constant Natural_64 := U32 (Strh, 29);
         Length    : constant Natural_64 := U32 (Strh, 33);
         Sample    : constant Natural_64 := U32 (Strh, 45);
         Format    : Byte_Array renames Strf (1 .. Byte_Offset (Byte_Count'Min (Strf_Size, Max_Format_Header)));
         Extra_At  : Byte_Count := 0;
         Extra_Len : Byte_Count := 0;
      begin
         Track.Id := Track_Id (Number) + 1;
         Track.Container_Number := Natural_64 (Number);
         Track.Enabled := (Flags and Flag_Disabled) = 0;
         Track.Name := Name;
         S.Start := Tick (Start);
         S.Sample_Size := Sample;
         if Scale > 0 and then Rate > 0 then
            S.Rate_Known := True;
            S.Base := Videolib.Timestamps.Make (Positive_64 (Scale), Positive_64 (Rate));
            Track.Time_Base := S.Base;
            Track.Start := Videolib.Timestamps.At_Tick (S.Start);
            Track.Duration := Videolib.Timestamps.At_Tick (Tick (Length));
         else
            Add (Env.Diagnostics, Avi_Bad_Stream_Header, Warning, "dwScale or dwRate is zero: timestamps unknown",
                 Track => Track.Id);
         end if;

         if Kind_Code = "vids" then
            S.Kind := Video_Stream;
            Track.Kind := Videolib.Tracks.Video_Track;
            if S.Rate_Known then
               Track.Video.Rate_Known := True;
               Track.Video.Frame_Rate := Reduce (Positive_64 (Rate), Positive_64 (Scale));
            end if;
            if not Have_Strf or else Strf_Size < 40 then
               Add (Env.Diagnostics, Avi_Bad_Format, Detail => "video format shorter than BITMAPINFOHEADER",
                    Track => Track.Id);
               Track.Codec := Unknown_Codec;
               Track.Codec_Tag := To_Unbounded_String (Handler);
               Track.Support := Malformed;
            else
               declare
                  Width  : constant Long_Long_Integer := S32 (Format, 5);
                  Height : constant Long_Long_Integer := S32 (Format, 9);
               begin
                  Map_Video (To_FCC (Format, 17), U32 (Format, 17), U16 (Format, 15), Height < 0, Track, S.Intra);
                  if Width <= 0 or else Height = 0 or else Width > Long_Long_Integer (Natural'Last)
                    or else abs Height > Long_Long_Integer (Natural'Last)
                  then
                     Add (Env.Diagnostics, Avi_Bad_Format, Detail => "invalid frame size", Track => Track.Id);
                     Track.Support := Malformed;
                  else
                     Track.Video.Size_Known := True;
                     Track.Video.Coded_Width := Natural (Width);
                     Track.Video.Coded_Height := Natural (abs Height);
                  end if;
                  Extra_At := 40;
                  Extra_Len := Strf_Size - 40;
               end;
               if Have_Vprp and then Track.Video.Size_Known then
                  declare
                     Aspect : constant Natural_64 := U32 (Vprp, 21);
                     Ax     : constant Natural_64 := Aspect / 65_536;
                     Ay     : constant Natural_64 := Aspect mod 65_536;
                     Fields : constant Natural_64 := U32 (Vprp, 33);
                     W      : constant Positive_64 := Positive_64 (Track.Video.Coded_Width);
                     H      : constant Positive_64 := Positive_64 (Track.Video.Coded_Height);
                  begin
                     if Ax > 0 and then Ay > 0 then
                        --  Display aspect Ax:Ay over W x H samples: each sample is (Ax * H) : (Ay * W).
                        Track.Video.Aspect_Known := True;
                        Track.Video.Sample_Aspect := Reduce (Positive_64 (Ax) * H, Positive_64 (Ay) * W);
                     end if;
                     Track.Video.Scan :=
                       (if Fields = 1 then Videolib.Tracks.Progressive
                        elsif Fields = 2 then Videolib.Tracks.Interlaced else Videolib.Tracks.Unknown_Scan);
                  end;
               end if;
            end if;
         elsif Kind_Code = "auds" then
            S.Kind := Audio_Stream;
            S.Intra := True;
            Track.Kind := Videolib.Tracks.Audio_Track;
            if not Have_Strf or else Strf_Size < 14 then
               Add (Env.Diagnostics, Avi_Bad_Format, Detail => "audio format shorter than WAVEFORMAT",
                    Track => Track.Id);
               Track.Support := Malformed;
            else
               declare
                  Tag : Natural_64 := U16 (Format, 1);
               begin
                  Track.Audio.Channels_Known := True;
                  Track.Audio.Channels := Natural (U16 (Format, 3));
                  Track.Audio.Rate_Known := True;
                  Track.Audio.Sample_Rate := U32 (Format, 5);
                  if Strf_Size >= 16 then
                     Track.Audio.Bits_Known := True;
                     Track.Audio.Bits_Per_Sample := Natural (U16 (Format, 15));
                  end if;
                  if Strf_Size >= 18 then
                     declare
                        Extra : constant Byte_Count :=
                          Byte_Count'Min (Byte_Count (U16 (Format, 17)), Strf_Size - 18);
                     begin
                        --  WAVE_FORMAT_EXTENSIBLE: the sub-format GUID starts with the format tag.
                        if Tag = 16#FFFE# and then Extra >= 22 and then Format'Length >= 26 then
                           Tag := U16 (Format, 25);
                        end if;
                        --  The codec private data of an audio stream is the whole WAVEFORMATEX, its extension
                        --  included (the form of a Matroska A_MS/ACM CodecPrivate).
                        Extra_Len := 18 + Extra;
                     end;
                  else
                     Extra_Len := Strf_Size;
                  end if;
                  Extra_At := 0;
                  Track.Codec := Videolib.Internal.Wave_Formats.Codec_Of_Tag (Tag);
                  if Track.Codec = ADPCM and then Strf_Size >= 20 and then Format'Length >= 20 then
                     Time_Blocks
                       (S, Rate => Track.Audio.Sample_Rate, Align => U16 (Format, 13), Frames => U16 (Format, 19));
                     Track.Time_Base := S.Base;
                  end if;
                  S.Lead := Videolib.Internal.Audio_Lead.Lead_Of
                    (Track.Codec, Track.Audio.Sample_Rate, Mono => Track.Audio.Channels = 1, Cut => True);
                  if Track.Codec in Audio_Codec and then Format'Length >= 14 then
                     S.Block := U16 (Format, 13);
                     if S.Block <= 4 then
                        --  Not a size that a coded packet could have: the header tells none.
                        S.Block := 0;
                     elsif S.Block = S.Sample_Size
                       and then ((Track.Codec = AAC and then S.Block in 1_024 | 4_096)
                                 or else (Track.Codec = MP3 and then S.Block = 1_152))
                     then
                        --  Meant as the samples of a packet, not its bytes.
                        S.Sample_Size := 0;
                     end if;
                  end if;
                  Track.Codec_Tag := To_Unbounded_String ("wFormatTag" & Natural_64'Image (Tag));
                  Track.Support := Ok;
               end;
            end if;
         elsif Kind_Code = "txts" then
            S.Kind := Text_Stream;
            S.Intra := True;
            Track.Kind := Videolib.Tracks.Subtitle_Track;
            Track.Codec := Other_Subtitle;
            Track.Codec_Tag := To_Unbounded_String (Handler);
            Track.Support := Unsupported_Codec;
         else
            S.Kind := Other_Stream;
            Track.Kind := Videolib.Tracks.Other_Track;
            Track.Codec_Tag := To_Unbounded_String (Kind_Code);
            Add (Env.Diagnostics, Avi_Unknown_Stream, Warning, "stream type " & Kind_Code & " ignored",
                 Track => Track.Id);
         end if;
         S.Codec := Track.Codec;

         --  Codec private data: whatever follows the fixed format header, within the field limit.
         if Extra_Len > 0 then
            if Extra_Len > Env.Bounds.Max_Metadata_Field then
               Add (Env.Diagnostics, Metadata_Limit, Warning, "codec private data beyond Max_Metadata_Field",
                    Track => Track.Id);
            else
               declare
                  Extra : Byte_Array (1 .. Byte_Offset (Extra_Len));
               begin
                  Read_Exact (Env, Strf_At + Extra_At, Extra, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  for B of Extra loop
                     Track.Codec_Private.Append (B);
                  end loop;
               end;
               if S.Kind = Audio_Stream and then Videolib.Internal.Audio_Lead.History (Track) > 1 then
                  S.Lead := Videolib.Internal.Audio_Lead.Lead_Of
                    (Track.Codec, Track.Audio.Sample_Rate, Mono => Track.Audio.Channels = 1, Cut => True,
                     History => Videolib.Internal.Audio_Lead.History (Track));
               end if;
            end if;
         end if;
      end;
      Info.Tracks.Append (Track);
      Status := Ok;
   end Parse_Strl;

   --  What hdrl's avih gives.
   type Main_Header is record
      Present         : Boolean := False;
      Micro_Per_Frame : Natural_64 := 0;
      Total_Frames    : Natural_64 := 0;
      ODML_Frames     : Natural_64 := 0;
   end record;

   procedure Parse_Hdrl
     (D      : in out AVI_Demuxer;
      Env    : in out Environment;
      First  : Byte_Count;
      Last   : Byte_Count;
      Info   : in out Videolib.Metadata.Media_Info;
      Main   : in out Main_Header;
      Status : out Status_Code)
   is
      Pos  : Byte_Count := First;
      Id   : FCC;
      Kind : FCC;
      Size : Byte_Count;
   begin
      Status := Ok;
      while Last >= 8 and then Pos <= Last - 8 loop
         Chunk_Header (Env, Pos, Id, Size, Status);
         if Status /= Ok then
            return;
         elsif not Fits (Pos + 8, Size, Last) then
            Overflow (Env, Pos, Status);
            return;
         end if;
         declare
            Data : constant Byte_Count := Pos + 8;
         begin
            if Id = "avih" then
               if Size < 40 then
                  Add (Env.Diagnostics, Avi_Missing_Header, Detail => "avih shorter than 40 bytes",
                       Offset => Long_Long_Integer (Pos));
                  Status := Malformed;
                  return;
               end if;
               declare
                  Head : Byte_Array (1 .. 40);
               begin
                  Read_Exact (Env, Data, Head, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  Main.Present := True;
                  Main.Micro_Per_Frame := U32 (Head, 1);
                  Main.Total_Frames := U32 (Head, 17);
               end;
            elsif Id = "LIST" then
               if Size < 4 then
                  Add (Env.Diagnostics, Avi_Bad_Chunk, Detail => "list without a type",
                       Offset => Long_Long_Integer (Pos));
                  Status := Malformed;
                  return;
               end if;
               List_Type (Env, Data, Kind, Status);
               if Status /= Ok then
                  return;
               end if;
               if Kind = "strl" then
                  if D.Stream_Count >= Natural'Min (Max_Streams, Env.Bounds.Max_Tracks) then
                     Add (Env.Diagnostics, Track_Limit, Detail => "more streams than Max_Tracks");
                     Status := Over_Limit;
                     return;
                  end if;
                  Parse_Strl (D, Env, Data + 4, Data + Size, D.Stream_Count, Info, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  D.Stream_Count := D.Stream_Count + 1;
               elsif Kind = "odml" and then Size >= 16 then
                  --  The dmlh chunk: dwTotalFrames of the whole OpenDML file.
                  declare
                     Head : Byte_Array (1 .. 12);
                  begin
                     Read_Exact (Env, Data + 4, Head, Status);
                     if Status /= Ok then
                        return;
                     end if;
                     if To_FCC (Head, 1) = "dmlh" and then U32 (Head, 5) >= 4 then
                        Main.ODML_Frames := U32 (Head, 9);
                     end if;
                  end;
               end if;
            end if;
            Pos := Data + Padded (Size);
         end;
      end loop;
   end Parse_Hdrl;

   function Tag_Name (Id : FCC) return String is
     (if Id = "INAM" then "title" elsif Id = "IART" then "artist" elsif Id = "ICMT" then "comment"
      elsif Id = "ICOP" then "copyright" elsif Id = "ICRD" then "date" elsif Id = "IGNR" then "genre"
      elsif Id = "ISFT" then "encoder" elsif Id = "ISBJ" then "subject" elsif Id = "IKEY" then "keywords"
      elsif Id = "ILNG" then "language" elsif Id = "IPRD" then "product" elsif Id = "IENG" then "engineer"
      else Id);

   procedure Parse_Info
     (Env    : in out Environment;
      First  : Byte_Count;
      Last   : Byte_Count;
      Info   : in out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      Pos   : Byte_Count := First;
      Id    : FCC;
      Size  : Byte_Count;
      Text  : Unbounded_String;
      Total : Byte_Count := 0;
   begin
      Status := Ok;
      while Last >= 8 and then Pos <= Last - 8 loop
         Chunk_Header (Env, Pos, Id, Size, Status);
         if Status /= Ok then
            return;
         elsif not Fits (Pos + 8, Size, Last) then
            Overflow (Env, Pos, Status);
            return;
         end if;
         if Total > Env.Bounds.Max_Metadata_Bytes - Byte_Count'Min (Size, Env.Bounds.Max_Metadata_Bytes) then
            Add (Env.Diagnostics, Metadata_Limit, Warning, "INFO tags beyond Max_Metadata_Bytes ignored");
            return;
         end if;
         Total := Total + Size;
         Read_Text (Env, Pos + 8, Size, Text, Status);
         if Status /= Ok then
            return;
         end if;
         Info.Tags.Append
           (Videolib.Metadata.Tag'(Track => No_Track, Name => To_Unbounded_String (Tag_Name (Id)), Value => Text));
         if Id = "INAM" then
            Info.Title := Text;
         end if;
         Pos := Pos + 8 + Padded (Size);
      end loop;
   end Parse_Info;

   ----------------------------------------------------------------------------------------------------------
   --  Indexes.
   ----------------------------------------------------------------------------------------------------------

   --  Abandon a partly loaded index for the scan.
   procedure Abandon
     (D      : in out AVI_Demuxer;
      Env    : in out Environment;
      Code   : Diagnostic_Code;
      Detail : String;
      Offset : Byte_Count) is
   begin
      Clear_Entries (D);
      Add (Env.Diagnostics, Code, Warning, Detail, Offset => Long_Long_Integer (Offset));
   end Abandon;

   --  Statuses that end the open rather than the attempt to use an index.
   function Is_Fatal (Status : Status_Code) return Boolean is
     (Status in Out_Of_Memory | Over_Limit | Cancelled | Timed_Out | Io_Error | Unreadable | Need_Input);

   procedure Load_Idx1
     (D      : in out AVI_Demuxer;
      Env    : in out Environment;
      Offset : Byte_Count;
      Size   : Byte_Count;
      Loaded : out Boolean;
      Status : out Status_Code)
   is
      Count       : constant Natural_64 := Natural_64 (Size / 16);
      Block       : Byte_Array (1 .. 16 * Block_Entries);
      Base        : Byte_Count := 0;
      Base_Known  : Boolean := False;
      Ticks       : Tick_Array := [others => 0];
      Last_Data   : Byte_Count := 0;
      Have_Last   : Boolean := False;
      Done        : Natural_64 := 0;
      Added       : Boolean;

      --  Whether the chunk header at Header names Id with Length bytes, inside the movi list.
      function Names (Header : Byte_Count; Id : FCC; Length : Byte_Count; Read : out Status_Code) return Boolean is
         Found_Id   : FCC;
         Found_Size : Byte_Count;
      begin
         Read := Ok;
         if Header < D.Movi_Start + 4 or else not Fits (Header + 8, Length, D.Movi_End) then
            return False;
         end if;
         Chunk_Header (Env, Header, Found_Id, Found_Size, Read);
         if Read = Truncated then
            Read := Ok;
            return False;
         end if;
         return Read = Ok and then Found_Id = Id and then Found_Size = Length;
      end Names;
   begin
      Loaded := False;
      Status := Ok;
      if Count > Env.Bounds.Max_Index_Entries then
         Add (Env.Diagnostics, Index_Limit, Warning, "idx1 has more entries than Max_Index_Entries");
         return;
      end if;
      while Done < Count loop
         declare
            N : constant Natural_64 := Natural_64'Min (Count - Done, Block_Entries);
         begin
            Read_Exact (Env, Offset + Byte_Count (Done) * 16, Block (1 .. Byte_Offset (N) * 16), Status);
            if Status = Truncated then
               Abandon (D, Env, Avi_Index_Invalid, "idx1 truncated", Offset);
               Status := Ok;
               return;
            elsif Status /= Ok then
               Clear_Entries (D);
               return;
            end if;
            for K in 0 .. N - 1 loop
               declare
                  P      : constant Byte_Offset := 1 + Byte_Offset (K) * 16;
                  Id     : constant FCC := To_FCC (Block, P);
                  Flags  : constant Interfaces.Unsigned_32 := Bits (Block, P + 4);
                  Off    : constant Byte_Count := Byte_Count (U32 (Block, P + 8));
                  Len    : constant Byte_Count := Byte_Count (U32 (Block, P + 12));
                  Number : constant Integer := Stream_Of (Id);
               begin
                  if (Flags and Flag_List) /= 0 or else not Is_Data_Chunk (Id) then
                     null;
                  elsif Number >= D.Stream_Count then
                     Abandon (D, Env, Avi_Index_Invalid, "idx1 entry names no stream", Offset);
                     return;
                  else
                     if not Base_Known then
                        --  Offsets count from the "movi" identifier; some writers use file offsets. Use the
                        --  interpretation under which the first entry names its own chunk.
                        if Names (D.Movi_Start + Off, Id, Len, Status) then
                           Base := D.Movi_Start;
                        elsif Status = Ok and then Names (Off, Id, Len, Status) then
                           Base := 0;
                        elsif Status = Ok then
                           Abandon (D, Env, Avi_Index_Invalid, "idx1 offsets name no chunk", Offset);
                           return;
                        end if;
                        if Status /= Ok then
                           Clear_Entries (D);
                           return;
                        end if;
                        Base_Known := True;
                     end if;
                     declare
                        Header : constant Byte_Count := Base + Off;
                        S      : constant Stream_Number := Number;
                        Step   : constant Tick := Ticks_Of (D.Streams (S), Len);
                     begin
                        if Header < D.Movi_Start + 4 or else not Fits (Header + 8, Len, D.Movi_End) then
                           Abandon (D, Env, Avi_Index_Invalid, "idx1 entry outside the movi list", Offset);
                           return;
                        elsif Have_Last and then Header + 8 <= Last_Data then
                           Abandon (D, Env, Avi_Index_Invalid, "idx1 offsets do not increase", Offset);
                           return;
                        end if;
                        Have_Last := True;
                        Last_Data := Header + 8;
                        if Len > 0 then
                           Add_Entry (D, Env,
                                      (Offset   => Header + 8,
                                       Size     => Len,
                                       Stream   => S,
                                       Key      => D.Streams (S).Intra or else (Flags and Flag_Keyframe) /= 0,
                                       Time     => Ticks (S),
                                       Duration => Step),
                                      Added, Status);
                           if Status /= Ok then
                              Clear_Entries (D);
                              return;
                           elsif not Added then
                              Abandon (D, Env, Index_Limit, "index beyond Max_Index_Entries", Offset);
                              return;
                           end if;
                        end if;
                        Advance (Ticks (S), Step, Status);
                        if Status /= Ok then
                           Abandon (D, Env, Avi_Index_Invalid, "stream time overflows", Offset);
                           Status := Ok;
                           return;
                        end if;
                     end;
                  end if;
               end;
            end loop;
            Done := Done + N;
         end;
      end loop;
      Loaded := True;
   end Load_Idx1;

   function Before (Left, Right : Chunk_Entry) return Boolean is (Left.Offset < Right.Offset);

   package Entry_Sorting is new Entry_Vectors.Generic_Sorting (Before);

   procedure Load_ODML
     (D      : in out AVI_Demuxer;
      Env    : in out Environment;
      Loaded : out Boolean;
      Status : out Status_Code)
   is
      Visited : Offset_Sets.Set;
      Failed  : Boolean := False;

      procedure Give_Up (Code : Diagnostic_Code; Detail : String; Offset : Byte_Count) is
      begin
         if not Failed then
            Abandon (D, Env, Code, Detail, Offset);
            Failed := True;
         end if;
      end Give_Up;

      --  Mark a chunk as reached; False (after a diagnostic) when it was reached before.
      function Visit (Offset : Byte_Count) return Boolean is
         Position : Offset_Sets.Cursor;
         Inserted : Boolean;
      begin
         if Natural_64 (Visited.Length) >= Env.Bounds.Max_Index_Entries then
            Give_Up (Index_Limit, "more index chunks than Max_Index_Entries", Offset);
            return False;
         end if;
         Visited.Insert (Offset, Position, Inserted);
         if not Inserted then
            Give_Up (Avi_Index_Cycle, "an index chunk is reached twice", Offset);
         end if;
         return Inserted;
      end Visit;

      --  Load the standard index chunk whose header is at Chunk.
      procedure Load_Standard (S : Stream_Number; Chunk : Byte_Count; Declared : Byte_Count; Ticks : in out Tick)
      is
         Id     : FCC;
         Size   : Byte_Count;
         Head   : Byte_Array (1 .. 24);
         Block  : Byte_Array (1 .. 8 * Block_Entries);
         Base   : Byte_Count;
         Valid  : Boolean;
         Count  : Natural_64;
         Done   : Natural_64 := 0;
         Added  : Boolean;
         Number_Text : constant String (1 .. 2) :=
           [Character'Val (Character'Pos ('0') + S / 10), Character'Val (Character'Pos ('0') + S mod 10)];
      begin
         if not Visit (Chunk) then
            return;
         end if;
         Chunk_Header (Env, Chunk, Id, Size, Status);
         if Status = Truncated then
            Status := Ok;
            Give_Up (Avi_Index_Invalid, "standard index outside the file", Chunk);
            return;
         elsif Status /= Ok then
            return;
         elsif (Id /= "ix" & Number_Text and then Id /= Number_Text & "ix") or else Size < 24
           or else (Declared /= 0 and then Declared < Size)
         then
            Give_Up (Avi_Index_Invalid, "standard index chunk invalid", Chunk);
            return;
         end if;
         Read_Exact (Env, Chunk + 8, Head, Status);
         if Status = Truncated then
            Status := Ok;
            Give_Up (Avi_Index_Invalid, "standard index truncated", Chunk);
            return;
         elsif Status /= Ok then
            return;
         end if;
         if U8 (Head, 4) = Index_Of_Indexes then
            Give_Up (Avi_Index_Cycle, "a standard index names further indexes", Chunk);
            return;
         elsif U8 (Head, 3) = Two_Field_Index then
            Give_Up (Avi_Field_Pair_Unsupported, "field index", Chunk);
            return;
         elsif U16 (Head, 1) /= 2 or else U8 (Head, 3) /= 0 or else U8 (Head, 4) /= Index_Of_Chunks then
            Give_Up (Avi_Unsupported_Index, "standard index type outside the subset", Chunk);
            return;
         elsif To_FCC (Head, 9) (1 .. 2) /= Number_Text then
            Give_Up (Avi_Index_Invalid, "standard index of another stream", Chunk);
            return;
         end if;
         Count := U32 (Head, 5);
         U64 (Head, 13, Base, Valid);
         if not Valid or else Byte_Count (Count) > (Size - 24) / 8 then
            Give_Up (Avi_Index_Invalid, "standard index entries beyond the chunk", Chunk);
            return;
         end if;
         while Done < Count loop
            declare
               N : constant Natural_64 := Natural_64'Min (Count - Done, Block_Entries);
            begin
               Read_Exact (Env, Chunk + 32 + Byte_Count (Done) * 8, Block (1 .. Byte_Offset (N) * 8), Status);
               if Status = Truncated then
                  Status := Ok;
                  Give_Up (Avi_Index_Invalid, "standard index truncated", Chunk);
                  return;
               elsif Status /= Ok then
                  return;
               end if;
               for K in 0 .. N - 1 loop
                  declare
                     P      : constant Byte_Offset := 1 + Byte_Offset (K) * 8;
                     Off    : constant Byte_Count := Byte_Count (U32 (Block, P));
                     Raw    : constant Interfaces.Unsigned_32 := Bits (Block, P + 4);
                     Len    : constant Byte_Count := Byte_Count (Raw and not Not_Key_Bit);
                     Step   : constant Tick := Ticks_Of (D.Streams (S), Len);
                  begin
                     if Base > Byte_Count'Last - Off - Len or else Base + Off < 8
                       or else (Videolib.Sources.Size_Known (Env.Source.all)
                                and then Base + Off + Len > Videolib.Sources.Size (Env.Source.all))
                     then
                        Give_Up (Avi_Index_Invalid, "standard index entry outside the file", Chunk);
                        return;
                     end if;
                     if Len > 0 then
                        Add_Entry (D, Env,
                                   (Offset   => Base + Off,
                                    Size     => Len,
                                    Stream   => S,
                                    Key      => D.Streams (S).Intra or else (Raw and Not_Key_Bit) = 0,
                                    Time     => Ticks,
                                    Duration => Step),
                                   Added, Status);
                        if Status /= Ok then
                           return;
                        elsif not Added then
                           Give_Up (Index_Limit, "index beyond Max_Index_Entries", Chunk);
                           return;
                        end if;
                     end if;
                     Advance (Ticks, Step, Status);
                     if Status /= Ok then
                        Status := Ok;
                        Give_Up (Avi_Index_Invalid, "stream time overflows", Chunk);
                        return;
                     end if;
                  end;
               end loop;
               Done := Done + N;
            end;
         end loop;
      end Load_Standard;

      procedure Load_Super (S : Stream_Number) is
         St    : Stream_State renames D.Streams (S);
         Head  : Byte_Array (1 .. 24);
         Block : Byte_Array (1 .. 16 * 256);
         Count : Natural_64;
         Done  : Natural_64 := 0;
         Ticks : Tick := 0;
      begin
         if St.Super_Size < 24 then
            Give_Up (Avi_Index_Invalid, "indx chunk too short", St.Super_Offset);
            return;
         end if;
         Read_Exact (Env, St.Super_Offset, Head, Status);
         if Status /= Ok then
            return;
         end if;
         if U8 (Head, 4) = Index_Of_Chunks then
            --  The strl holds a standard index itself.
            Load_Standard (S, St.Super_Offset - 8, 0, Ticks);
            return;
         elsif U8 (Head, 4) /= Index_Of_Indexes then
            Give_Up (Avi_Unsupported_Index, "indx type outside the subset", St.Super_Offset);
            return;
         elsif U8 (Head, 3) = Two_Field_Index then
            Give_Up (Avi_Field_Pair_Unsupported, "field index", St.Super_Offset);
            return;
         elsif U16 (Head, 1) /= 4 or else U8 (Head, 3) /= 0 then
            Give_Up (Avi_Unsupported_Index, "super index layout outside the subset", St.Super_Offset);
            return;
         end if;
         Count := U32 (Head, 5);
         if Byte_Count (Count) > (St.Super_Size - 24) / 16 then
            Give_Up (Avi_Index_Invalid, "super index entries beyond the chunk", St.Super_Offset);
            return;
         elsif not Visit (St.Super_Offset - 8) then
            return;
         end if;
         while Done < Count and then not Failed loop
            declare
               N : constant Natural_64 := Natural_64'Min (Count - Done, 256);
            begin
               Read_Exact (Env, St.Super_Offset + 24 + Byte_Count (Done) * 16, Block (1 .. Byte_Offset (N) * 16),
                           Status);
               if Status /= Ok then
                  return;
               end if;
               for K in 0 .. N - 1 loop
                  declare
                     P      : constant Byte_Offset := 1 + Byte_Offset (K) * 16;
                     Chunk  : Byte_Count;
                     Valid  : Boolean;
                  begin
                     U64 (Block, P, Chunk, Valid);
                     if not Valid then
                        Give_Up (Avi_Index_Invalid, "super index offset beyond 2**63", St.Super_Offset);
                        return;
                     end if;
                     Load_Standard (S, Chunk, Byte_Count (U32 (Block, P + 8)), Ticks);
                     exit when Failed or else Status /= Ok;
                  end;
               end loop;
               exit when Status /= Ok;
               Done := Done + N;
            end;
         end loop;
      end Load_Super;
   begin
      Loaded := False;
      Status := Ok;
      for S in 0 .. D.Stream_Count - 1 loop
         if D.Streams (S).Has_Super and then D.Streams (S).Kind /= Other_Stream then
            Load_Super (S);
            if Status /= Ok then
               Clear_Entries (D);
               if not Is_Fatal (Status) then
                  if not Failed then
                     Abandon (D, Env, Avi_Index_Invalid, "OpenDML index unreadable", D.Streams (S).Super_Offset);
                  end if;
                  Status := Ok;
               end if;
               return;
            elsif Failed then
               return;
            end if;
         end if;
      end loop;
      --  The streams' entries in file order; chunks may neither coincide nor overlap.
      Entry_Sorting.Sort (D.Entries);
      for I in 1 .. Natural (D.Entries.Length) - 1 loop
         declare
            Previous : constant Chunk_Entry := D.Entries (I - 1);
            Current  : constant Chunk_Entry := D.Entries (I);
         begin
            if Current.Offset < Previous.Offset + Previous.Size + 8 then
               Abandon (D, Env, Avi_Index_Invalid, "indexed chunks overlap", Current.Offset);
               return;
            end if;
         end;
      end loop;
      Loaded := True;
   end Load_ODML;

   ----------------------------------------------------------------------------------------------------------
   --  Scan.
   ----------------------------------------------------------------------------------------------------------

   --  Move the scan to the movi list of the next RIFF "AVIX", or mark it done.
   procedure Next_Movi (D : in out AVI_Demuxer; Env : in out Environment; Status : out Status_Code) is
      Sc   : Scan_State renames D.Scan;
      Head : Byte_Array (1 .. 12);
      Last : Byte_Offset;
      Id   : FCC;
      Kind : FCC;
      Size : Byte_Count;
   begin
      loop
         Read_Some (Env, Sc.Riff_End, Head (1 .. 1), Last, Status);
         if Status /= Ok then
            return;
         elsif Last < 1 then
            Sc.Done := True;
            return;
         end if;
         Read_Exact (Env, Sc.Riff_End, Head, Status);
         if Status = Truncated then
            Add (Env.Diagnostics, Avi_Bad_Chunk, Warning, "bytes after the last RIFF ignored",
                 Offset => Long_Long_Integer (Sc.Riff_End));
            Sc.Done := True;
            Status := Ok;
            return;
         elsif Status /= Ok then
            return;
         elsif To_FCC (Head, 1) /= "RIFF" or else To_FCC (Head, 9) /= "AVIX" or else U32 (Head, 5) < 4 then
            Add (Env.Diagnostics, Avi_Bad_Chunk, Warning, "data after the last RIFF is not an AVIX extension",
                 Offset => Long_Long_Integer (Sc.Riff_End));
            Sc.Done := True;
            return;
         end if;
         declare
            Riff_Start : constant Byte_Count := Sc.Riff_End;
            Riff_Last  : constant Byte_Count := Riff_Start + 8 + Byte_Count (U32 (Head, 5));
            Pos        : Byte_Count := Riff_Start + 12;
         begin
            Sc.Riff_End := Riff_Start + 8 + Padded (Byte_Count (U32 (Head, 5)));
            while Pos <= Riff_Last - 8 loop
               Chunk_Header (Env, Pos, Id, Size, Status);
               if Status /= Ok then
                  return;
               elsif not Fits (Pos + 8, Size, Riff_Last) then
                  Overflow (Env, Pos, Status);
                  return;
               end if;
               if Id = "LIST" and then Size >= 4 then
                  List_Type (Env, Pos + 8, Kind, Status);
                  if Status /= Ok then
                     return;
                  elsif Kind = "movi" then
                     Sc.At_Offset := Pos + 12;
                     Sc.Movi_End := Pos + 8 + Size;
                     return;
                  end if;
               end if;
               Pos := Pos + 8 + Padded (Size);
            end loop;
         end;
      end loop;
   end Next_Movi;

   --  Find the next chunk with a payload; Found is False at the end of the last movi list.
   procedure Scan_Next
     (D      : in out AVI_Demuxer;
      Env    : in out Environment;
      Item   : out Chunk_Entry;
      Found  : out Boolean;
      Status : out Status_Code)
   is
      Sc   : Scan_State renames D.Scan;
      Id   : FCC;
      Kind : FCC;
      Size : Byte_Count;
   begin
      Found := False;
      Item := (others => <>);
      Status := Ok;
      loop
         if Sc.Done then
            return;
         elsif Sc.Movi_End < 8 or else Sc.At_Offset > Sc.Movi_End - 8 then
            Next_Movi (D, Env, Status);
            if Status /= Ok then
               return;
            end if;
         else
            Chunk_Header (Env, Sc.At_Offset, Id, Size, Status);
            if Status = Truncated then
               Add (Env.Diagnostics, Avi_Bad_Chunk, Detail => "movi list truncated",
                    Offset => Long_Long_Integer (Sc.At_Offset));
               return;
            elsif Status /= Ok then
               return;
            end if;
            declare
               Data : constant Byte_Count := Sc.At_Offset + 8;
            begin
               if not Fits (Data, Size, Sc.Movi_End) then
                  Overflow (Env, Sc.At_Offset, Status);
                  return;
               end if;
               if Id = "LIST" then
                  if Size < 4 then
                     Add (Env.Diagnostics, Avi_Bad_Chunk, Detail => "list without a type",
                          Offset => Long_Long_Integer (Sc.At_Offset));
                     Status := Malformed;
                     return;
                  end if;
                  List_Type (Env, Data, Kind, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  --  A rec list groups chunks: descend into it; skip any other list.
                  Sc.At_Offset := (if Kind = "rec " then Data + 4 else Data + Padded (Size));
               elsif Is_Data_Chunk (Id) and then Stream_Of (Id) < D.Stream_Count then
                  declare
                     S    : constant Stream_Number := Stream_Of (Id);
                     Step : constant Tick := Ticks_Of (D.Streams (S), Size);
                  begin
                     Item := (Offset   => Data,
                              Size     => Size,
                              Stream   => S,
                              Key      => D.Streams (S).Intra,
                              Time     => Sc.Ticks (S),
                              Duration => Step);
                     Advance (Sc.Ticks (S), Step, Status);
                     if Status /= Ok then
                        Add (Env.Diagnostics, Time_Overflow, Detail => "stream time overflows",
                             Offset => Long_Long_Integer (Sc.At_Offset));
                        return;
                     end if;
                     Sc.At_Offset := Data + Padded (Size);
                     if Size > 0 then
                        Found := True;
                        return;
                     end if;
                  end;
               else
                  Sc.At_Offset := Data + Padded (Size);
               end if;
            end;
         end if;
      end loop;
   end Scan_Next;

   ----------------------------------------------------------------------------------------------------------
   --  Operations.
   ----------------------------------------------------------------------------------------------------------

   overriding procedure Open
     (D      : in out AVI_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      Head       : Byte_Array (1 .. 12);
      Riff_Last  : Byte_Count;
      Pos        : Byte_Count := 12;
      Id         : FCC;
      Kind       : FCC;
      Size       : Byte_Count;
      Main       : Main_Header;
      Have_Hdrl  : Boolean := False;
      Have_Movi  : Boolean := False;
      Have_Idx1  : Boolean := False;
      Idx1_At    : Byte_Count := 0;
      Idx1_Size  : Byte_Count := 0;
      Loaded     : Boolean := False;
      Can_Seek   : constant Boolean := Videolib.Sources.Can_Seek (Env.Source.all);
   begin
      Info := (others => <>);
      Close (D);
      D.Streams := [others => (others => <>)];
      D.Stream_Count := 0;
      D.Position := 0;
      D.Indexed := False;
      D.Recording := True;
      D.Account := Env.Account;

      Read_Exact (Env, 0, Head, Status);
      if Status /= Ok then
         return;
      elsif To_FCC (Head, 1) /= "RIFF" or else To_FCC (Head, 9) /= "AVI " or else U32 (Head, 5) < 4 then
         Add (Env.Diagnostics, Avi_Bad_Chunk, Detail => "not a RIFF AVI form");
         Status := Malformed;
         return;
      end if;
      Riff_Last := 8 + Byte_Count (U32 (Head, 5));

      while Pos <= Riff_Last - 8 loop
         Chunk_Header (Env, Pos, Id, Size, Status);
         if Status = Truncated and then Have_Movi then
            Add (Env.Diagnostics, Avi_Bad_Chunk, Warning, "file ends before its RIFF does",
                 Offset => Long_Long_Integer (Pos));
            Status := Ok;
            exit;
         elsif Status /= Ok then
            return;
         elsif not Fits (Pos + 8, Size, Riff_Last) then
            Overflow (Env, Pos, Status);
            return;
         end if;
         declare
            Data : constant Byte_Count := Pos + 8;
         begin
            if Id = "LIST" then
               if Size < 4 then
                  Add (Env.Diagnostics, Avi_Bad_Chunk, Detail => "list without a type",
                       Offset => Long_Long_Integer (Pos));
                  Status := Malformed;
                  return;
               end if;
               List_Type (Env, Data, Kind, Status);
               if Status /= Ok then
                  return;
               end if;
               if Kind = "hdrl" and then not Have_Hdrl then
                  Parse_Hdrl (D, Env, Data + 4, Data + Size, Info, Main, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  Have_Hdrl := True;
               elsif Kind = "movi" and then not Have_Movi then
                  D.Movi_Start := Data;
                  D.Movi_End := Data + Size;
                  Have_Movi := True;
               elsif Kind = "INFO" then
                  Parse_Info (Env, Data + 4, Data + Size, Info, Status);
                  if Status /= Ok then
                     return;
                  end if;
               end if;
            elsif Id = "idx1" then
               Have_Idx1 := True;
               Idx1_At := Data;
               Idx1_Size := Size;
            end if;
            Pos := Data + Padded (Size);
         end;
         --  A forward-only source cannot come back to the movi list: stop at it.
         exit when Have_Movi and then not Can_Seek;
      end loop;

      if not Have_Hdrl or else not Main.Present then
         Add (Env.Diagnostics, Avi_Missing_Header, Detail => "no hdrl list with an avih header");
         Status := Malformed;
         return;
      elsif not Have_Movi then
         Add (Env.Diagnostics, Avi_Missing_Header, Detail => "no movi list");
         Status := Malformed;
         return;
      end if;

      D.Scan := (At_Offset => D.Movi_Start + 4,
                 Movi_End  => D.Movi_End,
                 Riff_End  => 8 + Padded (Riff_Last - 8),
                 Ticks     => [others => 0],
                 Done      => False);
      D.Resume := D.Scan;

      if Can_Seek then
         declare
            Super_Count : Natural := 0;
            Data_Count  : Natural := 0;
         begin
            for S in 0 .. D.Stream_Count - 1 loop
               if D.Streams (S).Kind /= Other_Stream then
                  Data_Count := Data_Count + 1;
                  if D.Streams (S).Has_Super then
                     Super_Count := Super_Count + 1;
                  end if;
               end if;
            end loop;
            if Super_Count > 0 and then Super_Count = Data_Count then
               Load_ODML (D, Env, Loaded, Status);
               if Status /= Ok then
                  return;
               end if;
            end if;
         end;
         if not Loaded and then Have_Idx1 then
            --  idx1 indexes the first RIFF only: a file extended by RIFF AVIX needs another index.
            declare
               Next : Byte_Array (1 .. 12);
               Last : Byte_Offset;
            begin
               Read_Available (Env, D.Scan.Riff_End, Next, Last, Status);
               if Status /= Ok then
                  return;
               elsif Last = Next'Last and then To_FCC (Next, 1) = "RIFF" and then To_FCC (Next, 9) = "AVIX" then
                  Add (Env.Diagnostics, Avi_Index_Invalid, Warning, "idx1 does not cover the RIFF AVIX extension",
                       Offset => Long_Long_Integer (Idx1_At));
                  Have_Idx1 := False;
               end if;
            end;
         end if;
         if not Loaded and then Have_Idx1 then
            Load_Idx1 (D, Env, Idx1_At, Idx1_Size, Loaded, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
         if not Loaded then
            Add (Env.Diagnostics, Avi_Index_Fallback_Scan, Warning, "no usable index: the movi lists are scanned");
         end if;
      end if;
      D.Indexed := Loaded;

      --  Packet counts and the media duration.
      for T of Info.Tracks loop
         declare
            S : constant Stream_Number := Stream_Number (T.Container_Number);
         begin
            if D.Indexed then
               T.Count_Known := True;
               T.Packet_Count := 0;
               for E of D.Entries loop
                  if E.Stream = S then
                     T.Packet_Count := T.Packet_Count + 1;
                  end if;
               end loop;
            end if;
            if T.Kind = Videolib.Tracks.Video_Track and then T.Duration.Known and then not Info.Duration.Known then
               declare
                  Length : Videolib.Timestamps.Timestamp;
                  Result : Status_Code;
               begin
                  Videolib.Timestamps.Rescale (T.Duration, T.Time_Base, Videolib.Timestamps.Nanoseconds,
                                               Length, Result);
                  if Result = Ok then
                     Info.Duration := Length;
                  end if;
               end;
            end if;
         end;
      end loop;

      Info.Brand := To_Unbounded_String (if Main.ODML_Frames > 0 then "AVI OpenDML" else "AVI");
      Info.Seekable := True;
      Status := Ok;
   end Open;

   procedure Deliver
     (D      : in out AVI_Demuxer;
      Env    : in out Environment;
      E      : Chunk_Entry;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      Storage : Buffers.Shared_Buffer;
      Info    : Videolib.Packets.Packet_Info;
      S       : Stream_State renames D.Streams (E.Stream);
   begin
      Item := Videolib.Packets.Null_Packet;
      if E.Size > Env.Bounds.Max_Packet_Bytes then
         Add (Env.Diagnostics, Packet_Limit, Detail => "chunk larger than Max_Packet_Bytes",
              Offset => Long_Long_Integer (E.Offset));
         Status := Over_Limit;
         return;
      end if;
      --  The chunk header is read with the payload and must name the indexed stream and size.
      Read_Payload (Env, E.Offset - 8, E.Size + 8, Storage, Status);
      if Status = Truncated then
         Add (Env.Diagnostics, Avi_Bad_Chunk, Detail => "chunk payload incomplete",
              Offset => Long_Long_Integer (E.Offset));
         return;
      elsif Status /= Ok then
         return;
      end if;
      declare
         Id : constant FCC := To_FCC (Storage.Data.all, 1);
      begin
         if not Is_Data_Chunk (Id) or else Stream_Of (Id) /= E.Stream
           or else Byte_Count (U32 (Storage.Data.all, 5)) /= E.Size
         then
            Add (Env.Diagnostics, Avi_Index_Invalid, Detail => "index entry does not name its chunk",
                 Offset => Long_Long_Integer (E.Offset - 8));
            Storage.Clear;
            Status := Malformed;
            return;
         end if;
      end;
      Info.Track := Track_Id (E.Stream) + 1;
      Info.Time_Base := S.Base;
      if S.Rate_Known then
         if E.Time > Tick'Last - S.Start then
            Add (Env.Diagnostics, Time_Overflow, Detail => "chunk time overflows");
            Storage.Clear;
            Status := Malformed;
            return;
         end if;
         Info.DTS := Videolib.Timestamps.At_Tick (S.Start + E.Time);
         Info.PTS := (if S.Intra then Info.DTS else Videolib.Timestamps.Unknown);
         Info.Duration := Videolib.Timestamps.At_Tick (E.Duration);
      end if;
      Info.Keyframe := E.Key;
      Info.Random_Access := E.Key;
      Info.Offset_Known := True;
      Info.Source_Offset := E.Offset;
      Item := Packet_Bridge.Make (Info, Storage, 9, 8 + Byte_Offset (E.Size));
      Status := Ok;
   end Deliver;

   overriding procedure Next_Packet
     (D      : in out AVI_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      E     : Chunk_Entry;
      Found : Boolean;
      Added : Boolean;
   begin
      Item := Videolib.Packets.Null_Packet;
      while D.Position < Natural (D.Entries.Length)
        and then D.Position < D.Streams (D.Entries (D.Position).Stream).Wanted_From
      loop
         D.Position := D.Position + 1;
      end loop;
      if D.Position < Natural (D.Entries.Length) then
         E := D.Entries (D.Position);
         Deliver (D, Env, E, Item, Status);
         if Status = Ok then
            D.Position := D.Position + 1;
         end if;
         return;
      elsif D.Indexed then
         Status := End_Of_Stream;
         return;
      end if;
      Scan_Next (D, Env, E, Found, Status);
      if Status /= Ok then
         return;
      elsif not Found then
         Status := End_Of_Stream;
         return;
      end if;
      if D.Recording then
         Add_Entry (D, Env, E, Added, Status);
         if Status /= Ok then
            return;
         elsif Added then
            D.Resume := D.Scan;
            D.Position := Natural (D.Entries.Length);
         else
            D.Recording := False;
            Add (Env.Diagnostics, Index_Limit, Warning, "scan index full: later chunks cannot be sought");
         end if;
      end if;
      Deliver (D, Env, E, Item, Status);
   end Next_Packet;

   --  Continue at entry Best, where stream Sought landed: the other audio streams with what plays then and what their
   --  decoders need before it.
   procedure Start_Sides (D : in out AVI_Demuxer; Sought : Stream_Number; Best : Natural) is
      package Audio_Lead renames Videolib.Internal.Audio_Lead;

      --  The time in nanoseconds of a tick of a stream; Known is False when it has none.
      procedure Time_Of (S : Stream_State; Ticks : Tick; Ns : out Tick; Known : out Boolean) is
         Status : Status_Code := Over_Limit;
      begin
         Ns := 0;
         if S.Rate_Known and then Ticks <= Tick'Last - S.Start then
            Videolib.Timestamps.To_Nanoseconds (S.Start + Ticks, S.Base, Ns, Status);
         end if;
         Known := Status = Ok;
      end Time_Of;

      type Walk is record
         Open : Boolean := False;
         Left : Audio_Lead.Lead;
      end record;
      Walks : array (0 .. D.Stream_Count - 1) of Walk;
      Open  : Natural := 0;
      Goal  : Tick;
      Known : Boolean;
      At_Entry : Natural := Best;
   begin
      D.Position := Best;
      Time_Of (D.Streams (Sought), D.Entries (Best).Time, Goal, Known);
      for S in Walks'Range loop
         D.Streams (S).Wanted_From := Best;
         if Known and then S /= Sought and then D.Streams (S).Kind = Audio_Stream and then D.Streams (S).Rate_Known then
            Walks (S) := (Open => True, Left => D.Streams (S).Lead);
            Open := Open + 1;
         end if;
      end loop;
      while Open > 0 and then At_Entry > 0 loop
         At_Entry := At_Entry - 1;
         declare
            E    : Chunk_Entry renames D.Entries (At_Entry);
            Stop : Tick;
            Fine : Boolean;
         begin
            if E.Stream in Walks'Range and then Walks (E.Stream).Open then
               Time_Of (D.Streams (E.Stream),
                        (if E.Time > Tick'Last - E.Duration then Tick'Last else E.Time + E.Duration), Stop, Fine);
               if Fine and then Stop <= Goal then
                  if Audio_Lead.Needed (Walks (E.Stream).Left) then
                     Audio_Lead.Take (Walks (E.Stream).Left, Natural_64 (E.Size));
                  else
                     Walks (E.Stream).Open := False;
                     Open := Open - 1;
                  end if;
               end if;
               if Walks (E.Stream).Open then
                  D.Streams (E.Stream).Wanted_From := At_Entry;
                  D.Position := At_Entry;
               end if;
            end if;
         end;
      end loop;
   end Start_Sides;

   overriding procedure Seek
     (D      : in out AVI_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code)
   is
      Best : Integer := -1;
   begin
      Landed := Videolib.Timestamps.Unknown;
      if Track = No_Track or else Track > Track_Id (D.Stream_Count) then
         Status := Invalid_Argument;
         return;
      end if;
      declare
         S    : constant Stream_Number := Stream_Number (Track - 1);
         St   : Stream_State renames D.Streams (S);
         Want : Tick;

         --  Whether a recorded entry of S lies at or after Want.
         function Covered return Boolean is
         begin
            for I in reverse 0 .. Natural (D.Entries.Length) - 1 loop
               if D.Entries (I).Stream = S then
                  return D.Entries (I).Time >= Want;
               end if;
            end loop;
            return False;
         end Covered;

         E     : Chunk_Entry;
         Found : Boolean;
         Added : Boolean;
      begin
         if not St.Rate_Known then
            Status := Timestamp_Unavailable;
            return;
         end if;
         Want := (if Target < Tick'First + St.Start then Tick'First else Target - St.Start);
         Status := Ok;
         --  Extend the lazy index by scanning chunk headers until the target is passed.
         if not D.Indexed then
            if not D.Recording and then not Covered then
               Add (Env.Diagnostics, Index_Limit, Detail => "target beyond the recorded scan index");
               Status := Over_Limit;
               return;
            end if;
            while D.Recording and then not Covered loop
               Scan_Next (D, Env, E, Found, Status);
               if Status /= Ok then
                  return;
               end if;
               exit when not Found;
               Add_Entry (D, Env, E, Added, Status);
               if Status /= Ok then
                  return;
               elsif not Added then
                  D.Recording := False;
                  D.Scan := D.Resume;
                  Add (Env.Diagnostics, Index_Limit, Detail => "target beyond the recorded scan index");
                  Status := Over_Limit;
                  return;
               end if;
               D.Resume := D.Scan;
            end loop;
         end if;
         for I in 0 .. Natural (D.Entries.Length) - 1 loop
            declare
               Item : Chunk_Entry renames D.Entries (I);
            begin
               if Item.Stream = S and then Item.Key then
                  if Choice = At_Or_Before then
                     if Item.Time <= Want or else Best < 0 then
                        Best := I;
                     end if;
                     exit when Item.Time >= Want;
                  elsif Item.Time >= Want then
                     Best := I;
                     exit;
                  end if;
               end if;
            end;
         end loop;
         if Best < 0 then
            if Choice = At_Or_After then
               D.Position := Natural (D.Entries.Length);
               if not D.Indexed then
                  D.Scan := D.Resume;
               end if;
               Status := End_Of_Stream;
            else
               Add (Env.Diagnostics, Seek_No_Sync_Point, Detail => "the track has no random access point",
                    Track => Track);
               Status := Not_Seekable;
            end if;
            return;
         end if;
         Start_Sides (D, S, Best);
         if not D.Indexed then
            D.Scan := D.Resume;
         end if;
         Landed := Videolib.Timestamps.At_Tick (St.Start + D.Entries (Best).Time);
      end;
   end Seek;

   overriding procedure Close (D : in out AVI_Demuxer) is
   begin
      Clear_Entries (D);
      D.Position := 0;
   end Close;

end Videolib.Internal.Containers.AVI;
