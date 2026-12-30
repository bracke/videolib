with Ada.Strings.Unbounded;
with Audiolib.Descriptions;
with Audiolib.PCM_Layouts;
with Videolib.Internal.Muxing;
with Videolib.Timestamps;
with Videolib.Writers;

package body Videolib.Internal.Sound_Coding is

   package Enc renames Audiolib.Encoders;
   package Layouts renames Audiolib.PCM_Layouts;

   use type Audiolib.Codec_Id;
   use type Audiolib.Descriptions.Sample_Kind;
   use type Audiolib.Descriptions.Speaker_Position;
   use type Audiolib.Status_Code;
   use type Videolib.Audio.Channel_Output;

   Second : constant Tick := 1_000_000_000;

   --  Times may stray by so much before samples are put in or left out.
   Tolerance : constant Tick := 40_000_000;

   --  A gap that is longer is not filled: the packets after it are later.
   Longest_Gap : constant Tick := 10 * Second;

   --  The most samples of a channel that the encoder gets at a time.
   Part : constant := 8_192;

   --  audiolib's statuses carry the names of videolib's.
   function To_Status (Status : Audiolib.Status_Code) return Status_Code is
     (Status_Code'Value (Audiolib.Status_Code'Image (Status)));

   function Convert (Value : Tick; From, To : Videolib.Timestamps.Time_Base) return Tick renames
     Videolib.Internal.Muxing.Convert;

   function Base_Of (Rate : Positive_64) return Videolib.Timestamps.Time_Base is
     (Numerator => 1, Denominator => Rate);

   function In_Rate (Item : Coder) return Positive_64 is (Positive_64 (Item.Settings.Sample_Rate));

   --  How audiolib is to encode a sound that is as Info says.
   function Settings_For
     (Codec : Codec_Id; Info : Audiolib.Descriptions.Description; Want : Wish) return Enc.Settings
   is
      Whole  : constant Boolean := Info.Kind = Audiolib.Descriptions.Integer_Samples;
      Bits   : constant Natural := (if Whole then Info.Bits_Per_Sample else 24);
      Result : Enc.Settings;
   begin
      Result.Codec :=
        (case Codec is
            when AAC    => Audiolib.AAC,
            when Opus   => Audiolib.Opus,
            when Vorbis => Audiolib.Vorbis,
            when FLAC   => Audiolib.FLAC,
            when ALAC   => Audiolib.ALAC,
            when others => Audiolib.PCM);
      Result.Sample_Rate := Info.Sample_Rate;
      Result.Channels := Info.Channels;
      if (for all C in 1 .. Info.Channels => Info.Positions (C) /= Audiolib.Descriptions.Unassigned) then
         Result.Positions := Info.Positions;
      end if;
      Result.Effort := Want.Effort;
      Result.Bit_Rate := Want.Bit_Rate;
      case Codec is
         when FLAC =>
            Result.Bits := Natural'Max (Bits, 4);
         when ALAC =>
            Result.Bits := (if Bits <= 16 then 16 elsif Bits <= 20 then 20 elsif Bits <= 24 then 24 else 32);
         when PCM_Audio =>
            if Whole then
               Result.Bits := (if Bits <= 8 then 8 elsif Bits <= 16 then 16 elsif Bits <= 24 then 24 else 32);
               Result.Layout :=
                 (Kind           => (if Result.Bits = 8 then Layouts.Unsigned_Integer else Layouts.Signed_Integer),
                  Container_Bits => Result.Bits, Valid_Bits => Result.Bits, others => <>);
            else
               Result.Bits := 32;
               Result.Layout := (Layouts.IEEE_Float, 32, 32, Layouts.Little_Endian);
            end if;
         when others =>
            null;
      end case;
      return Result;
   end Settings_For;

   --  Whether the encoder gets floating point samples.
   function Takes_Float (Item : Coder) return Boolean is
     (Enc.Lossy (Item.Settings.Codec)
      or else (Item.Settings.Codec = Audiolib.PCM
               and then Layouts."=" (Item.Settings.Layout.Kind, Layouts.IEEE_Float)));

   --  Describe the new track.
   procedure Describe (Item : in out Coder; Old : Videolib.Tracks.Track_Info; Codec : Codec_Id) is
      use Ada.Strings.Unbounded;
      Setup : constant Byte_Array := Item.Encoder.Setup;
      Audio : Videolib.Tracks.Audio_Description;
   begin
      Item.Out_Rate := (if Codec = Opus then 48_000 else In_Rate (Item));
      Item.Result := (others => <>);
      Item.Result.Id := Old.Id;
      Item.Result.Kind := Videolib.Tracks.Audio_Track;
      Item.Result.Codec := Codec;
      Item.Result.Codec_Tag := To_Unbounded_String
        (case Codec is
            when AAC    => "A_AAC",
            when Opus   => "A_OPUS",
            when Vorbis => "A_VORBIS",
            when FLAC   => "A_FLAC",
            when ALAC   => "A_ALAC",
            when others => (if Takes_Float (Item) then "A_PCM/FLOAT/IEEE" else "A_PCM/INT/LIT"));
      for B of Setup loop
         Item.Result.Codec_Private.Append (B);
      end loop;
      Item.Result.Language := Old.Language;
      Item.Result.Name := Old.Name;
      Item.Result.Enabled := Old.Enabled;
      Item.Result.Default := Old.Default;
      Item.Result.Forced := Old.Forced;
      Item.Result.Time_Base := Base_Of (Item.Out_Rate);
      Item.Result.Support := Ok;
      Audio.Rate_Known := True;
      Audio.Sample_Rate := Natural_64 (Item.Out_Rate);
      Audio.Channels_Known := True;
      Audio.Channels := Natural (Item.Settings.Channels);
      if not Enc.Lossy (Item.Settings.Codec) then
         Audio.Bits_Known := True;
         Audio.Bits_Per_Sample := Item.Settings.Bits;
      end if;
      Audio.Delay_Known := Item.Encoder.Lead_In > 0;
      Audio.Codec_Delay := Tick (Item.Encoder.Lead_In);
      if Codec = PCM_Audio
        and then (for some P of Item.Settings.Positions => P /= Audiolib.Descriptions.Unassigned)
      then
         Audio.Positions_Known := True;
         Audio.Positions := Item.Settings.Positions;
      end if;
      Item.Result.Audio := Audio;
   end Describe;

   procedure Open
     (Item   : in out Coder;
      Track  : Videolib.Tracks.Track_Info;
      First  : Videolib.Packets.Packet;
      Codecs : Codec_List;
      Want   : Wish;
      Status : out Status_Code)
   is
      Answer : Audiolib.Status_Code;
   begin
      Item.Want := Want;
      if Videolib.Packets.Is_Null (First) then
         Item.Decoder.Configure (Track, Status);
      else
         Item.Decoder.Configure (Track, First, Status);
      end if;
      if Status /= Ok then
         return;
      end if;
      Item.Decoder.Set_Output
        (if Want.Output = Videolib.Audio.As_Coded then Videolib.Audio.Mask_Order else Want.Output);
      if Want.First > 0 then
         Item.Decoder.Start_At (Want.First);
      end if;
      Status := Unsupported_Codec;
      for Codec of Codecs loop
         if Codec in AAC | Opus | Vorbis | FLAC | ALAC | PCM_Audio then
            Item.Settings := Settings_For (Codec, Item.Decoder.Description, Want);
            Item.Encoder.Configure (Item.Settings, Answer);
            Status := To_Status (Answer);
            if Status = Ok then
               Describe (Item, Track, Codec);
               Status := Videolib.Writers.Can_Store (Want.Container, Item.Result);
            end if;
            exit when Status = Ok;
         end if;
      end loop;
   end Open;

   --  Make a packet of what the encoder gives.
   procedure Send
     (Item   : in out Coder;
      Data   : Byte_Array;
      Frames : Natural;
      Sink   : not null access procedure (Packet : Videolib.Packets.Packet);
      Status : in out Status_Code)
   is
      --  What a decoder gives for the packet.
      Full   : constant Natural :=
        (if Enc.Lossy (Item.Settings.Codec) then Item.Encoder.Packet_Frames else Frames);
      Info   : Videolib.Packets.Packet_Info;
      Packet : Videolib.Packets.Packet;
   begin
      if Status /= Ok then
         return;
      end if;
      if Item.Next_Known and then Item.Told + Tick (Full) > Item.Next_Place then
         Item.Base_Place := Item.Next_Place;
         Item.Base_Time := Item.Next_Time;
         Item.Next_Known := False;
      end if;
      Info.Track := Item.Result.Id;
      Info.Time_Base := Item.Result.Time_Base;
      Info.PTS := Videolib.Timestamps.At_Tick (Item.Base_Time + Item.Told - Item.Base_Place);
      Info.DTS := Info.PTS;
      Info.Duration := Videolib.Timestamps.At_Tick (Tick (Full));
      Info.Keyframe := True;
      Info.Random_Access := True;
      if Frames < Full then
         Info.Discard_Padding := Convert (Tick (Full - Frames), Info.Time_Base, Videolib.Timestamps.Nanoseconds);
      end if;
      Item.Told := Item.Told + Tick (Frames);
      Videolib.Packets.Create (Packet, Info, Data, Item.Want.Max_Packet, Status);
      if Status = Ok then
         Sink (Packet);
      end if;
   end Send;

   --  Encode Count samples of every channel: those of Item.Sound from Skip on, or silence.
   procedure Give
     (Item   : in out Coder;
      Count  : Tick;
      Skip   : Natural;
      Silent : Boolean;
      Sink   : not null access procedure (Packet : Videolib.Packets.Packet);
      Status : out Status_Code)
   is
      Float  : constant Boolean := Takes_Float (Item);
      Left   : Tick := Count;
      From   : Natural := Skip;
      Size   : Natural;
      Answer : Audiolib.Status_Code;

      procedure Receive (Packet : Byte_Array; Frames : Natural) is
      begin
         Send (Item, Packet, Frames, Sink, Status);
      end Receive;
   begin
      Status := Ok;
      while Left > 0 and then Status = Ok loop
         if Videolib.Limits.Is_Cancelled (Item.Want.Token) then
            Status := Cancelled;
            return;
         end if;
         Size := Natural (Tick'Min (Left, Part));
         Item.Room.Prepare
           (Item.Settings.Channels, Size,
            (if Float then Audiolib.Descriptions.Float_Samples else Audiolib.Descriptions.Integer_Samples),
            (if Float then 0 else Item.Settings.Bits), Answer);
         if Answer /= Audiolib.Ok then
            Status := To_Status (Answer);
            return;
         end if;
         for C in 1 .. Item.Settings.Channels loop
            if Float then
               declare
                  Row : Audiolib.Buffers.Float_Samples (0 .. Size - 1) := [others => 0.0];
               begin
                  if not Silent then
                     for K in Row'Range loop
                        Row (K) := Item.Sound.Normalised_Sample (C, From + K);
                     end loop;
                  end if;
                  Item.Room.Put (C, 0, Row);
               end;
            else
               declare
                  Row : Audiolib.Buffers.Integer_Samples (0 .. Size - 1) := [others => 0];
               begin
                  if not Silent then
                     for K in Row'Range loop
                        Row (K) := Item.Sound.Converted_Sample (C, From + K, Item.Settings.Bits);
                     end loop;
                  end if;
                  Item.Room.Put (C, 0, Row);
               end;
            end if;
         end loop;
         Item.Room.Set_Frames (Size);
         Item.Encoder.Encode (Item.Room, Receive'Access, Answer);
         if Status = Ok then
            Status := To_Status (Answer);
         end if;
         Item.Given := Item.Given + Tick (Size);
         Left := Left - Tick (Size);
         From := From + Size;
      end loop;
   end Give;

   --  Encode the sound that was decoded, which begins at a time of the old track.
   procedure Take
     (Item   : in out Coder;
      Start  : Tick;
      Sink   : not null access procedure (Packet : Videolib.Packets.Packet);
      Status : out Status_Code)
   is
      Rate   : constant Videolib.Timestamps.Time_Base := Base_Of (In_Rate (Item));
      Info   : constant Audiolib.Descriptions.Description := Item.Decoder.Description;
      Frames : Tick := Tick (Item.Sound.Frames);
      Begins : Tick := Start + Item.Skew;
      Apart  : Tick;
      Skip   : Tick := 0;
   begin
      Status := Ok;
      if Frames = 0 or else Item.Done then
         return;
      elsif Info.Sample_Rate /= Item.Settings.Sample_Rate or else Item.Sound.Channels /= Item.Settings.Channels then
         Status := Unsupported_Feature;
         return;
      end if;
      if not Item.Begun then
         Item.Begun := True;
         Item.Began := Begins;
         Item.Base_Time := Convert (Begins - Item.Want.First, Videolib.Timestamps.Nanoseconds,
                                    Item.Result.Time_Base);
      end if;
      Apart := Begins - (Item.Began + Convert (Item.Given, Rate, Videolib.Timestamps.Nanoseconds));
      if Apart < -Longest_Gap then
         --  The clock of the old track was set back: its sound goes on.
         Item.Skew := Item.Skew - Apart;
         Begins := Begins - Apart;
         Apart := 0;
      end if;
      if abs Apart > Tolerance then
         if Apart < 0 then
            Skip := Tick'Min (Frames, Convert (-Apart, Videolib.Timestamps.Nanoseconds, Rate));
         elsif Begins < Item.Want.Last and then Apart <= Longest_Gap then
            Give (Item, Convert (Apart, Videolib.Timestamps.Nanoseconds, Rate), 0, True, Sink, Status);
         elsif Begins < Item.Want.Last then
            --  Silence for what the encoder still has to give, and then a leap.
            Give (Item, Part, 0, True, Sink, Status);
            Item.Next_Place := Convert (Item.Given, Rate, Item.Result.Time_Base) + Tick (Item.Encoder.Lead_In);
            Item.Next_Time :=
              Convert (Begins - Item.Want.First, Videolib.Timestamps.Nanoseconds, Item.Result.Time_Base)
              + Tick (Item.Encoder.Lead_In);
            Item.Next_Known := True;
            Item.Began := Begins - Convert (Item.Given, Rate, Videolib.Timestamps.Nanoseconds);
         end if;
         if Status /= Ok then
            return;
         end if;
      end if;
      if Item.Want.Last < Tick'Last
        and then Begins + Convert (Frames, Rate, Videolib.Timestamps.Nanoseconds) >= Item.Want.Last
      then
         Item.Done := True;
         Frames :=
           Tick'Min (Frames,
                     Convert (Tick'Max (0, Item.Want.Last - Begins), Videolib.Timestamps.Nanoseconds, Rate));
      end if;
      if Frames > Skip then
         Give (Item, Frames - Skip, Natural (Skip), False, Sink, Status);
      end if;
   end Take;

   procedure Put
     (Item   : in out Coder;
      Packet : Videolib.Packets.Packet;
      Sink   : not null access procedure (Packet : Videolib.Packets.Packet);
      Status : out Status_Code)
   is
      Start : Tick;
   begin
      if Item.Done then
         Status := Ok;
         return;
      end if;
      Item.Decoder.Decode (Packet, Item.Sound, Start, Status);
      if Status = Ok then
         Take (Item, Start, Sink, Status);
      elsif Status in Damage_Status then
         Item.Bad := Item.Bad + 1;
         Status := Ok;
      end if;
   end Put;

   procedure Finish
     (Item   : in out Coder;
      Sink   : not null access procedure (Packet : Videolib.Packets.Packet);
      Status : out Status_Code)
   is
      Start  : Tick;
      Answer : Audiolib.Status_Code;

      procedure Receive (Packet : Byte_Array; Frames : Natural) is
      begin
         Send (Item, Packet, Frames, Sink, Status);
      end Receive;
   begin
      Item.Decoder.Drain (Item.Sound, Start, Status);
      if Status = Ok then
         Take (Item, Start, Sink, Status);
      end if;
      if Status = Ok then
         Item.Encoder.Finish (Receive'Access, Answer);
         if Status = Ok then
            Status := To_Status (Answer);
         end if;
      end if;
   end Finish;

end Videolib.Internal.Sound_Coding;
