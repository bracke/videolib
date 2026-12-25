with Ada.Strings.Unbounded;
with Videolib.Colour;
with Videolib.Tracks;
with Videolib.Internal.Packet_Bridge;

package body Videolib.Internal.Containers.Y4M is

   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;
   use Videolib.Pixel_Formats;
   use Videolib.Diagnostics;

   Max_Header_Line : constant := 65_536;
   Max_Frame_Line  : constant := 4_096;

   --  Read one line (without its newline) of at most Max bytes starting at Offset.
   procedure Read_Line
     (Env    : in out Environment;
      Offset : Byte_Count;
      Max    : Positive;
      Line   : out Ada.Strings.Unbounded.Unbounded_String;
      Next   : out Byte_Count;
      Status : out Status_Code)
   is
      Chunk : Byte_Array (1 .. 256);
      Last  : Byte_Offset;
      At_Offset : Byte_Count := Offset;
      Length : Natural := 0;
   begin
      Line := Ada.Strings.Unbounded.Null_Unbounded_String;
      Next := Offset;
      loop
         Read_Some (Env, At_Offset, Chunk, Last, Status);
         if Status /= Ok then
            return;
         elsif Last < Chunk'First then
            Status := (if At_Offset = Offset then End_Of_Stream else Truncated);
            return;
         end if;
         for I in Chunk'First .. Last loop
            if Chunk (I) = 16#0A# then
               Next := At_Offset + Byte_Count (I - Chunk'First + 1);
               Status := Ok;
               return;
            end if;
            Length := Length + 1;
            if Length > Max then
               Status := Malformed;
               return;
            end if;
            Ada.Strings.Unbounded.Append (Line, Character'Val (Chunk (I)));
         end loop;
         At_Offset := At_Offset + Byte_Count (Last - Chunk'First + 1);
      end loop;
   end Read_Line;

   --  A positive decimal number of at most 9 digits, or 0 when Text is not one.
   function Number (Text : String) return Natural is
      Value : Natural := 0;
   begin
      if Text'Length = 0 or else Text'Length > 9 then
         return 0;
      end if;
      for C of Text loop
         if C not in '0' .. '9' then
            return 0;
         end if;
         Value := Value * 10 + (Character'Pos (C) - Character'Pos ('0'));
      end loop;
      return Value;
   end Number;

   --  Split "a:b" into two numbers; both 0 when malformed.
   procedure Pair (Text : String; Left, Right : out Natural) is
   begin
      Left := 0;
      Right := 0;
      for I in Text'Range loop
         if Text (I) = ':' then
            Left := Number (Text (Text'First .. I - 1));
            Right := Number (Text (I + 1 .. Text'Last));
            return;
         end if;
      end loop;
   end Pair;

   overriding procedure Open
     (D      : in out Y4M_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      use Ada.Strings.Unbounded;
      Line      : Unbounded_String;
      Next      : Byte_Count;
      Track     : Videolib.Tracks.Track_Info;
      Chroma    : Unbounded_String := To_Unbounded_String ("420jpeg");
      Aspect_N, Aspect_D : Natural := 0;
      Rate_N, Rate_D     : Natural := 0;
      Full_Range : Boolean := False;
      Range_Given : Boolean := False;
      Scan_Ok   : Boolean := True;
   begin
      Info := (others => <>);
      D.Account := Env.Account;
      Read_Line (Env, 0, Max_Header_Line, Line, Next, Status);
      if Status /= Ok then
         if Status = End_Of_Stream then
            Status := Truncated;
         end if;
         Add (Env.Diagnostics, Y4M_Bad_Signature, Detail => "stream header incomplete");
         return;
      end if;
      declare
         Text  : constant String := To_String (Line);
         First : Natural := Text'First;
      begin
         if Text'Length < 9 or else Text (Text'First .. Text'First + 8) /= "YUV4MPEG2" then
            Add (Env.Diagnostics, Y4M_Bad_Signature, Detail => "missing YUV4MPEG2 tag");
            Status := Malformed;
            return;
         end if;
         First := Text'First + 9;
         while First <= Text'Last loop
            if Text (First) = ' ' then
               First := First + 1;
            else
               declare
                  Last : Natural := First;
               begin
                  while Last < Text'Last and then Text (Last + 1) /= ' ' loop
                     Last := Last + 1;
                  end loop;
                  declare
                     Token : constant String := Text (First .. Last);
                     Value : constant String := Token (Token'First + 1 .. Token'Last);
                  begin
                     case Token (Token'First) is
                        when 'W' =>
                           D.Width := Number (Value);
                        when 'H' =>
                           D.Height := Number (Value);
                        when 'F' =>
                           Pair (Value, Rate_N, Rate_D);
                        when 'A' =>
                           Pair (Value, Aspect_N, Aspect_D);
                        when 'I' =>
                           if Value in "t" | "b" | "m" then
                              Scan_Ok := False;
                           elsif Value not in "p" | "?" then
                              Add (Env.Diagnostics, Y4M_Bad_Parameter, Detail => "interlace parameter " & Value);
                              Status := Malformed;
                              return;
                           end if;
                        when 'C' =>
                           Chroma := To_Unbounded_String (Value);
                        when 'X' =>
                           if Value = "COLORRANGE=FULL" then
                              Full_Range := True;
                              Range_Given := True;
                           elsif Value = "COLORRANGE=LIMITED" then
                              Range_Given := True;
                           end if;
                        when others =>
                           Add (Env.Diagnostics, Y4M_Bad_Parameter, Warning, "unknown parameter ignored");
                     end case;
                  end;
                  First := Last + 1;
               end;
            end if;
         end loop;
      end;
      if D.Width = 0 or else D.Height = 0 then
         Add (Env.Diagnostics, Y4M_Missing_Size, Detail => "W and H are required");
         Status := Malformed;
         return;
      elsif not Scan_Ok then
         Add (Env.Diagnostics, Y4M_Interlaced, Detail => "interlaced Y4M is not supported");
         Status := Unsupported_Feature;
         return;
      end if;

      declare
         C : constant String := To_String (Chroma);
      begin
         if C in "420jpeg" | "420" | "420mpeg2" | "420paldv" then
            D.Format := YUV420_8;
            Track.Video.Colour.Location :=
              (if C = "420mpeg2" then Videolib.Colour.Left_Location
               elsif C = "420paldv" then Videolib.Colour.Top_Left_Location
               else Videolib.Colour.Center_Location);
            Track.Video.Colour.Location_Source := Videolib.Colour.From_Container;
         elsif C = "422" then
            D.Format := YUV422_8;
         elsif C = "444" then
            D.Format := YUV444_8;
         elsif C = "mono" then
            D.Format := Gray_8;
         else
            Add (Env.Diagnostics, Y4M_Unsupported_Chroma, Detail => "chroma mode " & C);
            Status := Unsupported_Profile;
            return;
         end if;
      end;

      if D.Width > Env.Bounds.Max_Side or else D.Height > Env.Bounds.Max_Side
        or else Positive_64 (D.Width) * Positive_64 (D.Height) > Env.Bounds.Max_Frame_Pixels
      then
         Add (Env.Diagnostics, Generic_Limit, Detail => "frame size beyond the limits");
         Status := Over_Limit;
         return;
      end if;

      declare
         Layout : Frame_Layout;
      begin
         Compute_Layout (D.Format, D.Width, D.Height, 8, 1, Layout, Status);
         if Status /= Ok then
            return;
         end if;
         D.Frame_Bytes := Layout.Total_Bytes;
      end;

      if Rate_N > 0 and then Rate_D > 0 then
         D.Rate_Known := True;
         --  One tick per frame: Rate_D / Rate_N seconds.
         D.Base := Videolib.Timestamps.Make (Positive_64 (Rate_D), Positive_64 (Rate_N));
         Track.Video.Rate_Known := True;
         Track.Video.Frame_Rate := (Positive_64 (Rate_N), Positive_64 (Rate_D));
      else
         Add (Env.Diagnostics, Y4M_Missing_Rate, Warning, "no frame rate: timestamps unknown");
      end if;
      if Aspect_N > 0 and then Aspect_D > 0 then
         Track.Video.Aspect_Known := True;
         Track.Video.Sample_Aspect := (Positive_64 (Aspect_N), Positive_64 (Aspect_D));
      end if;
      if Range_Given then
         Track.Video.Colour.Sample_Range :=
           (if Full_Range then Videolib.Colour.Full_Range else Videolib.Colour.Limited_Range);
         Track.Video.Colour.Range_Source := Videolib.Colour.From_Container;
      end if;

      D.Header_End := Next;
      D.Next_Offset := Next;
      D.Next_Index := 0;
      D.Index.Clear;
      D.Index_Done := False;

      Track.Id := 1;
      Track.Container_Number := 1;
      Track.Kind := Videolib.Tracks.Video_Track;
      Track.Codec := Raw_Video;
      Track.Codec_Tag := To_Unbounded_String ("YUV4MPEG2 C" & To_String (Chroma));
      Track.Enabled := True;
      Track.Default := True;
      Track.Time_Base := D.Base;
      Track.Start := (if D.Rate_Known then Videolib.Timestamps.At_Tick (0) else Videolib.Timestamps.Unknown);
      Track.Video.Size_Known := True;
      Track.Video.Coded_Width := D.Width;
      Track.Video.Coded_Height := D.Height;
      Track.Video.Format_Known := True;
      Track.Video.Native_Format := D.Format;
      Track.Video.Bit_Depth := 8;
      Track.Video.Scan := Videolib.Tracks.Progressive;
      Track.Video.Raw_Row_Alignment := 1;
      Track.Support := Ok;
      Info.Tracks.Append (Track);
      Info.Brand := To_Unbounded_String ("YUV4MPEG2");
      Info.Seekable := True;
      Status := Ok;
   end Open;

   --  Record the offset of frame Index (headers are discovered in order).
   procedure Remember (D : in out Y4M_Demuxer; Env : in out Environment; Index : Natural_64;
                       Offset : Byte_Count; Status : in out Status_Code) is
   begin
      if Status /= Ok or else Index /= Natural_64 (D.Index.Length) then
         return;
      end if;
      if Natural_64 (D.Index.Length) >= Env.Bounds.Max_Index_Entries then
         Add (Env.Diagnostics, Index_Limit, Warning, "frame index limit reached");
         return;
      end if;
      Memory_Budget.Reserve (D.Account, 8, Status);
      if Status /= Ok then
         return;
      end if;
      D.Index_Charged := D.Index_Charged + 8;
      D.Index.Append (Offset);
   end Remember;

   --  Parse a FRAME header at Offset: Payload is the offset after its newline.
   procedure Frame_Header
     (Env     : in out Environment;
      Offset  : Byte_Count;
      Payload : out Byte_Count;
      Status  : out Status_Code)
   is
      use Ada.Strings.Unbounded;
      Line : Unbounded_String;
   begin
      Read_Line (Env, Offset, Max_Frame_Line, Line, Payload, Status);
      if Status /= Ok then
         return;
      end if;
      declare
         Text : constant String := To_String (Line);
      begin
         if Text'Length < 5 or else Text (Text'First .. Text'First + 4) /= "FRAME"
           or else (Text'Length > 5 and then Text (Text'First + 5) /= ' ')
         then
            Add (Env.Diagnostics, Y4M_Bad_Frame_Header, Detail => "expected FRAME",
                 Offset => Long_Long_Integer (Offset));
            Status := Malformed;
            return;
         end if;
         --  Frame parameters: only interlacing could matter, and it must stay progressive.
         for I in Text'First + 5 .. Text'Last - 1 loop
            if Text (I) = ' ' and then Text (I + 1) = 'I' and then I + 2 <= Text'Last
              and then Text (I + 2) in 't' | 'b' | 'm'
            then
               Add (Env.Diagnostics, Y4M_Interlaced, Detail => "interlaced frame",
                    Offset => Long_Long_Integer (Offset));
               Status := Unsupported_Feature;
               return;
            end if;
         end loop;
      end;
   end Frame_Header;

   overriding procedure Next_Packet
     (D      : in out Y4M_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      Payload_Offset : Byte_Count;
      Storage        : Buffers.Shared_Buffer;
      Info           : Videolib.Packets.Packet_Info;
   begin
      Item := Videolib.Packets.Null_Packet;
      Frame_Header (Env, D.Next_Offset, Payload_Offset, Status);
      if Status = End_Of_Stream then
         D.Index_Done := True;
         return;
      elsif Status /= Ok then
         return;
      end if;
      Remember (D, Env, D.Next_Index, D.Next_Offset, Status);
      if Status /= Ok then
         return;
      end if;
      Read_Payload (Env, Payload_Offset, D.Frame_Bytes, Storage, Status);
      if Status = Truncated then
         Add (Env.Diagnostics, Y4M_Truncated_Frame, Detail => "frame payload incomplete",
              Offset => Long_Long_Integer (Payload_Offset));
         return;
      elsif Status /= Ok then
         return;
      end if;
      Info.Track := 1;
      Info.Time_Base := D.Base;
      if D.Rate_Known then
         Info.PTS := Videolib.Timestamps.At_Tick (Tick (D.Next_Index));
         Info.DTS := Info.PTS;
         Info.Duration := Videolib.Timestamps.At_Tick (1);
      end if;
      Info.Keyframe := True;
      Info.Random_Access := True;
      Info.Offset_Known := True;
      Info.Source_Offset := Payload_Offset;
      Info.Index_Known := True;
      Info.Sample_Index := D.Next_Index;
      Item := Packet_Bridge.Make (Info, Storage, 1, Byte_Offset (D.Frame_Bytes));
      D.Next_Offset := Payload_Offset + D.Frame_Bytes;
      D.Next_Index := D.Next_Index + 1;
   end Next_Packet;

   overriding procedure Seek
     (D      : in out Y4M_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code)
   is
      Wanted : constant Natural_64 := (if Target < 0 then 0 else Natural_64 (Target));
      Payload : Byte_Count;
   begin
      Landed := Videolib.Timestamps.Unknown;
      if Track /= 1 then
         Status := Invalid_Argument;
         return;
      elsif not D.Rate_Known then
         Status := Timestamp_Unavailable;
         return;
      end if;
      --  Extend the index by reading headers only until frame Wanted is known or the input ends.
      Status := Ok;
      while Natural_64 (D.Index.Length) <= Wanted and then not D.Index_Done loop
         declare
            Next_Frame : constant Natural_64 := Natural_64 (D.Index.Length);
            Offset     : constant Byte_Count :=
              (if Next_Frame = 0 then D.Header_End else D.Index.Last_Element);
         begin
            if Next_Frame = 0 then
               Frame_Header (Env, Offset, Payload, Status);
               if Status = Ok then
                  Remember (D, Env, 0, Offset, Status);
               end if;
            else
               --  The frame after the last known one starts after that one's header and payload.
               Frame_Header (Env, Offset, Payload, Status);
               if Status = Ok then
                  declare
                     Following : constant Byte_Count := Payload + D.Frame_Bytes;
                     Ignored   : Byte_Count;
                  begin
                     Frame_Header (Env, Following, Ignored, Status);
                     if Status = Ok then
                        Remember (D, Env, Next_Frame, Following, Status);
                     end if;
                  end;
               end if;
            end if;
            if Status = End_Of_Stream then
               D.Index_Done := True;
               Status := Ok;
            elsif Status /= Ok then
               return;
            elsif Natural_64 (D.Index.Length) = Next_Frame then
               --  The index limit was reached.
               Status := Over_Limit;
               return;
            end if;
         end;
      end loop;
      if Natural_64 (D.Index.Length) > Wanted then
         D.Next_Index := Wanted;
      elsif Choice = At_Or_Before and then not D.Index.Is_Empty then
         D.Next_Index := Natural_64 (D.Index.Length) - 1;
      else
         --  No frame at or after the target.
         D.Next_Offset := (if D.Index.Is_Empty then D.Header_End else D.Index.Last_Element);
         D.Next_Index := Natural_64 (D.Index.Length);
         Status := End_Of_Stream;
         return;
      end if;
      D.Next_Offset := D.Index (Natural (D.Next_Index));
      Landed := Videolib.Timestamps.At_Tick (Tick (D.Next_Index));
      Status := Ok;
   end Seek;

   overriding procedure Close (D : in out Y4M_Demuxer) is
   begin
      D.Index.Clear;
      if D.Index_Charged > 0 then
         Memory_Budget.Release (D.Account, D.Index_Charged);
         D.Index_Charged := 0;
      end if;
   end Close;

end Videolib.Internal.Containers.Y4M;
