with Interfaces;
with Videolib.Pixel_Formats;
with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Headers;
with Videolib.Internal.Codecs.MPEG4_Samples;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;
with Videolib.Internal.Row_Copies;

package body Videolib.Internal.Codecs.MPEG2 is

   use Interfaces;
   use MPEG2_Headers;
   use MPEG2_Pictures;
   use MPEG4_Headers;
   use Videolib.Diagnostics;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element_Array;
   use type Buffers.Byte_Array_Access;
   use type Worker_Pools.Pool_Access;

   procedure Copy_Row is new Videolib.Internal.Row_Copies (Natural, Unsigned_8, MPEG4_Samples.Pixel_Array);

   --  Start codes (Table 6-1).
   Picture_Start        : constant := 16#00#;
   subtype Slice_Start is Natural range 16#01# .. 16#AF#;
   Sequence_Start       : constant := 16#B3#;
   Extension_Start      : constant := 16#B5#;
   Group_Start          : constant := 16#B8#;

   procedure Forget (Codec : in out MPEG2_Decoder) is
   begin
      Codec.Has_Older := False;
      Codec.Has_Newer := False;
      Codec.Waiting := False;
      Codec.Half_Done := False;
      Codec.Has_Header := False;
      Codec.Usable := False;
   end Forget;

   procedure Release_Storage (Codec : in out MPEG2_Decoder) is
   begin
      Release (Codec.Pool, Codec.Account);
      Forget (Codec);
   end Release_Storage;

   procedure Fail
     (Codec  : in out MPEG2_Decoder;
      Env    : in out Environment;
      Code   : Diagnostic_Code;
      Detail : String;
      Result : Status_Code;
      Status : out Status_Code) is
   begin
      Add (Env.Diagnostics, Code,
           Detail => (if Codec.Track.Codec = Videolib.MPEG1_Video then "MPEG-1: " else "MPEG-2: ") & Detail);
      Status := Result;
   end Fail;

   ---------------------------------------------------------------------------------------------------------------
   --  Times.

   --  Compare entries: unknown times are taken in the order they came.
   function Before (Left, Right : Time_Entry) return Boolean is
     (Left.Time.Known and then Right.Time.Known and then Left.Time.Value < Right.Time.Value);

   procedure Remove (Codec : in out MPEG2_Decoder; Index : Positive) is
   begin
      Codec.Times (Index .. Codec.Time_Count - 1) := Codec.Times (Index + 1 .. Codec.Time_Count);
      Codec.Time_Count := Codec.Time_Count - 1;
   end Remove;

   --  Take the earliest time. Where there is none, it is one duration after the last one shown.
   procedure Take_Time (Codec : in out MPEG2_Decoder; Item : out Time_Entry) is
      First : Positive := 1;
   begin
      Item := (others => <>);
      if Codec.Time_Count > 0 then
         for I in 2 .. Codec.Time_Count loop
            if Before (Codec.Times (I), Codec.Times (First)) then
               First := I;
            end if;
         end loop;
         Item := Codec.Times (First);
         Remove (Codec, First);
      end if;
      if not Item.Time.Known and then Codec.Shown.Time.Known and then Codec.Shown.Duration.Known
        and then Codec.Shown.Time.Value <= Tick'Last - Codec.Shown.Duration.Value
      then
         Item.Time := (Known => True, Value => Codec.Shown.Time.Value + Codec.Shown.Duration.Value);
      end if;
   end Take_Time;

   procedure Drop_Time (Codec : in out MPEG2_Decoder) is
      Ignored : Time_Entry;
   begin
      Take_Time (Codec, Ignored);
   end Drop_Time;

   procedure Note_Time (Codec : in out MPEG2_Decoder; Item : Time_Entry) is
   begin
      if Codec.Time_Count = Max_Times then
         Drop_Time (Codec);
      end if;
      Codec.Time_Count := Codec.Time_Count + 1;
      Codec.Times (Codec.Time_Count) := Item;
   end Note_Time;

   --  How long a frame is shown by the stream's own account, in the time base of the packets.
   function Own_Duration (Codec : MPEG2_Decoder; Notes : Frame_Notes) return Videolib.Timestamps.Timestamp is
      Above, Below : Long_Float;
   begin
      if Notes.Rate_Numerator = 0 then
         return Videolib.Timestamps.Unknown;
      end if;
      Above := Long_Float (Notes.Fields * Notes.Rate_Denominator) * Long_Float (Codec.Time_Base.Denominator);
      Below := 2.0 * Long_Float (Notes.Rate_Numerator) * Long_Float (Codec.Time_Base.Numerator);
      return (if Above / Below > 2.0 ** 52 then Videolib.Timestamps.Unknown
              else (Known => True, Value => Tick (Above / Below)));
   end Own_Duration;

   ---------------------------------------------------------------------------------------------------------------
   --  Output.

   --  Show a frame at the earliest time not yet accounted for.
   procedure Show
     (Codec  : in out MPEG2_Decoder;
      Env    : in out Environment;
      Source : Slot;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      use Videolib.Pixel_Formats;
      Pool    : Store renames Codec.Pool;
      Notes   : Frame_Notes renames Codec.Notes (Source);
      V       : Videolib.Tracks.Video_Description renames Codec.Track.Video;
      Output  : Frame_Layout;
      Storage : Buffers.Shared_Buffer;
      Info    : Videolib.Frames.Frame_Info;
      Time    : Time_Entry;
   begin
      Take_Time (Codec, Time);
      Compute_Layout
        ((if Pool.Half_Chroma then YUV422_8 else YUV420_8), Pool.Width, Pool.Height, 8, 16, Output, Status);
      if Status /= Ok then
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, Output.Total_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      for P in MPEG2_Pictures.Plane_Number loop
         declare
            O    : constant Plane_Layout := Output.Planes (Videolib.Pixel_Formats.Plane_Number (P));
            Side : constant Positive := (if P = 1 then 16 else 8) * Pool.Columns;
         begin
            for Row in 0 .. O.Height - 1 loop
               declare
                  To   : constant Byte_Offset := 1 + Byte_Offset (O.Offset + Byte_Count (Row) * O.Stride);
                  From : constant Natural := Row * Side;
               begin
                  Copy_Row (Pool.Pool (Source) (P) (From .. From + O.Width - 1),
                            Storage.Data (To .. To + Byte_Offset (O.Width) - 1));
               end;
            end loop;
         end;
      end loop;
      if not Time.Duration.Known then
         Time.Duration := Own_Duration (Codec, Notes);
      end if;
      Codec.Shown := Time;
      Info.Layout := Output;
      Info.Visible_Width := Pool.Width;
      Info.Visible_Height := Pool.Height;
      if V.Aspect_Known then
         Info.Aspect_Known := True;
         Info.Sample_Aspect := V.Sample_Aspect;
      elsif Notes.Aspect_Width > 0 and then Notes.Aspect_Height > 0 then
         Info.Aspect_Known := True;
         Info.Sample_Aspect := (Positive_64 (Notes.Aspect_Width), Positive_64 (Notes.Aspect_Height));
      end if;
      Info.Display := V.Display;
      Info.Colour := Videolib.Colour.Merge (Notes.Colour, V.Colour, Env.Diagnostics);
      Info.PTS := Time.Time;
      Info.Duration := Time.Duration;
      Info.Time_Base := Codec.Time_Base;
      Info.Keyframe := Notes.Key;
      Info.Interlaced := Notes.Interlaced;
      Info.Top_First := Notes.Top_First;
      Sink.Emit (Frame_Bridge.Make (Info, Storage));
   end Show;

   procedure Show_Waiting
     (Codec  : in out MPEG2_Decoder;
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
   --  Frames.

   --  The frame in Setup.Target is decoded.
   procedure Finish_Frame
     (Codec  : in out MPEG2_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Status := Ok;
      if Codec.Setup.Header.Kind = Bidirectional then
         Show (Codec, Env, Codec.Setup.Target, Sink, Status);
      else
         Codec.Older := Codec.Newer;
         Codec.Has_Older := Codec.Has_Newer;
         Codec.Newer := Codec.Setup.Target;
         Codec.Has_Newer := True;
         Codec.Waiting := True;
         if Codec.At_Once then
            Show_Waiting (Codec, Env, Sink, Status);
         end if;
      end if;
   end Finish_Frame;

   --  The second field of a frame did not come: the first one stands for it.
   procedure Finish_Half
     (Codec  : in out MPEG2_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Status := Ok;
      if Codec.Half_Done then
         Codec.Half_Done := False;
         if Codec.Half_Usable then
            Fill_Field (Codec.Pool, Codec.Setup.Target,
                        (if Codec.First_Field.Structure = Top_Field then 0 else 1));
            Finish_Frame (Codec, Env, Sink, Status);
         end if;
      end if;
   end Finish_Half;

   procedure Prepare (Codec : in out MPEG2_Decoder; Env : in out Environment; Status : out Status_Code) is
      S     : Sequence renames Codec.Current;
      Rows  : constant Natural := (if S.Progressive then (S.Height + 15) / 16 else 2 * ((S.Height + 31) / 32));
      Count : constant Natural_64 := Natural_64 ((S.Width + 15) / 16) * Natural_64 (Rows);
   begin
      Status := Ok;
      if S.Width > Env.Bounds.Max_Side or else S.Height > Env.Bounds.Max_Side
        or else Positive_64 (S.Width) * Positive_64 (S.Height) > Env.Bounds.Max_Frame_Pixels
      then
         Fail (Codec, Env, Codec_Bad_Bitstream, "picture larger than the limits allow", Over_Limit, Status);
         return;
      end if;
      if Ready (Codec.Pool) then
         Add (Env.Diagnostics, Codec_Dimension_Change, Warning, "MPEG video: the picture format changes");
      end if;
      Release (Codec.Pool, Codec.Account);
      Codec.Has_Older := False;
      Codec.Has_Newer := False;
      Work_Budget.Charge (Env.Work, Count * 256, Status);
      if Status = Ok then
         Allocate (Codec.Pool, Codec.Account, S.Width, S.Height, S.Progressive, S.Half_Chroma, Status);
      end if;
   end Prepare;

   --  Whether the storage is for pictures of the current sequence.
   function Fits (Codec : MPEG2_Decoder) return Boolean is
     (Ready (Codec.Pool) and then Codec.Pool.Width = Codec.Current.Width
      and then Codec.Pool.Height = Codec.Current.Height and then Codec.Pool.Half_Chroma = Codec.Current.Half_Chroma
      and then Codec.Pool.Rows =
        (if Codec.Current.Progressive then (Codec.Current.Height + 15) / 16
         else 2 * ((Codec.Current.Height + 31) / 32)));

   function Notes_Of (Codec : MPEG2_Decoder) return Frame_Notes is
      use Videolib.Colour;
   begin
      return N : Frame_Notes do
         N.Key := Codec.Header.Kind in Intra | DC_Only;
         N.Interlaced := not Codec.Current.Progressive and then not Codec.Header.Progressive;
         --  Of a frame coded as two fields this is called for the first.
         N.Top_First :=
           (if Codec.Header.Structure = Whole_Frame then Codec.Header.Top_First or else not Codec.Header.Extended
            else Codec.Header.Structure = Top_Field);
         Sample_Aspect (Codec.Current, N.Aspect_Width, N.Aspect_Height);
         N.Fields := Shown_Fields (Codec.Current, Codec.Header);
         N.Rate_Numerator := Codec.Current.Rate_Numerator;
         N.Rate_Denominator := Codec.Current.Rate_Denominator;
         N.Colour := Codec.Current.Colour;
         if not Codec.Current.Half_Chroma then
            N.Colour.Location := (if Codec.Current.Extended then Left_Location else Center_Location);
            N.Colour.Location_Source := From_Codec;
         end if;
      end return;
   end Notes_Of;

   --  Begin the coded picture of Codec.Header: a frame, or one of its fields.
   procedure Start_Picture
     (Codec  : in out MPEG2_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Frames : in out Natural;
      Status : out Status_Code)
   is
      Header : Picture_Header renames Codec.Header;
      Second : constant Boolean :=
        Codec.Half_Done and then Header.Structure /= Whole_Frame
        and then Header.Structure /= Codec.First_Field.Structure
        and then (Header.Kind = Codec.First_Field.Kind
                  or else (Codec.First_Field.Kind = Intra and then Header.Kind = Predicted));
      Setup  : Picture_Setup renames Codec.Setup;
      Target : Slot := 0;

      --  Predictions from both fields of a frame.
      procedure Set_Source (D : Direction; Frame : Slot; Known : Boolean) is
      begin
         for F in Parity loop
            Setup.Sources (D, F) := (Known, Frame);
         end loop;
      end Set_Source;
   begin
      Status := Ok;
      Codec.Has_Header := False;
      Codec.Usable := False;
      if not Codec.Current.Known then
         Fail (Codec, Env, Codec_Bad_Configuration, "a picture without a sequence header", Malformed, Status);
         return;
      elsif Codec.Current.Extended /= Header.Extended then
         Fail (Codec, Env, Codec_Bad_Bitstream, "a picture without its coding extension", Malformed, Status);
         return;
      elsif Codec.Current.Progressive and then Header.Structure /= Whole_Frame then
         Fail (Codec, Env, Codec_Bad_Bitstream, "a field in a progressive sequence", Malformed, Status);
         return;
      end if;

      if Second then
         Codec.Half_Done := False;
         if not Codec.Half_Usable then
            return;
         end if;
         Target := Setup.Target;
      else
         Finish_Half (Codec, Env, Sink, Status);
         if Status /= Ok then
            return;
         end if;
         Frames := Frames + 1;
         if Frames > Max_Frames then
            Fail (Codec, Env, Codec_Bad_Bitstream, "too many pictures at once", Malformed, Status);
            return;
         elsif Frames > 1 then
            Note_Time (Codec, (others => <>));
         end if;
         if Header.Structure /= Whole_Frame then
            Codec.Half_Done := True;
            Codec.Half_Usable := False;
            Codec.First_Field := Header;
         end if;

         if Header.Kind = Bidirectional then
            Codec.At_Once := False;
            Codec.Has_B := True;
            if not Codec.Has_Newer or else (not Codec.Has_Older and then not Codec.Closed) or else not Fits (Codec) then
               --  After a seek the first B pictures refer to a picture before it.
               Drop_Time (Codec);
               return;
            end if;
         else
            Show_Waiting (Codec, Env, Sink, Status);
            if Status /= Ok then
               return;
            end if;
            if not Fits (Codec) and then Header.Kind /= Predicted then
               Prepare (Codec, Env, Status);
               if Status /= Ok then
                  Codec.Half_Done := False;
                  return;
               end if;
            elsif Header.Kind = Predicted and then (not Codec.Has_Newer or else not Fits (Codec)) then
               Codec.Half_Done := False;
               Fail (Codec, Env, Codec_Missing_Reference, "a predicted picture needs a preceding intra picture",
                     Malformed, Status);
               return;
            end if;
         end if;
         for S in Slot loop
            if S /= Codec.Newer and then (S /= Codec.Older or else Header.Kind /= Bidirectional) then
               Target := S;
            end if;
         end loop;
         Codec.Half_Usable := True;
         Codec.Notes (Target) := Notes_Of (Codec);
      end if;

      Setup := (Header   => Header,
                Matrices => Codec.Current.Matrices,
                Target   => Target,
                Tall     => Codec.Current.Height > 2_800,
                others   => <>);
      case Header.Kind is
         when Intra | DC_Only => null;
         when Predicted       =>
            Set_Source (0, Codec.Newer, Codec.Has_Newer);
            if Second then
               --  The field just decoded is the nearest of its parity.
               Setup.Sources (0, (if Header.Structure = Bottom_Field then 0 else 1)) := (True, Target);
            end if;
         when Bidirectional   =>
            Set_Source (0, Codec.Older, Codec.Has_Older);
            Set_Source (1, Codec.Newer, True);
      end case;
      Start (Codec.Pool);
      Codec.Usable := True;
      Work_Budget.Charge
        (Env.Work, Natural_64 (Codec.Pool.Columns) * Natural_64 (Coded_Rows (Codec.Pool, Setup)) * 384, Status);
   end Start_Picture;

   ---------------------------------------------------------------------------------------------------------------
   --  Units.

   --  The first of three bytes 0, 0, 1 within First .. Last, or Last + 1. A fourth byte follows them.
   function Next_Start (Data : Buffers.Byte_Array_Access; First, Last : Byte_Offset) return Byte_Offset is
      Place : Byte_Offset := First + 2;
   begin
      while Place < Last loop
         if Data (Place) > 1 then
            Place := Place + 3;
         elsif Data (Place) = 0 then
            Place := Place + 1;
         elsif Data (Place - 1) = 0 and then Data (Place - 2) = 0 then
            return Place - 2;
         else
            Place := Place + 3;
         end if;
      end loop;
      return Last + 1;
   end Next_Start;

   --  The bytes of the slices that start in one row; First is 0 if there are none.
   type Span is record
      First, Last : Byte_Offset := 0;
      Valid       : Boolean := True;
   end record;
   type Span_List is array (Natural range <>) of Span;

   --  Decode the slices within Data (First .. Last), which starts with one, one after another.
   procedure Decode_Slices (Codec : in out MPEG2_Decoder; Data : Buffers.Byte_Array_Access; Part : in out Span) is
      Place : Byte_Offset := Part.First;
      Next  : Byte_Offset;
   begin
      while Place <= Part.Last and then Part.Valid loop
         Next := Next_Start (Data, Place + 4, Part.Last);
         declare
            S : MPEG4_Bits.Bit_Source := (Data => Data, First => Place + 4, Last => Next - 1, others => <>);
         begin
            Decode_Slice (S, Codec.Pool, Codec.Setup, Natural (Data (Place + 3)), Part.Valid);
         end;
         Place := Next;
      end loop;
   end Decode_Slices;

   --  Decode the coded picture whose slices are Data (First .. Last).
   procedure Decode_Picture
     (Codec       : in out MPEG2_Decoder;
      Env         : in out Environment;
      Data        : Buffers.Byte_Array_Access;
      First, Last : Byte_Offset;
      Sink        : in out Frame_Sink'Class;
      Status      : out Status_Code)
   is
      Rows  : Span_List (0 .. Coded_Rows (Codec.Pool, Codec.Setup) - 1);
      Valid : Boolean := True;
   begin
      Status := Ok;
      Codec.Usable := False;
      if Env.Pool = null or else not Codec.Setup.Header.Extended then
         declare
            Whole : Span := (First, Last, True);
         begin
            Decode_Slices (Codec, Data, Whole);
            Valid := Whole.Valid;
         end;
      else
         declare
            type Row_Job is new Worker_Pools.Job with null record;

            overriding procedure Run (Item : in out Row_Job; Part : Natural);

            overriding procedure Run (Item : in out Row_Job; Part : Natural) is
               pragma Unreferenced (Item);
            begin
               if Rows (Part).First > 0 then
                  Decode_Slices (Codec, Data, Rows (Part));
               end if;
            end Run;

            Job   : aliased Row_Job;
            Place : Byte_Offset := First;
            Next  : Byte_Offset;
            Row   : Natural;
            Prior : Integer := -1;
         begin
            while Place <= Last and then Valid loop
               Next := Next_Start (Data, Place + 4, Last);
               Row := Row_Of ((Data => Data, First => Place + 4, Last => Next - 1, others => <>), Codec.Setup,
                              Natural (Data (Place + 3)));
               if Row = Prior then
                  Rows (Row).Last := Next - 1;
               elsif Row not in Rows'Range or else Rows (Row).First > 0 then
                  Valid := False;
               else
                  Rows (Row) := (Place, Next - 1, True);
                  Prior := Row;
               end if;
               Place := Next;
            end loop;
            if Valid then
               Worker_Pools.Execute (Env.Pool.all, Job, Rows'Length);
               Valid := (for all R of Rows => R.Valid);
            end if;
         end;
      end if;
      if not Valid or else not Complete (Codec.Pool, Codec.Setup) then
         --  Decoding resumes at the next intra picture.
         Forget (Codec);
         Fail (Codec, Env, Codec_Bad_Bitstream,
               (if Valid then "macroblocks are missing" else "damaged macroblock data"), Malformed, Status);
      elsif not Codec.Half_Done then
         Finish_Frame (Codec, Env, Sink, Status);
      end if;
   end Decode_Picture;

   --  Read the units of Data (First .. Last). Sink is null for a track's configuration.
   procedure Read_Units
     (Codec       : in out MPEG2_Decoder;
      Env         : in out Environment;
      Data        : Buffers.Byte_Array_Access;
      First, Last : Byte_Offset;
      Sink        : access Frame_Sink'Class;
      Status      : out Status_Code)
   is
      Place  : Byte_Offset := Next_Start (Data, First, Last);
      Next   : Byte_Offset;
      Frames : Natural := 0;
      --  Extensions belong to the picture header before them.
      After_Picture : Boolean := False;

      procedure Judge (Report : MPEG2_Headers.Fault_Report) is
      begin
         case Report.Fault is
            when None          => null;
            when Damaged       =>
               Fail (Codec, Env, Codec_Bad_Bitstream, Report.Reason, Malformed, Status);
            when Not_Supported =>
               Fail (Codec, Env, Codec_Unsupported_Tool, Report.Reason, Unsupported_Feature, Status);
         end case;
      end Judge;
   begin
      Status := Ok;
      while Place <= Last and then Status = Ok loop
         declare
            Code   : constant Natural := Natural (Data (Place + 3));
            S      : MPEG4_Bits.Bit_Source;
            Report : MPEG2_Headers.Fault_Report;
         begin
            Next := Next_Start (Data, Place + 4, Last);
            if Code in Slice_Start then
               --  All slices up to another unit.
               while Next <= Last and then Natural (Data (Next + 3)) in Slice_Start loop
                  Next := Next_Start (Data, Next + 4, Last);
               end loop;
               if Codec.Has_Header and then Sink /= null then
                  Start_Picture (Codec, Env, Sink.all, Frames, Status);
               end if;
               if Codec.Usable and then Status = Ok then
                  Decode_Picture (Codec, Env, Data, Place, Next - 1, Sink.all, Status);
               end if;
            else
               S := (Data => Data, First => Place + 4, Last => Next - 1, others => <>);
               case Code is
                  when Sequence_Start  =>
                     After_Picture := False;
                     Read_Sequence (S, Codec.Current, Report);
                     Judge (Report);
                  when Extension_Start =>
                     Read_Extension (S, Codec.Current, Codec.Header, After_Picture, Report);
                     Judge (Report);
                     Codec.At_Once := Codec.Current.Low_Delay and then not Codec.Has_B;
                  when Group_Start     =>
                     After_Picture := False;
                     Read_Group (S, Codec.Closed);
                  when Picture_Start   =>
                     After_Picture := True;
                     Read_Picture (S, Codec.Header, Report);
                     Codec.Has_Header := Report.Fault = None;
                     Codec.Usable := False;
                     Judge (Report);
                  when others          =>
                     null;
               end case;
            end if;
         end;
         Place := Next;
      end loop;
      if Sink /= null and then Frames = 0 and then Status = Ok and then Codec.Time_Count > 0 then
         --  Nothing but the second field of a frame, or headers.
         Remove (Codec, Codec.Time_Count);
      end if;
   end Read_Units;

   ---------------------------------------------------------------------------------------------------------------

   overriding procedure Configure
     (Codec  : in out MPEG2_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      Length  : constant Byte_Offset := Byte_Offset (Track.Codec_Private.Length);
      Storage : Buffers.Shared_Buffer;
   begin
      if Track.Codec not in Videolib.MPEG1_Video | Videolib.MPEG2_Video then
         Status := Invalid_Argument;
         return;
      end if;
      Release_Storage (Codec);
      Codec.Track := Track;
      Codec.Account := Env.Account;
      Codec.Current := (others => <>);
      Codec.At_Once := False;
      Codec.Has_B := False;
      Reset (Codec, Env);
      Status := Ok;
      if Length >= 4 then
         --  Headers as they are, or within the descriptors of MP4 or a Windows bitmap header.
         Buffers.Allocate (Storage, Env.Account, Byte_Count (Length), Status);
         if Status /= Ok then
            return;
         end if;
         for I in 1 .. Length loop
            Storage.Data (I) := Track.Codec_Private.Element (Natural (I) - 1);
         end loop;
         --  The numbers of a bitmap header can look like the start code of a picture.
         for I in 1 .. Length - 3 loop
            if Storage.Data (I .. I + 3) = [0, 0, 1, Sequence_Start] then
               Read_Units (Codec, Env, Storage.Data, I, Length, null, Status);
               exit;
            end if;
         end loop;
         Codec.Has_Header := False;
      end if;
   end Configure;

   overriding procedure Decode
     (Codec  : in out MPEG2_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Info        : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Item);
      Payload     : Buffers.Shared_Buffer;
      First, Last : Byte_Offset;
   begin
      Packet_Bridge.Storage_Of (Item, Payload, First, Last);
      Status := Ok;
      if Buffers.Is_Null (Payload) then
         return;
      end if;
      Note_Time (Codec, (Time     => (if Info.PTS.Known then Info.PTS else Info.DTS),
                         Duration => Info.Duration));
      Codec.Time_Base := Info.Time_Base;
      Read_Units (Codec, Env, Payload.Data, First, Last, Sink'Access, Status);
   end Decode;

   overriding procedure Flush
     (Codec  : in out MPEG2_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Finish_Half (Codec, Env, Sink, Status);
      if Status = Ok then
         Show_Waiting (Codec, Env, Sink, Status);
      end if;
   end Flush;

   overriding procedure Reset (Codec : in out MPEG2_Decoder; Env : in out Environment) is
      pragma Unreferenced (Env);
   begin
      Forget (Codec);
      Codec.Closed := False;
      Codec.Time_Count := 0;
      Codec.Shown := (others => <>);
   end Reset;

   overriding procedure Close (Codec : in out MPEG2_Decoder) is
   begin
      Release_Storage (Codec);
   end Close;

end Videolib.Internal.Codecs.MPEG2;
