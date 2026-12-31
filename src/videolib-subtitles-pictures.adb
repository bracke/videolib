with Ada.Unchecked_Deallocation;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Subtitles.Pictures.Blu_Ray;
with Videolib.Subtitles.Pictures.DVB;
with Videolib.Subtitles.Pictures.DVD;
with Videolib.Timestamps;

package body Videolib.Subtitles.Pictures is

   use type Byte;

   use Ada.Strings.Unbounded;
   use type Ada.Containers.Count_Type;
   use type Videolib.Tracks.Track_Kind;

   package Budgets renames Videolib.Internal.Work_Budget;
   package Diag renames Videolib.Diagnostics;
   package TS renames Videolib.Timestamps;

   --  What a bitmap takes beside its runs: mostly the palette.
   Bitmap_Bytes : constant := 1_100;

   procedure Release is new Ada.Unchecked_Deallocation (Byte_Array, Samples_Access);

   procedure Free (Item : in out Samples_Access) is
   begin
      Release (Item);
   end Free;

   ------------------------------------------------------------------------------------------------------------
   --  Bitmaps

   procedure Allocate
     (B : in out Builder; Wide, High : Positive; Samples : in out Samples_Access; Status : in out Status_Code)
   is
   begin
      if Status /= Ok then
         return;
      end if;
      if Wide > B.Bounds.Max_Side or else High > B.Bounds.Max_Side
        or else Byte_Count (Wide) * Byte_Count (High) > B.Bounds.Max_Session_Memory - B.Stored
      then
         Diag.Add (B.Result.Diag, Diag.Generic_Limit,
                   Detail => "subtitle picture of" & Wide'Image & " x" & High'Image);
         Status := Over_Limit;
         return;
      end if;
      Budgets.Charge (B.Work, Natural_64 (Wide) * Natural_64 (High) / 16 + 1, Status);
      if Status = Ok then
         Free (Samples);
         Samples := new Byte_Array'(1 .. Byte_Offset (Wide) * Byte_Offset (High) => 0);
      end if;
   end Allocate;

   procedure Pack
     (B       : in out Builder;
      Samples : Byte_Array;
      Wide    : Positive;
      High    : Positive;
      Shades  : Palette;
      Image   : in out Bitmap;
      Status  : in out Status_Code)
   is
   begin
      Budgets.Charge (B.Work, Natural_64 (Samples'Length) / 16 + 1, Status);
      if Status /= Ok then
         return;
      end if;
      Image := Videolib.Subtitles.Bitmaps.Pack (Samples, Wide, High, Shades);
      if Videolib.Subtitles.Bitmaps.Stored_Bytes (Image) + Bitmap_Bytes > B.Bounds.Max_Session_Memory - B.Stored then
         Diag.Add (B.Result.Diag, Diag.Generic_Limit, Detail => "subtitle pictures beyond Max_Session_Memory");
         Status := Over_Limit;
      else
         B.Stored := B.Stored + Videolib.Subtitles.Bitmaps.Stored_Bytes (Image) + Bitmap_Bytes;
      end if;
   end Pack;

   function To_Colour (Y, Cb, Cr, Alpha : Byte; HD : Boolean := False) return Colour is
      --  In 1/65536: 255/219 for luma, and 255/112 times 1 - Kr, 1 - Kb and what green takes of both.
      L : constant Integer := 76_309 * (Integer (Y) - 16);
      B : constant Integer := Integer (Cb) - 128;
      R : constant Integer := Integer (Cr) - 128;

      function Rounded (Value : Integer) return Byte is
        (Byte (Integer'Max (0, Integer'Min (255, (Integer'Max (0, Value) + 32_768) / 65_536))));
   begin
      if HD then
         return (Rounded (L + 117_489 * R), Rounded (L - 13_975 * B - 34_925 * R), Rounded (L + 138_438 * B), Alpha);
      else
         return (Rounded (L + 104_597 * R), Rounded (L - 25_675 * B - 53_279 * R), Rounded (L + 132_201 * B), Alpha);
      end if;
   end To_Colour;

   function Number_At (Data : Byte_Array; Index : Byte_Offset; Count : Positive) return Natural is
      Result : Natural := 0;
   begin
      for I in Index .. Index + Byte_Offset (Count) - 1 loop
         Result := Result * 256 + Natural (Data (I));
      end loop;
      return Result;
   end Number_At;

   procedure Take
     (Data  : Byte_Array;
      Last  : Byte_Offset;
      Place : in out Bit_Place;
      Count : Positive;
      Value : out Natural;
      Good  : in out Boolean)
   is
      Both : Natural;
   begin
      Value := 0;
      if Place.Index > Last or else (Place.Bit + Count > 8 and then Place.Index = Last) then
         Good := False;
         return;
      end if;
      Both := Natural (Data (Place.Index)) * 256
        + (if Place.Bit + Count > 8 then Natural (Data (Place.Index + 1)) else 0);
      Value := Both / 2 ** (16 - Place.Bit - Count) mod 2 ** Count;
      Place := (Place.Index + Byte_Offset ((Place.Bit + Count) / 8), (Place.Bit + Count) mod 8);
   end Take;

   procedure Align (Place : in out Bit_Place) is
   begin
      if Place.Bit > 0 then
         Place := (Place.Index + 1, 0);
      end if;
   end Align;

   ------------------------------------------------------------------------------------------------------------
   --  Tracks

   function Empty return Picture_Track is (others => <>);

   function Length (Item : Picture_Track) return Natural is (Natural (Item.Pictures.Length));

   function Element (Item : Picture_Track; Index : Positive) return Picture is (Item.Pictures (Index));

   function Language (Item : Picture_Track) return String is (To_String (Item.Lang));

   function Skipped (Item : Picture_Track) return Natural is (Item.Skip_Count);

   function Diagnostics (Item : Picture_Track) return Diag.Diagnostic_List is (Item.Diag);

   --  The pictures that start at or before Time.
   function Started (Item : Picture_Track; Time : Tick) return Natural is
      Low  : Natural := 0;
      High : Natural := Length (Item);
   begin
      while Low < High loop
         declare
            Middle : constant Positive := Low + (High - Low + 1) / 2;
         begin
            if Item.Pictures.Constant_Reference (Middle).Start <= Time then
               Low := Middle;
            else
               High := Middle - 1;
            end if;
         end;
      end loop;
      return Low;
   end Started;

   function Active (Item : Picture_Track; Time : Tick) return Picture_Vectors.Vector is
      Last : constant Natural := Started (Item, Time);
   begin
      --  A picture ends the one before it, so there is one at most.
      return Result : Picture_Vectors.Vector do
         if Last > 0 and then Item.Pictures.Constant_Reference (Last).Finish > Time then
            Result.Append (Item.Pictures (Last));
         end if;
      end return;
   end Active;

   procedure Next_Change (Item : Picture_Track; Time : Tick; Change : out Tick; Found : out Boolean) is
      Last : constant Natural := Started (Item, Time);
   begin
      Found := False;
      Change := 0;
      if Last > 0 and then Item.Pictures.Constant_Reference (Last).Finish > Time
        and then Item.Pictures.Constant_Reference (Last).Finish < Tick'Last
      then
         Change := Item.Pictures.Constant_Reference (Last).Finish;
         Found := True;
      elsif Last < Length (Item) then
         Change := Item.Pictures.Constant_Reference (Last + 1).Start;
         Found := True;
      end if;
   end Next_Change;

   procedure End_Last (B : in out Builder; Time : Tick) is
   begin
      if not B.Result.Pictures.Is_Empty and then B.Result.Pictures.Last_Element.Finish > Time then
         B.Result.Pictures.Reference (B.Result.Pictures.Last_Index).Finish := Time;
         if B.Result.Pictures.Last_Element.Start >= Time then
            B.Result.Pictures.Delete_Last;
         end if;
      end if;
   end End_Last;

   procedure Add (B : in out Builder; Item : Picture; Status : in out Status_Code) is
   begin
      if Status /= Ok or else Item.Parts.Is_Empty or else Item.Finish <= Item.Start then
         return;
      end if;
      while not B.Result.Pictures.Is_Empty and then B.Result.Pictures.Last_Element.Start >= Item.Start loop
         B.Result.Pictures.Delete_Last;
      end loop;
      End_Last (B, Item.Start);
      if Natural (B.Result.Pictures.Length) >= B.Bounds.Max_Cues then
         Diag.Add (B.Result.Diag, Diag.Generic_Limit, Detail => "more subtitle pictures than Max_Cues");
         Status := Over_Limit;
      else
         B.Result.Pictures.Append (Item);
      end if;
   end Add;

   procedure Damage (B : in out Builder; Detail : String; Status : in out Status_Code) is
   begin
      Diag.Add (B.Result.Diag, Diag.Subtitle_Bad_Cue, Detail => "packet" & B.Number'Image & ": " & Detail);
      if B.Errors = Reject_Input then
         Status := Malformed;
      else
         B.Result.Skip_Count := B.Result.Skip_Count + 1;
         Status := Ok;
      end if;
   end Damage;

   procedure Finish (B : in out Builder; Pictures : out Picture_Track; Status : Status_Code) is
   begin
      if Status = Ok then
         Pictures := B.Result;
      else
         Pictures := (Diag => B.Result.Diag, others => <>);
      end if;
   end Finish;

   function New_Builder
     (Errors : Error_Policy; Bounds : Videolib.Limits.Limit_Set; Token : Videolib.Limits.Cancellation_Token)
      return Builder
   is
     (Errors => Errors, Bounds => Bounds, Work => Budgets.Start (Bounds.Max_Work_Units, Token), others => <>);

   ------------------------------------------------------------------------------------------------------------
   --  Containers

   function Bytes_Of (Item : Byte_Vectors.Vector) return Byte_Array is
   begin
      return Result : Byte_Array (1 .. Byte_Offset (Item.Length)) do
         for I in Result'Range loop
            Result (I) := Item (Natural (I - 1));
         end loop;
      end return;
   end Bytes_Of;

   --  The size that a DVD unit says it has, of which six bytes at least are there.
   function Size_Said (Unit : Byte_Vectors.Vector) return Natural is
      First : Byte_Array (1 .. 6);
   begin
      for I in First'Range loop
         First (I) := Unit (Natural (I - 1));
      end loop;
      return DVD.Unit_Size (First);
   end Size_Said;

   function Text_Of (Data : Byte_Array) return String is
   begin
      return Result : String (1 .. Data'Length) do
         for I in Result'Range loop
            Result (I) := Character'Val (Data (Data'First + Byte_Offset (I) - 1));
         end loop;
      end return;
   end Text_Of;

   procedure Load_Track
     (Reader   : in out Videolib.Readers.Reader;
      Track    : Track_Id;
      Pictures : out Picture_Track;
      Status   : out Status_Code;
      Service  : Positive := 1;
      Errors   : Error_Policy := Skip_Cue;
      Bounds   : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token    : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
   is
      Media  : constant Videolib.Metadata.Media_Info := Videolib.Readers.Inspect (Reader);
      Found  : Boolean;
      T      : constant Videolib.Tracks.Track_Info := Videolib.Metadata.Find_Track (Media, Track, Found);
      Setup  : constant Byte_Array := Bytes_Of (T.Codec_Private);
      B      : Builder := New_Builder (Errors, Bounds, Token);
      Disc   : Blu_Ray.Decoder;
      Air    : DVB.Decoder;
      Plate  : DVD.Setup;
      --  A DVD unit that comes in several packets, and the time of its first.
      Unit   : Byte_Vectors.Vector;
      Begun  : Tick := 0;
      Only   : Videolib.Tracks.Track_Id_Vectors.Vector;
      P      : Videolib.Packets.Packet;
      Bytes  : Byte_Count := 0;
      Time   : TS.Timestamp;

      --  Decode units as they become whole.
      procedure Add_Unit (Data : Byte_Array) is
      begin
         if Unit.Is_Empty then
            Begun := Time.Value;
         end if;
         for Value of Data loop
            Unit.Append (Value);
         end loop;
         if Unit.Length >= 6 then
            declare
               Size : constant Natural := Size_Said (Unit);
            begin
               if Size < 6 then
                  Unit.Clear;
                  Damage (B, "subpicture unit without a size", Status);
               elsif Natural (Unit.Length) >= Size then
                  declare
                     Whole : constant Byte_Array := Bytes_Of (Unit);
                  begin
                     Unit.Clear;
                     DVD.Decode (B, Plate, Whole (1 .. Byte_Offset (Size)), Begun, Status);
                  end;
               end if;
            end;
         end if;
      end Add_Unit;
   begin
      Pictures := Empty;
      if not Found or else T.Kind /= Videolib.Tracks.Subtitle_Track then
         Status := Invalid_Argument;
         return;
      elsif T.Codec not in PGS_Subtitle | DVD_Subtitle | DVB_Subtitle or else T.Support /= Ok then
         Diag.Add (Pictures.Diag, Diag.Subtitle_Unsupported,
                   Detail => "not a supported picture subtitle track: " & To_String (T.Codec_Tag), Track => Track);
         Status := (if T.Support in Ok | Unsupported_Codec then Unsupported_Codec else T.Support);
         return;
      end if;
      B.Result.Lang := T.Language;
      Status := Ok;
      case T.Codec is
         when DVD_Subtitle =>
            Plate.Wide := T.Subtitle.Width;
            Plate.High := T.Subtitle.Height;
            for V of Media.Tracks loop
               exit when Plate.Wide > 0;
               if V.Kind = Videolib.Tracks.Video_Track and then V.Video.Size_Known then
                  Plate.Wide := V.Video.Coded_Width;
                  Plate.High := V.Video.Coded_Height;
                  exit;
               end if;
            end loop;
            if Setup'Length = 64 then
               DVD.Read_YCbCr (Setup, Plate);
            else
               DVD.Read_Setup (Text_Of (Setup), Plate, Status);
            end if;
         when DVB_Subtitle =>
            --  Two page numbers and a type for each service.
            if Setup'Length >= 5 * Byte_Offset (Service) - 1 then
               declare
                  At_Pages : constant Byte_Offset := 5 * Byte_Offset (Service) - 4;
               begin
                  DVB.Start (Air, Number_At (Setup, At_Pages, 2), Number_At (Setup, At_Pages + 2, 2));
               end;
            elsif Setup'Length = 0 and then Service = 1 then
               DVB.Start (Air, 1, 1);
            else
               Status := Invalid_Argument;
            end if;
         when others =>
            null;
      end case;
      if Status = Ok then
         Only.Append (Track);
         Videolib.Readers.Select_Tracks (Reader, Only, Status);
      end if;
      if Status /= Ok then
         Pictures.Diag := B.Result.Diag;
         return;
      end if;
      loop
         Videolib.Readers.Next_Packet (Reader, P, Status);
         exit when Status /= Ok;
         B.Number := B.Number + 1;
         Bytes := Bytes + Videolib.Packets.Size (P);
         if Bytes > Bounds.Max_Picture_Subtitle_Bytes then
            Diag.Add (B.Result.Diag, Diag.Generic_Limit, Detail => "track larger than Max_Picture_Subtitle_Bytes",
                      Track => Track);
            Status := Over_Limit;
            exit;
         end if;
         declare
            Info   : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
            Data   : constant Byte_Array := Videolib.Packets.Payload (P);
            Before : constant Natural := Length (B.Result);
            Length_Of : TS.Timestamp;
            S      : Status_Code;
         begin
            TS.Rescale (Info.PTS, Info.Time_Base, TS.Nanoseconds, Time, S);
            if S /= Ok or else (Time.Known and then abs Time.Value > Tick'Last / 4) then
               Damage (B, "time out of range", Status);
            elsif T.Codec = PGS_Subtitle then
               Blu_Ray.Feed (Disc, B, Data, Time.Value, Time.Known, Status);
            elsif T.Codec = DVD_Subtitle then
               if Time.Known or else not Unit.Is_Empty then
                  Add_Unit (Data);
               end if;
            elsif Time.Known then
               DVB.Feed (Air, B, Data, Time.Value, Status);
            end if;
            --  A container may know the end where the pictures do not say one.
            TS.Rescale (Info.Duration, Info.Time_Base, TS.Nanoseconds, Length_Of, S);
            if Status = Ok and then S = Ok and then Length_Of.Known and then Length_Of.Value in 1 .. Tick'Last / 4
              and then Length (B.Result) > Before and then B.Result.Pictures.Last_Element.Finish = Tick'Last
            then
               B.Result.Pictures.Reference (B.Result.Pictures.Last_Index).Finish :=
                 B.Result.Pictures.Last_Element.Start + Length_Of.Value;
            end if;
         end;
         Videolib.Packets.Release (P);
         exit when Status /= Ok;
      end loop;
      Videolib.Packets.Release (P);
      DVB.Close (Air);
      if Status = End_Of_Stream then
         Status := Ok;
      end if;
      Finish (B, Pictures, Status);
   end Load_Track;

   procedure Load_File
     (Path     : String;
      Track    : Track_Id;
      Pictures : out Picture_Track;
      Status   : out Status_Code;
      Service  : Positive := 1;
      Errors   : Error_Policy := Skip_Cue;
      Bounds   : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token    : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
   is
      Reader : Videolib.Readers.Reader;
   begin
      Pictures := Empty;
      Videolib.Readers.Open_File (Reader, Path, (Require_Video => False, Token => Token, others => <>),
                                  Bounds, Status);
      if Status = Ok then
         Load_Track (Reader, Track, Pictures, Status, Service, Errors, Bounds, Token);
      end if;
      Videolib.Readers.Close (Reader);
   end Load_File;

   ------------------------------------------------------------------------------------------------------------
   --  Files

   --  A time of 90 kHz in nanoseconds.
   function From_90k (Value : Natural_64) return Tick is (Tick (Value) * 100_000 / 9);

   procedure Parse_SUP
     (Data     : Byte_Array;
      Pictures : out Picture_Track;
      Status   : out Status_Code;
      Errors   : Error_Policy := Skip_Cue;
      Bounds   : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token    : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
   is
      B    : Builder := New_Builder (Errors, Bounds, Token);
      Disc : Blu_Ray.Decoder;
      Next : Byte_Offset := Data'First;
      Size : Byte_Offset;
   begin
      Pictures := Empty;
      Status := Ok;
      if Byte_Count (Data'Length) > Bounds.Max_Picture_Subtitle_Bytes then
         Diag.Add (Pictures.Diag, Diag.Generic_Limit, Detail => "subtitle file larger than Max_Picture_Subtitle_Bytes");
         Status := Over_Limit;
         return;
      end if;
      --  "PG", a time of 90 kHz for display and one for decoding, then a segment.
      while Next <= Data'Last loop
         B.Number := B.Number + 1;
         if Data'Last - Next < 12 or else Data (Next) /= 16#50# or else Data (Next + 1) /= 16#47#
           or else Data'Last - Next - 12 < Byte_Offset (Number_At (Data, Next + 11, 2))
         then
            Damage (B, "not a segment of a .sup file", Status);
            exit;
         end if;
         Size := Byte_Offset (Number_At (Data, Next + 11, 2));
         Blu_Ray.Feed
           (Disc, B, Data (Next + 10 .. Next + 12 + Size),
            From_90k (Natural_64 (Number_At (Data, Next + 2, 2)) * 65_536 + Natural_64 (Number_At (Data, Next + 4, 2))),
            True, Status);
         exit when Status /= Ok;
         Next := Next + 13 + Size;
      end loop;
      --  A file that has none of them is no .sup file.
      if Status = Ok and then Next = Data'First then
         Status := Malformed;
      end if;
      Finish (B, Pictures, Status);
   end Parse_SUP;

   procedure Parse_VobSub
     (Index        : Byte_Array;
      Data         : Byte_Array;
      Pictures     : out Picture_Track;
      Status       : out Status_Code;
      Entry_Number : Natural := 0;
      Errors       : Error_Policy := Skip_Cue;
      Bounds       : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token        : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token) is separate;

end Videolib.Subtitles.Pictures;
