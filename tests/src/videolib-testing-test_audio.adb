with Ada.Numerics.Long_Elementary_Functions;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Real_Time;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with Ada.Unchecked_Conversion;
with Ada.Unchecked_Deallocation;
with Interfaces;
with GNAT.SHA256;
with Audiolib;
with Audiolib.Buffers;
with Audiolib.Descriptions;
with Audiolib.Readers;
with Videolib.Audio;
with Videolib.Capabilities;
with Videolib.Frames;
with Videolib.Internal.Speaker_Layouts;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Seeking;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.ASF;
with Videolib_Fixtures.Audio_Interop;
with Videolib_Fixtures.AVI;
with Videolib_Fixtures.External;
with Videolib_Fixtures.JPEG;
with Videolib_Fixtures.Matroska;
with Videolib_Fixtures.Matroska_Set;
with Videolib_Fixtures.MP4;
with Videolib_Fixtures.MPEG;

package body Videolib.Testing.Test_Audio is

   function Sqrt (X : Long_Float) return Long_Float renames Ada.Numerics.Long_Elementary_Functions.Sqrt;

   use Videolib.Testing.Support;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Streams.Stream_Element_Offset;
   use type Audiolib.Descriptions.Speaker_Position;
   use type Videolib.Capabilities.Support_Level;
   use type Videolib.Tracks.Track_Kind;
   use type Interfaces.Integer_64;
   use type Interfaces.Unsigned_64;
   use type Videolib.Playback.Event_Kind;

   package Readers renames Videolib.Readers;
   package PB renames Videolib.Playback;
   package Caps renames Videolib.Capabilities;
   package Desc renames Audiolib.Descriptions;
   package Audio renames Videolib_Fixtures.Audio_Interop;
   package MKV renames Videolib_Fixtures.Matroska;

   --  Whether this build decodes the sound of a sample.
   function Here (Item : Audio.Case_Info) return Boolean is
     (Build_Options.Patented or else not Audio.Is_Patented (Item));

   use type Audio.Oracle_Kind;
   use type Audio.Container;
   use type Audio.Encoding;

   function Name (T : Test) return AUnit.Message_String is
     (AUnit.Format ("M22 audio decoding through audiolib"));

   Ms : constant := 1_000_000;

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

   type Bytes_Access is access Byte_Array;

   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Bytes_Access);

   function Path (Name : String) return String is ("fixtures/interop/audio/" & Name);

   function Load (File_Path : String) return Bytes_Access is
      File : Ada.Streams.Stream_IO.File_Type;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, File_Path);
      declare
         Result : constant Bytes_Access := new Byte_Array (1 .. Byte_Offset (Ada.Streams.Stream_IO.Size (File)));
         Last   : Byte_Offset;
      begin
         Ada.Streams.Stream_IO.Read (File, Result.all, Last);
         Ada.Streams.Stream_IO.Close (File);
         pragma Assert (Last = Result'Last);
         return Result;
      end;
   end Load;

   function Kind_Of (Box : Audio.Container) return Container_Kind is
     (case Box is
         when Audio.Matroska_File => Matroska,
         when Audio.WebM_File => WebM,
         when Audio.AVI_File => AVI,
         when Audio.MP4_File | Audio.GP3_File => MP4,
         when Audio.MOV_File => QuickTime,
         when Audio.TS_File .. Audio.M2TS_File => MPEG_TS,
         when Audio.VOB_File => MPEG_PS,
         when Audio.Ogg_File => Ogg,
         when Audio.FLV_File | Audio.New_FLV_File => FLV,
         when Audio.ASF_File => ASF);

   function Codec_Of (Encoding : Audio.Encoding) return Codec_Id is
     (case Encoding is
         when Audio.PCM_U8 .. Audio.PCM_Mu_Law => PCM_Audio,
         when Audio.FLAC_Codec => FLAC,
         when Audio.Opus_Codec => Opus,
         when Audio.Vorbis_Codec => Vorbis,
         when Audio.AAC_Encoding => AAC,
         when Audio.AC3_Codec => AC3,
         when Audio.EAC3_Codec => EAC3,
         when Audio.DTS_Codec | Audio.DTS_Express_Codec => DTS,
         when Audio.TrueHD_Codec => TrueHD,
         when Audio.MLP_Codec => MLP,
         when Audio.ALAC_Codec => ALAC,
         when Audio.TTA_Codec => TTA,
         when Audio.WavPack_Codec => WavPack,
         when Audio.Speex_Codec => Speex,
         when Audio.AMR_Codec => AMR_NB,
         when Audio.AMR_WB_Codec => AMR_WB,
         when Audio.MP3_Codec => MP3,
         when Audio.MP2_Codec => MP2,
         when Audio.ADPCM_Encoding => ADPCM,
         when Audio.Nellymoser_Codec => Nellymoser,
         when Audio.WMA_Encoding => WMA);

   --  Whether every decoder draws noise of its own for this encoding (coefficients without bits).
   function Noisy (Item : Audio.Case_Info) return Boolean is
     (Item.Audio in Audio.AC3_Codec | Audio.EAC3_Codec | Audio.Nellymoser_Codec);

   --  Whether each packet of the encoding overlaps the next one, so that a seek starts one packet earlier.
   function Overlaps (Item : Audio.Case_Info) return Boolean is
     (Item.Audio in Audio.AAC_Encoding | Audio.AC3_Codec | Audio.EAC3_Codec | Audio.DTS_Codec | Audio.DTS_Express_Codec
        | Audio.TrueHD_Codec | Audio.MLP_Codec | Audio.MP3_Codec | Audio.MP2_Codec | Audio.Speex_Codec
        | Audio.AMR_Codec | Audio.AMR_WB_Codec | Audio.Nellymoser_Codec);

   --  Decoded samples, channel-major, with the timeline of the packets that gave them.
   package Sample_Vectors is new Ada.Containers.Vectors (Natural, Long_Float);
   type Channel_Samples is array (1 .. 8) of Sample_Vectors.Vector;

   type Decoded is record
      Samples   : Channel_Samples;
      Format    : Desc.Description;
      First     : Tick := 0;
      Has_First : Boolean := False;
      Worst_Gap : Tick := 0;
      Packets   : Natural := 0;
      Failure   : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   type Decoded_List is array (Positive range <>) of Decoded;

   function Frame_Total (D : Decoded) return Natural is (Natural (D.Samples (1).Length));

   --  Append the samples of a buffer that start at Start, checking that they follow the previous ones.
   procedure Append
     (D     : in out Decoded;
      From  : Audiolib.Buffers.Buffer;
      Start : Tick)
   is
      Expected : constant Tick :=
        D.First + Tick ((Long_Long_Integer (Frame_Total (D)) * 1_000_000_000) / Long_Long_Integer'Max
                        (1, Long_Long_Integer (D.Format.Sample_Rate)));
   begin
      if not D.Has_First then
         D.First := Start;
         D.Has_First := True;
      else
         D.Worst_Gap := Tick'Max (D.Worst_Gap, abs (Start - Expected));
      end if;
      for C in 1 .. From.Channels loop
         for N in 0 .. From.Frames - 1 loop
            D.Samples (Positive (C)).Append (From.Normalised_Sample (C, N));
         end loop;
      end loop;
   end Append;

   function Audio_Track_Of (Info : Videolib.Metadata.Media_Info) return Videolib.Tracks.Track_Info is
   begin
      for T of Info.Tracks loop
         if T.Kind = Videolib.Tracks.Audio_Track then
            return T;
         end if;
      end loop;
      return (others => <>);
   end Audio_Track_Of;

   --  Decode the audio track of a file with a reader and a Videolib.Audio decoder.
   procedure Decode_File
     (Data      : Byte_Array;
      Result    : out Decoded;
      Track_Out : out Videolib.Tracks.Track_Info;
      Output    : Videolib.Audio.Channel_Output := Videolib.Audio.As_Coded;
      Alone     : Boolean := False)
   is
      R       : Readers.Reader;
      D       : Videolib.Audio.Audio_Decoder;
      P       : Videolib.Packets.Packet;
      S       : Status_Code;
      Buffer  : Audiolib.Buffers.Buffer;
      Start   : Tick;
      Ids     : Videolib.Tracks.Track_Id_Vectors.Vector;
   begin
      Result := (others => <>);
      D.Set_Output (Output);
      Readers.Open_Memory
        (R, Data, (Readers.Default_Options with delta Include_Audio => True, Require_Video => not Alone), Defaults, S);
      if S /= Ok then
         Result.Failure := Ada.Strings.Unbounded.To_Unbounded_String ("open " & S'Image);
         return;
      end if;
      Track_Out := Audio_Track_Of (Readers.Inspect (R));
      Ids.Append (Track_Out.Id);
      Readers.Select_Tracks (R, Ids, S);
      if S = Ok then
         D.Configure (Track_Out, S);
      end if;
      if S /= Ok then
         Result.Failure := Ada.Strings.Unbounded.To_Unbounded_String ("configure " & S'Image);
         Readers.Close (R);
         return;
      end if;
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         if Result.Packets = 0 then
            D.Configure (Track_Out, P, S);
            if S /= Ok then
               Result.Failure := Ada.Strings.Unbounded.To_Unbounded_String ("configure with a packet " & S'Image);
               exit;
            end if;
            Result.Format := D.Description;
         end if;
         Result.Packets := Result.Packets + 1;
         D.Decode (P, Buffer, Start, S);
         if S /= Ok then
            Result.Failure := Ada.Strings.Unbounded.To_Unbounded_String
              ("decode packet" & Result.Packets'Image & ": " & S'Image);
            exit;
         end if;
         if Buffer.Frames > 0 then
            Append (Result, Buffer, Start);
         end if;
      end loop;
      if S /= End_Of_Stream and then Ada.Strings.Unbounded.Length (Result.Failure) = 0 then
         Result.Failure := Ada.Strings.Unbounded.To_Unbounded_String ("read " & S'Image);
      elsif S = End_Of_Stream then
         D.Drain (Buffer, Start, S);
         if S /= Ok then
            Result.Failure := Ada.Strings.Unbounded.To_Unbounded_String ("drain " & S'Image);
         elsif Buffer.Frames > 0 then
            Append (Result, Buffer, Start);
         end if;
      end if;
      Readers.Close (R);
   end Decode_File;

   --  The channel of the description written K-th in channel mask order (FFmpeg's order), or K.
   function Mask_Order (Info : Desc.Description; K : Positive) return Positive is
      Seen : Natural := 0;
   begin
      if (for some C in 1 .. Info.Channels => Info.Positions (C) in Desc.Mono | Desc.Unassigned) then
         return K;
      end if;
      for Position in Desc.Speaker_Position range Desc.Front_Left .. Desc.Top_Back_Right loop
         for C in 1 .. Info.Channels loop
            if Info.Positions (C) = Position then
               Seen := Seen + 1;
               if Seen = K then
                  return Positive (C);
               end if;
            end if;
         end loop;
      end loop;
      return K;
   end Mask_Order;

   --  Sample N of channel K (in FFmpeg's order) of an interleaved 32-bit float file.
   function F32 (Data : Byte_Array; Channels, K, N : Positive) return Long_Float is
      use Interfaces;
      At_Byte : constant Byte_Offset := Data'First + Byte_Offset (((N - 1) * Channels + K - 1) * 4);
      Bits    : constant Unsigned_32 :=
        Unsigned_32 (Data (At_Byte)) or Shift_Left (Unsigned_32 (Data (At_Byte + 1)), 8)
        or Shift_Left (Unsigned_32 (Data (At_Byte + 2)), 16) or Shift_Left (Unsigned_32 (Data (At_Byte + 3)), 24);
      function To_Float is new Ada.Unchecked_Conversion (Unsigned_32, Interfaces.IEEE_Float_32);
   begin
      return Long_Float (To_Float (Bits));
   end F32;

   --  How far the decoded samples are from a case's oracle; Long_Float'Last when the lengths differ.
   function Distance (Item : Audio.Case_Info; Got : Decoded; Oracle : Bytes_Access) return Long_Float is
      Worst : Long_Float := 0.0;
      Error : Long_Float;
      Sum   : Long_Float;
      Given : constant Natural :=
        (if Item.Oracle = Audio.Exact then Audio.Frame_Count (Item) else Oracle'Length / (4 * Item.Channels));
      --  In Ogg files FFmpeg leaves 63 samples of the start of Speex, which are the coder's delay and not sound.
      Early : constant Natural := (if Item.Audio = Audio.Speex_Codec and then Item.Box = Audio.Ogg_File then 63 else 0);
      --  In Flash video it leaves out one delay more than there is.
      Late  : constant Natural := (if Item.Audio = Audio.Speex_Codec and then Item.Box = Audio.FLV_File then 80 else 0);
      --  FFmpeg 6.1.1 gives all of the last Vorbis packet of an Ogg file, whose last position says where it ends.
      --  It gives all of the last packet in QuickTime and MP4 too, though the edit list may end the sound within it.
      Total : constant Natural :=
        (if (Item.Audio in Audio.HE_AAC_Encoding and then Given = Frame_Total (Got) + Audio.HE_AAC_Tail)
           or else (Item.Audio = Audio.Vorbis_Codec and then Item.Box = Audio.Ogg_File
                    and then Frame_Total (Got) = Audio.Frame_Count (Item) and then Given > Frame_Total (Got))
           or else (Item.Box in Audio.MP4_File | Audio.MOV_File
                    and then Frame_Total (Got) = Audio.Frame_Count (Item) and then Given > Frame_Total (Got))
         then Frame_Total (Got) else Given - Early);
   begin
      if Frame_Total (Got) /= Total + Late then
         return Long_Float'Last;
      end if;
      for K in 1 .. Item.Channels loop
         declare
            C : constant Positive := Mask_Order (Got.Format, K);
         begin
            Sum := 0.0;
            for N in 0 .. Total - 1 loop
               Error := Got.Samples (C).Element (N + Late)
                 - (if Item.Oracle = Audio.Exact then Audio.Stored (Item.Audio, K, N)
                    else F32 (Oracle.all, Item.Channels, K, Early + N + 1));
               Sum := Sum + Error ** 2;
               if not Noisy (Item) then
                  Worst := Long_Float'Max (Worst, abs Error);
               end if;
            end loop;
            if Noisy (Item) then
               Worst := Long_Float'Max (Worst, Sqrt (Sum / Long_Float (Total)));
            end if;
         end;
      end loop;
      return Worst;
   end Distance;

   ------------------------------------------------------------------------------------------------------------
   --  M22-01

   procedure Samples_Decode (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Item of Audio.Cases when Here (Item) loop
         declare
            Tag    : constant String := Item.Name.all;
            Data   : Bytes_Access;
            Oracle : Bytes_Access;
         begin
            if not Ada.Directories.Exists (Path (Item.Name.all)) then
               Check (False, Tag & " missing");
            else
               Data := Load (Path (Item.Name.all));
               if Item.Oracle = Audio.Decoder_Output then
                  Oracle := Load (Path (Audio.Oracle_Name (Item)));
                  Check (GNAT.SHA256.Digest (Oracle.all) = Item.Oracle_Digest.all,
                         Tag & ": the decoder output matches its pinned SHA-256");
               end if;
               if GNAT.SHA256.Digest (Data.all) /= Item.Digest.all then
                  Check (False, Tag & " differs from its pinned SHA-256");
               else
                  declare
                     Got   : Decoded;
                     Track : Videolib.Tracks.Track_Info;
                     Worst : Long_Float;
                  begin
                     Decode_File (Data.all, Got, Track);
                     Check (Ada.Strings.Unbounded.Length (Got.Failure) = 0,
                            Tag & ": " & Ada.Strings.Unbounded.To_String (Got.Failure));
                     Check (Track.Codec = Codec_Of (Item.Audio), Tag & ": codec " & Track.Codec'Image);
                     Check (Videolib.Audio.Identifier (Track) = Item.Identifier.all,
                            Tag & ": identifier " & Videolib.Audio.Identifier (Track));
                     Check (Videolib.Audio.Decodable (Track) = Ok, Tag & ": decodable");
                     Check (Caps.Binding_Support (Kind_Of (Item.Box), Track.Codec) = Caps.Verified,
                            Tag & ": the binding is verified");
                     Check (Got.Format.Sample_Rate = Item.Rate and then Got.Format.Channels = Item.Channels,
                            Tag & ": format" & Got.Format.Sample_Rate'Image & Got.Format.Channels'Image);
                     if Ada.Strings.Unbounded.Length (Got.Failure) = 0 then
                        Worst := Distance (Item, Got, Oracle);
                        Check (Worst <= (if Item.Oracle = Audio.Exact then 0.0
                                         elsif Noisy (Item) then Audio.Noise_Tolerance
                                         elsif Item.Audio = Audio.ADPCM_DVI then Audio.DVI_Tolerance
                                         elsif Item.Audio = Audio.Speex_Codec then Audio.Speex_Tolerance
                                         elsif Item.Audio = Audio.Opus_Codec and then Item.Box = Audio.New_FLV_File
                                         then Audio.Own_Opus_Tolerance
                                         else Audio.Tolerance),
                               Tag & ": decoded" & Frame_Total (Got)'Image & " frames, worst difference"
                               & Worst'Image);
                        --  The timeline: the first returned sample is at its case's time and every packet
                        --  follows the previous one to the nanosecond (rounded Matroska times continue).
                        Check (Got.Has_First and then abs (Got.First - Tick (Item.First_Us) * 1_000) < 1_000,
                               Tag & ": first sample at" & Got.First'Image);
                        --  FFmpeg times the packets of DVD PCM one packet late, all but the first two.
                        Check (Got.Worst_Gap <= (if Item.Audio = Audio.PCM_DVD then 11 * Ms else 1),
                               Tag & ": packets contiguous within" & Got.Worst_Gap'Image);
                     end if;
                  end;
               end if;
               Free (Data);
               if Oracle /= null then
                  Free (Oracle);
               end if;
            end if;
         end;
      end loop;
   end Samples_Decode;

   --  A Matroska file of a picture and an A_MS/ACM track that holds the packets of an AVI sound stream.
   function Repacked (Data : Byte_Array; Track : out Videolib.Tracks.Track_Info) return Byte_Array is
      use MKV;
      use Videolib_Fixtures.Matroska_Set;
      subtype Builder is Videolib_Fixtures.Builder;
      R      : Readers.Reader;
      P      : Videolib.Packets.Packet;
      S      : Status_Code;
      Ids    : Videolib.Tracks.Track_Id_Vectors.Vector;
      Blocks : Builder := UInt (Timestamp_Id, 0) & Simple (1, 0, Raw_Picture (0));
   begin
      Readers.Open_Memory (R, Data, (Readers.Default_Options with delta Include_Audio => True), Defaults, S);
      Check_Status (S, Ok, "the AVI file opens");
      Track := Audio_Track_Of (Readers.Inspect (R));
      Ids.Append (Track.Id);
      Readers.Select_Tracks (R, Ids, S);
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         declare
            Info  : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
            Time  : Tick;
            Frame : Builder;
         begin
            Videolib.Timestamps.To_Nanoseconds (Info.PTS.Value, Info.Time_Base, Time, S);
            for B of Videolib.Packets.Payload (P) loop
               Frame.U8 (Natural (B));
            end loop;
            Blocks := Blocks & Simple (2, Natural (Time / Ms), Frame);
         end;
      end loop;
      Check_Status (S, End_Of_Stream, "the AVI packets");
      declare
         Setup : Byte_Array (1 .. Byte_Offset (Track.Codec_Private.Length));
      begin
         for K in Setup'Range loop
            Setup (K) := Track.Codec_Private.Element (Natural (K) - 1);
         end loop;
         return Videolib_Fixtures.To_Array
           (Wrap ("matroska",
                  Basic_Info
                  & Element
                      (Tracks_Id,
                       Element (Track_Entry_Id,
                                UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 1) & UInt (Track_Type_Id, 1)
                                & Str (Codec_Id_Id, "V_UNCOMPRESSED")
                                & Element (Video_Id, UInt (Pixel_Width_Id, Raw_Width)
                                                     & UInt (Pixel_Height_Id, Raw_Height)
                                                     & Bin (Colour_Space_Id, [16#49#, 16#34#, 16#32#, 16#30#])))
                       & Element (Track_Entry_Id,
                                  UInt (Track_Number_Id, 2) & UInt (Track_UID_Id, 2) & UInt (Track_Type_Id, 2)
                                  & Str (Codec_Id_Id, "A_MS/ACM") & Bin (Codec_Private_Id, Setup)
                                  & Element (Audio_Id,
                                             Float_64 (Sampling_Id, Long_Float (Track.Audio.Sample_Rate))
                                             & UInt (Channels_Id, Interfaces.Unsigned_64 (Track.Audio.Channels)))))
                  & Element (Cluster_Id, Blocks)));
      end;
   end Repacked;

   procedure Wave_Formats (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Item of Audio.Cases when Here (Item) loop
         if Item.Box = Audio.AVI_File then
            declare
               Tag    : constant String := Item.Name.all & " in Matroska";
               Data   : Bytes_Access := Load (Path (Item.Name.all));
               First  : Decoded;
               Second : Decoded;
               Source : Videolib.Tracks.Track_Info;
               Track  : Videolib.Tracks.Track_Info;
            begin
               Decode_File (Data.all, First, Track);
               Decode_File (Repacked (Data.all, Source), Second, Track);
               Check (Ada.Strings.Unbounded.Length (Second.Failure) = 0,
                      Tag & ": " & Ada.Strings.Unbounded.To_String (Second.Failure));
               Check (Track.Codec = Source.Codec and then Videolib.Audio.Identifier (Track) = "A_MS/ACM",
                      Tag & ": codec " & Track.Codec'Image);
               Check (Second.Format.Channels = Item.Channels and then Frame_Total (First) > 0
                      and then Frame_Total (Second) = Frame_Total (First)
                      and then (for all C in 1 .. Item.Channels =>
                                  Sample_Vectors."=" (First.Samples (C), Second.Samples (C))),
                      Tag & ": the samples of the AVI stream");
               Check (Second.Worst_Gap <= 1, Tag & ": packets contiguous within" & Second.Worst_Gap'Image);
               Free (Data);
            end;
         end if;
      end loop;
   end Wave_Formats;

   ------------------------------------------------------------------------------------------------------------
   --  M22-02

   --  A Matroska file with a raw video track (1) and a 1000 Hz mono 16-bit PCM track (2) whose CodecDelay is
   --  3 ms: one sample per millisecond. Blocks of 10 samples, whose sample K of block B is 100 * B + K, at
   --  0, 10, 20 and 30 ms; Padding gives each block's DiscardPadding (0 for a SimpleBlock).
   type Padding_List is array (0 .. 3) of Interfaces.Integer_64;
   type Time_List is array (0 .. 3) of Natural;

   --  MPEG audio Layer I, which FFmpeg cannot write: frames written by hand give the samples that audiolib gives for
   --  them as a stream.
   procedure Layer_One (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use MKV;
      use Videolib_Fixtures.Matroska_Set;
      subtype Builder is Videolib_Fixtures.Builder;
      Stream : Builder;
      Blocks : Builder := UInt (Timestamp_Id, 0) & Simple (1, 0, Raw_Picture (0));

      --  384 kbit/s, 48 kHz, stereo: 384 bytes for 384 samples, 8 ms. Eight sub-bands with 5 bits per sample.
      function Frame (Number : Natural) return Builder is
         Result : Builder;
      begin
         for B of Byte_Array'([16#FF#, 16#FF#, 16#C4#, 16#00#]) loop
            Result.U8 (Natural (B));
         end loop;
         for K in 0 .. 31 loop
            Result.U8 (if K < 8 then 16#44# else 0);
         end loop;
         for K in 1 .. 4 loop
            Result.U8 (16#51#);
            Result.U8 (16#45#);
            Result.U8 (16#14#);
         end loop;
         for K in 1 .. 384 - 48 loop
            Result.U8 ((37 * K + 11 * Number * K) mod 251);
         end loop;
         return Result;
      end Frame;

      Want     : Decoded;
      Got      : Decoded;
      Track    : Videolib.Tracks.Track_Info;
      Raw      : Audiolib.Readers.Reader;
      Buffer   : Audiolib.Buffers.Buffer;
      Raw_Status : Audiolib.Status_Code;
      use type Audiolib.Status_Code;
   begin
      for K in 0 .. 19 loop
         Stream := Stream & Frame (K);
         Blocks := Blocks & Simple (2, 8 * K, Frame (K));
      end loop;
      Raw.Open_Memory (Videolib_Fixtures.To_Array (Stream), Raw_Status);
      Check (Raw_Status = Audiolib.Ok, "the stream opens: " & Raw_Status'Image);
      Want.Format := Raw.Description;
      loop
         Raw.Read (Buffer, 4_096, Raw_Status);
         exit when Raw_Status /= Audiolib.Ok;
         Append (Want, Buffer, 0);
      end loop;
      Decode_File
        (Videolib_Fixtures.To_Array
           (Wrap ("matroska",
                  Basic_Info
                  & Element
                      (Tracks_Id,
                       Element (Track_Entry_Id,
                                UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 1) & UInt (Track_Type_Id, 1)
                                & Str (Codec_Id_Id, "V_UNCOMPRESSED")
                                & Element (Video_Id, UInt (Pixel_Width_Id, Raw_Width)
                                                     & UInt (Pixel_Height_Id, Raw_Height)
                                                     & Bin (Colour_Space_Id, [16#49#, 16#34#, 16#32#, 16#30#])))
                       & Element (Track_Entry_Id,
                                  UInt (Track_Number_Id, 2) & UInt (Track_UID_Id, 2) & UInt (Track_Type_Id, 2)
                                  & Str (Codec_Id_Id, "A_MPEG/L1")
                                  & Element (Audio_Id, Float_64 (Sampling_Id, 48_000.0) & UInt (Channels_Id, 2))))
                  & Element (Cluster_Id, Blocks))),
         Got, Track);
      Check (Ada.Strings.Unbounded.Length (Got.Failure) = 0, Ada.Strings.Unbounded.To_String (Got.Failure));
      Check (Track.Codec = MP1 and then Got.Packets = 20 and then Got.Worst_Gap <= 1,
             "codec " & Track.Codec'Image & ", packets" & Got.Packets'Image & ", gap" & Got.Worst_Gap'Image);
      Check (Frame_Total (Got) = 20 * 384 and then Frame_Total (Want) = Frame_Total (Got)
             and then (for some V of Got.Samples (1) => abs V > 1.0E-3)
             and then (for all C in 1 .. 2 => Sample_Vectors."=" (Got.Samples (C), Want.Samples (C))),
             "the samples of the stream:" & Frame_Total (Got)'Image & Frame_Total (Want)'Image);
   end Layer_One;

   function Padded_File (Padding : Padding_List; Times : Time_List := [0, 10, 20, 30]) return Byte_Array is
      use MKV;
      use Videolib_Fixtures.Matroska_Set;
      subtype Builder is Videolib_Fixtures.Builder;
      Audio_Track : constant Builder :=
        Element (Track_Entry_Id,
                 UInt (Track_Number_Id, 2) & UInt (Track_UID_Id, 2) & UInt (Track_Type_Id, 2)
                 & Str (Codec_Id_Id, "A_PCM/INT/LIT") & UInt (Codec_Delay_Id, 3 * Ms)
                 & Element (Audio_Id, Float_64 (Sampling_Id, 1_000.0) & UInt (Channels_Id, 1)
                                      & UInt (Bit_Depth_Id, 16)));
      Tracks : constant Builder :=
        Element (Tracks_Id,
                 Element (Track_Entry_Id,
                          UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 1) & UInt (Track_Type_Id, 1)
                          & Str (Codec_Id_Id, "V_UNCOMPRESSED")
                          & Element (Video_Id,
                                     UInt (Pixel_Width_Id, Videolib_Fixtures.Matroska_Set.Raw_Width)
                                     & UInt (Pixel_Height_Id, Videolib_Fixtures.Matroska_Set.Raw_Height)
                                     & Bin (Colour_Space_Id, [16#49#, 16#34#, 16#32#, 16#30#])))
                 & Audio_Track);
      Blocks : Builder := UInt (Timestamp_Id, 0) & Simple (1, 0, Videolib_Fixtures.Matroska_Set.Raw_Picture (0));
   begin
      for B in Padding'Range loop
         declare
            Frame : Builder;
         begin
            for K in 0 .. 9 loop
               Frame.U8 ((100 * B + K) mod 256);
               Frame.U8 ((100 * B + K) / 256);
            end loop;
            if Padding (B) = 0 then
               Blocks := Blocks & Simple (2, Times (B), Frame);
            else
               Blocks := Blocks
                 & Element (Block_Group_Id,
                            Element (Block_Id, Block_Data (2, Times (B), One (Frame), No_Lacing))
                            & SInt (16#75A2#, Padding (B)));
            end if;
         end;
      end loop;
      return Videolib_Fixtures.To_Array (Wrap ("matroska", Basic_Info & Tracks & Element (Cluster_Id, Blocks)));
   end Padded_File;

   --  Decode the PCM track of a padded file: its samples (as their original 16-bit values) and the media
   --  time of each block's first returned sample (-1 for a block that returns none).
   type Start_List is array (0 .. 3) of Tick;

   procedure Decode_Padded
     (Data    : Byte_Array;
      Values  : out Sample_Vectors.Vector;
      Starts  : out Start_List;
      Status  : out Status_Code)
   is
      R      : Readers.Reader;
      D      : Videolib.Audio.Audio_Decoder;
      P      : Videolib.Packets.Packet;
      Buffer : Audiolib.Buffers.Buffer;
      Start  : Tick;
      Ids    : Videolib.Tracks.Track_Id_Vectors.Vector;
      Block  : Natural := 0;
   begin
      Values.Clear;
      Starts := [others => -1];
      Readers.Open_Memory (R, Data, (Readers.Default_Options with delta Include_Audio => True), Defaults, Status);
      if Status /= Ok then
         return;
      end if;
      Ids.Append (2);
      Readers.Select_Tracks (R, Ids, Status);
      if Status = Ok then
         D.Configure (Audio_Track_Of (Readers.Inspect (R)), Status);
      end if;
      while Status = Ok loop
         Readers.Next_Packet (R, P, Status);
         exit when Status /= Ok;
         D.Decode (P, Buffer, Start, Status);
         exit when Status /= Ok;
         if Buffer.Frames > 0 and then Block <= 3 then
            Starts (Block) := Start;
         end if;
         for N in 0 .. Buffer.Frames - 1 loop
            Values.Append (Long_Float'Rounding (Buffer.Normalised_Sample (1, N) * 32_768.0));
         end loop;
         Block := Block + 1;
      end loop;
      if Status = End_Of_Stream then
         Status := Ok;
      end if;
      Readers.Close (R);
   end Decode_Padded;

   --  QuickTime itself counts ADPCM sound in single frames: every sample lasts one time unit and is stated as one
   --  byte. FFmpeg counts packets; the same file with its tables rewritten must decode to the same samples.
   procedure Counted_Frames (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      Box_Names : constant array (1 .. 5) of String (1 .. 4) := ["stbl", "minf", "mdia", "trak", "moov"];

      --  Rewrite the tables of the ima4 track of Data, with Extra frames more in the first chunk entry.
      procedure Count_Frames (Data : in out Byte_Array; Extra : Natural := 0) is
         Sound : Byte_Offset := Data'First;

         function Is_At (P : Byte_Offset; Kind : String) return Boolean is
           (for all K in Kind'Range => Data (P + Byte_Offset (K - Kind'First)) = Character'Pos (Kind (K)));

         --  The first byte after the type of the first box Kind after the sound's sample entry.
         function Box (Kind : String) return Byte_Offset is
         begin
            for P in Sound .. Data'Last - 4 loop
               if Is_At (P, Kind) then
                  return P + 4;
               end if;
            end loop;
            raise Program_Error with "no " & Kind;
         end Box;

         function Get (P : Byte_Offset) return Natural is
           (Natural (Data (P)) * 2 ** 24 + Natural (Data (P + 1)) * 65_536 + Natural (Data (P + 2)) * 256
            + Natural (Data (P + 3)));

         procedure Put (P : Byte_Offset; Value : Natural) is
         begin
            Data (P) := Ada.Streams.Stream_Element (Value / 2 ** 24);
            Data (P + 1) := Ada.Streams.Stream_Element (Value / 65_536 mod 256);
            Data (P + 2) := Ada.Streams.Stream_Element (Value / 256 mod 256);
            Data (P + 3) := Ada.Streams.Stream_Element (Value mod 256);
         end Put;

         At_Table : Byte_Offset;
      begin
         Sound := Box ("ima4");
         --  Each table: version and flags, then its fields.
         At_Table := Box ("stsz") + 4;
         Check (Get (At_Table) mod 34 = 0 and then Get (At_Table) > 0, "a constant packet size");
         Put (At_Table, 1);
         Put (At_Table + 4, 64 * Get (At_Table + 4));
         At_Table := Box ("stts") + 4;
         Check (Get (At_Table) = 1 and then Get (At_Table + 8) = 64, "packets of 64 frames");
         Put (At_Table + 4, 64 * Get (At_Table + 4));
         Put (At_Table + 8, 1);
         At_Table := Box ("stsc") + 4;
         for K in 1 .. Byte_Offset (Get (At_Table)) loop
            Put (At_Table + 12 * K - 4,
                 64 * Get (At_Table + 12 * K - 4) + (if K = 1 then Extra else 0));
         end loop;
      end Count_Frames;

      --  Data, rewritten by Count_Frames, with Extra frames more in its last chunk, too few for a packet: that chunk
      --  gets a table entry of its own, and the boxes around the table grow. They follow the media data.
      function With_Rest (Data : Byte_Array; Extra : Natural) return Byte_Array is
         Sound, Table : Byte_Offset;
         Result       : Byte_Array (Data'First .. Data'Last + 12);

         function Find (Kind : String; From : Byte_Offset; Back : Boolean := False) return Byte_Offset is
         begin
            for D in 0 .. Data'Last loop
               declare
                  P : constant Byte_Offset := (if Back then From - D else From + D);
               begin
                  if (for all K in Kind'Range =>
                        Result (P + Byte_Offset (K - Kind'First)) = Character'Pos (Kind (K)))
                  then
                     return P;
                  end if;
               end;
            end loop;
            raise Program_Error with "no " & Kind;
         end Find;

         --  Add to a 16-bit value in the low half of the 32-bit field at P.
         procedure Add (P : Byte_Offset; Value : Natural) is
            Sum : constant Natural := Natural (Result (P + 2)) * 256 + Natural (Result (P + 3)) + Value;
         begin
            Result (P + 2) := Ada.Streams.Stream_Element (Sum / 256);
            Result (P + 3) := Ada.Streams.Stream_Element (Sum mod 256);
         end Add;
      begin
         Result := Data & [1 .. 12 => 0];
         Sound := Find ("ima4", Data'First);
         Table := Find ("stsc", Sound);
         Check (Result (Table + 11) = 1, "one entry covers both chunks");
         --  The entry again, for chunk 2.
         Result := Data (Data'First .. Table + 23) & Data (Table + 12 .. Table + 23) & Data (Table + 24 .. Data'Last);
         Result (Table + 11) := 2;
         Result (Table + 27) := 2;
         Add (Table + 28, Extra);
         Add (Table - 4, 12);
         for Kind of Box_Names loop
            Add (Find (Kind, Sound, Back => True) - 4, 12);
         end loop;
         Add (Find ("stsz", Sound) + 12, Extra);
         Add (Find ("stts", Sound) + 12, Extra);
         return Result;
      end With_Rest;
   begin
      for Item of Audio.Cases when Item.Audio = Audio.ADPCM_QT loop
         declare
            Data         : Bytes_Access := Load (Path (Item.Name.all));
            Counted      : Byte_Array := Data.all;
            Broken       : Byte_Array := Data.all;
            Plain, Same  : Decoded;
            Track, Other : Videolib.Tracks.Track_Info;
         begin
            Decode_File (Data.all, Plain, Track);
            Count_Frames (Counted);
            Decode_File (Counted, Same, Other);
            Check (Ada.Strings.Unbounded.Length (Same.Failure) = 0,
                   Item.Name.all & ": " & Ada.Strings.Unbounded.To_String (Same.Failure));
            Check (Frame_Total (Plain) > 4_000 and then Same.Samples = Plain.Samples and then Same.First = Plain.First
                   and then Same.Packets = Plain.Packets and then Same.Worst_Gap <= 1
                   and then Other.Packet_Count = Track.Packet_Count,
                   Item.Name.all & ": the same samples when the tables count frames");
            Decode_File (With_Rest (Counted, 7), Same, Other);
            Check (Same.Samples = Plain.Samples and then Other.Packet_Count = Track.Packet_Count,
                   Item.Name.all & ": the frames after the last whole packet are left out:" & Frame_Total (Same)'Image);
            Count_Frames (Broken, Extra => 1);
            Decode_File (Broken, Same, Other);
            Check (Other.Support = Malformed, Item.Name.all & ": a chunk that ends inside a packet is refused");
            Free (Data);
         end;
      end loop;
      --  A file QuickTime wrote, with MP3 sound counted so. Its edit list ends 491 samples before the last packet does.
      declare
         Name  : constant String := "fixtures/external/" & Videolib_Fixtures.External.Flash_Directory
           & "/kevina-crashes.mov";
         Data  : Bytes_Access;
         Got   : Decoded;
         Track : Videolib.Tracks.Track_Info;
      begin
         Check (Ada.Directories.Exists (Name), Name & " missing (run fetch_vectors)");
         Data := Load (Name);
         Decode_File (Data.all, Got, Track);
         Check (Ada.Strings.Unbounded.Length (Got.Failure) = 0 and then Track.Codec = MP3 and then Got.Packets = 272
                and then Frame_Total (Got) = 312_853,
                "MP3 of QuickTime:" & Got.Packets'Image & " packets," & Frame_Total (Got)'Image & " frames "
                & Ada.Strings.Unbounded.To_String (Got.Failure));
         Free (Data);
      end;
   end Counted_Frames;

   procedure Timeline_Trimming (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      function Values_Of (Blocks : String) return Sample_Vectors.Vector is
         --  "B:K..L" groups: samples K .. L of block B, in order.
         Result : Sample_Vectors.Vector;
         I      : Positive := Blocks'First;
      begin
         while I <= Blocks'Last loop
            declare
               B     : constant Natural := Character'Pos (Blocks (I)) - Character'Pos ('0');
               From  : constant Natural := Character'Pos (Blocks (I + 2)) - Character'Pos ('0');
               To    : constant Natural := Character'Pos (Blocks (I + 5)) - Character'Pos ('0');
            begin
               for K in From .. To loop
                  Result.Append (Long_Float (100 * B + K));
               end loop;
               I := I + 7;
            end;
         end loop;
         return Result;
      end Values_Of;

      Values : Sample_Vectors.Vector;
      Starts : Start_List;
      Status : Status_Code;
      use type Sample_Vectors.Vector;
   begin
      --  Without padding: the 3 ms codec delay drops the first three samples of block 0 (time -3 .. -1 ms).
      Decode_Padded (Padded_File ([others => 0]), Values, Starts, Status);
      Check_Status (Status, Ok, "no padding");
      Check (Values = Values_Of ("0:3..9 1:0..9 2:0..9 3:0..9"), "no padding: the delay is removed");
      Check (Starts = [0, 7 * Ms, 17 * Ms, 27 * Ms], "no padding: block times less the delay");

      --  Negative padding trims a block's start: on block 0 the larger of it and the delay wins; on block 1 it
      --  removes two samples and moves the block's first sample two milliseconds later.
      Decode_Padded (Padded_File ([-5 * Ms, -2 * Ms, 0, 0]), Values, Starts, Status);
      Check_Status (Status, Ok, "front padding");
      Check (Values = Values_Of ("0:5..9 1:2..9 2:0..9 3:0..9"), "front padding: samples trimmed at the start");
      Check (Starts = [2 * Ms, 9 * Ms, 17 * Ms, 27 * Ms], "front padding: first sample times");

      --  Positive padding trims a block's end; a padding covering the whole block returns nothing.
      Decode_Padded (Padded_File ([0, 4 * Ms, 0, 10 * Ms]), Values, Starts, Status);
      Check_Status (Status, Ok, "end padding");
      Check (Values = Values_Of ("0:3..9 1:0..5 2:0..9"), "end padding: samples trimmed at the end");
      Check (Starts = [0, 7 * Ms, 17 * Ms, -1], "end padding: the last block gives nothing");

      --  A block 1 ms late (a rounded timestamp) continues the samples; one 10 ms late starts at its own time.
      Decode_Padded (Padded_File ([others => 0], [0, 10, 21, 40]), Values, Starts, Status);
      Check_Status (Status, Ok, "late blocks");
      Check (Values = Values_Of ("0:3..9 1:0..9 2:0..9 3:0..9"), "late blocks: every sample");
      Check (Starts = [0, 7 * Ms, 17 * Ms, 37 * Ms], "late blocks: 1 ms continues, 10 ms re-anchors"
             & Starts (2)'Image & Starts (3)'Image);

      --  DiscardPadding is a signed integer: -2**63 has no Tick and is refused as damage.
      Decode_Padded (Padded_File ([0, Interfaces.Integer_64'First, 0, 0]), Values, Starts, Status);
      Check_Status (Status, Malformed, "DiscardPadding -2**63");

      --  The packet carries the padding.
      declare
         R   : Readers.Reader;
         P   : Videolib.Packets.Packet;
         Ids : Videolib.Tracks.Track_Id_Vectors.Vector;
         Pad : Tick := 0;
      begin
         Readers.Open_Memory (R, Padded_File ([0, -2 * Ms, 0, 7 * Ms]),
                              (Readers.Default_Options with delta Include_Audio => True), Defaults, Status);
         Ids.Append (2);
         Readers.Select_Tracks (R, Ids, Status);
         for K in 0 .. 3 loop
            Readers.Next_Packet (R, P, Status);
            exit when Status /= Ok;
            Pad := Pad * 1_000 + Videolib.Packets.Info (P).Discard_Padding / Ms;
         end loop;
         Check (Pad = ((0 * 1_000 - 2) * 1_000 + 0) * 1_000 + 7, "Packet_Info.Discard_Padding" & Pad'Image);
         Readers.Close (R);
      end;
   end Timeline_Trimming;

   ------------------------------------------------------------------------------------------------------------
   --  M22-03

   procedure Wait_Worker (S : PB.Session) is
      use Ada.Real_Time;
      Limit : constant Time := Clock + Milliseconds (500);
   begin
      if PB.Has_Worker (S) then
         while PB.Buffer_Depth (S) = 0 and then Clock < Limit loop
            delay 0.000_2;
         end loop;
      end if;
   end Wait_Worker;

   --  Play a file to its end on a manual clock, taking every decoded audio buffer. While the worker has neither a
   --  frame nor audio ready the clock stands still; waiting for a frame alone would stall whenever the worker waits
   --  for room in the audio queue.
   procedure Play_Audio
     (S      : in out PB.Session;
      C      : in out PB.Manual_Clock;
      Got    : in out Decoded;
      Status : out Status_Code)
   is
      F      : Videolib.Frames.Frame;
      St     : Status_Code;
      E      : PB.Event;
      X      : Status_Code;
      G      : Generation_Number;
      Start  : Tick;
      Buffer : Audiolib.Buffers.Buffer;
      Before : Natural;
      Steps  : Natural := 0;
      use type Ada.Real_Time.Time;
      Limit  : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (60);
   begin
      Status := Ok;
      while Steps < 20_000 and then Ada.Real_Time.Clock < Limit loop
         Before := Got.Packets;
         PB.Poll (S, F, St);
         loop
            PB.Next_Event (S, E, X);
            exit when X /= Ok;
         end loop;
         loop
            PB.Next_Audio_Samples (S, Buffer, Start, G, X);
            exit when X /= Ok;
            if not Got.Has_First then
               Got.Format := PB.Audio_Format (S);
            end if;
            Append (Got, Buffer, Start);
            Got.Packets := Got.Packets + 1;
         end loop;
         if X not in Would_Block | End_Of_Stream then
            Status := X;
            return;
         end if;
         exit when St = End_Of_Stream and then X = End_Of_Stream;
         if PB.Has_Worker (S) and then X = Would_Block and then Got.Packets = Before and then PB.Buffer_Depth (S) = 0
         then
            delay 0.000_2;
         else
            C.Advance (Ms);
            Steps := Steps + 1;
         end if;
      end loop;
   end Play_Audio;

   procedure Playback_Samples (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Item of Audio.Cases when Here (Item) loop
         for Mode in PB.Execution_Mode loop
            declare
               Tag    : constant String := Item.Name.all & " " & Mode'Image;
               Data   : Bytes_Access := Load (Path (Item.Name.all));
               Ref    : Decoded;
               Got    : Decoded;
               Track  : Videolib.Tracks.Track_Info;
               S      : PB.Session;
               C      : aliased PB.Manual_Clock;
               Status : Status_Code;
            begin
               Decode_File (Data.all, Ref, Track);
               PB.Open_Memory (S, Data.all, Status, (PB.Default_Options with delta Mode => Mode, Audio => Track.Id),
                               Time => C'Unchecked_Access);
               Check_Status (Status, Ok, Tag & ": open");
               Check (not PB.Audio_Format_Known (S), Tag & ": no format before the first samples");
               PB.Play (S, Status);
               Play_Audio (S, C, Got, Status);
               Check_Status (Status, Ok, Tag & ": play");
               Check (PB.Audio_Format_Known (S), Tag & ": format known");
               --  The session gives the samples the reader path gives, on the same timeline.
               Check (Frame_Total (Got) = Frame_Total (Ref) and then Got.First = Ref.First
                      and then (for all Ch in 1 .. Item.Channels =>
                                  (for all N in 0 .. Frame_Total (Ref) - 1 =>
                                     Got.Samples (Ch).Element (N) = Ref.Samples (Ch).Element (N))),
                      Tag & ": the samples of the reader path," & Frame_Total (Got)'Image & " frames");
               PB.Close (S);
               --  AAC and AC-3 selected after Open, which starts the track as a seek does: the block before time 0
               --  leads in.
               if Overlaps (Item) and then Item.Box /= Audio.Matroska_File then
                  PB.Open_Memory (S, Data.all, Status, (PB.Default_Options with delta Mode => Mode),
                                  Time => C'Unchecked_Access);
                  Check_Status (Status, Ok, Tag & ": open for a later selection");
                  PB.Select_Audio (S, Track.Id, Status);
                  Check_Status (Status, Ok, Tag & ": select the audio");
                  PB.Play (S, Status);
                  Got := (others => <>);
                  Play_Audio (S, C, Got, Status);
                  Check_Status (Status, Ok, Tag & ": play the selected audio");
                  declare
                     --  The encoder's delay of HE-AAC, more than a packet, goes before the first picture of a
                     --  transport stream, and what ends before it is not delivered.
                     Before : constant Integer := Frame_Total (Ref) - Frame_Total (Got);
                  begin
                     Check ((if Item.Audio in Audio.HE_AAC_Encoding and then Item.Box in Audio.MPEG_File
                             then Before in 0 .. 3 * 2_048 else Before = 0 and then Got.First = Ref.First),
                            Tag & ": the selected audio begins at" & Got.First'Image);
                     Check (Before >= 0
                            and then (for all Ch in 1 .. Item.Channels =>
                                        (for all N in 0 .. Frame_Total (Got) - 1 =>
                                           Got.Samples (Ch).Element (N) = Ref.Samples (Ch).Element (Before + N))),
                            Tag & ": the selected audio is the reader path's," & Frame_Total (Got)'Image & " frames");
                  end;
                  PB.Close (S);
               end if;
               Free (Data);
            end;
         end loop;
      end loop;
   end Playback_Samples;

   --  A seek flushes the audio: the decoder restarts and the samples that follow lie at their media time.
   --  Packets of 200 ms between frames 20 ms apart: a seek has to go back to the packet it ends in, and playback starts
   --  with the samples at the frame found.
   procedure Long_Packets (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use MKV;
      use Videolib_Fixtures.Matroska_Set;
      subtype Builder is Videolib_Fixtures.Builder;
      Sample   : Bytes_Access := Load (Path ("mkv_raw_wavpack_stereo.mkv"));
      Source   : Readers.Reader;
      Packet   : Videolib.Packets.Packet;
      Status   : Status_Code;
      Coded    : Builder;
      Clusters : Builder;
      Settings : Builder;
      Ids      : Videolib.Tracks.Track_Id_Vectors.Vector;
      Ref      : Decoded;
      Track    : Videolib.Tracks.Track_Info;
      Rate     : constant := 48_000;
      Whole    : constant := 200;
      Count    : constant := 6;
   begin
      Readers.Open_Memory (Source, Sample.all, (Readers.Default_Options with delta Include_Audio => True), Defaults,
                           Status);
      Check_Status (Status, Ok, "the sample opens");
      for T of Readers.Inspect (Source).Tracks loop
         if T.Kind = Videolib.Tracks.Audio_Track then
            Track := T;
         end if;
      end loop;
      Ids.Append (Track.Id);
      Readers.Select_Tracks (Source, Ids, Status);
      loop
         Readers.Next_Packet (Source, Packet, Status);
         exit when Status /= Ok;
         if Videolib.Packets.Info (Packet).Track = Track.Id then
            Coded := From (Videolib.Packets.Payload (Packet));
         end if;
      end loop;
      Free (Sample);
      for B of Track.Codec_Private loop
         Settings.U8 (Natural (B));
      end loop;
      for P in 0 .. Count - 1 loop
         declare
            Blocks : Builder := UInt (Timestamp_Id, U64 (P * Whole)) & Simple (2, 0, Coded);
         begin
            for V in 0 .. Whole / 20 - 1 loop
               Blocks := Blocks & Simple (1, 20 * V, Raw_Picture (0));
            end loop;
            Clusters := Clusters & Element (Cluster_Id, Blocks);
         end;
      end loop;
      declare
         Data : constant Byte_Array := Videolib_Fixtures.To_Array
           (Wrap ("matroska",
                  Basic_Info
                  & Element
                      (Tracks_Id,
                       Element (Track_Entry_Id,
                                UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 1) & UInt (Track_Type_Id, 1)
                                & Str (Codec_Id_Id, "V_UNCOMPRESSED")
                                & Element (Video_Id, UInt (Pixel_Width_Id, Raw_Width)
                                                     & UInt (Pixel_Height_Id, Raw_Height)
                                                     & Bin (Colour_Space_Id, [16#49#, 16#34#, 16#32#, 16#30#])))
                       & Element (Track_Entry_Id,
                                  UInt (Track_Number_Id, 2) & UInt (Track_UID_Id, 2) & UInt (Track_Type_Id, 2)
                                  & Str (Codec_Id_Id, "A_WAVPACK4") & Element (Codec_Private_Id, Settings)
                                  & Element (Audio_Id, Float_64 (Sampling_Id, Long_Float (Rate))
                                                       & UInt (Channels_Id, 2) & UInt (Bit_Depth_Id, 16))))
                  & Clusters));
      begin
         Decode_File (Data, Ref, Track);
         Check (Ada.Strings.Unbounded.Length (Ref.Failure) = 0, Ada.Strings.Unbounded.To_String (Ref.Failure));
         Check (Frame_Total (Ref) = Count * Whole * Rate / 1_000, "all samples:" & Frame_Total (Ref)'Image);
         for Mode in PB.Execution_Mode loop
            for Goal in Natural range 1 .. 11 loop
               declare
                  At_Ms  : constant Natural := Goal * 100;
                  Tag    : constant String := Mode'Image & At_Ms'Image & " ms";
                  S      : PB.Session;
                  C      : aliased PB.Manual_Clock;
                  F      : Videolib.Frames.Frame;
                  Buffer : Audiolib.Buffers.Buffer;
                  Start  : Tick := 0;
                  G      : Generation_Number := 0;
                  First  : constant Natural := At_Ms * Rate / 1_000;
               begin
                  PB.Open_Memory (S, Data, Status,
                                  (PB.Default_Options with delta Mode => Mode, Audio => Track.Id),
                                  Time => C'Unchecked_Access);
                  Check_Status (Status, Ok, Tag & ": open");
                  PB.Seek (S, Tick (At_Ms) * Ms, Readers.Exact_At_Or_After, F, Status);
                  Check_Status (Status, Ok, Tag & ": seek");
                  for Tries in 1 .. 2_000 loop
                     PB.Next_Audio_Samples (S, Buffer, Start, G, Status);
                     exit when Status /= Would_Block;
                     Wait_Worker (S);
                  end loop;
                  Check_Status (Status, Ok, Tag & ": samples");
                  Check (Start = Tick (At_Ms) * Ms, Tag & ": the samples start at" & Start'Image);
                  Check (Buffer.Frames = (Whole - At_Ms mod Whole) * Rate / 1_000,
                         Tag & ": the rest of the packet:" & Buffer.Frames'Image);
                  Check ((for all N in 0 .. Buffer.Frames - 1 =>
                            Buffer.Normalised_Sample (1, N) = Ref.Samples (1).Element (First + N)
                            and then Buffer.Normalised_Sample (2, N) = Ref.Samples (2).Element (First + N)),
                         Tag & ": the samples are those at their time");
                  PB.Close (S);
               end;
            end loop;
         end loop;
      end;
   end Long_Packets;

   procedure Playback_Seek (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Item of Audio.Cases when Here (Item) loop
         for Mode in PB.Execution_Mode loop
            declare
               Tag    : constant String := Item.Name.all & " " & Mode'Image;
               Data   : Bytes_Access := Load (Path (Item.Name.all));
               Ref    : Decoded;
               Track  : Videolib.Tracks.Track_Info;
               S      : PB.Session;
               C      : aliased PB.Manual_Clock;
               Status : Status_Code;
               F      : Videolib.Frames.Frame;
               Buffer : Audiolib.Buffers.Buffer;
               Start  : Tick := 0;
               G      : Generation_Number := 0;
               E      : PB.Event;
               Flush  : Boolean := False;
               Target : constant Tick := 100 * Ms;
               Shown  : Tick := 0;
            begin
               Decode_File (Data.all, Ref, Track);
               PB.Open_Memory (S, Data.all, Status,
                               (PB.Default_Options with delta Mode => Mode, Audio => Track.Id,
                                Audio_Clock => PB.Audio_Master_Fallback),
                               Time => C'Unchecked_Access);
               Check_Status (Status, Ok, Tag & ": open");
               PB.Play (S, Status);
               --  Some samples of the first generation.
               for Tries in 1 .. 200 loop
                  Wait_Worker (S);
                  PB.Poll (S, F, Status);
                  PB.Next_Audio_Samples (S, Buffer, Start, G, Status);
                  exit when Status = Ok;
                  C.Advance (Ms);
               end loop;
               Check_Status (Status, Ok, Tag & ": samples before the seek");
               PB.Seek (S, Target, Readers.Exact_At_Or_After, F, Status);
               Check_Status (Status, Ok, Tag & ": seek");
               Shown := Videolib.Seeking.Frame_Time (F).Value;
               loop
                  PB.Next_Event (S, E, Status);
                  exit when Status /= Ok;
                  Flush := Flush or else E.Kind = PB.Audio_Flush;
               end loop;
               Check (Flush, Tag & ": the seek flushes the audio");
               for Tries in 1 .. 2_000 loop
                  PB.Next_Audio_Samples (S, Buffer, Start, G, Status);
                  exit when Status /= Would_Block;
                  Wait_Worker (S);
                  PB.Poll (S, F, Status);
                  C.Advance (Ms);
               end loop;
               if Shown >= Ref.First
                    + Tick (Long_Long_Integer (Frame_Total (Ref)) * 1_000_000_000 / Long_Long_Integer (Item.Rate))
               then
                  --  The sound ends before the frame found.
                  Check_Status (Status, End_Of_Stream, Tag & ": after the end of the sound");
               else
                  Check_Status (Status, Ok, Tag & ": samples after the seek");
               end if;
               if Status = Ok then
                  Check (G = PB.Audio_Generation (S), Tag & ": of the new generation");
                  --  The first packet delivered after a seek starts at or before the target and within the
                  --  80 ms an Opus pre-roll needs.
                  --  Matroska continues with the blocks after the landing, the first of which leads in for AAC and
                  --  AC-3.
                  if Item.Audio in Audio.AAC_Main_Codec .. Audio.HE_AAC_V2_Codec then
                     --  Nothing that ends before the frame found, whatever was decoded to get there; the codec delay
                     --  of Matroska makes it one block more, or four for HE-AAC.
                     declare
                        Length : constant Tick :=
                          (if Item.Audio in Audio.HE_AAC_Encoding then 2_048 else 1_024) * 1_000 * Ms
                          / Tick (Item.Rate);
                        Blocks : constant Tick := (if Item.Audio in Audio.HE_AAC_Encoding then 5 else 2);
                     begin
                        Check (Start <= Shown + 1 * Ms and then Start + Blocks * Length >= Shown - 1 * Ms,
                               Tag & ": first sample after the seek at" & Start'Image & ", frame at" & Shown'Image);
                     end;
                  else
                     --  Playback starts at the frame found, which may lie after the target.
                     Check (Start <= Tick'Max (Target, Shown)
                              + (if Overlaps (Item) and then Item.Box = Audio.Matroska_File then 75 * Ms
                                 elsif Item.Audio = Audio.ALAC_Codec and then Item.Box = Audio.Matroska_File
                                 then 86 * Ms  --  a packet of 4096 samples
                                 elsif Item.Audio = Audio.ADPCM_MS and then Item.Box = Audio.Matroska_File
                                 then 93 * Ms  --  a block of 2036 samples
                                 else 25 * Ms)
                            and then Start >= Target - 100 * Ms,
                            Tag & ": first sample after the seek at" & Start'Image);
                  end if;
                  --  Lossless, AAC and AC-3 samples equal the reader path's at their media time, within the 1 ms
                  --  resolution of Matroska timestamps.
                  if Item.Oracle = Audio.Exact or else Overlaps (Item) then
                     declare
                        At_Time : constant Integer :=
                          Integer ((Long_Long_Integer (Start - Ref.First) * Long_Long_Integer (Item.Rate)
                                    + 500_000_000) / 1_000_000_000);
                        Slack   : constant Integer :=
                          (if Item.Audio = Audio.PCM_DVD then 11 * Item.Rate / 1_000 else Item.Rate / 1_000 + 1);
                        Found   : Boolean := False;
                        --  The noise that Nellymoser is filled with depends on all that was decoded before.
                        Allowed : constant Long_Float :=
                          (if Item.Audio = Audio.Nellymoser_Codec then 2.0 ** (-7) else 0.0);

                        function Same (First : Integer) return Boolean is
                          (First >= 0 and then First + Buffer.Frames <= Frame_Total (Ref)
                           and then (for all N in 0 .. Buffer.Frames - 1 =>
                                       (for all Ch in 1 .. Item.Channels =>
                                          abs (Buffer.Normalised_Sample (Audiolib.Channel_Index (Ch), N)
                                               - Ref.Samples (Ch).Element (First + N)) <= Allowed)));
                     begin
                        for Offset in -Slack .. Slack loop
                           Found := Found or else Same (At_Time + Offset);
                        end loop;
                        Check (Found, Tag & ": the samples after the seek are those at their time");
                     end;
                  end if;
                  --  The consumer reports what it plays; the clock follows it.
                  PB.Report_Audio_Clock (S, G, Start, Status);
                  Check_Status (Status, Ok, Tag & ": report");
                  Check (PB.Audio_Master (S), Tag & ": the audio drives the clock");
               end if;
               PB.Close (S);
               Free (Data);
            end;
         end loop;
      end loop;
   end Playback_Seek;

   --  After a seek the decoder of AAC with prediction gets the packets it needs before the time reached, marked, and
   --  nothing of the picture before it; also more of them than the session's packet queue holds.
   procedure Long_Lead_In (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Seconds : constant := 24;
      --  Blocks of 20 ms: 1024 samples at 51.2 kHz.
      Blocks  : constant := 50;

      --  A picture and a cluster each second, and sound whose packets hold their number.
      function File (Codec : String; Setup : Byte_Array; With_Cues : Boolean) return Byte_Array is
         use MKV;
         use Videolib_Fixtures.Matroska_Set;
         subtype Builder is Videolib_Fixtures.Builder;
         Sound : constant Builder :=
           Element (Track_Entry_Id,
                    UInt (Track_Number_Id, 2) & UInt (Track_UID_Id, 2) & UInt (Track_Type_Id, 2)
                    & Str (Codec_Id_Id, Codec) & Bin (Codec_Private_Id, Setup)
                    & Element (Audio_Id, Float_64 (Sampling_Id, 51_200.0) & UInt (Channels_Id, 2)));
         Head  : constant Builder :=
           Basic_Info
           & Element (Tracks_Id,
                      Element (Track_Entry_Id,
                               UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 1) & UInt (Track_Type_Id, 1)
                               & Str (Codec_Id_Id, "V_UNCOMPRESSED")
                               & Element (Video_Id, UInt (Pixel_Width_Id, Raw_Width)
                                                    & UInt (Pixel_Height_Id, Raw_Height)
                                                    & Bin (Colour_Space_Id, [16#49#, 16#34#, 16#32#, 16#30#])))
                      & Sound);
         type Builder_List is array (0 .. Seconds - 1) of Builder;
         Clusters : Builder_List;

         function Cues (Base : Natural) return Builder is
            Points : Builder;
            At_Pos : Natural := Base;
         begin
            for C in Clusters'Range loop
               Points := Points
                 & Element (Cue_Point_Id,
                            UInt (Cue_Time_Id, Interfaces.Unsigned_64 (C) * 1_000, 4)
                            & Element (Cue_Positions_Id,
                                       UInt (Cue_Track_Id, 1)
                                       & UInt (Cue_Cluster_Id, Interfaces.Unsigned_64 (At_Pos), 8)));
               At_Pos := At_Pos + Videolib_Fixtures.To_Array (Clusters (C))'Length;
            end loop;
            return Element (Cues_Id, Points);
         end Cues;

         Result : Builder := Head;
      begin
         for C in Clusters'Range loop
            declare
               Content : Builder :=
                 UInt (Timestamp_Id, Interfaces.Unsigned_64 (C) * 1_000) & Simple (1, 0, Raw_Picture (C mod 4));
               Data    : Builder;
            begin
               for B in 0 .. Blocks - 1 loop
                  Data := (others => <>);
                  Data.U8 ((C * Blocks + B) / 256);
                  Data.U8 ((C * Blocks + B) mod 256);
                  Content := Content & Simple (2, B * 20, Data);
               end loop;
               Clusters (C) := Element (Cluster_Id, Content);
            end;
         end loop;
         if With_Cues then
            Result := Result & Cues (Videolib_Fixtures.To_Array (Head)'Length
                                     + Videolib_Fixtures.To_Array (Cues (0))'Length);
         end if;
         for C of Clusters loop
            Result := Result & C;
         end loop;
         return Videolib_Fixtures.To_Array (Wrap ("matroska", Result));
      end File;

      procedure Verify (Codec : String; Setup : Byte_Array; History : Natural) is
         Goal : constant := 20;

         function Number (P : Videolib.Packets.Packet) return Natural is
           (Natural (Videolib.Packets.Payload (P) (1)) * 256 + Natural (Videolib.Packets.Payload (P) (2)));
      begin
         for With_Cues in Boolean loop
            declare
               Tag    : constant String := Codec & Setup (Setup'First)'Image & " cues " & With_Cues'Image;
               Data   : constant Byte_Array := File (Codec, Setup, With_Cues);
               R      : Readers.Reader;
               P      : Videolib.Packets.Packet;
               Land   : Readers.Seek_Result;
               Status : Status_Code;
               First  : Integer := -1;
               Next   : Natural := 0;
            begin
               Readers.Open_Memory (R, Data, (Readers.Default_Options with delta Include_Audio => True), Defaults,
                                    Status);
               Check_Status (Status, Ok, Tag & ": open");
               Readers.Seek (R, 1, Goal * 1_000 * Ms + 300 * Ms, Readers.Previous_Sync, Land, Status);
               Check_Status (Status, Ok, Tag & ": seek");
               loop
                  Readers.Next_Packet (R, P, Status);
                  exit when Status /= Ok or else Videolib.Packets.Info (P).Track = 1;
                  if First < 0 then
                     First := Number (P);
                     Next := First;
                  end if;
                  Check (Number (P) = Next and then Videolib.Packets.Info (P).Lead_In,
                         Tag & ": lead-in packet" & Number (P)'Image);
                  Next := Next + 1;
               end loop;
               Check_Status (Status, Ok, Tag & ": the picture");
               Check (Videolib.Packets.Info (P).PTS.Value = Goal * 1_000 * Ms
                      and then Land.Sync_Time.Value = Goal * 1_000 * Ms,
                      Tag & ": the first picture is the one sought");
               if History = 0 then
                  Check (First < 0, Tag & ": nothing before the picture");
               else
                  Check (Next = Goal * Blocks and then First <= Next - History
                         and then First > Next - History - 2 * Blocks,
                         Tag & ": lead-in from" & First'Image);
               end if;
               Readers.Next_Packet (R, P, Status);
               Check (Status = Ok and then Number (P) = Goal * Blocks and then not Videolib.Packets.Info (P).Lead_In,
                      Tag & ": sound of its own time is not marked");
               --  From the start again there is no lead-in, and near it everything before is.
               Readers.Seek (R, 1, 2_000 * Ms, Readers.Previous_Sync, Land, Status);
               Readers.Next_Packet (R, P, Status);
               Check (Status = Ok and then (Videolib.Packets.Info (P).Track = 2) = (History > 0),
                      Tag & ": near the start");
               Readers.Close (R);
            end;
         end loop;

         for Mode in PB.Execution_Mode loop
            declare
               Tag    : constant String := Codec & Setup (Setup'First)'Image & " " & Mode'Image;
               S      : PB.Session;
               C      : aliased PB.Manual_Clock;
               F      : Videolib.Frames.Frame;
               P      : Videolib.Packets.Packet;
               G      : Generation_Number;
               Marked : Natural := 0;
               Status : Status_Code;
            begin
               PB.Open_Memory (S, File (Codec, Setup, True), Status,
                               (PB.Default_Options with delta Mode => Mode, Audio => 2),
                               Time => C'Unchecked_Access);
               Check_Status (Status, Ok, Tag & ": open a session");
               PB.Seek (S, Goal * 1_000 * Ms, Readers.Exact_At_Or_After, F, Status);
               Check_Status (Status, Ok, Tag & ": seek in a session");
               PB.Play (S, Status);
               for Tries in 1 .. 20_000 loop
                  PB.Next_Audio (S, P, G, Status);
                  if Status = Ok then
                     exit when not Videolib.Packets.Info (P).Lead_In;
                     Marked := Marked + 1;
                  else
                     exit when Status /= Would_Block;
                     Wait_Worker (S);
                     PB.Poll (S, F, Status);
                     C.Advance (Ms);
                  end if;
               end loop;
               Check (Status = Ok
                      and then Number (P) = Goal * Blocks,
                      Tag & ": the sound sought: " & Status'Image & " after" & Marked'Image
                      & (if Status = Ok then " packet" & Number (P)'Image else ""));
               Check (Marked = History, Tag & ": marked packets" & Marked'Image);
               PB.Close (S);
            end;
         end loop;
      end Verify;
   begin
      if Build_Options.Patented then
         Verify ("A_AAC", [16#0A#, 16#10#], 360);
         Verify ("A_AAC", [16#22#, 16#10#], 128);
         Verify ("A_AAC", [16#12#, 16#10#], 0);
         Verify ("A_AAC/MPEG2/MAIN", [1 => 0], 360);
         Verify ("A_AAC/MPEG4/LTP", [1 => 0], 128);
         Verify ("A_AAC", [16#1A#, 16#10#], 2);
         Verify ("A_AAC/MPEG4/SSR", [1 => 0], 2);
      end if;
      Verify ("A_MS/ACM", [16#57#, 0, 1, 0, 16#40#, 16#1F#, 0, 0, 0, 0, 0, 0, 1, 0, 16, 0, 0, 0], 100);
   end Long_Lead_In;

   ------------------------------------------------------------------------------------------------------------
   --  M32-02 and M32-03: published DTS-HD, TrueHD and MLP streams in the containers

   package External renames Videolib_Fixtures.External;
   package Unit_Lists renames Videolib_Fixtures.MPEG.Unit_Vectors;

   External_Path : constant String := "fixtures/external/" & External.DTS_Directory & "/";
   MLP_Path      : constant String := "fixtures/external/" & External.MLP_Directory & "/";
   TrueHD_File   : constant String := External.MLP_Files (1).Name.all;
   MLP_File      : constant String := External.MLP_Files (2).Name.all;

   --  One DTS frame of a stream, with its extension substreams.
   type Piece is record
      First, Last : Byte_Offset;
   end record;
   package Piece_Vectors is new Ada.Containers.Vectors (Positive, Piece);

   --  The bare stream of a file: the content of its STRMDATA chunk when it is one of the DTS-HD encoder.
   function Bare_Stream (File : Byte_Array) return Byte_Array is
      Mark : constant String := "STRMDATA";
      Size : Byte_Offset := 0;
   begin
      for P in File'First .. File'Last - 16 loop
         exit when P > File'First + 4_096;
         if (for all K in Mark'Range => File (P + Byte_Offset (K) - 1) = Character'Pos (Mark (K))) then
            for B of File (P + 8 .. P + 15) loop
               Size := Size * 256 + Byte_Offset (B);
            end loop;
            return File (P + 16 .. P + 15 + Size);
         end if;
      end loop;
      return File;
   end Bare_Stream;

   --  The frames of a bare stream, no more than Most: the core, where there is one, with its substreams.
   function Pieces_Of (Data : Byte_Array; Most : Positive) return Piece_Vectors.Vector is
      At_Byte : Byte_Offset := Data'First;

      function Bits (Skip, Count : Natural) return Natural is
         Result : Natural := 0;
      begin
         for K in Skip .. Skip + Count - 1 loop
            Result := 2 * Result + Natural (Data (At_Byte + Byte_Offset (K / 8))) / 2 ** (7 - K mod 8) mod 2;
         end loop;
         return Result;
      end Bits;

      Length : Byte_Offset;
      Cored  : Boolean := False;
   begin
      return Result : Piece_Vectors.Vector do
         while At_Byte + 10 <= Data'Last loop
            if Data (At_Byte) = 16#7F# then
               exit when Natural (Result.Length) = Most;
               Length := Byte_Offset (Bits (46, 14)) + 1;
               Cored := True;
               Result.Append (Piece'(At_Byte, At_Byte + Length - 1));
            else
               exit when Data (At_Byte .. At_Byte + 3) /= [16#64#, 16#58#, 16#20#, 16#25#];
               Length := Byte_Offset (if Bits (42, 1) = 0 then Bits (51, 16) else Bits (55, 20)) + 1;
               if Cored or else Bits (40, 2) > 0 then
                  Result (Result.Last).Last := At_Byte + Length - 1;
               else
                  exit when Natural (Result.Length) = Most;
                  Result.Append (Piece'(At_Byte, At_Byte + Length - 1));
               end if;
            end if;
            --  Padding brings the next frame to a multiple of four bytes.
            At_Byte := At_Byte + Length;
            while At_Byte <= Data'Last and then Data (At_Byte) = 0 loop
               At_Byte := At_Byte + 1;
            end loop;
         end loop;
      end return;
   end Pieces_Of;

   --  The access units of a stream of TrueHD or MLP, no more than Most: the length of each is in its first two bytes.
   --  The first is one with a major sync.
   function Units_Of (Data : Byte_Array; Most : Positive) return Piece_Vectors.Vector is
      At_Byte : Byte_Offset := Data'First;
      Length  : Byte_Offset;
   begin
      return Result : Piece_Vectors.Vector do
         while At_Byte + 8 <= Data'Last and then Natural (Result.Length) < Most loop
            Length := 2 * (Byte_Offset (Data (At_Byte) mod 16) * 256 + Byte_Offset (Data (At_Byte + 1)));
            exit when At_Byte + Length - 1 > Data'Last;
            if not Result.Is_Empty or else Data (At_Byte + 4 .. At_Byte + 6) = [16#F8#, 16#72#, 16#6F#] then
               Result.Append (Piece'(At_Byte, At_Byte + Length - 1));
            end if;
            At_Byte := At_Byte + Length;
         end loop;
      end return;
   end Units_Of;

   --  The containers a stream is wrapped in.
   type Wrapper is (In_Matroska, In_MP4, In_MOV, In_AVI, In_Transport, In_Blu_Ray, In_DVD);

   --  The size of the still picture beside the sound, and the picture.
   Raw_Size : constant := 16;
   Still    : constant Byte_Array := Videolib_Fixtures.JPEG.Picture (Raw_Size, Raw_Size, 0);

   --  The pictures of an MPEG-2 stream, 25 a second, in the order of decoding with the times they are shown at.
   function Scene_Units return Unit_Lists.Vector is
      R : Readers.Reader;
      P : Videolib.Packets.Packet;
      S : Status_Code;
      U : Videolib_Fixtures.MPEG.Unit;
   begin
      return Result : Unit_Lists.Vector do
         Readers.Open_File (R, "fixtures/coded/es_mpeg2.m2v", Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, "the pictures are opened");
         loop
            Readers.Next_Packet (R, P, S);
            exit when S /= Ok;
            U.Data.Clear;
            for B of Videolib.Packets.Payload (P) loop
               U.Data.Append (B);
            end loop;
            U.PTS := Videolib_Fixtures.MPEG.Ticks (Videolib.Packets.Info (P).PTS.Value);
            Result.Append (U);
         end loop;
         Readers.Close (R);
      end return;
   end Scene_Units;

   --  What the lengths of frames are counted at.
   function Clock_Of (Rate : Positive) return Positive is (if Rate = 44_100 then 44_100 else 48_000);

   --  Data's frames as the second track of a file, beside pictures that last as long. Core is the length of a
   --  frame in samples, counted at 48 or 44.1 kHz.
   function Wrapped
     (Data : Byte_Array; Frames : Piece_Vectors.Vector; Core : Positive; Rate, Channels : Positive; Into : Wrapper;
      Codec : Codec_Id)
      return Byte_Array
   is
      subtype Builder is Videolib_Fixtures.Builder;

      --  The length of a picture in containers other than MPEG's in ms.
      Picture : constant := 100;

      Sounds   : constant Natural := Natural (Frames.Length);
      Pictures : constant Positive := Sounds * Core / 48 / Picture + 1;

      function Sound (K : Positive) return Byte_Array is (Data (Frames (K).First .. Frames (K).Last));

      function In_Boxes return Byte_Array is
         package MP4 renames Videolib_Fixtures.MP4;
         Movie  : MP4.Movie_Spec;
         Video  : MP4.Track_Spec;
         Audio  : MP4.Track_Spec;
         Chosen : MP4.Sample;
      begin
         Movie.Brand := "qt  ";
         if Into = In_MP4 then
            Movie.Brand := "isom";
         end if;
         Video.Sample_Entry := MP4.Visual_Entry ("jpeg", Raw_Size, Raw_Size);
         for K in 1 .. Pictures loop
            Chosen.Data := MKV.From (Still);
            Chosen.Duration := Picture;
            Video.Samples.Append (Chosen);
         end loop;
         Audio.Handler := "soun";
         Audio.Number := 2;
         Audio.Timescale := Rate;
         Audio.Sample_Entry := MP4.Sound_Entry ((if Codec /= DTS then "mlpa" elsif Into = In_MP4 then "dtsl"
                                                 else "dtsh"), Channels, 16,
                                                Positive'Min (Rate, 48_000));
         for K in 1 .. Sounds loop
            Chosen.Data := MKV.From (Sound (K));
            Chosen.Duration := Core * (Rate / 48_000);
            Audio.Samples.Append (Chosen);
         end loop;
         Movie.Tracks.Append (Video);
         Movie.Tracks.Append (Audio);
         return Videolib_Fixtures.To_Array (MP4.Build (Movie).File);
      end In_Boxes;

      function In_Clusters return Byte_Array is
         use MKV;
         use Videolib_Fixtures.Matroska_Set;
         Blocks : Builder := UInt (Timestamp_Id, 0);
         Next   : Natural := 0;
      begin
         for K in 0 .. Sounds - 1 loop
            while Next * Picture <= K * Core * 1_000 / Clock_Of (Rate) loop
               Blocks := Blocks & Simple (1, Next * Picture, Raw_Picture (0));
               Next := Next + 1;
            end loop;
            Blocks := Blocks & Simple
                (2, (K * Core * 1_000 + Clock_Of (Rate) / 2) / Clock_Of (Rate), From (Sound (K + 1)));
         end loop;
         return Videolib_Fixtures.To_Array
           (Wrap ("matroska",
                  Basic_Info
                  & Element
                      (Tracks_Id,
                       Element (Track_Entry_Id,
                                UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 1) & UInt (Track_Type_Id, 1)
                                & Str (Codec_Id_Id, "V_UNCOMPRESSED")
                                & Element (Video_Id, UInt (Pixel_Width_Id, Raw_Width)
                                                     & UInt (Pixel_Height_Id, Raw_Height)
                                                     & Bin (Colour_Space_Id, [16#49#, 16#34#, 16#32#, 16#30#])))
                       & Element (Track_Entry_Id,
                                  UInt (Track_Number_Id, 2) & UInt (Track_UID_Id, 2) & UInt (Track_Type_Id, 2)
                                  & Str (Codec_Id_Id, (case Codec is when DTS => "A_DTS", when MLP => "A_MLP",
                                                           when others => "A_TRUEHD"))
                                  & Element (Audio_Id, Float_64 (Sampling_Id, Long_Float (Rate))
                                                       & UInt (Channels_Id, Interfaces.Unsigned_64 (Channels)))))
                  & Element (Cluster_Id, Blocks)));
      end In_Clusters;

      function In_Chunks return Byte_Array is
         package AVI renames Videolib_Fixtures.AVI;
         Chunks : AVI.Chunk_Vectors.Vector;
         Next   : Natural := 0;
      begin
         for K in 0 .. Sounds - 1 loop
            while Next * Picture <= K * Core / 48 loop
               Chunks.Append (AVI.Chunk'(0, MKV.From (Still), True));
               Next := Next + 1;
            end loop;
            Chunks.Append (AVI.Chunk'(1, MKV.From (Sound (K + 1)), True));
         end loop;
         return AVI.Build_Bytes
           ([(Width => Raw_Size, Height => Raw_Size, Rate => 1_000 / Picture, others => <>),
             (Kind => AVI.Audio, Scale => Core, Rate => 48_000, Format_Tag => 16#2001#, Channels => Channels,
              Sample_Rate => Rate, Bits => 16, others => <>)],
            Chunks, (others => <>));
      end In_Chunks;

      function In_Packets return Byte_Array is
         package MPEG renames Videolib_Fixtures.MPEG;
         Units  : Unit_Lists.Vector;
         Scene  : constant Unit_Lists.Vector := Scene_Units;
         One    : MPEG.Unit;
         Passed : Natural := 0;

         --  A second into the clock, so that no time is negative.
         Origin : constant := 90_000;
      begin
         for K in 0 .. Sounds - 1 loop
            while Passed * 3_600 <= K * Core * 90 / 48 loop
               One := Scene (Passed mod Natural (Scene.Length) + 1);
               --  Pictures in the order of decoding, whole groups repeated.
               One.PTS := One.PTS + Origin
                 + MPEG.Ticks (Passed / Natural (Scene.Length) * Natural (Scene.Length) * 3_600);
               One.DTS := MPEG.Ticks (Origin + (Passed - 1) * 3_600);
               Units.Append (One);
               Passed := Passed + 1;
            end loop;
            One := (Source => 2, PTS => MPEG.Ticks (Origin + K * Core * 90 / 48), others => <>);
            One.DTS := One.PTS;
            for B of Sound (K + 1) loop
               One.Data.Append (B);
            end loop;
            Units.Append (One);
            if Codec /= DTS and then Into = In_Blu_Ray and then K mod 38 = 0 then
               --  The AC-3 frames for other decoders, which the reader leaves out.
               One.Source := 3;
               One.Data.Clear;
               One.Data.Append (16#0B#);
               One.Data.Append (16#77#);
               One.Data.Append (16#F8#, 510);
               Units.Append (One);
            end if;
         end loop;
         return
           (case Into is
               when In_DVD   =>
                 MPEG.Packs ([(others => <>),
                              (Stream_Id => 16#BD#, Sub_Id => (if Codec = DTS then 16#88# else 16#B0#), others => <>)],
                             Units),
               when others   =>
                 MPEG.Transport ([(others => <>),
                                  (PID => 16#1100#, Later_PID => 16#1100#,
                                   Kind => (if Codec = DTS then 16#86# else 16#83#), Stream_Id => 16#FD#,
                                   Extension => (if Codec = DTS then 0 else 16#72#), others => <>),
                                  (PID => 16#1100#, Later_PID => 16#1100#, Kind => 16#81#, Stream_Id => 16#FD#,
                                   Extension => 16#76#, others => <>)],
                                 Units, (if Into = In_Blu_Ray then 192 else 188)));
      end In_Packets;
   begin
      return (case Into is
                 when In_Matroska       => In_Clusters,
                 when In_MP4 | In_MOV   => In_Boxes,
                 when In_AVI            => In_Chunks,
                 when others            => In_Packets);
   end Wrapped;

   --  The samples of a bare stream as audiolib reads them.
   procedure Read_Bare (Data : Byte_Array; Result : out Decoded) is
      Raw    : Audiolib.Readers.Reader;
      Buffer : Audiolib.Buffers.Buffer;
      S      : Audiolib.Status_Code;
      use type Audiolib.Status_Code;
   begin
      Result := (others => <>);
      Raw.Open_Memory (Data, S);
      Check (S = Audiolib.Ok, "the bare stream opens: " & S'Image);
      Result.Format := Raw.Description;
      loop
         Raw.Read (Buffer, 4_096, S);
         exit when S /= Audiolib.Ok;
         Append (Result, Buffer, 0);
      end loop;
      Check (S = Audiolib.End_Of_Stream, "the bare stream ends: " & S'Image);
   end Read_Bare;

   --  The published streams must be there (docs/TESTING.md).
   procedure Published is
      use type External.Corpus_Files;
      Missing : constant String :=
        External.Mismatches (External_Path (1 .. External_Path'Last - 1), External.DTS_Files & External.DTS_HD_Files);
   begin
      Check (Missing = "", "the DTS streams are fetched: " & Missing);
      Check (External.Mismatches (MLP_Path (1 .. MLP_Path'Last - 1), External.MLP_Files) = "",
             "the TrueHD and MLP streams are fetched");
   end Published;

   procedure HD_In_Containers (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure One (Name : String; Codec : Codec_Id) is
         File   : Bytes_Access :=
           Load ((if Codec = DTS then External_Path else MLP_Path) & Name);
         Data   : constant Byte_Array := Bare_Stream (File.all);
         Frames : constant Piece_Vectors.Vector :=
           (if Codec = DTS then Pieces_Of (Data, 40) else Units_Of (Data, (if Codec = MLP then 30 else 300)));
         Want   : Decoded;
         Got    : Decoded;
         Track  : Videolib.Tracks.Track_Info;
         Core   : Positive;
      begin
         Read_Bare (Data (Frames.First_Element.First .. Frames.Last_Element.Last), Want);
         Core := Frame_Total (Want) / Natural (Frames.Length)
           * Clock_Of (Positive (Want.Format.Sample_Rate)) / Positive (Want.Format.Sample_Rate);
         for Into in Wrapper loop
            --  MLP is found in Matroska alone, TrueHD never in AVI and QuickTime.
            if Codec = MLP then
               exit when Into > In_Matroska;
            elsif Codec = TrueHD and then Into in In_MOV | In_AVI then
               goto Next_Container;
            end if;
            declare
               Tag : constant String := Name & " " & Into'Image;
            begin
               Decode_File
                 (Wrapped (Data, Frames, Core, Positive (Want.Format.Sample_Rate),
                           Positive (Want.Format.Channels), Into, Codec),
                  Got, Track);
               Check (Ada.Strings.Unbounded.Length (Got.Failure) = 0,
                      Tag & ": " & Ada.Strings.Unbounded.To_String (Got.Failure));
               Check (Track.Codec = Codec and then Track.Audio.Sample_Rate = Natural_64 (Want.Format.Sample_Rate)
                      and then Track.Audio.Channels = Natural (Want.Format.Channels),
                      Tag & ": described as" & Track.Audio.Sample_Rate'Image & " Hz," & Track.Audio.Channels'Image);
               Check (Got.Format.Kind'Image = Want.Format.Kind'Image, Tag & ": " & Got.Format.Kind'Image);
               Check (Got.Worst_Gap <= 1, Tag & ": contiguous within" & Got.Worst_Gap'Image);
               Check (Frame_Total (Got) = Frame_Total (Want)
                      and then (for all C in 1 .. Positive (Want.Format.Channels) =>
                                  Sample_Vectors."=" (Got.Samples (C), Want.Samples (C))),
                      Tag & ": the samples of the stream," & Frame_Total (Got)'Image & Frame_Total (Want)'Image);
            end;
            <<Next_Container>>
         end loop;
         Free (File);
      end One;
   begin
      Published;
      --  Without DTS-HD a stream that has no core cannot be decoded.
      for F of External.DTS_Files
        when Build_Options.Patented or else F.Name.all /= "xll_51_24_48_none.dtshd"
      loop
         One (F.Name.all, DTS);
      end loop;
      for F of External.DTS_HD_Files loop
         One (F.Name.all, DTS);
      end loop;
      if Build_Options.Patented then
         One (TrueHD_File, TrueHD);
      end if;
      One (MLP_File, MLP);
   end HD_In_Containers;

   procedure HD_Seeks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure One (Name : String; Codec : Codec_Id) is
         File   : Bytes_Access := Load (Name);
         Frames : constant Piece_Vectors.Vector :=
           (if Codec = DTS then Pieces_Of (File.all, 190) else Units_Of (File.all, 190 * 512 / 40));
         Want   : Decoded;
         Rate   : Positive;
      begin
         Read_Bare (File (Frames.First_Element.First .. Frames.Last_Element.Last), Want);
         Rate := Positive (Want.Format.Sample_Rate);
         for Into in Wrapper loop
            for Mode in PB.Execution_Mode loop
               exit when (Codec = TrueHD and then Into in In_MOV | In_AVI)
                 or else (Codec = MLP and then Into > In_Matroska);
               declare
                  Data   : constant Byte_Array :=
                    Wrapped (File.all, Frames, (if Codec = DTS then 512 else 40), Rate, Positive (Want.Format.Channels),
                             Into, Codec);
                  S      : PB.Session;
                  C      : aliased PB.Manual_Clock;
                  F      : Videolib.Frames.Frame;
                  Buffer : Audiolib.Buffers.Buffer;
                  Start  : Tick := 0;
                  G      : Generation_Number := 0;
                  Status : Status_Code;
                  Track  : Videolib.Tracks.Track_Info;
               begin
                  PB.Open_Memory (S, Data, Status, (PB.Default_Options with delta Mode => Mode, Audio => 2),
                                  Time => C'Unchecked_Access);
                  Check_Status (Status, Ok, Into'Image & ": open");
                  Track := Audio_Track_Of (PB.Media (S));
                  Check (Track.Codec = Codec, Into'Image & ": " & Track.Codec'Image);
                  PB.Play (S, Status);
                  Check_Status (Status, Ok, Into'Image & ": play");
                  for Goal in Natural range 1 .. 3 loop
                     declare
                        Tag    : constant String := Into'Image & " " & Mode'Image & Goal'Image;
                        Target : constant Tick := Tick (Goal * 500 + 40) * Ms;
                        Shown  : Tick;
                        Here   : Integer;

                        function Same (First : Integer) return Boolean is
                          (First >= 0 and then First + Buffer.Frames <= Frame_Total (Want)
                           and then (for all N in 0 .. Buffer.Frames - 1 =>
                                       (for all Ch in 1 .. Positive (Want.Format.Channels) =>
                                          Buffer.Normalised_Sample (Audiolib.Channel_Index (Ch), N)
                                          = Want.Samples (Ch).Element (First + N))));
                     begin
                        PB.Seek (S, Target, Readers.Exact_At_Or_After, F, Status);
                        Check_Status (Status, Ok, Tag & ": seek");
                        Shown := Videolib.Seeking.Frame_Time (F).Value;
                        for Tries in 1 .. 2_000 loop
                           PB.Next_Audio_Samples (S, Buffer, Start, G, Status);
                           exit when Status /= Would_Block;
                           Wait_Worker (S);
                           PB.Poll (S, F, Status);
                           C.Advance (Ms);
                        end loop;
                        Check_Status (Status, Ok, Tag & ": samples");
                        Check (abs (Start - Shown) <= 12 * Ms,
                               Tag & ": the samples start at" & Start'Image & ", the frame at" & Shown'Image);
                        Here := Integer ((Long_Long_Integer (Start) * Long_Long_Integer (Rate) + 500_000_000)
                                         / 1_000_000_000);
                        --  Matroska counts milliseconds.
                        Check (Buffer.Frames > 0
                               and then (for some Offset in -Rate / 1_000 - 1 .. Rate / 1_000 + 1 =>
                                           Same (Here + Offset)),
                               Tag & ": the samples are those at their time");
                     end;
                  end loop;
                  PB.Close (S);
               end;
            end loop;
         end loop;
         Free (File);
      end One;
   begin
      Published;
      One (External_Path & External.DTS_HD_Files (External.DTS_HD_Files'First).Name.all, DTS);
      if Build_Options.Patented then
         One (MLP_Path & TrueHD_File, TrueHD);
      else
         One (MLP_Path & MLP_File, MLP);
      end if;
   end HD_Seeks;

   ------------------------------------------------------------------------------------------------------------
   --  M22-04

   procedure Refusals (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Video : constant Videolib.Tracks.Track_Info :=
        (Videolib.Tracks.Track_Info'(others => <>) with delta Id => 1, Kind => Videolib.Tracks.Video_Track,
         Codec => VP8, Codec_Tag => Ada.Strings.Unbounded.To_Unbounded_String ("V_VP8"));

      function Audio_Of (Tag : String; Codec : Codec_Id) return Videolib.Tracks.Track_Info is
        ((Videolib.Tracks.Track_Info'(others => <>) with delta Id => 2, Kind => Videolib.Tracks.Audio_Track,
          Codec => Codec, Codec_Tag => Ada.Strings.Unbounded.To_Unbounded_String (Tag),
          Audio => (Rate_Known => True, Sample_Rate => 48_000, Channels_Known => True, Channels => 2,
                    others => <>)));

      D      : Videolib.Audio.Audio_Decoder;
      Status : Status_Code;
   begin
      Check (Videolib.Audio.Decodable (Video) = Invalid_Argument, "a video track is not audio");
      D.Configure (Video, Status);
      Check_Status (Status, Invalid_Argument, "configure with a video track");
      Check (not D.Is_Configured, "not configured");
      Check (Videolib.Audio.Decodable (Audio_Of ("A_REAL/COOK", Other_Audio)) = Unsupported_Codec,
             "an unknown CodecID is refused");
      Check (Videolib.Audio.Decodable (Audio_Of ("mp4a", Other_Audio)) = Unsupported_Codec,
             "another codec in mp4a is refused");
      --  MPEG audio needs no configuration, whatever its container calls it.
      Check (Videolib.Audio.Decodable (Audio_Of ("A_MPEG/L3", MP3)) = Ok
             and then Videolib.Audio.Decodable (Audio_Of ("A_MPEG/L2", MP2)) = Ok
             and then Videolib.Audio.Decodable (Audio_Of ("A_MPEG/L1", MP1)) = Ok
             and then Videolib.Audio.Decodable (Audio_Of ("mp4a", MP3)) = Ok
             and then Videolib.Audio.Decodable (Audio_Of (".mp3", MP3)) = Ok
             and then Videolib.Audio.Decodable (Audio_Of (".mp2", MP2)) = Ok
             and then Videolib.Audio.Decodable
               (Audio_Of ("ms" & Character'Val (0) & Character'Val (16#55#), MP3)) = Ok
             and then Videolib.Audio.Decodable (Audio_Of ("ms?U", MP3)) = Ok, "MPEG audio");
      --  In AVI its chunks are pieces of a stream.
      declare
         AVI_Track : Videolib.Tracks.Track_Info := Audio_Of ("wFormatTag 0x0055", MP3);
         --  WAVE_FORMAT_MPEGLAYER3, 2 channels, 48 kHz, 16000 bytes per second, block alignment 1, 0 bits.
         Format    : constant Byte_Array (1 .. 18) :=
           [16#55#, 0, 2, 0, 16#80#, 16#BB#, 0, 0, 16#80#, 16#3E#, 0, 0, 1, 0, 0, 0, 0, 0];
      begin
         for B of Format loop
            AVI_Track.Codec_Private.Append (B);
         end loop;
         Check (Videolib.Audio.Decodable (AVI_Track) = Ok, "MP3 in AVI");
         --  Voxware MetaSound is not decoded.
         AVI_Track.Codec_Private.Replace_Element (0, 16#75#);
         Check (Videolib.Audio.Decodable (AVI_Track) = Unsupported_Codec, "an unknown format tag is refused");
      end;
      if Build_Options.Patented then
         --  AAC needs its configuration, which says the profile.
         Check (Videolib.Audio.Decodable (Audio_Of ("A_AAC", AAC)) = Malformed, "A_AAC without a configuration");
         Check (Videolib.Audio.Decodable (Audio_Of ("mp4a", AAC)) = Malformed, "mp4a without an esds");
         declare
            --  Version and flags; ES descriptor with a dependency, a URL of 1 byte and an OCR stream; decoder
            --  configuration (MPEG-4 audio); AudioSpecificConfig: AAC-LC, 44.1 kHz, stereo.
            Esds : constant Byte_Array (1 .. 35) :=
              [0, 0, 0, 0, 3, 16#80#, 28, 0, 1, 16#E0#, 0, 2, 1, 16#61#, 0, 3, 4, 17, 16#40#, 16#15#, 0, 0, 0, 0, 0, 0,
               0, 0, 0, 0, 0, 5, 2, 16#12#, 16#10#];

            function With_Esds (Data : Byte_Array) return Videolib.Tracks.Track_Info is
            begin
               return Result : Videolib.Tracks.Track_Info := Audio_Of ("mp4a", AAC) do
                  for B of Data loop
                     Result.Codec_Private.Append (B);
                  end loop;
               end return;
            end With_Esds;

            Changed : Byte_Array := Esds;
         begin
            Check (Videolib.Audio.Decodable (With_Esds (Esds)) = Ok, "an esds with every optional field");
            for Last in Esds'First - 1 .. Esds'Last - 1 loop
               Check (Videolib.Audio.Decodable (With_Esds (Esds (Esds'First .. Last))) = Malformed,
                      "an esds cut after" & Last'Image);
            end loop;
            Changed (Changed'Last - 1) := 16#0A#;  --  object type 1, AAC Main
            Check (Videolib.Audio.Decodable (With_Esds (Changed)) = Ok, "AAC Main");
            Changed (Changed'Last - 1) := 16#22#;  --  object type 4, AAC LTP
            Check (Videolib.Audio.Decodable (With_Esds (Changed)) = Ok, "AAC LTP");
            Changed (Changed'Last - 1) := 16#1A#;  --  object type 3, AAC SSR
            Check (Videolib.Audio.Decodable (With_Esds (Changed)) = Ok, "AAC SSR");
            Changed (Changed'Last - 1) := 16#32#;  --  object type 6, AAC Scalable
            Check (Videolib.Audio.Decodable (With_Esds (Changed)) in Unsupported_Codec | Unsupported_Profile
                                                                     | Unsupported_Feature, "AAC Scalable is refused");
         end;
         Check (Videolib.Audio.Decodable (Audio_Of ("Opus", Opus)) = Malformed, "Opus in MP4 without a dOps");
         --  An Opus track without its identification header is damaged.
         Check (Videolib.Audio.Decodable (Audio_Of ("A_OPUS", Opus)) = Malformed, "A_OPUS without OpusHead");
      else
         for Codec in Codec_Id range PCM_Audio .. Other_Audio loop
            Check (not Caps.Is_Patented_Format (Codec)
                   or else Videolib.Audio.Decodable (Audio_Of ("", Codec)) = Unsupported_Codec,
                   Codec'Image & " is refused");
         end loop;
      end if;
      Check (Videolib.Audio.Decodable (Audio_Of ("A_ALAC", ALAC)) = Malformed, "ALAC without its cookie");
      Check (Videolib.Audio.Decodable (Audio_Of ("alac", ALAC)) = Malformed, "ALAC in MP4 without its cookie");
      --  AC-3 needs no configuration when the container gives the rate and the channels.
      Check (Videolib.Audio.Decodable (Audio_Of ("A_AC3", AC3)) = Ok, "A_AC3 without a configuration");
      Check (Videolib.Audio.Decodable (Audio_Of ("ec-3", EAC3)) = Ok, "ec-3 without a dec3");
      Check (Videolib.Audio.Decodable (Audio_Of ("A_DTS", DTS)) = Ok, "A_DTS without a first frame");
      Check (Videolib.Audio.Decodable (Audio_Of ("A_DTS/LOSSLESS", DTS)) = Ok, "DTS-HD without a first frame");
      Check (Videolib.Audio.Decodable (Audio_Of ("dtsh", DTS)) = Ok and then
             Videolib.Audio.Decodable (Audio_Of ("mp4a", DTS)) = Ok, "DTS in MP4 without a first frame");
      Check (Videolib.Audio.Decodable (Audio_Of ("dtse", DTS)) = Ok
             and then Videolib.Audio.Decodable (Audio_Of ("A_DTS/EXPRESS", DTS)) = Ok,
             "DTS Express without a first frame");
      Check (Videolib.Audio.Decodable (Audio_Of ("", Other_Audio)) = Unsupported_Codec, "no identifier");
      Check (Videolib.Audio.Identifier (Audio_Of ("wFormatTag 1", PCM_Audio)) = "A_MS/ACM", "AVI identifier");
      Check (Videolib.Audio.Identifier (Audio_Of ("raw ", PCM_Audio)) = "raw ", "a four-character code keeps spaces");
      --  The first frame, and not the sample entry, says how many channels DTS in MP4 has.
      declare
         Data   : Bytes_Access := Load (Path ("mp4_mjpeg_dts_51.mp4"));
         R      : Videolib.Readers.Reader;
         Seen   : Natural := 0;
      begin
         for P in Data'First .. Data'Last - 21 loop
            if Data (P .. P + 3) = [16#6D#, 16#70#, 16#34#, 16#61#] and then Data (P + 21) = 6 then
               Data (P + 21) := 2;
               Seen := Seen + 1;
            end if;
         end loop;
         Check (Seen = 1, "one sound entry changed");
         Videolib.Readers.Open_Memory
           (R, Data.all, (Videolib.Readers.Default_Options with delta Include_Audio => True),
            Videolib.Limits.Default_Limits,
            Status);
         Check_Status (Status, Ok, "an MP4 file whose DTS entry says two channels");
         for T of Videolib.Readers.Inspect (R).Tracks loop
            if T.Kind = Videolib.Tracks.Audio_Track then
               Seen := Seen + 1;
               D.Configure (T, Status);
               Check_Status (Status, Ok, "its DTS track");
               Check (T.Codec = DTS and then D.Description.Channels = 6, "the channels of the first frame");
            end if;
         end loop;
         Check (Seen = 2, "one sound track");
         Free (Data);
      end;
      --  The capability table advertises exactly the bindings the samples verify, and Layer_One, and the feature.
      for Kind in Container_Kind loop
         for Codec in Codec_Id range PCM_Audio .. Other_Audio loop
            Check ((Caps.Binding_Support (Kind, Codec) = Caps.Verified)
                   = ((Build_Options.Patented or else not Caps.Is_Patented_Format (Codec))
                      and then ((for some Item of Audio.Cases =>
                         Kind_Of (Item.Box) = Kind and then Codec_Of (Item.Audio) = Codec)
                      or else (Kind in Matroska | MPEG_TS | MPEG_PS and then Codec = MP1)
                      --  Made of a published stream in HD_In_Containers.
                      or else (Kind = MPEG_PS and then Codec in AAC | TrueHD)
                      --  Published files, in Windows_Sound.
                      or else (Kind = ASF and then Codec in WMA_Pro | WMA_Lossless | WMA_Voice)
                      --  In Test_MXF.
                      or else (Kind = MXF and then Codec = PCM_Audio))),
                   Kind'Image & "/" & Codec'Image & ": advertised exactly when a sample verifies it");
         end loop;
      end loop;
      Check (Caps.Feature_Support (Caps.Audio_Decoding) = Caps.Verified, "audio decoding verified");
   end Refusals;

   --  M32-03
   procedure Channel_Outputs (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Desc.Position_Array;
      use type Desc.Sample_Kind;
      use type Desc.Description;

      --  The gains of Recommendation ITU-R BS.775-4, Annex 4, Table 2, of a channel in the left and the right one.
      type Pair is array (1 .. 2) of Long_Float;
      Half_Power : constant Long_Float := Sqrt (0.5);
      function Published (Position : Desc.Speaker_Position) return Pair is
        (case Position is
            when Desc.Front_Left => [1.0, 0.0],
            when Desc.Front_Right => [0.0, 1.0],
            when Desc.Front_Center => [Half_Power, Half_Power],
            when Desc.Side_Left | Desc.Back_Left => [Half_Power, 0.0],
            when Desc.Side_Right | Desc.Back_Right => [0.0, Half_Power],
            when Desc.Low_Frequency => [0.0, 0.0],
            when others => raise Constraint_Error with Position'Image);

      Surround, Plain : Natural := 0;

      procedure One (Item : Audio.Case_Info) is
         Name   : constant String := Item.Name.all;
         Data   : constant Bytes_Access := Load (Path (Name));
         Track  : Videolib.Tracks.Track_Info;
         Coded, Sorted, Stereo, Mono : Decoded;
         --  Half a unit of the integers a mix is rounded to, or the accuracy of floats.
         Near   : Long_Float;
         Want   : Long_Float;
         Loudest : constant Long_Float := 1.0 + 2.0 * Half_Power;
      begin
         Decode_File (Data.all, Coded, Track);
         Decode_File (Data.all, Sorted, Track, Videolib.Audio.Mask_Order);
         Decode_File (Data.all, Stereo, Track, Videolib.Audio.Stereo_Mix);
         Decode_File (Data.all, Mono, Track, Videolib.Audio.Mono_Mix);
         for D of Decoded_List'[Coded, Sorted, Stereo, Mono] loop
            Check (Ada.Strings.Unbounded.Length (D.Failure) = 0,
                   Name & ": " & Ada.Strings.Unbounded.To_String (D.Failure));
            Check (D.First = Coded.First and then Frame_Total (D) = Frame_Total (Coded), Name & ": the same time");
         end loop;
         Near := (if Coded.Format.Kind = Desc.Integer_Samples then 0.501 / 2.0 ** (Coded.Format.Bits_Per_Sample - 1)
                  else 1.0E-12);
         --  Every channel in the order of a channel mask.
         Check (Coded.Format.Channels /= 6
                or else (for all K in 1 .. 6 => Coded.Format.Positions (K) /= Desc.Unassigned),
                Name & ": its loudspeakers are known");
         Check (Sorted.Format.Channels = Coded.Format.Channels, Name & ": all channels");
         for K in 1 .. Coded.Format.Channels loop
            declare
               C : constant Positive := Mask_Order (Coded.Format, K);
            begin
               Check (Sorted.Format.Positions (K) = Coded.Format.Positions (C),
                      Name & ": the position of channel" & K'Image);
               Check (Sample_Vectors."=" (Sorted.Samples (K), Coded.Samples (C)),
                      Name & ": the samples of channel" & K'Image);
            end;
         end loop;
         if Coded.Format.Channels = 6 then
            Surround := Surround + 1;
            Check (Stereo.Format.Channels = 2 and then Stereo.Format.Positions = Desc.Default_Positions (2)
                   and then Mono.Format.Channels = 1 and then Mono.Format.Positions = Desc.Default_Positions (1),
                   Name & ": the mixes' channels");
            for N in 0 .. Frame_Total (Coded) - 1 loop
               declare
                  Sums : Pair := [0.0, 0.0];
               begin
                  for C in 1 .. 6 loop
                     for Side in Pair'Range loop
                        Sums (Side) := Sums (Side)
                          + Published (Coded.Format.Positions (C)) (Side) * Coded.Samples (C).Element (N);
                     end loop;
                  end loop;
                  for Side in Pair'Range loop
                     Check (abs (Stereo.Samples (Side).Element (N) - Sums (Side) / Loudest) <= Near,
                            Name & ": stereo sample" & N'Image);
                  end loop;
                  --  The sum of the gains of the mono mix is 0.7071 times those of both sides.
                  Want := (Sums (1) + Sums (2)) / (2.0 * Loudest);
                  Check (abs (Mono.Samples (1).Element (N) - Want) <= Near, Name & ": mono sample" & N'Image);
               end;
            end loop;
         elsif Coded.Format.Channels <= 2 then
            Plain := Plain + 1;
            Check (Stereo.Format = Coded.Format, Name & ": stereo and mono stay as they are");
            for C in 1 .. Coded.Format.Channels loop
               Check (Sample_Vectors."=" (Stereo.Samples (C), Coded.Samples (C)), Name & ": unchanged samples");
            end loop;
         end if;
      end One;

      D : Videolib.Audio.Audio_Decoder;
      use type Videolib.Audio.Channel_Output;
   begin
      Check (D.Output = Videolib.Audio.As_Coded, "all channels unless asked");
      for Item of Audio.Cases when Here (Item) loop
         if Item.Channels = 6 or else (Item.Channels <= 2 and then Plain < 4) then
            One (Item);
         end if;
      end loop;
      Check (Surround >= (if Build_Options.Patented then 12 else 10) and then Plain = 4,
             "samples with six channels:" & Surround'Image);
   end Channel_Outputs;

   --  M22-02: a file whose sound cannot be decoded plays its pictures; one whose pictures cannot be decoded is refused.
   procedure Sound_Without_Decoder (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data   : Byte_Array := Videolib_Fixtures.To_Array (Videolib_Fixtures.Matroska_Set.WebM_VP8_Opus.File);
      Status : Status_Code;
      Seen   : Natural := 0;
   begin
      for Mode in PB.Execution_Mode loop
         declare
            S : PB.Session;
            C : aliased PB.Manual_Clock;
            F : Videolib.Frames.Frame;
         begin
            PB.Open_Memory (S, Data, Status, (PB.Default_Options with delta Mode => Mode), Time => C'Unchecked_Access);
            Check_Status (Status, Ok, Mode'Image & ": VP8 with Opus opens");
            PB.Play (S, Status);
            Check_Status (Status, Ok, Mode'Image & ": and plays");
            Seen := 0;
            for Tries in 1 .. 5_000 loop
               PB.Poll (S, F, Status);
               exit when Status not in Ok | Would_Block;
               if Status = Ok then
                  Seen := Seen + 1;
               else
                  C.Advance (Ms);
                  delay 0.000_1;
               end if;
            end loop;
            Check_Status (Status, End_Of_Stream, Mode'Image & ": to its end");
            Check (Seen > 0, Mode'Image & ": with pictures");
            PB.Close (S);
         end;
      end loop;

      if Build_Options.Patented then
         return;
      end if;
      --  The same file, its pictures said to be VP9.
      Seen := 0;
      for P in Data'First .. Data'Last - 4 loop
         if Data (P .. P + 4) = [16#56#, 16#5F#, 16#56#, 16#50#, 16#38#] then
            Data (P + 4) := 16#39#;
            Seen := Seen + 1;
         end if;
      end loop;
      Check (Seen = 1, "one CodecID changed");
      declare
         S : PB.Session;
      begin
         PB.Open_Memory (S, Data, Status);
         Check_Status (Status, Unsupported_Codec, "VP9 is refused");
      end;
   end Sound_Without_Decoder;

   --  M32-03: a session gives the channels its options ask for.
   procedure Session_Outputs (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data  : Bytes_Access := Load (Path ("mov_raw_pcm_s16le_51.mov"));
      Track : Videolib.Tracks.Track_Info;
   begin
      for Output in Videolib.Audio.Channel_Output loop
         declare
            Ref    : Decoded;
            S      : PB.Session;
            C      : aliased PB.Manual_Clock;
            F      : Videolib.Frames.Frame;
            Buffer : Audiolib.Buffers.Buffer;
            Start  : Tick := 0;
            G      : Generation_Number := 0;
            Status : Status_Code;
            Name   : constant String := Output'Image;

            --  The next samples are those of the reader path at their time.
            procedure Compare (Place : String) is
               First : Natural;
            begin
               for Tries in 1 .. 2_000 loop
                  PB.Next_Audio_Samples (S, Buffer, Start, G, Status);
                  exit when Status /= Would_Block;
                  PB.Poll (S, F, Status);
                  C.Advance (Ms);
               end loop;
               Check_Status (Status, Ok, Name & Place);
               Check (PB.Audio_Format (S).Channels = Ref.Format.Channels and then Buffer.Channels = Ref.Format.Channels
                      and then Desc."=" (PB.Audio_Format (S).Positions, Ref.Format.Positions),
                      Name & Place & ": the channels");
               First := Natural ((Start * 48 + 500_000) / 1_000_000);
               Check ((for all K in 1 .. Buffer.Channels =>
                         (for all N in 0 .. Buffer.Frames - 1 =>
                            Buffer.Normalised_Sample (K, N) = Ref.Samples (K).Element (First + N))),
                      Name & Place & ": the samples");
            end Compare;
         begin
            Decode_File (Data.all, Ref, Track, Output);
            Check (Ref.Format.Channels = (case Output is when Videolib.Audio.Stereo_Mix => 2,
                                             when Videolib.Audio.Mono_Mix => 1, when others => 6), Name);
            PB.Open_Memory (S, Data.all, Status,
                            (PB.Default_Options with delta Audio => Track.Id, Audio_Output => Output),
                            Time => C'Unchecked_Access);
            Check_Status (Status, Ok, Name & ": open");
            PB.Play (S, Status);
            Check_Status (Status, Ok, Name & ": play");
            for Goal in 0 .. 1 loop
               PB.Seek (S, Tick (Goal) * 100 * Ms, Readers.Exact_At_Or_After, F, Status);
               Check_Status (Status, Ok, Name & ": seek");
               Compare (" at" & Goal'Image & "00 ms");
            end loop;
            PB.Close (S);
         end;
      end loop;
      Free (Data);
   end Session_Outputs;

   --  M32-03
   procedure Channel_Layouts (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package Layouts renames Videolib.Internal.Speaker_Layouts;
      use Audiolib.Descriptions;
      Got   : Position_Array;
      Known : Boolean;

      type Reader_Kind is (QuickTime, ISO);

      procedure Read (Kind : Reader_Kind; Data : Byte_Array; Channels : Natural) is
      begin
         if Kind = QuickTime then
            Layouts.Read_QuickTime (Data, Channels, Got, Known);
         else
            Layouts.Read_ISO (Data, Channels, Got, Known);
         end if;
      end Read;

      --  Data describes Want; cut anywhere, or for another number of channels, it describes nothing.
      procedure Good
        (Kind : Reader_Kind; Box : Byte_Array; Channels : Positive; Want : Position_Array; Name : String)
      is
         Data : constant Byte_Array (0 .. Box'Length - 1) := Box;
      begin
         Read (Kind, Data, Channels);
         Check (Known and then Got = Want, Name);
         for Length in 0 .. Byte_Offset (Data'Length) - 1 loop
            Read (Kind, Data (0 .. Length - 1), Channels);
            Check (not Known and then Got = [Got'Range => Unassigned], Name & ": cut to" & Length'Image);
         end loop;
         Read (Kind, Data, Channels + 1);
         Check (not Known or else Channels = 1, Name & ": one channel more");
         Read (Kind, Data, 0);
         Check (not Known, Name & ": no channel");
      end Good;

      procedure Bad (Kind : Reader_Kind; Data : Byte_Array; Channels : Positive; Name : String) is
      begin
         Read (Kind, Data, Channels);
         Check (not Known and then Got = [Got'Range => Unassigned], Name);
      end Bad;

      Zeros : constant Byte_Array (1 .. 16) := [others => 0];

      --  A layout atom with a tag and a bitmap.
      function Atom (Tag, Channels : Natural; Bitmap : Natural := 0; Count : Natural := 0) return Byte_Array is
        ([0, 0, 0, 0, 0, Byte (Tag), 0, Byte (Channels), 0, 0, Byte (Bitmap / 256), Byte (Bitmap mod 256), 0, 0, 0,
          Byte (Count)]);
      function Label (Value : Natural) return Byte_Array is ([0, 0, Byte (Value / 256), Byte (Value mod 256)] & Zeros);

      L  : Speaker_Position renames Front_Left;
      R  : Speaker_Position renames Front_Right;
      C  : Speaker_Position renames Front_Center;
      SL : Speaker_Position renames Side_Left;
      SR : Speaker_Position renames Side_Right;
      BL : Speaker_Position renames Back_Left;
      BR : Speaker_Position renames Back_Right;
      LF : Speaker_Position renames Low_Frequency;
      None : Speaker_Position renames Unassigned;
   begin
      Good (QuickTime, Atom (121, 6), 6, [L, R, C, LF, BL, BR, others => None], "MPEG 5.1 A");
      Good (QuickTime, Atom (124, 6), 6, [C, L, R, BL, BR, LF, others => None], "MPEG 5.1 D");
      Good (QuickTime, Atom (128, 8), 8, [L, R, C, LF, SL, SR, BL, BR, others => None], "MPEG 7.1 C");
      Good (QuickTime, Atom (1, 0, Bitmap => 16#63F#), 8, [L, R, C, LF, BL, BR, SL, SR, others => None], "a bitmap");
      Good (QuickTime, Atom (0, 0, Count => 4) & Label (2) & Label (1) & Label (35) & Label (37), 4,
            [R, L, Front_Wide_Left, Low_Frequency_2, others => None], "labels");
      Good (QuickTime, Atom (0, 0, Count => 4) & Label (5) & Label (6) & Label (33) & Label (34), 4,
            [SL, SR, BL, BR, others => None], "surround labels with others behind them");
      Good (QuickTime, Atom (0, 0, Count => 2) & Label (5) & Label (6), 2, [BL, BR, others => None], "surround labels");
      Bad (QuickTime, Atom (147, 6), 6, "an unknown tag");
      Bad (QuickTime, Atom (1, 0, Bitmap => 3), 3, "a bitmap of too few channels");
      Bad (QuickTime, Atom (0, 0, Count => 3) & Label (1) & Label (2) & Label (3), 2, "labels of other channels");

      Good (ISO, [0, 0, 0, 0, 1, 6] & Zeros (1 .. 8), 6, [C, L, R, BL, BR, LF, others => None], "configuration 6");
      Good (ISO, [0, 0, 0, 0, 1, 12] & Zeros (1 .. 7) & [1 => 2#1000_0001#], 6,
            [L, R, SL, SR, BL, BR, others => None], "configuration 12 without centre and low frequencies");
      Good (ISO, [0, 0, 0, 0, 1, 0, 0, 1, 126, 0, 30, 0, 3, 11, 26, 30], 7,
            [L, R, None, LF, Surround_Direct_Left, Low_Frequency_2, Top_Side_Left, others => None],
            "a loudspeaker for each channel");
      Good (ISO, [1, 0, 0, 0, 16#10#, 6, 6, 0], 6, [C, L, R, BL, BR, LF, others => None], "version 1");
      Good (ISO, [1, 0, 0, 0, 16#10#, 5, 6, 1] & Zeros (1 .. 7) & [1 => 2#10_0000#], 5,
            [C, L, R, BL, BR, others => None], "version 1 with a channel left out");
      Good (ISO, [1, 0, 0, 0, 16#10#, 2, 0, 2, 1, 0], 2, [R, L, others => None], "version 1, each channel");
      Bad (ISO, [2, 0, 0, 0, 16#10#, 6, 6, 0], 6, "version 2");
      Bad (ISO, [0, 0, 0, 0, 2, 6] & Zeros (1 .. 8), 6, "objects");
      Bad (ISO, [0, 0, 0, 0, 1, 99] & Zeros (1 .. 8), 6, "an unknown configuration");
      Bad (ISO, [1, 0, 0, 0, 16#10#, 6, 6, 2], 6, "another order");
      for Index in 1 .. 14 loop
         declare
            Total : constant array (1 .. 14) of Natural := [1, 2, 3, 4, 5, 6, 8, 0, 3, 4, 7, 8, 24, 8];
         begin
            Read (ISO, [1, 0, 0, 0, 16#10#, Byte (Natural'Max (Total (Index), 1)), Byte (Index), 0], Total (Index));
            Check (Known = (Total (Index) > 0), "configuration" & Index'Image);
            Check ((for all K in 1 .. Total (Index) => Got (K) /= Unassigned
                      and then (for all M in 1 .. K - 1 => Got (M) /= Got (K))),
                   "a loudspeaker of its own for each channel of configuration" & Index'Image);
         end;
      end loop;
      for Tag in 100 .. 150 loop
         for Channels in 1 .. 21 loop
            Read (QuickTime, Atom (Tag, Channels), Channels);
            Check (not Known or else (for all K in 1 .. Channels => Got (K) /= Unassigned
                                        and then (Tag = 145 or else (for all M in 1 .. K - 1 => Got (M) /= Got (K)))),
                   "tag" & Tag'Image);
         end loop;
      end loop;
   end Channel_Layouts;

   --  M29-02: the sound of files of Pro, Lossless and Voice beside pictures in a new file: the same samples.
   procedure Windows_Sound (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package External renames Videolib_Fixtures.External;
      package FA renames Videolib_Fixtures.ASF;
      Place : constant String := "fixtures/external/" & External.Windows_Directory & "/";

      --  The media objects of a track of a file, given to the stream Source.
      procedure Take_Objects
        (Data    : Byte_Array;
         Kind    : Videolib.Tracks.Track_Kind;
         Source  : Positive;
         Track   : out Videolib.Tracks.Track_Info;
         Objects : in out FA.Object_Vectors.Vector)
      is
         R     : Readers.Reader;
         P     : Videolib.Packets.Packet;
         S     : Status_Code;
         Found : Boolean := False;
      begin
         Readers.Open_Memory
           (R, Data, (Readers.Default_Options with delta Include_Audio => True, Require_Video => False), Defaults, S);
         Check_Status (S, Ok, "the source opens");
         for X of Readers.Inspect (R).Tracks loop
            if X.Kind = Kind then
               Track := X;
               Found := True;
            end if;
         end loop;
         Check (Found, "the source has the track");
         while S = Ok loop
            Readers.Next_Packet (R, P, S);
            if S = Ok and then Videolib.Packets.Info (P).Track = Track.Id then
               Objects.Append
                 (FA.Media_Object'(Source => Source,
                                   Time   => Natural (Videolib.Packets.Info (P).DTS.Value),
                                   Key    => Videolib.Packets.Info (P).Keyframe,
                                   Data   => Videolib_Fixtures.AVI.From (Videolib.Packets.Payload (P)).Data));
            end if;
         end loop;
         Check_Status (S, End_Of_Stream, "the source is read to its end");
      end Take_Objects;

      procedure One (Name : String; Codec : Codec_Id; Channels, Rate, Frames : Positive) is
         Whole    : constant Byte_Array := Load (Place & Name).all;
         Pictures : FA.Object_Vectors.Vector;
         Sound    : FA.Object_Vectors.Vector;
         Both     : FA.Object_Vectors.Vector;
         Seen     : Videolib.Tracks.Track_Info;
         Heard    : Videolib.Tracks.Track_Info;
         Alone    : Decoded;
         Beside   : Decoded;
         Next     : Positive := 1;
         Format   : Videolib_Fixtures.Byte_Vectors.Vector;
      begin
         Decode_File (Whole, Alone, Heard, Alone => True);
         Check (Ada.Strings.Unbounded.Length (Alone.Failure) = 0,
                Name & ": " & Ada.Strings.Unbounded.To_String (Alone.Failure));
         Check (Heard.Codec = Codec, Name & ": " & Codec_Image (Heard.Codec));
         Check (Alone.Format.Channels = Channels and then Alone.Format.Sample_Rate = Rate,
                Name & ":" & Alone.Format.Channels'Image & " channels," & Alone.Format.Sample_Rate'Image & " Hz");
         Check (Alone.Samples (1).Last_Index = Frames - 1, Name & ":" & Alone.Samples (1).Length'Image & " frames");
         Take_Objects (Load ("fixtures/coded/wmv1.wmv").all, Videolib.Tracks.Video_Track, 1, Seen, Pictures);
         Take_Objects (Whole, Videolib.Tracks.Audio_Track, 2, Heard, Sound);
         for B of Heard.Codec_Private loop
            Format.Append (B);
         end loop;
         for Item of Sound loop
            while Next <= Pictures.Last_Index and then Pictures (Next).Time <= Item.Time loop
               Both.Append (Pictures (Next));
               Next := Next + 1;
            end loop;
            Both.Append (Item);
         end loop;
         Decode_File
           (FA.Build
              ([(Number => 1, others => <>),
                (Number => 2, Kind => FA.Sound, Setup => Format, others => <>)], Both),
            Beside, Heard);
         Check (Ada.Strings.Unbounded.Length (Beside.Failure) = 0,
                Name & " beside pictures: " & Ada.Strings.Unbounded.To_String (Beside.Failure));
         Check (Heard.Codec = Codec and then Beside.Packets = Alone.Packets, Name & " beside pictures: its packets");
         for C in 1 .. Channels loop
            Check (Sample_Vectors."=" (Beside.Samples (C), Alone.Samples (C)),
                   Name & " beside pictures: samples of channel" & C'Image);
         end loop;
      end One;
   begin
      One (External.Windows_Pro_Files (1).Name.all, WMA_Pro, 6, 48_000, 208_896);
      One (External.Windows_Lossless_Files (1).Name.all, WMA_Lossless, 2, 44_100, 10_143);
      One (External.Windows_Voice_Files (1).Name.all, WMA_Voice, 1, 8_000, 132_007);
   end Windows_Sound;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Samples_Decode'Access,
                        "M22-01 independent samples of each audio binding decode to their oracles on the timeline");
      Register_Routine (T, Wave_Formats'Access,
                        "M22-01 Matroska tracks described by a WAVE format decode as the AVI streams they hold");
      Register_Routine (T, Layer_One'Access, "M22-01 MPEG audio Layer I in Matroska decodes as its stream");
      Register_Routine (T, Counted_Frames'Access,
                        "M22-01 QuickTime tables that count frames of ADPCM and MP3 sound decode as those that count"
                        & " packets");
      Register_Routine (T, Timeline_Trimming'Access,
                        "M22-02 codec delay and discard padding place and trim the decoded samples");
      Register_Routine (T, Playback_Samples'Access,
                        "M22-03 playback delivers the decoded samples of the reader path in both modes");
      Register_Routine (T, Playback_Seek'Access,
                        "M22-03 a seek flushes the audio and the samples after it lie at their media time");
      Register_Routine (T, Long_Packets'Access,
                        "M32-03 a seek finds the long packet it ends in and playback starts at the frame found");
      Register_Routine (T, HD_In_Containers'Access,
                        "M32-02 DTS-HD, TrueHD and MLP decode in every container to the samples of the bare stream");
      Register_Routine (T, HD_Seeks'Access,
                        "M32-03 seeks in DTS-HD and TrueHD find the samples of the bare stream in every container");
      Register_Routine (T, Session_Outputs'Access,
                        "M32-03 a session gives the channels in the order, or the mix, its options ask for");
      Register_Routine (T, Channel_Layouts'Access,
                        "M32-03 the channel layouts of QuickTime and MP4 files name the loudspeakers");
      Register_Routine (T, Channel_Outputs'Access,
                        "M32-03 surround sound is put in mask order and mixed down with the gains of ITU-R BS.775");
      Register_Routine (T, Long_Lead_In'Access,
                        "M22-03 seeks give AAC with prediction the packets its decoder needs");
      if Build_Options.Patented then
         Register_Routine (T, Windows_Sound'Access,
                           "M29-02 Windows Media Audio Pro, Lossless and Voice beside pictures in ASF files");
      end if;
      Register_Routine (T, Sound_Without_Decoder'Access,
                        "M22-02 M40-02 a file whose sound cannot be decoded plays its pictures");
      Register_Routine (T, Refusals'Access,
                        "M22-04 unsupported tracks are refused and the capability table matches the samples");
   end Register_Tests;

end Videolib.Testing.Test_Audio;
