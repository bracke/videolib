with Ada.Unchecked_Deallocation;
with Videolib.Pixel_Formats;
with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs.H263_Pictures;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Samples;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;
with Videolib.Internal.Row_Copies;
with Videolib.Internal.Video_Tags;

package body Videolib.Internal.Codecs.MPEG4 is

   use Interfaces;
   use MPEG4_Headers;
   use MPEG4_Pictures;
   use Videolib.Diagnostics;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Buffers.Byte_Array_Access;
   use type MPEG4_Planes.Part_Access;

   procedure Copy_Row is new Videolib.Internal.Row_Copies (Natural, Unsigned_8, MPEG4_Samples.Pixel_Array);
   procedure Free is new Ada.Unchecked_Deallocation (MPEG4_Planes.Part_List, MPEG4_Planes.Part_Access);

   --  Start codes (Table 6-3).
   Visual_Object_Start : constant := 16#B5#;
   User_Data_Start     : constant := 16#B2#;
   Group_Start         : constant := 16#B3#;
   Plane_Start         : constant := 16#B6#;

   procedure Release_Storage (Codec : in out MPEG4_Decoder) is
   begin
      Release (Codec.F.Pool, Codec.Account);
      Free (Codec.Parts);
      if Codec.Parts_Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Codec.Parts_Bytes);
      end if;
      Codec.Parts_Bytes := 0;
      Codec.Has_Older := False;
      Codec.Has_Newer := False;
      Codec.Waiting := False;
   end Release_Storage;

   ---------------------------------------------------------------------------------------------------------------
   --  Times.

   --  Compare entries: unknown times are taken in the order they came.
   function Before (Left, Right : Time_Entry) return Boolean is
     (Left.Time.Known and then Right.Time.Known and then Left.Time.Value < Right.Time.Value);

   procedure Remove (Codec : in out MPEG4_Decoder; Index : Positive) is
   begin
      Codec.Times (Index .. Codec.Time_Count - 1) := Codec.Times (Index + 1 .. Codec.Time_Count);
      Codec.Time_Count := Codec.Time_Count - 1;
   end Remove;

   --  Take the earliest time, an unknown one if there is none.
   procedure Take_Time (Codec : in out MPEG4_Decoder; Item : out Time_Entry) is
      First : Positive := 1;
   begin
      if Codec.Time_Count = 0 then
         --  A picture packed into the last packet comes one duration later.
         Item := Codec.Shown;
         Item.Time.Known := Item.Time.Known and then Item.Duration.Known
           and then Item.Time.Value <= Tick'Last - Item.Duration.Value;
         if Item.Time.Known then
            Item.Time.Value := Item.Time.Value + Item.Duration.Value;
         end if;
         return;
      end if;
      for I in 2 .. Codec.Time_Count loop
         if Before (Codec.Times (I), Codec.Times (First)) then
            First := I;
         end if;
      end loop;
      Item := Codec.Times (First);
      Remove (Codec, First);
   end Take_Time;

   procedure Drop_Time (Codec : in out MPEG4_Decoder) is
      Ignored : Time_Entry;
   begin
      Take_Time (Codec, Ignored);
   end Drop_Time;

   procedure Note_Time (Codec : in out MPEG4_Decoder; Info : Videolib.Packets.Packet_Info) is
   begin
      if Codec.Time_Count = Max_Times then
         Drop_Time (Codec);
      end if;
      Codec.Time_Count := Codec.Time_Count + 1;
      Codec.Times (Codec.Time_Count) := (Time     => (if Info.PTS.Known then Info.PTS else Info.DTS),
                                         Duration => Info.Duration);
      Codec.Time_Base := Info.Time_Base;
   end Note_Time;

   ---------------------------------------------------------------------------------------------------------------
   --  Output.

   procedure Show_At
     (Codec  : in out MPEG4_Decoder;
      Env    : in out Environment;
      Source : Slot;
      Key    : Boolean;
      Time   : Time_Entry;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      use Videolib.Pixel_Formats;
      Pool    : Store renames Codec.F.Pool;
      Output  : Frame_Layout;
      Storage : Buffers.Shared_Buffer;
      Info    : Videolib.Frames.Frame_Info;
      V       : Videolib.Tracks.Video_Description renames Codec.Track.Video;
   begin
      Compute_Layout (YUV420_8, Pool.Width, Pool.Height, 8, 16, Output, Status);
      if Status /= Ok then
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, Output.Total_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      for P in MPEG4_Pictures.Plane_Number loop
         declare
            O    : constant Plane_Layout := Output.Planes (Videolib.Pixel_Formats.Plane_Number (P));
            Side : constant Positive := (if P = 1 then 16 else 8) * Pool.Columns;
         begin
            for Row in 0 .. O.Height - 1 loop
               declare
                  To   : constant Byte_Offset := 1 + Byte_Offset (O.Offset + Byte_Count (Row) * O.Stride);
                  From : constant Natural := Row * Side;
               begin
                  Copy_Row (Pool.Pool (Source).Planes (P) (From .. From + O.Width - 1),
                            Storage.Data (To .. To + Byte_Offset (O.Width) - 1));
               end;
            end loop;
         end;
      end loop;
      Codec.Shown := Time;
      Info.Layout := Output;
      Info.Visible_Width := Pool.Width;
      Info.Visible_Height := Pool.Height;
      if V.Aspect_Known then
         Info.Aspect_Known := True;
         Info.Sample_Aspect := V.Sample_Aspect;
      elsif Codec.Current.Aspect_Known then
         Info.Aspect_Known := True;
         Info.Sample_Aspect := (Positive_64 (Codec.Current.Aspect_Width), Positive_64 (Codec.Current.Aspect_Height));
      end if;
      Info.Display := V.Display;
      Info.Colour := Videolib.Colour.Merge (Codec.Colour, V.Colour, Env.Diagnostics);
      Info.PTS := Time.Time;
      Info.Duration := Time.Duration;
      Info.Time_Base := Codec.Time_Base;
      Info.Keyframe := Key;
      Info.Interlaced := Codec.Current.Interlaced;
      Info.Top_First := not Codec.Current.Interlaced or else Codec.Tops (Source);
      Sink.Emit (Frame_Bridge.Make (Info, Storage));
   end Show_At;

   --  Show a picture at the earliest time not yet accounted for.
   procedure Show
     (Codec  : in out MPEG4_Decoder;
      Env    : in out Environment;
      Source : Slot;
      Key    : Boolean;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Time : Time_Entry;
   begin
      Take_Time (Codec, Time);
      Show_At (Codec, Env, Source, Key, Time, Sink, Status);
   end Show;

   procedure Show_Waiting
     (Codec  : in out MPEG4_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Status := Ok;
      if Codec.Waiting then
         Codec.Waiting := False;
         Show (Codec, Env, Codec.Newer, Codec.Newer_Key, Sink, Status);
      end if;
   end Show_Waiting;

   ---------------------------------------------------------------------------------------------------------------
   --  Storage.

   procedure Prepare
     (Codec : in out MPEG4_Decoder; Env : in out Environment; Width, Height : Positive; Status : out Status_Code)
   is
      Count : constant Natural_64 := Natural_64 ((Width + 15) / 16) * Natural_64 ((Height + 15) / 16);
   begin
      Status := Ok;
      if Ready (Codec.F.Pool) and then Codec.F.Pool.Width = Width and then Codec.F.Pool.Height = Height then
         return;
      elsif Width > Env.Bounds.Max_Side or else Height > Env.Bounds.Max_Side
        or else Positive_64 (Width) * Positive_64 (Height) > Env.Bounds.Max_Frame_Pixels
      then
         Add (Env.Diagnostics, Codec_Bad_Bitstream, Detail => "MPEG-4: picture larger than the limits allow");
         Status := Over_Limit;
         return;
      end if;
      if Ready (Codec.F.Pool) then
         Add (Env.Diagnostics, Codec_Dimension_Change, Warning, "MPEG-4: the picture size changes");
      end if;
      Release_Storage (Codec);
      Work_Budget.Charge (Env.Work, Count * 256, Status);
      if Status = Ok then
         Allocate (Codec.F.Pool, Codec.Account, Width, Height, Status);
      end if;
   end Prepare;

   procedure Prepare_Parts (Codec : in out MPEG4_Decoder; Status : out Status_Code) is
      Need : constant Byte_Count :=
        Byte_Count (Total (Codec.F.Pool)) * Byte_Count (MPEG4_Planes.Part_Entry'Max_Size_In_Storage_Elements);
   begin
      Status := Ok;
      if Codec.Parts /= null then
         return;
      end if;
      Memory_Budget.Reserve (Codec.Account, Need, Status);
      if Status /= Ok then
         return;
      end if;
      Codec.Parts_Bytes := Need;
      Codec.Parts := new MPEG4_Planes.Part_List (0 .. Total (Codec.F.Pool) - 1);
   exception
      when Storage_Error =>
         Memory_Budget.Release (Codec.Account, Need);
         Codec.Parts_Bytes := 0;
         Status := Out_Of_Memory;
   end Prepare_Parts;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures.

   --  A slot for the next picture, not one of a reference that is still needed.
   function Free_Slot (Codec : MPEG4_Decoder; Keep_Older : Boolean) return Slot is
   begin
      for S in Slot loop
         if S /= Codec.Newer and then (S /= Codec.Older or else not Keep_Older) then
            return S;
         end if;
      end loop;
      return Slot'Last;
   end Free_Slot;

   --  The target picture is the newest reference now.
   procedure Accept_Reference (Codec : in out MPEG4_Decoder; Key : Boolean) is
   begin
      Codec.Older := Codec.Newer;
      Codec.Has_Older := Codec.Has_Newer;
      Codec.Newer := Codec.F.Target;
      Codec.Has_Newer := True;
      Codec.Newer_Key := Key;
      Codec.Waiting := True;
   end Accept_Reference;

   --  Whether a plane has a picture. S stays where it is.
   function Is_Coded (Codec : MPEG4_Decoder; S : MPEG4_Bits.Bit_Source) return Boolean is
      Probe  : MPEG4_Bits.Bit_Source := S;
      Layer  : MPEG4_Headers.Layer := Codec.Current;
      Header : Plane_Header;
      Report : Fault_Report;
   begin
      Read_Plane (Probe, Layer, (others => <>), Header, Report);
      return Report.Fault /= None or else Header.Coded;
   end Is_Coded;

   ---------------------------------------------------------------------------------------------------------------
   --  H.263.

   procedure Decode_H263
     (Codec  : in out MPEG4_Decoder;
      Env    : in out Environment;
      S      : in out MPEG4_Bits.Bit_Source;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      use H263_Headers;
      Before  : constant Picture_Header := Codec.Short;
      Header  : Picture_Header renames Codec.Short;
      Found   : Boolean;
      Report  : Fault_Report;
      Second  : Slot := 0;
      Gap     : Integer;
      Start   : constant Time_Entry := Codec.Shown;
      Time    : Time_Entry;
   begin
      Status := Ok;
      if Codec.Form = Intel and then MPEG4_Bits.Left (S) <= 64 then
         --  The picture before is shown on.
         Drop_Time (Codec);
         return;
      end if;
      Read_Header (S, Codec.Form, Header, Found, Report);
      if not Found then
         Add (Env.Diagnostics, Codec_Bad_Bitstream, Detail => "H.263: no picture start code");
         Status := Malformed;
      elsif Report.Fault /= None then
         Add (Env.Diagnostics, (if Report.Fault = Damaged then Codec_Bad_Bitstream else Codec_Unsupported_Tool),
              Detail => "H.263: " & Report.Reason);
         Status := (if Report.Fault = Damaged then Malformed else Unsupported_Feature);
      end if;
      if Status /= Ok then
         return;
      end if;
      if Header.Width = 0 or else Header.Height = 0 then
         Header.Width := Codec.Track.Video.Coded_Width;
         Header.Height := Codec.Track.Video.Coded_Height;
         if Header.Width = 0 or else Header.Height = 0 then
            Add (Env.Diagnostics, Codec_Bad_Configuration, Detail => "H.263: unknown picture size");
            Status := Malformed;
            return;
         end if;
      end if;
      Codec.Current.Aspect_Known := Header.Aspect_Known;
      Codec.Current.Aspect_Width := Header.Aspect_Width;
      Codec.Current.Aspect_Height := Header.Aspect_Height;
      if Header.Intra then
         Prepare (Codec, Env, Header.Width, Header.Height, Status);
         if Status /= Ok then
            return;
         end if;
      elsif not Codec.Has_Newer or else Codec.F.Pool.Width /= Header.Width
        or else Codec.F.Pool.Height /= Header.Height
      then
         Add (Env.Diagnostics, Codec_Missing_Reference,
              Detail => "H.263: a predicted picture needs a preceding intra picture");
         Status := Malformed;
         return;
      end if;

      Codec.F.Target := Free_Slot (Codec, Keep_Older => False);
      for Other in Slot loop
         if Other /= Codec.F.Target and then Other /= Codec.Newer then
            Second := Other;
         end if;
      end loop;
      Codec.F.References := [others => Codec.Newer];
      Codec.F.Style := (Rounding => Header.Rounding, others => <>);
      Codec.F.Pool.Edge_Width := 16 * Codec.F.Pool.Columns;
      Codec.F.Pool.Edge_Height := 16 * Codec.F.Pool.Rows;
      Gap := (Header.Time - Before.Time) mod (if Header.Own_Clock then 1_024 else 256);
      H263_Pictures.Decode (S, Codec.F, Header, Integer'Max (Gap, 1), Second, Env, Status);
      if Status /= Ok then
         Codec.Has_Newer := False;
         return;
      end if;
      Take_Time (Codec, Time);
      if Header.Twin /= No_Twin and then Codec.Form = Intel then
         --  The empty packet that comes next has the time of the reference.
         Show_At (Codec, Env, Second, False, Time, Sink, Status);
         if Status /= Ok then
            return;
         end if;
         Take_Time (Codec, Time);
      elsif Header.Twin /= No_Twin and then Header.Twin_Time in 1 .. Gap - 1 then
         --  The packet's time is that of its last picture.
         declare
            Middle : Time_Entry := Time;
         begin
            if Start.Time.Known and then Time.Time.Known and then Start.Time.Value in 0 .. Time.Time.Value
              and then Time.Time.Value - Start.Time.Value < 2 ** 48
            then
               Middle.Time.Value :=
                 Start.Time.Value
                 + (Time.Time.Value - Start.Time.Value) * Tick (Header.Twin_Time) / Tick (Gap);
               Middle.Duration := (Known => True, Value => Time.Time.Value - Middle.Time.Value);
            end if;
            Show_At (Codec, Env, Second, False, Middle, Sink, Status);
            if Status /= Ok then
               return;
            end if;
         end;
      end if;
      Show_At (Codec, Env, Codec.F.Target, Header.Intra, Time, Sink, Status);
      if not Header.Disposable then
         Accept_Reference (Codec, Header.Intra);
         Codec.Waiting := False;
      else
         Header.Time := Before.Time;
      end if;
   end Decode_H263;

   ---------------------------------------------------------------------------------------------------------------
   --  Microsoft's MPEG-4.

   procedure Decode_Microsoft
     (Codec  : in out MPEG4_Decoder;
      Env    : in out Environment;
      S      : in out MPEG4_Bits.Bit_Source;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Width  : constant Natural := Codec.Track.Video.Coded_Width;
      Height : constant Natural := Codec.Track.Video.Coded_Height;
      Header : MS_Pictures.Picture_Header;
      Valid  : Boolean;
   begin
      Status := Ok;
      if Width = 0 or else Height = 0 then
         Add (Env.Diagnostics, Codec_Bad_Configuration, Detail => "Microsoft MPEG-4: unknown picture size");
         Status := Malformed;
         return;
      elsif MPEG4_Bits.Left (S) * 8 < Natural_64 ((Width + 15) / 16) * Natural_64 ((Height + 15) / 16) then
         --  Too little for a picture: the one before is shown on.
         Drop_Time (Codec);
         return;
      end if;
      MS_Pictures.Read_Header (S, Codec.Version, (Height + 15) / 16, Codec.Kept, Header, Valid);
      if not Valid then
         Add (Env.Diagnostics, Codec_Bad_Bitstream, Detail => "Microsoft MPEG-4: damaged picture header");
         Status := Malformed;
      elsif Header.Intra then
         Prepare (Codec, Env, Width, Height, Status);
      elsif not Codec.Has_Newer then
         Add (Env.Diagnostics, Codec_Missing_Reference,
              Detail => "Microsoft MPEG-4: a predicted picture needs a preceding intra picture");
         Status := Malformed;
      end if;
      if Status /= Ok then
         return;
      end if;
      Codec.F.Target := Free_Slot (Codec, Keep_Older => False);
      Codec.F.References := [others => Codec.Newer];
      Codec.F.Style := (Rounding => Codec.Kept.Rounding, others => <>);
      Codec.F.Pool.Edge_Width := 16 * Codec.F.Pool.Columns;
      Codec.F.Pool.Edge_Height := 16 * Codec.F.Pool.Rows;
      MS_Pictures.Decode (S, Codec.F, Codec.Version, Header, Codec.Kept, Env, Status);
      if Status /= Ok then
         Codec.Has_Newer := False;
         return;
      end if;
      Accept_Reference (Codec, Header.Intra);
      Show_Waiting (Codec, Env, Sink, Status);
   end Decode_Microsoft;

   --  Windows Media Video 7 and 8.
   procedure Decode_Windows
     (Codec  : in out MPEG4_Decoder;
      Env    : in out Environment;
      S      : in out MPEG4_Bits.Bit_Source;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Header : WMV_Pictures.Picture_Header;
      Valid  : Boolean;
   begin
      Status := Ok;
      if MPEG4_Bits.Left (S) < 8 then
         --  Nothing changes.
         Drop_Time (Codec);
         return;
      end if;
      Prepare (Codec, Env, Codec.Track.Video.Coded_Width, Codec.Track.Video.Coded_Height, Status);
      if Status /= Ok then
         return;
      end if;
      Codec.F.Target := Free_Slot (Codec, Keep_Older => False);
      Codec.F.References := [others => Codec.Newer];
      Codec.F.Pool.Edge_Width := 16 * Codec.F.Pool.Columns;
      Codec.F.Pool.Edge_Height := 16 * Codec.F.Pool.Rows;
      WMV_Pictures.Read_Header
        (S, Codec.F, Codec.Windows_Form, Codec.Windows_Setup, Codec.Windows_Kept, Header, Valid);
      if not Valid then
         Add (Env.Diagnostics, Codec_Bad_Bitstream, Detail => "Windows Media Video: damaged picture header");
         Status := Malformed;
         return;
      elsif not Header.Intra and then not Codec.Has_Newer then
         Add (Env.Diagnostics, Codec_Missing_Reference,
              Detail => "Windows Media Video: a predicted picture needs a preceding intra picture");
         Status := Malformed;
         return;
      elsif Header.Repeated then
         Drop_Time (Codec);
         return;
      end if;
      WMV_Pictures.Decode
        (S, Codec.F, Codec.Windows_Form, Codec.Windows_Setup, Header, Codec.Windows_Kept, Env, Status);
      if Status /= Ok then
         Codec.Has_Newer := False;
         return;
      end if;
      Accept_Reference (Codec, Header.Intra);
      Show_Waiting (Codec, Env, Sink, Status);
   end Decode_Windows;

   ---------------------------------------------------------------------------------------------------------------

   function Rounded (A, B : Integer_64) return Integer_64 is
     (if A >= 0 then (A + B / 2) / B else (A - B / 2) / B);

   procedure Decode_Plane
     (Codec  : in out MPEG4_Decoder;
      Env    : in out Environment;
      S      : in out MPEG4_Bits.Bit_Source;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Errors     : constant Workarounds :=
        Known_Errors
          (Codec.Marks, Video_Tags.Letters (Codec.Track), Codec.Current);
      Resolution : constant Integer_64 := Integer_64 (Codec.Current.Resolution);
      Header     : Plane_Header;
      Report     : Fault_Report;
      Time       : Integer_64;
      Gaps       : MPEG4_Planes.Distances;
      In_Order   : Boolean := True;
   begin
      Status := Ok;
      if not Codec.Current.Known then
         --  Some files never have a layer header. Then the container knows the size, and the rest is as in the simplest
         --  streams; the number of time bits follows from the picture header.
         if Codec.Track.Video.Coded_Width = 0 or else Codec.Track.Video.Coded_Height = 0 then
            Add (Env.Diagnostics, Codec_Bad_Configuration, Detail => "MPEG-4: a picture without a layer header");
            Status := Malformed;
            return;
         end if;
         Codec.Current.Known := True;
         Codec.Current.Width := Codec.Track.Video.Coded_Width;
         Codec.Current.Height := Codec.Track.Video.Coded_Height;
      end if;
      Read_Plane (S, Codec.Current, Errors, Header, Report);
      if Report.Fault /= None then
         Add (Env.Diagnostics, Codec_Bad_Bitstream, Detail => "MPEG-4: " & Report.Reason);
         Status := Malformed;
         return;
      end if;

      if Header.Kind /= Bidirectional then
         Codec.Last_Seconds := Codec.Seconds;
         Codec.Seconds := Codec.Seconds + Integer_64 (Header.Seconds);
         Time := Codec.Seconds * Resolution + Integer_64 (Header.Increment);
         if Errors.Time_Steps_Back and then Time < Codec.Newer_Time then
            Codec.Seconds := Codec.Seconds + 1;
            Time := Time + Resolution;
         end if;
         Codec.Reference_Gap := Time - Codec.Newer_Time;
         Codec.Newer_Time := Time;
      else
         Time := (Codec.Last_Seconds + Integer_64 (Header.Seconds)) * Resolution + Integer_64 (Header.Increment);
         Gaps.References := Codec.Reference_Gap;
         Gaps.Own := Codec.Reference_Gap - (Codec.Newer_Time - Time);
         In_Order := Gaps.Own in 1 .. Gaps.References - 1;
         if In_Order then
            if Codec.Frame_Time = 0 then
               Codec.Frame_Time := Gaps.Own;
            end if;
            declare
               Start : constant Integer_64 := Rounded (Codec.Newer_Time - Codec.Reference_Gap, Codec.Frame_Time);
            begin
               Gaps.Field_References := 2 * (Rounded (Codec.Newer_Time, Codec.Frame_Time) - Start);
               Gaps.Field_Own := 2 * (Rounded (Time, Codec.Frame_Time) - Start);
               if Gaps.Field_References <= Gaps.Field_Own or else Gaps.Field_Own <= 1 then
                  Gaps.Field_Own := 2;
                  Gaps.Field_References := 4;
               end if;
            end;
         end if;
      end if;

      if not Header.Coded then
         --  The picture before is shown on: a time without a picture of its own.
         if Header.Kind /= Bidirectional then
            Show_Waiting (Codec, Env, Sink, Status);
         end if;
         Drop_Time (Codec);
         return;
      end if;

      if Header.Kind = Bidirectional then
         Codec.At_Once := False;
         if not Codec.Has_Older or else not Codec.Has_Newer or else not In_Order then
            --  After a seek the first B pictures refer to a picture before it.
            Drop_Time (Codec);
            return;
         end if;
      else
         Show_Waiting (Codec, Env, Sink, Status);
         if Status /= Ok then
            return;
         end if;
         if Header.Kind = Intra then
            Prepare (Codec, Env, Codec.Current.Width, Codec.Current.Height, Status);
            if Status /= Ok then
               return;
            end if;
         elsif not Codec.Has_Newer or else Codec.F.Pool.Width /= Codec.Current.Width
           or else Codec.F.Pool.Height /= Codec.Current.Height
         then
            Add (Env.Diagnostics, Codec_Missing_Reference,
                 Detail => "MPEG-4: a predicted picture needs a preceding intra picture");
            Status := Malformed;
            return;
         end if;
      end if;
      if Codec.Current.Partitioned and then Header.Kind /= Bidirectional then
         Prepare_Parts (Codec, Status);
         if Status /= Ok then
            return;
         end if;
      end if;

      Codec.F.Target := Free_Slot (Codec, Keep_Older => Header.Kind = Bidirectional);
      Codec.F.References :=
        (if Header.Kind = Bidirectional then [Forward => Codec.Older, Backward => Codec.Newer]
         else [others => Codec.Newer]);
      Codec.F.Style :=
        (Quarter_Sample => Codec.Current.Quarter_Sample,
         Rounding       => Header.Rounding,
         Chroma         => Errors.Chroma,
         Field_Chroma   => Errors.Field_Chroma,
         Global         => Header.Global);
      Codec.F.Pool.Edge_Width :=
        (if Errors.True_Edges then Codec.F.Pool.Width else 16 * Codec.F.Pool.Columns);
      Codec.F.Pool.Edge_Height :=
        (if Errors.True_Edges then Codec.F.Pool.Height else 16 * Codec.F.Pool.Rows);
      MPEG4_Planes.Decode (S, Codec.F, Codec.Current, Errors, Header, Gaps, Codec.Parts, Env, Status);
      if Status /= Ok then
         --  The references are incomplete: decoding resumes at the next intra picture.
         Codec.Has_Older := False;
         Codec.Has_Newer := False;
         return;
      end if;
      Codec.Tops (Codec.F.Target) := Header.Top_First;
      if Header.Kind = Bidirectional then
         Show (Codec, Env, Codec.F.Target, False, Sink, Status);
      else
         Accept_Reference (Codec, Header.Kind = Intra);
         if Codec.At_Once then
            Show_Waiting (Codec, Env, Sink, Status);
         end if;
      end if;
   end Decode_Plane;

   ---------------------------------------------------------------------------------------------------------------
   --  Headers.

   --  visual_object: the colour description.
   procedure Read_Visual_Object (Codec : in out MPEG4_Decoder; S : in out MPEG4_Bits.Bit_Source) is
      use MPEG4_Bits;
      use Videolib.Colour;
      Colour : Colour_Description;
   begin
      if Flag (S) then
         Skip (S, 7);
      end if;
      if Read (S, 4) in Natural'(1) .. 2 and then Flag (S) then
         Skip (S, 3);
         Colour.Sample_Range := (if Flag (S) then Full_Range else Limited_Range);
         Colour.Range_Source := From_Codec;
         if Flag (S) then
            Colour.Primaries := Primaries_From_Code (Read (S, 8));
            Colour.Transfer := Transfer_From_Code (Read (S, 8));
            Colour.Matrix := Matrix_From_Code (Read (S, 8));
            if Colour.Primaries /= Unknown_Primaries then
               Colour.Primaries_Source := From_Codec;
            end if;
            if Colour.Transfer /= Unknown_Transfer then
               Colour.Transfer_Source := From_Codec;
            end if;
            if Colour.Matrix /= Unknown_Matrix then
               Colour.Matrix_Source := From_Codec;
            end if;
         end if;
      end if;
      if not S.Overrun then
         Codec.Colour := Colour;
      end if;
   end Read_Visual_Object;

   --  Read the units of Data (First .. Last). Sink is null for a track's configuration, whose pictures do not count.
   procedure Read_Units
     (Codec       : in out MPEG4_Decoder;
      Env         : in out Environment;
      Data        : Buffers.Byte_Array_Access;
      First, Last : Byte_Offset;
      Sink        : access Frame_Sink'Class;
      Status      : out Status_Code)
   is
      --  The first of three bytes 0, 0, 1 from From on, or Last + 1.
      function Next_Start (From : Byte_Offset) return Byte_Offset is
      begin
         for I in From .. Last - 3 loop
            if Data (I) = 0 and then Data (I + 1) = 0 and then Data (I + 2) = 1 then
               return I;
            end if;
         end loop;
         return Last + 1;
      end Next_Start;

      Place  : Byte_Offset := Next_Start (First);
      Next   : Byte_Offset;
      Planes : Natural := 0;
      Any    : Boolean := False;
   begin
      Status := Ok;
      while Place <= Last and then Status = Ok loop
         Next := Next_Start (Place + 4);
         declare
            Code : constant Natural := Natural (Data (Place + 3));
            S    : MPEG4_Bits.Bit_Source := (Data => Data, First => Place + 4, Last => Next - 1, others => <>);
         begin
            case Code is
               when 16#20# .. 16#2F# =>
                  declare
                     Report : Fault_Report;
                  begin
                     Read_Layer (S, Codec.Current, Report);
                     case Report.Fault is
                        when None =>
                           Codec.At_Once := Codec.Current.Control_Known and then Codec.Current.Low_Delay;
                        when Damaged =>
                           Add (Env.Diagnostics, Codec_Bad_Configuration, Detail => "MPEG-4: " & Report.Reason);
                           Status := Malformed;
                        when Not_Supported =>
                           Add (Env.Diagnostics, Codec_Unsupported_Tool, Detail => "MPEG-4: " & Report.Reason);
                           Status := Unsupported_Feature;
                     end case;
                  end;
               when Visual_Object_Start =>
                  Read_Visual_Object (Codec, S);
               when User_Data_Start =>
                  Read_Marks (S, Codec.Marks);
               when Group_Start =>
                  declare
                     Seconds : Natural;
                  begin
                     Read_Group (S, Seconds);
                     Codec.Seconds := Integer_64 (Seconds);
                  end;
               when Plane_Start =>
                  if Sink /= null then
                     Any := True;
                     --  A small picture that is not coded stands for one that came before its time.
                     if Planes = 0 and then Codec.Placeholders > 0 and then Next > Last
                       and then not Is_Coded (Codec, S)
                     then
                        Codec.Placeholders := Codec.Placeholders - 1;
                     else
                        Planes := Planes + 1;
                        if Planes > Max_Planes then
                           Add (Env.Diagnostics, Codec_Bad_Bitstream, Detail => "MPEG-4: too many pictures at once");
                           Status := Malformed;
                           return;
                        elsif Planes > 1 then
                           Codec.Placeholders := Codec.Placeholders + 1;
                        end if;
                        Decode_Plane (Codec, Env, S, Sink.all, Status);
                     end if;
                  end if;
               when others =>
                  null;
            end case;
         end;
         Place := Next;
      end loop;
      if Sink /= null and then not Any and then Status = Ok then
         --  Nothing to show: a placeholder, or a picture that the encoder dropped.
         if Codec.Placeholders > 0 then
            Codec.Placeholders := Codec.Placeholders - 1;
         elsif Codec.Time_Count > 0 then
            Remove (Codec, Codec.Time_Count);
         end if;
      end if;
   end Read_Units;

   ---------------------------------------------------------------------------------------------------------------

   overriding procedure Configure
     (Codec  : in out MPEG4_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      Length  : constant Byte_Offset := Byte_Offset (Track.Codec_Private.Length);
      Storage : Buffers.Shared_Buffer;

      --  The settings of version 8 are the last four bytes: they follow the Windows bitmap header if there is one.
      procedure Configure_Eight is
         Header : constant := 40;
         Valid  : Boolean := False;
         Word   : Unsigned_32 := 0;
         First  : constant Natural := (if Length >= Header + 4 then Header else 0);
      begin
         if Length >= 4 then
            for I in First .. First + 3 loop
               Word := Shift_Left (Word, 8) or Unsigned_32 (Videolib.Byte'(Track.Codec_Private.Element (I)));
            end loop;
            WMV_Pictures.Read_Settings (Word, Codec.Windows_Setup, Valid);
         end if;
         if not Valid then
            Add (Env.Diagnostics, Codec_Bad_Configuration, Detail => "Windows Media Video 8: settings are missing");
            Status := Malformed;
         end if;
      end Configure_Eight;
   begin
      if Track.Codec not in Videolib.MPEG4_Part2 | Videolib.H263 | Videolib.Sorenson_H263 | Videolib.MS_MPEG4_V1
                          | Videolib.MS_MPEG4_V2 | Videolib.MS_MPEG4_V3 | Videolib.WMV1 | Videolib.WMV2
      then
         Status := Invalid_Argument;
         return;
      end if;
      Release_Storage (Codec);
      Codec.Track := Track;
      Codec.Account := Env.Account;
      Codec.Current := (others => <>);
      Codec.Marks := (others => <>);
      Codec.Colour := (others => <>);
      Codec.Is_H263 := Track.Codec in Videolib.H263 | Videolib.Sorenson_H263;
      Codec.Is_Microsoft :=
        Track.Codec in Videolib.MS_MPEG4_V1 | Videolib.MS_MPEG4_V2 | Videolib.MS_MPEG4_V3;
      Codec.Is_Windows := Track.Codec in Videolib.WMV1 | Videolib.WMV2;
      Codec.Windows_Form :=
        (if Track.Codec = Videolib.WMV2 then WMV_Pictures.Eight else WMV_Pictures.Seven);
      Codec.Windows_Setup := (others => <>);
      Codec.Version :=
        (if Track.Codec = Videolib.MS_MPEG4_V1 then MS_Pictures.First
         elsif Track.Codec = Videolib.MS_MPEG4_V2 then MS_Pictures.Second
         else MS_Pictures.Third);
      Codec.Form :=
        (if Track.Codec = Videolib.Sorenson_H263 then H263_Headers.Sorenson
         elsif Video_Tags.Letters (Track) = "I263" then H263_Headers.Intel
         elsif Video_Tags.Letters (Track) = "ZYGO" then H263_Headers.ZyGo
         else H263_Headers.Standard);
      Reset (Codec, Env);
      Status := Ok;
      if Length >= 4 and then Track.Codec = Videolib.MPEG4_Part2 then
         --  Headers as they are, or within the descriptors of MP4 or a Windows bitmap header.
         Buffers.Allocate (Storage, Env.Account, Byte_Count (Length), Status);
         if Status /= Ok then
            return;
         end if;
         for I in 1 .. Length loop
            Storage.Data (I) := Track.Codec_Private.Element (Natural (I) - 1);
         end loop;
         Read_Units (Codec, Env, Storage.Data, 1, Length, null, Status);
      elsif Codec.Is_Windows then
         if Track.Video.Coded_Width = 0 or else Track.Video.Coded_Height = 0 then
            Add (Env.Diagnostics, Codec_Bad_Configuration, Detail => "Windows Media Video: unknown picture size");
            Status := Malformed;
         elsif Track.Codec = Videolib.WMV2 then
            Configure_Eight;
         end if;
      end if;
   end Configure;

   overriding procedure Decode
     (Codec  : in out MPEG4_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Payload     : Buffers.Shared_Buffer;
      First, Last : Byte_Offset;
   begin
      Packet_Bridge.Storage_Of (Item, Payload, First, Last);
      if Codec.Track.Codec = Videolib.MPEG4_Part2 and then Videolib.Packets.Has_Side_Data (Item)
        and then Videolib.Packets.Side_Data_Id (Item) = Videolib.Packets.New_Headers
      then
         --  Other headers hold from this picture on.
         declare
            Headers : constant Byte_Array := Videolib.Packets.Side_Data (Item);
            Storage : Buffers.Shared_Buffer;
         begin
            Buffers.Allocate (Storage, Env.Account, Byte_Count (Headers'Length), Status);
            if Status /= Ok then
               return;
            end if;
            Storage.Data (1 .. Headers'Length) := Headers;
            Read_Units (Codec, Env, Storage.Data, 1, Headers'Length, null, Status);
            if Status /= Ok then
               return;
            end if;
         end;
      end if;
      Note_Time (Codec, Videolib.Packets.Info (Item));
      if Buffers.Is_Null (Payload) then
         Remove (Codec, Codec.Time_Count);
         Status := Ok;
         return;
      end if;
      if Codec.Is_Microsoft then
         declare
            S : MPEG4_Bits.Bit_Source := (Data => Payload.Data, First => First, Last => Last, others => <>);
         begin
            Decode_Microsoft (Codec, Env, S, Sink, Status);
         end;
      elsif Codec.Is_Windows then
         declare
            S : MPEG4_Bits.Bit_Source := (Data => Payload.Data, First => First, Last => Last, others => <>);
         begin
            Decode_Windows (Codec, Env, S, Sink, Status);
         end;
      --  MPEG-4 may have the pictures of H.263 too, which it calls a short header.
      elsif Codec.Is_H263
        or else (Last - First >= 3 and then Payload.Data (First) = 0 and then Payload.Data (First + 1) = 0
                 and then Payload.Data (First + 2) in 16#80# .. 16#83#)
      then
         declare
            S : MPEG4_Bits.Bit_Source := (Data => Payload.Data, First => First, Last => Last, others => <>);
         begin
            Decode_H263 (Codec, Env, S, Sink, Status);
         end;
      else
         Read_Units (Codec, Env, Payload.Data, First, Last, Sink'Access, Status);
      end if;
   end Decode;

   overriding procedure Flush
     (Codec  : in out MPEG4_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Show_Waiting (Codec, Env, Sink, Status);
   end Flush;

   overriding procedure Reset (Codec : in out MPEG4_Decoder; Env : in out Environment) is
      pragma Unreferenced (Env);
   begin
      Codec.Has_Older := False;
      Codec.Has_Newer := False;
      Codec.Waiting := False;
      Codec.Seconds := 0;
      Codec.Last_Seconds := 0;
      Codec.Newer_Time := 0;
      Codec.Reference_Gap := 0;
      Codec.Time_Count := 0;
      Codec.Shown := (others => <>);
      Codec.Placeholders := 0;
      Codec.Short := (others => <>);
      Codec.Kept := (others => <>);
      Codec.Windows_Kept := (others => <>);
   end Reset;

   overriding procedure Close (Codec : in out MPEG4_Decoder) is
   begin
      Release_Storage (Codec);
   end Close;

end Videolib.Internal.Codecs.MPEG4;
