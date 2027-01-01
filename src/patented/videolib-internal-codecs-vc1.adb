with Ada.Unchecked_Deallocation;
with Videolib.Pixel_Formats;
with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Headers;
with Videolib.Internal.Codecs.MPEG4_Samples;
with Videolib.Internal.Codecs.VC1_Headers;
with Videolib.Internal.Codecs.VC1_Interlaced;
with Videolib.Internal.Codecs.VC1_Progressive;
with Videolib.Internal.Codecs.WMV_Intra;
with Videolib.Internal.Codecs.VC1_Samples;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;

package body Videolib.Internal.Codecs.VC1 is

   use Interfaces;
   use Videolib.Diagnostics;
   use VC1_Headers;
   use VC1_Pictures;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Buffers.Byte_Array_Access;
   use type MPEG4_Headers.Header_Fault;

   procedure Free is new Ada.Unchecked_Deallocation (Videolib.Byte_Array, Buffers.Byte_Array_Access);

   --  Start codes (Table E.2).
   End_Of_Sequence : constant := 16#0A#;
   Slice_Start     : constant := 16#0B#;
   Field_Start     : constant := 16#0C#;
   Frame_Start     : constant := 16#0D#;
   Entry_Start     : constant := 16#0E#;
   Sequence_Start  : constant := 16#0F#;

   procedure Release_Storage (Codec : in out VC1_Decoder) is
   begin
      Release (Codec.F.Pool, Codec.Account);
      for P of Codec.F.Planes loop
         Free (P.Bits);
      end loop;
      if Codec.Flags_Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Codec.Flags_Bytes);
      end if;
      Codec.Flags_Bytes := 0;
      Codec.Has_Older := False;
      Codec.Has_Newer := False;
      Codec.Waiting := False;
   end Release_Storage;

   ---------------------------------------------------------------------------------------------------------------
   --  Times.

   --  Compare entries: unknown times are taken in the order they came.
   function Before (Left, Right : Time_Entry) return Boolean is
     (Left.Time.Known and then Right.Time.Known and then Left.Time.Value < Right.Time.Value);

   procedure Remove (Codec : in out VC1_Decoder; Index : Positive) is
   begin
      Codec.Times (Index .. Codec.Time_Count - 1) := Codec.Times (Index + 1 .. Codec.Time_Count);
      Codec.Time_Count := Codec.Time_Count - 1;
   end Remove;

   --  Take the earliest time, an unknown one if there is none.
   procedure Take_Time (Codec : in out VC1_Decoder; Item : out Time_Entry) is
      First : Positive := 1;
   begin
      if Codec.Time_Count = 0 then
         Item := (others => <>);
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

   procedure Drop_Time (Codec : in out VC1_Decoder) is
      Ignored : Time_Entry;
   begin
      Take_Time (Codec, Ignored);
   end Drop_Time;

   procedure Note_Time (Codec : in out VC1_Decoder; Info : Videolib.Packets.Packet_Info) is
   begin
      if Codec.Time_Count = Max_Times then
         Drop_Time (Codec);
      end if;
      Codec.Time_Count := Codec.Time_Count + 1;
      Codec.Times (Codec.Time_Count) := (Time     => (if Info.PTS.Known then Info.PTS else Info.DTS),
                                         Duration => Info.Duration);
      Codec.Time_Base := Info.Time_Base;
      Codec.By_Order := not Info.PTS.Known and then Info.DTS.Known;
   end Note_Time;

   ---------------------------------------------------------------------------------------------------------------
   --  Output.

   type Shown_Map is array (Unsigned_8) of Ada.Streams.Stream_Element;

   --  What a stored sample is shown as (7.1.1.3, 6.2.15 and 6.2.16).
   function Map_Of (Reduced : Boolean; Wider : Integer) return Shown_Map is
      Result : Shown_Map;
      Value  : Integer;
   begin
      for V in Unsigned_8 loop
         Value := Integer (V);
         if Reduced then
            Value := 2 * (Value - 128) + 128;
         elsif Wider >= 0 then
            Value := (Value - 128) * (Wider + 9) + 4;
            Value := (Value - Value mod 8) / 8 + 128;
         end if;
         Result (V) := Ada.Streams.Stream_Element (Integer'Max (0, Integer'Min (255, Value)));
      end loop;
      return Result;
   end Map_Of;

   --  Copy a plane of Width x Height samples to Target from To on. A dimension coded with half the resolution is
   --  enlarged; the stored samples lie in the middle between two shown ones.
   procedure Copy_Plane
     (Source        : MPEG4_Samples.Pixel_Array;
      Line          : Positive;
      Width, Height : Positive;
      Notes         : Picture_Notes;
      Map           : Shown_Map;
      Target        : in out Videolib.Byte_Array;
      To            : Byte_Offset;
      Stride        : Byte_Offset)
   is
      Rows : constant Positive := Source'Length / Line;

      function Stored (X, Y : Natural) return Natural is
        (Natural (Source (Source'First + Natural'Min (Y, Rows - 1) * Line + Natural'Min (X, Line - 1))));

      --  The nearer and the farther stored place for a shown one.
      function Nearer (P : Natural; Halved : Boolean) return Natural is (if Halved then P / 2 else P);
      function Farther (P : Natural; Halved : Boolean) return Natural is
        (if not Halved then P elsif P mod 2 = 1 then P / 2 + 1 elsif P = 0 then 0 else P / 2 - 1);
   begin
      for Y in 0 .. Height - 1 loop
         declare
            Place : constant Byte_Offset := To + Byte_Offset (Y) * Stride;
         begin
            if not Notes.Half_Width and then not Notes.Half_Height then
               for X in 0 .. Width - 1 loop
                  Target (Place + Byte_Offset (X)) := Map (Source (Source'First + Y * Line + X));
               end loop;
            else
               for X in 0 .. Width - 1 loop
                  declare
                     XN : constant Natural := Nearer (X, Notes.Half_Width);
                     XF : constant Natural := Farther (X, Notes.Half_Width);
                     YN : constant Natural := Nearer (Y, Notes.Half_Height);
                     YF : constant Natural := Farther (Y, Notes.Half_Height);
                  begin
                     Target (Place + Byte_Offset (X)) :=
                       Map (Unsigned_8 ((9 * Stored (XN, YN) + 3 * Stored (XF, YN) + 3 * Stored (XN, YF)
                                         + Stored (XF, YF) + 8) / 16));
                  end;
               end loop;
            end if;
         end;
      end loop;
   end Copy_Plane;

   --  Show a picture at the earliest time not yet accounted for.
   procedure Show
     (Codec  : in out VC1_Decoder;
      Env    : in out Environment;
      Source : Slot;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      use Videolib.Pixel_Formats;
      Pool    : Store renames Codec.F.Pool;
      Stream  : Sequence renames Codec.F.Stream;
      Notes   : Picture_Notes renames Codec.Notes (Source);
      Output  : Frame_Layout;
      Storage : Buffers.Shared_Buffer;
      Info    : Videolib.Frames.Frame_Info;
      Time    : Time_Entry;
      V       : Videolib.Tracks.Video_Description renames Codec.Track.Video;
   begin
      Take_Time (Codec, Time);
      Compute_Layout (YUV420_8, Codec.Shown_Width, Codec.Shown_Height, 8, 16, Output, Status);
      if Status /= Ok then
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, Output.Total_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      for P in VC1_Pictures.Plane_Number loop
         declare
            O : constant Plane_Layout := Output.Planes (Videolib.Pixel_Formats.Plane_Number (P));
         begin
            Copy_Plane
              (Pool.Pool (Source).Planes (P).all, (if P = 1 then 16 else 8) * Pool.Columns, O.Width, O.Height, Notes,
               Map_Of (Notes.Reduced, (if P = 1 then Notes.Luma_Range else Notes.Chroma_Range)),
               Storage.Data.all, 1 + Byte_Offset (O.Offset), Byte_Offset (O.Stride));
         end;
      end loop;
      Codec.Shown := Time;
      Info.Layout := Output;
      Info.Visible_Width := Codec.Shown_Width;
      Info.Visible_Height := Codec.Shown_Height;
      if V.Aspect_Known then
         Info.Aspect_Known := True;
         Info.Sample_Aspect := V.Sample_Aspect;
      elsif Stream.Aspect_Width > 0 and then Stream.Aspect_Height > 0 then
         Info.Aspect_Known := True;
         Info.Sample_Aspect := (Positive_64 (Stream.Aspect_Width), Positive_64 (Stream.Aspect_Height));
      end if;
      Info.Display := V.Display;
      Info.Colour := Videolib.Colour.Merge (Codec.Colour, V.Colour, Env.Diagnostics);
      Info.PTS := Time.Time;
      Info.Duration := Time.Duration;
      Info.Time_Base := Codec.Time_Base;
      Info.Keyframe := Notes.Key;
      Info.Interlaced := Notes.Interlaced;
      Info.Top_First := Notes.Top_First;
      Sink.Emit (Frame_Bridge.Make (Info, Storage));
   end Show;

   procedure Show_Waiting
     (Codec  : in out VC1_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Status := Ok;
      if Codec.Waiting then
         Codec.Waiting := False;
         Show (Codec, Env, Codec.Newer, Sink, Status);
      end if;
   end Show_Waiting;

   ---------------------------------------------------------------------------------------------------------------
   --  Storage.

   --  Have room for pictures of the sequence. Half: with half the resolution.
   procedure Prepare
     (Codec : in out VC1_Decoder; Env : in out Environment; Half_Width, Half_Height : Boolean;
      Status : out Status_Code)
   is
      Stream : Sequence renames Codec.F.Stream;
      Width  : constant Natural :=
        (if Stream.Width > 0 then Stream.Width else Codec.Track.Video.Coded_Width);
      Height : constant Natural :=
        (if Stream.Height > 0 then Stream.Height else Codec.Track.Video.Coded_Height);
      Columns, Rows : Positive;
      Flags  : Byte_Count;
   begin
      Status := Ok;
      if Width = 0 or else Height = 0 then
         Add (Env.Diagnostics, Codec_Bad_Configuration, Detail => "VC-1: unknown picture size");
         Status := Malformed;
         return;
      elsif Width > Env.Bounds.Max_Side or else Height > Env.Bounds.Max_Side
        or else Positive_64 (Width) * Positive_64 (Height) > Env.Bounds.Max_Frame_Pixels
      then
         Add (Env.Diagnostics, Codec_Bad_Bitstream, Detail => "VC-1: picture larger than the limits allow");
         Status := Over_Limit;
         return;
      end if;
      declare
         Coded_Width  : constant Positive := (if Half_Width then (Width + 1) / 2 else Width);
         Coded_Height : constant Positive := (if Half_Height then (Height + 1) / 2 else Height);
      begin
         if Ready (Codec.F.Pool) and then Codec.F.Pool.Width = Coded_Width
           and then Codec.F.Pool.Height = Coded_Height
         then
            Codec.Shown_Width := Width;
            Codec.Shown_Height := Height;
            return;
         end if;
         if Ready (Codec.F.Pool) and then (Codec.Shown_Width /= Width or else Codec.Shown_Height /= Height) then
            Add (Env.Diagnostics, Codec_Dimension_Change, Warning, "VC-1: the picture size changes");
         end if;
         Release_Storage (Codec);
         Columns := (Coded_Width + 15) / 16;
         Rows := 2 * ((Coded_Height + 31) / 32);
         Work_Budget.Charge (Env.Work, Natural_64 (Columns) * Natural_64 (Rows) * 256, Status);
         if Status /= Ok then
            return;
         end if;
         Allocate (Codec.F.Pool, Codec.Account, Coded_Width, Coded_Height, Stream.Profile /= Advanced, Status);
         if Status /= Ok then
            return;
         end if;
      end;
      Flags := Byte_Count (Columns) * Byte_Count (Rows) * Byte_Count (Codec.F.Planes'Length);
      Memory_Budget.Reserve (Codec.Account, Flags, Status);
      if Status /= Ok then
         Release_Storage (Codec);
         return;
      end if;
      Codec.Flags_Bytes := Flags;
      begin
         for P of Codec.F.Planes loop
            P.Bits := new Videolib.Byte_Array'(1 .. Byte_Offset (Columns * Rows) => 0);
         end loop;
      exception
         when Storage_Error =>
            Release_Storage (Codec);
            Status := Out_Of_Memory;
            return;
      end;
      Codec.Shown_Width := Width;
      Codec.Shown_Height := Height;
   end Prepare;

   ---------------------------------------------------------------------------------------------------------------
   --  References.

   --  A slot for the next picture, not one of a reference that is still needed.
   function Free_Slot (Codec : VC1_Decoder; Keep_Older : Boolean) return Slot is
   begin
      for S in Slot loop
         if S /= Codec.Newer and then (S /= Codec.Older or else not Keep_Older) then
            return S;
         end if;
      end loop;
      return Slot'Last;
   end Free_Slot;

   --  The target picture is the newest reference now.
   procedure Accept_Reference (Codec : in out VC1_Decoder) is
   begin
      Codec.Older := Codec.Newer;
      Codec.Has_Older := Codec.Has_Newer;
      Codec.Newer := Codec.F.Into.Target;
      Codec.Has_Newer := True;
      Codec.Waiting := True;
   end Accept_Reference;

   function Clip (Value : Integer) return Unsigned_8 is (Unsigned_8 (Integer'Max (0, Integer'Min (255, Value))));

   --  Take the maps of a reference, first those in effect and then Map.
   procedure Compose (Maps : in out VC1_Samples.Sample_Map; Map : VC1_Samples.Sample_Map) is
   begin
      for V of Maps loop
         V := Map (V);
      end loop;
   end Compose;

   --  Bring a reference to the range of the picture that uses it (8.3.4.11).
   procedure Match_Range (Item : in out Picture; Reduced : Boolean) is
      Map : VC1_Samples.Sample_Map;
   begin
      if Item.Reduced = Reduced then
         return;
      end if;
      for V in Unsigned_8 loop
         Map (V) :=
           (if Reduced then Unsigned_8 (Shift_Right (Unsigned_32 (V) + 128, 1))
            else Clip (2 * Integer (V) - 128));
      end loop;
      for K in Map_Kind loop
         for Pair of Item.Maps (K) loop
            Compose (Pair, Map);
         end loop;
      end loop;
      Item.Reduced := Reduced;
      Item.Mapped := True;
   end Match_Range;

   --  Intensity compensation of the lines of one parity (8.3.8).
   procedure Fade (Item : in out Picture; Parity : Natural; By : Fading) is
      Scale, Shift : Integer;
      Luma_Map, Chroma_Map : VC1_Samples.Sample_Map;

      function Down (Value : Integer) return Integer is ((Value - Value mod 64) / 64);
   begin
      if not By.Used then
         return;
      end if;
      if By.Scale = 0 then
         Scale := -64;
         Shift := 255 * 64 - By.Shift * 2 * 64;
         if By.Shift > 31 then
            Shift := Shift + 128 * 64;
         end if;
      else
         Scale := By.Scale + 32;
         Shift := (if By.Shift > 31 then By.Shift * 64 - 64 * 64 else By.Shift * 64);
      end if;
      for V in Unsigned_8 loop
         Luma_Map (V) := Clip (Down (Scale * Integer (V) + Shift + 32));
         Chroma_Map (V) := Clip (Down (Scale * (Integer (V) - 128) + 128 * 64 + 32));
      end loop;
      Compose (Item.Maps (Luma) (Parity), Luma_Map);
      Compose (Item.Maps (Chroma) (Parity), Chroma_Map);
      Item.Mapped := True;
   end Fade;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures.

   procedure Report_Fault (Env : in out Environment; Report : Fault_Report; Status : out Status_Code) is
   begin
      case Report.Fault is
         when MPEG4_Headers.None =>
            Status := Ok;
         when MPEG4_Headers.Damaged =>
            Add (Env.Diagnostics, Codec_Bad_Bitstream, Detail => "VC-1: " & Report.Reason);
            Status := Malformed;
         when MPEG4_Headers.Not_Supported =>
            Add (Env.Diagnostics, Codec_Unsupported_Tool, Detail => "VC-1: " & Report.Reason);
            Status := Unsupported_Feature;
      end case;
   end Report_Fault;

   --  The rows of macroblocks of a whole frame; the store may have one more for the sake of fields.
   function Frame_Rows (Pool : Store) return Positive is ((Pool.Height + 15) / 16);

   --  Decode a frame, or one field of it. S stands after its header; Slices follow. All of the frame's rows of
   --  macroblocks must be covered.
   procedure Decode_Coding
     (Codec  : in out VC1_Decoder;
      Env    : in out Environment;
      S      : in out MPEG4_Bits.Bit_Source;
      Data   : Buffers.Byte_Array_Access;
      Slices : Unit_List;
      Status : out Status_Code)
   is
      F      : VC1_Macroblocks.Picture_State renames Codec.F;
      Bounds : array (0 .. Slices'Length) of Natural := [others => 0];
      Rows   : constant Natural := F.Into.Rows;
      Valid  : Boolean := True;
      Intra_Only : constant Boolean := F.Coding.Kind in Intra | Intra_Bidirectional;

      function Row_Of (Item : Unit) return Natural is
         Probe : MPEG4_Bits.Bit_Source := (Data => Data, First => Item.First, Last => Item.Last, others => <>);
         Row   : constant Natural := MPEG4_Bits.Read (Probe, 9);
      begin
         return Row mod Rows;
      end Row_Of;
   begin
      Status := Ok;
      Work_Budget.Charge
        (Env.Work, Natural_64 (F.Pool.Columns) * Natural_64 (Rows) * 384, Status);
      if Status /= Ok then
         return;
      end if;
      for M of F.Pool.States.all loop
         M.Slice := 0;
      end loop;
      F.Pool.Old_Transform := F.Stream.Old_Transform;
      if F.Coding.Old_Intra then
         declare
            Planes : VC1_Pictures.Plane_Set renames F.Pool.Pool (F.Into.Target).Planes;
         begin
            WMV_Intra.Decode
              (S, Planes (1).all, Planes (2).all, Planes (3).all, F.Pool.Columns, Rows,
               2 * F.Coding.Quantizer + Boolean'Pos (F.Coding.Half),
               (if F.Coding.Uniform then 0 else F.Coding.Quantizer), F.Stream.Loop_Filter, Valid);
         end;
         if not Valid then
            Add (Env.Diagnostics, Codec_Bad_Bitstream, Detail => "VC-1: damaged intra picture of the older kind");
            Status := Malformed;
         end if;
         return;
      end if;
      F.Bias := (if F.Stream.Profile /= Advanced and then Intra_Only then 0 else 128);
      F.Smoothing :=
        F.Stream.Overlap and then F.Coding.Kind /= Bidirectional
        and then (F.Coding.Quantizer >= 9
                  or else (F.Stream.Profile = Advanced and then Intra_Only and then F.Coding.Overlap /= Nowhere));
      F.Style :=
        (Bilinear    => F.Coding.Vectors = One_Half_Bilinear,
         Rounding    => (if F.Frame.Rounding then 1 else 0),
         Fast_Chroma => F.Stream.Fast_Chroma);
      for I in 1 .. Slices'Length loop
         Bounds (I) := Row_Of (Slices (Slices'First + I - 1));
      end loop;
      for I in 0 .. Slices'Length loop
         declare
            Ending : constant Natural := (if I = Slices'Length then Rows else Bounds (I + 1));
            Part   : MPEG4_Bits.Bit_Source := S;
            Report : Fault_Report;
         begin
            if Ending <= Bounds (I) then
               Valid := False;
               exit;
            end if;
            if I > 0 then
               declare
                  Item : Unit renames Slices (Slices'First + I - 1);
                  Same : Frame_Header;
               begin
                  Part := (Data => Data, First => Item.First, Last => Item.Last, others => <>);
                  MPEG4_Bits.Skip (Part, 9);
                  if MPEG4_Bits.Flag (Part) then
                     --  The picture header again.
                     if F.Second then
                        Read_Field
                          (Part, F.Stream, F.Coding.Kind, F.Pool.Columns, Rows, F.Coding, F.Planes, Report);
                     else
                        Read_Picture
                          (Part, F.Stream, F.Pool.Columns, Frame_Rows (F.Pool), Same, F.Coding, F.Planes, Report);
                        if Report.Fault = MPEG4_Headers.None and then F.Into.Field then
                           Read_Field
                             (Part, F.Stream, F.Coding.Kind, F.Pool.Columns, Rows, F.Coding, F.Planes, Report);
                        end if;
                     end if;
                     if Report.Fault /= MPEG4_Headers.None then
                        Valid := False;
                        exit;
                     end if;
                  end if;
               end;
            end if;
            VC1_Macroblocks.Start_Slice (F, I + 1, Bounds (I));
            if F.Frame.Mode = Progressive or else Intra_Only then
               VC1_Progressive.Decode_Rows (Part, F, Bounds (I), Ending - 1, Valid);
            else
               VC1_Interlaced.Decode_Rows (Part, F, Bounds (I), Ending - 1, Valid);
            end if;
            Valid := Valid and then not Part.Overrun;
            exit when not Valid;
         end;
      end loop;
      if not Valid then
         Add (Env.Diagnostics, Codec_Bad_Bitstream, Detail => "VC-1: damaged macroblocks");
         Status := Malformed;
         return;
      end if;
      if F.Smoothing then
         Smooth_Overlaps (F.Pool, F.Into, F.Frame.Mode = Interlaced_Frame);
      end if;
      if F.Stream.Loop_Filter then
         if F.Frame.Mode = Interlaced_Frame then
            Filter_Interlaced (F.Pool, F.Into, F.Coding.Quantizer);
         elsif F.Frame.Mode = Interlaced_Fields and then F.Coding.Kind = Bidirectional then
            Filter_Changes (F.Pool, F.Into, F.Coding.Quantizer, False, All_Edges => True);
         elsif F.Coding.Kind = Predicted then
            Filter_Changes (F.Pool, F.Into, F.Coding.Quantizer, F.Stream.Profile /= Advanced);
         else
            Filter_All_Edges (F.Pool, F.Into, F.Coding.Quantizer);
         end if;
      end if;
   end Decode_Coding;

   --  The picture before stands for this one, too.
   procedure Repeat_Reference (Codec : in out VC1_Decoder) is
      Pool : Picture_Pool renames Codec.F.Pool.Pool;
      From : Picture renames Pool (Codec.Newer);
      Into : Picture renames Pool (Codec.F.Into.Target);
   begin
      for P in VC1_Pictures.Plane_Number loop
         Into.Planes (P).all := From.Planes (P).all;
      end loop;
      Into.Motions.all := [others => (Intra => False, others => <>)];
      Into.Mode := From.Mode;
      Into.Reduced := From.Reduced;
      Into.Mapped := From.Mapped;
      Into.Maps := From.Maps;
      Codec.Notes (Codec.F.Into.Target) := Codec.Notes (Codec.Newer);
      Codec.Notes (Codec.F.Into.Target).Key := False;
   end Repeat_Reference;

   --  Decode the frame that starts Units, which are its fields and slices.
   procedure Decode_Frame
     (Codec  : in out VC1_Decoder;
      Env    : in out Environment;
      Data   : Buffers.Byte_Array_Access;
      Units  : Unit_List;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      F        : VC1_Macroblocks.Picture_State renames Codec.F;
      Is_Main  : constant Boolean := F.Stream.Profile /= Advanced;
      Start    : constant Unit := Units (Units'First);
      S        : MPEG4_Bits.Bit_Source := (Data => Data, First => Start.First, Last => Start.Last, others => <>);
      Report   : Fault_Report;
      Disposed : Boolean;
      Middle   : Natural := 0;

      --  The header of the frame and, if it is coded as two fields, that of the first one.
      procedure Read_Headers is
      begin
         Read_Picture (S, F.Stream, F.Pool.Columns, Frame_Rows (F.Pool), F.Frame, F.Coding, F.Planes, Report);
         if Report.Fault = MPEG4_Headers.None and then F.Frame.Mode = Interlaced_Fields then
            Read_Field
              (S, F.Stream, F.Frame.Kind, F.Pool.Columns, F.Pool.Rows / 2, F.Coding, F.Planes, Report);
         end if;
         Report_Fault (Env, Report, Status);
      end Read_Headers;

      --  Change the references of a predicted field as its header says.
      procedure Fade_Fields is
      begin
         if F.Coding.Kind = Predicted then
            for Parity in 0 .. 1 loop
               Fade (F.Pool.Pool (if F.Second and then Parity /= F.Into.Parity then F.Into.Target else F.Before),
                     Parity, F.Coding.Fades (Parity));
            end loop;
         end if;
      end Fade_Fields;

      --  Decode both fields. The second one starts with unit number Middle.
      procedure Decode_Fields is
         Next : Unit renames Units (Middle);
         Late : MPEG4_Bits.Bit_Source := (Data => Data, First => Next.First, Last => Next.Last, others => <>);
      begin
         Fade_Fields;
         Decode_Coding (Codec, Env, S, Data, Units (Units'First + 1 .. Middle - 1), Status);
         if Status /= Ok then
            return;
         end if;
         F.Second := True;
         F.Into.Parity := 1 - F.Into.Parity;
         Read_Field
           (Late, F.Stream, F.Frame.Second_Kind, F.Pool.Columns, F.Into.Rows, F.Coding, F.Planes, Report);
         Report_Fault (Env, Report, Status);
         if Status = Ok then
            Fade_Fields;
            Decode_Coding (Codec, Env, Late, Data, Units (Middle + 1 .. Units'Last), Status);
         end if;
      end Decode_Fields;
   begin
      F.Second := False;
      if not Ready (F.Pool) or else Codec.F.Pool.Columns = 0 then
         Prepare (Codec, Env, False, False, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      if Is_Main and then Start.Last <= Start.First then
         F.Frame := (Kind => Skipped, others => <>);
      else
         Read_Headers;
         if Status /= Ok then
            return;
         end if;
      end if;
      if F.Frame.Mode = Interlaced_Fields and then F.Frame.Kind /= Skipped then
         for I in Units'First + 1 .. Units'Last loop
            if Units (I).Code = Field_Start then
               Middle := I;
               exit;
            end if;
         end loop;
         if Middle = 0 then
            Add (Env.Diagnostics, Codec_Bad_Bitstream, Detail => "VC-1: a frame without its second field");
            Status := Malformed;
            return;
         end if;
      end if;
      Disposed := F.Frame.Kind in Bidirectional | Intra_Bidirectional;
      if Is_Main then
         case F.Frame.Kind is
            when Intra | Intra_Bidirectional => Codec.Rounding := True;
            when Predicted                   => Codec.Rounding := not Codec.Rounding;
            when Bidirectional | Skipped     => null;
         end case;
         F.Frame.Rounding := Codec.Rounding;
      end if;

      if Disposed then
         if not Codec.Has_Newer
           or else ((F.Frame.Kind = Bidirectional
                     or else (F.Frame.Mode = Interlaced_Fields and then F.Frame.Second_Kind = Bidirectional))
                    and then not Codec.Has_Older)
         then
            --  After a seek the first B pictures refer to a picture before it.
            if Codec.By_Order then
               Drop_Time (Codec);
            elsif Codec.Time_Count > 0 then
               Remove (Codec, Codec.Time_Count);
            end if;
            Status := Ok;
            return;
         end if;
      else
         Show_Waiting (Codec, Env, Sink, Status);
         if Status /= Ok then
            return;
         end if;
         if F.Frame.Kind = Intra then
            declare
               Columns : constant Positive := F.Pool.Columns;
               Rows    : constant Positive := F.Pool.Rows;
               Header  : constant Coding_Header := F.Coding;
            begin
               Prepare (Codec, Env, Header.Resolution in 1 | 3, Header.Resolution in 2 | 3, Status);
               if Status /= Ok then
                  return;
               end if;
               --  Flags of the header were read for the size before; simple and main profile have none here.
               if F.Pool.Columns /= Columns or else F.Pool.Rows /= Rows then
                  S := (Data => Data, First => Start.First, Last => Start.Last, others => <>);
                  Read_Headers;
                  if Status /= Ok then
                     return;
                  end if;
                  F.Frame.Rounding := (if Is_Main then Codec.Rounding else F.Frame.Rounding);
               end if;
            end;
         elsif not Codec.Has_Newer then
            Add (Env.Diagnostics, Codec_Missing_Reference,
                 Detail => "VC-1: a predicted picture needs a preceding intra picture");
            Status := Malformed;
            return;
         end if;
      end if;

      F.Into := (Target => Free_Slot (Codec, Keep_Older => Disposed), Rows => F.Pool.Rows, others => <>);
      if F.Stream.Profile = Advanced and then F.Frame.Mode /= Interlaced_Fields then
         --  Only fields need an even number of rows.
         F.Into.Rows := Frame_Rows (F.Pool);
      elsif F.Frame.Mode = Interlaced_Fields then
         F.Into.Rows := F.Pool.Rows / 2;
         F.Into.Field := True;
         F.Into.Parity := (if F.Frame.Top_First then 0 else 1);
      end if;
      if F.Frame.Kind = Skipped then
         Repeat_Reference (Codec);
         Accept_Reference (Codec);
         return;
      end if;
      if Disposed then
         F.Before := (if Codec.Has_Older then Codec.Older else Codec.Newer);
         F.After := Codec.Newer;
         Match_Range (F.Pool.Pool (F.After), F.Frame.Reduced_Range);
         declare
            Whole : constant Natural := F.Pool.Pool (F.After).Distance;
            Near  : constant Natural := VC1_Macroblocks.Factor_Of (F) * Whole / 256;
         begin
            F.Ahead := Integer'Min (3, Near);
            F.Behind := Integer'Min (3, Integer'Max (0, Whole - Near - 1));
         end;
      elsif Codec.Has_Newer then
         F.Before := Codec.Newer;
         F.After := Codec.Newer;
         F.Ahead := Integer'Min (3, F.Frame.Distance);
      else
         --  Only the second field of the first frame can refer to it.
         F.Before := F.Into.Target;
         F.After := F.Into.Target;
         F.Ahead := Integer'Min (3, F.Frame.Distance);
         for P in VC1_Pictures.Plane_Number loop
            F.Pool.Pool (F.Before).Planes (P).all := [others => (if P = 1 then 0 else 128)];
         end loop;
      end if;
      if F.Frame.Mode /= Interlaced_Fields and then F.Frame.Kind in Predicted | Bidirectional then
         Match_Range (F.Pool.Pool (F.Before), F.Frame.Reduced_Range);
         if F.Frame.Kind = Predicted then
            for Parity in 0 .. 1 loop
               Fade (F.Pool.Pool (F.Before), Parity, F.Coding.Fades (0));
            end loop;
         end if;
      end if;
      declare
         P : Picture renames F.Pool.Pool (F.Into.Target);
         N : Picture_Notes renames Codec.Notes (F.Into.Target);
      begin
         P.Mode := F.Frame.Mode;
         P.Reduced := F.Frame.Reduced_Range;
         P.Mapped := False;
         P.Maps := Same_Maps;
         P.Distance := F.Frame.Distance;
         P.Motions.all := [others => <>];
         if F.Frame.Kind = Intra then
            N.Half_Width := F.Coding.Resolution in 1 | 3;
            N.Half_Height := F.Coding.Resolution in 2 | 3;
         else
            N.Half_Width := Codec.Notes (Codec.Newer).Half_Width;
            N.Half_Height := Codec.Notes (Codec.Newer).Half_Height;
         end if;
         N.Key := F.Frame.Kind = Intra;
         N.Interlaced := F.Frame.Mode /= Progressive;
         N.Top_First := F.Frame.Top_First;
         N.Reduced := F.Frame.Reduced_Range;
         N.Luma_Range := F.Stream.Luma_Range;
         N.Chroma_Range := F.Stream.Chroma_Range;
      end;
      if F.Frame.Mode = Interlaced_Fields then
         Decode_Fields;
      else
         Decode_Coding (Codec, Env, S, Data, Units (Units'First + 1 .. Units'Last), Status);
      end if;
      if Status /= Ok then
         if not Disposed then
            Codec.Has_Older := False;
            Codec.Has_Newer := False;
         end if;
         return;
      end if;
      if Disposed then
         Show (Codec, Env, F.Into.Target, Sink, Status);
      else
         Accept_Reference (Codec);
         if Is_Main and then F.Stream.Bidirectional = 0 then
            Show_Waiting (Codec, Env, Sink, Status);
         end if;
      end if;
   end Decode_Frame;

   ---------------------------------------------------------------------------------------------------------------
   --  Start codes.

   --  Divide From (First .. Last) into units, without the bytes that keep start codes apart, in Into, which has the
   --  same bounds. Bare says that a frame without a start code may come first.
   procedure Divide
     (From        : Videolib.Byte_Array;
      First, Last : Byte_Offset;
      Into        : in out Videolib.Byte_Array;
      Bare        : Boolean;
      Units       : out Unit_List;
      Count       : out Natural)
   is
      Place : Byte_Offset := First;
      To    : Byte_Offset := Into'First;
      Zeros : Natural := 0;
   begin
      Count := 0;
      Units := [others => <>];
      if Bare and then not (Last - First >= 3 and then From (First) = 0 and then From (First + 1) = 0
                            and then From (First + 2) = 1)
      then
         Count := 1;
         Units (1) := (Code => Frame_Start, First => To, Last => To - 1);
      end if;
      while Place <= Last loop
         if Zeros >= 2 and then From (Place) = 1 and then Place < Last then
            if Count > 0 then
               --  The zeros belong to the start code.
               To := Byte_Offset'Max (Units (Count).First, To - 2);
               Units (Count).Last := To - 1;
            end if;
            exit when Count = Units'Last;
            Count := Count + 1;
            Units (Count) := (Code => Unsigned_8 (From (Place + 1)), First => To, Last => To - 1);
            Place := Place + 2;
            Zeros := 0;
         else
            if Zeros >= 2 and then From (Place) = 3 and then Place < Last and then From (Place + 1) <= 3 then
               Zeros := 0;
            else
               if Count > 0 then
                  Into (To) := From (Place);
                  To := To + 1;
                  Units (Count).Last := To - 1;
               end if;
               Zeros := (if From (Place) = 0 then Zeros + 1 else 0);
            end if;
            Place := Place + 1;
         end if;
      end loop;
   end Divide;

   procedure Take_Colour (Codec : in out VC1_Decoder) is
      use Videolib.Colour;
      Stream : Sequence renames Codec.F.Stream;
   begin
      Codec.Colour := (others => <>);
      if Stream.Has_Colour then
         Codec.Colour.Primaries := Primaries_From_Code (Stream.Primaries);
         Codec.Colour.Transfer := Transfer_From_Code (Stream.Transfer);
         Codec.Colour.Matrix := Matrix_From_Code (Stream.Matrix);
         if Codec.Colour.Primaries /= Unknown_Primaries then
            Codec.Colour.Primaries_Source := From_Codec;
         end if;
         if Codec.Colour.Transfer /= Unknown_Transfer then
            Codec.Colour.Transfer_Source := From_Codec;
         end if;
         if Codec.Colour.Matrix /= Unknown_Matrix then
            Codec.Colour.Matrix_Source := From_Codec;
         end if;
      end if;
   end Take_Colour;

   --  Read headers and, unless Sink is null, the frame in the bytes Data (First .. Last).
   procedure Read_Units
     (Codec       : in out VC1_Decoder;
      Env         : in out Environment;
      Data        : Buffers.Byte_Array_Access;
      First, Last : Byte_Offset;
      Sink        : access Frame_Sink'Class;
      Status      : out Status_Code)
   is
      Storage  : Buffers.Shared_Buffer;
      Units    : Unit_List (1 .. Max_Units);
      Count    : Natural;
      Index    : Positive := 1;
      Ending   : Natural;
      Any      : Boolean := False;
      Report   : Fault_Report;
   begin
      Buffers.Allocate (Storage, Env.Account, Byte_Count (Last - First + 1), Status);
      if Status /= Ok then
         return;
      end if;
      Divide (Data.all, First, Last, Storage.Data.all, Sink /= null, Units, Count);
      while Index <= Count and then Status = Ok loop
         declare
            U : Unit renames Units (Index);
            S : MPEG4_Bits.Bit_Source :=
              (Data => Storage.Data, First => U.First, Last => U.Last, others => <>);
         begin
            case U.Code is
               when Sequence_Start =>
                  declare
                     Next : Sequence;
                  begin
                     Read_Sequence (S, Next, Report);
                     Report_Fault (Env, Report, Status);
                     if Status = Ok then
                        --  An entry point header must follow; until then the one before holds.
                        if Codec.F.Stream.Known and then Codec.F.Stream.Entry_Known
                          and then Index = Count
                        then
                           null;
                        else
                           Codec.F.Stream := Next;
                           Take_Colour (Codec);
                        end if;
                     end if;
                  end;
               when Entry_Start =>
                  if Codec.F.Stream.Known then
                     Read_Entry (S, Codec.F.Stream, Report);
                     Report_Fault (Env, Report, Status);
                  end if;
               when Frame_Start =>
                  Ending := Index;
                  while Ending < Count and then Units (Ending + 1).Code in Field_Start | Slice_Start | 16#1B# .. 16#1D#
                  loop
                     Ending := Ending + 1;
                  end loop;
                  if Sink /= null then
                     if Any or else not Codec.F.Stream.Entry_Known then
                        Add (Env.Diagnostics, Codec_Bad_Bitstream,
                             Detail => (if Any then "VC-1: two frames in one packet"
                                        else "VC-1: a frame without a sequence header"));
                        Status := Malformed;
                     else
                        Any := True;
                        Decode_Frame (Codec, Env, Storage.Data, Units (Index .. Ending), Sink.all, Status);
                     end if;
                  end if;
                  Index := Ending;
               when End_Of_Sequence =>
                  null;
               when others =>
                  null;
            end case;
         end;
         Index := Index + 1;
      end loop;
      if Sink /= null and then not Any and then Status = Ok and then Codec.Time_Count > 0 then
         Remove (Codec, Codec.Time_Count);
      end if;
   end Read_Units;

   ---------------------------------------------------------------------------------------------------------------

   overriding procedure Configure
     (Codec  : in out VC1_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      Total   : constant Natural := Natural (Track.Codec_Private.Length);
      Skipped : Natural := 0;
      Storage : Buffers.Shared_Buffer;
      Report  : Fault_Report;

      function Byte (Index : Natural) return Natural is (Natural (Videolib.Byte'(Track.Codec_Private.Element (Index))));
   begin
      if Track.Codec /= Videolib.VC1 then
         Status := Invalid_Argument;
         return;
      end if;
      Release_Storage (Codec);
      Codec.Track := Track;
      Codec.Account := Env.Account;
      Codec.Colour := (others => <>);
      Codec.F.Stream := (others => <>);
      Reset (Codec, Env);
      Status := Ok;
      --  Matroska stores the whole Windows bitmap header.
      if Total >= 40 and then Byte (1) = 0 and then Byte (2) = 0 and then Byte (3) = 0 and then Byte (0) >= 40 then
         Skipped := 40;
      end if;
      if Total - Skipped < 4 then
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, Byte_Count (Total - Skipped), Status);
      if Status /= Ok then
         return;
      end if;
      for I in Skipped .. Total - 1 loop
         Storage.Data (Byte_Offset (I - Skipped + 1)) := Track.Codec_Private.Element (I);
      end loop;
      if Byte (Skipped) / 64 /= 3
        and then not (for some I in Skipped .. Integer'Min (Total - 4, Skipped + 64) =>
                        Byte (I) = 0 and then Byte (I + 1) = 0 and then Byte (I + 2) = 1
                        and then Byte (I + 3) = Sequence_Start)
      then
         declare
            S : MPEG4_Bits.Bit_Source := (Data => Storage.Data, First => 1, Last => 4, others => <>);
         begin
            Read_Structure (S, Codec.F.Stream, Report);
            Report_Fault (Env, Report, Status);
         end;
      else
         Read_Units (Codec, Env, Storage.Data, 1, Byte_Offset (Total - Skipped), null, Status);
      end if;
   end Configure;

   overriding procedure Decode
     (Codec  : in out VC1_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Payload     : Buffers.Shared_Buffer;
      First, Last : Byte_Offset;
   begin
      Packet_Bridge.Storage_Of (Item, Payload, First, Last);
      Note_Time (Codec, Videolib.Packets.Info (Item));
      if Buffers.Is_Null (Payload) then
         Remove (Codec, Codec.Time_Count);
         Status := Ok;
      elsif Codec.F.Stream.Known and then Codec.F.Stream.Profile /= Advanced
        and then not (Last - First >= 3 and then Payload.Data (First) = 0 and then Payload.Data (First + 1) = 0
                      and then Payload.Data (First + 2) = 1)
      then
         --  MPEG systems have start codes in all profiles.
         Decode_Frame (Codec, Env, Payload.Data, [(Code => Frame_Start, First => First, Last => Last)], Sink, Status);
      else
         Read_Units (Codec, Env, Payload.Data, First, Last, Sink'Access, Status);
      end if;
   end Decode;

   overriding procedure Flush
     (Codec  : in out VC1_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Show_Waiting (Codec, Env, Sink, Status);
   end Flush;

   overriding procedure Reset (Codec : in out VC1_Decoder; Env : in out Environment) is
      pragma Unreferenced (Env);
   begin
      Codec.Has_Older := False;
      Codec.Has_Newer := False;
      Codec.Waiting := False;
      Codec.Time_Count := 0;
      Codec.Shown := (others => <>);
      Codec.Rounding := False;
   end Reset;

   overriding procedure Close (Codec : in out VC1_Decoder) is
   begin
      Release_Storage (Codec);
   end Close;

end Videolib.Internal.Codecs.VC1;
