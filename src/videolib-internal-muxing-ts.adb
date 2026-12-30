with Interfaces;

package body Videolib.Internal.Muxing.TS is

   use Interfaces;
   use type Ada.Containers.Count_Type;
   use type Byte;
   use type Byte_Offset;
   use type Videolib.Tracks.Track_Kind;

   subtype List_Type is Byte_Lists.Byte_List;

   Base : constant Videolib.Timestamps.Time_Base := (1, 90_000);

   --  Packets arrive so long before they are decoded.
   Ahead : constant Tick := 63_000;

   --  The longest time between two clock references and between two copies of the tables (90 ms; H.222.0 allows 100).
   Clock_Step : constant Tick := 8_100;

   --  The numbers of the program's tables and streams.
   Map_PID   : constant := 16#1000#;
   First_PID : constant := 16#0100#;

   Most_Tracks : constant := 32;

   --  An AudioSpecificConfig (ISO/IEC 14496-3 section 1.6.2.1) as far as an ADTS header can tell it.
   type AAC_Setup is record
      Valid    : Boolean := False;
      Profile  : Natural := 0;
      Rate     : Natural := 0;
      Channels : Natural := 0;
   end record;

   function Read_Setup (Track : Stream) return AAC_Setup is
      Setup : List_Type renames Track.Form.Setup;
      Place : Natural := 0;

      function Bits (Count : Positive) return Natural is
         Value : Natural := 0;
         Where : Byte_Offset;
      begin
         for K in 1 .. Count loop
            Where := Setup.Data'First + Byte_Offset (Place / 8);
            Value := 2 * Value
              + (if Where > Setup.Length then 0
                 else Natural (Setup.Data (Where)) / 2 ** (7 - Place mod 8) mod 2);
            Place := Place + 1;
         end loop;
         return Value;
      end Bits;

      Result : AAC_Setup;
      Kind   : Natural;
      Other  : Natural;
   begin
      if Setup.Length < 2 then
         return Result;
      end if;
      Kind := Bits (5);
      Result.Rate := Bits (4);
      Result.Channels := (if Result.Rate = 15 then 0 else Bits (4));
      if Kind in 5 | 29 and then Result.Rate < 15 then
         --  The extension is found by decoders themselves.
         Other := Bits (4);
         if Other = 15 then
            Other := Bits (24);
         end if;
         Kind := Bits (5);
      end if;
      --  A frame of 960 samples can't be told.
      Other := Bits (1);
      Result.Profile := Kind - 1;
      Result.Valid := Kind in 1 .. 4 and then Result.Rate <= 12 and then Result.Channels in 1 .. 7 and then Other = 0;
      return Result;
   end Read_Setup;

   function Support (Track : Stream) return Status_Code is
   begin
      case Track.Form.Codec is
         when AVC | MPEG1_Video | MPEG2_Video | MPEG4_Part2 | MP2 | MP3 | AC3 | EAC3 | DTS | TrueHD | PGS_Subtitle =>
            return Ok;
         when VC1 =>
            return (if Track.Form.Setup.Length = 4 then Unsupported_Codec else Ok);
         when AAC =>
            return (if Read_Setup (Track).Valid then Ok else Unsupported_Feature);
         when DVB_Subtitle =>
            return (if Track.Info.Codec_Private.Length in 4 | 5 then Ok else Unsupported_Feature);
         when others =>
            return Unsupported_Codec;
      end case;
   end Support;

   --  The check of H.222.0 annex A.
   function Check_Of (Data : Byte_Array) return Unsigned_32 is
      Value : Unsigned_32 := 16#FFFF_FFFF#;
   begin
      for B of Data loop
         Value := Value xor Shift_Left (Unsigned_32 (B), 24);
         for K in 1 .. 8 loop
            Value := (if (Value and 16#8000_0000#) /= 0 then Shift_Left (Value, 1) xor 16#04C1_1DB7#
                      else Shift_Left (Value, 1));
         end loop;
      end loop;
      return Value;
   end Check_Of;

   --  Cut a piece into transport packets.
   --  @param Counter The continuity counter of the stream.
   --  @param Data What they carry; nothing for a packet with only a clock reference.
   --  @param Clock The program clock reference of the first one; negative when it has none.
   --  @param Key Whether decoding can start at it.
   procedure Cut
     (Target  : in out Videolib.Outputs.Output;
      PID     : Natural;
      Counter : in out Natural;
      Data    : List_Type;
      Clock   : Tick;
      Key     : Boolean;
      Status  : out Status_Code)
   is
      Result : List_Type;

      procedure Split (Bytes : Byte_Array) is
         Next  : Byte_Offset := Bytes'First;
         First : Boolean := True;
         Left  : Byte_Offset;
         Field : Byte_Offset;          --  the bytes of the adaptation field
         Taken : Byte_Offset;
         Flags : Unsigned_64;
         Start : Byte_Offset;
      begin
         loop
            Left := Bytes'Last - Next + 1;
            Flags := (if First and then Key then 16#40# else 0) + (if First and then Clock >= 0 then 16#10# else 0);
            Field := (if First and then Clock >= 0 then 8 elsif Flags /= 0 then 2 else 0);
            Taken := Byte_Offset'Min (Left, 184 - Field);
            Field := 184 - Taken;
            Result.Add_LE (16#47#, 1);
            Result.Add_BE ((if First and then Left > 0 then 16#4000# else 0) + Unsigned_64 (PID), 2);
            if Left > 0 then
               Counter := (Counter + 1) mod 16;
            end if;
            Result.Add_LE ((if Field > 0 then 16#20# else 0) + (if Left > 0 then 16#10# else 0)
                           + Unsigned_64 (Counter), 1);
            if Field > 0 then
               Result.Add_LE (Unsigned_64 (Field) - 1, 1);
               Start := Result.Length;
               if Field > 1 then
                  Result.Add_LE (Flags, 1);
                  if First and then Clock >= 0 then
                     --  33 bits of 90 kHz, 6 reserved ones, and 9 of 27 MHz.
                     Result.Add_BE (Unsigned_64 (Clock mod 2 ** 33) * 2 ** 15 + 16#7E00#, 6);
                  end if;
                  Result.Add ([1 .. Field - 1 - (Result.Length - Start) => 16#FF#]);
               end if;
            end if;
            if Taken > 0 then
               Result.Add (Bytes (Next .. Next + Taken - 1));
            end if;
            Next := Next + Taken;
            First := False;
            exit when Next > Bytes'Last;
         end loop;
      end Split;
   begin
      if Data.Length = 0 then
         Split ([1 .. 0 => 0]);
      else
         Data.Read (Split'Access);
      end if;
      Send (Target, Result, Status);
   end Cut;

   --  Write a table as one section.
   procedure Put_Table
     (Item    : in out TS_Muxer;
      Target  : in out Videolib.Outputs.Output;
      Counter : Natural;
      PID     : Natural;
      Table   : Natural;
      Data    : List_Type;
      Status  : out Status_Code)
   is
      Section : List_Type;
      Whole   : List_Type;
   begin
      Section.Add_LE (Unsigned_64 (Table), 1);
      --  Behind the length: the program or stream number, the version, two section numbers, and the check.
      Section.Add_BE (16#B000# + Unsigned_64 (Data.Length) + 9, 2);
      Section.Add_BE (1, 2);
      Section.Add ([16#C1#, 0, 0]);
      Section.Add_List (Data);
      Section.Add_BE (Unsigned_64 (Check_Of (Section.Data)), 4);
      Whole.Add_Zeros (1);
      Whole.Add_List (Section);
      if Whole.Length mod 184 /= 0 then
         Whole.Add ([1 .. 184 - Whole.Length mod 184 => 16#FF#]);
      end if;
      Cut (Target, PID, Item.Counters (Counter), Whole, -1, False, Status);
   end Put_Table;

   procedure Put_Tables (Item : in out TS_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code) is
      Programs : List_Type;
      Map      : List_Type;
      Words    : List_Type;

      procedure Register (Name : String) is
      begin
         Words.Add ([5, Name'Length]);
         Words.Add_Text (Name);
      end Register;
   begin
      Programs.Add_BE (1, 2);
      Programs.Add_BE (16#E000# + Map_PID, 2);
      Put_Table (Item, Target, 0, 0, 0, Programs, Status);
      if Status /= Ok then
         return;
      end if;
      Map.Add_BE (16#E000# + First_PID + Unsigned_64 (Item.Clock_Of) - 1, 2);
      if Item.Disc then
         Map.Add_BE (16#F006#, 2);
         Map.Add ([5, 4]);
         Map.Add_Text ("HDMV");
      else
         Map.Add_BE (16#F000#, 2);
      end if;
      for K in 1 .. Item.Tracks.Last_Index loop
         declare
            Track    : Stream renames Item.Tracks (K).all;
            Language : constant String := Language_Of (Track);
            Kind     : Unsigned_64 := 6;
         begin
            Words.Clear;
            case Track.Form.Codec is
               when MPEG1_Video  => Kind := 1;
               when MPEG2_Video  => Kind := 2;
               when MPEG4_Part2  => Kind := 16#10#;
               when AVC          => Kind := 16#1B#;
               when VC1          =>
                  Kind := 16#EA#;
                  Register ("VC-1");
               when MP2 | MP3    =>
                  Kind := (if Track.Info.Audio.Sample_Rate in 1 .. 31_999 then 4 else 3);
               when AAC          => Kind := 16#0F#;
               when AC3          =>
                  Kind := 16#81#;
                  Register ("AC-3");
               when EAC3         =>
                  Kind := 16#87#;
                  Register ("EAC3");
               when TrueHD       => Kind := 16#83#;
               when DTS          =>
                  if Item.Disc then
                     Kind := 16#82#;
                  else
                     Register ("DTS1");
                  end if;
               when PGS_Subtitle => Kind := 16#90#;
               when DVB_Subtitle =>
                  Words.Add ([16#59#, 8]);
                  Words.Add_Text (Language);
                  declare
                     Pages : Videolib.Tracks.Byte_Vectors.Vector renames Track.Info.Codec_Private;
                  begin
                     Words.Add ([1 => (if Pages.Length > 4 then Pages (4) else 16#10#)]);
                     for P in 0 .. 3 loop
                        Words.Add ([1 => Pages (P)]);
                     end loop;
                  end;
               when others       => null;
            end case;
            if Language /= "und" and then Track.Form.Codec /= DVB_Subtitle then
               Words.Add ([16#0A#, 4]);
               Words.Add_Text (Language);
               Words.Add_Zeros (1);
            end if;
            Map.Add_LE (Kind, 1);
            Map.Add_BE (16#E000# + First_PID + Unsigned_64 (K) - 1, 2);
            Map.Add_BE (16#F000# + Unsigned_64 (Words.Length), 2);
            if Words.Length > 0 then
               Map.Add_List (Words);
            end if;
         end;
      end loop;
      Put_Table (Item, Target, 1, Map_PID, 2, Map, Status);
   end Put_Tables;

   overriding procedure Start
     (Item   : in out TS_Muxer;
      Target : in out Videolib.Outputs.Output;
      About  : Movie;
      Tracks : Stream_Vectors.Vector;
      Status : out Status_Code)
   is
      pragma Unreferenced (About, Target);
      Least : Tick := 0;
   begin
      Item.Tracks := Tracks;
      Item.Counters.Clear;
      Item.Counters.Append (15, Ada.Containers.Count_Type (Tracks.Last_Index + 2));
      Item.Has_Clock := False;
      Item.Clock_Of := 1;
      Item.Disc := False;
      for K in reverse 1 .. Tracks.Last_Index loop
         Least :=
           Tick'Min (Least, Convert (Tracks (K).First_DTS - Tracks (K).Lead, Videolib.Timestamps.Nanoseconds, Base));
         Item.Disc := Item.Disc or else Tracks (K).Form.Codec in TrueHD | PGS_Subtitle;
         if Tracks (K).Info.Kind = Videolib.Tracks.Audio_Track
           and then Tracks (Item.Clock_Of).Info.Kind /= Videolib.Tracks.Video_Track
         then
            Item.Clock_Of := K;
         elsif Tracks (K).Info.Kind = Videolib.Tracks.Video_Track then
            Item.Clock_Of := K;
         end if;
      end loop;
      --  No time may be negative, nor the clock that runs ahead.
      Item.Shift := 2 * Ahead - Least;
      Status := (if Tracks.Last_Index > Most_Tracks then Over_Limit else Ok);
   end Start;

   overriding procedure Put
     (Item   : in out TS_Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      Track   : Stream renames Item.Tracks (Index).all;
      Info    : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      Lead    : constant Tick := Convert (Track.Lead, Videolib.Timestamps.Nanoseconds, Base);
      PTS     : constant Tick := Convert (Info.PTS.Value, Info.Time_Base, Base) - Lead;
      DTS     : constant Tick := Tick'Min (Convert (Info.DTS.Value, Info.Time_Base, Base) - Lead, PTS);
      Picture : constant Boolean := Track.Info.Kind = Videolib.Tracks.Video_Track;
      Key     : constant Boolean := Picture and then Info.Random_Access;
      Now     : Tick := DTS - Ahead;
      Clock   : Tick := -1;
      Nothing : List_Type;

      procedure Add_Time (Head : in out List_Type; Mark : Unsigned_64; Value : Tick) is
         T : constant Unsigned_64 := Unsigned_64 ((Value + Item.Shift) mod 2 ** 33);
      begin
         Head.Add_LE (Mark * 16 + T / 2 ** 30 * 2 + 1, 1);
         Head.Add_BE (T / 2 ** 15 mod 2 ** 15 * 2 + 1, 2);
         Head.Add_BE (T mod 2 ** 15 * 2 + 1, 2);
      end Add_Time;

      --  Write a PES packet.
      procedure Put_Piece (Data : List_Type) is
         Whole : List_Type;
         Code  : constant Unsigned_64 :=
           (case Track.Form.Codec is
               when VC1                       => 16#FD#,
               when AAC | MP2 | MP3           => 16#C0# + Unsigned_64 (Index - 1) mod 32,
               when others                    => (if Picture then 16#E0# + Unsigned_64 (Index - 1) mod 16 else 16#BD#));
         Times : constant Unsigned_64 := (if PTS = DTS then 5 else 10);
         Extra : constant Unsigned_64 := (if Code = 16#FD# then 3 else 0);
         Size  : constant Unsigned_64 := Unsigned_64 (Data.Length) + 3 + Times + Extra;
      begin
         if Size > 65_535 and then not Picture then
            Status := Over_Limit;
            return;
         end if;
         Whole.Add_BE (16#0000_0100# + Code, 4);
         Whole.Add_BE ((if Size > 65_535 then 0 else Size), 2);
         Whole.Add_LE (16#84#, 1);
         Whole.Add_LE ((if Times = 5 then 16#80# else 16#C0#) + (if Extra > 0 then 1 else 0), 1);
         Whole.Add_LE (Times + Extra, 1);
         Add_Time (Whole, (if Times = 5 then 2 else 3), PTS);
         if Times = 10 then
            Add_Time (Whole, 1, DTS);
         end if;
         if Extra > 0 then
            --  The extension that names VC-1 (SMPTE RP 227): stream_id_extension 55 hexadecimal.
            Whole.Add ([16#0F#, 16#81#, 16#55#]);
         end if;
         Whole.Add_List (Data);
         Cut (Target, First_PID + Index - 1, Item.Counters (Index + 1), Whole,
              (if Index = Item.Clock_Of then Clock else -1), Key, Status);
         if Index = Item.Clock_Of then
            Clock := -1;
         end if;
      end Put_Piece;

      procedure Store (Data : Byte_Array) is
         Piece : List_Type;
      begin
         if Picture then
            Add_With_Headers (Track, Data, Info.Random_Access, Piece, Status);
         elsif Track.Form.Codec = AAC then
            declare
               Setup : constant AAC_Setup := Read_Setup (Track);
               Size  : constant Unsigned_64 := Data'Length + 7;
            begin
               if Size > 8_191 then
                  Status := Over_Limit;
                  return;
               end if;
               --  ISO/IEC 14496-3 section 1.A.2.2: sync word, no check, the setup, the length, a full buffer.
               Piece.Add_BE (16#FFF1#, 2);
               Piece.Add_BE
                 (Unsigned_64 (Setup.Profile) * 2 ** 38 + Unsigned_64 (Setup.Rate) * 2 ** 34
                  + Unsigned_64 (Setup.Channels) * 2 ** 30 + Size * 2 ** 13 + 16#7FF# * 4, 5);
               Piece.Add (Data);
            end;
         elsif Track.Form.Codec = DVB_Subtitle and then Data'Length > 0 and then Data (Data'First) = 16#0F# then
            Piece.Add ([16#20#, 0]);
            Piece.Add (Data);
            Piece.Add ([1 => 16#FF#]);
         elsif Track.Form.Codec = PGS_Subtitle then
            --  Each segment has a packet of its own.
            declare
               Next : Byte_Offset := Data'First;
               Last : Byte_Offset;
            begin
               while Next + 2 <= Data'Last and then Status = Ok loop
                  Last := Next + 2 + 256 * Byte_Offset (Data (Next + 1)) + Byte_Offset (Data (Next + 2));
                  if Last > Data'Last then
                     Status := Malformed;
                     return;
                  end if;
                  Piece.Clear;
                  Piece.Add (Data (Next .. Last));
                  Put_Piece (Piece);
                  Next := Last + 1;
               end loop;
            end;
            return;
         else
            Piece.Add (Data);
         end if;
         if Status = Ok and then Piece.Length > 0 then
            Put_Piece (Piece);
         end if;
      end Store;
   begin
      Status := Ok;
      if not Item.Has_Clock then
         Item.Has_Clock := True;
         Item.Clock := Now;
         Item.Tables := Now;
         Clock := Now + Item.Shift;
         Put_Tables (Item, Target, Status);
      else
         Now := Tick'Max (Now, Item.Clock);
         --  References and tables go on in a time without packets, but not for hours.
         if Now - Item.Clock > 1_000 * Clock_Step then
            Item.Clock := Now - 1_000 * Clock_Step;
         end if;
         while Status = Ok and then Now - Item.Clock > Clock_Step loop
            Item.Clock := Item.Clock + Clock_Step;
            Item.Tables := Item.Clock;
            Put_Tables (Item, Target, Status);
            if Status = Ok then
               Cut (Target, First_PID + Item.Clock_Of - 1, Item.Counters (Item.Clock_Of + 1), Nothing,
                    Item.Clock + Item.Shift, False, Status);
            end if;
         end loop;
         if Status = Ok and then Key and then Now > Item.Tables then
            Item.Tables := Now;
            Put_Tables (Item, Target, Status);
         end if;
         if Index = Item.Clock_Of and then Now > Item.Clock then
            Item.Clock := Now;
            Clock := Now + Item.Shift;
         end if;
      end if;
      if Status = Ok and then Clock >= 0 and then Index /= Item.Clock_Of then
         Cut (Target, First_PID + Item.Clock_Of - 1, Item.Counters (Item.Clock_Of + 1), Nothing, Clock, False, Status);
         Clock := -1;
      end if;
      if Status = Ok then
         Videolib.Packets.Read_Payload (Packet, Store'Access);
      end if;
   end Put;

   overriding procedure Finish
     (Item : in out TS_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code)
   is
      pragma Unreferenced (Target);
   begin
      Item.Has_Clock := False;
      Status := Ok;
   end Finish;

end Videolib.Internal.Muxing.TS;
