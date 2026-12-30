with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;
with Videolib.Internal.Packet_Bridge;
with Videolib.Internal.Video_Shapes;
with Videolib.Pixel_Formats;
with Videolib.Tracks;

package body Videolib.Internal.Containers.MXF is

   use MXF_Structure;
   use Videolib.Diagnostics;
   use type Byte;
   use type Byte_Array;
   use type Byte_Offset;
   use type Videolib.Tracks.Track_Kind;

   package TS renames Videolib.Timestamps;

   --  The longest run-in, and the most triplets and partitions looked at while a file is opened.
   Max_Run_In          : constant := 65_536;
   Max_Opening_Steps   : constant := 20_000;
   Max_Partitions      : constant := 10_000;
   --  How many packets are made while a file is opened, to learn what its pictures are.
   Max_Opening_Packets : constant := 256;
   --  What is read at a time of a piece that is cut into pictures.
   Chunk               : constant := 65_536;
   --  How much of a picture is looked at to tell whether decoding can start there.
   Peek                : constant := 8_192;
   --  How far the order of pictures may differ from that in the file.
   Max_Reorder         : constant := 32;

   subtype Inter_Codec is Codec_Id with
     Static_Predicate => Inter_Codec in MPEG1_Video | MPEG2_Video | MPEG4_Part2 | AVC | VC1;

   procedure Free is new Ada.Unchecked_Deallocation (MPEG_Units.Cutter, Cutter_Access);

   procedure Warn (Env : in out Environment; Code : Diagnostic_Code; Text : String; Offset : Byte_Count) is
   begin
      Add (Env.Diagnostics, Code, Warning, Text, Offset => Long_Long_Integer (Offset));
   end Warn;

   ---------------------------------------------------------------------------------------------------------------
   --  Triplets

   --  A key and a length.
   --  @field Kind What it holds; Damaged when these bytes are none.
   --  @field First Where the value begins.
   --  @field Size Its size.
   type Triplet is record
      Key   : Label := [others => 0];
      Kind  : Triplet_Kind := Damaged;
      First : Byte_Count := 0;
      Size  : Byte_Count := 0;
   end record;

   function After (Item : Triplet) return Byte_Count is (Item.First + Item.Size);

   --  Read a key and a length. End_Of_Stream at the end of the source, and where only a part of them is left.
   procedure Read_Head
     (D : MXF_Demuxer; Env : in out Environment; Place : Byte_Count; Item : out Triplet; Status : out Status_Code)
   is
      Head : Byte_Array (1 .. 25);
      Many : Byte_Offset;
      Long : Natural_64;
   begin
      Item := (others => <>);
      if Place > D.Size - 17 then
         Status := End_Of_Stream;
         return;
      end if;
      --  One read serves nearly all sources; a source that cannot go back must not be read too far.
      Read_Exact (Env, Place, Head (1 .. 17), Status);
      if Status /= Ok then
         Status := (if Status = Truncated then End_Of_Stream else Status);
         return;
      end if;
      Item.Key := Head (1 .. 16);
      Item.Kind := Kind_Of (Item.Key);
      Item.First := Place + 17;
      Long := Natural_64 (Head (17));
      if Long >= 128 then
         Many := Byte_Offset (Long) - 128;
         if Many not in 1 .. 8 then
            Item.Kind := Damaged;
            return;
         end if;
         Read_Exact (Env, Place + 17, Head (18 .. 17 + Many), Status);
         if Status /= Ok then
            Status := (if Status = Truncated then End_Of_Stream else Status);
            return;
         end if;
         Item.First := Item.First + Byte_Count (Many);
         Long := Value (Head, 18, Positive (Many));
      end if;
      if Long > 2 ** 59 then
         Item.Kind := Damaged;
      else
         Item.Size := Byte_Count (Long);
         if Item.Kind = Damaged and then Item.Size <= D.Size - Item.First and then Item.Key /= [1 .. 16 => 0] then
            --  Some writers have keys of their own, which are passed over like any that aren't known.
            Item.Kind := Other;
         end if;
      end if;
   end Read_Head;

   --  Pass over bytes. A source that cannot seek is only read onwards.
   procedure Pass
     (D : MXF_Demuxer; Env : in out Environment; Offset, Size : Byte_Count; Status : out Status_Code)
   is
      Place : Byte_Count := Offset;
      Left  : Byte_Count := Size;
      Data  : Byte_Array (1 .. 4_096);
      Count : Byte_Offset;
   begin
      Status := Ok;
      if D.Can_Seek then
         return;
      end if;
      while Left > 0 loop
         Count := Byte_Offset (Byte_Count'Min (Left, Data'Length));
         Read_Exact (Env, Place, Data (1 .. Count), Status);
         exit when Status /= Ok;
         Place := Place + Byte_Count (Count);
         Left := Left - Byte_Count (Count);
      end loop;
      if Status = Truncated then
         Status := End_Of_Stream;
      end if;
   end Pass;

   --  Read the pack of a partition. A damaged one has an Item with a Kind other than Partition.
   procedure Read_Pack
     (D : MXF_Demuxer; Env : in out Environment; Place : Byte_Count; Item : out Triplet; Pack : out Partition_Pack;
      Status : out Status_Code)
   is
      Data : Byte_Array (1 .. Least_Pack);
   begin
      Pack := (others => <>);
      Read_Head (D, Env, Place, Item, Status);
      if Status /= Ok or else Item.Kind /= Partition then
         return;
      elsif Item.Size < Least_Pack or else Item.Size > 1_000_000 then
         Item.Kind := Damaged;
         return;
      end if;
      Read_Exact (Env, Item.First, Data, Status);
      if Status = Ok then
         Pack := Pack_Of (Item.Key, Data);
      elsif Status = Truncated then
         Status := End_Of_Stream;
      end if;
   end Read_Pack;

   ---------------------------------------------------------------------------------------------------------------
   --  Time

   --  The time base of edit units.
   function Unit_Base (S : Track_State) return TS.Time_Base is (S.Source.Rate_Below, S.Source.Rate_Above);

   --  Convert between bases; times beyond all limits are the last one.
   function Converted (Time : Tick; From, To : TS.Time_Base; Rounding : TS.Rounding_Mode := TS.Toward_Negative)
     return Tick
   is
      Result : Tick;
      Status : Status_Code;
   begin
      TS.Rescale (Time, From, To, Result, Status, Rounding);
      return (if Status = Ok then Result elsif Time < 0 then -2 ** 60 else 2 ** 60);
   end Converted;

   --  The sample that an edit unit begins with.
   function Sample_At (S : Track_State; Unit : Natural_64) return Natural_64 is
     (Natural_64 (Tick'Max (0, Converted (Tick (Unit), Unit_Base (S), S.Base, TS.Nearest_Half_Down))));

   --  When the next packet of a track is due, in nanoseconds from the start of the presentation.
   function Due (S : Track_State) return Tick is
     (Converted
        ((if S.Source.Info.Kind = Videolib.Tracks.Audio_Track then Tick (S.Sample)
          elsif S.Way = Cut_Pieces then Converted (Tick (S.Unit), Unit_Base (S), S.Base)
          else Tick (S.Unit)) - S.Shift, S.Base, TS.Nanoseconds));

   ---------------------------------------------------------------------------------------------------------------
   --  Index

   --  The part of an index that has an edit unit, or 0.
   function Part_Of (S : Stream_State; Unit : Natural_64) return Natural is
      Low  : Positive := 1;
      High : Natural := S.Index.Last_Index;
      Half : Positive;
   begin
      while Low <= High loop
         Half := (Low + High) / 2;
         if S.Index (Half).Segment.Start > Unit then
            High := Half - 1;
         else
            Low := Half + 1;
         end if;
      end loop;
      if High = 0 or else (S.Index (High).Segment.Length > 0
                           and then Unit - S.Index (High).Segment.Start >= S.Index (High).Segment.Length)
      then
         return 0;
      end if;
      return High;
   end Part_Of;

   --  Where the entry of an edit unit is, or 0.
   function Entry_At (Part : Index_Part; Unit : Natural_64) return Byte_Offset is
     (if Part.Segment.Unit_Bytes > 0 or else Unit < Part.Segment.Start
        or else Unit - Part.Segment.Start >= Part.Segment.Count then 0
      else Part.Segment.Entries + Byte_Offset (Unit - Part.Segment.Start) * Part.Segment.Stride);

   --  Where an edit unit begins in the stream.
   procedure Find_Offset (S : Stream_State; Unit : Natural_64; Offset : out Byte_Count; Found : out Boolean) is
      Number : constant Natural := Part_Of (S, Unit);
      Place  : Byte_Offset;
      Long   : Natural_64;
   begin
      Offset := 0;
      Found := False;
      if Number = 0 then
         return;
      end if;
      declare
         Part : Index_Part renames S.Index.Constant_Reference (Number);
      begin
         if Part.Segment.Unit_Bytes > 0 then
            Long := Unit - Part.Segment.Start;
            Found := Long <= 2 ** 59 / Part.Segment.Unit_Bytes;
            if Found then
               Offset := Part.Base + Byte_Count (Long * Part.Segment.Unit_Bytes);
            end if;
         else
            Place := Entry_At (Part, Unit);
            if Place > 0 then
               Long := Value (Part.Storage.Data.all, Place + 3, 8);
               Found := Long <= 2 ** 59;
               if Found then
                  Offset := Byte_Count (Long);
               end if;
            end if;
         end if;
      end;
   end Find_Offset;

   --  A byte of the entry of an edit unit: 0 the offset to the picture shown there, 2 the flags. 0 without an entry.
   function Entry_Byte (S : Stream_State; Unit : Natural_64; Which : Byte_Offset) return Byte is
      Number : constant Natural := Part_Of (S, Unit);
      Place  : constant Byte_Offset := (if Number = 0 then 0 else Entry_At (S.Index (Number), Unit));
   begin
      return (if Place = 0 then 0 else S.Index (Number).Storage.Data (Place + Which));
   end Entry_Byte;

   --  Which picture in the order of the file is shown at a place.
   function Stored_At (S : Stream_State; Shown : Natural_64) return Natural_64 is
      Offset : constant Byte := Entry_Byte (S, Shown, 0);
      Result : constant Tick := Tick (Shown) + (if Offset < 128 then Tick (Offset) else Tick (Offset) - 256);
   begin
      return Natural_64 (Tick'Max (0, Result));
   end Stored_At;

   --  When a picture is shown, from the index: the place at which it stands there.
   procedure Find_Shown (S : Stream_State; Unit : Natural_64; Shown : out Natural_64; Found : out Boolean) is
   begin
      for Distance in 0 .. Natural_64 (Max_Reorder) loop
         if Unit >= Distance and then Stored_At (S, Unit - Distance) = Unit then
            Shown := Unit - Distance;
            Found := True;
            return;
         elsif Stored_At (S, Unit + Distance) = Unit and then Unit + Distance < S.Total then
            Shown := Unit + Distance;
            Found := True;
            return;
         end if;
      end loop;
      Shown := Unit;
      Found := False;
   end Find_Shown;

   --  Where a place in a stream is in the file, or 0.
   function In_File (D : MXF_Demuxer; S : Stream_State; Offset : Byte_Count) return Byte_Count is
      Result : Byte_Count := 0;
   begin
      for Part of D.Parts when Part.Pack.Body_SID = S.SID loop
         exit when Part.Pack.Body_Offset > Offset;
         Result := Part.Essence + (Offset - Part.Pack.Body_Offset);
      end loop;
      return Result;
   end In_File;

   --  Add an index segment.
   procedure Add_Segment
     (D : in out MXF_Demuxer; Env : in out Environment; Item : Triplet; Room : in out Natural_64;
      Status : out Status_Code)
   is
      Storage : Buffers.Shared_Buffer;
      Part    : Index_Part;
      Placed  : Boolean := False;
   begin
      Status := Ok;
      if Item.Size > Env.Bounds.Max_Packet_Bytes or else Item.Size < 11 then
         Warn (Env, Mxf_Bad_Index, "MXF: an index segment of an impossible size", Item.First);
         return;
      end if;
      Read_Payload (Env, Item.First, Item.Size, Storage, Status);
      if Status in Truncated | End_Of_Stream then
         Status := Ok;
         return;
      elsif Status /= Ok then
         return;
      end if;
      Part.Segment := Segment_Of (Storage.Data.all);
      if not Part.Segment.Valid then
         Warn (Env, Mxf_Bad_Index, "MXF: a damaged index segment", Item.First);
         return;
      elsif Part.Segment.Count > Room then
         Add (Env.Diagnostics, Metadata_Limit, Warning, "MXF: an index beyond Max_Index_Entries");
         return;
      end if;
      if Part.Segment.Unit_Bytes = 0 then
         Part.Storage := Storage;
      end if;
      for S of D.Streams
        when S.SID = Part.Segment.Body_SID or else (Part.Segment.Body_SID = 0 and then D.Streams.Last_Index = 1)
      loop
         for K in 1 .. S.Index.Last_Index loop
            if S.Index (K).Segment.Start = Part.Segment.Start then
               --  A repetition; the longer one is newer.
               if S.Index (K).Segment.Length < Part.Segment.Length and then S.Index (K).Segment.Length > 0 then
                  S.Index.Replace_Element (K, Part);
               end if;
               Placed := True;
            elsif S.Index (K).Segment.Start > Part.Segment.Start then
               S.Index.Insert (K, Part);
               Placed := True;
            end if;
            exit when Placed;
         end loop;
         if not Placed then
            S.Index.Append (Part);
         end if;
         Room := Room - Part.Segment.Count;
         exit;
      end loop;
   end Add_Segment;

   --  Finish the indexes: where edit units of one size begin, and what the entries tell.
   procedure Complete_Index (D : in out MXF_Demuxer) is
      Base  : Byte_Count;
      Next  : Natural_64;
      Space : Byte_Count;
      Unit  : Natural_64;
   begin
      for S of D.Streams loop
         Base := 0;
         Next := 0;
         for K in 1 .. S.Index.Last_Index loop
            if K > 1 and then S.Index (K).Segment.Start > Next then
               --  What comes after a gap isn't used.
               while S.Index.Last_Index >= K loop
                  S.Index.Delete_Last;
               end loop;
            end if;
            exit when K > S.Index.Last_Index;
            declare
               Part : Index_Part renames S.Index.Reference (K);
            begin
               Unit := Part.Segment.Unit_Bytes;
               Part.Base := Base;
               if Unit > 0 then
                  if Part.Segment.Length <= 2 ** 59 / Unit and then Base <= 2 ** 59 then
                     Base := Base + Byte_Count (Part.Segment.Length * Unit);
                  end if;
               else
                  for N in Part.Segment.Start .. Part.Segment.Start + Part.Segment.Length - 1 loop
                     S.Marks := S.Marks or else Entry_Byte (S, N, 2) >= 128;
                     S.Orders := S.Orders or else Entry_Byte (S, N, 0) /= 0;
                  end loop;
               end if;
               Next := Part.Segment.Start + Part.Segment.Length;
            end;
         end loop;
         S.Total := Next;
         if not S.Index.Is_Empty and then S.Index.Last_Element.Segment.Length = 0 then
            --  Edit units of one size up to the end.
            Space := 0;
            for K in 1 .. D.Parts.Last_Index loop
               if D.Parts (K).Pack.Body_SID = S.SID then
                  Space := D.Parts (K).Pack.Body_Offset
                    + (if K < D.Parts.Last_Index then D.Parts (K + 1).At_Place else D.Size)
                    - Byte_Count'Min (D.Parts (K).Essence,
                                      (if K < D.Parts.Last_Index then D.Parts (K + 1).At_Place else D.Size));
               end if;
            end loop;
            S.Total := S.Index.Last_Element.Segment.Start
              + Natural_64 (Space - Byte_Count'Min (Space, S.Index.Last_Element.Base))
                / S.Index.Last_Element.Segment.Unit_Bytes;
         end if;
      end loop;
   end Complete_Index;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures

   --  What the start of a picture tells.
   --  @field Key Whether decoding can start with it.
   --  @field Group Whether a group of pictures begins.
   --  @field Reference The place of an MPEG picture in its group, or -1.
   type Picture_Note is record
      Key       : Boolean := False;
      Group     : Boolean := False;
      Reference : Integer := -1;
   end record;

   function Note_Of (Codec : Codec_Id; Data : Byte_Array) return Picture_Note is
      Result : Picture_Note;
      Code   : Byte;
   begin
      if Codec not in Inter_Codec then
         return (Key => True, others => <>);
      end if;
      for K in Data'First .. Data'Last - 5 loop
         if Data (K) = 0 and then Data (K + 1) = 0 and then Data (K + 2) = 1 then
            Code := Data (K + 3);
            case Codec is
               when MPEG1_Video | MPEG2_Video =>
                  if Code = 16#B8# then
                     Result.Group := True;
                  elsif Code = 0 then
                     Result.Reference := 4 * Natural (Data (K + 4)) + Natural (Data (K + 5)) / 64;
                     Result.Key := Data (K + 5) / 8 mod 8 = 1;
                     return Result;
                  end if;
               when MPEG4_Part2 =>
                  if Code = 16#B6# then
                     Result.Key := Data (K + 4) < 64;
                     return Result;
                  end if;
               when VC1 =>
                  Result.Key := Result.Key or else Code in 16#0E# .. 16#0F#;
                  exit when Code = 16#0D#;
               when others =>
                  Result.Key := Result.Key or else Code mod 32 in 5 | 7;
                  exit when Code mod 32 in 1 .. 5;
            end case;
         end if;
      end loop;
      return Result;
   end Note_Of;

   --  Look at the picture of an edit unit without delivering it.
   procedure Look_At
     (Env : in out Environment; Codec : Codec_Id; First, Size : Byte_Count; Note : out Picture_Note;
      Status : out Status_Code)
   is
      Data : Byte_Array (1 .. Peek);
      Last : constant Byte_Offset := Byte_Offset (Byte_Count'Min (Size, Peek));
   begin
      Status := Ok;
      Note := (others => <>);
      if Codec not in Inter_Codec then
         Note.Key := True;
      elsif Last > 6 then
         Read_Exact (Env, First, Data (1 .. Last), Status);
         if Status = Ok then
            Note := Note_Of (Codec, Data (1 .. Last));
         end if;
      end if;
   end Look_At;

   --  Exchange neighbouring bytes.
   procedure Swap (Data : in out Byte_Array) is
      Kept : Byte;
   begin
      for K in 0 .. Data'Length / 2 - 1 loop
         Kept := Data (Data'First + 2 * Byte_Offset (K));
         Data (Data'First + 2 * Byte_Offset (K)) := Data (Data'First + 2 * Byte_Offset (K) + 1);
         Data (Data'First + 2 * Byte_Offset (K) + 1) := Kept;
      end loop;
   end Swap;

   --  The size of a stored uncompressed picture, or 0 when it isn't known.
   function Raw_Size (V : Videolib.Tracks.Video_Description) return Byte_Count is
      use Videolib.Pixel_Formats;
      Pixels : constant Byte_Count := Byte_Count (V.Coded_Width) * Byte_Count (V.Coded_Height);
   begin
      return
        (if not (V.Size_Known and then V.Format_Known) then 0
         else (case V.Native_Format is
                  when Gray_8                                  => Pixels,
                  when YUYV_422 | YUV422_8                     => 2 * Pixels,
                  when YUV420_8                                => Pixels + Pixels / 2,
                  when RGB_24 | BGR_24                         => 3 * Pixels,
                  when RGBA_32 | BGRA_32 | RGBX_32 | BGRX_32   => 4 * Pixels,
                  when others                                  => 0));
   end Raw_Size;

   ---------------------------------------------------------------------------------------------------------------
   --  Packets

   --  Put a packet into the list, unless it lies outside what is shown.
   procedure Deliver
     (D : in out MXF_Demuxer; Number : Positive; Info : in out Videolib.Packets.Packet_Info;
      Storage : Buffers.Shared_Buffer; First, Last : Byte_Offset)
   is
      S    : Track_State renames D.Tracks (Number);
      Done : Tick;
   begin
      Info.Track := Track_Id (Number);
      Info.Time_Base := S.Base;
      Info.Offset_Known := True;
      if Info.PTS.Known then
         Info.PTS.Value := Info.PTS.Value - S.Shift;
         if Info.Duration.Known and then D.Sought not in 0 | Number then
            Done := Converted (Info.PTS.Value + Info.Duration.Value, S.Base, TS.Nanoseconds);
            Info.Lead_In := Done <= D.Shown;
         end if;
      end if;
      if Info.DTS.Known then
         Info.DTS.Value := Info.DTS.Value - S.Shift;
      end if;
      D.Ready.Append (Packet_Bridge.Make (Info, Storage, First, Last));
   end Deliver;

   --  Deliver one picture: the edit unit S.Unit.
   procedure Give_Picture
     (D : in out MXF_Demuxer; Env : in out Environment; Number : Positive; First, Size : Byte_Count;
      Status : out Status_Code)
   is
      S       : Track_State renames D.Tracks (Number);
      Codec   : constant Codec_Id := S.Source.Info.Codec;
      Home    : Stream_State renames D.Streams (S.Stream);
      Info    : Videolib.Packets.Packet_Info;
      Storage : Buffers.Shared_Buffer;
      Note    : Picture_Note;
      Shown   : Natural_64 := S.Unit;
      Known   : Boolean := True;
      Raw     : constant Byte_Count := (if Codec = Raw_Video then Raw_Size (S.Source.Info.Video) else 0);
      Used    : constant Byte_Count := (if Raw > 0 then Byte_Count'Min (Raw, Size) else Size);
   begin
      if Size = 0 or else (Codec not in Inter_Codec and then Tick (S.Unit) >= S.Stop) then
         --  A picture without data repeats the one before; so does leaving it out.
         S.Unit := S.Unit + 1;
         Pass (D, Env, First, Size, Status);
         return;
      end if;
      Read_Payload (Env, First, Used, Storage, Status);
      if Status /= Ok then
         return;
      end if;
      Pass (D, Env, First + Used, Size - Used, Status);
      if Status /= Ok then
         return;
      end if;
      Note := Note_Of (Codec, Storage.Data (1 .. Byte_Offset'Min (Storage.Data'Last, 65_536)));
      if Codec in MPEG1_Video | MPEG2_Video then
         if Note.Group then
            S.Group := S.Unit;
         end if;
         Known := Note.Reference >= 0;
         Shown := S.Group + Natural_64 (Integer'Max (Note.Reference, 0));
      elsif Codec in Inter_Codec then
         if Home.Orders then
            Find_Shown (Home, S.Unit, Shown, Known);
         else
            --  An index without an order says that there is none to change.
            Known := not Home.Index.Is_Empty;
         end if;
      end if;
      Info.PTS := (if Known then TS.At_Tick (Tick (Shown)) else TS.Unknown);
      Info.DTS := (if Known then TS.Unknown else TS.At_Tick (Tick (S.Unit)));
      Info.Duration := TS.At_Tick (1);
      Info.Keyframe := Note.Key;
      Info.Random_Access := Note.Key;
      Info.Source_Offset := First;
      Info.Index_Known := True;
      Info.Sample_Index := S.Unit;
      S.Unit := S.Unit + 1;
      if S.Waits and then not Note.Key then
         return;
      end if;
      S.Waits := False;
      if S.Source.Change = Swap_Pairs then
         Swap (Storage.Data.all);
      end if;
      if S.Source.Two_Fields and then Raw > 0 and then Used = Raw and then S.Source.Info.Video.Coded_Height mod 2 = 0
      then
         --  The rows of the first field, then those of the second.
         declare
            Woven  : Buffers.Shared_Buffer;
            Rows   : constant Byte_Offset := Byte_Offset (S.Source.Info.Video.Coded_Height);
            Row    : constant Byte_Offset := Byte_Offset (Raw) / Rows;
            Top    : constant Boolean := S.Source.Info.Video.Top_First;
            Stored : Byte_Offset;
         begin
            Buffers.Allocate (Woven, Env.Account, Raw, Status);
            if Status /= Ok then
               return;
            end if;
            for R in 0 .. Rows - 1 loop
               Stored := R / 2 + (if (R mod 2 = 0) = Top then 0 else Rows / 2);
               Woven.Data (R * Row + 1 .. (R + 1) * Row) := Storage.Data (Stored * Row + 1 .. (Stored + 1) * Row);
            end loop;
            Storage := Woven;
         end;
      end if;
      Deliver (D, Number, Info, Storage, 1, Storage.Data'Last);
   end Give_Picture;

   --  Deliver samples: Size bytes that begin with S.Sample.
   procedure Give_Sound
     (D : in out MXF_Demuxer; Env : in out Environment; Number : Positive; First, Size : Byte_Count;
      Status : out Status_Code)
   is
      S        : Track_State renames D.Tracks (Number);
      Info     : Videolib.Packets.Packet_Info;
      Storage  : Buffers.Shared_Buffer;
      Words    : constant Boolean := S.Source.Change = AES3_Words;
      Block    : constant Byte_Count := (if Words then 32 else Byte_Count (S.Source.Block_Bytes));
      Whole    : constant Byte_Count := Size - (if Words then Byte_Count'Min (Size, 4) else 0);
      Count    : Natural_64 := Natural_64 (Whole / Block);
      Skipped  : constant Byte_Offset := (if Words then 4 else 0);
   begin
      if Tick (S.Sample) >= S.Stop or else Count = 0 then
         S.Sample := S.Sample + Count;
         Pass (D, Env, First, Size, Status);
         return;
      end if;
      Read_Payload (Env, First, Size, Storage, Status);
      if Status /= Ok then
         return;
      end if;
      Info.PTS := TS.At_Tick (Tick (S.Sample));
      Info.Keyframe := True;
      Info.Random_Access := True;
      Info.Source_Offset := First;
      S.Sample := S.Sample + Count;
      if Tick (S.Sample) > S.Stop then
         Count := Count - Natural_64 (Tick (S.Sample) - S.Stop);
      end if;
      Info.Duration := TS.At_Tick (Tick (Count));
      if Words then
         --  The sample is in the bits 4 to 27 of a word whose lowest byte comes first.
         declare
            Room : constant Byte_Offset := Byte_Offset (S.Source.Info.Audio.Bits_Per_Sample / 8);
            From : Byte_Offset;
            To   : Byte_Offset := 0;
            Word : Natural_64;
         begin
            Count := Natural_64'Min (Count, 65_535);
            for K in 0 .. Byte_Offset (Count) - 1 loop
               for C in 0 .. Byte_Offset (S.Source.Info.Audio.Channels) - 1 loop
                  From := Skipped + 32 * K + 4 * C + 1;
                  Word := (Natural_64 (Storage.Data (From)) + 2 ** 8 * Natural_64 (Storage.Data (From + 1))
                           + 2 ** 16 * Natural_64 (Storage.Data (From + 2))
                           + 2 ** 24 * Natural_64 (Storage.Data (From + 3))) / 16 mod 2 ** 24;
                  if Room = 2 then
                     Word := Word / 256;
                  end if;
                  --  A sample never needs more room than its word had, so what is read next is still there.
                  for B in 1 .. Room loop
                     Storage.Data (To + B) := Byte (Word mod 256);
                     Word := Word / 256;
                  end loop;
                  To := To + Room;
               end loop;
            end loop;
            Deliver (D, Number, Info, Storage, 1, To);
         end;
      else
         Deliver (D, Number, Info, Storage, 1, Byte_Offset (Byte_Count (Count) * Block));
      end if;
   end Give_Sound;

   --  Take the pictures that a cutter has complete.
   procedure Take_Cut
     (D : in out MXF_Demuxer; Env : in out Environment; Number : Positive; Final : Boolean; Status : out Status_Code)
   is
      S     : Track_State renames D.Tracks (Number);
      Unit  : MPEG_Units.Unit;
      Found : Boolean;
      Info  : Videolib.Packets.Packet_Info;
      Lost  : Boolean;
   begin
      loop
         MPEG_Units.Take (S.Cutter.all, Final, Unit, Found, Status);
         exit when Status /= Ok or else not Found;
         Info := (PTS           => Unit.PTS,
                  DTS           => (if Unit.PTS.Known then TS.Unknown else Unit.DTS),
                  Duration      => (if Unit.Duration > 0 then TS.At_Tick (Tick (Unit.Duration)) else TS.Unknown),
                  Keyframe      => Unit.Key,
                  Random_Access => Unit.Key,
                  Source_Offset => Unit.Offset,
                  Discontinuity => Unit.Broken,
                  others        => <>);
         S.Unit := S.Unit + 1;
         Deliver (D, Number, Info, Unit.Storage, 1, Byte_Offset (Unit.Size));
      end loop;
      MPEG_Units.Take_Damage (S.Cutter.all, Lost);
      if Lost then
         Warn (Env, Mxf_Bad_Element, "MXF: data that belongs to no picture", D.Streams (S.Stream).Now.Place);
      end if;
   end Take_Cut;

   ---------------------------------------------------------------------------------------------------------------
   --  Walking

   --  The track that a piece belongs to, or 0. A track whose number the metadata don't tell gets the first unknown
   --  one of its kind.
   function Track_Of (D : in out MXF_Demuxer; Stream : Positive; Key : Label) return Natural is
      Number : constant Natural_64 := Number_Of (Key);
      Kind   : constant Videolib.Tracks.Track_Kind :=
        (case Key (13) is
            when 5 | 16#15# | 16#18# => Videolib.Tracks.Video_Track,
            when 6 | 16#16#          => Videolib.Tracks.Audio_Track,
            when others              => Videolib.Tracks.Other_Track);
      Numbered : Boolean := False;
   begin
      for K in 1 .. D.Tracks.Last_Index loop
         if D.Tracks (K).Stream = Stream then
            if D.Tracks (K).Source.Number = Number then
               return K;
            end if;
            Numbered := Numbered or else D.Tracks (K).Source.Number > 0;
         end if;
      end loop;
      for K in 1 .. D.Tracks.Last_Index loop
         if D.Tracks (K).Stream = Stream and then D.Tracks (K).Source.Number = 0
           and then D.Tracks (K).Source.Info.Kind = Kind
         then
            D.Tracks (K).Source.Number := Number;
            return K;
         end if;
      end loop;
      return 0;
   end Track_Of;

   --  What Step meets, for those who only look.
   type Meeting is record
      Track : Natural := 0;
      Begun : Boolean := False;
      Unit  : Byte_Count := 0;
      Piece : Triplet;
   end record;

   --  Go over one triplet of a walked stream, from Now on. Met tells which piece it was, whose value is not read.
   procedure Step
     (D : in out MXF_Demuxer; Env : in out Environment; Stream : Positive; Now : in out Cursor; Met : out Meeting;
      Status : out Status_Code)
   is
      Item  : Triplet;
      Pack  : Partition_Pack;
      Start : constant Byte_Count := Now.Place;
   begin
      Met := (others => <>);
      Read_Head (D, Env, Now.Place, Item, Status);
      if Status = End_Of_Stream then
         Now.Done := True;
         Status := Ok;
         return;
      elsif Status /= Ok then
         return;
      end if;
      if Item.Kind /= Damaged and then Item.Size > D.Size - Item.First then
         Warn (Env, Mxf_Truncated, "MXF: the file ends inside a piece", Item.First);
         Now.Done := True;
         return;
      end if;
      case Item.Kind is
         when Damaged =>
            Warn (Env, Mxf_Bad_Element, "MXF: no key where one is expected", Now.Place);
            --  The next partition is a place to go on.
            Now.Done := True;
            for Part of D.Parts when Part.At_Place > Start loop
               Now.Place := Part.At_Place;
               Now.Done := False;
               exit;
            end loop;
            if Now.Done and then Now.Begun = 0 and then Now.Leader = 0 then
               Status := Malformed;
            end if;
            return;
         when Partition =>
            if Item.Size in Least_Pack .. 1_000_000 then
               declare
                  Data : Byte_Array (1 .. Least_Pack);
               begin
                  Read_Exact (Env, Item.First, Data, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  Pack := Pack_Of (Item.Key, Data);
               end;
               Pass (D, Env, Item.First + Least_Pack, Item.Size - Least_Pack, Status);
               Now.Inside := Pack.Body_SID = D.Streams (Stream).SID;
               Now.Header_Bytes := Pack.Header_Bytes;
            else
               Warn (Env, Mxf_Bad_Partition, "MXF: a damaged partition", Now.Place);
               Pass (D, Env, Item.First, Item.Size, Status);
            end if;
         when Primer =>
            if Now.Header_Bytes > Item.Size and then Now.Header_Bytes <= D.Size - Now.Place then
               --  All of the metadata at once.
               Pass (D, Env, Item.First, Now.Header_Bytes - (Item.First - Now.Place), Status);
               Now.Place := Now.Place + Now.Header_Bytes;
               Now.Header_Bytes := 0;
               return;
            end if;
            Pass (D, Env, Item.First, Item.Size, Status);
         when Essence | System =>
            if Now.Inside then
               if Now.Leader = 0 then
                  Now.Leader := Number_Of (Item.Key);
               end if;
               if Now.Leader = Number_Of (Item.Key) then
                  Now.Begun := Now.Begun + 1;
                  Met.Begun := True;
                  Met.Unit := Start;
               end if;
            end if;
            if Now.Inside and then Item.Kind = Essence then
               Met.Track := Track_Of (D, Stream, Item.Key);
               Met.Piece := Item;
            end if;
            if Met.Track = 0 then
               Pass (D, Env, Item.First, Item.Size, Status);
            end if;
         when Encrypted =>
            Add (Env.Diagnostics, Mxf_Protected, Error, "MXF: encrypted pictures or sound",
                 Offset => Long_Long_Integer (Now.Place));
            Status := Protected_Content;
            return;
         when others =>
            Pass (D, Env, Item.First, Item.Size, Status);
      end case;
      Now.Place := After (Item);
      if Status = End_Of_Stream then
         Now.Done := True;
         Status := Ok;
      end if;
   end Step;

   --  Read on in a walked stream; packets go to the list.
   procedure Walk (D : in out MXF_Demuxer; Env : in out Environment; Stream : Positive; Status : out Status_Code) is
      S    : Stream_State renames D.Streams (Stream);
      Met  : Meeting;
      Many : Byte_Offset;
   begin
      if S.Now.Cut_Track > 0 then
         --  Some more of a piece with several pictures.
         declare
            Data : Byte_Array (1 .. Chunk);
         begin
            Many := Byte_Offset (Byte_Count'Min (S.Now.Cut_Left, Chunk));
            Read_Exact (Env, S.Now.Cut_Place, Data (1 .. Many), Status);
            if Status /= Ok then
               return;
            end if;
            MPEG_Units.Feed (D.Tracks (S.Now.Cut_Track).Cutter.all, Data (1 .. Many), Status);
         end;
         if Status /= Ok then
            return;
         end if;
         Met.Track := S.Now.Cut_Track;
         S.Now.Cut_Place := S.Now.Cut_Place + Byte_Count (Many);
         S.Now.Cut_Left := S.Now.Cut_Left - Byte_Count (Many);
         if S.Now.Cut_Left = 0 then
            S.Now.Cut_Track := 0;
         end if;
         Take_Cut (D, Env, Met.Track, False, Status);
         return;
      end if;
      Step (D, Env, Stream, S.Now, Met, Status);
      if Status /= Ok then
         return;
      elsif S.Now.Done then
         for K in 1 .. D.Tracks.Last_Index loop
            if D.Tracks (K).Stream = Stream and then D.Tracks (K).Cutter /= null then
               Take_Cut (D, Env, K, True, Status);
               exit when Status /= Ok;
            end if;
         end loop;
         return;
      elsif Met.Track = 0 then
         return;
      end if;
      declare
         T     : Track_State renames D.Tracks (Met.Track);
         Piece : Triplet renames Met.Piece;
         Start : Byte_Count;
      begin
         if not T.Playable or else After (Piece) <= T.Resume then
            Pass (D, Env, Piece.First, Piece.Size, Status);
         elsif T.Way = Cut_Pieces then
            Start := Byte_Count'Max (Piece.First, T.Resume);
            T.Resume := 0;
            if Piece.Size > 0 then
               MPEG_Units.Mark
                 (T.Cutter.all, T.Clock, (if T.Source.Info.Codec = AVC then T.Clock else T.Leads), Start);
               T.Clock := TS.Unknown;
               S.Now.Cut_Track := Met.Track;
               S.Now.Cut_Place := Start;
               S.Now.Cut_Left := After (Piece) - Start;
            end if;
         elsif Piece.Size > Env.Bounds.Max_Packet_Bytes then
            Add (Env.Diagnostics, Packet_Limit, Error, "MXF: a piece beyond Max_Packet_Bytes",
                 Offset => Long_Long_Integer (Piece.First));
            Status := Over_Limit;
         elsif T.Source.Info.Kind = Videolib.Tracks.Audio_Track then
            Give_Sound (D, Env, Met.Track, Piece.First, Piece.Size, Status);
         else
            Give_Picture (D, Env, Met.Track, Piece.First, Piece.Size, Status);
         end if;
      end;
      if Status in Truncated | End_Of_Stream then
         S.Now.Done := True;
         Status := Ok;
      end if;
   end Walk;

   ---------------------------------------------------------------------------------------------------------------
   --  Tracks in one piece

   --  Where an edit unit of a piece is, and how large; Found is False after the last one.
   procedure Find_Unit
     (D : MXF_Demuxer; S : Track_State; Unit : Natural_64; First, Size : out Byte_Count; Found : out Boolean)
   is
      Stop : Byte_Count;
   begin
      First := 0;
      Size := 0;
      if S.Unit_Bytes > 0 then
         Found := Unit < Natural_64 (S.Size / S.Unit_Bytes);
         if Found then
            First := S.First + Byte_Count (Unit) * S.Unit_Bytes;
            Size := S.Unit_Bytes;
         end if;
         return;
      end if;
      Found := Unit < D.Streams (S.Stream).Total;
      if Found then
         Find_Offset (D.Streams (S.Stream), Unit, First, Found);
      end if;
      if Found then
         Find_Offset (D.Streams (S.Stream), Unit + 1, Stop, Found);
         if not Found or else Stop > S.Size then
            Stop := S.Size;
         end if;
         Found := First < Stop;
         Size := (if Found then Stop - First else 0);
         First := S.First + First;
      end if;
   end Find_Unit;

   --  Samples in a packet of a track in one piece: about a 25th of a second.
   function Block_Of (S : Track_State) return Natural_64 is
     (Natural_64'Max (1, S.Source.Info.Audio.Sample_Rate / 25));

   --  The number of samples of a track in one piece.
   function Samples_In (S : Track_State) return Natural_64 is
     (Natural_64 (S.Size) / Natural_64 (Integer'Max (1, S.Source.Block_Bytes)));

   --  Whether anything is left of a track in one piece.
   function Is_Left (D : MXF_Demuxer; S : Track_State) return Boolean is
      First, Size : Byte_Count;
      Found       : Boolean;
   begin
      if S.Source.Info.Kind = Videolib.Tracks.Audio_Track then
         return Tick (S.Sample) < S.Stop and then S.Sample < Samples_In (S);
      end if;
      Find_Unit (D, S, S.Unit, First, Size, Found);
      return Found and then (S.Source.Info.Codec in Inter_Codec or else Tick (S.Unit) < S.Stop);
   end Is_Left;

   procedure Give_Part (D : in out MXF_Demuxer; Env : in out Environment; Number : Positive; Status : out Status_Code)
   is
      S           : Track_State renames D.Tracks (Number);
      First, Size : Byte_Count;
      Found       : Boolean;
      Count       : Natural_64;
   begin
      Status := Ok;
      if S.Source.Info.Kind = Videolib.Tracks.Audio_Track then
         Count := Natural_64'Min (Block_Of (S), Samples_In (S) - S.Sample);
         Give_Sound (D, Env, Number, S.First + Byte_Count (S.Sample) * Byte_Count (S.Source.Block_Bytes),
                     Byte_Count (Count) * Byte_Count (S.Source.Block_Bytes), Status);
      else
         Find_Unit (D, S, S.Unit, First, Size, Found);
         if Found and then Size > Env.Bounds.Max_Packet_Bytes then
            Add (Env.Diagnostics, Packet_Limit, Error, "MXF: a picture beyond Max_Packet_Bytes",
                 Offset => Long_Long_Integer (First));
            Status := Over_Limit;
         elsif Found then
            Give_Picture (D, Env, Number, First, Size, Status);
         end if;
      end if;
      if Status in Truncated | End_Of_Stream then
         Warn (Env, Mxf_Truncated, "MXF: the file ends inside a track", S.First);
         S.Stop := 0;
         Status := Ok;
      end if;
   end Give_Part;

   --  Make more packets of whichever track is due first. End_Of_Stream when there is nothing left.
   procedure Advance (D : in out MXF_Demuxer; Env : in out Environment; Status : out Status_Code) is
      Best   : Natural := 0;
      Walked : Boolean := False;
      Time   : Tick := Tick'Last;

      procedure Consider (Track : Positive; Walk_It : Boolean) is
         Next : constant Tick := Due (D.Tracks (Track));
      begin
         if Best = 0 or else Next < Time then
            Best := Track;
            Walked := Walk_It;
            Time := Next;
         end if;
      end Consider;
   begin
      for S in 1 .. D.Streams.Last_Index loop
         if D.Streams (S).Walked and then not D.Streams (S).Now.Done then
            --  Its pictures, or its first track, tell how far a stream is.
            declare
               Leader : Natural := 0;
            begin
               for K in 1 .. D.Tracks.Last_Index loop
                  if D.Tracks (K).Stream = S and then D.Tracks (K).Playable
                    and then (Leader = 0 or else (D.Tracks (K).Source.Info.Kind = Videolib.Tracks.Video_Track
                                                  and then D.Tracks (Leader).Source.Info.Kind
                                                           /= Videolib.Tracks.Video_Track))
                  then
                     Leader := K;
                  end if;
               end loop;
               if Leader > 0 then
                  Consider (Leader, True);
               end if;
            end;
         end if;
      end loop;
      for K in 1 .. D.Tracks.Last_Index loop
         if D.Tracks (K).Playable and then D.Tracks (K).Way = One_Piece and then Is_Left (D, D.Tracks (K)) then
            Consider (K, False);
         end if;
      end loop;
      if Best = 0 then
         Status := End_Of_Stream;
      elsif Walked then
         Walk (D, Env, D.Tracks (Best).Stream, Status);
      else
         Give_Part (D, Env, Best, Status);
      end if;
   end Advance;

   overriding procedure Next_Packet
     (D      : in out MXF_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code) is
   begin
      Item := Videolib.Packets.Null_Packet;
      while D.Ready.Is_Empty loop
         Advance (D, Env, Status);
         if Status /= Ok then
            return;
         end if;
      end loop;
      Item := D.Ready.First_Element;
      D.Ready.Delete_First;
      Status := Ok;
   end Next_Packet;

   ---------------------------------------------------------------------------------------------------------------
   --  Opening

   --  Find the first partition.
   procedure Find_Start
     (D : in out MXF_Demuxer; Env : in out Environment; Found : out Boolean; Status : out Status_Code)
   is
      Data : Byte_Array (1 .. Max_Run_In + 14);
      Last : Byte_Offset;
   begin
      Found := False;
      Read_Exact (Env, 0, Data (1 .. 14), Status);
      if Status /= Ok then
         return;
      end if;
      if Kind_Of (Data (1 .. 14) & Byte_Array'[4, 0]) = Partition then
         Found := True;
      elsif D.Can_Seek then
         Read_Available (Env, 0, Data, Last, Status);
         if Status /= Ok then
            return;
         end if;
         for K in 1 .. Last - 13 loop
            if Data (K) = 6 and then Data (K + 13) = 2
              and then Kind_Of (Data (K .. K + 13) & Byte_Array'[4, 0]) = Partition
            then
               D.Run_In := Byte_Count (K - 1);
               Found := True;
               exit;
            end if;
         end loop;
      end if;
   end Find_Start;

   --  Add a partition, found out of order or twice.
   procedure Add_Partition (D : in out MXF_Demuxer; Place : Byte_Count; Pack : Partition_Pack) is
   begin
      for K in reverse 1 .. D.Parts.Last_Index loop
         if D.Parts (K).At_Place = Place then
            return;
         elsif D.Parts (K).At_Place < Place then
            D.Parts.Insert (K + 1, Part_State'(At_Place => Place, Pack => Pack, Essence => 0));
            return;
         end if;
      end loop;
      D.Parts.Prepend (Part_State'(At_Place => Place, Pack => Pack, Essence => 0));
   end Add_Partition;

   --  Find the partitions of a file that can be read anywhere: from the list at its end, else from the last partition
   --  back, else by going through it.
   procedure Find_Partitions
     (D : in out MXF_Demuxer; Env : in out Environment; First : Partition_Pack; Status : out Status_Code)
   is
      Item  : Triplet;
      Pack  : Partition_Pack;
      Tail  : Byte_Array (1 .. 4);
      Place : Byte_Count;
      Next  : Byte_Count;

      procedure Read_List is
         Storage : Buffers.Shared_Buffer;
         Length  : Byte_Count;
      begin
         if D.Size < 64 then
            return;
         end if;
         Read_Exact (Env, D.Size - 4, Tail, Status);
         if Status /= Ok then
            return;
         end if;
         Length := Byte_Count (Value (Tail, 1, 4));
         if Length not in 21 .. 12 * Max_Partitions + 64 or else Length > D.Size then
            return;
         end if;
         Read_Head (D, Env, D.Size - Length, Item, Status);
         if Status /= Ok or else Item.Kind /= Partition_List or else After (Item) /= D.Size then
            Status := (if Status = End_Of_Stream then Ok else Status);
            return;
         end if;
         Read_Payload (Env, Item.First, Item.Size, Storage, Status);
         if Status /= Ok then
            return;
         end if;
         for K in 0 .. Byte_Offset (Item.Size - 4) / 12 - 1 loop
            Place := D.Run_In + Byte_Count (Natural_64'Min (Value (Storage.Data.all, 12 * K + 5, 8), 2 ** 59));
            if Place < D.Size then
               Read_Pack (D, Env, Place, Item, Pack, Status);
               if Status = End_Of_Stream then
                  Status := Ok;
               elsif Status /= Ok then
                  return;
               elsif Item.Kind = Partition then
                  Add_Partition (D, Place, Pack);
               end if;
            end if;
         end loop;
      end Read_List;
   begin
      Add_Partition (D, D.Run_In, First);
      Status := Ok;
      Read_List;
      if Status /= Ok or else D.Parts.Last_Index > 1 then
         return;
      end if;
      Next := (if First.Footer_At > 0 then D.Run_In + First.Footer_At else 0);
      while Next in D.Run_In + 1 .. D.Size - 1 and then D.Parts.Last_Index < Max_Partitions loop
         Place := Next;
         Read_Pack (D, Env, Place, Item, Pack, Status);
         if Status = End_Of_Stream then
            Status := Ok;
            exit;
         elsif Status /= Ok then
            return;
         end if;
         exit when Item.Kind /= Partition;
         Add_Partition (D, Place, Pack);
         Next := D.Run_In + Pack.Previous;
         exit when Next >= Place;
      end loop;
      if D.Parts.Last_Index > 1 and then Next = D.Run_In then
         return;
      end if;
      Place := D.Run_In;
      for Count in 1 .. Max_Opening_Steps loop
         Read_Pack (D, Env, Place, Item, Pack, Status);
         if Status = End_Of_Stream then
            Status := Ok;
            exit;
         elsif Status /= Ok then
            return;
         end if;
         exit when Item.Kind = Damaged or else Item.Size >= D.Size - Item.First;
         if Item.Kind = Partition then
            Add_Partition (D, Place, Pack);
            exit when D.Parts.Last_Index >= Max_Partitions;
         end if;
         Place := After (Item);
      end loop;
   end Find_Partitions;

   --  Read the metadata of a partition; Place is where the partition begins and becomes where its rest does.
   procedure Read_Description
     (D : MXF_Demuxer; Env : in out Environment; Pack : Partition_Pack; Place : in out Byte_Count;
      Result : out Description; Status : out Status_Code)
   is
      Item    : Triplet;
      Start   : Byte_Count := 0;
      Storage : Buffers.Shared_Buffer;
      Length  : Byte_Count := 0;
   begin
      Result := (others => <>);
      Read_Head (D, Env, Place, Item, Status);
      if Status /= Ok then
         return;
      end if;
      --  The pack itself was read.
      Place := After (Item);
      for Count in 1 .. 64 loop
         Read_Head (D, Env, Place, Item, Status);
         if Status /= Ok then
            Status := (if Status = End_Of_Stream then Ok else Status);
            return;
         end if;
         exit when Item.Kind = Primer;
         if Item.Kind /= Other then
            return;
         end if;
         Pass (D, Env, Item.First, Item.Size, Status);
         if Status /= Ok then
            return;
         end if;
         Place := After (Item);
      end loop;
      if Item.Kind /= Primer then
         return;
      end if;
      Start := Place;
      if Pack.Header_Bytes > Item.Size then
         Length := Pack.Header_Bytes;
      elsif D.Can_Seek then
         --  The size was never written.
         for Count in 1 .. Max_Opening_Steps loop
            exit when Item.Kind not in Primer | MXF_Structure.Metadata | Other;
            Place := After (Item);
            exit when Place - Start > Env.Bounds.Max_Metadata_Bytes;
            Read_Head (D, Env, Place, Item, Status);
            exit when Status /= Ok;
         end loop;
         Length := Place - Start;
      end if;
      if Length = 0 then
         Status := Malformed;
         return;
      elsif Length > Env.Bounds.Max_Metadata_Bytes then
         Add (Env.Diagnostics, Metadata_Limit, Error, "MXF: header metadata beyond Max_Metadata_Bytes");
         Status := Over_Limit;
         return;
      end if;
      if D.Can_Seek then
         Read_Payload (Env, Start, Byte_Count'Min (Length, D.Size - Start), Storage, Status);
         if Status = Ok then
            Read_Metadata (Storage.Data.all, Env.Bounds.Max_Tracks, Result);
         end if;
      else
         --  The key and length were read already: the sets follow the primer pack, which is only needed for tags that
         --  are not fixed.
         declare
            Known : constant Byte_Count := Item.First - Start;
            Size  : Byte_Count := Item.Size;
            Tail  : Byte_Offset;
         begin
            Buffers.Allocate (Storage, Env.Account, Length, Status);
            if Status /= Ok then
               return;
            end if;
            Tail := Byte_Offset (Known);
            Storage.Data (1 .. 16) := Item.Key;
            Storage.Data (17) := (if Tail = 17 then Byte (Size) else 128 + Byte (Tail - 17));
            for K in reverse 18 .. Tail loop
               Storage.Data (K) := Byte (Size mod 256);
               Size := Size / 256;
            end loop;
            Read_Exact (Env, Item.First, Storage.Data (Tail + 1 .. Storage.Data'Last), Status);
            if Status = Ok then
               Read_Metadata (Storage.Data.all, Env.Bounds.Max_Tracks, Result);
            end if;
         end;
      end if;
      Place := Start + Length;
   end Read_Description;

   --  Read what comes before the essence of each partition: find where that begins, and gather the index.
   procedure Read_Partitions (D : in out MXF_Demuxer; Env : in out Environment; Status : out Status_Code) is
      Room  : Natural_64 := Env.Bounds.Max_Index_Entries;
      Item  : Triplet;
      Place : Byte_Count;
   begin
      Status := Ok;
      for Part of D.Parts loop
         Place := Part.At_Place;
         for Count in 1 .. Max_Opening_Steps loop
            Read_Head (D, Env, Place, Item, Status);
            exit when Status /= Ok or else Item.Kind in Essence | System | Encrypted | Damaged | Partition_List
              or else (Item.Kind = Partition and then Count > 1) or else Item.Size > D.Size - Item.First;
            if Item.Kind = MXF_Structure.Index then
               Add_Segment (D, Env, Item, Room, Status);
               exit when Status /= Ok;
            end if;
            if Item.Kind = Primer and then Part.Pack.Header_Bytes > Item.Size
              and then Part.Pack.Header_Bytes <= D.Size - Place
            then
               Place := Place + Part.Pack.Header_Bytes;
            else
               Place := After (Item);
            end if;
         end loop;
         if Status = End_Of_Stream then
            Status := Ok;
         elsif Status /= Ok then
            return;
         end if;
         Part.Essence := Place;
      end loop;
      Complete_Index (D);
   end Read_Partitions;

   --  Decide how the tracks of a stream are delivered, from its first pieces.
   procedure Choose_Ways (D : in out MXF_Demuxer; Env : in out Environment; Stream : Positive; Status : out Status_Code)
   is
      S     : Stream_State renames D.Streams (Stream);
      Start : Byte_Count := 0;
      Place : Byte_Count;
      Now   : Cursor;
      Met   : Meeting;
      Unit  : Byte_Count := 0;
      Found : Boolean;
      Clips : Boolean := True;
      Any   : Boolean := False;

      --  Nothing of the stream is here.
      procedure Give_Up is
      begin
         for T of D.Tracks when T.Stream = Stream loop
            T.Playable := False;
            T.Source.Info.Support := Unsupported_Feature;
         end loop;
         Add (Env.Diagnostics, Mxf_External_Essence, Warning, "MXF: a track whose data are not in this file");
      end Give_Up;
   begin
      Status := Ok;
      for Part of D.Parts when Part.Pack.Body_SID = S.SID loop
         Start := Part.Essence;
         exit;
      end loop;
      if Start = 0 then
         Give_Up;
         return;
      end if;
      S.Now.Place := Start;
      S.Now.Inside := True;
      Find_Offset (S, 1, Unit, Found);
      if not Found then
         Unit := 0;
      end if;
      Now := S.Now;
      for Count in 1 .. 64 loop
         Step (D, Env, Stream, Now, Met, Status);
         exit when Status /= Ok or else Now.Done or else (Met.Begun and then Now.Begun > 1);
         if Met.Track > 0 then
            declare
               T : Track_State renames D.Tracks (Met.Track);
            begin
               T.First := Met.Piece.First;
               T.Size := Met.Piece.Size;
               --  Labels are not always right: a piece larger than its edit unit holds more than one.
               if (T.Source.Wrapped = Clip_Wrapping
                   or else (Unit > 0 and then T.Size >= 2 * Unit))
                 and then not (T.Source.Wrapped = Frame_Wrapping and then Unit = 0)
               then
                  T.Way := One_Piece;
               elsif T.Source.Wrapped = Other_Wrapping and then T.Source.Info.Codec in Inter_Codec then
                  T.Way := Cut_Pieces;
               end if;
               if T.Way = One_Piece and then T.Source.Info.Kind = Videolib.Tracks.Video_Track then
                  if T.Source.Info.Codec = Raw_Video then
                     T.Unit_Bytes := (Raw_Size (T.Source.Info.Video) + Byte_Count (T.Source.Alignment) - 1)
                       / Byte_Count (T.Source.Alignment) * Byte_Count (T.Source.Alignment);
                  elsif S.Total = 0 and then T.Source.Info.Codec not in Inter_Codec and then T.Source.Length > 0
                    and then T.Size mod Byte_Count (T.Source.Length) = 0
                  then
                     T.Unit_Bytes := T.Size / Byte_Count (T.Source.Length);
                  end if;
                  if T.Unit_Bytes = 0 and then S.Total = 0 then
                     if T.Source.Info.Codec in Inter_Codec then
                        T.Way := Cut_Pieces;
                     else
                        T.Playable := False;
                        T.Source.Info.Support := Unsupported_Feature;
                        Warn (Env, Mxf_Bad_Index, "MXF: pictures in one piece without an index", T.First);
                     end if;
                  end if;
               end if;
               Any := True;
               Clips := Clips and then T.Way = One_Piece;
            end;
         end if;
      end loop;
      if Status in Ok | Malformed and then not Any and then Now.Done and then S.SID = 0 then
         Status := Ok;
         Give_Up;
         return;
      elsif Status = Malformed or else (Status = Ok and then not Any) then
         Status := Ok;
         Clips := False;
      end if;
      S.Walked := not Clips;
      if S.Walked then
         for T of D.Tracks when T.Stream = Stream and then T.Way = One_Piece loop
            --  A piece for all, among others that are not.
            T.Way := (if T.Source.Info.Codec in Inter_Codec then Cut_Pieces else Pieces);
         end loop;
      end if;
      --  An index that leads nowhere is none.
      Find_Offset (S, 0, Unit, Found);
      if S.Walked and then Found then
         declare
            Item : Triplet;
         begin
            Place := In_File (D, S, Unit);
            Read_Head (D, Env, Place, Item, Status);
            if Status = End_Of_Stream or else (Status = Ok and then Item.Kind not in Essence | System) then
               Status := Ok;
               Warn (Env, Mxf_Bad_Index, "MXF: the index does not lead to pictures or sound", Place);
               S.Index.Clear;
               S.Total := 0;
               S.Marks := False;
               S.Orders := False;
            end if;
         end;
      end if;
      S.Frontier := S.Now;
   end Choose_Ways;

   --  Begin to cut the pictures of a track.
   procedure Start_Cutter
     (S : Track_State; Env : in out Environment; Quiet : Boolean; Item : in out Cutter_Access; Status : out Status_Code)
   is
      Setup : Byte_Array (1 .. Byte_Offset (S.Source.Info.Codec_Private.Length));
   begin
      if Item = null then
         Item := new MPEG_Units.Cutter;
      end if;
      MPEG_Units.Start
        (Item.all, Video_Shapes.Form_Of (S.Source.Info.Codec), Env.Account, Env.Bounds.Max_Packet_Bytes,
         Counted => True, Quiet => Quiet);
      Status := Ok;
      MPEG_Units.Set_Rate (Item.all, S.Source.Rate_Above, S.Source.Rate_Below);
      if S.Source.Info.Codec = MPEG4_Part2 and then Setup'Length > 0 then
         --  Headers that the stream may not have.
         for K in Setup'Range loop
            Setup (K) := S.Source.Info.Codec_Private (S.Source.Info.Codec_Private.First_Index + Natural (K) - 1);
         end loop;
         MPEG_Units.Feed (Item.all, Setup, Status);
      end if;
   end Start_Cutter;

   overriding procedure Open
     (D      : in out MXF_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      Found   : Boolean;
      Item    : Triplet;
      Pack    : Partition_Pack;
      Place   : Byte_Count;
      Said    : Description;
      Longest : Tick := 0;

      procedure Refuse (Code : Diagnostic_Code; Text : String; Reason : Status_Code := Malformed) is
      begin
         Add (Env.Diagnostics, Code, Detail => Text);
         Status := Reason;
      end Refuse;

      --  Take what the metadata say.
      procedure Take_Tracks is
         State : Track_State;
      begin
         for Source of Said.Tracks loop
            State := (Source => Source, others => <>);
            State.Playable := Source.Info.Support = Ok;
            if State.Source.Body_SID = 0 then
               --  Not told: the first stream there is.
               State.Source.Body_SID := Pack.Body_SID;
               for Part of D.Parts when Part.Pack.Body_SID > 0 loop
                  State.Source.Body_SID := Part.Pack.Body_SID;
                  exit;
               end loop;
            end if;
            if Source.Edited then
               Warn (Env, Mxf_Edits_Ignored, "MXF: a track is shown in several parts; all of it is played as stored",
                     D.Run_In);
               State.Source.First := 0;
               State.Source.Length := -1;
            end if;
            State.Stream := D.Streams.Last_Index + 1;
            for K in 1 .. D.Streams.Last_Index loop
               if D.Streams (K).SID = State.Source.Body_SID then
                  State.Stream := K;
               end if;
            end loop;
            if State.Stream > D.Streams.Last_Index then
               D.Streams.Append (Stream_State'(SID => State.Source.Body_SID, others => <>));
            end if;
            D.Tracks.Append (State);
         end loop;
      end Take_Tracks;

      --  Set the times of a track, once it is known how it is delivered.
      procedure Set_Times (T : in out Track_State) is
         Length : Tick := T.Source.Length;
         Home   : Stream_State renames D.Streams (T.Stream);
      begin
         if Length < 0 and then Home.Total > T.Source.First then
            Length := Tick (Home.Total - T.Source.First);
         end if;
         if T.Source.Info.Kind = Videolib.Tracks.Audio_Track then
            T.Base := (1, Positive_64 (Natural_64'Max (1, T.Source.Info.Audio.Sample_Rate)));
         elsif T.Way = Cut_Pieces then
            T.Base := TS.MPEG_Clock;
         else
            T.Base := Unit_Base (T);
         end if;
         T.Shift := Converted (Tick (T.Source.First), Unit_Base (T), T.Base, TS.Nearest_Half_Down);
         if Length > 0 then
            T.Stop := Converted (Tick (T.Source.First) + Length, Unit_Base (T), T.Base, TS.Nearest_Half_Down);
            T.Source.Info.Duration := TS.At_Tick (T.Stop - T.Shift);
            Longest := Tick'Max (Longest, Converted (T.Stop - T.Shift, T.Base, TS.Nanoseconds));
         end if;
         T.Source.Info.Time_Base := T.Base;
         T.Source.Info.Start := TS.At_Tick (0);
      end Set_Times;

      --  Describe a track by its first picture, where the metadata don't tell enough.
      procedure Describe (T : in out Track_State; Data : Byte_Array) is
      begin
         if T.Way /= Cut_Pieces and then T.Source.Info.Codec in Inter_Codec then
            Start_Cutter (T, Env, True, T.Cutter, Status);
            if Status = Ok then
               MPEG_Units.Feed (T.Cutter.all, Data, Status);
            end if;
            declare
               Unit  : MPEG_Units.Unit;
               Seen  : Boolean;
            begin
               if Status = Ok then
                  MPEG_Units.Take (T.Cutter.all, True, Unit, Seen, Status);
               end if;
            end;
            Video_Shapes.Describe (T.Source.Info, MPEG_Units.Shape (T.Cutter.all), Env.Bounds.Max_Metadata_Field);
            MPEG_Units.Clear (T.Cutter.all);
            Free (T.Cutter);
         elsif T.Way = Cut_Pieces then
            Video_Shapes.Describe (T.Source.Info, MPEG_Units.Shape (T.Cutter.all), Env.Bounds.Max_Metadata_Field);
         end if;
      end Describe;

      --  Make packets until there is a picture of every track that needs one, and describe the tracks by them.
      procedure Look_At_Pictures is
         Waiting : Natural := 0;
         Seen    : array (1 .. D.Tracks.Last_Index) of Boolean := [others => False];
      begin
         for T of D.Tracks loop
            if T.Playable and then T.Source.Info.Codec in Inter_Codec then
               Waiting := Waiting + 1;
            end if;
         end loop;
         while Waiting > 0 and then Natural (D.Ready.Length) < Max_Opening_Packets loop
            declare
               Before : constant Natural := Natural (D.Ready.Length);
               Made   : Packet_Lists.Cursor;
            begin
               Advance (D, Env, Status);
               exit when Status /= Ok;
               if Natural (D.Ready.Length) > Before then
                  Made := D.Ready.Last;
                  declare
                     Packet : constant Videolib.Packets.Packet := Packet_Lists.Element (Made);
                     Number : constant Positive := Positive (Packet.Info.Track);

                     procedure Look (Data : Byte_Array) is
                     begin
                        Describe (D.Tracks (Number), Data);
                     end Look;
                  begin
                     if D.Tracks (Number).Source.Info.Codec in Inter_Codec and then not Seen (Number) then
                        Seen (Number) := True;
                        Waiting := Waiting - 1;
                        Packet.Read_Payload (Look'Access);
                        exit when Status /= Ok;
                     end if;
                  end;
               end if;
            end;
         end loop;
         if Status = End_Of_Stream then
            Status := Ok;
         end if;
      end Look_At_Pictures;

      procedure Choose (Kind : Videolib.Tracks.Track_Kind) is
      begin
         for T of Info.Tracks loop
            if T.Kind = Kind and then T.Support = Ok then
               T.Default := True;
               exit;
            end if;
         end loop;
      end Choose;
   begin
      Info := (others => <>);
      Close (D);
      D.Can_Seek := Videolib.Sources.Can_Seek (Env.Source.all) and then Videolib.Sources.Size_Known (Env.Source.all);
      D.Size := (if D.Can_Seek then Videolib.Sources.Size (Env.Source.all) else 2 ** 60);
      Find_Start (D, Env, Found, Status);
      if Status /= Ok then
         return;
      elsif not Found then
         Refuse (Mxf_Bad_Partition, "MXF: no partition at the start");
         return;
      end if;
      Read_Pack (D, Env, D.Run_In, Item, Pack, Status);
      if Status /= Ok then
         return;
      elsif Item.Kind /= Partition then
         Refuse (Mxf_Bad_Partition, "MXF: the first partition is damaged");
         return;
      end if;
      if D.Can_Seek then
         Find_Partitions (D, Env, Pack, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      Place := D.Run_In;
      Read_Description (D, Env, Pack, Place, Said, Status);
      if Status /= Ok then
         return;
      end if;
      if D.Can_Seek and then not Pack.Complete then
         --  The last partition with metadata has the final ones.
         for K in reverse 2 .. D.Parts.Last_Index loop
            --  The last one of all may have metadata without saying so.
            if D.Parts (K).Pack.Header_Bytes > 0 or else K = D.Parts.Last_Index then
               declare
                  Later : Description;
                  Spot  : Byte_Count := D.Parts (K).At_Place;
               begin
                  Read_Description (D, Env, D.Parts (K).Pack, Spot, Later, Status);
                  if Status not in Ok | Malformed | Truncated | End_Of_Stream then
                     return;
                  elsif Status = Ok and then not Later.Tracks.Is_Empty then
                     Said := Later;
                  end if;
                  Status := Ok;
               end;
               exit when D.Parts (K).Pack.Header_Bytes > 0;
            end if;
         end loop;
      end if;
      if not Said.Found then
         Refuse (Mxf_Bad_Metadata, "MXF: nothing describes the tracks");
         return;
      elsif Said.External then
         Refuse (Mxf_External_Essence, "MXF: the pictures and sound are in other files", Unsupported_Feature);
         return;
      elsif Said.Tracks.Is_Empty then
         Refuse (Mxf_Bad_Metadata, "MXF: no pictures or sound");
         return;
      end if;
      Take_Tracks;
      if (for some T of D.Tracks => T.Source.Info.Encrypted) then
         Add (Env.Diagnostics, Mxf_Protected, Warning, "MXF: encrypted tracks");
      end if;
      if D.Can_Seek then
         Read_Partitions (D, Env, Status);
         for K in 1 .. D.Streams.Last_Index loop
            exit when Status /= Ok;
            Choose_Ways (D, Env, K, Status);
         end loop;
         if Status /= Ok then
            return;
         end if;
      else
         --  Only what comes in turn can be read: the stream of the first partition that has one, piece by piece.
         for K in 1 .. D.Streams.Last_Index loop
            D.Streams (K).Now.Place := Place;
            D.Streams (K).Now.Inside := Pack.Body_SID = D.Streams (K).SID;
            D.Streams (K).Walked := K = 1;
         end loop;
         for T of D.Tracks loop
            if T.Stream > 1 or else T.Source.Wrapped = Clip_Wrapping then
               T.Playable := False;
               T.Source.Info.Support := Unsupported_Feature;
               Warn (Env, Mxf_Bad_Element, "MXF: a track that needs a source that can seek", Place);
            elsif T.Source.Wrapped = Other_Wrapping and then T.Source.Info.Codec in Inter_Codec then
               T.Way := Cut_Pieces;
            end if;
         end loop;
      end if;
      for T of D.Tracks loop
         Set_Times (T);
         if T.Way = Cut_Pieces and then T.Playable then
            Start_Cutter (T, Env, False, T.Cutter, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
      end loop;
      Look_At_Pictures;
      if Status /= Ok then
         return;
      end if;
      for K in 1 .. D.Tracks.Last_Index loop
         D.Tracks (K).Source.Info.Id := Track_Id (K);
         if D.Tracks (K).Source.Info.Support /= Ok then
            D.Tracks (K).Playable := False;
         end if;
         Info.Tracks.Append (D.Tracks (K).Source.Info);
      end loop;
      Choose (Videolib.Tracks.Video_Track);
      Choose (Videolib.Tracks.Audio_Track);
      if Longest > 0 then
         Info.Duration := TS.At_Tick (Longest);
      end if;
      Info.Brand := Ada.Strings.Unbounded.To_Unbounded_String ("MXF");
      Info.Seekable := D.Can_Seek;
      Status := Ok;
   end Open;

   ---------------------------------------------------------------------------------------------------------------
   --  Seeking

   --  Where decoding begins: the edit unit, and when it is shown in the base of its track, counted from the start of
   --  the stream. A track that is cut has a place in the file instead.
   type Landing is record
      Found : Boolean := False;
      Unit  : Natural_64 := 0;
      Place : Byte_Count := 0;
      Shown : Tick := 0;
      Leads : TS.Timestamp;
   end record;

   --  Go on with the way points of a stream without an index until there are Wanted.
   procedure Extend
     (D : in out MXF_Demuxer; Env : in out Environment; Stream : Positive; Wanted : Natural_64;
      Status : out Status_Code)
   is
      S     : Stream_State renames D.Streams (Stream);
      Met   : Meeting;
      Note  : Picture_Note;
      Mark  : Landmark;
      Group : Natural_64 := 0;
   begin
      Status := Ok;
      for K in reverse 0 .. S.Way_Points.Last_Index loop
         if S.Way_Points (K).Key then
            Group := Natural_64 (K);
            exit;
         end if;
      end loop;
      while Status = Ok and then not S.Frontier.Done and then Natural_64 (S.Way_Points.Length) < Wanted loop
         if D.Scanned > Env.Bounds.Max_Seek_Scan_Bytes
           or else Natural_64 (S.Way_Points.Length) >= Env.Bounds.Max_Index_Entries
         then
            Add (Env.Diagnostics, Metadata_Limit, Warning, "MXF: seeking without an index beyond Max_Seek_Scan_Bytes");
            exit;
         end if;
         Step (D, Env, Stream, S.Frontier, Met, Status);
         D.Scanned := D.Scanned + 32;
         if Status = Ok and then Met.Begun then
            S.Way_Points.Append
              (Landmark'(Place => Met.Unit, Key => True, Shown => Tick (S.Way_Points.Length)));
         end if;
         if Status = Ok and then Met.Track > 0 and then not S.Way_Points.Is_Empty
           and then D.Tracks (Met.Track).Source.Info.Codec in Inter_Codec
         then
            Look_At (Env, D.Tracks (Met.Track).Source.Info.Codec, Met.Piece.First, Met.Piece.Size, Note, Status);
            D.Scanned := D.Scanned + Peek;
            Mark := S.Way_Points.Last_Element;
            if Note.Group then
               Group := Natural_64 (S.Way_Points.Last_Index);
            end if;
            Mark.Key := Note.Key;
            if Note.Reference >= 0 then
               Mark.Shown := Tick (Group) + Tick (Note.Reference);
            end if;
            S.Way_Points.Replace_Element (S.Way_Points.Last_Index, Mark);
         end if;
      end loop;
   end Extend;

   --  Find a picture of a track whose edit units are known.
   procedure Find_Picture
     (D : in out MXF_Demuxer; Env : in out Environment; Number : Positive; Target : Tick; Choice : Sync_Choice;
      Result : out Landing; Status : out Status_Code)
   is
      S      : Track_State renames D.Tracks (Number);
      Home   : Stream_State renames D.Streams (S.Stream);
      Codec  : constant Codec_Id := S.Source.Info.Codec;
      Indexed : constant Boolean := S.Way = One_Piece or else not Home.Index.Is_Empty;
      Wanted : constant Natural_64 := Natural_64 (Tick'Max (0, Tick'Min (Target, 2 ** 40)));
      Total  : Natural_64;
      Unit   : Natural_64;

      --  Whether decoding can start at Unit, and when it is shown.
      procedure Look (Key : out Boolean; Shown : out Tick) is
         First, Size : Byte_Count;
         Found       : Boolean;
         Note        : Picture_Note;
         Place       : Natural_64;
         Now         : Cursor;
         Met         : Meeting;
      begin
         Key := True;
         Shown := Tick (Unit);
         if not Indexed then
            Key := Home.Way_Points (Natural (Unit)).Key;
            Shown := Home.Way_Points (Natural (Unit)).Shown;
            return;
         elsif Codec not in Inter_Codec then
            return;
         elsif Home.Marks and then Entry_Byte (Home, Unit, 2) < 128 then
            Key := False;
            return;
         end if;
         --  Look at the picture itself.
         if S.Way = One_Piece then
            Find_Unit (D, S, Unit, First, Size, Found);
         else
            Find_Offset (Home, Unit, First, Found);
            Now.Place := (if Found then In_File (D, Home, First) else 0);
            Now.Inside := True;
            Found := Found and then Now.Place > 0;
            Size := 0;
            for Count in 1 .. 64 loop
               exit when not Found;
               Step (D, Env, S.Stream, Now, Met, Status);
               if Status /= Ok then
                  return;
               end if;
               exit when Met.Track = Number;
               Found := not Now.Done;
            end loop;
            Found := Found and then Met.Track = Number;
            First := Met.Piece.First;
            Size := Met.Piece.Size;
         end if;
         if not Found then
            Key := False;
            return;
         end if;
         Look_At (Env, Codec, First, Size, Note, Status);
         D.Scanned := D.Scanned + Peek;
         Key := Note.Key;
         if Note.Reference >= 0 then
            Shown := Tick (Unit) + Tick (if Note.Group then Note.Reference else 0);
         elsif Home.Orders then
            Find_Shown (Home, Unit, Place, Found);
            Shown := Tick (Place);
         end if;
      end Look;

      Key   : Boolean;
      Shown : Tick;
   begin
      Result := (others => <>);
      Status := Ok;
      if not Indexed then
         Extend (D, Env, S.Stream, Wanted + 1 + (if Codec in Inter_Codec then Max_Reorder else 0), Status);
         if Status /= Ok then
            return;
         end if;
         Total := Natural_64 (Home.Way_Points.Length);
      elsif S.Unit_Bytes > 0 then
         Total := Natural_64 (S.Size / S.Unit_Bytes);
      else
         Total := Home.Total;
      end if;
      if Total = 0 then
         return;
      end if;
      if Choice = At_Or_Before then
         Unit := Natural_64'Min (Wanted, Total - 1);
         loop
            Look (Key, Shown);
            exit when Status /= Ok;
            if Key and then Shown <= Tick (Wanted) then
               Result := (True, Unit, 0, Shown, others => <>);
               return;
            end if;
            exit when Unit = 0 or else D.Scanned > Env.Bounds.Max_Seek_Scan_Bytes;
            Unit := Unit - 1;
         end loop;
      else
         Unit := (if Codec in Inter_Codec then Wanted - Natural_64'Min (Wanted, Max_Reorder) else Wanted);
         loop
            if Unit >= Total and then not Indexed then
               Extend (D, Env, S.Stream, Unit + 1, Status);
               Total := Natural_64 (Home.Way_Points.Length);
            end if;
            exit when Status /= Ok or else Unit >= Total or else D.Scanned > Env.Bounds.Max_Seek_Scan_Bytes;
            Look (Key, Shown);
            exit when Status /= Ok;
            if Key and then Shown >= Tick (Wanted) then
               Result := (True, Unit, 0, Shown, others => <>);
               return;
            end if;
            Unit := Unit + 1;
         end loop;
      end if;
   end Find_Picture;

   --  Put a stream at an edit unit.
   procedure Set_Unit
     (D : in out MXF_Demuxer; Env : in out Environment; Stream : Positive; Unit : Natural_64;
      Status : out Status_Code)
   is
      S      : Stream_State renames D.Streams (Stream);
      Offset : Byte_Count := 0;
      Found  : Boolean := False;
   begin
      Status := Ok;
      if S.Walked then
         if S.Index.Is_Empty then
            Extend (D, Env, Stream, Unit + 1, Status);
            if Status /= Ok then
               return;
            end if;
            Found := Unit < Natural_64 (S.Way_Points.Length);
            if Found then
               Offset := S.Way_Points (Natural (Unit)).Place;
            end if;
         else
            Find_Offset (S, Unit, Offset, Found);
            if Found then
               Offset := In_File (D, S, Offset);
               Found := Offset > 0;
            end if;
         end if;
         if Found then
            S.Now := (Place => Offset, Inside => True, Begun => Unit, others => <>);
         else
            S.Now.Done := True;
         end if;
      end if;
      for T of D.Tracks when T.Stream = Stream and then T.Way /= Cut_Pieces loop
         T.Unit := Unit;
         T.Group := Unit;
         if T.Way = Pieces then
            T.Sample := Sample_At (T, Unit);
         end if;
         T.Waits := T.Source.Info.Codec in Inter_Codec;
      end loop;
   end Set_Unit;

   --  A piece met while a cut track is looked through.
   type Passed_Piece is record
      Track  : Natural := 0;
      First  : Byte_Count := 0;
      Stop   : Byte_Count := 0;
      Before : Cursor;
      Sample : Natural_64 := 0;
   end record;
   package Passed_Vectors is new Ada.Containers.Vectors (Positive, Passed_Piece);

   --  Find a picture of a track that is cut by going through it from the start, and put its stream there. Nothing is
   --  changed unless one is found.
   procedure Seek_Cut
     (D : in out MXF_Demuxer; Env : in out Environment; Number : Positive; Target : Tick; Choice : Sync_Choice;
      Result : out Landing; Status : out Status_Code)
   is
      S       : Track_State renames D.Tracks (Number);
      Now     : Cursor := D.Streams (S.Stream).Frontier;
      Scout   : Cutter_Access;
      Pieces  : Passed_Vectors.Vector;
      Counts  : array (1 .. D.Tracks.Last_Index) of Natural_64 := [others => 0];
      Met     : Meeting;
      Over    : Boolean := False;
      Data    : Byte_Array (1 .. Chunk);
      Place   : Byte_Count;
      Many    : Byte_Offset;

      procedure Take (Final : Boolean) is
         Unit  : MPEG_Units.Unit;
         Found : Boolean;
      begin
         while not Over loop
            MPEG_Units.Take (Scout.all, Final, Unit, Found, Status);
            exit when Status /= Ok or else not Found;
            if Unit.Key and then Unit.PTS.Known then
               if Choice = At_Or_Before and then Unit.PTS.Value <= Target then
                  Result := (True, 0, Unit.Offset, Unit.PTS.Value, Unit.Leads);
               elsif Choice = At_Or_Before then
                  Over := True;
               elsif Unit.PTS.Value >= Target then
                  Result := (True, 0, Unit.Offset, Unit.PTS.Value, Unit.Leads);
                  Over := True;
               end if;
            end if;
         end loop;
      end Take;
   begin
      Result := (others => <>);
      Start_Cutter (S, Env, True, Scout, Status);
      while Status = Ok and then not Over and then not Now.Done loop
         declare
            Before : constant Cursor := Now;
         begin
            Step (D, Env, S.Stream, Now, Met, Status);
            D.Scanned := D.Scanned + 32;
            exit when Status /= Ok;
            if Met.Track > 0 then
               Pieces.Append
                 (Passed_Piece'(Met.Track, Met.Piece.First, After (Met.Piece), Before, Counts (Met.Track)));
               if D.Tracks (Met.Track).Source.Block_Bytes > 0 then
                  Counts (Met.Track) := Counts (Met.Track)
                    + Natural_64 (Met.Piece.Size) / Natural_64 (D.Tracks (Met.Track).Source.Block_Bytes);
               end if;
            end if;
         end;
         if Met.Track = Number then
            Place := Met.Piece.First;
            MPEG_Units.Mark (Scout.all, TS.Unknown, TS.Unknown, Place);
            while Status = Ok and then not Over and then Place < After (Met.Piece) loop
               Many := Byte_Offset (Byte_Count'Min (Chunk, After (Met.Piece) - Place));
               D.Scanned := D.Scanned + Byte_Count (Many);
               if D.Scanned > Env.Bounds.Max_Seek_Scan_Bytes then
                  Add (Env.Diagnostics, Metadata_Limit, Warning,
                       "MXF: seeking without an index beyond Max_Seek_Scan_Bytes");
                  Over := True;
                  exit;
               end if;
               Read_Exact (Env, Place, Data (1 .. Many), Status);
               exit when Status /= Ok;
               MPEG_Units.Feed (Scout.all, Data (1 .. Many), Status);
               exit when Status /= Ok;
               Take (False);
               Place := Place + Byte_Count (Many);
            end loop;
         end if;
      end loop;
      if Status = Ok and then Now.Done then
         Take (True);
      end if;
      MPEG_Units.Clear (Scout.all);
      Free (Scout);
      if Status /= Ok or else not Result.Found then
         return;
      end if;
      --  Begin with the earliest piece that any track needs.
      declare
         Start : Natural := 0;
         Time  : constant Tick := Converted (Result.Shown - S.Shift, S.Base, TS.Nanoseconds);
      begin
         for K in 1 .. Pieces.Last_Index loop
            if Pieces (K).Track = Number and then Result.Place in Pieces (K).First .. Pieces (K).Stop - 1 then
               Start := K;
            end if;
         end loop;
         if Start = 0 then
            Result.Found := False;
            return;
         end if;
         S.Resume := Result.Place;
         for T in 1 .. D.Tracks.Last_Index loop
            if D.Tracks (T).Stream = S.Stream and then D.Tracks (T).Source.Info.Kind = Videolib.Tracks.Audio_Track then
               declare
                  Best : Natural := 0;
               begin
                  for K in 1 .. Pieces.Last_Index loop
                     if Pieces (K).Track = T
                       and then (Best = 0
                                 or else Converted (Tick (Pieces (K).Sample) - D.Tracks (T).Shift, D.Tracks (T).Base,
                                                    TS.Nanoseconds) <= Time)
                     then
                        Best := K;
                     end if;
                  end loop;
                  if Best > 0 then
                     D.Tracks (T).Resume := Pieces (Best).First + 1;
                     D.Tracks (T).Sample := Pieces (Best).Sample;
                     Start := Natural'Min (Start, Best);
                  end if;
               end;
            end if;
         end loop;
         D.Streams (S.Stream).Now := Pieces (Start).Before;
      end;
      Start_Cutter (S, Env, False, S.Cutter, Status);
      S.Clock := TS.At_Tick (Result.Shown);
      S.Leads := Result.Leads;
      S.Unit := Natural_64 (Tick'Max (0, Converted (Result.Shown, S.Base, Unit_Base (S))));
   end Seek_Cut;

   overriding procedure Seek
     (D      : in out MXF_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code)
   is
      Place : Landing;

      --  Move one track, and all that shares its stream, to a time counted from the start of the stream.
      procedure Move (Number : Positive; Time : Tick; Way : Sync_Choice) is
         S     : Track_State renames D.Tracks (Number);
         First : Natural_64;
      begin
         Place := (others => <>);
         if S.Way = Cut_Pieces then
            Seek_Cut (D, Env, Number, Time, Way, Place, Status);
         elsif S.Source.Info.Kind = Videolib.Tracks.Audio_Track and then S.Way = One_Piece then
            First := Natural_64 (Tick'Max (0, Time));
            if First < Samples_In (S) or else Way = At_Or_Before then
               First := Natural_64'Min (First, Samples_In (S));
               S.Sample := First;
               Place := (True, 0, 0, Tick (First), others => <>);
            end if;
         elsif S.Source.Info.Kind = Videolib.Tracks.Audio_Track then
            --  The edit unit around the sample.
            First := Natural_64 (Tick'Max (0, Converted (Tick'Max (0, Time), S.Base, Unit_Base (S))));
            if Way = At_Or_After and then Tick (Sample_At (S, First)) < Time then
               First := First + 1;
            end if;
            Set_Unit (D, Env, S.Stream, First, Status);
            if Status = Ok and then not D.Streams (S.Stream).Now.Done then
               Place := (True, First, 0, Tick (S.Sample), others => <>);
            end if;
         else
            Find_Picture (D, Env, Number, Time, Way, Place, Status);
            if Status = Ok and then Place.Found then
               Set_Unit (D, Env, S.Stream, Place.Unit, Status);
            end if;
         end if;
      end Move;

      Shown : Tick;
      Named : Positive;

      --  Whether a track moves its stream: the first one with pictures, else the first one; not the stream sought in.
      function Leads (K : Positive) return Boolean is
        (D.Tracks (K).Stream /= D.Tracks (Named).Stream
         and then (for all J in 1 .. D.Tracks.Last_Index =>
                     D.Tracks (J).Stream /= D.Tracks (K).Stream or else J = K or else not D.Tracks (J).Playable
                     or else (if D.Tracks (J).Source.Info.Kind = D.Tracks (K).Source.Info.Kind then J > K
                              else D.Tracks (K).Source.Info.Kind = Videolib.Tracks.Video_Track)));
   begin
      Landed := TS.Unknown;
      if Track = No_Track or else Natural (Track) > D.Tracks.Last_Index or else not D.Tracks (Positive (Track)).Playable
      then
         Status := Invalid_Argument;
         return;
      elsif not D.Can_Seek then
         Status := Not_Seekable;
         return;
      end if;
      Status := Ok;
      D.Scanned := 0;
      Named := Positive (Track);
      Move (Named, Tick'Max (Target, -2 ** 60) + D.Tracks (Named).Shift, Choice);
      if Status = Ok and then not Place.Found then
         Add (Env.Diagnostics, Seek_No_Sync_Point, Warning, "MXF: no place to begin on that side of the target");
         Status := End_Of_Stream;
      end if;
      if Status /= Ok then
         return;
      end if;
      D.Ready.Clear;
      Landed := TS.At_Tick (Place.Shown - D.Tracks (Named).Shift);
      Shown := Converted (Landed.Value, D.Tracks (Named).Base, TS.Nanoseconds);
      D.Sought := Named;
      D.Shown := Shown;
      --  The other streams go to the same time, their pictures first.
      for Kind in Videolib.Tracks.Video_Track .. Videolib.Tracks.Audio_Track loop
         for K in 1 .. D.Tracks.Last_Index loop
            if K /= Named and then D.Tracks (K).Playable and then D.Tracks (K).Source.Info.Kind = Kind
              and then (D.Tracks (K).Way = One_Piece or else Leads (K))
            then
               Move (K, Converted (Shown, TS.Nanoseconds, D.Tracks (K).Base) + D.Tracks (K).Shift, At_Or_Before);
               if Status /= Ok then
                  return;
               elsif not Place.Found then
                  --  Nothing to begin with there: its start.
                  if D.Tracks (K).Way /= Cut_Pieces then
                     Set_Unit (D, Env, D.Tracks (K).Stream, 0, Status);
                  end if;
               end if;
            end if;
         end loop;
      end loop;
   end Seek;

   overriding procedure Close (D : in out MXF_Demuxer) is
   begin
      for T of D.Tracks when T.Cutter /= null loop
         MPEG_Units.Clear (T.Cutter.all);
         Free (T.Cutter);
      end loop;
      D.Tracks.Clear;
      D.Streams.Clear;
      D.Parts.Clear;
      D.Ready.Clear;
      D.Can_Seek := False;
      D.Size := Byte_Count'Last;
      D.Run_In := 0;
      D.Sought := 0;
      D.Shown := 0;
      D.Scanned := 0;
   end Close;

end Videolib.Internal.Containers.MXF;
