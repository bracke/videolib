with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Videolib.Internal.Audio_Lead;
with Videolib.Internal.Codecs.H263_Headers;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Headers;
with Videolib.Internal.MPEG_Audio_Frames;
with Videolib.Internal.Packet_Bridge;

package body Videolib.Internal.Containers.FLV is

   use Ada.Strings.Unbounded;
   use FLV_Tags;
   use Videolib.Diagnostics;
   use type Ada.Containers.Count_Type;
   use type Byte;
   use type Byte_Offset;
   use type Videolib.Tracks.Byte_Vectors.Vector;
   use type Videolib.Tracks.Track_Kind;

   package TS renames Videolib.Timestamps;

   Cache_Bytes  : constant := 256 * 1024;

   --  The bytes read at once while looking for a tag, and while going from tag to tag.
   Search_Ahead : constant := 32 * 1024;
   Step_Ahead   : constant := 512;

   File_Header_Bytes : constant := 9;
   Max_Header_Bytes  : constant := 65_536;

   Max_Parts  : constant := 4_096;
   Max_Setups : constant := 4_096;

   --  How far Open looks for tracks: this much, or this many milliseconds; less once everything promised was met.
   Probe_Bytes : constant := 8 * 1024 * 1024;
   Probe_Time  : constant := 30_000;
   Extra_Bytes : constant := 1024 * 1024;
   Extra_Time  : constant := 1_000;

   --  Between bounds so near the tags are looked at one by one.
   Near : constant := 128 * 1024;

   --  Sound and pictures are not in one order: tags of a time are looked for this much earlier, in milliseconds.
   Disorder : constant := 1_000;

   --  A duration when nothing tells it: 25 pictures a second.
   Usual_Step : constant := 40;

   ---------------------------------------------------------------------------------------------------------------
   --  Reading

   --  Have at least Need bytes from Offset on in the cache, fewer only at the end: they begin at Index, and Have are
   --  there. If something must be read, it is Ahead bytes when possible.
   procedure Ensure
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Offset : Byte_Count;
      Need   : Byte_Offset;
      Ahead  : Byte_Offset;
      Index  : out Byte_Offset;
      Have   : out Byte_Offset;
      Status : out Status_Code)
   is
      Last : Byte_Offset;
   begin
      Index := 1;
      Have := 0;
      if D.Cache.Is_Null then
         Buffers.Allocate (D.Cache, D.Account, Cache_Bytes, Status);
         if Status /= Ok then
            return;
         end if;
         D.Cache_Length := 0;
      end if;
      Status := Ok;
      if Offset not in D.Cache_Start .. D.Cache_Start + Byte_Count (D.Cache_Length) then
         D.Cache_Start := Offset;
         D.Cache_Length := 0;
      end if;
      Index := 1 + Byte_Offset (Offset - D.Cache_Start);
      Have := D.Cache_Length - Index + 1;
      if Have >= Need then
         return;
      end if;
      if Index + Byte_Offset'Max (Need, Ahead) - 1 > Cache_Bytes then
         D.Cache.Data (1 .. Have) := D.Cache.Data (Index .. D.Cache_Length);
         D.Cache_Start := Offset;
         D.Cache_Length := Have;
         Index := 1;
      end if;
      loop
         Read_Available
           (Env, D.Cache_Start + Byte_Count (D.Cache_Length),
            D.Cache.Data (D.Cache_Length + 1 .. Index + Byte_Offset'Max (Need, Ahead) - 1), Last, Status);
         exit when Status /= Ok or else Last <= D.Cache_Length;
         D.Scanned := D.Scanned + Byte_Count (Last - D.Cache_Length);
         D.Cache_Length := Last;
         Have := Last - Index + 1;
         exit when Have >= Need;
      end loop;
   end Ensure;

   --  The body of a tag. A source that cannot seek is only read onwards.
   procedure Load
     (D       : in out FLV_Demuxer;
      Env     : in out Environment;
      Offset  : Byte_Count;
      Size    : Byte_Count;
      Storage : out Buffers.Shared_Buffer;
      Status  : out Status_Code)
   is
      Cached : Byte_Offset := 0;
   begin
      Storage := Buffers.Null_Buffer;
      if Size > Env.Bounds.Max_Packet_Bytes then
         Add (Env.Diagnostics, Packet_Limit, Detail => "FLV: a tag larger than Max_Packet_Bytes",
              Offset => Long_Long_Integer (Offset));
         Status := Over_Limit;
         return;
      end if;
      Buffers.Allocate (Storage, D.Account, Size, Status);
      if Status /= Ok then
         return;
      end if;
      if Offset in D.Cache_Start .. D.Cache_Start + Byte_Count (D.Cache_Length) then
         Cached := Byte_Offset'Min (Byte_Offset (Size), D.Cache_Length - Byte_Offset (Offset - D.Cache_Start));
         Storage.Data (1 .. Cached) :=
           D.Cache.Data (1 + Byte_Offset (Offset - D.Cache_Start) .. Byte_Offset (Offset - D.Cache_Start) + Cached);
      end if;
      if Cached < Byte_Offset (Size) then
         Read_Exact
           (Env, Offset + Byte_Count (Cached), Storage.Data (Cached + 1 .. Byte_Offset (Size)), Status);
         if Status /= Ok then
            Storage.Clear;
         end if;
      end if;
   end Load;

   function Number (Data : Byte_Array; From : Byte_Offset) return Natural_64 is
     (((Natural_64 (Data (From)) * 256 + Natural_64 (Data (From + 1))) * 256 + Natural_64 (Data (From + 2))) * 256
      + Natural_64 (Data (From + 3)));

   --  Whether nine bytes are the header of a file.
   function Is_File_Header (Data : Byte_Array) return Boolean is
     (Data (Data'First) = Character'Pos ('F') and then Data (Data'First + 1) = Character'Pos ('L')
      and then Data (Data'First + 2) = Character'Pos ('V') and then (Data (Data'First + 4) and 16#FA#) = 0
      and then Number (Data, Data'First + 5) in File_Header_Bytes .. Max_Header_Bytes)
     with Pre => Data'Length = File_Header_Bytes;

   --  Whether what follows a tag that ends before Offset confirms it: its size, or the end.
   procedure Confirm
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Offset : Byte_Count;
      Size   : Byte_Count;
      Good   : out Boolean;
      Status : out Status_Code)
   is
      Four : Byte_Array (1 .. Back_Pointer_Bytes);
      Last : Byte_Offset;
   begin
      Good := False;
      Status := Ok;
      if Offset > D.Size then
         return;
      elsif Offset = D.Size then
         Good := True;
         return;
      end if;
      if Offset >= D.Cache_Start
        and then Offset + Back_Pointer_Bytes <= D.Cache_Start + Byte_Count (D.Cache_Length)
      then
         Four := D.Cache.Data (1 + Byte_Offset (Offset - D.Cache_Start)
                               .. Back_Pointer_Bytes + Byte_Offset (Offset - D.Cache_Start));
         Last := Four'Last;
      else
         Read_Available (Env, Offset, Four, Last, Status);
         D.Scanned := D.Scanned + Back_Pointer_Bytes;
         if Status /= Ok then
            return;
         end if;
      end if;
      Good := Last < Four'Last or else Number (Four, 1) = Natural_64 (Size) + Header_Bytes;
   end Confirm;

   --  The next tag from Offset on that is confirmed, or the header of a file. End_Of_Stream when there is none before
   --  Limit.
   procedure Search
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Offset : in out Byte_Count;
      Limit  : Byte_Count;
      Status : out Status_Code)
   is
      Index : Byte_Offset;
      Have  : Byte_Offset;
      Head  : Tag_Header;
      Good  : Boolean;
      Tried : Byte_Offset;
   begin
      loop
         if Offset >= Limit then
            Status := End_Of_Stream;
            return;
         end if;
         Ensure (D, Env, Offset, Header_Bytes, Search_Ahead, Index, Have, Status);
         if Status /= Ok then
            return;
         elsif Have < Header_Bytes then
            Status := End_Of_Stream;
            return;
         end if;
         Tried := 0;
         --  Confirm does not move the cache.
         while Tried + Header_Bytes <= Have loop
            declare
               First : constant Byte_Offset := Index + Tried;
               Data  : Byte_Array renames D.Cache.Data (First .. First + Header_Bytes - 1);
            begin
               exit when Offset + Byte_Count (Tried) >= Limit;
               if Data (First) = Character'Pos ('F') and then Is_File_Header (Data (First .. First + 8)) then
                  Offset := Offset + Byte_Count (Tried);
                  return;
               elsif (Data (First) and 16#1F#) in 8 | 9 | 18 then
                  Read_Header (Data, True, Head, Good);
                  if Good and then Head.Size > 0 then
                     if D.Can_Seek then
                        Confirm (D, Env, Offset + Byte_Count (Tried) + Header_Bytes + Head.Size, Head.Size, Good,
                                 Status);
                        if Status /= Ok then
                           return;
                        end if;
                     end if;
                     if Good then
                        Offset := Offset + Byte_Count (Tried);
                        return;
                     end if;
                  end if;
               end if;
            end;
            Tried := Tried + 1;
         end loop;
         Offset := Offset + Byte_Count (Tried);
         Work_Budget.Check (Env.Work, Status);
         if Status /= Ok then
            return;
         end if;
      end loop;
   end Search;

   --  Go to the next tag before Limit: its header, its place and its time in the file as a whole. W is then after it.
   --  Headers of files begin another part. What is skipped is told unless Quiet. End_Of_Stream at the end.
   procedure Next_Tag
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      W      : in out Walk;
      Limit  : Byte_Count;
      Quiet  : Boolean;
      Head   : out Tag_Header;
      Place  : out Byte_Count;
      Time   : out Tick;
      Status : out Status_Code)
   is
      Index : Byte_Offset;
      Have  : Byte_Offset;
      Good  : Boolean;
      Begun : Byte_Count;

      procedure Enter_Part is
         Start : constant Byte_Count := Place;
         First : constant Byte_Count :=
           Place + Byte_Count (Number (D.Cache.Data.all, Index + 5)) + Back_Pointer_Bytes;
      begin
         W.Place := First;
         for K in 1 .. D.Parts.Last_Index loop
            if D.Parts (K).Start = Start then
               W.Part := K;
               return;
            end if;
         end loop;
         if D.Parts.Length = Max_Parts then
            Add (Env.Diagnostics, Generic_Limit, Detail => "FLV: more than 4096 joined files");
            Status := Over_Limit;
            return;
         end if;
         D.Parts (D.Parts.Last_Index).Stop := Start;
         D.Parts.Append (Part'(Start => Start, First => First, Stop => D.Size, Shift => 0));
         W.Part := D.Parts.Last_Index;
         W.Joined := True;
      end Enter_Part;
   begin
      Head := (others => <>);
      Place := W.Place;
      Time := 0;
      W.Skipped := False;
      loop
         if W.Place >= Limit then
            Status := End_Of_Stream;
            return;
         end if;
         if W.Searching then
            Begun := W.Place;
            Search (D, Env, W.Place, Limit, Status);
            if Status /= Ok then
               return;
            end if;
            W.Searching := False;
            if W.Place > Begun and then not Quiet then
               W.Skipped := True;
               Add (Env.Diagnostics, Flv_Sync_Lost, Warning, "FLV: bytes between tags were skipped",
                    Offset => Long_Long_Integer (Begun));
            end if;
         end if;
         --  With the pointer before the tag: a source that cannot seek is read without a gap.
         Ensure (D, Env, W.Place - Back_Pointer_Bytes, Back_Pointer_Bytes + Header_Bytes, Step_Ahead, Index, Have,
                 Status);
         if Status /= Ok then
            return;
         elsif Have < Back_Pointer_Bytes + Header_Bytes then
            Status := End_Of_Stream;
            return;
         end if;
         Index := Index + Back_Pointer_Bytes;
         Place := W.Place;
         if Is_File_Header (D.Cache.Data (Index .. Index + File_Header_Bytes - 1)) then
            Enter_Part;
            if Status /= Ok then
               return;
            end if;
         else
            Read_Header (D.Cache.Data (Index .. Index + Header_Bytes - 1), False, Head, Good);
            if Good and then D.Can_Seek then
               --  The pointer behind the tag is wrong in some files; then the next tag has to be there.
               declare
                  Behind : constant Byte_Count := Place + Header_Bytes + Head.Size;
                  After  : Byte_Array (1 .. Header_Bytes);
                  Last   : Byte_Offset;
                  Next   : Tag_Header;
               begin
                  Confirm (D, Env, Behind, Head.Size, Good, Status);
                  if Status /= Ok then
                     return;
                  elsif not Good and then Behind + Back_Pointer_Bytes <= D.Size then
                     Read_Available (Env, Behind + Back_Pointer_Bytes, After, Last, Status);
                     if Status /= Ok then
                        return;
                     end if;
                     if Last = After'Last then
                        Read_Header (After, True, Next, Good);
                        Good := Good or else Is_File_Header (After (1 .. File_Header_Bytes));
                     else
                        Good := True;
                     end if;
                  end if;
               end;
            end if;
            if Good then
               W.Place := Place + Header_Bytes + Head.Size + Back_Pointer_Bytes;
               if Head.Kind in Sound | Picture then
                  if W.Joined then
                     --  The part begins where the one before ended.
                     declare
                        Finish : Tick := 0;
                     begin
                        for K in Boolean loop
                           if W.Last (K) /= Tick'First then
                              Finish := Tick'Max
                                (Finish, W.Last (K) + (if W.Step (K) in 1 .. 1_000 then W.Step (K) else Usual_Step));
                           end if;
                        end loop;
                        D.Parts (W.Part).Shift := Finish - Head.Time;
                        W.Joined := False;
                        W.Last := [others => Tick'First];
                     end;
                  end if;
                  Time := Head.Time + D.Parts (W.Part).Shift;
                  declare
                     Last : Tick renames W.Last (Head.Kind = Picture);
                  begin
                     if Last /= Tick'First and then Time > Last then
                        W.Step (Head.Kind = Picture) := Time - Last;
                     end if;
                     Last := Tick'Max (Last, Time);
                  end;
               else
                  Time := Head.Time + D.Parts (W.Part).Shift;
               end if;
               return;
            end if;
            --  No tag can be here: look for the next one.
            if not Quiet then
               if Place + Header_Bytes + Head.Size > D.Size and then Head.Kind /= Other then
                  Add (Env.Diagnostics, Flv_Truncated, Warning, "FLV: a tag reaches beyond the end",
                       Offset => Long_Long_Integer (Place));
               else
                  Add (Env.Diagnostics, Flv_Bad_Tag, Warning, "FLV: a damaged tag",
                       Offset => Long_Long_Integer (Place));
               end if;
            end if;
            W.Skipped := True;
            W.Place := Place + 1;
            W.Searching := True;
         end if;
      end loop;
   end Next_Tag;

   ---------------------------------------------------------------------------------------------------------------
   --  Tracks and their configurations

   function Stream_Of (D : FLV_Demuxer; Item : Unit; Kind : Tag_Kind) return Natural is
   begin
      for K in 1 .. D.Streams.Last_Index loop
         if D.Streams (K).Sound = (Kind = Sound) and then D.Streams (K).Form.Number = Item.Number then
            return K;
         end if;
      end loop;
      return 0;
   end Stream_Of;

   --  The configuration of a track that holds at an offset, or 0.
   function Setup_At (D : FLV_Demuxer; Stream : Positive; Offset : Byte_Count) return Natural is
      Result : Natural := 0;
   begin
      for K in 1 .. D.Setups.Last_Index loop
         if D.Setups (K).Stream = Stream and then D.Setups (K).Offset <= Offset
           and then (Result = 0 or else D.Setups (K).Offset > D.Setups (Result).Offset)
         then
            Result := K;
         end if;
      end loop;
      return Result;
   end Setup_At;

   --  What Opus is without a header (Enhanced RTMP, SequenceStart): mono or stereo, family 0, nothing to skip.
   Empty_Bytes : constant Byte_Array (1 .. 0) := [];
   Plain_Opus  : constant Byte_Array (1 .. 19) :=
     [16#4F#, 16#70#, 16#75#, 16#73#, 16#48#, 16#65#, 16#61#, 16#64#, 1, 2, 0, 0, 16#80#, 16#BB#, others => 0];

   --  What a FLAC stream begins with: FFmpeg's writer leaves it out and stores the bare block STREAMINFO.
   Bare_FLAC   : constant := 34;
   FLAC_Marker : constant Byte_Array (1 .. 8) := [16#66#, 16#4C#, 16#61#, 16#43#, 16#80#, 0, 0, Bare_FLAC];

   --  Note a configuration unless it is the one that holds anyway.
   procedure Note_Setup
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Stream : Positive;
      Offset : Byte_Count;
      Given  : Byte_Array;
      Status : out Status_Code)
   is
      Codec : constant Codec_Id := D.Streams (Stream).Form.Codec;
      Data  : constant Byte_Array :=
        (if Codec = Opus and then Given'Length = 0 then Plain_Opus
         elsif Codec = FLAC and then Given'Length = Bare_FLAC then Byte_Array'(Ada.Streams."&" (FLAC_Marker, Given))
         else Given);
      Now  : constant Natural := Setup_At (D, Stream, Offset);
      Item : Codec_Setup;
   begin
      Status := Ok;
      if Byte_Count (Data'Length) > Env.Bounds.Max_Metadata_Field then
         Add (Env.Diagnostics, Metadata_Limit, Detail => "FLV: a codec configuration exceeds Max_Metadata_Field",
              Offset => Long_Long_Integer (Offset));
         Status := Over_Limit;
         return;
      elsif D.Setups.Length = Max_Setups then
         Add (Env.Diagnostics, Generic_Limit, Detail => "FLV: more than 4096 codec configurations");
         Status := Over_Limit;
         return;
      end if;
      Item.Offset := Offset;
      Item.Stream := Stream;
      Item.Data.Reserve_Capacity (Data'Length);
      for B of Data loop
         Item.Data.Append (B);
      end loop;
      if Now = 0 or else D.Setups (Now).Data /= Item.Data then
         D.Setups.Append (Item);
      end if;
      D.Streams (Stream).Current := Setup_At (D, Stream, Offset);
   end Note_Setup;

   --  The bytes of a unit that are its codec's: VP6 has the size of its margins in front, which are a configuration.
   procedure Trim_Unit
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Stream : Positive;
      Offset : Byte_Count;
      Data   : Byte_Array;
      Item   : in out Unit;
      Status : out Status_Code) is
   begin
      Status := Ok;
      if Item.Kind = Coded and then Item.Codec = VP6 and then Item.Size > 0 then
         Note_Setup (D, Env, Stream, Offset,
                     [1 => Data (Data'First + Byte_Offset (Item.First))], Status);
         Item.First := Item.First + 1;
         Item.Size := Item.Size - 1;
      end if;
   end Trim_Unit;

   --  The size of pictures of codecs that state it in front of their key pictures.
   procedure Find_Size (S : in out Stream; Account : Memory_Budget.Account; Data : Byte_Array) is
      At_0 : constant Byte_Offset := Data'First;
   begin
      case S.Form.Codec is
         when Screen_Video =>
            if Data'Length >= 4 then
               S.Width := Natural (Data (At_0) and 16#0F#) * 256 + Natural (Data (At_0 + 1));
               S.Height := Natural (Data (At_0 + 2) and 16#0F#) * 256 + Natural (Data (At_0 + 3));
            end if;
         when Sorenson_H263 =>
            declare
               Copy   : Buffers.Shared_Buffer;
               Source : Codecs.MPEG4_Bits.Bit_Source;
               Head   : Codecs.H263_Headers.Picture_Header;
               Found  : Boolean;
               Report : Codecs.MPEG4_Headers.Fault_Report;
               Status : Status_Code;
            begin
               Buffers.Allocate_Copy
                 (Copy, Account, Data (At_0 .. Byte_Offset'Min (Data'Last, At_0 + 31)), Status);
               if Status = Ok then
                  Source := (Data => Copy.Data, First => 1, Last => Byte_Offset (Copy.Length), others => <>);
                  Codecs.H263_Headers.Read_Header (Source, Codecs.H263_Headers.Sorenson, Head, Found, Report);
                  if Found and then Head.Known then
                     S.Width := Head.Width;
                     S.Height := Head.Height;
                  end if;
               end if;
            end;
         when others =>
            null;
      end case;
   end Find_Size;

   --  The sampling rate and the channels that an AudioSpecificConfig states (ISO/IEC 14496-3), or 0.
   procedure Read_Sound_Setup (Data : Videolib.Tracks.Byte_Vectors.Vector; Rate, Channels : out Natural) is
      Rates : constant array (Natural range 0 .. 12) of Natural :=
        [96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025, 8_000, 7_350];
      Index : Natural;
   begin
      Rate := 0;
      Channels := 0;
      if Data.Length >= 2 and then Data (0) / 8 /= 31 then
         Index := Natural (Data (0) mod 8) * 2 + Natural (Data (1) / 128);
         if Index in Rates'Range then
            Rate := Rates (Index);
            Channels := Natural (Data (1) / 8 mod 16);
            Channels := (if Channels = 7 then 8 elsif Channels < 7 then Channels else 0);
         end if;
      end if;
   end Read_Sound_Setup;

   --  The rate and the channels of AC-3, by the first independent frame in Data.
   procedure Read_AC3 (S : in out Stream; Data : Byte_Array) is
      Shape : constant MPEG_Audio_Frames.Frame_Shape := MPEG_Audio_Frames.Read_Frame (MPEG_Audio_Frames.AC3, Data);
   begin
      if Shape.Valid and then not Shape.Dependent then
         S.Rate := Shape.Rate;
         S.Channels := Shape.Channels;
      end if;
   end Read_AC3;

   --  Learn from a tag that Open reads. New tracks are added.
   procedure Learn
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Head   : Tag_Header;
      Place  : Byte_Count;
      Time   : Tick;
      Data   : Byte_Array;
      Status : out Status_Code)
   is
      Units  : Unit_Array (1 .. Max_Units);
      Count  : Natural;
      Whole  : Boolean;
      Valid  : Boolean;
      Stream : Natural;
   begin
      Status := Ok;
      Read_Units (Data, Data'Length, Head.Kind, Units, Count, Whole, Valid);
      for U of Units (1 .. Count) loop
         Stream := Stream_Of (D, U, Head.Kind);
         if Stream = 0 and then U.Kind in Setup | Coded then
            if Natural (D.Streams.Length) >= Env.Bounds.Max_Tracks then
               Add (Env.Diagnostics, Track_Limit, Detail => "FLV: more tracks than Max_Tracks");
               Status := Over_Limit;
               return;
            end if;
            D.Streams.Append
              (FLV.Stream'(Form => U, Sound => Head.Kind = Sound, First => Time, Encrypted => Head.Filtered,
                           others => <>));
            Stream := D.Streams.Last_Index;
         end if;
         if U.Nanoseconds > 0 then
            D.Fine := True;
         end if;
         if Stream > 0 and then U.Codec = D.Streams (Stream).Form.Codec and then not Head.Filtered then
            if U.Kind = Setup then
               Note_Setup (D, Env, Stream, Place,
                           Data (Data'First + Byte_Offset (U.First)
                                 .. Data'First + Byte_Offset (U.First + U.Size) - 1), Status);
               D.Streams (Stream).Described := True;
            elsif U.Kind = Coded then
               Trim_Unit (D, Env, Stream, Place, Data, U, Status);
               if U.Codec = Opus and then D.Streams (Stream).Current = 0 then
                  Note_Setup (D, Env, Stream, Place, Empty_Bytes, Status);
                  D.Streams (Stream).Described := True;
               end if;
               if U.Codec in AC3 | EAC3 and then D.Streams (Stream).Rate = 0 then
                  Read_AC3 (D.Streams (Stream),
                            Data (Data'First + Byte_Offset (U.First)
                                  .. Data'First + Byte_Offset (U.First + U.Size) - 1));
               end if;
               if D.Streams (Stream).Width = 0 and then U.Key then
                  Find_Size (D.Streams (Stream), D.Account,
                             Data (Data'First + Byte_Offset (U.First)
                                   .. Data'First + Byte_Offset (U.First + U.Size) - 1));
               end if;
               if not Needs_Setup (U.Codec) and then (U.Key or else U.Codec not in Sorenson_H263 | VP6 | Screen_Video)
               then
                  D.Streams (Stream).Described := True;
               end if;
            end if;
            if Status /= Ok then
               return;
            end if;
         elsif Stream > 0 and then Head.Filtered then
            D.Streams (Stream).Described := True;
         end if;
      end loop;
   end Learn;

   --  The description of a track.
   function Track_Of (D : FLV_Demuxer; Number : Positive; Meta : Script_Values) return Videolib.Tracks.Track_Info is
      S        : Stream renames D.Streams (Number);
      T        : Videolib.Tracks.Track_Info;
      Name     : constant String := Ada.Strings.Fixed.Trim (S.Form.Name, Ada.Strings.Right);
      Rate     : Natural;
      Channels : Natural;
   begin
      T.Id := Track_Id (Number);
      T.Container_Number := Natural_64 (S.Form.Number);
      T.Codec := S.Form.Codec;
      T.Time_Base := (if D.Fine then TS.Nanoseconds else TS.Milliseconds);
      T.Encrypted := S.Encrypted;
      T.Default := S.Form.Number = 0;
      T.Support := Ok;
      if S.Current > 0 then
         T.Codec_Private := D.Setups (S.Current).Data;
      end if;
      if S.Sound then
         T.Kind := Videolib.Tracks.Audio_Track;
         T.Codec_Tag := To_Unbounded_String ("FLV " & Name);
         if Name in "4" | "11" then
            Rate := 16_000;
            Channels := 1;
         elsif Name in "5" | "7" | "8" then
            Rate := 8_000;
            Channels := 1;
         elsif Name = "14" then
            Rate := 8_000;
            Channels := (if S.Form.Stereo then 2 else 1);
         elsif S.Form.Codec = AAC then
            Read_Sound_Setup (T.Codec_Private, Rate, Channels);
         elsif S.Form.Codec = Opus and then T.Codec_Private.Length >= 10 then
            Rate := 48_000;
            Channels := Natural (Byte'(T.Codec_Private (9)));
         elsif S.Form.Codec = FLAC and then T.Codec_Private.Length >= 21 then
            --  The marker, the head of a block and STREAMINFO (RFC 9639, 8.2).
            Rate :=
              Natural (Byte'(T.Codec_Private (18))) * 4_096 + Natural (Byte'(T.Codec_Private (19))) * 16
              + Natural (Byte'(T.Codec_Private (20))) / 16;
            Channels := Natural (Byte'(T.Codec_Private (20))) / 2 mod 8 + 1;
         elsif S.Form.Codec in AC3 | EAC3 then
            Rate := S.Rate;
            Channels := S.Channels;
         else
            Rate := S.Form.Rate;
            Channels := (if Rate = 0 then 0 elsif S.Form.Stereo and then Name /= "6" then 2 else 1);
         end if;
         T.Audio.Rate_Known := Rate > 0;
         T.Audio.Sample_Rate := Natural_64 (Rate);
         T.Audio.Channels_Known := Channels > 0;
         T.Audio.Channels := Channels;
         if S.Form.Codec = PCM_Audio then
            T.Audio.Bits_Known := True;
            T.Audio.Bits_Per_Sample := (if Name in "7" | "8" then 8 else S.Form.Bits);
         end if;
         if S.Form.Codec = Other_Audio then
            T.Support := Unsupported_Codec;
         end if;
      else
         T.Kind := Videolib.Tracks.Video_Track;
         T.Codec_Tag := To_Unbounded_String
           (if Name = "2" then "FLV1" elsif Name = "3" then "FSV1" elsif Name = "4" then "VP6F"
            elsif Name = "5" then "VP6A" elsif Name = "6" then "FSV2" elsif Name = "7" then "avc1"
            elsif Name = "12" then "hvc1" else Name);
         T.Video.Coded_Width := (if S.Width > 0 then S.Width else Meta.Width);
         T.Video.Coded_Height := (if S.Height > 0 then S.Height else Meta.Height);
         T.Video.Size_Known := T.Video.Coded_Width > 0 and then T.Video.Coded_Height > 0;
         T.Video.Alpha := Name = "5";
         if Meta.Frame_Rate in 0.1 .. 1_000.0 then
            T.Video.Rate_Known := True;
            declare
               Value : constant Positive_64 := Positive_64 (Long_Float'Rounding (Meta.Frame_Rate * 1_000.0));
               Unit  : constant Positive_64 := TS.GCD (Value, 1_000);
            begin
               T.Video.Frame_Rate := (Value / Unit, 1_000 / Unit);
            end;
         end if;
         if S.Form.Codec = Other_Video then
            T.Support := Unsupported_Codec;
         end if;
      end if;
      if Needs_Setup (S.Form.Codec) and then S.Current = 0 and then not S.Encrypted and then T.Support = Ok then
         T.Support := Malformed;
      end if;
      return T;
   end Track_Of;

   ---------------------------------------------------------------------------------------------------------------
   --  Durations of sound

   --  The samples of the MPEG audio frames of Layer III in Data.
   function MPEG_Samples (Data : Byte_Array; Rate : out Natural) return Natural is
      type Rate_List is array (Natural range 1 .. 14) of Positive;
      Version_1 : constant Rate_List := [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320];
      Version_2 : constant Rate_List := [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160];
      Rates     : constant array (Natural range 0 .. 2) of Positive := [44_100, 48_000, 32_000];
      Place     : Byte_Offset := Data'First;
      Result    : Natural := 0;
   begin
      Rate := 0;
      while Place + 3 <= Data'Last loop
         declare
            Second  : constant Byte := Data (Place + 1);
            Third   : constant Byte := Data (Place + 2);
            Version : constant Natural := Natural (Second / 8 mod 4);    --  3 is MPEG-1, 2 MPEG-2, 0 its extension
            Speed   : constant Natural := Natural (Third / 16);
            Index   : constant Natural := Natural (Third / 4 mod 4);
         begin
            exit when Data (Place) /= 255 or else Second < 224 or else Version = 1 or else Second / 2 mod 4 /= 1
              or else Speed not in Rate_List'Range or else Index = 3;
            Rate := Rates (Index) / (case Version is when 3 => 1, when 2 => 2, when others => 4);
            Result := Result + (if Version = 3 then 1_152 else 576);
            Place := Place
              + Byte_Offset ((if Version = 3 then 144_000 * Version_1 (Speed) else 72_000 * Version_2 (Speed)) / Rate)
              + Byte_Offset (Third / 2 mod 2);
         end;
      end loop;
      return Result;
   end MPEG_Samples;

   --  The samples of an Opus packet, by its first two bytes (RFC 6716, 3.1 and 3.2).
   function Opus_Samples (Data : Byte_Array) return Natural is
      Mode   : Natural;
      Frame  : Natural;
      Frames : Natural;
   begin
      if Data'Length = 0 then
         return 0;
      end if;
      Mode := Natural (Data (Data'First) / 8);
      Frame :=
        (if Mode < 12 then (case Mode mod 4 is when 0 => 480, when 1 => 960, when 2 => 1_920, when others => 2_880)
         elsif Mode < 16 then 480 * (1 + Mode mod 2)
         else 120 * 2 ** (Mode mod 4));
      Frames :=
        (case Data (Data'First) mod 4 is
            when 0      => 1,
            when 1 | 2  => 2,
            when others => (if Data'Length < 2 then 0 else Natural (Data (Data'First + 1) mod 64)));
      return Frame * Frames;
   end Opus_Samples;

   --  How long the sound in Data is, in nanoseconds, rounded up; 0 when that is not known.
   function Length_Of (D : FLV_Demuxer; S : Stream; Data : Byte_Array) return Tick is
      Name     : constant Codec_Name := S.Form.Name;
      Rate     : Natural := S.Form.Rate;
      Channels : Natural := (if S.Form.Stereo then 2 else 1);
      Samples  : Natural := 0;
   begin
      case S.Form.Codec is
         when PCM_Audio =>
            if Name in "7   " | "8   " then
               Rate := 8_000;
               Channels := 1;
            end if;
            Samples := Data'Length / (Channels * (if Name in "7   " | "8   " then 1 else S.Form.Bits / 8));
         when ADPCM =>
            if Data'Length > 0 then
               declare
                  Bits  : constant Natural := 8 * Data'Length - 2;
                  Width : constant Positive := Natural (Data (Data'First) / 64) + 2;
                  Block : constant Positive := Channels * (22 + 4_095 * Width);
                  Rest  : constant Integer := Bits mod Block - 22 * Channels;
               begin
                  Samples := Bits / Block * 4_096 + (if Rest < 0 then 0 else 1 + Rest / (Channels * Width));
               end;
            end if;
         when Nellymoser =>
            Rate := (if Name = "4   " then 16_000 elsif Name = "5   " then 8_000 else Rate);
            Samples := Data'Length / 64 * 256;
         when MP3 =>
            Samples := MPEG_Samples (Data, Rate);
         when Speex =>
            Rate := 16_000;
            Samples := 320;
         when AAC =>
            if S.Current > 0 then
               Read_Sound_Setup (D.Setups (S.Current).Data, Rate, Channels);
               Samples := 1_024;
            end if;
         when AC3 | EAC3 =>
            declare
               Shape : MPEG_Audio_Frames.Frame_Shape;
               Place : Byte_Offset := Data'First;
            begin
               while Place <= Data'Last loop
                  Shape := MPEG_Audio_Frames.Read_Frame (MPEG_Audio_Frames.AC3, Data (Place .. Data'Last));
                  exit when not Shape.Valid or else Shape.Bytes = 0;
                  if not Shape.Dependent then
                     Rate := Shape.Rate;
                     Samples := Samples + Shape.Samples;
                  end if;
                  Place := Place + Byte_Offset (Shape.Bytes);
               end loop;
            end;
         when Opus =>
            Rate := 48_000;
            Samples := Opus_Samples (Data);
         when others =>
            null;
      end case;
      return (if Samples = 0 or else Rate = 0 then 0
              else (Tick (Samples) * 1_000_000_000 + Tick (Rate) - 1) / Tick (Rate));
   end Length_Of;

   --  How long before the time of a seek a track's sound is decoded, in milliseconds: what its decoder needs, and one
   --  tag more, which may be a long one.
   function Lead_Of (D : FLV_Demuxer; Track : Videolib.Tracks.Track_Info) return Tick is
      Needs   : Audio_Lead.Lead;
      Packets : Tick;
      Rate    : constant Tick := (if Track.Audio.Rate_Known then Tick (Track.Audio.Sample_Rate) else 44_100);
      pragma Unreferenced (D);
   begin
      if Track.Kind /= Videolib.Tracks.Audio_Track then
         return 0;
      end if;
      Needs := Audio_Lead.Lead_Of (Track.Codec, Track.Audio.Sample_Rate, Track.Audio.Channels = 1,
                                   History => Audio_Lead.History (Track));
      Packets := Tick (Needs.Packets) + (if Needs.Bytes > 0 then 5 else 0);
      return 250 + Packets * 1_000
        * (if Track.Codec in AAC | Speex then Tick (Audio_Lead.Packet_Samples (Track)) else 1_152) / Rate;
   end Lead_Of;

   ---------------------------------------------------------------------------------------------------------------
   --  Opening

   --  Read tags until everything promised was met.
   procedure Find_Tracks
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Flags  : Byte;
      Meta   : in out Script_Values;
      Status : out Status_Code)
   is
      W       : Walk := D.Reader;
      Head    : Tag_Header;
      Place   : Byte_Count;
      Time    : Tick;
      Storage : Buffers.Shared_Buffer;
      Valid   : Boolean;
      Origin  : Tick := Tick'First;
      Stop    : constant Byte_Count := D.Parts (1).Stop;

      function Met (For_Sound : Boolean) return Boolean is
        (for some S of D.Streams => S.Sound = For_Sound and then S.Described);

      function Several return Boolean is (for some S of D.Streams => S.Form.Number > 0);

      function Enough return Boolean is
         Want_Sound    : constant Boolean := (Flags and 4) /= 0 or else Meta.Sound_Expected;
         Want_Pictures : constant Boolean := (Flags and 1) /= 0 or else Meta.Pictures_Expected;
         Passed        : constant Byte_Count := W.Place - D.Parts (1).First;
         Span          : constant Tick := (if Origin = Tick'First then 0 else Time - Origin);
      begin
         return Passed >= Probe_Bytes or else Span >= Probe_Time
           or else (Met (True) and then Met (False) and then not Several)
           or else ((Passed >= Extra_Bytes or else Span >= Extra_Time)
                    and then (Met (True) or else not Want_Sound) and then (Met (False) or else not Want_Pictures)
                    and then (Met (True) or else Met (False)));
      end Enough;
   begin
      loop
         --  Of files joined to each other the first one tells.
         Next_Tag (D, Env, W, Stop, True, Head, Place, Time, Status);
         exit when Status /= Ok or else W.Part > 1;
         if Head.Kind = Script and then not Head.Filtered then
            if Head.Size <= Env.Bounds.Max_Metadata_Bytes then
               Load (D, Env, Place + Header_Bytes, Head.Size, Storage, Status);
               exit when Status /= Ok;
               if not Meta.Found and then Head.Size > 0 then
                  Read_Script (Storage.Data.all, Meta, Valid);
                  if not Valid then
                     Add (Env.Diagnostics, Flv_Bad_Script, Warning, "FLV: damaged metadata",
                          Offset => Long_Long_Integer (Place));
                  end if;
               end if;
            end if;
         elsif Head.Kind in Sound | Picture then
            if Origin = Tick'First then
               Origin := Time;
            end if;
            Load (D, Env, Place + Header_Bytes, Head.Size, Storage, Status);
            exit when Status /= Ok;
            if Head.Size > 0 then
               Learn (D, Env, Head, Place, Time, Storage.Data.all, Status);
               exit when Status /= Ok;
               if not D.Can_Seek then
                  D.Kept.Append
                    (Loaded_Tag'(Storage => Storage, Kind => Head.Kind, Time => Time, Offset => Place,
                                 Size => Head.Size));
               end if;
            end if;
         end if;
         exit when Enough;
      end loop;
      if Status = End_Of_Stream then
         Status := Ok;
      end if;
      if not D.Can_Seek then
         D.Reader := W;
      end if;
   end Find_Tracks;

   --  Whether something hints at files that were joined: a size in the metadata that is not that of all, or times that
   --  go back.
   procedure Suspect
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Meta   : Script_Values;
      Result : out Boolean;
      Status : out Status_Code)
   is
      Samples : constant := 8;
      First   : constant Byte_Count := D.Parts (1).First;
      Before  : Tick := Tick'First;
   begin
      Status := Ok;
      Result := Meta.File_Size >= 1.0 and then Meta.File_Size + 4.0 < Long_Float (D.Size - D.Parts (1).Start);
      if Result or else D.Size <= First then
         return;
      end if;
      for K in 0 .. Byte_Count (Samples) - 1 loop
         declare
            W     : Walk :=
              (Place => First + (D.Size - First) / Samples * K, Searching => K > 0, others => <>);
            Head  : Tag_Header;
            Place : Byte_Count;
            Time  : Tick;
         begin
            loop
               Next_Tag (D, Env, W, D.Size, True, Head, Place, Time, Status);
               exit when Status /= Ok or else W.Part > 1 or else Head.Kind in Sound | Picture;
            end loop;
            if D.Parts.Last_Index > 1 then
               --  A header was met.
               Result := True;
               Status := Ok;
               return;
            elsif Status = End_Of_Stream then
               Status := Ok;
               return;
            elsif Status /= Ok then
               return;
            elsif Before /= Tick'First and then Time < Before - 2 * Disorder then
               Result := True;
               return;
            end if;
            Before := Time;
         end;
      end loop;
   end Suspect;

   --  Go through all tags from W on to the end. The time at which the last ones end.
   procedure Go_Through
     (D : in out FLV_Demuxer; Env : in out Environment; W : in out Walk; Finish : out Tick; Status : out Status_Code)
   is
      Head  : Tag_Header;
      Place : Byte_Count;
      Time  : Tick;
      Index : Byte_Offset;
      Have  : Byte_Offset;
      Units : Unit_Array (1 .. Max_Units);
      Count : Natural;
      Whole : Boolean;
      Valid : Boolean;
   begin
      Finish := Tick'First;
      loop
         if D.Scanned > Env.Bounds.Max_Probe_Read_Bytes then
            Status := Over_Limit;
            exit;
         end if;
         Next_Tag (D, Env, W, D.Size, True, Head, Place, Time, Status);
         exit when Status /= Ok;
         if Head.Kind in Sound | Picture and then Head.Size > 0 and then not Head.Filtered then
            --  Configurations on the way.
            Ensure (D, Env, Place + Header_Bytes, Byte_Offset (Byte_Count'Min (Head.Size, 32)), Step_Ahead, Index, Have,
                    Status);
            exit when Status /= Ok;
            Read_Units (D.Cache.Data (Index .. Index + Byte_Offset'Min (Have, Byte_Offset (Head.Size)) - 1), Head.Size,
                        Head.Kind, Units, Count, Whole, Valid);
            for U of Units (1 .. Count) loop
               if U.Kind = Setup and then U.Size <= Env.Bounds.Max_Metadata_Field and then U.Size <= Cache_Bytes / 2
                 and then Stream_Of (D, U, Head.Kind) > 0
               then
                  Ensure (D, Env, Place + Header_Bytes + U.First, Byte_Offset (U.Size), 0, Index, Have, Status);
                  exit when Status /= Ok;
                  if Have >= Byte_Offset (U.Size) then
                     Note_Setup (D, Env, Stream_Of (D, U, Head.Kind), Place,
                                 D.Cache.Data (Index .. Index + Byte_Offset (U.Size) - 1), Status);
                     exit when Status /= Ok;
                  end if;
               end if;
            end loop;
            exit when Status /= Ok;
         end if;
      end loop;
      for K in Boolean loop
         if W.Last (K) /= Tick'First then
            Finish := Tick'Max
              (Finish, W.Last (K) + (if W.Step (K) in 1 .. 1_000 then W.Step (K) else Usual_Step));
         end if;
      end loop;
      if Status = End_Of_Stream then
         Status := Ok;
      end if;
   end Go_Through;

   --  Find the parts and the end.
   procedure Measure
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Meta   : Script_Values;
      Finish : out Tick;
      Status : out Status_Code)
   is
      Joined : Boolean;
      Tail   : Byte_Count := 256 * 1024;
      W      : Walk;
      First  : constant Byte_Count := D.Parts (1).First;
   begin
      Finish := Tick'First;
      Suspect (D, Env, Meta, Joined, Status);
      if Status /= Ok then
         return;
      end if;
      D.Scanned := 0;
      if Joined then
         D.Parts (1).Stop := D.Size;
         while D.Parts.Last_Index > 1 loop
            D.Parts.Delete_Last;
         end loop;
         W := (Place => First, others => <>);
         Go_Through (D, Env, W, Finish, Status);
         if Status = Ok then
            D.Mapped := True;
            return;
         elsif Status /= Over_Limit then
            return;
         end if;
         Add (Env.Diagnostics, Seek_Position_Unknown, Warning,
              "FLV: too long to look for all joined files; its length is that of a part");
         D.Parts (1).Stop := D.Size;
         while D.Parts.Last_Index > 1 loop
            D.Parts.Delete_Last;
         end loop;
         D.Scanned := 0;
      end if;
      loop
         W := (Place => (if D.Size - First > Tail then D.Size - Tail else First), Searching => D.Size - First > Tail,
               others => <>);
         Go_Through (D, Env, W, Finish, Status);
         exit when Status /= Ok or else Finish /= Tick'First or else Tail > D.Size or else Tail >= 16 * 1024 * 1024;
         Tail := Tail * 8;
      end loop;
      if Status = Over_Limit then
         Status := Ok;
      end if;
   end Measure;

   overriding procedure Open
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      Index  : Byte_Offset;
      Have   : Byte_Offset;
      Meta   : Script_Values;
      Flags  : Byte;
      First  : Byte_Count;
      Finish : Tick := Tick'First;
      Origin : Tick := Tick'Last;
   begin
      Info := (others => <>);
      Close (D);
      D.Account := Env.Account;
      D.Can_Seek := Videolib.Sources.Can_Seek (Env.Source.all) and then Videolib.Sources.Size_Known (Env.Source.all);
      D.Size := (if D.Can_Seek then Videolib.Sources.Size (Env.Source.all) else Byte_Count'Last);
      Ensure (D, Env, 0, File_Header_Bytes, Step_Ahead, Index, Have, Status);
      if Status /= Ok then
         return;
      elsif Have < File_Header_Bytes or else D.Cache.Data (Index) /= Character'Pos ('F')
        or else D.Cache.Data (Index + 1) /= Character'Pos ('L') or else D.Cache.Data (Index + 2) /= Character'Pos ('V')
      then
         Status := (if Have < File_Header_Bytes then Truncated else Malformed);
         return;
      end if;
      Flags := D.Cache.Data (Index + 4);
      First := Byte_Count (Number (D.Cache.Data.all, Index + 5));
      if First not in File_Header_Bytes .. Max_Header_Bytes then
         Add (Env.Diagnostics, Flv_Bad_Header, Warning, "FLV: an impossible header size");
         First := File_Header_Bytes;
      end if;
      D.Parts.Append (Part'(Start => 0, First => First + Back_Pointer_Bytes, Stop => D.Size, Shift => 0));
      D.Reader := (Place => First + Back_Pointer_Bytes, others => <>);
      Find_Tracks (D, Env, Flags, Meta, Status);
      if Status /= Ok then
         return;
      elsif D.Streams.Is_Empty then
         Add (Env.Diagnostics, Flv_Bad_Tag, Detail => "FLV: no sound and no pictures");
         Status := Malformed;
         return;
      end if;
      D.Settled := True;
      for S of D.Streams loop
         Origin := Tick'Min (Origin, S.First);
      end loop;
      if D.Can_Seek then
         Measure (D, Env, Meta, Finish, Status);
         if Status /= Ok then
            return;
         end if;
         D.Reader := (Place => D.Parts (1).First, others => <>);
      end if;
      if Finish = Tick'First and then Meta.Duration in 0.001 .. 1.0E9 then
         Finish := Origin + Tick (Meta.Duration * 1_000.0);
      end if;
      if Finish > Origin and then Finish - Origin < Tick'Last / 1_000_000 then
         Info.Duration := TS.At_Tick ((Finish - Origin) * 1_000_000);
      end if;
      for K in 1 .. D.Streams.Last_Index loop
         --  A track is described by the configuration it begins with.
         D.Streams (K).Current := 0;
         for N in 1 .. D.Setups.Last_Index loop
            if D.Setups (N).Stream = K
              and then (D.Streams (K).Current = 0
                        or else D.Setups (N).Offset < D.Setups (D.Streams (K).Current).Offset)
            then
               D.Streams (K).Current := N;
            end if;
         end loop;
         D.Streams (K).Given := D.Streams (K).Current;
         Info.Tracks.Append (Track_Of (D, K, Meta));
         D.Streams (K).Lead := Lead_Of (D, Info.Tracks.Last_Element);
         Info.Tracks (K).Start :=
           TS.At_Tick (D.Streams (K).First * (if D.Fine then 1_000_000 else 1));
      end loop;
      for T of Meta.Tags loop
         declare
            Text : constant String := Clean_Text (Env, To_String (T.Value));
            Name : constant String := Clean_Text (Env, To_String (T.Name));
         begin
            if Text'Length <= Natural_64 (Env.Bounds.Max_Metadata_Field) then
               if Name = "title" then
                  Info.Title := To_Unbounded_String (Text);
               end if;
               Info.Tags.Append
                 (Videolib.Metadata.Tag'(No_Track, To_Unbounded_String (Name), To_Unbounded_String (Text)));
            end if;
         end;
      end loop;
      Info.Brand := To_Unbounded_String ("FLV");
      Info.Seekable := D.Can_Seek;
      Status := Ok;
   end Open;

   ---------------------------------------------------------------------------------------------------------------
   --  Packets

   --  Make the packet of unit U of the loaded tag. Item stays null when it is not to be delivered.
   procedure Deliver
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Given  : Unit;
      Item   : in out Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      Stream : constant Natural := Stream_Of (D, Given, D.Loaded.Kind);
      U      : Unit := Given;
      Info   : Videolib.Packets.Packet_Info;
      Side   : Buffers.Shared_Buffer;
      Scale  : constant Tick := (if D.Fine then 1_000_000 else 1);
      Length : Tick;
   begin
      Status := Ok;
      if U.Kind not in Setup | Coded then
         return;
      elsif Stream = 0 then
         if not D.Told_Late then
            Add (Env.Diagnostics, Flv_Track_Ignored, Warning, "FLV: a track that begins late is left out",
                 Offset => Long_Long_Integer (D.Loaded.Offset));
            D.Told_Late := True;
         end if;
         return;
      end if;
      declare
         S     : FLV.Stream renames D.Streams (Stream);
         First : Byte_Offset;
      begin
         if U.Name /= S.Form.Name
           or else (U.Codec in PCM_Audio | ADPCM | Nellymoser
                    and then not (U.Rate = S.Form.Rate and then U.Bits = S.Form.Bits and then U.Stereo = S.Form.Stereo))
         then
            if not S.Told then
               Add (Env.Diagnostics, Flv_Track_Ignored, Warning, "FLV: a track goes on with another codec or format",
                    Offset => Long_Long_Integer (D.Loaded.Offset), Track => Track_Id (Stream));
               S.Told := True;
            end if;
            return;
         elsif U.Kind = Setup then
            Note_Setup (D, Env, Stream, D.Loaded.Offset,
                        D.Loaded.Storage.Data (1 + Byte_Offset (U.First) .. Byte_Offset (U.First + U.Size)), Status);
            return;
         end if;
         Trim_Unit (D, Env, Stream, D.Loaded.Offset, D.Loaded.Storage.Data.all, U, Status);
         if Status /= Ok or else U.Size = 0 or else D.Loaded.Time < S.From
           or else (Needs_Setup (U.Codec) and then S.Current = 0)
         then
            return;
         end if;
         if S.Wait_Key and then not U.Key then
            return;
         end if;
         S.Wait_Key := False;
         First := 1 + Byte_Offset (U.First);
         Info.Track := Track_Id (Stream);
         Info.Time_Base := (if D.Fine then TS.Nanoseconds else TS.Milliseconds);
         Info.DTS := TS.At_Tick (D.Loaded.Time * Scale + (if D.Fine then Tick (U.Nanoseconds) else 0));
         Info.PTS := TS.At_Tick (Info.DTS.Value + U.Shift * Scale);
         if S.Sound then
            Length := Length_Of (D, S, D.Loaded.Storage.Data (First .. First + Byte_Offset (U.Size) - 1));
            if Length > 0 then
               Info.Duration := TS.At_Tick (if D.Fine then Length else (Length + 999_999) / 1_000_000);
            end if;
            if U.Codec = Opus and then D.Setups (S.Current).Data.Length >= 12 then
               --  The samples that the header says to skip are in the first packets, and their times count them.
               declare
                  Setup : Videolib.Tracks.Byte_Vectors.Vector renames D.Setups (S.Current).Data;
                  Skip  : constant Tick :=
                    (Tick (Byte'(Setup (10))) + 256 * Tick (Byte'(Setup (11)))) * 1_000_000_000 / 48_000
                    - (D.Loaded.Time - S.First) * 1_000_000;
               begin
                  if Skip > 0 then
                     Info.Discard_Padding := -(if Length > 0 then Tick'Min (Skip, Length) else Skip);
                  end if;
               end;
            end if;
         end if;
         Info.Keyframe := U.Key;
         Info.Random_Access := U.Key;
         Info.Discardable := U.Disposable;
         Info.Offset_Known := True;
         Info.Source_Offset := D.Loaded.Offset + Header_Bytes + U.First;
         Info.Discontinuity := S.Lost and then U.Key;
         S.Lost := False;
         if S.Current > 0 then
            Info.Config_Generation := S.Current;
            if U.Codec = AVC and then D.Setups (S.Current).Data.Length > 4 then
               Info.Framing :=
                 (case D.Setups (S.Current).Data (4) mod 4 is
                     when 0      => Videolib.Packets.Length_Prefixed_1,
                     when 1      => Videolib.Packets.Length_Prefixed_2,
                     when others => Videolib.Packets.Length_Prefixed_4);
            end if;
            if S.Given /= S.Current then
               if S.Given = 0 or else D.Setups (S.Given).Data /= D.Setups (S.Current).Data then
                  Buffers.Allocate (Side, D.Account, Byte_Count (D.Setups (S.Current).Data.Length), Status);
                  if Status /= Ok then
                     return;
                  end if;
                  for K in 1 .. Byte_Offset (Side.Length) loop
                     Side.Data (K) := D.Setups (S.Current).Data (Natural (K) - 1);
                  end loop;
               end if;
               S.Given := S.Current;
            end if;
         end if;
         Item := Packet_Bridge.Make (Info, D.Loaded.Storage, First, First + Byte_Offset (U.Size) - 1);
         if not Side.Is_Null and then Side.Length > 0 then
            Packet_Bridge.Attach_Side (Item, Videolib.Packets.New_Headers, Side);
         end if;
      end;
   end Deliver;

   overriding procedure Next_Packet
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      W     : Walk;
      Head  : Tag_Header;
      Place : Byte_Count;
      Time  : Tick;
      Whole : Boolean;
      Valid : Boolean;
   begin
      Item := Videolib.Packets.Null_Packet;
      loop
         while D.Next_Unit <= D.Unit_Count loop
            D.Next_Unit := D.Next_Unit + 1;
            Deliver (D, Env, D.Units (D.Next_Unit - 1), Item, Status);
            if Status /= Ok or else not Videolib.Packets.Is_Null (Item) then
               return;
            end if;
         end loop;
         D.Unit_Count := 0;
         D.Loaded.Storage.Clear;
         if D.Next_Kept <= D.Kept.Last_Index then
            D.Loaded := D.Kept (D.Next_Kept);
            D.Kept (D.Next_Kept).Storage.Clear;
            D.Next_Kept := D.Next_Kept + 1;
         else
            --  The reader moves on when the tag was read, so that a live source can be asked again.
            W := D.Reader;
            Next_Tag (D, Env, W, D.Size, False, Head, Place, Time, Status);
            if Status /= Ok then
               return;
            end if;
            if W.Skipped then
               for S of D.Streams loop
                  S.Lost := True;
               end loop;
            end if;
            if Head.Kind in Sound | Picture and then Head.Size > 0 and then not Head.Filtered then
               Load (D, Env, Place + Header_Bytes, Head.Size, D.Loaded.Storage, Status);
               if Status = Truncated then
                  Add (Env.Diagnostics, Flv_Truncated, Warning, "FLV: the last tag is cut short",
                       Offset => Long_Long_Integer (Place));
                  Status := End_Of_Stream;
               end if;
               if Status /= Ok then
                  return;
               end if;
               D.Loaded.Kind := Head.Kind;
               D.Loaded.Time := Time;
               D.Loaded.Offset := Place;
               D.Loaded.Size := Head.Size;
            end if;
            D.Reader := W;
         end if;
         if not D.Loaded.Storage.Is_Null then
            Read_Units (D.Loaded.Storage.Data.all, D.Loaded.Size, D.Loaded.Kind, D.Units, D.Unit_Count, Whole, Valid);
            D.Next_Unit := 1;
            if not Valid then
               Add (Env.Diagnostics, Flv_Bad_Tag, Warning, "FLV: a tag with a damaged body",
                    Offset => Long_Long_Integer (D.Loaded.Offset));
            end if;
         end if;
      end loop;
   end Next_Packet;

   ---------------------------------------------------------------------------------------------------------------
   --  Seeking

   --  A place in a part where a tag begins whose time is not after Time, or the first of all: not much before the last
   --  such place.
   procedure Find_Time
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Number : Positive;
      Time   : Tick;
      Result : out Byte_Count;
      Status : out Status_Code)
   is
      Low    : Byte_Count := D.Parts (Number).First;
      High   : Byte_Count := D.Parts (Number).Stop;
      Middle : Byte_Count;
      W      : Walk;
      Head   : Tag_Header;
      Place  : Byte_Count;
      Found  : Tick;
   begin
      Status := Ok;
      while High > Low + Near loop
         Middle := Low + (High - Low) / 2;
         W := (Place => Middle, Part => Number, Searching => True, others => <>);
         loop
            Next_Tag (D, Env, W, High, True, Head, Place, Found, Status);
            exit when Status /= Ok or else Head.Kind in Sound | Picture;
         end loop;
         if Status = End_Of_Stream then
            High := Middle;
            Status := Ok;
         elsif Status /= Ok then
            exit;
         elsif Found <= Time then
            Low := Place;
         else
            High := Middle;
         end if;
      end loop;
      Result := Low;
   end Find_Time;

   overriding procedure Seek
     (D      : in out FLV_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code)
   is
      Scale  : constant Tick := (if D.Fine then 1_000_000 else 1);
      Found  : Boolean := False;
      Best   : Byte_Count := 0;      --  the tag found
      Begun  : Tick := 0;            --  its time
      Shown  : Tick := 0;            --  that of its picture in the track's time base
      Number : Natural;
      Goal   : constant Tick := (if Target >= 0 then Target / Scale else -((-Target + Scale - 1) / Scale));

      --  The kind of the track's tags.
      function Wanted return Tag_Kind is (if D.Streams (Positive (Track)).Sound then Sound else Picture);

      --  Look at the tags from From on, to Stop or until their time is after the target: the last one that decoding can
      --  begin with, or with At_Or_After the first.
      procedure Look (From, Stop : Byte_Count; Anywhere : Boolean) is
         W     : Walk := (Place => From, Part => Number, Searching => Anywhere, others => <>);
         Head  : Tag_Header;
         Place : Byte_Count;
         Time  : Tick;
         Index : Byte_Offset;
         Have  : Byte_Offset;
         Units : Unit_Array (1 .. Max_Units);
         Count : Natural;
         Whole : Boolean;
         Valid : Boolean;
         Value : Tick;
      begin
         loop
            if D.Scanned > Env.Bounds.Max_Seek_Scan_Bytes then
               Add (Env.Diagnostics, Seek_No_Sync_Point, Detail => "FLV: the seek exceeds Max_Seek_Scan_Bytes");
               Status := Over_Limit;
               return;
            end if;
            Next_Tag (D, Env, W, Stop, True, Head, Place, Time, Status);
            exit when Status /= Ok;
            --  Tags of the other kind may be ahead of these.
            exit when Choice = At_Or_Before
              and then (if Head.Kind = Wanted then Time > Goal
                        else Head.Kind /= Script and then Time > Goal + Disorder);
            if Head.Kind = Wanted and then Head.Size > 0
              and then not Head.Filtered
            then
               Ensure (D, Env, Place + Header_Bytes, Byte_Offset (Byte_Count'Min (Head.Size, 32)), Step_Ahead, Index,
                       Have, Status);
               exit when Status /= Ok;
               loop
                  Read_Units
                    (D.Cache.Data (Index .. Index + Byte_Offset'Min (Have, Byte_Offset (Head.Size)) - 1), Head.Size,
                     Head.Kind, Units, Count, Whole, Valid);
                  exit when Whole
                    or else (for some U of Units (1 .. Count) => Stream_Of (D, U, Head.Kind) = Natural (Track))
                    or else Have >= Byte_Offset (Byte_Count'Min (Head.Size, Cache_Bytes));
                  --  The track is further behind.
                  Ensure (D, Env, Place + Header_Bytes, Byte_Offset (Byte_Count'Min (Head.Size, Cache_Bytes)), 0, Index,
                          Have, Status);
                  exit when Status /= Ok;
               end loop;
               exit when Status /= Ok;
               for U of Units (1 .. Count) loop
                  if U.Kind = Coded and then U.Key and then U.Size > 0
                    and then Stream_Of (D, U, Head.Kind) = Natural (Track)
                    and then U.Name = D.Streams (Positive (Track)).Form.Name
                  then
                     Value := (Time + U.Shift) * Scale + (if D.Fine then Tick (U.Nanoseconds) else 0);
                     if (if Choice = At_Or_Before then Value <= Target else Value >= Target) then
                        Found := True;
                        Best := Place;
                        Begun := Time;
                        Shown := Value;
                        if Choice = At_Or_After then
                           return;
                        end if;
                     end if;
                  end if;
               end loop;
            end if;
         end loop;
         if Status = End_Of_Stream then
            Status := Ok;
         end if;
      end Look;

      Low    : Byte_Count;
      High   : Byte_Count;
      Margin : Tick := 0;
   begin
      Landed := TS.Unknown;
      if Track = No_Track or else Natural (Track) > D.Streams.Last_Index then
         Status := Invalid_Argument;
         return;
      elsif not D.Can_Seek then
         Status := Not_Seekable;
         return;
      end if;
      D.Scanned := 0;
      Number := 1;
      for K in 2 .. D.Parts.Last_Index loop
         if D.Parts (K).Shift <= Goal then
            Number := K;
         end if;
      end loop;
      loop
         Find_Time (D, Env, Number, Tick'Max (Goal, Tick'First + Disorder) - Disorder, Low, Status);
         if Status /= Ok then
            return;
         end if;
         High := D.Parts (Number).Stop;
         Look (Low, High, False);
         if Status /= Ok then
            return;
         end if;
         if not Found and then Choice = At_Or_Before then
            --  Further and further back.
            declare
               Step : Byte_Count := 1024 * 1024;
            begin
               High := Low;
               while not Found and then High > D.Parts (Number).First loop
                  Low := (if High - D.Parts (Number).First > Step then High - Step else D.Parts (Number).First);
                  Look (Low, High, Low > D.Parts (Number).First);
                  if Status /= Ok then
                     return;
                  end if;
                  High := Low;
                  Step := 2 * Step;
               end loop;
            end;
         end if;
         exit when Found;
         if (if Choice = At_Or_After then Number = D.Parts.Last_Index else Number = 1) then
            Add (Env.Diagnostics, Seek_No_Sync_Point, Warning, "FLV: no place to begin on that side of the target");
            Status := End_Of_Stream;
            return;
         end if;
         Number := (if Choice = At_Or_After then Number + 1 else Number - 1);
      end loop;
      for S of D.Streams loop
         if S.Sound then
            Margin := Tick'Max (Margin, S.Lead);
         end if;
      end loop;
      if Margin > 0 then
         Find_Time (D, Env, Number, Begun - Margin - Disorder, Low, Status);
         if Status /= Ok then
            return;
         end if;
         Low := Byte_Count'Min (Low, Best);
      else
         Low := Best;
      end if;
      Landed := TS.At_Tick (Shown);
      D.Reader := (Place => Low, Part => Number, others => <>);
      D.Unit_Count := 0;
      D.Next_Unit := 1;
      D.Loaded.Storage.Clear;
      for K in 1 .. D.Streams.Last_Index loop
         declare
            S : Stream renames D.Streams (K);
         begin
            S.From := (if S.Sound then Shown / Scale - S.Lead else Begun);
            S.Wait_Key := not S.Sound;
            S.Lost := False;
            S.Current := Setup_At (D, K, Low);
            if S.Current = 0 then
               S.Current := S.Given;
            end if;
         end;
      end loop;
   end Seek;

   overriding procedure Close (D : in out FLV_Demuxer) is
   begin
      D.Cache.Clear;
      D.Cache_Start := 0;
      D.Cache_Length := 0;
      D.Scanned := 0;
      D.Reader := (others => <>);
      D.Parts.Clear;
      D.Mapped := False;
      D.Streams.Clear;
      D.Settled := False;
      D.Setups.Clear;
      D.Kept.Clear;
      D.Next_Kept := 1;
      D.Loaded.Storage.Clear;
      D.Unit_Count := 0;
      D.Next_Unit := 1;
      D.Fine := False;
      D.Told_Late := False;
   end Close;

end Videolib.Internal.Containers.FLV;
