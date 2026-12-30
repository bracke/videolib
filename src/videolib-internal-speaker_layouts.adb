with Interfaces;

package body Videolib.Internal.Speaker_Layouts is

   use Audiolib.Descriptions;
   use Interfaces;
   use type Byte;
   use type Byte_Offset;

   --  Layouts are written with a letter for each channel.
   function Position_Of (Letter : Character) return Speaker_Position is
     (case Letter is
         when 'O' => Mono,
         when 'L' => Front_Left,
         when 'R' => Front_Right,
         when 'C' => Front_Center,
         when 'F' => Low_Frequency,
         when 'G' => Low_Frequency_2,
         when 'B' => Back_Left,
         when 'D' => Back_Right,
         when 'M' => Back_Center,
         when 'S' => Side_Left,
         when 'T' => Side_Right,
         when 'l' => Front_Left_Of_Center,
         when 'r' => Front_Right_Of_Center,
         when 'W' => Front_Wide_Left,
         when 'X' => Front_Wide_Right,
         when 'h' => Top_Front_Left,
         when 'j' => Top_Front_Center,
         when 'k' => Top_Front_Right,
         when 'u' => Top_Side_Left,
         when 'v' => Top_Side_Right,
         when 't' => Top_Center,
         when 'x' => Top_Back_Left,
         when 'y' => Top_Back_Center,
         when 'z' => Top_Back_Right,
         when 'p' => Bottom_Front_Left,
         when 'o' => Bottom_Front_Center,
         when 'q' => Bottom_Front_Right,
         when others => Unassigned);

   --  The layout tags of the Core Audio Format specification, by their upper 16 bits. Surround loudspeakers are
   --  the back ones, or the side ones where the layout has others behind them.
   function Tag_Layout (Tag : Natural) return String is
     (case Tag is
         when 100             => "O",
         when 101 | 102 | 103 | 105 | 106 => "LR",
         when 108 | 132       => "LRBD",
         when 109 | 118       => "LRBDC",
         when 110             => "LRBDCM",
         when 111             => "LRBDCMST",
         when 112             => "LRBDhkxz",
         when 113             => "LRC",
         when 114             => "CLR",
         when 115             => "LRCM",
         when 116             => "CLRM",
         when 117             => "LRCBD",
         when 119             => "LCRBD",
         when 120             => "CLRBD",
         when 121             => "LRCFBD",
         when 122             => "LRBDCF",
         when 123             => "LCRBDF",
         when 124             => "CLRBDF",
         when 125             => "LRCFSTM",
         when 126             => "LRCFBDlr",
         when 127             => "ClrLRBDF",
         when 128             => "LRCFSTBD",
         when 129             => "LRBDCFlr",
         when 131             => "LRM",
         when 133             => "LRF",
         when 134             => "LRFM",
         when 135             => "LRFBD",
         when 136             => "LRCF",
         when 137             => "LRCFM",
         when 138             => "LRBDF",
         when 139             => "LRSTCM",
         when 140             => "LRSTCBD",
         when 141             => "CLRSTM",
         when 142             => "CLRSTMF",
         when 143             => "CLRSTBD",
         when 144             => "CLRSTBDM",
         when 145             => "LRCjSTBDhkWXMMFG",
         when others          => "");

   --  The channel configurations of ISO/IEC 23001-8.
   function Configured (Index : Natural) return String is
     (case Index is
         when 1      => "O",
         when 2      => "LR",
         when 3      => "CLR",
         when 4      => "CLRM",
         when 5      => "CLRBD",
         when 6      => "CLRBDF",
         when 7      => "ClrLRBDF",
         when 9      => "LRM",
         when 10     => "LRBD",
         when 11     => "CLRSTMF",
         when 12     => "CLRSTBDF",
         when 13     => "ClrLRSTBDMFGjhkuvtxzyopq",
         when 14     => "CLRBDFhk",
         when others => "");

   --  The loudspeakers of ISO/IEC 23001-8, from 0: those of the direct surround channels, 11 and 12, have no letter.
   Speakers : constant String := "LRCFSTlrBDM--STWXhkjxzyuvtGpqouv";

   function U16 (Data : Byte_Array; At_Byte : Byte_Offset) return Natural is
     (Natural (Data (Data'First + At_Byte)) * 256 + Natural (Data (Data'First + At_Byte + 1)));

   function U32 (Data : Byte_Array; At_Byte : Byte_Offset) return Unsigned_32 is
     (Shift_Left (Unsigned_32 (U16 (Data, At_Byte)), 16) or Unsigned_32 (U16 (Data, At_Byte + 2)));

   --  Take a layout written in letters.
   procedure Set (Letters : String; Channels : Natural; Positions : out Position_Array; Known : out Boolean) is
   begin
      Positions := [others => Unassigned];
      Known := Channels > 0 and then Channels <= Positions'Last and then Letters'Length = Channels;
      if Known then
         for K in 1 .. Channels loop
            Positions (K) := Position_Of (Letters (Letters'First + K - 1));
         end loop;
      end if;
   end Set;

   procedure Read_QuickTime
     (Data      : Byte_Array;
      Channels  : Natural;
      Positions : out Position_Array;
      Known     : out Boolean)
   is
      --  Version and flags, the tag, the bitmap and the number of descriptions; a description is a label, flags and
      --  three coordinates.
      Fixed : constant := 16;
      Each  : constant := 20;

      Behind : Boolean := False;

      function Label (K : Positive) return Unsigned_32 is (U32 (Data, Fixed + Each * Byte_Offset (K - 1)));

      function Labelled (Value : Unsigned_32) return Speaker_Position is
        (case Value is
            when 5       => (if Behind then Side_Left else Back_Left),
            when 6       => (if Behind then Side_Right else Back_Right),
            when 1 .. 4 | 7 .. 18 => Speaker_Position'Val (Value - 1),
            when 33      => Back_Left,
            when 34      => Back_Right,
            when 35      => Front_Wide_Left,
            when 36      => Front_Wide_Right,
            when 37      => Low_Frequency_2,
            when 38      => Front_Left,
            when 39      => Front_Right,
            when 42      => Mono,
            when 44      => Back_Center,
            when others  => Unassigned);
   begin
      Positions := [others => Unassigned];
      Known := False;
      if Data'Length < Fixed or else Channels = 0 or else Channels > Positions'Last then
         return;
      end if;
      case U32 (Data, 4) is
         when 0 =>
            if U32 (Data, 12) = Unsigned_32 (Channels) and then (Data'Length - Fixed) / Each >= Channels then
               Behind := (for some K in 1 .. Channels => Label (K) in 33 | 34);
               for K in 1 .. Channels loop
                  Positions (K) := Labelled (Label (K));
               end loop;
               Known := True;
            end if;
         when 16#1_0000# =>
            Positions := Positions_Of_Mask (U32 (Data, 8), Channels);
            Known := (for all K in 1 .. Channels => Positions (K) /= Unassigned);
            if not Known then
               Positions := [others => Unassigned];
            end if;
         when others =>
            Set (Tag_Layout (U16 (Data, 4)), Channels, Positions, Known);
      end case;
   end Read_QuickTime;

   procedure Read_ISO
     (Data      : Byte_Array;
      Channels  : Natural;
      Positions : out Position_Array;
      Known     : out Boolean)
   is
      Place : Byte_Offset := 4;     --  behind version and flags
      Newer : Boolean;

      function Left return Byte_Count is (Byte_Count'Max (0, Byte_Count (Data'Length) - Byte_Count (Place)));

      --  The next byte; the caller looks at Left first.
      function Next return Natural is
         Value : constant Natural := Natural (Data (Data'First + Place));
      begin
         Place := Place + 1;
         return Value;
      end Next;

      --  A loudspeaker for each channel.
      procedure Read_Each is
         Speaker : Natural;
      begin
         for K in 1 .. Channels loop
            if Left < 1 then
               Positions := [others => Unassigned];
               return;
            end if;
            Speaker := Next;
            if Speaker = 126 then
               Place := Place + 3;     --  angles, which name no loudspeaker
            elsif Speaker in 11 | 12 then
               Positions (K) := (if Speaker = 11 then Surround_Direct_Left else Surround_Direct_Right);
            elsif Speaker < Speakers'Length then
               Positions (K) := Position_Of (Speakers (Speakers'First + Speaker));
            end if;
         end loop;
         Known := Place <= Data'Length;
         if not Known then
            Positions := [others => Unassigned];
         end if;
      end Read_Each;

      Layout  : Natural;
      Options : Natural := 1;
   begin
      Positions := [others => Unassigned];
      Known := False;
      if Channels = 0 or else Channels > Positions'Last or else Left < 4 or else Data (Data'First) > 1 then
         return;
      end if;
      Newer := Data (Data'First) = 1;
      --  The structure: channels, objects or both. Version 1 has it in the upper half, then the number of all channels.
      if (Next / (if Newer then 16 else 1)) mod 2 = 0 then
         return;
      end if;
      if Newer and then Next /= Channels then
         return;
      end if;
      Layout := Next;
      if Layout = 0 then
         if not Newer or else (Left >= 1 and then Next = Channels) then
            Read_Each;
         end if;
         return;
      end if;
      if Newer then
         if Left < 1 then
            return;
         end if;
         Options := Next;
         if (Options / 2) mod 8 /= 0 then
            return;     --  another order than that of the configuration
         end if;
      end if;
      declare
         All_Of : constant String := Configured (Layout);
         Used   : String (1 .. All_Of'Length);
         Count  : Natural := 0;
         Map    : Unsigned_64 := 0;
      begin
         if Options mod 2 = 1 then
            if Left < 8 then
               return;
            end if;
            for K in 1 .. 8 loop
               Map := Shift_Left (Map, 8) or Unsigned_64 (Next);
            end loop;
         end if;
         for K in All_Of'Range loop
            if (Shift_Right (Map, K - All_Of'First) and 1) = 0 then
               Count := Count + 1;
               Used (Count) := All_Of (K);
            end if;
         end loop;
         Set (Used (1 .. Count), Channels, Positions, Known);
      end;
   end Read_ISO;

end Videolib.Internal.Speaker_Layouts;
