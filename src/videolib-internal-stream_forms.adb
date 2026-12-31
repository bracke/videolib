with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Interfaces;
with Videolib.Internal.Audio_Lead;
with Videolib.Internal.Video_Tags;

package body Videolib.Internal.Stream_Forms is

   use Interfaces;
   use type Byte;
   use type Videolib.Tracks.Track_Kind;

   --  The size of a BITMAPINFOHEADER.
   Bitmap_Header : constant := 40;

   --  The bytes of a WAVEFORMATEX before its extension.
   Wave_Header : constant := 18;

   --  The numbers of a header of Speex (its manual, section 7.3): the version, the header's size, the rate, the mode
   --  and its version, the channels, the bit rate, the samples of a frame, whether the rate varies, frames in a packet,
   --  further headers, and two that are not used.
   Speex_Numbers : constant array (1 .. 13) of Unsigned_64 :=
     [1, 80, 16_000, 1, 4, 1, 16#FFFF_FFFF#, 320, 1, 1, 0, 0, 0];

   function Bytes_Of (Vector : Videolib.Tracks.Byte_Vectors.Vector) return Byte_Array is
   begin
      return Result : Byte_Array (1 .. Byte_Offset (Vector.Length)) do
         for K in Result'Range loop
            Result (K) := Vector.Element (Natural (K) - 1);
         end loop;
      end return;
   end Bytes_Of;

   procedure Next_Unit
     (Data : Byte_Array; From : in out Byte_Offset; First, Last : out Byte_Offset; Found : out Boolean)
   is
      --  Where the next start code is; behind the data when there is none.
      function Code_From (Start : Byte_Offset) return Byte_Offset is
         K : Byte_Offset := Start;
      begin
         while K <= Data'Last - 2 loop
            if Data (K + 2) > 1 then
               K := K + 3;
            elsif Data (K) = 0 and then Data (K + 1) = 0 and then Data (K + 2) = 1 then
               return K;
            else
               K := K + 1;
            end if;
         end loop;
         return Data'Last + 1;
      end Code_From;
   begin
      First := Code_From (From) + 3;
      Found := First <= Data'Last;
      if not Found then
         First := Data'Last + 1;
         Last := Data'Last;
         From := Data'Last + 1;
         return;
      end if;
      Last := Code_From (First) - 1;
      From := Last + 1;
      if From <= Data'Last then
         while Last >= First and then Data (Last) = 0 loop
            Last := Last - 1;
         end loop;
      end if;
   end Next_Unit;

   --  An H.264 unit's type.
   function Kind_Of (Unit : Byte_Array) return Natural is
     (if Unit'Length = 0 then 0 else Natural (Unit (Unit'First) mod 32));

   SPS       : constant := 7;
   PPS       : constant := 8;
   Delimiter : constant := 9;
   Filler    : constant := 12;
   Extension : constant := 13;

   --  Sequence parameter sets of other views and of the layers of scalable video.
   Subset_SPS : constant := 15;

   --  Go through the units of a packet that has lengths of Size bytes, or start codes when Size is 0.
   procedure For_Units
     (Data    : Byte_Array;
      Size    : Natural;
      Process : not null access procedure (Unit : Byte_Array);
      Good    : out Boolean)
   is
      From        : Byte_Offset := Data'First;
      First, Last : Byte_Offset;
      Found       : Boolean;
      Length      : Unsigned_64;
   begin
      Good := True;
      if Size = 0 then
         loop
            Next_Unit (Data, From, First, Last, Found);
            exit when not Found;
            if Last >= First then
               Process (Data (First .. Last));
            end if;
         end loop;
         return;
      end if;
      while From <= Data'Last loop
         if Data'Last - From + 1 < Byte_Offset (Size) then
            Good := False;
            return;
         end if;
         Length := 0;
         for K in 0 .. Byte_Offset (Size) - 1 loop
            Length := Length * 256 + Unsigned_64 (Data (From + K));
         end loop;
         From := From + Byte_Offset (Size);
         if Length > Unsigned_64 (Data'Last - From + 1) then
            Good := False;
            return;
         elsif Length > 0 then
            Process (Data (From .. From + Byte_Offset (Length) - 1));
            From := From + Byte_Offset (Length);
         end if;
      end loop;
   end For_Units;

   function Views_Setup (Setup : Byte_Array) return Byte_Offset is
   begin
      for P in Setup'First + 7 .. Setup'Last - 14 loop
         if Setup (P + 4) in 16#6D# | 16#73#
           and then Ada.Streams."=" (Setup (P + 5 .. P + 8), [16#76#, 16#63#, 16#43#, 1])
           and then Setup (P) = 0 and then Setup (P + 1) = 0
           and then 256 * Byte_Offset (Setup (P + 2)) + Byte_Offset (Setup (P + 3)) = Setup'Last - P + 1
         then
            return P;
         end if;
      end loop;
      return Setup'Last + 1;
   end Views_Setup;

   --  Go through the parameter sets of an avcC record, and of the other views' record behind it.
   procedure For_Sets
     (Setup : Byte_Array; Process : not null access procedure (Unit : Byte_Array); Good : out Boolean)
   is
      P     : Byte_Offset := Setup'First + 5;
      Count : Natural;

      --  Whether the setup of other views stands at P, in its box.
      function At_Views return Boolean is (P <= Setup'Last and then P = Views_Setup (Setup));

      procedure Take is
         Length : Byte_Offset;
      begin
         for K in 1 .. Count loop
            if P + 1 > Setup'Last then
               Good := False;
               return;
            end if;
            Length := 256 * Byte_Offset (Setup (P)) + Byte_Offset (Setup (P + 1));
            P := P + 2;
            if Length = 0 or else Length > Setup'Last - P + 1 then
               Good := False;
               return;
            end if;
            Process (Setup (P .. P + Length - 1));
            P := P + Length;
         end loop;
      end Take;
   begin
      Good := Setup'Length >= 7 and then Setup (Setup'First) = 1;
      if not Good then
         return;
      end if;
      Count := Natural (Setup (P) mod 32);
      P := P + 1;
      Take;
      if Good and then P <= Setup'Last then
         Count := Natural (Setup (P));
         P := P + 1;
         Take;
         --  High profiles: four bytes, then the extensions of sequence parameter sets.
         if Good and then P + 3 <= Setup'Last and then not At_Views then
            Count := Natural (Setup (P + 3));
            P := P + 4;
            Take;
         end if;
         if Good and then At_Views then
            Count := Natural (Setup (P + 13) mod 128);
            P := P + 14;
            Take;
            if Good and then P <= Setup'Last then
               Count := Natural (Setup (P));
               P := P + 1;
               Take;
            end if;
         end if;
      else
         Good := False;
      end if;
   end For_Sets;

   --  The exponential Golomb number at the place Index of those that follow the first Skipped bytes of a unit.
   function Number_At (Unit : Byte_Array; Skipped : Byte_Offset; Index : Positive) return Natural is
      At_Bit : Natural := 0;
      Zeros  : Natural;
      Value  : Natural := 0;

      function Bit return Natural is
         Place : constant Byte_Offset := Unit'First + Skipped + Byte_Offset (At_Bit / 8);
      begin
         if Place > Unit'Last then
            return 1;
         end if;
         At_Bit := At_Bit + 1;
         return Natural (Unit (Place) / 2 ** (7 - (At_Bit - 1) mod 8)) mod 2;
      end Bit;
   begin
      for K in 1 .. Index loop
         Zeros := 0;
         while Zeros < 16 and then Bit = 0 loop
            Zeros := Zeros + 1;
         end loop;
         Value := 0;
         for Unused in 1 .. Zeros loop
            Value := 2 * Value + Bit;
         end loop;
         Value := 2 ** Zeros - 1 + Value;
      end loop;
      return Value;
   end Number_At;

   --  Make an avcC record of the parameter sets in Data, which has start codes. The sets that only the other views
   --  of multiview video, or the higher layers of scalable video, need follow in an mvcC or svcC box.
   procedure Make_Record (Data : Byte_Array; Result : in out Byte_Lists.Byte_List; Good : out Boolean) is
      --  Sequence and picture parameter sets, extensions; then those of the other views: sequence, picture.
      Sets       : array (1 .. 5) of Byte_Lists.Byte_List;
      Counts     : array (1 .. 5) of Natural := [others => 0];
      type Id_Set is array (Natural range 0 .. 31) of Boolean;
      Base_Ids   : Id_Set := [others => False];
      View_Ids   : Id_Set := [others => False];
      View_Head  : Byte_Array (1 .. 3) := [others => 0];
      Head       : Byte_Array (1 .. 3) := [others => 0];
      Chroma     : Unsigned_64 := 1;
      Luma_Bits  : Unsigned_64 := 0;
      Other_Bits : Unsigned_64 := 0;

      --  Whether the further sets are of scalable video.
      function Scaled return Boolean is (View_Head (1) in 83 | 86);

      --  chroma_format_idc and the depths stand at the start of the sequence parameter sets of the high profiles.
      procedure Read_Depths (Unit : Byte_Array) is
         At_Bit : Natural := 8 * 4;

         function Bit return Natural is
            Index : constant Byte_Offset := Unit'First + Byte_Offset (At_Bit / 8);
         begin
            if Index > Unit'Last then
               return 1;
            end if;
            At_Bit := At_Bit + 1;
            return Natural (Unit (Index) / 2 ** (7 - (At_Bit - 1) mod 8)) mod 2;
         end Bit;

         function Number return Unsigned_64 is
            Zeros : Natural := 0;
            Value : Unsigned_64 := 0;
         begin
            while Zeros < 32 and then Bit = 0 loop
               Zeros := Zeros + 1;
            end loop;
            for K in 1 .. Zeros loop
               Value := 2 * Value + Unsigned_64 (Bit);
            end loop;
            return 2 ** Zeros - 1 + Value;
         end Number;

         Ignored : Unsigned_64;
      begin
         Ignored := Number;
         Chroma := Number;
         if Chroma = 3 then
            Ignored := Unsigned_64 (Bit);
         end if;
         Luma_Bits := Number;
         Other_Bits := Number;
         pragma Unreferenced (Ignored);
      end Read_Depths;

      procedure Take (Unit : Byte_Array) is
         --  The sequence parameter set that a picture parameter set belongs to, or its own number.
         Set   : constant Natural :=
           (case Kind_Of (Unit) is
               when SPS | Subset_SPS => Number_At (Unit, 4, 1) mod 32,
               when PPS              => Number_At (Unit, 1, 2) mod 32,
               when others           => 0);
         Which : constant Natural :=
           (case Kind_Of (Unit) is
               when SPS        => 1,
               when PPS        => (if View_Ids (Set) and then not Base_Ids (Set) then 5 else 2),
               when Extension  => 3,
               when Subset_SPS => 4,
               when others     => 0);
         Again : Boolean := False;
         P     : Byte_Offset := 1;
      begin
         if Which = 0 or else Unit'Length > 65_535 or else (Which in 1 | 4 and then Unit'Length < 5)
           or else Counts (Which) >= (if Which in 1 | 4 then 31 else 255)
         then
            return;
         end if;
         --  Streams repeat them.
         declare
            Held : constant Byte_Array := Sets (Which).Data;
            Size : Byte_Offset;
         begin
            while P < Held'Last loop
               Size := 256 * Byte_Offset (Held (P)) + Byte_Offset (Held (P + 1));
               Again := Again or else Ada.Streams."=" (Held (P + 2 .. P + 1 + Size), Unit);
               P := P + 2 + Size;
            end loop;
         end;
         if Again then
            return;
         end if;
         if Which = 1 and then Counts (1) = 0 then
            Head := Unit (Unit'First + 1 .. Unit'First + 3);
            if Head (1) not in 66 | 77 | 88 then
               Read_Depths (Unit);
            end if;
         end if;
         if Which = 1 then
            Base_Ids (Set) := True;
         elsif Which = 4 then
            View_Ids (Set) := True;
            if Counts (4) = 0 then
               View_Head := Unit (Unit'First + 1 .. Unit'First + 3);
            end if;
         end if;
         Counts (Which) := Counts (Which) + 1;
         Sets (Which).Add_BE (Unit'Length, 2);
         Sets (Which).Add (Unit);
      end Take;
   begin
      Result.Clear;
      For_Units (Data, 0, Take'Access, Good);
      Good := Counts (1) > 0 and then Counts (2) > 0;
      if not Good then
         return;
      end if;
      Result.Add_BE (1, 1);
      Result.Add (Head);
      Result.Add_BE (16#FF#, 1);
      Result.Add_BE (16#E0# + Unsigned_64 (Counts (1)), 1);
      Result.Add_List (Sets (1));
      Result.Add_BE (Unsigned_64 (Counts (2)), 1);
      Result.Add_List (Sets (2));
      if Head (1) not in 66 | 77 | 88 then
         Result.Add_BE (16#FC# + Chroma mod 4, 1);
         Result.Add_BE (16#F8# + Luma_Bits mod 8, 1);
         Result.Add_BE (16#F8# + Other_Bits mod 8, 1);
         Result.Add_BE (Unsigned_64 (Counts (3)), 1);
         Result.Add_List (Sets (3));
      end if;
      if Counts (4) > 0 and then View_Head (1) in 118 | 128 | 83 | 86 then
         --  An MVCDecoderConfigurationRecord or an SVCDecoderConfigurationRecord (ISO/IEC 14496-15): everything is
         --  there.
         Result.Add_BE (Unsigned_64 (8 + 6 + Sets (4).Length + 1 + Sets (5).Length), 4);
         Result.Add ([(if Scaled then 16#73# else 16#6D#), 16#76#, 16#63#, 16#43#]);
         Result.Add_BE (1, 1);
         Result.Add (View_Head);
         Result.Add_BE ((if Scaled then 16#FF# else 16#BF#), 1);
         Result.Add_BE (Unsigned_64 (Counts (4)), 1);
         Result.Add_List (Sets (4));
         Result.Add_BE (Unsigned_64 (Counts (5)), 1);
         Result.Add_List (Sets (5));
      end if;
   end Make_Record;

   function Leading_Headers (Codec : Codec_Id; Data : Byte_Array) return Byte_Array is
      From        : Byte_Offset := Data'First;
      First, Last : Byte_Offset;
      Found       : Boolean;
      Start       : Byte_Offset := Data'Last + 1;
      Seen        : Boolean := False;

      --  Whether a unit is, or is followed by, picture data.
      function Ends (Code : Byte) return Boolean is
        (case Codec is
            when MPEG1_Video | MPEG2_Video => Code = 16#00# or else Code = 16#B8#,
            when MPEG4_Part2               => Code = 16#B6# or else Code = 16#B3#,
            when others                    => Code not in 16#0E# | 16#0F# | 16#1E# | 16#1F#);

      function Opens (Code : Byte) return Boolean is
        (case Codec is
            when MPEG1_Video | MPEG2_Video => Code = 16#B3#,
            when MPEG4_Part2               => Code = 16#B0# or else Code = 16#B5# or else Code <= 16#2F#,
            when others                    => Code = 16#0F#);

      --  What a decoder can't do without.
      function Counts (Code : Byte) return Boolean is
        (case Codec is
            when MPEG4_Part2 => Code in 16#20# .. 16#2F#,
            when others      => Opens (Code));
   begin
      loop
         Next_Unit (Data, From, First, Last, Found);
         exit when not Found or else Ends (Data (First));
         if Start > Data'Last and then Opens (Data (First)) then
            Start := First - 3;
         end if;
         Seen := Seen or else Counts (Data (First));
      end loop;
      if not Seen or else Start > Data'Last then
         return [1 .. 0 => 0];
      end if;
      return Data (Start .. (if Found then First - 4 else Data'Last));
   end Leading_Headers;

   --  Sound that a WAVEFORMATEX describes.
   procedure Read_Wave (Data : Byte_Array; Result : in out Form) is
      Tag  : Natural;
      Bits : Natural;
   begin
      Result.Wave.Clear;
      Result.Wave.Add (Data);
      if Data'Length < 16 then
         return;
      end if;
      Tag := Natural (Data (Data'First)) + 256 * Natural (Data (Data'First + 1));
      Bits := Natural (Data (Data'First + 14)) + 256 * Natural (Data (Data'First + 15));
      if Tag = 16#FFFE# and then Data'Length >= 26 then
         Tag := Natural (Data (Data'First + 24)) + 256 * Natural (Data (Data'First + 25));
      end if;
      case Tag is
         when 1 =>
            Result.Samples := (if Bits <= 8 then Unsigned else Signed);
         when 3 =>
            Result.Samples := Float;
         when 6 =>
            Result.Samples := A_Law;
         when 7 =>
            Result.Samples := Mu_Law;
         when others =>
            return;
      end case;
      Result.Bits := (if Tag in 6 | 7 then 8 else (Bits + 7) / 8 * 8);
   end Read_Wave;

   --  PCM samples that a name describes.
   procedure Read_PCM (Track : Videolib.Tracks.Track_Info; Tag : String; Setup : Byte_Array; Result : in out Form) is
      Bits : constant Natural := (if Track.Audio.Bits_Known then (Track.Audio.Bits_Per_Sample + 7) / 8 * 8 else 0);

      procedure Set (Samples : PCM_Kind; Size : Natural; Big : Boolean) is
      begin
         Result.Samples := Samples;
         Result.Bits := Size;
         Result.Big_Endian := Big;
      end Set;

      --  The atom "enda" turns the order of bytes round.
      Little : constant Boolean := Setup'Length >= 2 and then Setup (Setup'First + 1) = 1;
   begin
      if Tag = "A_PCM/INT/LIT" then
         Set ((if Bits <= 8 then Unsigned else Signed), Bits, False);
      elsif Tag = "A_PCM/INT/BIG" then
         Set ((if Bits <= 8 then Unsigned else Signed), Bits, True);
      elsif Tag = "A_PCM/FLOAT/IEEE" then
         Set (Float, Bits, False);
      elsif Tag in "alaw" | "FLV 7" then
         Set (A_Law, 8, False);
      elsif Tag in "ulaw" | "FLV 8" then
         Set (Mu_Law, 8, False);
      elsif Tag = "twos" then
         Set (Signed, (if Bits = 0 then 16 else Bits), True);
      elsif Tag = "sowt" then
         Set (Signed, (if Bits = 0 then 16 else Bits), False);
      elsif Tag = "raw " or else Tag = "raw" then
         Set ((if Bits <= 8 then Unsigned else Signed), Natural'Max (Bits, 8), True);
      elsif Tag = "in24" then
         Set (Signed, 24, not Little);
      elsif Tag = "in32" then
         Set (Signed, 32, not Little);
      elsif Tag = "fl32" then
         Set (Float, 32, not Little);
      elsif Tag = "fl64" then
         Set (Float, 64, not Little);
      elsif Tag in "ipcm" | "fpcm" and then Setup'Length >= 6 then
         Set ((if Tag = "ipcm" then Signed else Float), Natural (Setup (Setup'First + 5)),
              Setup (Setup'First + 4) mod 2 = 0);
      elsif Tag'Length >= 4 and then Tag (Tag'First .. Tag'First + 3) = "FLV " then
         Set ((if Bits <= 8 then Unsigned else Signed), Bits, False);
      end if;
   end Read_PCM;

   procedure Describe
     (Track  : Videolib.Tracks.Track_Info;
      First  : Byte_Array;
      Result : in out Form;
      Status : out Status_Code)
   is
      Full  : constant String := Ada.Strings.Unbounded.To_String (Track.Codec_Tag);
      Tag   : constant String := Ada.Strings.Fixed.Trim (Full, Ada.Strings.Right);
      Setup : constant Byte_Array := Bytes_Of (Track.Codec_Private);
      VFW   : constant Boolean := Tag = "V_MS/VFW/FOURCC" and then Setup'Length >= Bitmap_Header;
      Tail  : constant Byte_Array :=
        (if VFW then Setup (Setup'First + Bitmap_Header .. Setup'Last)
         elsif Tag = "V_MS/VFW/FOURCC" then Setup (1 .. 0) else Setup);
      Coded : constant Boolean := Setup'Length >= 3 and then Setup (1) = 0 and then Setup (2) = 0
        and then Setup (3) = 1;
      Wave  : constant Boolean := Ada.Strings.Fixed.Index (Tag, "wFormatTag") = 1 or else Tag = "A_MS/ACM"
        or else (Full'Length = 4 and then Full (Full'First .. Full'First + 1) = "ms" and then Track.Codec = ADPCM);
      Good  : Boolean;
   begin
      Result.Codec := Track.Codec;
      Result.Four_CC := "    ";
      Result.Setup.Clear;
      Result.Wave.Clear;
      Result.Unit_Length := 0;
      Result.Samples := Not_PCM;
      Result.Bits := 0;
      Result.Big_Endian := False;
      Status := Ok;
      if VFW then
         Result.Four_CC := Video_Tags.Tag_Of (Track.Codec_Private);
      elsif Track.Kind = Videolib.Tracks.Video_Track and then Full'Length = 4 then
         Result.Four_CC := Full;
      end if;
      if Wave then
         Read_Wave (Setup, Result);
      end if;
      case Track.Codec is
         when Unknown_Codec | Other_Video | Other_Audio | Other_Subtitle =>
            Status := Unsupported_Codec;
         when GIF_Animation =>
            --  A header and a logical screen.
            Result.Setup.Add (Setup);
            if Setup'Length < 13 then
               Status := Malformed;
            end if;
         when AVC =>
            if Tail'Length >= 7 and then Tail (Tail'First) = 1 then
               Result.Setup.Add (Tail);
               Result.Unit_Length := Natural (Tail (Tail'First + 4) mod 4) + 1;
               declare
                  procedure Nothing (Unit : Byte_Array) is null;
               begin
                  For_Sets (Tail, Nothing'Access, Good);
               end;
            else
               Make_Record (Tail, Result.Setup, Good);
               if not Good then
                  Make_Record (First, Result.Setup, Good);
               end if;
            end if;
            Status := (if Good then Ok else Malformed);
         when MPEG1_Video | MPEG2_Video | MPEG4_Part2 =>
            declare
               Plain : constant Byte_Array :=
                 (if Tag = "mp4v" then Audio_Lead.Specific_Configuration (Setup) else Tail);
               Found : constant Byte_Array := Leading_Headers (Track.Codec, Plain);
            begin
               Result.Setup.Add (if Found'Length > 0 then Found else Leading_Headers (Track.Codec, First));
            end;
         when VC1 =>
            Result.Setup.Add (if Tail'Length >= 4 then Tail else Leading_Headers (VC1, First));
            Status := (if Result.Setup.Length = 0 then Malformed else Ok);
         when AAC =>
            Result.Setup.Add
              (if Tag = "mp4a" then Audio_Lead.Specific_Configuration (Setup)
               elsif Wave then Setup (Byte_Offset'Min (Wave_Header, Setup'Last) + 1 .. Setup'Last)
               else Setup);
            Status := (if Result.Setup.Length < 2 then Malformed else Ok);
         when Opus =>
            if Tag = "Opus" and then Setup'Length >= 11 then
               --  "dOps" has the numbers of OpusHead in the other order of bytes, and no name before them.
               Result.Setup.Add_Text ("OpusHead");
               Result.Setup.Add ([1, Setup (2), Setup (4), Setup (3), Setup (8), Setup (7), Setup (6), Setup (5),
                                  Setup (10), Setup (9)]);
               Result.Setup.Add (Setup (11 .. Setup'Last));
            else
               Result.Setup.Add (Setup);
            end if;
            Status := (if Result.Setup.Length < 19 then Malformed else Ok);
         when FLAC =>
            if Tag = "fLaC" and then Setup'Length > 4 then
               Result.Setup.Add_Text ("fLaC");
               Result.Setup.Add (Setup (5 .. Setup'Last));
            elsif Setup'Length >= 4 and then Setup (1) = Character'Pos ('f') then
               Result.Setup.Add (Setup);
            elsif Setup'Length >= 34 then
               --  STREAMINFO alone, behind a WAVEFORMATEX or not.
               Result.Setup.Add_Text ("fLaC");
               Result.Setup.Add ([16#80#, 0, 0, 34]);
               Result.Setup.Add (Setup (Setup'Last - 33 .. Setup'Last));
            end if;
            Status := (if Result.Setup.Length < 42 then Malformed else Ok);
         when ALAC =>
            Result.Setup.Add (if Tag = "alac" and then Setup'Length >= 28 then Setup (5 .. Setup'Last) else Setup);
            Status := (if Result.Setup.Length < 24 then Malformed else Ok);
         when Speex =>
            if not Wave and then Setup'Length < 80 and then Ada.Strings.Fixed.Index (Tag, "FLV") = 1 then
               --  Flash has no header: its Speex is always wideband with one channel and one frame of 320 samples.
               Result.Setup.Add_Text ("Speex   1.2");
               Result.Setup.Add_Zeros (17);
               for Value of Speex_Numbers loop
                  Result.Setup.Add_LE (Value, 4);
               end loop;
            elsif not Wave then
               Result.Setup.Add (Setup);
            end if;
         when PCM_Audio =>
            if not Wave then
               Read_PCM (Track, (if Full'Length = 4 then Full else Tag), Setup, Result);
            end if;
            Status := (if Result.Samples = Not_PCM or else Result.Bits not in 8 | 16 | 24 | 32 | 64
                       then Unsupported_Feature else Ok);
         when MP1 | MP2 | MP3 | AC3 | EAC3 | DTS | TrueHD | MLP | Raw_Video =>
            null;
         when others =>
            if not Wave then
               Result.Setup.Add (if Coded then Setup else Tail);
            end if;
      end case;
   exception
      when Constraint_Error =>
         Status := Malformed;
   end Describe;

   --  Whether the parameter sets of Item.Setup have this one.
   function Has_Set (Item : Form; Unit : Byte_Array) return Boolean is
      Found : Boolean := False;
      Good  : Boolean;

      procedure Compare (Other : Byte_Array) is
      begin
         Found := Found or else Ada.Streams."=" (Other, Unit);
      end Compare;
   begin
      For_Sets (Item.Setup.Data, Compare'Access, Good);
      return Found and then Good;
   end Has_Set;

   procedure With_Lengths
     (Item   : in out Form;
      Data   : Byte_Array;
      Result : in out Byte_Lists.Byte_List;
      Status : out Status_Code)
   is
      Good : Boolean;

      procedure Take (Unit : Byte_Array) is
         Kind : constant Natural := Kind_Of (Unit);
      begin
         if Kind in Delimiter | Filler then
            return;
         elsif Kind in SPS | PPS | Extension | Subset_SPS and then not Item.Varied then
            if Has_Set (Item, Unit) then
               return;
            end if;
            Item.Varied := True;
         end if;
         Result.Add_BE (Unit'Length, 4);
         Result.Add (Unit);
      end Take;
   begin
      Result.Clear;
      For_Units (Data, Item.Unit_Length, Take'Access, Good);
      Status := (if Good and then Result.Length > 0 then Ok else Malformed);
   end With_Lengths;

   procedure With_Start_Codes
     (Item : Form; Data : Byte_Array; Key : Boolean; Result : in out Byte_Lists.Byte_List; Status : out Status_Code)
   is
      Good   : Boolean;
      Has    : Boolean := False;
      Pasted : Boolean := False;

      procedure Look (Unit : Byte_Array) is
      begin
         Has := Has or else Kind_Of (Unit) = SPS;
      end Look;

      procedure Add (Unit : Byte_Array) is
      begin
         Result.Add ([0, 0, 0, 1]);
         Result.Add (Unit);
      end Add;

      procedure Take (Unit : Byte_Array) is
         Kind : constant Natural := Kind_Of (Unit);
      begin
         if Kind = Delimiter then
            return;
         end if;
         --  Parameter sets stand before everything but the delimiter.
         if Key and then not Has and then not Pasted then
            Pasted := True;
            For_Sets (Item.Setup.Data, Add'Access, Good);
         end if;
         Add (Unit);
      end Take;
   begin
      Result.Clear;
      For_Units (Data, Item.Unit_Length, Look'Access, Good);
      if not Good then
         Status := Malformed;
         return;
      end if;
      --  Any kind of slice may follow.
      Result.Add ([0, 0, 0, 1, Delimiter, 16#F0#]);
      For_Units (Data, Item.Unit_Length, Take'Access, Good);
      Status := (if Good and then Result.Length > 6 then Ok else Malformed);
   end With_Start_Codes;

   function Same (Left, Right : Form) return Boolean is

      --  The parameter sets alone: what else an avcC says follows from them, and may be left out.
      function Sets_Of (Setup : Byte_Array) return Byte_Array is
         All_Sets : Byte_Lists.Byte_List;
         Good     : Boolean;

         procedure Take (Unit : Byte_Array) is
         begin
            Byte_Lists.Add (All_Sets, [Byte (Unit'Length / 256), Byte (Unit'Length mod 256)]);
            Byte_Lists.Add (All_Sets, Unit);
         end Take;
      begin
         For_Sets (Setup, Take'Access, Good);
         return (if Good then All_Sets.Data else Setup);
      end Sets_Of;

      --  An AudioSpecificConfig without the extension behind it, which transport streams cannot state.
      function Core_Of (Setup : Byte_Array) return Byte_Array is
        (if Setup'Length = 5 and then Setup (Setup'First + 2) = 16#56# and then Setup (Setup'First + 3) = 16#E5#
         then Setup (Setup'First .. Setup'First + 1) else Setup);
   begin
      return Left.Codec = Right.Codec and then Left.Samples = Right.Samples and then Left.Bits = Right.Bits
        and then Left.Big_Endian = Right.Big_Endian
        and then (case Left.Codec is
                     when AVC    => Ada.Streams."=" (Sets_Of (Left.Setup.Data), Sets_Of (Right.Setup.Data)),
                     when AAC    => Ada.Streams."=" (Core_Of (Left.Setup.Data), Core_Of (Right.Setup.Data)),
                     when others => Ada.Streams."=" (Left.Setup.Data, Right.Setup.Data))
        --  Frames of these say everything themselves, and not every container has a WAVEFORMATEX beside them.
        and then (Left.Setup.Length > 0
                  or else Left.Codec in MP1 | MP2 | MP3 | AC3 | EAC3 | DTS | TrueHD | AMR_NB | AMR_WB
                  or else Ada.Streams."=" (Left.Wave.Data, Right.Wave.Data));
   end Same;

end Videolib.Internal.Stream_Forms;
