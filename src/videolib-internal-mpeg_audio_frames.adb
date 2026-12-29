with Ada.Streams;

package body Videolib.Internal.MPEG_Audio_Frames is

   use type Byte;

   use type Ada.Streams.Stream_Element_Offset;

   type Rate_List is array (Natural range <>) of Natural;

   ADTS_Rates : constant Rate_List (0 .. 12) :=
     [96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025, 8_000, 7_350];

   --  Kilobits per second by bitrate_index 1 to 14 (ISO/IEC 11172-3 section 2.4.2.3, ISO/IEC 13818-3 section 2.4.2.3).
   subtype Bit_Rates is Rate_List (1 .. 14);
   Layer_1      : constant Bit_Rates := [32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448];
   Layer_2      : constant Bit_Rates := [32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384];
   Layer_3      : constant Bit_Rates := [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320];
   Low_Layer_1  : constant Bit_Rates := [32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256];
   Low_Layer_23 : constant Bit_Rates := [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160];

   --  Kilobits per second by frmsizecod / 2 (ETSI TS 102 366 table 4.13).
   AC3_Rates : constant Rate_List (0 .. 18) :=
     [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 576, 640];

   --  Full-bandwidth channels by acmod (ETSI TS 102 366 table 4.3).
   AC3_Channels : constant Rate_List (0 .. 7) := [2, 1, 2, 3, 3, 4, 4, 5];

   --  Sampling rates by SFREQ and channels by AMODE (ETSI TS 102 114 tables 5-5 and 5-4).
   DTS_Rates : constant Rate_List (0 .. 15) :=
     [0, 8_000, 16_000, 32_000, 0, 0, 11_025, 22_050, 44_100, 0, 0, 12_000, 24_000, 48_000, 0, 0];
   DTS_Channels : constant Rate_List (0 .. 15) := [1, 2, 2, 2, 2, 3, 3, 4, 4, 5, 6, 6, 6, 7, 8, 8];

   function Read_Frame (Format : Frame_Format; Data : Byte_Array; Streams : Natural := 0) return Frame_Shape is

      function B (Index : Natural) return Natural is (Natural (Data (Data'First + Byte_Offset (Index))));

      None : constant Frame_Shape := (others => <>);

      function MPEG_Frame return Frame_Shape is
         Version : constant Natural := B (1) / 8 mod 4;      --  0: MPEG-2.5, 2: MPEG-2, 3: MPEG-1
         Layer   : constant Natural := 4 - B (1) / 2 mod 4;
         Index   : constant Natural := B (2) / 16;
         Rate    : constant Natural := B (2) / 4 mod 4;
         Padding : constant Natural := B (2) / 2 mod 2;
         Result  : Frame_Shape;
         Bits    : Natural;
      begin
         if B (0) /= 16#FF# or else B (1) < 16#E0# or else Version = 1 or else Layer = 4 or else Rate = 3
           or else Index not in Bit_Rates'Range
         then
            return None;
         end if;
         Result.Codec := (case Layer is when 1 => MP1, when 2 => MP2, when others => MP3);
         Result.Rate := Rate_List'[44_100, 48_000, 32_000] (Rate)
           / (case Version is when 3 => 1, when 2 => 2, when others => 4);
         Bits := 1_000 *
           (if Version = 3 then (case Layer is when 1 => Layer_1 (Index), when 2 => Layer_2 (Index),
                                    when others => Layer_3 (Index))
            elsif Layer = 1 then Low_Layer_1 (Index) else Low_Layer_23 (Index));
         Result.Samples := (if Layer = 1 then 384 elsif Layer = 3 and then Version /= 3 then 576 else 1_152);
         Result.Bytes :=
           (if Layer = 1 then 4 * (12 * Bits / Result.Rate + Padding)
            else Result.Samples / 8 * Bits / Result.Rate + Padding);
         Result.Channels := (if B (3) / 64 = 3 then 1 else 2);
         Result.Valid := True;
         return Result;
      end MPEG_Frame;

      function ADTS_Frame return Frame_Shape is
         Profile  : constant Natural := B (2) / 64;
         Rate     : constant Natural := B (2) / 4 mod 16;
         Channels : constant Natural := 4 * (B (2) mod 2) + B (3) / 64;
         Result   : Frame_Shape;
      begin
         if B (0) /= 16#FF# or else B (1) < 16#F0# or else B (1) / 2 mod 4 /= 0 or else Rate > ADTS_Rates'Last then
            return None;
         end if;
         Result.Codec := AAC;
         Result.Header := (if B (1) mod 2 = 1 then 7 else 9);
         Result.Bytes := 2_048 * (B (3) mod 4) + B (4) * 8 + B (5) / 32;
         Result.Blocks := B (6) mod 4 + 1;
         Result.Samples := 1_024 * Result.Blocks;
         Result.Rate := ADTS_Rates (Rate);
         Result.Channels := (if Channels = 7 then 8 else Channels);
         Result.Setup := [Byte ((Profile + 1) * 8 + Rate / 2), Byte (128 * (Rate mod 2) + Channels * 8)];
         Result.Valid := Result.Bytes > Result.Header;
         return Result;
      end ADTS_Frame;

      function AC3_Frame return Frame_Shape is
         Id     : constant Natural := B (5) / 8;
         Code   : constant Natural := B (4) / 64;
         Result : Frame_Shape;
      begin
         if B (0) /= 16#0B# or else B (1) /= 16#77# or else Id > 16 then
            return None;
         elsif Id <= 10 then
            declare
               Size  : constant Natural := B (4) mod 64;
               Mode  : constant Natural := B (6) / 32;
               --  cmixlev, surmixlev and dsurmod come between acmod and lfeon.
               Skip  : constant Natural :=
                 (if Mode = 2 then 2
                  else (if Mode mod 2 = 1 and then Mode /= 1 then 2 else 0) + (if Mode >= 4 then 2 else 0));
               Low   : constant Natural := B (6) / 2 ** (4 - Skip) mod 2;
               Slow  : constant Natural := (if Id > 8 then 2 ** (Id - 8) else 1);
               Kbits : Natural;
            begin
               if Code = 3 or else Size > 37 then
                  return None;
               end if;
               Kbits := AC3_Rates (Size / 2);
               Result.Codec := AC3;
               Result.Rate := Rate_List'[48_000, 44_100, 32_000] (Code);
               Result.Bytes := 2 *
                 (case Code is
                     when 0      => 2 * Kbits,
                     when 1      => 320 * Kbits / 147 + Size mod 2,
                     when others => 3 * Kbits);
               Result.Rate := Result.Rate / Slow;
               Result.Samples := 1_536;
               Result.Channels := AC3_Channels (Mode) + Low;
            end;
         else
            declare
               Mode   : constant Natural := B (4) / 2 mod 8;
               Blocks : constant Natural := B (4) / 16 mod 4;
            begin
               Result.Codec := EAC3;
               Result.Bytes := 2 * (256 * (B (2) mod 8) + B (3) + 1);
               Result.Dependent := B (2) / 64 = 1 or else (B (2) / 64 /= 1 and then B (2) / 8 mod 8 /= 0);
               if B (2) / 64 = 3 or else (Code = 3 and then Blocks = 3) then
                  return None;
               end if;
               --  With fscod 3, the next two bits are fscod2 and there are six blocks.
               Result.Rate := (if Code = 3 then Rate_List'[24_000, 22_050, 16_000] (Blocks)
                               else Rate_List'[48_000, 44_100, 32_000] (Code));
               Result.Samples := 256 * (if Code = 3 then 6 else Rate_List'[1, 2, 3, 6] (Blocks));
               Result.Channels := AC3_Channels (Mode) + B (4) mod 2;
            end;
         end if;
         Result.Valid := True;
         return Result;
      end AC3_Frame;

      function DTS_Frame return Frame_Shape is
         Result : Frame_Shape;
         Mode   : Natural;
         Place  : Natural;

         --  The bit at a place of the header.
         function Bit (Index : Natural) return Natural is (B (Index / 8) / 2 ** (7 - Index mod 8) mod 2);
      begin
         Result.Bytes := Extension_Bytes (Data);
         if Result.Bytes > 0 then
            Result.Codec := DTS;
            Result.Lone := True;
            Result.Valid := True;
            --  Behind the lengths of header and substream: whether what stays the same is told, the clock, and how
            --  long the frame is in units of 512 of its periods.
            Place := (if Bit (42) = 0 then 67 else 75);
            if Bit (Place) = 1 then
               Result.Rate := Rate_List'[32_000, 44_100, 48_000, 0] (2 * Bit (Place + 1) + Bit (Place + 2));
               Result.Samples := 512 * (4 * Bit (Place + 3) + 2 * Bit (Place + 4) + Bit (Place + 5) + 1);
            end if;
            return Result;
         elsif B (0) /= 16#7F# or else B (1) /= 16#FE# or else B (2) /= 16#80# or else B (3) /= 1 then
            return None;
         end if;
         Result.Codec := DTS;
         Result.Samples := 32 * (64 * (B (4) mod 2) + B (5) / 4 + 1);
         Result.Bytes := 4_096 * (B (5) mod 4) + B (6) * 16 + B (7) / 16 + 1;
         Mode := 4 * (B (7) mod 16) + B (8) / 64;
         Result.Rate := DTS_Rates (B (8) / 4 mod 16);
         if Mode > DTS_Channels'Last or else Result.Rate = 0 or else Result.Bytes < 96 or else Result.Samples < 192
         then
            return None;
         end if;
         --  LFF: after SFREQ 4 bits, RATE 5, a fixed bit, DYNF, TIMEF, AUXF, HDCD, EXT_AUDIO_ID 3, EXT_AUDIO and ASPF.
         Result.Channels := DTS_Channels (Mode) + (if B (10) / 2 mod 4 in 1 | 2 then 1 else 0);
         Result.Valid := True;
         return Result;
      end DTS_Frame;

      --  An access unit: four bits of parity and its length in 16-bit words, its time, then a major sync in some, then
      --  a directory with the end of each substream.
      function MLP_Unit return Frame_Shape is
         Result : Frame_Shape;
         Major  : constant Boolean :=
           B (4) = 16#F8# and then B (5) = 16#72# and then B (6) = 16#6F# and then B (7) in 16#BA# | 16#BB#;
         Code   : Natural;
         Parity : Byte := 0;
         Place  : Natural := 0;
         Long   : Boolean := True;
      begin
         Result.Bytes := 2 * (256 * (B (0) mod 16) + B (1));
         if Result.Bytes < 6 then
            return None;
         elsif Major then
            if Data'Length < 21 or else Result.Bytes < 32 or else B (12) /= 16#B7# or else B (13) /= 16#52# then
               return None;
            end if;
            Result.Codec := (if B (7) = 16#BA# then TrueHD else MLP);
            Code := (if B (7) = 16#BA# then B (8) else B (9)) / 16;
            if Code mod 8 > 2 then
               return None;
            end if;
            Result.Rate := (if Code >= 8 then 44_100 else 48_000) * 2 ** (Code mod 8);
            Result.Samples := 40 * 2 ** (Code mod 8);
            Result.Streams := B (20) / 16;
            Result.Valid := Result.Streams > 0;
            return Result;
         elsif Streams = 0 then
            return None;
         end if;
         for Part in 0 .. Streams loop
            --  The first four bytes, then two for each substream, or four when the first bit says so.
            if Place + 2 > Data'Length then
               return None;
            end if;
            if Part > 0 then
               Long := B (Place) >= 128;
            end if;
            for K in 1 .. (if Long then 4 else 2) loop
               if Place >= Data'Length then
                  return None;
               end if;
               Parity := Parity xor Byte (B (Place));
               Place := Place + 1;
            end loop;
         end loop;
         Result.Valid := (Parity / 16 xor Parity mod 16) = 15 and then Result.Bytes >= Place;
         return Result;
      end MLP_Unit;
   begin
      if Data'Length < Least_Bytes (Format) then
         return None;
      end if;
      return (case Format is
                 when MPEG_Audio => MPEG_Frame,
                 when ADTS       => ADTS_Frame,
                 when AC3        => AC3_Frame,
                 when DTS        => DTS_Frame,
                 when MLP_Units  => MLP_Unit);
   end Read_Frame;

   function Extension_Bytes (Data : Byte_Array) return Natural is
      function B (Index : Natural) return Natural is (Natural (Data (Data'First + Byte_Offset (Index))));
   begin
      if Data'Length < 10 or else B (0) /= 16#64# or else B (1) /= 16#58# or else B (2) /= 16#20#
        or else B (3) /= 16#25#
      then
         return 0;
      elsif B (5) / 32 mod 2 = 0 then
         --  8 bits of header length and 16 bits of substream length follow the 2 bits of index and the size flag.
         return 2_048 * (B (6) mod 32) + B (7) * 8 + B (8) / 32 + 1;
      else
         --  12 and 20 bits.
         return 2 ** 19 * (B (6) mod 2) + B (7) * 2 ** 11 + B (8) * 8 + B (9) / 32 + 1;
      end if;
   end Extension_Bytes;

   function Extension_Index (Data : Byte_Array) return Natural is (Natural (Data (Data'First + 5)) / 64);

end Videolib.Internal.MPEG_Audio_Frames;
