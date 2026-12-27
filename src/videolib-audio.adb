with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Audiolib;
with Videolib.Internal.Audio_Lead;
with Videolib.Timestamps;

package body Videolib.Audio is

   use type Byte;
   use type Byte_Offset;
   use type Audiolib.Descriptions.Sample_Kind;
   use type Videolib.Tracks.Track_Kind;

   Second : constant Wide := 1_000_000_000;

   --  audiolib's statuses carry the names of videolib's.
   function To_Status (Status : Audiolib.Status_Code) return Status_Code is
     (Status_Code'Value (Audiolib.Status_Code'Image (Status)));

   --  A QuickTime sample entry that names the WAVE format of MP3.
   MS_MP3 : constant String := "ms" & Character'Val (0) & Character'Val (16#55#);

   function Starts_With (Text, Prefix : String) return Boolean is
     (Text'Length >= Prefix'Length and then Text (Text'First .. Text'First + Prefix'Length - 1) = Prefix);

   function Identifier (Track : Videolib.Tracks.Track_Info) return String is
      Tag : constant String := Ada.Strings.Fixed.Trim (Ada.Strings.Unbounded.To_String (Track.Codec_Tag),
                                                       Ada.Strings.Right);
      Raw : constant String := Ada.Strings.Unbounded.To_String (Track.Codec_Tag);
   begin
      if Starts_With (Tag, "wFormatTag") then
         --  AVI: the stream format is a WAVEFORMATEX, kept whole as the codec private data.
         return "A_MS/ACM";
      elsif Starts_With (Tag, "A_") then
         return Tag;
      elsif Raw'Length = 4 then
         --  An ISO BMFF or QuickTime sample entry; "raw " keeps its space.
         return Raw;
      else
         return "";
      end if;
   end Identifier;

   function Private_Bytes (Track : Videolib.Tracks.Track_Info) return Byte_Array is
      Result : Byte_Array (0 .. Byte_Offset (Track.Codec_Private.Length) - 1);
   begin
      for K in Result'Range loop
         Result (K) := Track.Codec_Private.Element (Natural (K));
      end loop;
      return Result;
   end Private_Bytes;

   --  The AudioSpecificConfig in an "esds" box: the DecoderSpecificInfo of the first elementary stream's decoder
   --  configuration (ISO/IEC 14496-1 section 7.2.6); empty when the descriptors do not hold one.
   function Specific_Configuration (Box : Byte_Array) return Byte_Array is
      None : constant Byte_Array (1 .. 0) := [others => 0];
      P    : Byte_Offset := Box'First + 4;  --  after the version and flags
      Stop : Byte_Offset := Box'Last;

      --  Enter the descriptor at P when it has this tag: P becomes its first content byte. Its end is not looked
      --  at beyond Stop.
      function Enter (Tag : Byte; Length : out Byte_Offset) return Boolean is
      begin
         Length := 0;
         if P > Stop or else Box (P) /= Tag then
            return False;
         end if;
         P := P + 1;
         for K in 1 .. 4 loop
            if P > Stop then
               return False;
            end if;
            Length := Length * 128 + Byte_Offset (Box (P) mod 128);
            P := P + 1;
            exit when Box (P - 1) < 128;
         end loop;
         return Length <= Stop - P + 1;
      end Enter;

      Length : Byte_Offset;
      Flags  : Byte;
   begin
      if Box'Length < 5 or else not Enter (3, Length) or else Length < 3 then
         return None;
      end if;
      Stop := P + Length - 1;
      --  ES_ID, then the flags and the fields they announce.
      Flags := Box (P + 2);
      P := P + 3;
      if Flags >= 128 then
         P := P + 2;
      end if;
      if (Flags / 64) mod 2 = 1 then
         if P > Stop then
            return None;
         end if;
         P := P + 1 + Byte_Offset (Box (P));
      end if;
      if (Flags / 32) mod 2 = 1 then
         P := P + 2;
      end if;
      if not Enter (4, Length) or else Length < 13 then
         return None;
      end if;
      Stop := P + Length - 1;
      P := P + 13;
      if not Enter (5, Length) then
         return None;
      end if;
      return Box (P .. P + Length - 1);
   end Specific_Configuration;

   --  The audiolib configuration of a track.
   procedure Configuration_Of
     (Track  : Videolib.Tracks.Track_Info;
      Config : out Audiolib.Decoders.Configuration;
      Diags  : out Audiolib.Diagnostics.Diagnostic_List;
      Status : out Status_Code)
   is
      Id     : constant String := Identifier (Track);
      Result : Audiolib.Status_Code;
   begin
      Diags := Audiolib.Diagnostics.Empty;
      if Track.Kind /= Videolib.Tracks.Audio_Track then
         Status := Invalid_Argument;
         return;
      elsif Id = "" or else (Id = "mp4a" and then Track.Codec not in AAC | MP3) then
         --  "mp4a" covers every MPEG-4 elementary stream; the container found out which it is.
         Status := Unsupported_Codec;
         return;
      end if;
      Audiolib.Decoders.From_Container
        --  Every layer of MPEG audio is decoded under one name.
        (Identifier   => (if (Id = "mp4a" and then Track.Codec = MP3) or else Id = ".mp2" or else Id = MS_MP3
                          then ".mp3" else Id),
         Private_Data => (if Id = "mp4a" then Specific_Configuration (Private_Bytes (Track))
                          else Private_Bytes (Track)),
         Sample_Rate  => (if Track.Audio.Rate_Known and then Track.Audio.Sample_Rate <= Natural_64 (Natural'Last)
                          then Natural (Track.Audio.Sample_Rate) else 0),
         Channels     => (if Track.Audio.Channels_Known then Track.Audio.Channels else 0),
         Bits         => (if Track.Audio.Bits_Known then Track.Audio.Bits_Per_Sample else 0),
         Result       => Config,
         Diags        => Diags,
         Status       => Result);
      Status := To_Status (Result);
   end Configuration_Of;

   function Decodable (Track : Videolib.Tracks.Track_Info) return Status_Code is
      Config : Audiolib.Decoders.Configuration;
      Diags  : Audiolib.Diagnostics.Diagnostic_List;
      Status : Status_Code;
   begin
      Configuration_Of (Track, Config, Diags, Status);
      if Status = Ok then
         declare
            Probe  : Audiolib.Decoders.Decoder;
            Result : Audiolib.Status_Code;
         begin
            Probe.Configure (Config, Result);
            Status := To_Status (Result);
         end;
      end if;
      return Status;
   end Decodable;

   procedure Configure
     (Item   : in out Audio_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Status : out Status_Code)
   is
      Config : Audiolib.Decoders.Configuration;
      Result : Audiolib.Status_Code;
      Delay_Status : Status_Code;
   begin
      Item.Configured := False;
      Item.Track := No_Track;
      Configuration_Of (Track, Config, Item.Diags, Status);
      if Status /= Ok then
         return;
      end if;
      Item.Core.Configure (Config, Result);
      Item.Diags := Item.Core.Diagnostics;
      Status := To_Status (Result);
      if Status /= Ok then
         return;
      end if;
      Item.Rate := Item.Core.Description.Sample_Rate;
      if Item.Rate = 0 then
         Status := Malformed;
         return;
      end if;
      Item.Delay_Ns := 0;
      if Track.Audio.Delay_Known and then Track.Audio.Codec_Delay > 0 then
         Videolib.Timestamps.To_Nanoseconds (Track.Audio.Codec_Delay, Track.Time_Base, Item.Delay_Ns, Delay_Status);
         if Delay_Status /= Ok then
            Status := Delay_Status;
            return;
         end if;
      end if;
      Item.Track := Track.Id;
      Item.Anchor_Ns := 0;
      Item.Anchor_Frames := 0;
      Item.Continuing := False;
      Item.Lead_In := 0;
      Item.Streamed := Config.Byte_Stream;
      Item.Lead_Packets :=
        Videolib.Internal.Audio_Lead.Lead_Of
          (Track.Codec, Natural_64 (Item.Rate), Item.Core.Description.Channels = 1).Packets;
      Item.Configured := True;
   end Configure;

   function Is_Configured (Item : Audio_Decoder) return Boolean is (Item.Configured);

   function Track (Item : Audio_Decoder) return Track_Id is (Item.Track);

   function Description (Item : Audio_Decoder) return Audiolib.Descriptions.Description is
     (Item.Core.Description);

   --  Keep Count frames of Samples from frame First.
   procedure Keep (Samples : in out Audiolib.Buffers.Buffer; First, Count : Natural) is
      Total : constant Natural := Samples.Frames;
   begin
      if First = 0 and then Count = Total then
         return;
      end if;
      for C in 1 .. Samples.Channels loop
         if Samples.Kind = Audiolib.Descriptions.Integer_Samples then
            declare
               All_Of : Audiolib.Buffers.Integer_Samples (0 .. Total - 1);
            begin
               Samples.Get (C, All_Of);
               Samples.Put (C, 0, All_Of (First .. First + Count - 1));
            end;
         else
            declare
               All_Of : Audiolib.Buffers.Float_Samples (0 .. Total - 1);
            begin
               Samples.Get (C, All_Of);
               Samples.Put (C, 0, All_Of (First .. First + Count - 1));
            end;
         end if;
      end loop;
      Samples.Set_Frames (Count);
   end Keep;

   procedure Decode
     (Item    : in out Audio_Decoder;
      Packet  : Videolib.Packets.Packet;
      Samples : in out Audiolib.Buffers.Buffer;
      Start   : out Tick;
      Status  : out Status_Code)
   is
      Info   : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      Rate   : constant Wide := Wide (Item.Rate);
      Result : Audiolib.Status_Code;
      Begin_Ns : Tick;
      Total    : Natural;
      Front    : Natural := 0;
      Back     : Natural := 0;
      Unsettled : Natural := 0;
      First_Ns  : Wide := 0;

      --  Frames in a span of nanoseconds, to the nearest frame.
      function Frames_In (Span : Tick) return Wide is ((Wide (Span) * Rate + Second / 2) / Second);

      --  The time of frame Count after the anchor, to the nearest nanosecond.
      function Time_Of (Count : Wide) return Wide is (Wide (Item.Anchor_Ns) + (Count * Second + Rate / 2) / Rate);

      --  Where the samples decoded so far end.
      Expected : constant Wide := Time_Of (Item.Anchor_Frames);

      --  Container timestamps are rounded (Matroska: to its TimestampScale, 1 ms by default): a packet within
      --  1 ms and one frame of where the previous samples end continues them.
      --  The bytes of an AVI stream are timed by its average bit rate, which strays by parts of a frame.
      Slack : constant Wide := (if Item.Streamed then 40_000_000 else 1_000_000 + Second / Rate + 1);

      Begin_Frame : Wide;
   begin
      Start := Tick (Wide'Min (Expected, Wide (Tick'Last)));
      if Info.Track /= Item.Track then
         Status := Invalid_Argument;
         return;
      end if;
      Item.Core.Decode (Videolib.Packets.Payload (Packet), Samples, Result);
      Item.Diags := Item.Core.Diagnostics;
      Status := To_Status (Result);
      if Status /= Ok then
         return;
      end if;
      Total := Samples.Frames;
      if Item.Streamed then
         if Total = 0 then
            --  The packet completed no frame; what it holds comes with the next one.
            return;
         end if;
         declare
            Place : constant Audiolib.Decoders.Placement := Item.Core.Last_Placement;
         begin
            Unsettled := Place.Unsettled;
            --  The first frame may start inside the packet, or have started in the one before.
            if Info.Duration.Known and then Videolib.Packets.Size (Packet) > 0 then
               declare
                  Duration_Ns : Tick;
                  Time_Status : Status_Code;
               begin
                  Videolib.Timestamps.To_Nanoseconds
                    (Info.Duration.Value, Info.Time_Base, Duration_Ns, Time_Status);
                  if Time_Status = Ok then
                     First_Ns := Wide (Duration_Ns) * Wide (Place.First_Byte) / Wide (Videolib.Packets.Size (Packet));
                  end if;
               end;
            end if;
         end;
      end if;

      --  The media time of the first decoded sample: the packet's, unless it continues the previous samples.
      if Info.PTS.Known then
         declare
            Pts_Ns      : Tick;
            Time_Status : Status_Code;
         begin
            Videolib.Timestamps.To_Nanoseconds (Info.PTS.Value, Info.Time_Base, Pts_Ns, Time_Status);
            if Time_Status /= Ok or else Pts_Ns < Tick'First + Item.Delay_Ns then
               Samples.Set_Frames (0);
               Status := Over_Limit;
               return;
            end if;
            if Wide (Pts_Ns) - Wide (Item.Delay_Ns) + First_Ns not in Wide (Tick'First) .. Wide (Tick'Last) then
               Samples.Set_Frames (0);
               Status := Over_Limit;
               return;
            end if;
            Begin_Ns := Tick (Wide (Pts_Ns) - Wide (Item.Delay_Ns) + First_Ns);
         end;
         if not Item.Continuing or else abs (Wide (Begin_Ns) - Expected) > Slack then
            Item.Anchor_Ns := Begin_Ns;
            Item.Anchor_Frames := 0;
         end if;
      elsif not Item.Continuing then
         Item.Anchor_Ns := 0;
         Item.Anchor_Frames := 0;
      end if;
      Begin_Frame := Item.Anchor_Frames;
      if Time_Of (Begin_Frame + Wide (Total)) > Wide (Tick'Last) then
         Samples.Set_Frames (0);
         Status := Over_Limit;
         return;
      end if;
      Begin_Ns := Tick (Time_Of (Begin_Frame));
      Item.Anchor_Frames := Begin_Frame + Wide (Total);
      Item.Continuing := True;
      if Item.Lead_In > 0 and then Item.Streamed then
         --  The decoder tells which samples came without the frames before them.
         if Begin_Ns <= 0 then
            Unsettled := 0;
         end if;
         if Unsettled < Total then
            Item.Lead_In := 0;
         end if;
      elsif Item.Lead_In > 0 then
         if Begin_Ns > 0 then
            --  A frame whose data started before the lead is not a complete one.
            if not Audiolib.Diagnostics.Contains (Item.Diags, Audiolib.Diagnostics.Mpeg_Missing_Data) then
               Item.Lead_In := Item.Lead_In - 1;
            end if;
            Samples.Set_Frames (0);
            return;
         end if;
         Item.Lead_In := 0;
         Unsettled := 0;
      else
         Unsettled := 0;
      end if;

      --  Discard_Padding, then everything before time 0.
      if Info.Discard_Padding < 0 then
         Front := Natural (Wide'Min (Frames_In (-Info.Discard_Padding), Wide (Total)));
      elsif Info.Discard_Padding > 0 then
         Back := Natural (Wide'Min (Frames_In (Info.Discard_Padding), Wide (Total)));
      end if;
      if Begin_Ns < 0 then
         declare
            --  The first frame at time 0, to the nearest frame: times are whole nanoseconds, so the frame at 0 may
            --  come out a nanosecond before it.
            Half   : constant Wide := Second / (2 * Rate);
            Before : Wide := 0;
         begin
            while Before < Wide (Total) and then Time_Of (Begin_Frame + Before) < -Half loop
               Before := Before + 1;
            end loop;
            Front := Natural (Wide'Max (Wide (Front), Before));
         end;
      end if;
      Front := Natural'Max (Front, Unsettled);
      Back := Natural'Min (Back, Total - Front);
      Keep (Samples, Front, Total - Front - Back);
      Start := Tick (Wide'Max (0, Time_Of (Begin_Frame + Wide (Front))));
   end Decode;

   procedure Reset (Item : in out Audio_Decoder) is
   begin
      if Item.Configured then
         Item.Core.Reset;
         Item.Lead_In := (if Item.Streamed then 1 else Item.Lead_Packets);
      end if;
      Item.Anchor_Ns := 0;
      Item.Anchor_Frames := 0;
      Item.Continuing := False;
   end Reset;

   function Diagnostics (Item : Audio_Decoder) return Audiolib.Diagnostics.Diagnostic_List is (Item.Diags);

end Videolib.Audio;
