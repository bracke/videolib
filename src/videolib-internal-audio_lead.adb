with Ada.Strings.Unbounded;

package body Videolib.Internal.Audio_Lead is

   use type Byte_Offset;

   --  How a Speex header starts.
   Speex_Mark : constant String (1 .. 8) := "Speex   ";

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

   --  The AudioSpecificConfig of an AAC track; empty when it has none.
   function Setup_Of (Track : Videolib.Tracks.Track_Info) return Byte_Array is
      Data : Byte_Array (0 .. Byte_Offset (Track.Codec_Private.Length) - 1);

      --  The bytes of a WAVEFORMATEX before its extension.
      Format_Bytes : constant := 18;
   begin
      for K in Data'Range loop
         Data (K) := Track.Codec_Private.Element (Natural (K));
      end loop;
      return
        (if Ada.Strings.Unbounded.To_String (Track.Codec_Tag) = "mp4a" then Specific_Configuration (Data)
         elsif Ada.Strings.Unbounded.Index (Track.Codec_Tag, "wFormatTag") = 1
         then Data (Byte_Offset'Min (Format_Bytes, Data'Length) .. Data'Last)
         else Data);
   end Setup_Of;

   --  The coded sampling rate that an AudioSpecificConfig names by its index; 0 when it has none.
   function Coded_Rate (Setup : Byte_Array) return Natural_64 is
     (if Setup'Length < 2 then 0
      else (case (Setup (Setup'First) mod 8) * 2 + Setup (Setup'First + 1) / 128 is
              when 0 => 96_000, when 1 => 88_200, when 2 => 64_000, when 3 => 48_000, when 4 => 44_100,
              when 5 => 32_000, when 6 => 24_000, when 7 => 22_050, when 8 => 16_000, when 9 => 12_000,
              when 10 => 11_025, when 11 => 8_000, when 12 => 7_350, when others => 0));

   --  The first Count bits of Data from bit Skip on; 0 when they are not all there.
   function Field (Data : Byte_Array; Skip, Count : Natural) return Natural is
      Result : Natural := 0;
   begin
      if Skip + Count > 8 * Data'Length then
         return 0;
      end if;
      for K in Skip .. Skip + Count - 1 loop
         Result := 2 * Result + Natural (Data (Data'First + Byte_Offset (K / 8))) / 2 ** (7 - K mod 8) mod 2;
      end loop;
      return Result;
   end Field;

   --  Whether an AudioSpecificConfig is one of Extended HE-AAC: the escape 31, then 42 - 32.
   function Is_Unified (Setup : Byte_Array) return Boolean is (Field (Setup, 0, 11) = 31 * 64 + 10);

   --  coreSbrFrameLengthIndex of such a configuration: behind the rate and channels of the AudioSpecificConfig and
   --  the rate of the UsacConfig, each rate 24 bits longer when it is written out.
   function Length_Index (Setup : Byte_Array) return Natural is
      Rate_At : constant Natural := 11 + 4 + (if Field (Setup, 11, 4) = 15 then 24 else 0) + 4;
   begin
      return Field (Setup, Rate_At + 5 + (if Field (Setup, Rate_At, 5) = 31 then 24 else 0), 3);
   end Length_Index;

   function Starts_Seldom (Track : Videolib.Tracks.Track_Info) return Boolean is
     (Track.Codec = AAC and then Is_Unified (Setup_Of (Track)));

   --  Whether a track of the Low Complexity profile has band replication, or may have it without saying so: that is
   --  usual up to 24 kHz only.
   function Replicates (Track : Videolib.Tracks.Track_Info; Setup : Byte_Array) return Boolean is
      Tag  : constant String := Ada.Strings.Unbounded.To_String (Track.Codec_Tag);
      Rate : constant Natural_64 := Coded_Rate (Setup);
      At_0 : constant Byte_Offset := Setup'First;
   begin
      if Tag in "A_AAC/MPEG2/LC/SBR" | "A_AAC/MPEG4/LC/SBR" then
         return True;
      elsif Setup'Length = 0 then
         return Track.Audio.Rate_Known and then Track.Audio.Sample_Rate <= 24_000;
      end if;
      return Setup (At_0) / 8 in 5 | 29
        or else Rate in 1 .. 24_000
        --  The compatible extension: 11 bits of synchronisation, object type 5 and the flag, behind the 16 bits of a
        --  configuration of the Low Complexity profile.
        or else (Setup'Length >= 5 and then Setup (At_0 + 2) = 16#56# and then Setup (At_0 + 3) = 16#E5#
                 and then Setup (At_0 + 4) >= 128);
   end Replicates;

   --  The frames of 20 ms in a Speex packet, by the header in the private data; 1 when there is none.
   function Speex_Frames (Track : Videolib.Tracks.Track_Info) return Positive is
      Data : Videolib.Tracks.Byte_Vectors.Vector renames Track.Codec_Private;

      --  Where the number stands in a header.
      Place : constant := 64;
   begin
      for K in 0 .. Natural (Data.Length) - 1 - Place loop
         if (for all N in 1 .. 8 => Data.Element (K + N - 1) = Character'Pos (Speex_Mark (N))) then
            return Integer'Max (1, Natural (Data.Element (K + Place)));
         end if;
      end loop;
      return 1;
   end Speex_Frames;

   --  The samples of a packet of the size and bit rate that a WAVEFORMATEX gives.
   function Wave_Samples (Track : Videolib.Tracks.Track_Info) return Positive is
      Data : Videolib.Tracks.Byte_Vectors.Vector renames Track.Codec_Private;

      function Field (Place, Count : Natural) return Natural_64 is
         Result : Natural_64 := 0;
      begin
         for K in reverse Place .. Place + Count - 1 loop
            Result := 256 * Result + Natural_64 (Data.Element (K));
         end loop;
         return Result;
      end Field;
   begin
      if Natural (Data.Length) < 16 or else Field (8, 4) = 0 then
         return 2_048;
      end if;
      return Positive
        (Natural_64'Min (2 ** 20, Natural_64'Max (512, Field (12, 2) * Field (4, 4) / Field (8, 4))));
   end Wave_Samples;

   function Packet_Samples (Track : Videolib.Tracks.Track_Info) return Positive is
   begin
      if Track.Codec = DTS then
         --  512 samples of the core, which a lossless extension doubles, quadruples or octuples.
         return 512 * (if not Track.Audio.Rate_Known or else Track.Audio.Sample_Rate <= 48_000 then 1
                       elsif Track.Audio.Sample_Rate <= 96_000 then 2
                       elsif Track.Audio.Sample_Rate <= 192_000 then 4
                       else 8);
      elsif Track.Codec in TrueHD | MLP then
         --  Units of 1/1200 second at 48, 96 and 192 kHz, and 40, 80 and 160 samples at the rates of the other family.
         return 40 * (if not Track.Audio.Rate_Known or else Track.Audio.Sample_Rate <= 48_000 then 1
                      elsif Track.Audio.Sample_Rate <= 96_000 then 2
                      else 4);
      elsif Track.Codec in WMA .. WMA_Voice then
         return Wave_Samples (Track);
      elsif Track.Codec in Speex | AMR_NB | AMR_WB | TTA | WavPack then
         declare
            Rate : constant Positive :=
              (if Track.Audio.Rate_Known and then Track.Audio.Sample_Rate in 50 .. 768_000
               then Positive (Track.Audio.Sample_Rate) else 8_000);
         begin
            return (case Track.Codec is
                       when Speex  => Rate / 50 * Speex_Frames (Track),
                       when AMR_NB | AMR_WB => Rate / 50,
                       when TTA    => Rate * 256 / 245,
                       when others => 131_072);
         end;
      end if;
      declare
         Setup : constant Byte_Array := Setup_Of (Track);
         Rate  : constant Natural_64 := Coded_Rate (Setup);
      begin
         if Is_Unified (Setup) then
            return (case Length_Index (Setup) is
                       when 0 => 768, when 1 => 1_024, when 2 | 3 => 2_048, when others => 4_096);
         end if;
         --  A track timed by the rate of its output counts two samples for each coded one.
         return (if Track.Audio.Rate_Known and then Rate > 0 and then Track.Audio.Sample_Rate >= 2 * Rate then 2_048
                 else 1_024);
      end;
   end Packet_Samples;

   function History (Track : Videolib.Tracks.Track_Info) return Positive is
      Tag  : constant String := Ada.Strings.Unbounded.To_String (Track.Codec_Tag);

      Main       : constant := Max_History;
      Long_Term  : constant := 128;
      Scalable   : constant := 2;
      DTS_Lead   : constant := 32;
      Units_Lead : constant := 128;
      Replicated : constant := 32;
      Unified    : constant := 8;
      Speex_Lead : constant := 25;
      AMR_Lead   : constant := 100;
      WMA_Lead   : constant := 3;
   begin
      if Track.Codec = DTS then
         return DTS_Lead;
      elsif Track.Codec in TrueHD | MLP then
         return Units_Lead;
      elsif Track.Codec = Speex then
         return Speex_Lead;
      elsif Track.Codec in AMR_NB | AMR_WB then
         return AMR_Lead;
      elsif Track.Codec in WMA .. WMA_Voice then
         return WMA_Lead;
      elsif Track.Codec in TTA | WavPack then
         return 2;
      elsif Track.Codec /= AAC then
         return 1;
      elsif Tag in "A_AAC/MPEG2/MAIN" | "A_AAC/MPEG4/MAIN" then
         return Main;
      elsif Tag = "A_AAC/MPEG4/LTP" then
         return Long_Term;
      elsif Tag in "A_AAC/MPEG2/SSR" | "A_AAC/MPEG4/SSR" then
         return Scalable;
      end if;
      declare
         Setup : constant Byte_Array := Setup_Of (Track);
      begin
         if Is_Unified (Setup) then
            return (if Length_Index (Setup) >= 2 then Replicated else Unified);
         end if;
         --  By the object type that starts an AudioSpecificConfig: 1 is Main, 3 Scalable Sampling Rate, 4 Long Term
         --  Prediction.
         return
           (case (if Setup'Length = 0 then 2 else Setup (Setup'First) / 8) is
               when 1      => Main,
               when 3      => Scalable,
               when 4      => Long_Term,
               when others => (if Replicates (Track, Setup) then Replicated else 1));
      end;
   end History;

   procedure Take (Item : in out Lead; Size : Natural_64; First : Byte := Byte'Last) is
      --  At least 1, so that the walk ends.
      Data : constant Natural_64 :=
        (if Size > Natural_64 (Item.Overhead) then Size - Natural_64 (Item.Overhead) else 1);
   begin
      if Item.Packets > 0 then
         Item.Packets := Item.Packets - 1;
      elsif Item.Bytes > 0 then
         Item.Bytes := (if Data >= Natural_64 (Item.Bytes) then 0 else Item.Bytes - Natural (Data));
      end if;
      if Item.Packets = 0 and then Item.Bytes = 0 and then Starts (First) then
         Item.Start := False;
      end if;
   end Take;

   function End_Of (Packet : Videolib.Packets.Packet) return Videolib.Timestamps.Timestamp is
      Info   : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      Stop   : Tick;
      Result : Videolib.Timestamps.Timestamp;
      S      : Status_Code;
   begin
      if not Info.PTS.Known or else not Info.Duration.Known then
         return Videolib.Timestamps.Unknown;
      end if;
      Videolib.Timestamps.Add (Info.PTS.Value, Info.Duration.Value, Stop, S);
      if S /= Ok then
         return Videolib.Timestamps.Unknown;
      end if;
      Videolib.Timestamps.Rescale
        (Videolib.Timestamps.At_Tick (Stop), Info.Time_Base, Videolib.Timestamps.Nanoseconds, Result, S);
      return (if S = Ok then Result else Videolib.Timestamps.Unknown);
   end End_Of;

end Videolib.Internal.Audio_Lead;
