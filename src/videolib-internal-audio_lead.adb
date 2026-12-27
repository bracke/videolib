with Ada.Strings.Unbounded;

package body Videolib.Internal.Audio_Lead is

   use type Byte;
   use type Byte_Offset;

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

   function History (Track : Videolib.Tracks.Track_Info) return Positive is
      Tag  : constant String := Ada.Strings.Unbounded.To_String (Track.Codec_Tag);
      Data : Byte_Array (0 .. Byte_Offset (Track.Codec_Private.Length) - 1);

      Main      : constant := Max_History;
      Long_Term : constant := 128;
      Scalable  : constant := 2;
      DTS_Lead  : constant := 32;

      --  By the object type that starts an AudioSpecificConfig: 1 is Main, 3 Scalable Sampling Rate, 4 Long Term
      --  Prediction.
      function Of_Type (Setup : Byte_Array) return Positive is
        (if Setup'Length = 0 then 1
         else (case Setup (Setup'First) / 8 is
                 when 1 => Main, when 3 => Scalable, when 4 => Long_Term, when others => 1));

      --  The bytes of a WAVEFORMATEX before its extension.
      Format_Bytes : constant := 18;
   begin
      if Track.Codec = DTS then
         return DTS_Lead;
      elsif Track.Codec /= AAC then
         return 1;
      elsif Tag in "A_AAC/MPEG2/MAIN" | "A_AAC/MPEG4/MAIN" then
         return Main;
      elsif Tag = "A_AAC/MPEG4/LTP" then
         return Long_Term;
      elsif Tag in "A_AAC/MPEG2/SSR" | "A_AAC/MPEG4/SSR" then
         return Scalable;
      end if;
      for K in Data'Range loop
         Data (K) := Track.Codec_Private.Element (Natural (K));
      end loop;
      return
        (if Tag = "mp4a" then Of_Type (Specific_Configuration (Data))
         elsif Ada.Strings.Unbounded.Index (Track.Codec_Tag, "wFormatTag") = 1 then
           (if Data'Length > Format_Bytes then Of_Type (Data (Format_Bytes .. Data'Last)) else 1)
         else Of_Type (Data));
   end History;

   procedure Take (Item : in out Lead; Size : Natural_64) is
      --  At least 1, so that the walk ends.
      Data : constant Natural_64 :=
        (if Size > Natural_64 (Item.Overhead) then Size - Natural_64 (Item.Overhead) else 1);
   begin
      if Item.Packets > 0 then
         Item.Packets := Item.Packets - 1;
      else
         Item.Bytes := (if Data >= Natural_64 (Item.Bytes) then 0 else Item.Bytes - Natural (Data));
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
