with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;
with Videolib.Colour;
with Videolib.Pixel_Formats;
with Videolib.Tracks;
with Videolib.Internal.Packet_Bridge;

package body Videolib.Internal.Containers.GIF is

   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;
   use Videolib.Diagnostics;
   use type Videolib.Metadata.Repetition_Kind;

   --  Bytes charged per indexed frame.
   Entry_Cost : constant := 48;

   --  On a forward-only source, the blocks before the first image are inspected only within this distance,
   --  which the source's look-back window keeps available for the first packet.
   Forward_Peek : constant := 32 * 1024;

   --  Bytes charged against Max_Metadata_Bytes for each kept comment besides its text.
   Tag_Overhead : constant := 64;

   --  Nanoseconds per centisecond.
   Centisecond_Ns : constant := 10_000_000;

   ----------------------------------------------------------------------------------------------------------
   --  Packet collection on the fly (frames read beyond the index).
   ----------------------------------------------------------------------------------------------------------

   type Byte_Array_Access is access Byte_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Byte_Array_Access);

   --  The bytes of one frame's packet, copied in order while its blocks are walked.
   --  @field Active Whether bytes are being collected.
   --  @field Start The offset of the packet's first byte.
   --  @field Up_To The offset of the next byte to collect.
   --  @field Data The collected bytes (Data (1 .. Length)).
   --  @field Length The number of collected bytes.
   --  @field Charged The bytes charged for Data.
   type Collector is record
      Active  : Boolean := False;
      Start   : Byte_Count := 0;
      Up_To   : Byte_Count := 0;
      Data    : Byte_Array_Access := null;
      Length  : Byte_Offset := 0;
      Charged : Byte_Count := 0;
   end record;

   procedure Discard (D : GIF_Demuxer; C : in out Collector) is
   begin
      Free (C.Data);
      if C.Charged > 0 then
         Memory_Budget.Release (D.Account, C.Charged);
         C.Charged := 0;
      end if;
      C.Length := 0;
      C.Active := False;
   end Discard;

   ----------------------------------------------------------------------------------------------------------
   --  Cached byte access.
   ----------------------------------------------------------------------------------------------------------

   --  The byte at Offset. Status is End_Of_Stream at the end of the source.
   procedure Fetch
     (D      : in out GIF_Demuxer;
      Env    : in out Environment;
      Offset : Byte_Count;
      Value  : out Byte;
      Status : out Status_Code)
   is
      C : Read_Cache renames D.Cache;
   begin
      Value := 0;
      if Offset < C.Start or else Offset >= C.Start + Byte_Count (C.Length) then
         declare
            Last : Byte_Offset;
         begin
            Read_Some (Env, Offset, C.Data, Last, Status);
            if Status /= Ok then
               C.Length := 0;
               return;
            end if;
            C.Start := Offset;
            C.Length := Last;
            if Last < C.Data'First then
               Status := End_Of_Stream;
               return;
            end if;
         end;
      end if;
      Value := C.Data (C.Data'First + Byte_Offset (Offset - C.Start));
      Status := Ok;
   end Fetch;

   --  Collect the bytes before Up_To.
   procedure Collect_To
     (D      : in out GIF_Demuxer;
      Env    : in out Environment;
      C      : in out Collector;
      Up_To  : Byte_Count;
      Status : out Status_Code)
   is
   begin
      Status := Ok;
      if not C.Active then
         return;
      end if;
      if Up_To - C.Start > Env.Bounds.Max_Packet_Bytes then
         Add (Env.Diagnostics, Packet_Limit, Detail => "GIF frame larger than Max_Packet_Bytes",
              Offset => Long_Long_Integer (C.Start));
         Status := Over_Limit;
         return;
      end if;
      declare
         Need : constant Byte_Offset := Byte_Offset (Up_To - C.Start);
      begin
         if C.Data = null or else C.Data'Length < Need then
            declare
               Capacity : constant Byte_Offset :=
                 Byte_Offset'Max (Need, Byte_Offset'Max (4_096, (if C.Data = null then 0 else 2 * C.Data'Length)));
               Grown    : Byte_Array_Access;
            begin
               Memory_Budget.Reserve (D.Account, Byte_Count (Capacity), Status);
               if Status /= Ok then
                  Add (Env.Diagnostics, Memory_Limit, Detail => "GIF frame collection");
                  return;
               end if;
               Grown := new Byte_Array (1 .. Capacity);
               if C.Data /= null then
                  Grown (1 .. C.Length) := C.Data (1 .. C.Length);
                  Free (C.Data);
               end if;
               if C.Charged > 0 then
                  Memory_Budget.Release (D.Account, C.Charged);
               end if;
               C.Data := Grown;
               C.Charged := Byte_Count (Capacity);
            end;
         end if;
      end;
      while C.Up_To < Up_To loop
         declare
            Value : Byte;
         begin
            Fetch (D, Env, C.Up_To, Value, Status);
            if Status = End_Of_Stream then
               Status := Truncated;
            end if;
            if Status /= Ok then
               return;
            end if;
            C.Length := C.Length + 1;
            C.Data (C.Length) := Value;
            C.Up_To := C.Up_To + 1;
         end;
      end loop;
   end Collect_To;

   ----------------------------------------------------------------------------------------------------------
   --  Block walking (GIF89a sections 17 to 27).
   ----------------------------------------------------------------------------------------------------------

   --  What Open learns from the blocks besides frames.
   --  @field Gather Whether comments and repetition are collected.
   --  @field Metadata_Used The bytes of comments kept.
   type Gathering is record
      Gather        : Boolean := False;
      Metadata_Used : Byte_Count := 0;
   end record;

   --  Walk the blocks of one frame starting at D.Scan_At. Found is False at the trailer or the end of the
   --  stream (D.Scan_Done is then set), or, with Stop_At_Image, at the first image descriptor or after
   --  Forward_Peek bytes. Info receives comments and repetition when G.Gather is set.
   procedure Walk_Frame
     (D             : in out GIF_Demuxer;
      Env           : in out Environment;
      C             : in out Collector;
      G             : in out Gathering;
      Info          : in out Videolib.Metadata.Media_Info;
      Found         : out Boolean;
      Item          : out Frame_Entry;
      Status        : out Status_Code;
      Stop_At_Image : Boolean := False)
   is
      At_Offset   : Byte_Count := D.Scan_At;
      Has_Control : Boolean := False;
      Transparent : Boolean := False;
      Disposal    : Natural := 0;
      Delay_CS    : Natural := 0;
      Blocks      : Natural := 0;

      --  The byte at Off, collected when collecting.
      procedure Get (Off : Byte_Count; Value : out Byte) is
      begin
         if C.Active then
            Collect_To (D, Env, C, Off + 1, Status);
            if Status /= Ok then
               Value := 0;
               return;
            end if;
            Value := C.Data (C.Length);
         else
            Fetch (D, Env, Off, Value, Status);
            if Status = End_Of_Stream then
               Status := Truncated;
            end if;
         end if;
      end Get;

      --  A 16-bit little-endian value at Off.
      procedure Get_16 (Off : Byte_Count; Value : out Natural) is
         Low, High : Byte;
      begin
         Value := 0;
         Get (Off, Low);
         if Status = Ok then
            Get (Off + 1, High);
            Value := Natural (Low) + 256 * Natural (High);
         end if;
      end Get_16;

      procedure Bad (Detail : String; Off : Byte_Count) is
      begin
         Add (Env.Diagnostics, Gif_Bad_Block, Detail => Detail, Offset => Long_Long_Integer (Off));
         Status := Malformed;
      end Bad;

      --  Skip the data sub-blocks starting at Off (GIF89a section 15); Off ends after the terminator. When Text
      --  is given, the sub-blocks' bytes are appended to it (up to Max_Metadata_Field).
      procedure Skip_Sub_Blocks
        (Off : in out Byte_Count; Keep : Boolean; Text : in out Ada.Strings.Unbounded.Unbounded_String)
      is
         Size : Byte;
      begin
         loop
            Get (Off, Size);
            if Status /= Ok then
               return;
            end if;
            Work_Budget.Charge (Env.Work, 1 + Natural_64 (Size), Status);
            if Status /= Ok then
               return;
            end if;
            Off := Off + 1;
            exit when Size = 0;
            if Keep then
               for I in 0 .. Byte_Count (Size) - 1 loop
                  declare
                     B : Byte;
                  begin
                     Get (Off + I, B);
                     if Status /= Ok then
                        return;
                     end if;
                     if Keep and then Byte_Count (Ada.Strings.Unbounded.Length (Text)) < Env.Bounds.Max_Metadata_Field
                     then
                        Ada.Strings.Unbounded.Append (Text, Character'Val (B));
                     end if;
                  end;
               end loop;
            end if;
            Off := Off + Byte_Count (Size);
         end loop;
      end Skip_Sub_Blocks;

      Ignored : Ada.Strings.Unbounded.Unbounded_String;
   begin
      Found := False;
      Item := (others => <>);
      Status := Ok;
      if C.Active then
         C.Start := D.Scan_At;
         C.Up_To := D.Scan_At;
         C.Length := 0;
      end if;
      loop
         Work_Budget.Check (Env.Work, Status);
         if Status /= Ok then
            return;
         end if;
         declare
            Introducer : Byte;
         begin
            --  The end of the source between blocks ends the stream (a missing trailer is tolerated).
            if C.Active then
               Collect_To (D, Env, C, At_Offset, Status);
               if Status /= Ok then
                  return;
               end if;
            end if;
            Fetch (D, Env, At_Offset, Introducer, Status);
            if Status = End_Of_Stream then
               Add (Env.Diagnostics, Generic_Truncated, Warning,
                    (if Blocks = 0 then "GIF stream ends without a trailer"
                     else "GIF stream ends after extensions without an image"),
                    Offset => Long_Long_Integer (At_Offset));
               D.Scan_Done := True;
               D.Tail := End_Of_Stream;
               Status := Ok;
               return;
            elsif Status /= Ok then
               return;
            end if;
            if Introducer = 16#3B# then
               D.Scan_Done := True;
               D.Tail := End_Of_Stream;
               return;
            elsif Stop_At_Image and then (Introducer = 16#2C# or else At_Offset - D.Scan_At >= Forward_Peek) then
               return;
            end if;
            Get (At_Offset, Introducer);
            if Status /= Ok then
               return;
            end if;
            Blocks := Blocks + 1;

            case Introducer is
               when 16#21# =>
                  --  Extension: label, then data sub-blocks.
                  declare
                     Label : Byte;
                     Off   : Byte_Count := At_Offset + 2;
                  begin
                     Get (At_Offset + 1, Label);
                     if Status /= Ok then
                        return;
                     end if;
                     case Label is
                        when 16#F9# =>
                           --  Graphic control (section 23): block size 4, packed fields, delay, index.
                           declare
                              Size, Packed, Index : Byte;
                           begin
                              Get (Off, Size);
                              if Status /= Ok then
                                 return;
                              elsif Size /= 4 then
                                 Bad ("graphic control block size is not 4", Off);
                                 return;
                              end if;
                              Get (Off + 1, Packed);
                              if Status /= Ok then
                                 return;
                              end if;
                              Get_16 (Off + 2, Delay_CS);
                              if Status /= Ok then
                                 return;
                              end if;
                              Get (Off + 4, Index);
                              if Status /= Ok then
                                 return;
                              end if;
                              Has_Control := True;
                              Disposal := Natural (Packed / 4) mod 8;
                              Transparent := (Packed and 1) = 1;
                              Off := Off + 5;
                              Skip_Sub_Blocks (Off, False, Ignored);
                           end;
                        when 16#FF# =>
                           --  Application (section 26): an 11-byte identifier, then application data.
                           declare
                              Size : Byte;
                              Name : String (1 .. 11);
                           begin
                              Get (Off, Size);
                              if Status /= Ok then
                                 return;
                              end if;
                              if Size = 11 then
                                 for I in Name'Range loop
                                    declare
                                       B : Byte;
                                    begin
                                       Get (Off + Byte_Count (I), B);
                                       if Status /= Ok then
                                          return;
                                       end if;
                                       Name (I) := Character'Val (B);
                                    end;
                                 end loop;
                                 Off := Off + 12;
                                 if Name in "NETSCAPE2.0" | "ANIMEXTS1.0" then
                                    declare
                                       Sub, Kind : Byte;
                                       Count     : Natural;
                                    begin
                                       Get (Off, Sub);
                                       if Status /= Ok then
                                          return;
                                       end if;
                                       if Sub = 3 then
                                          Get (Off + 1, Kind);
                                          if Status /= Ok then
                                             return;
                                          end if;
                                          Get_16 (Off + 2, Count);
                                          if Status /= Ok then
                                             return;
                                          end if;
                                          if Kind = 1 and then G.Gather then
                                             Info.Repetition :=
                                               (if Count = 0 then (Kind => Videolib.Metadata.Infinite_Repetition,
                                                                   Count => 0, Progresses => True)
                                                else (Kind => Videolib.Metadata.Finite_Repetition,
                                                      Count => Count, Progresses => True));
                                          end if;
                                       end if;
                                    end;
                                 end if;
                              end if;
                              Skip_Sub_Blocks (Off, False, Ignored);
                           end;
                        when 16#FE# =>
                           --  Comment (section 24).
                           declare
                              Text : Ada.Strings.Unbounded.Unbounded_String;
                           begin
                              Skip_Sub_Blocks (Off, G.Gather, Text);
                              if Status /= Ok then
                                 return;
                              end if;
                              if G.Gather then
                                 declare
                                    Clean : constant String := Clean_Text (Env, Ada.Strings.Unbounded.To_String (Text));
                                 begin
                                    if G.Metadata_Used + Byte_Count (Clean'Length) + Tag_Overhead
                                      > Env.Bounds.Max_Metadata_Bytes
                                    then
                                       Add (Env.Diagnostics, Metadata_Limit, Warning,
                                            "GIF comments beyond Max_Metadata_Bytes ignored");
                                       G.Gather := False;
                                    else
                                       G.Metadata_Used := G.Metadata_Used + Byte_Count (Clean'Length) + Tag_Overhead;
                                       Info.Tags.Append
                                         (Videolib.Metadata.Tag'
                                            (Track => No_Track,
                                             Name  => Ada.Strings.Unbounded.To_Unbounded_String ("comment"),
                                             Value => Ada.Strings.Unbounded.To_Unbounded_String (Clean)));
                                    end if;
                                 end;
                              end if;
                           end;
                        when 16#01# =>
                           --  Plain text (section 25): a graphic rendering block that consumes the graphic
                           --  control before it; not rendered.
                           if not D.Plain_Text_Seen then
                              D.Plain_Text_Seen := True;
                              Add (Env.Diagnostics, Gif_Plain_Text_Not_Rendered, Warning,
                                   "plain text extensions are not rendered and do not advance time",
                                   Offset => Long_Long_Integer (At_Offset));
                           end if;
                           Has_Control := False;
                           Transparent := False;
                           Disposal := 0;
                           Delay_CS := 0;
                           Skip_Sub_Blocks (Off, False, Ignored);
                        when others =>
                           Skip_Sub_Blocks (Off, False, Ignored);
                     end case;
                     if Status /= Ok then
                        return;
                     end if;
                     At_Offset := Off;
                  end;

               when 16#2C# =>
                  --  Image descriptor (section 20), optional local colour table, image data (section 22).
                  declare
                     Left, Top, W, H : Natural;
                     Packed          : Byte;
                     Off             : Byte_Count := At_Offset + 10;
                     Code_Size       : Byte;
                  begin
                     Get_16 (At_Offset + 1, Left);
                     if Status = Ok then
                        Get_16 (At_Offset + 3, Top);
                     end if;
                     if Status = Ok then
                        Get_16 (At_Offset + 5, W);
                     end if;
                     if Status = Ok then
                        Get_16 (At_Offset + 7, H);
                     end if;
                     if Status = Ok then
                        Get (At_Offset + 9, Packed);
                     end if;
                     if Status /= Ok then
                        return;
                     end if;
                     if W = 0 or else H = 0 then
                        Bad ("image of zero size", At_Offset);
                        return;
                     end if;
                     if (Packed and 16#80#) /= 0 then
                        Off := Off + 3 * 2 ** (Natural (Packed and 7) + 1);
                     end if;
                     Get (Off, Code_Size);
                     if Status /= Ok then
                        return;
                     end if;
                     Off := Off + 1;
                     Skip_Sub_Blocks (Off, False, Ignored);
                     if Status /= Ok then
                        return;
                     end if;
                     if C.Active then
                        Collect_To (D, Env, C, Off, Status);
                        if Status /= Ok then
                           return;
                        end if;
                     end if;
                     Item.Start := D.Scan_At;
                     Item.Finish := Off;
                     Item.Time := D.Scan_Time;
                     Item.Length := Tick (if Has_Control then Delay_CS else 0);
                     Item.Key := D.Scanned = 0
                       or else (Left = 0 and then Top = 0 and then W = D.Width and then H = D.Height
                                and then not Transparent and then Disposal /= 3);
                     if Item.Length = 0 and then not D.Zero_Seen then
                        D.Zero_Seen := True;
                        Add (Env.Diagnostics, Gif_Zero_Delay, Information,
                             "a frame has a zero delay; kept as a zero duration",
                             Offset => Long_Long_Integer (At_Offset));
                     end if;
                     D.Scan_At := Off;
                     D.Scan_Time := D.Scan_Time + Item.Length;
                     D.Scanned := D.Scanned + 1;
                     Found := True;
                     return;
                  end;

               when others =>
                  Bad ("unexpected block introducer", At_Offset);
                  return;
            end case;
         end;
      end loop;
   end Walk_Frame;

   --  Record a scanned frame in the index while recording.
   procedure Remember (D : in out GIF_Demuxer; Env : in out Environment; Item : Frame_Entry) is
      Status : Status_Code;
   begin
      if not D.Recording then
         return;
      end if;
      if Natural_64 (D.Frames.Length) >= Env.Bounds.Max_Index_Entries then
         Add (Env.Diagnostics, Index_Limit, Warning, "GIF frame index limit reached; later frames are not indexed");
         D.Recording := False;
         return;
      end if;
      Memory_Budget.Reserve (D.Account, Entry_Cost, Status);
      if Status /= Ok then
         Add (Env.Diagnostics, Memory_Limit, Warning, "GIF frame index stopped by the memory limit");
         D.Recording := False;
         return;
      end if;
      D.Charged := D.Charged + Entry_Cost;
      D.Frames.Append (Item);
   end Remember;

   overriding procedure Open
     (D      : in out GIF_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      use Ada.Strings.Unbounded;
      Head      : Byte_Array (1 .. 13);
      Can_Seek  : constant Boolean := Videolib.Sources.Can_Seek (Env.Source.all);
      Table     : Byte_Count := 0;
      Track     : Videolib.Tracks.Track_Info;
      G         : Gathering := (Gather => True, Metadata_Used => 0);
      Collect   : Collector;
   begin
      Info := (others => <>);
      D.Account := Env.Account;
      D.Frames.Clear;
      D.Recording := True;
      D.Scan_Done := False;
      D.Scanned := 0;
      D.Scan_Time := 0;
      D.Position := 0;
      D.Tail := End_Of_Stream;
      D.Cache.Length := 0;
      D.Zero_Seen := False;
      D.Plain_Text_Seen := False;

      Read_Exact (Env, 0, Head, Status);
      if Status /= Ok then
         Add (Env.Diagnostics, Gif_Bad_Block, Detail => "header and logical screen descriptor incomplete");
         return;
      end if;
      declare
         Signature : String (1 .. 6);
      begin
         for I in Signature'Range loop
            Signature (I) := Character'Val (Head (Byte_Offset (I)));
         end loop;
         if Signature not in "GIF87a" | "GIF89a" then
            Add (Env.Diagnostics, Gif_Bad_Block, Detail => "missing GIF87a or GIF89a signature");
            Status := Malformed;
            return;
         end if;
         Info.Brand := To_Unbounded_String (Signature);
         Track.Codec_Tag := To_Unbounded_String (Signature);
      end;
      D.Width := Natural (Head (7)) + 256 * Natural (Head (8));
      D.Height := Natural (Head (9)) + 256 * Natural (Head (10));
      if D.Width = 0 or else D.Height = 0 then
         Add (Env.Diagnostics, Gif_Bad_Block, Detail => "logical screen of zero size");
         Status := Malformed;
         return;
      elsif D.Width > Env.Bounds.Max_Side or else D.Height > Env.Bounds.Max_Side
        or else Positive_64 (D.Width) * Positive_64 (D.Height) > Env.Bounds.Max_Frame_Pixels
      then
         Add (Env.Diagnostics, Generic_Limit, Detail => "GIF logical screen beyond the limits");
         Status := Over_Limit;
         return;
      end if;
      if (Head (11) and 16#80#) /= 0 then
         Table := 3 * 2 ** (Natural (Head (11) and 7) + 1);
      end if;
      D.Body_Start := 13 + Table;

      --  Codec private data: header, logical screen descriptor and global colour table.
      declare
         Prefix : Byte_Array (1 .. Byte_Offset (D.Body_Start));
      begin
         Read_Exact (Env, 0, Prefix, Status);
         if Status /= Ok then
            Add (Env.Diagnostics, Gif_Bad_Block, Detail => "global colour table incomplete");
            return;
         end if;
         for B of Prefix loop
            Track.Codec_Private.Append (B);
         end loop;
      end;

      if Head (13) /= 0 then
         --  Pixel aspect ratio (section 18): (value + 15) / 64.
         declare
            N : constant Positive_64 := Positive_64 (Head (13)) + 15;
            K : constant Positive_64 := Videolib.Timestamps.GCD (N, 64);
         begin
            Track.Video.Aspect_Known := True;
            Track.Video.Sample_Aspect := (N / K, 64 / K);
         end;
      end if;

      D.Scan_At := D.Body_Start;
      if Can_Seek then
         --  Walk every block once.
         loop
            declare
               Found : Boolean;
               Item  : Frame_Entry;
            begin
               Walk_Frame (D, Env, Collect, G, Info, Found, Item, Status);
               if Status /= Ok then
                  if Status in Cancelled | Timed_Out | Out_Of_Memory | Io_Error then
                     return;
                  elsif D.Scanned = 0 then
                     return;
                  end if;
                  --  Earlier frames stay readable; the failure is reported after them.
                  D.Tail := Status;
                  D.Scan_Done := True;
                  Status := Ok;
                  exit;
               end if;
               exit when not Found;
               Remember (D, Env, Item);
               if not D.Recording then
                  --  Not indexed: this frame is framed again when it is read.
                  D.Scan_At := Item.Start;
                  D.Scan_Time := Item.Time;
                  D.Scanned := D.Scanned - 1;
                  exit;
               end if;
            end;
         end loop;
      else
         --  Forward-only: inspect the extensions before the first image, which stay within the source's
         --  look-back window, without consuming the stream.
         declare
            Found : Boolean;
            Item  : Frame_Entry;
         begin
            Walk_Frame (D, Env, Collect, G, Info, Found, Item, Status, Stop_At_Image => True);
            if Status in Cancelled | Timed_Out | Out_Of_Memory | Io_Error then
               return;
            end if;
            D.Scan_At := D.Body_Start;
            D.Scan_Done := False;
            D.Tail := End_Of_Stream;
            D.Plain_Text_Seen := False;
            Status := Ok;
         end;
      end if;

      Track.Id := 1;
      Track.Container_Number := 1;
      Track.Kind := Videolib.Tracks.Video_Track;
      Track.Codec := GIF_Animation;
      Track.Enabled := True;
      Track.Default := True;
      Track.Time_Base := Videolib.Timestamps.Centiseconds;
      Track.Start := Videolib.Timestamps.At_Tick (0);
      Track.Video.Size_Known := True;
      Track.Video.Coded_Width := D.Width;
      Track.Video.Coded_Height := D.Height;
      Track.Video.Format_Known := True;
      Track.Video.Native_Format := Videolib.Pixel_Formats.RGBA_32;
      Track.Video.Bit_Depth := 8;
      Track.Video.Alpha := True;
      Track.Video.Scan := Videolib.Tracks.Progressive;
      Track.Video.Colour.Sample_Range := Videolib.Colour.Full_Range;
      Track.Video.Colour.Range_Source := Videolib.Colour.From_Container;
      Track.Video.Colour.Matrix := Videolib.Colour.Identity_Matrix;
      Track.Video.Colour.Matrix_Source := Videolib.Colour.From_Container;
      Track.Video.Colour.Primaries := Videolib.Colour.BT709_Primaries;
      Track.Video.Colour.Primaries_Source := Videolib.Colour.Assumed;
      Track.Video.Colour.Transfer := Videolib.Colour.SRGB_Transfer;
      Track.Video.Colour.Transfer_Source := Videolib.Colour.Assumed;
      Track.Support := Ok;

      if Can_Seek and then D.Scan_Done and then D.Recording then
         declare
            Total : constant Tick := D.Scan_Time;
         begin
            Track.Count_Known := True;
            Track.Packet_Count := Natural_64 (D.Frames.Length);
            Track.Duration := Videolib.Timestamps.At_Tick (Total);
            Info.Duration := Videolib.Timestamps.At_Tick (Total * Centisecond_Ns);
            if Info.Repetition.Kind /= Videolib.Metadata.No_Repetition_Signal and then Total = 0
              and then not D.Frames.Is_Empty
            then
               Info.Repetition.Progresses := False;
               Add (Env.Diagnostics, Gif_Zero_Duration_Loop, Warning,
                    "repetition is signalled but every delay is zero; repeating would not advance time");
            end if;
         end;
      end if;
      Info.Tracks.Append (Track);
      Info.Seekable := Can_Seek;
      Status := Ok;
   end Open;

   overriding procedure Next_Packet
     (D      : in out GIF_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      Storage : Buffers.Shared_Buffer;
      P_Info  : Videolib.Packets.Packet_Info;
      Frame   : Frame_Entry;
   begin
      Item := Videolib.Packets.Null_Packet;
      if D.Position < Natural (D.Frames.Length) then
         Frame := D.Frames (D.Position);
         if Frame.Finish - Frame.Start > Env.Bounds.Max_Packet_Bytes then
            Add (Env.Diagnostics, Packet_Limit, Detail => "GIF frame larger than Max_Packet_Bytes",
                 Offset => Long_Long_Integer (Frame.Start));
            Status := Over_Limit;
            return;
         end if;
         Read_Payload (Env, Frame.Start, Frame.Finish - Frame.Start, Storage, Status);
         if Status /= Ok then
            return;
         end if;
      elsif D.Scan_Done then
         Status := D.Tail;
         return;
      else
         declare
            C     : Collector := (Active => True, others => <>);
            G     : Gathering;
            Found : Boolean;
            Dummy : Videolib.Metadata.Media_Info;
         begin
            if D.Scanned /= D.Position then
               --  The scan continues where the index ends.
               raise Program_Error with "GIF scan position out of step";
            end if;
            Walk_Frame (D, Env, C, G, Dummy, Found, Frame, Status);
            if Status /= Ok then
               Discard (D, C);
               if Status not in Cancelled | Timed_Out | Out_Of_Memory | Io_Error | Over_Limit then
                  D.Scan_Done := True;
                  D.Tail := Status;
               end if;
               return;
            elsif not Found then
               Discard (D, C);
               Status := D.Tail;
               return;
            end if;
            Buffers.Allocate_Copy (Storage, Env.Account, C.Data (1 .. C.Length), Status);
            Discard (D, C);
            if Status /= Ok then
               return;
            end if;
            Remember (D, Env, Frame);
         end;
      end if;
      P_Info.Track := 1;
      P_Info.Time_Base := Videolib.Timestamps.Centiseconds;
      P_Info.PTS := Videolib.Timestamps.At_Tick (Frame.Time);
      P_Info.DTS := P_Info.PTS;
      P_Info.Duration := Videolib.Timestamps.At_Tick (Frame.Length);
      P_Info.Keyframe := Frame.Key;
      P_Info.Random_Access := Frame.Key;
      P_Info.Offset_Known := True;
      P_Info.Source_Offset := Frame.Start;
      P_Info.Index_Known := True;
      P_Info.Sample_Index := Natural_64 (D.Position);
      Item := Packet_Bridge.Make (P_Info, Storage, 1, Byte_Offset (Frame.Finish - Frame.Start));
      D.Position := D.Position + 1;
      Status := Ok;
   end Next_Packet;

   overriding procedure Seek
     (D      : in out GIF_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code)
   is
      Complete : constant Boolean := D.Scan_Done and then D.Recording;
      Chosen   : Integer := -1;
   begin
      Landed := Videolib.Timestamps.Unknown;
      if Track /= 1 then
         Status := Invalid_Argument;
         return;
      elsif not Videolib.Sources.Can_Seek (Env.Source.all) then
         Add (Env.Diagnostics, Seek_No_Sync_Point, Detail => "GIF seeking needs a seekable source");
         Status := Not_Seekable;
         return;
      elsif not Complete and then (D.Frames.Is_Empty or else Target > D.Frames.Last_Element.Time) then
         Add (Env.Diagnostics, Index_Limit, Detail => "target beyond the GIF frame index");
         Status := Over_Limit;
         return;
      end if;
      for I in 0 .. Natural (D.Frames.Length) - 1 loop
         declare
            F : constant Frame_Entry := D.Frames (I);
         begin
            if F.Key then
               if Choice = At_Or_Before then
                  if F.Time <= Target or else Chosen < 0 then
                     Chosen := I;
                  end if;
                  exit when F.Time > Target;
               elsif F.Time >= Target then
                  Chosen := I;
                  exit;
               end if;
            end if;
         end;
      end loop;

      --  Rescanning resumes after the index.
      if not D.Recording then
         if D.Frames.Is_Empty then
            D.Scan_At := D.Body_Start;
            D.Scan_Time := 0;
         else
            D.Scan_At := D.Frames.Last_Element.Finish;
            D.Scan_Time := D.Frames.Last_Element.Time + D.Frames.Last_Element.Length;
         end if;
         D.Scanned := Natural (D.Frames.Length);
         D.Scan_Done := False;
         D.Tail := End_Of_Stream;
      end if;

      if Chosen < 0 then
         if Complete then
            D.Position := Natural (D.Frames.Length);
            Status := End_Of_Stream;
         else
            --  A sync point may follow the index.
            Add (Env.Diagnostics, Index_Limit, Detail => "no indexed GIF sync point after the target");
            Status := Over_Limit;
         end if;
         return;
      end if;
      D.Position := Chosen;
      Landed := Videolib.Timestamps.At_Tick (D.Frames (Chosen).Time);
      Status := Ok;
   end Seek;

   overriding procedure Close (D : in out GIF_Demuxer) is
   begin
      D.Frames.Clear;
      if D.Charged > 0 then
         Memory_Budget.Release (D.Account, D.Charged);
         D.Charged := 0;
      end if;
   end Close;

end Videolib.Internal.Containers.GIF;
