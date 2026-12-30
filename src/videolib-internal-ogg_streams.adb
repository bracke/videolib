with Ada.Containers;
with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;
with Audiolib;
with Audiolib.Diagnostics;
with Videolib.Timestamps;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.Theora_Headers;

package body Videolib.Internal.Ogg_Streams is

   use Ada.Strings.Unbounded;
   use Videolib.Diagnostics;
   use type Byte;
   use type Byte_Offset;
   use type Ada.Containers.Count_Type;
   use type Audiolib.Status_Code;

   package Headers renames Videolib.Internal.Codecs.Theora_Headers;
   package Bits renames Videolib.Internal.Codecs.MPEG4_Bits;

   procedure Free is new Ada.Unchecked_Deallocation (Audiolib.Decoders.Decoder, Decoder_Access);

   function Has (Data : Byte_Array; Offset : Byte_Offset; Text : String) return Boolean is
     (Data'Length >= Offset + Text'Length
      and then (for all K in Text'Range =>
                  Data (Data'First + Offset + Byte_Offset (K - Text'First)) = Character'Pos (Text (K))));

   function At_Byte (Data : Byte_Array; Offset : Byte_Offset) return Natural_64 is
     (Natural_64 (Data (Data'First + Offset)));

   function Big (Data : Byte_Array; Offset, Count : Byte_Offset) return Natural_64 is
      Result : Natural_64 := 0;
   begin
      for K in 0 .. Count - 1 loop
         Result := 256 * Result + At_Byte (Data, Offset + K);
      end loop;
      return Result;
   end Big;

   function Little (Data : Byte_Array; Offset, Count : Byte_Offset) return Natural_64 is
      Result : Natural_64 := 0;
   begin
      for K in reverse 0 .. Count - 1 loop
         Result := 256 * Result + At_Byte (Data, Offset + K);
      end loop;
      return Result;
   end Little;

   procedure Append (Target : in out Videolib.Tracks.Byte_Vectors.Vector; Data : Byte_Array) is
   begin
      Target.Reserve_Capacity (Target.Length + Data'Length);
      for B of Data loop
         Target.Append (B);
      end loop;
   end Append;

   ---------------------------------------------------------------------------------------------------------------

   --  The headers of Vorbis and Theora with their lengths before them, as Matroska has them.
   procedure Lace (Item : in out Stream) is
      procedure Put_Length (Value : Natural) is
      begin
         for K in 1 .. Value / 255 loop
            Item.Track.Codec_Private.Append (255);
         end loop;
         Item.Track.Codec_Private.Append (Byte (Value mod 255));
      end Put_Length;
   begin
      Item.Track.Codec_Private.Append (2);
      Put_Length (Item.Headers (1).Data'Length);
      Put_Length (Item.Headers (2).Data'Length);
      for Packet of Item.Headers loop
         Append (Item.Track.Codec_Private, Packet.Data.all);
      end loop;
   end Lace;

   procedure Finish_Theora (Item : in out Stream; Diagnostics : in out Diagnostic_List) is
      Id     : Headers.Identification;
      Result : Headers.Fault;
      S      : Bits.Bit_Source :=
        (Data => Item.Headers (1).Data, First => Item.Headers (1).Data'First, Last => Item.Headers (1).Data'Last,
         others => <>);
      Video  : Videolib.Tracks.Video_Description renames Item.Track.Video;
   begin
      Headers.Read_Identification (S, Id, Result);
      case Result is
         when Headers.None =>
            Item.Track.Support := Ok;
         when Headers.Damaged =>
            Add (Diagnostics, Codec_Bad_Configuration, Detail => "Theora: damaged header");
            Item.Track.Support := Malformed;
            return;
         when Headers.Unsupported =>
            Add (Diagnostics, Codec_Unsupported_Tool, Detail => "Theora: unknown version or picture format");
            Item.Track.Support := Unsupported_Feature;
            return;
      end case;
      if Id.Rate_Top = 0 or else Id.Rate_Bottom = 0 then
         Add (Diagnostics, Codec_Bad_Configuration, Detail => "Theora: no picture rate");
         Item.Track.Support := Malformed;
         return;
      end if;
      Lace (Item);
      Item.Shift := Id.Key_Shift;
      Item.Revised := Id.Revision >= 1;
      Video.Size_Known := True;
      Video.Coded_Width := Id.Width;
      Video.Coded_Height := Id.Height;
      Video.Rate_Known := True;
      Video.Frame_Rate := (Positive_64 (Id.Rate_Top), Positive_64 (Id.Rate_Bottom));
      if Id.Aspect_Width > 0 and then Id.Aspect_Height > 0 then
         Video.Aspect_Known := True;
         Video.Sample_Aspect := (Positive_64 (Id.Aspect_Width), Positive_64 (Id.Aspect_Height));
      end if;
      Item.Track.Time_Base :=
        Videolib.Timestamps.Make (Positive_64 (Id.Rate_Bottom), Positive_64 (Id.Rate_Top));
   end Finish_Theora;

   --  Join the metadata blocks of FLAC: "fLaC", STREAMINFO and those of the other packets, the last marked as such.
   procedure Join_Blocks (Item : in out Stream) is
      Bytes : Videolib.Tracks.Byte_Vectors.Vector renames Item.Track.Codec_Private;
      First : Byte_Array renames Item.Headers (1).Data.all;

      procedure Put_Block (Data : Byte_Array; Last : Boolean) is
         At_Block : constant Natural := Natural (Bytes.Length);
      begin
         Append (Bytes, Data);
         Bytes.Replace_Element (At_Block, Byte (Natural (Data (Data'First)) mod 128 + (if Last then 128 else 0)));
      end Put_Block;
   begin
      Append (Bytes, First (First'First + 9 .. First'First + 12));
      Put_Block (First (First'First + 13 .. First'First + 50), Item.Headers.Length = 1);
      for K in 2 .. Item.Headers.Last_Index loop
         if Item.Headers (K).Data'Length >= 4 then
            Put_Block (Item.Headers (K).Data.all, K = Item.Headers.Last_Index);
         end if;
      end loop;
   end Join_Blocks;

   procedure Finish_Sound (Item : in out Stream; Diagnostics : in out Diagnostic_List) is
      Config : Audiolib.Decoders.Configuration;
      Notes  : Audiolib.Diagnostics.Diagnostic_List;
      Status : Audiolib.Status_Code;
   begin
      case Sound_Kind (Item.Kind) is
         when Vorbis =>
            Lace (Item);
         when FLAC =>
            Join_Blocks (Item);
         when Opus | Speex =>
            Append (Item.Track.Codec_Private, Item.Headers (1).Data.all);
      end case;
      declare
         Setup : Byte_Array (0 .. Byte_Offset (Item.Track.Codec_Private.Length) - 1);
      begin
         for K in Setup'Range loop
            Setup (K) := Item.Track.Codec_Private (Natural (K));
         end loop;
         Audiolib.Decoders.From_Container
           (To_String (Item.Track.Codec_Tag), Setup, 0, 0, 0, Config, Notes, Status);
      end;
      if Status = Audiolib.Ok then
         Item.Decoder := new Audiolib.Decoders.Decoder;
         Item.Decoder.Configure (Config, Status);
      end if;
      if Status /= Audiolib.Ok or else Item.Decoder.Description.Sample_Rate = 0 then
         Add (Diagnostics, Codec_Bad_Configuration, Warning,
              Codec_Image (Item.Track.Codec) & ": the headers of the sound cannot be used");
         Item.Track.Support := (if Status = Audiolib.Ok then Malformed
                                else Status_Code'Value (Audiolib.Status_Code'Image (Status)));
         Free (Item.Decoder);
         return;
      end if;
      Item.Track.Support := Ok;
      Item.Track.Audio.Rate_Known := True;
      Item.Track.Audio.Sample_Rate := Natural_64 (Item.Decoder.Description.Sample_Rate);
      Item.Track.Audio.Channels_Known := True;
      Item.Track.Audio.Channels := Item.Decoder.Description.Channels;
      if Item.Kind = FLAC then
         Item.Track.Audio.Bits_Known := True;
         Item.Track.Audio.Bits_Per_Sample := Item.Decoder.Description.Bits_Per_Sample;
      end if;
      Item.Track.Time_Base := Videolib.Timestamps.Make (1, Positive_64 (Item.Track.Audio.Sample_Rate));
      if Item.Kind = Opus then
         Item.Track.Audio.Delay_Known := True;
         Item.Track.Audio.Codec_Delay := Tick (Little (Item.Headers (1).Data.all, 10, 2));
      end if;
   end Finish_Sound;

   procedure Finish (Item : in out Stream; Diagnostics : in out Diagnostic_List) is
   begin
      if Item.Kind = Theora then
         Finish_Theora (Item, Diagnostics);
      elsif Item.Kind in Sound_Kind then
         Finish_Sound (Item, Diagnostics);
      end if;
   end Finish;

   procedure Begin_Stream
     (Item        : in out Stream;
      Packet      : Buffers.Shared_Buffer;
      Diagnostics : in out Videolib.Diagnostics.Diagnostic_List)
   is
      Data : Byte_Array renames Packet.Data.all;

      procedure Is_Sound (Kind : Sound_Kind; Codec : Codec_Id; Tag : String) is
      begin
         Item.Kind := Kind;
         Item.Track.Kind := Videolib.Tracks.Audio_Track;
         Item.Track.Codec := Codec;
         Item.Track.Codec_Tag := To_Unbounded_String (Tag);
      end Is_Sound;

      procedure Is_Video (Kind : Video_Kind; Codec : Codec_Id; Tag : String) is
      begin
         Item.Kind := Kind;
         Item.Track.Kind := Videolib.Tracks.Video_Track;
         Item.Track.Codec := Codec;
         Item.Track.Codec_Tag := To_Unbounded_String (Tag);
      end Is_Video;
   begin
      Item := (others => <>);
      Item.Track.Support := Unsupported_Codec;
      if Data'Length > 7 and then At_Byte (Data, 0) = 16#80# and then Has (Data, 1, "theora") then
         Is_Video (Theora, Videolib.Theora, "theora");
         Item.Wanted := 2;
      elsif Has (Data, 0, "OVP80") and then Data'Length >= 26 and then At_Byte (Data, 5) = 1 then
         Is_Video (VP8, Videolib.VP8, "OVP80");
         --  The comments need not be there; Is_Header drops them.
         Item.Track.Video.Coded_Width := Natural (Big (Data, 8, 2));
         Item.Track.Video.Coded_Height := Natural (Big (Data, 10, 2));
         Item.Track.Video.Size_Known := Item.Track.Video.Coded_Width > 0 and then Item.Track.Video.Coded_Height > 0;
         if Big (Data, 12, 3) > 0 and then Big (Data, 15, 3) > 0 then
            Item.Track.Video.Aspect_Known := True;
            Item.Track.Video.Sample_Aspect := (Positive_64 (Big (Data, 12, 3)), Positive_64 (Big (Data, 15, 3)));
         end if;
         if Big (Data, 18, 4) > 0 and then Big (Data, 22, 4) > 0 then
            Item.Track.Video.Rate_Known := True;
            Item.Track.Video.Frame_Rate := (Positive_64 (Big (Data, 18, 4)), Positive_64 (Big (Data, 22, 4)));
            Item.Track.Time_Base :=
              Videolib.Timestamps.Make (Positive_64 (Big (Data, 22, 4)), Positive_64 (Big (Data, 18, 4)));
            Item.Track.Support := Ok;
         else
            Item.Track.Support := Malformed;
         end if;
      elsif Data'Length > 7 and then At_Byte (Data, 0) = 1 and then Has (Data, 1, "vorbis") then
         Is_Sound (Vorbis, Videolib.Vorbis, "A_VORBIS");
         Item.Wanted := 2;
      elsif Has (Data, 0, "OpusHead") and then Data'Length >= 19 then
         Is_Sound (Opus, Videolib.Opus, "A_OPUS");
         Item.Wanted := 1;
      elsif Data'Length >= 51 and then At_Byte (Data, 0) = 16#7F# and then Has (Data, 1, "FLAC")
        and then At_Byte (Data, 5) = 1 and then Has (Data, 9, "fLaC")
      then
         Is_Sound (FLAC, Videolib.FLAC, "A_FLAC");
         --  Where their number is not said (0), the last metadata block is marked.
         Item.Wanted := (if At_Byte (Data, 13) >= 128 then 0
                         elsif Big (Data, 7, 2) = 0 then Natural'Last else Natural (Big (Data, 7, 2)));
      elsif Has (Data, 0, "Speex   ") and then Data'Length >= 80 then
         Is_Sound (Speex, Videolib.Speex, "speex");
         Item.Wanted := 1 + Natural (Natural_64'Min (Little (Data, 68, 4), 255));
      elsif Has (Data, 0, "fishead") then
         Item.Kind := Skeleton;
      end if;
      Item.Headers.Append (Packet);
      if Item.Wanted = 0 then
         Finish (Item, Diagnostics);
      end if;
   end Begin_Stream;

   procedure Take_Header
     (Item        : in out Stream;
      Packet      : Buffers.Shared_Buffer;
      Bounds      : Videolib.Limits.Limit_Set;
      Diagnostics : in out Videolib.Diagnostics.Diagnostic_List)
   is
      Total : Byte_Count := Packet.Length;
   begin
      for Earlier of Item.Headers loop
         Total := Total + Earlier.Length;
      end loop;
      if Total > Bounds.Max_Metadata_Bytes then
         Add (Diagnostics, Metadata_Limit, Detail => "Ogg: headers larger than Max_Metadata_Bytes");
         Item.Track.Support := Over_Limit;
         Item.Wanted := 0;
         return;
      end if;
      Item.Headers.Append (Packet);
      Item.Wanted :=
        (if Item.Kind = FLAC and then Packet.Data'Length > 0 and then Packet.Data (Packet.Data'First) >= 128 then 0
         else Item.Wanted - 1);
      if Item.Wanted = 0 then
         Finish (Item, Diagnostics);
      end if;
   end Take_Header;

   procedure Free (Item : in out Stream) is
   begin
      Free (Item.Decoder);
      Item.Headers.Clear;
   end Free;

   procedure Find_Comments (Item : Stream; Packet : out Buffers.Shared_Buffer; First : out Byte_Offset) is
      Skip : Byte_Offset := 0;
   begin
      Packet := Buffers.Null_Buffer;
      First := 0;
      if Item.Headers.Length < 2 then
         return;
      end if;
      Packet := Item.Headers (2);
      case Item.Kind is
         when Theora | Vorbis =>
            Skip := 7;
         when Opus =>
            Skip := 8;
         when FLAC =>
            --  The first block after STREAMINFO is the one with comments.
            Skip := 4;
         when others =>
            null;
      end case;
      First := Packet.Data'First + Skip;
   end Find_Comments;

   ---------------------------------------------------------------------------------------------------------------

   function Is_Header (Item : Stream; Data : Byte_Array) return Boolean is
     (case Item.Kind is
         when Theora => Data'Length > 0 and then At_Byte (Data, 0) >= 128,
         when Vorbis => Data'Length > 0 and then At_Byte (Data, 0) mod 2 = 1,
         when VP8    => Has (Data, 0, "OVP80"),
         when others => False);

   function Length (Item : Stream; Data : Byte_Array) return Natural is
     (case Item.Kind is
         when Theora     => 1,
         --  Pictures that are not shown take no time (RFC 6386 section 9.1).
         when VP8        => (if Data'Length > 0 and then At_Byte (Data, 0) / 16 mod 2 = 0 then 0 else 1),
         when Sound_Kind => (if Item.Decoder = null then 0 else Item.Decoder.Packet_Frames (Data)),
         when others     => 0);

   function Is_Key (Item : Stream; Data : Byte_Array) return Boolean is
     (case Item.Kind is
         when Theora => Data'Length > 0 and then At_Byte (Data, 0) < 64,
         when VP8    => Data'Length > 0 and then At_Byte (Data, 0) mod 2 = 0,
         when others => True);

   function Below (Granule : Integer_64; Bits : Natural) return Integer_64 is
     (Integer_64 (Unsigned_64 (Granule) and (Shift_Left (Unsigned_64'(1), Bits) - 1)));

   function Above (Granule : Integer_64; Bits : Natural) return Integer_64 is
     (Integer_64 (Shift_Right (Unsigned_64 (Granule), Bits)));

   function End_Of (Item : Stream; Granule : Integer_64) return Integer_64 is
     (case Item.Kind is
         --  The first picture is number 1, in files of the first encoders 0.
         when Theora =>
            Above (Granule, Item.Shift) + Below (Granule, Item.Shift) + (if Item.Revised then 0 else 1),
         when VP8    => Above (Granule, 32),
         when others => Granule);

   function Key_Of (Item : Stream; Granule : Integer_64) return Integer_64 is
     (Integer_64'Max
        (0, (if Item.Kind = Theora then Above (Granule, Item.Shift) - (if Item.Revised then 1 else 0)
             else Above (Granule, 32) - 1 - Below (Above (Granule, 3), 27))));

   function Lead (Item : Stream) return Integer_64 is
     (case Item.Kind is
         --  RFC 7845 section 4.6: 80 ms.
         when Opus   => 3_840,
         --  The longest block.
         when Vorbis => 8_192,
         --  Audio_Lead.History.
         when Speex  => Integer_64 (Item.Track.Audio.Sample_Rate) / 2 + 4 * 640,
         when others => 0);

end Videolib.Internal.Ogg_Streams;
