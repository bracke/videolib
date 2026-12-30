with Ada.Strings.Unbounded;
with Videolib.Tracks;
with Videolib.Internal.Packet_Bridge;

package body Videolib.Internal.Containers.IVF is

   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Byte_Array;
   use Videolib.Diagnostics;

   Frame_Header_Bytes : constant := 12;

   function Head_Size (D : IVF_Demuxer) return Byte_Offset is (if D.Lone then 8 else Frame_Header_Bytes);

   --  Little-endian unsigned value of Bytes.
   function Little (Bytes : Byte_Array) return Natural_64 is
      Value : Natural_64 := 0;
   begin
      for I in reverse Bytes'Range loop
         Value := Value * 256 + Natural_64 (Bytes (I));
      end loop;
      return Value;
   end Little;

   function Is_Key (Codec : Codec_Id; Head : Byte_Array) return Boolean is
   begin
      if Head'Length = 0 then
         return False;
      end if;
      declare
         B : constant Natural := Natural (Head (Head'First));
      begin
         case Codec is
            when VP8 =>
               return B mod 2 = 0;
            when VP9 =>
               --  frame_marker (2 bits, value 2), profile_low_bit, profile_high_bit, [reserved_zero for
               --  profile 3], show_existing_frame, frame_type (0 = key frame); most significant bit first.
               if B / 64 /= 2 then
                  return False;
               end if;
               declare
                  Profile   : constant Natural := (B / 32) mod 2 + 2 * ((B / 16) mod 2);
                  Next_Bit  : constant Natural := (if Profile = 3 then 2 else 3);
                  Existing  : constant Natural := (B / 2 ** Next_Bit) mod 2;
                  Frame_Bit : constant Natural := (B / 2 ** (Next_Bit - 1)) mod 2;
               begin
                  return Existing = 0 and then Frame_Bit = 0;
               end;
            when others =>
               return False;
         end case;
      end;
   end Is_Key;

   overriding procedure Open
     (D      : in out IVF_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      use Ada.Strings.Unbounded;
      Header : Byte_Array (0 .. 31);
      Track  : Videolib.Tracks.Track_Info;
   begin
      Info := (others => <>);
      D.Account := Env.Account;
      Read_Exact (Env, 0, Header, Status);
      if Status /= Ok then
         if Status = End_Of_Stream then
            Status := Truncated;
         end if;
         Add (Env.Diagnostics, Ivf_Bad_Header, Detail => "file header incomplete");
         return;
      end if;
      if Header (0 .. 3) /= [16#44#, 16#4B#, 16#49#, 16#46#] then
         Add (Env.Diagnostics, Ivf_Bad_Header, Detail => "missing DKIF signature");
         Status := Malformed;
         return;
      end if;
      declare
         Version    : constant Natural_64 := Little (Header (4 .. 5));
         Length     : constant Natural_64 := Little (Header (6 .. 7));
         Width      : constant Natural_64 := Little (Header (12 .. 13));
         Height     : constant Natural_64 := Little (Header (14 .. 15));
         Rate       : constant Natural_64 := Little (Header (16 .. 19));
         Scale      : constant Natural_64 := Little (Header (20 .. 23));
         Count      : constant Natural_64 := Little (Header (24 .. 27));
         Four_CC    : String (1 .. 4);
      begin
         for I in Four_CC'Range loop
            Four_CC (I) := Character'Val (Header (7 + Ada.Streams.Stream_Element_Offset (I)));
         end loop;
         if Version /= 0 then
            Add (Env.Diagnostics, Ivf_Bad_Header, Detail => "IVF version" & Natural_64'Image (Version));
            Status := Unsupported_Feature;
            return;
         elsif Length < 32 then
            Add (Env.Diagnostics, Ivf_Bad_Header, Detail => "header length" & Natural_64'Image (Length));
            Status := Malformed;
            return;
         elsif Rate = 0 or else Scale = 0 then
            Add (Env.Diagnostics, Ivf_Bad_Header, Detail => "zero time base rate or scale");
            Status := Malformed;
            return;
         end if;
         if Four_CC = "VP80" then
            D.Codec := VP8;
         elsif Four_CC = "VP90" then
            D.Codec := VP9;
         else
            D.Codec := Unknown_Codec;
            Add (Env.Diagnostics, Ivf_Bad_Header, Warning, "unknown FourCC " & Clean_Text (Env, Four_CC));
         end if;
         --  One timestamp unit is Scale / Rate seconds.
         D.Base := Videolib.Timestamps.Make (Positive_64 (Scale), Positive_64 (Rate));
         D.Header_End := Byte_Count (Length);
         D.Next_Offset := D.Header_End;
         D.Next_Number := 0;
         D.Scan_Offset := D.Header_End;
         D.Scan_Number := 0;
         D.Scan_Done := False;
         Key_Indexes.Start (D.Keys, Env.Account, Env.Bounds.Max_Index_Entries);

         Track.Id := 1;
         Track.Container_Number := 1;
         Track.Kind := Videolib.Tracks.Video_Track;
         Track.Codec := D.Codec;
         Track.Codec_Tag := To_Unbounded_String (Clean_Text (Env, Four_CC));
         Track.Enabled := True;
         Track.Default := True;
         Track.Time_Base := D.Base;
         if Count > 0 then
            Track.Count_Known := True;
            Track.Packet_Count := Count;
         end if;
         if Width > 0 and then Height > 0 then
            Track.Video.Size_Known := True;
            Track.Video.Coded_Width := Natural (Width);
            Track.Video.Coded_Height := Natural (Height);
         end if;
         --  The frame rate, when the header gives one: timestamps usually advance by one unit per frame.
         Track.Video.Rate_Known := True;
         Track.Video.Frame_Rate := (Positive_64 (Rate), Positive_64 (Scale));
         Track.Video.Scan := Videolib.Tracks.Progressive;
         Track.Support := (if D.Codec = Unknown_Codec then Unsupported_Codec else Ok);
      end;
      Info.Tracks.Append (Track);
      Info.Brand := To_Unbounded_String ("DKIF");
      Info.Seekable := True;
      Status := Ok;
   end Open;

   --  Read the frame header at Offset and up to two payload bytes. End_Of_Stream when Offset is the end.
   procedure Frame_Header
     (D      : IVF_Demuxer;
      Env    : in out Environment;
      Offset : Byte_Count;
      Size   : out Byte_Count;
      Time   : out Tick;
      Key    : out Boolean;
      Status : out Status_Code)
   is
      Bytes : Byte_Array (0 .. Head_Size (D) + 1);
      Last  : Byte_Offset;
   begin
      Size := 0;
      Time := 0;
      Key := False;
      Read_Available (Env, Offset, Bytes, Last, Status);
      if Status /= Ok then
         return;
      elsif Last < Bytes'First then
         Status := End_Of_Stream;
         return;
      elsif Last < Head_Size (D) - 1 then
         Add (Env.Diagnostics, Ivf_Bad_Frame, Detail => "frame header incomplete",
              Offset => Long_Long_Integer (Offset));
         Status := Truncated;
         return;
      end if;
      if D.Lone then
         Size := Byte_Count (Little (Bytes (0 .. 2)));
         Key := Bytes (3) >= 128;
         Time := Tick (Little (Bytes (4 .. 7)));
         return;
      end if;
      --  A timestamp with the top bit set does not fit a tick.
      if Bytes (11) >= 16#80# then
         Add (Env.Diagnostics, Ivf_Bad_Frame, Detail => "timestamp out of range",
              Offset => Long_Long_Integer (Offset));
         Status := Malformed;
         return;
      end if;
      Time := Tick (Little (Bytes (4 .. 11)));
      Size := Byte_Count (Little (Bytes (0 .. 3)));
      declare
         Available : constant Byte_Offset := Byte_Offset'Min (Last, Frame_Header_Bytes - 1 + Byte_Offset (Size));
      begin
         Key := Is_Key (D.Codec, Bytes (Frame_Header_Bytes .. Available));
      end;
      Status := Ok;
   end Frame_Header;

   --  Add the frame at the scan position to the key index when it is the next one in file order.
   procedure Remember
     (D      : in out IVF_Demuxer;
      Env    : in out Environment;
      Offset : Byte_Count;
      Number : Natural_64;
      Size   : Byte_Count;
      Time   : Tick;
      Key    : Boolean;
      Status : in out Status_Code) is
   begin
      if Status /= Ok or else D.Scan_Done or else Number /= D.Scan_Number then
         return;
      end if;
      if Key then
         Key_Indexes.Append (D.Keys, Time, (Offset => Offset, Number => Number), Status);
         if Status = Over_Limit then
            Add (Env.Diagnostics, Index_Limit, Warning, "key frame index limit reached");
            Status := Ok;
            D.Scan_Done := True;
            return;
         elsif Status /= Ok then
            return;
         end if;
      end if;
      D.Scan_Offset := Offset + Byte_Count (Head_Size (D)) + Size;
      D.Scan_Number := Number + 1;
   end Remember;

   overriding procedure Next_Packet
     (D      : in out IVF_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      Size    : Byte_Count;
      Time    : Tick;
      Key     : Boolean;
      Storage : Buffers.Shared_Buffer;
      Info    : Videolib.Packets.Packet_Info;
      Head    : constant Byte_Count := Byte_Count (Head_Size (D));
   begin
      Item := Videolib.Packets.Null_Packet;
      Frame_Header (D, Env, D.Next_Offset, Size, Time, Key, Status);
      if Status = End_Of_Stream then
         if D.Next_Number = D.Scan_Number then
            D.Scan_Done := True;
         end if;
         return;
      elsif Status /= Ok then
         return;
      end if;
      if D.Lone and then Size = 0 then
         --  A picture that repeats the one before, as one with a single byte does.
         Buffers.Allocate (Storage, Env.Account, 1, Status);
         if Status = Ok then
            Storage.Data (1) := 0;
         end if;
      else
         Read_Payload (Env, D.Next_Offset + Head, Size, Storage, Status);
      end if;
      if Status = Truncated or else Status = End_Of_Stream then
         Add (Env.Diagnostics, Ivf_Bad_Frame, Detail => "frame payload incomplete",
              Offset => Long_Long_Integer (D.Next_Offset));
         Status := Truncated;
         return;
      elsif Status /= Ok then
         return;
      end if;
      Remember (D, Env, D.Next_Offset, D.Next_Number, Size, Time, Key, Status);
      if Status /= Ok then
         return;
      end if;
      Info.Track := 1;
      Info.Time_Base := D.Base;
      Info.DTS := Videolib.Timestamps.At_Tick (Time);
      Info.PTS := (if D.Ordered then Info.DTS else Videolib.Timestamps.Unknown);
      Info.Keyframe := Key;
      Info.Random_Access := Key;
      Info.Offset_Known := True;
      Info.Source_Offset := D.Next_Offset + Head;
      Info.Index_Known := True;
      Info.Sample_Index := D.Next_Number;
      Item := Packet_Bridge.Make (Info, Storage, 1, Byte_Offset (if D.Lone then Byte_Count'Max (1, Size) else Size));
      D.Next_Offset := D.Next_Offset + Head + Size;
      D.Next_Number := D.Next_Number + 1;
   end Next_Packet;

   --  Extend the key index by reading frame headers until a key frame later than Target is known or the file
   --  ends. Bounded by Max_Seek_Scan_Bytes and Max_Seek_Scan_Packets per call.
   procedure Extend_Index
     (D      : in out IVF_Demuxer;
      Env    : in out Environment;
      Target : Tick;
      Status : out Status_Code)
   is
      Scanned_Bytes   : Byte_Count := 0;
      Scanned_Packets : Natural_64 := 0;
      Size            : Byte_Count;
      Time            : Tick;
      Key             : Boolean;
   begin
      Status := Ok;
      while not D.Scan_Done loop
         exit when not Key_Indexes.Is_Empty (D.Keys) and then Key_Indexes.Last_Time (D.Keys) > Target;
         if Scanned_Bytes > Env.Bounds.Max_Seek_Scan_Bytes
           or else Scanned_Packets > Env.Bounds.Max_Seek_Scan_Packets
         then
            Add (Env.Diagnostics, Seek_No_Sync_Point, Warning, "seek scan limit reached");
            return;
         end if;
         Frame_Header (D, Env, D.Scan_Offset, Size, Time, Key, Status);
         if Status = End_Of_Stream then
            D.Scan_Done := True;
            Status := Ok;
            return;
         elsif Status /= Ok then
            return;
         end if;
         Scanned_Bytes := Scanned_Bytes + Byte_Count (Head_Size (D)) + Size;
         Scanned_Packets := Scanned_Packets + 1;
         Remember (D, Env, D.Scan_Offset, D.Scan_Number, Size, Time, Key, Status);
         if Status /= Ok then
            return;
         end if;
      end loop;
   end Extend_Index;

   overriding procedure Seek
     (D      : in out IVF_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code)
   is
      Found : Natural;
   begin
      Landed := Videolib.Timestamps.Unknown;
      if Track /= 1 then
         Status := Invalid_Argument;
         return;
      end if;
      Extend_Index (D, Env, Target, Status);
      if Status /= Ok then
         return;
      end if;
      Found := Key_Indexes.Locate
        (D.Keys, Target, (if Choice = At_Or_Before then Key_Indexes.At_Or_Before else Key_Indexes.At_Or_After));
      if Found = 0 and then Choice = At_Or_Before and then not Key_Indexes.Is_Empty (D.Keys) then
         --  The target precedes every key frame: start at the first one.
         Found := 1;
      end if;
      if Found = 0 then
         Add (Env.Diagnostics, Seek_No_Sync_Point, Warning, "no key frame at or after the target");
         Status := End_Of_Stream;
         return;
      end if;
      declare
         Point : constant Key_Indexes.Sync_Point := Key_Indexes.Point (D.Keys, Found);
      begin
         D.Next_Offset := Point.Where.Offset;
         D.Next_Number := Point.Where.Number;
         Landed := Videolib.Timestamps.At_Tick (Point.Time);
      end;
      Status := Ok;
   end Seek;

   overriding procedure Close (D : in out IVF_Demuxer) is
   begin
      Key_Indexes.Clear (D.Keys);
   end Close;

end Videolib.Internal.Containers.IVF;
