with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Strings.Unbounded;
with AUnit.Assertions;
with Audiolib.Buffers;
with GNAT.MD5;
with Videolib.Audio;
with Videolib.Copying;
with Videolib.Decoders;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Outputs;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib.Sources;
with Videolib.Subtitles;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Network_Media;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Writers;
with Videolib_Fixtures.Audio_Interop;
with Videolib_Fixtures.Coded;
with Videolib_Fixtures.Interop;

package body Videolib.Testing.Test_Writing is

   use Ada.Strings.Unbounded;
   use AUnit.Assertions;
   use type Byte;
   use type Byte_Offset;
   use type Videolib.Writers.Movie_Layout;
   use type Videolib.Tracks.Track_Kind;
   package Copying renames Videolib.Copying;
   package Writers renames Videolib.Writers;

   Second : constant := 1_000_000_000;

   Net_Folder : constant String := "fixtures/net/";

   --  Eight seconds of pictures and sound, a key picture every two seconds; the same without H.264, half as long and
   --  with one every second.
   Film       : constant String := Net_Folder & (if Build_Options.Patented then "files/low.mp4" else "rtp/mpeg4.mkv");
   Key_Step   : constant Tick := (if Build_Options.Patented then 2 * Second else Second);
   Film_Parts : constant := 4;

   type Seen_Picture is record
      Time   : Tick := 0;
      Digest : GNAT.MD5.Message_Digest := [others => ' '];
   end record;
   package Picture_Vectors is new Ada.Containers.Vectors (Positive, Seen_Picture);

   --  A packet of sound.
   --  @field To Its end without padding; equal to From where a file doesn't tell the length.
   type Heard_Packet is record
      From, To : Tick := 0;
      Digest   : GNAT.MD5.Message_Digest := [others => ' '];
   end record;
   package Sound_Vectors is new Ada.Containers.Vectors (Positive, Heard_Packet);

   --  What a file holds: its first tracks of pictures and sound, and the packets of all subtitles.
   --  @field Bytes The bytes of the sound without the borders of its packets.
   --  @field Samples How many samples are heard, and Begins when the first of them is, and Heard what they are.
   type Content is record
      Info     : Videolib.Metadata.Media_Info;
      Pictures : Picture_Vectors.Vector;
      Sound    : Sound_Vectors.Vector;
      Bytes    : GNAT.MD5.Message_Digest := [others => ' '];
      Samples  : Natural_64 := 0;
      Begins   : Tick := 0;
      Heard    : GNAT.MD5.Message_Digest := [others => ' '];
      Texts    : Natural := 0;
      Status   : Status_Code := Ok;
   end record;

   function "+" (Value : String) return Unbounded_String renames To_Unbounded_String;

   --  The samples of a picture, plane by plane whatever the format, so that packed formats equal planar ones.
   function Digest (Item : Videolib.Frames.Frame) return GNAT.MD5.Message_Digest is
      use Videolib.Pixel_Formats;
      I       : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Item);
      Format  : constant Pixel_Format := I.Layout.Format;
      Context : GNAT.MD5.Context;

      --  Every Step-th byte of the rows, from First on.
      procedure Take (Data : Byte_Array; Layout : Plane_Layout; First, Step, Count : Byte_Offset) is
         Row  : Byte_Array (1 .. Count);
         From : Byte_Offset;
      begin
         for Y in 0 .. I.Visible_Height - 1 loop
            From := Data'First + Byte_Offset (Byte_Count (Y) * Layout.Stride) + First;
            for K in Row'Range loop
               Row (K) := Data (From + Step * (K - 1));
            end loop;
            GNAT.MD5.Update (Context, Row);
         end loop;
      end Take;

      procedure Packed (Data : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout) is
         Wide : constant Byte_Offset := Byte_Offset (I.Visible_Width);
         Size : constant Byte_Offset := Byte_Offset (Element_Bytes (Format));
      begin
         if Format = YUYV_422 then
            Take (Data, Layout, 0, 2, Wide);
            Take (Data, Layout, 1, 4, (Wide + 1) / 2);
            Take (Data, Layout, 3, 4, (Wide + 1) / 2);
         else
            for Part in 0 .. Byte_Offset'Min (Size, 3) - 1 loop
               Take (Data, Layout, (if Format in BGR_24 | BGRX_32 | BGRA_32 then 2 - Part else Part), Size, Wide);
            end loop;
         end if;
      end Packed;
   begin
      if Format in Packed_Format then
         Videolib.Frames.Read_Plane (Item, 1, Packed'Access);
      else
         for P in 1 .. Plane_Count (Format) loop
            declare
               Across : constant Natural := (if Is_Chroma (Format, P) then 2 ** Chroma_Shift_X (Format) else 1);
               Down   : constant Natural := (if Is_Chroma (Format, P) then 2 ** Chroma_Shift_Y (Format) else 1);
               Wide   : constant Natural := (I.Visible_Width + Across - 1) / Across;
               Row    : Byte_Array (1 .. Byte_Offset (Wide));
               High   : Byte_Array (1 .. Byte_Offset (Wide));
               Value  : Natural;
            begin
               for Y in 0 .. (I.Visible_Height + Down - 1) / Down - 1 loop
                  for X in 0 .. Wide - 1 loop
                     Value := Videolib.Frames.Sample (Item, P, X, Y);
                     Row (Byte_Offset (X + 1)) := Byte (Value mod 256);
                     High (Byte_Offset (X + 1)) := Byte (Value / 256);
                  end loop;
                  GNAT.MD5.Update (Context, Row);
                  if (for some B of High => B /= 0) then
                     GNAT.MD5.Update (Context, High);
                  end if;
               end loop;
            end;
         end loop;
      end if;
      return GNAT.MD5.Digest (Context);
   end Digest;

   function In_Nanoseconds (Value : Tick; Base : Videolib.Timestamps.Time_Base) return Tick is
      Result : Tick := 0;
      Status : Status_Code;
   begin
      Videolib.Timestamps.Rescale (Value, Base, Videolib.Timestamps.Nanoseconds, Result, Status);
      Assert (Status = Ok, "a time in nanoseconds");
      return Result;
   end In_Nanoseconds;

   --  Read and decode all of a file. Decode says whether the pictures are; else their packets count.
   procedure Load (Reader : in out Videolib.Readers.Reader; Result : out Content; Decode : Boolean := True) is
      Decoder : Videolib.Decoders.Decoder;
      Packet  : Videolib.Packets.Packet;
      Frame   : Videolib.Frames.Frame;
      Player  : Videolib.Audio.Audio_Decoder;
      Buffer  : Audiolib.Buffers.Buffer;
      Context : GNAT.MD5.Context;
      Samples : GNAT.MD5.Context;
      Sound   : Videolib.Tracks.Track_Info;
      Picture_Track, Sound_Track : Track_Id := No_Track;
      Lead    : Tick := 0;
      S       : Status_Code;

      procedure Take_Sound (Start : Tick) is
         Value : Integer;
         Row   : Byte_Array (1 .. 2);
      begin
         if Buffer.Frames > 0 and then Result.Samples = 0 then
            Result.Begins := Start;
         end if;
         for K in 0 .. Buffer.Frames - 1 loop
            for C in 1 .. Buffer.Channels loop
               Value := Integer (32_767.0 * Buffer.Normalised_Sample (C, K)) mod 65_536;
               Row := [Byte (Value / 256), Byte (Value mod 256)];
               GNAT.MD5.Update (Samples, Row);
            end loop;
         end loop;
         Result.Samples := Result.Samples + Natural_64 (Buffer.Frames);
      end Take_Sound;

      procedure Take_Pictures is
      begin
         loop
            Videolib.Decoders.Receive (Decoder, Frame, S);
            exit when S /= Ok;
            declare
               I : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Frame);
            begin
               Result.Pictures.Append
                 (Seen_Picture'(In_Nanoseconds (I.PTS.Value, I.Time_Base), Digest (Frame)));
            end;
         end loop;
      end Take_Pictures;
   begin
      Result := (others => <>);
      Result.Info := Videolib.Readers.Inspect (Reader);
      for T of Result.Info.Tracks loop
         if T.Kind = Videolib.Tracks.Video_Track and then Picture_Track = No_Track then
            Picture_Track := T.Id;
            if Decode then
               Videolib.Decoders.Configure
                 (Decoder, T, Result.Info.Container, Videolib.Limits.Default_Limits, S, Workers => 1);
               if S /= Ok then
                  Result.Status := S;
                  return;
               end if;
            end if;
         elsif T.Kind = Videolib.Tracks.Audio_Track and then Sound_Track = No_Track then
            Sound_Track := T.Id;
            Sound := T;
            if T.Audio.Delay_Known then
               Lead := In_Nanoseconds (T.Audio.Codec_Delay, T.Time_Base);
            end if;
         end if;
      end loop;
      loop
         Videolib.Readers.Next_Packet (Reader, Packet, S);
         exit when S /= Ok;
         declare
            I     : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
            Data  : constant Byte_Array := Videolib.Packets.Payload (Packet);
            Begun    : Tick;
            Heard_At : Tick;
         begin
            if I.Track = Picture_Track then
               if Decode then
                  Videolib.Decoders.Submit (Decoder, Packet, S);
                  if S /= Ok then
                     Result.Status := S;
                     return;
                  end if;
                  Take_Pictures;
               else
                  Result.Pictures.Append (Seen_Picture'(0, GNAT.MD5.Digest (Data)));
               end if;
            elsif I.Track = Sound_Track then
               Begun := In_Nanoseconds ((if I.PTS.Known then I.PTS.Value else I.DTS.Value), I.Time_Base) - Lead;
               GNAT.MD5.Update (Context, Data);
               if Result.Sound.Is_Empty then
                  Player.Configure (Sound, Packet, S);
                  Assert (S = Ok, "the sound's decoder: " & S'Image);
               end if;
               Player.Decode (Packet, Buffer, Heard_At, S);
               Assert (S in Ok | Need_Input, "sound is decoded: " & S'Image);
               if S = Ok then
                  Take_Sound (Heard_At);
               end if;
               Result.Sound.Append
                 (Heard_Packet'
                    (Begun,
                     (if I.Duration.Known
                      then Begun + In_Nanoseconds (I.Duration.Value, I.Time_Base) - I.Discard_Padding else Begun),
                     GNAT.MD5.Digest (Data)));
            else
               Result.Texts := Result.Texts + 1;
            end if;
         end;
      end loop;
      Result.Status := (if S = End_Of_Stream then Ok else S);
      if Decode and then Picture_Track /= No_Track then
         Videolib.Decoders.Drain (Decoder, S);
         Take_Pictures;
         Assert (Videolib.Decoders.Damaged_Pictures (Decoder) = 0, "no picture is damaged");
      end if;
      if not Result.Sound.Is_Empty then
         declare
            Heard_At : Tick;
         begin
            loop
               Player.Drain (Buffer, Heard_At, S);
               exit when S /= Ok or else Buffer.Frames = 0;
               Take_Sound (Heard_At);
            end loop;
         end;
      end if;
      Result.Bytes := GNAT.MD5.Digest (Context);
      Result.Heard := GNAT.MD5.Digest (Samples);
   end Load;

   Everything : constant Videolib.Readers.Reader_Options :=
     (Include_Audio => True, Include_Subtitles => True, Require_Video => False, others => <>);

   function Of_File (Path : String; Decode : Boolean := True) return Content is
      Reader : Videolib.Readers.Reader;
      Result : Content;
      S      : Status_Code;
   begin
      Videolib.Readers.Open_File (Reader, Path, Everything, Videolib.Limits.Default_Limits, S);
      Assert (S = Ok, Path & " opens: " & S'Image);
      Load (Reader, Result, Decode);
      Assert (Result.Status = Ok, Path & " is read: " & Result.Status'Image);
      return Result;
   end Of_File;

   function Of_Bytes (Data : Byte_Array; What : String; Decode : Boolean := True) return Content is
      Reader : Videolib.Readers.Reader;
      Result : Content;
      S      : Status_Code;
   begin
      Videolib.Readers.Open_Memory (Reader, Data, Everything, Videolib.Limits.Default_Limits, S);
      Assert (S = Ok, What & " opens: " & S'Image);
      Load (Reader, Result, Decode);
      Assert (Result.Status = Ok, What & " is read: " & Result.Status'Image);
      return Result;
   end Of_Bytes;

   function Whole (Path : String) return Copying.Strand is
      Result : Copying.Strand;
   begin
      Result.Pieces.Append (Copying.Piece'(Path => +Path, others => <>));
      return Result;
   end Whole;

   function Part (Path : String; First, Last : Tick) return Copying.Piece is
     (Path   => +Path, Source => null,
      First  => (if First < 0 then Videolib.Timestamps.Unknown else Videolib.Timestamps.At_Tick (First)),
      Last   => (if Last < 0 then Videolib.Timestamps.Unknown else Videolib.Timestamps.At_Tick (Last)));

   --  Copy in memory.
   function Copied
     (Strands : Copying.Strand_Vectors.Vector; Container : Container_Kind; Report : out Copying.Copy_Report;
      Status  : out Status_Code; Options : Copying.Copy_Options := (others => <>)) return Byte_Array
   is
      Target : aliased Videolib.Outputs.Output;
   begin
      Videolib.Outputs.Open_Memory (Target, Status);
      Assert (Status = Ok, "memory opens");
      Copying.Copy (Strands, Target'Access, Container, Report, Status, Options);
      Assert (not Videolib.Outputs.Is_Open (Target), "the output is closed");
      return Videolib.Outputs.Contents (Target);
   end Copied;

   function Extension (Container : Container_Kind) return String is
     (case Container is
         when Matroska => "mkv", when WebM => "webm", when MP4 => "mp4", when QuickTime => "mov", when AVI => "avi",
         when MPEG_TS => "ts", when IVF => "ivf", when Y4M => "y4m", when others => "");

   subtype Layouts is Writers.Movie_Layout;

   --  How far times may be apart: a container counts in units of its own, and AVI in whole pictures.
   function Slack (Container : Container_Kind; Picture : Tick) return Tick is
     (case Container is
         when AVI | Y4M => Picture / 2 + 1_000_000,
         when others    => 1_100_000);

   --  Compare a copy with what it was made of.
   procedure Compare
     (Copy, Source : Content; Report : Copying.Copy_Report; Container : Container_Kind; Layout : Layouts;
      What         : String)
   is
      Pictures, Sound : Boolean := False;
      Step  : constant Tick :=
        (if Source.Pictures.Last_Index > 1 then Source.Pictures (2).Time - Source.Pictures (1).Time else 0);
      Shift : Tick := 0;
   begin
      for R of Report.Tracks loop
         if R.Reason = Ok then
            Pictures := Pictures or else R.Codec in Video_Codec;
            Sound := Sound or else R.Codec in Audio_Codec;
         end if;
      end loop;
      if Pictures and then Container = Y4M then
         --  A picture is repeated for as long as it is shown.
         for K in 1 .. Source.Pictures.Last_Index loop
            Assert ((for some Picture of Copy.Pictures =>
                       Picture.Digest = Source.Pictures (K).Digest
                         and then abs (Picture.Time - Source.Pictures (K).Time + Source.Pictures (1).Time)
                                    <= Step / 2 + 1_000_000),
                    What & ": picture" & K'Image);
         end loop;
      elsif Pictures then
         Assert (Copy.Pictures.Last_Index = Source.Pictures.Last_Index,
                 What & ": pictures" & Copy.Pictures.Last_Index'Image & " of" & Source.Pictures.Last_Index'Image);
         --  Transport streams and the picture formats begin where they like.
         Shift := (if Container in MPEG_TS | IVF | AVI then Copy.Pictures (1).Time - Source.Pictures (1).Time
                   else 0);
         Assert (abs Shift <= Second / 5, What & " begins at" & Shift'Image);
         for K in 1 .. Copy.Pictures.Last_Index loop
            Assert (Copy.Pictures (K).Digest = Source.Pictures (K).Digest, What & ": picture" & K'Image);
            Assert (abs (Copy.Pictures (K).Time - Source.Pictures (K).Time - Shift) <= Slack (Container, Step),
                    What & ": time of picture" & K'Image & Copy.Pictures (K).Time'Image);
         end loop;
      end if;
      if Sound then
         --  The containers order the bytes of linear samples in their own way.
         Assert (Copy.Bytes = Source.Bytes or else (Copy.Heard = Source.Heard and then Copy.Samples = Source.Samples),
                 What & ": the bytes of the sound");
         --  Without pictures nothing tells what a transport stream or AVI began before.
         --  AVI counts sound in packets.
         Assert (abs (Copy.Sound (1).From - Source.Sound (1).From - Shift)
                   <= (if Container = AVI then 45_000_000 else 1_100_000)
                   or else (Container in AVI | MPEG_TS
                            and then (not Pictures or else Copy.Sound (1).From >= Source.Sound (1).From + Shift)),
                 What & ": the sound begins at" & Copy.Sound (1).From'Image & Source.Sound (1).From'Image);
         --  Transport streams and AVI can't mark what a decoder is to leave out.
         if Container not in AVI | MPEG_TS then
            --  A length that the source gives in milliseconds may be a sample off, and fragments are written before the
            --  end is known: there the padding of the last packet is heard.
            Assert ((Copy.Samples = Source.Samples and then Copy.Heard = Source.Heard)
                      or else abs (Copy.Samples - Source.Samples) = 1
                      or else (Layout = Writers.Fragments
                               and then Copy.Samples - Source.Samples in 1 .. 2_048),
                    What & ": samples" & Copy.Samples'Image & " of" & Source.Samples'Image);
            Assert (abs (Copy.Begins - Source.Begins) <= 1_100_000,
                    What & ": sound is heard from" & Copy.Begins'Image & Source.Begins'Image);
         end if;
      end if;
   end Compare;

   --  Every sample in every container that takes it.
   procedure All_Samples (Container : Container_Kind; Layout : Layouts; Copies, Refused : out Natural) is

      procedure Try (Path : String) is
         Options : Copying.Copy_Options;
         Report  : Copying.Copy_Report;
         S       : Status_Code;
         Strands : Copying.Strand_Vectors.Vector;
         What    : constant String := Ada.Directories.Simple_Name (Path) & " in " & Container'Image & Layout'Image;
      begin
         Strands.Append (Whole (Path));
         Options.About.Layout := Layout;
         declare
            Data : constant Byte_Array := Copied (Strands, Container, Report, S, Options);
         begin
            if S in Unsupported_Codec | Unsupported_Feature then
               Refused := Refused + 1;
               return;
            end if;
            Assert (S = Ok, What & " is written: " & S'Image);
            Copies := Copies + 1;
            Compare (Of_Bytes (Data, What), Of_File (Path), Report, Container, Layout, What);
         end;
      end Try;
   begin
      Copies := 0;
      Refused := 0;
      for Item of Videolib_Fixtures.Interop.Cases loop
         if Build_Options.Patented or else not Videolib_Fixtures.Interop.Is_Patented (Item) then
            Try ("fixtures/interop/" & Item.Name.all);
         end if;
      end loop;
      for Item of Videolib_Fixtures.Audio_Interop.Cases loop
         if Build_Options.Patented or else not Videolib_Fixtures.Audio_Interop.Is_Patented (Item) then
            Try ("fixtures/interop/audio/" & Item.Name.all);
         end if;
      end loop;
      for Item of Videolib_Fixtures.Coded.Cases loop
         if Build_Options.Patented or else not Videolib_Fixtures.Coded.Is_Patented (Item) then
            Try ("fixtures/coded/" & Item.Name.all);
         end if;
      end loop;
   end All_Samples;

   --  One container for each test, so that they can run beside each other.
   generic
      Container : Container_Kind;
      Layout    : Layouts := Writers.Index_Last;
      Least     : Positive;
      Plain     : Positive;   --  the same without the formats with patents
   procedure Samples_In (T : in out AUnit.Test_Cases.Test_Case'Class);

   procedure Samples_In (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Copies, Refused : Natural;
   begin
      All_Samples (Container, Layout, Copies, Refused);
      Assert (Copies >= (if Build_Options.Patented then Least else Plain),
              "copies:" & Copies'Image & ", refused:" & Refused'Image);
   end Samples_In;

   procedure Into_Matroska is new Samples_In (Matroska, Least => 200, Plain => 182);
   procedure Into_WebM is new Samples_In (WebM, Least => 16, Plain => 5);
   procedure Into_MP4 is new Samples_In (MP4, Least => 140, Plain => 120);
   procedure Into_MP4_First is new Samples_In (MP4, Writers.Index_First, Least => 140, Plain => 120);
   procedure Into_Fragments is new Samples_In (MP4, Writers.Fragments, Least => 140, Plain => 120);
   procedure Into_QuickTime is new Samples_In (QuickTime, Least => 170, Plain => 147);
   procedure Into_AVI is new Samples_In (AVI, Least => 200, Plain => 176);
   procedure Into_TS is new Samples_In (MPEG_TS, Least => 80, Plain => 69);
   procedure Into_IVF is new Samples_In (IVF, Least => 11, Plain => 4);
   procedure Into_Y4M is new Samples_In (Y4M, Least => 54, Plain => 41);

   --  Check that pieces of a file follow each other in a copy: the pictures from where each piece begins, one after the
   --  other and evenly in time, and the sound of the same places, without a hole.
   --  @param Wanted Where each piece is to begin and at least to end.
   type Span is record
      From, To : Tick;
   end record;
   type Span_List is array (Positive range <>) of Span;

   --  The length of a packet of the source; a copy doesn't always tell it.
   function Length_Of (Packet : Heard_Packet; Source : Content) return Tick is
   begin
      for K in 1 .. Source.Sound.Last_Index loop
         if Source.Sound (K).Digest = Packet.Digest then
            return (if K < Source.Sound.Last_Index then Source.Sound (K + 1).From - Source.Sound (K).From
                    else Source.Sound (K).From - Source.Sound (K - 1).From);
         end if;
      end loop;
      Assert (False, "a packet of sound that is not of the source");
      return 0;
   end Length_Of;

   procedure Check_Pieces
     (Copy, Source : Content; Report : Copying.Copy_Report; Wanted : Span_List; Container : Container_Kind;
      What         : String)
   is
      Step   : constant Tick := Source.Pictures (2).Time - Source.Pictures (1).Time;
      Shift  : constant Tick := Copy.Pictures (1).Time - Report.Pieces (1).Placed.Value;
      Next   : Positive := 1;
      Place  : Natural;
      Count  : Natural;
      Length : Tick;
   begin
      Assert (Report.Pieces.Last_Index = Wanted'Length, What & ": all pieces are told");
      for P in Wanted'Range loop
         Assert (abs (Report.Pieces (P).Start.Value - Wanted (P).From) < Step / 2,
                 What & ": piece" & P'Image & " begins at" & Report.Pieces (P).Start.Value'Image);
         Place := 0;
         for K in 1 .. Source.Pictures.Last_Index loop
            if abs (Source.Pictures (K).Time - Report.Pieces (P).Start.Value) < Step / 2 then
               Place := K;
            end if;
         end loop;
         Assert (Place > 0, What & ": the first picture is found");
         Assert (abs (Copy.Pictures (Next).Time - Shift - Report.Pieces (P).Placed.Value) <= 1_100_000,
                 What & ": piece" & P'Image & " is where the report says");
         Count := 0;
         while Next <= Copy.Pictures.Last_Index
           and then (P = Wanted'Last or else Copy.Pictures (Next).Time - Shift
                                               < Report.Pieces (P + 1).Placed.Value - Step / 2)
         loop
            Assert (Place <= Source.Pictures.Last_Index
                      and then Copy.Pictures (Next).Digest = Source.Pictures (Place).Digest,
                    What & ": picture" & Next'Image & " is" & Place'Image & " of the source");
            Assert (Next = 1 or else abs (Copy.Pictures (Next).Time - Copy.Pictures (Next - 1).Time - Step)
                                       <= 2_100_000, What & ": time of picture" & Next'Image);
            Count := Count + 1;
            Next := Next + 1;
            Place := Place + 1;
         end loop;
         Length := Tick (Count) * Step;
         Assert (Length >= Wanted (P).To - Wanted (P).From - 1_000_000
                   and then Length <= Wanted (P).To - Wanted (P).From + 5 * Step,
                 What & ": piece" & P'Image & " lasts" & Length'Image);
      end loop;
      Assert (Next = Copy.Pictures.Last_Index + 1, What & ": no picture is left");
      Assert (not Copy.Sound.Is_Empty, What & ": there is sound");
      for K in 1 .. Copy.Sound.Last_Index loop
         Length := Length_Of (Copy.Sound (K), Source);
         if K < Copy.Sound.Last_Index then
            Assert (abs (Copy.Sound (K + 1).From - Copy.Sound (K).From - Length) <= 2_100_000,
                    What & ": a hole in the sound after packet" & K'Image & Copy.Sound (K).From'Image
                    & Copy.Sound (K + 1).From'Image & Length'Image);
         end if;
      end loop;
      --  The sound may begin earlier for its decoder to settle, where the container can say that it isn't heard.
      Assert (Copy.Sound (1).From - Shift in -150_000_000 .. 30_000_000,
              What & ": the sound begins at" & Copy.Sound (1).From'Image);
      Assert (abs (Copy.Sound.Last_Element.From + Length - Copy.Pictures.Last_Element.Time - Step)
              <= Tick'Max (30_000_000, Length)
                or else Container = AVI,
              What & ": the sound ends at" & Copy.Sound.Last_Element.From'Image);
   end Check_Pieces;

   type Kind_List is array (Positive range <>) of Container_Kind;
   Film_Containers : constant Kind_List := [Matroska, MP4, QuickTime, AVI, MPEG_TS];

   procedure Cuts (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Source : constant Content := Of_File (Film);
      Whole_Length : constant Tick := Key_Step * Film_Parts;

      procedure Check (Container : Container_Kind; First, Last, From, To : Tick) is
         Item    : Copying.Strand;
         Strands : Copying.Strand_Vectors.Vector;
         Report  : Copying.Copy_Report;
         S       : Status_Code;
         What    : constant String := Container'Image & First'Image & " to" & Last'Image;
      begin
         Item.Pieces.Append (Part (Film, First, Last));
         Strands.Append (Item);
         declare
            Data : constant Byte_Array := Copied (Strands, Container, Report, S);
         begin
            Assert (S = Ok, What & ": " & S'Image);
            Check_Pieces (Of_Bytes (Data, What), Source, Report, [(From, To)], Container, What);
         end;
      end Check;
   begin
      for Container of Film_Containers loop
         Check (Container, -1, Key_Step / 2, 0, Key_Step / 2);
         Check (Container, Key_Step + Key_Step / 5, -1, Key_Step, Whole_Length);
         Check (Container, Key_Step, 2 * Key_Step + Key_Step / 4, Key_Step, 2 * Key_Step + Key_Step / 4);
         Check (Container, 3 * Key_Step - 50_000_000, 3 * Key_Step, 2 * Key_Step, 3 * Key_Step);
      end loop;
   end Cuts;

   procedure Joins (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Source : constant Content := Of_File (Film);
      Whole_Length : constant Tick := Key_Step * Film_Parts;
      Folder : constant String := "fixtures/generated/joins";
      Report : Copying.Copy_Report;
      S      : Status_Code;
   begin
      for Container of Film_Containers loop
         declare
            Item    : Copying.Strand;
            Strands : Copying.Strand_Vectors.Vector;
         begin
            Item.Pieces.Append (Part (Film, 2 * Key_Step + Key_Step / 8, 3 * Key_Step - Key_Step / 4));
            Item.Pieces.Append (Part (Film, -1, Key_Step / 2));
            Item.Pieces.Append (Part (Film, 3 * Key_Step, -1));
            Strands.Append (Item);
            declare
               Data : constant Byte_Array := Copied (Strands, Container, Report, S);
            begin
               Assert (S = Ok, Container'Image & " joins: " & S'Image);
               Check_Pieces
                 (Of_Bytes (Data, Container'Image), Source, Report,
                  [(2 * Key_Step, 3 * Key_Step - Key_Step / 4), (0, Key_Step / 2), (3 * Key_Step, Whole_Length)],
                  Container, Container'Image & " joins");
            end;
         end;
      end loop;
      --  The pieces may come from different containers.
      Ada.Directories.Create_Path (Folder);
      for Container of Film_Containers loop
         declare
            Item    : Copying.Strand;
            Strands : Copying.Strand_Vectors.Vector;
            Other   : constant String := Folder & "/other." & Extension (Container);
         begin
            Copying.Copy_File (Film, Other, Report, S, Replace => True);
            Assert (S = Ok, Other & ": " & S'Image);
            Item.Pieces.Append (Part (Film, -1, Key_Step));
            Item.Pieces.Append (Part (Other, -1, -1));
            Strands.Append (Item);
            declare
               Data : constant Byte_Array := Copied (Strands, Matroska, Report, S);
               Got  : Content;
            begin
               Assert (S = Ok, "with " & Other & ": " & S'Image);
               Got := Of_Bytes (Data, Other);
               Assert (Got.Pictures.Last_Index > Source.Pictures.Last_Index, Other & " follows");
               for K in 1 .. Source.Pictures.Last_Index loop
                  Assert (Got.Pictures (Got.Pictures.Last_Index - K + 1).Digest
                          = Source.Pictures (Source.Pictures.Last_Index - K + 1).Digest, Other & ": picture" & K'Image);
               end loop;
            end;
            Ada.Directories.Delete_File (Other);
         end;
      end loop;
   end Joins;

   --  Tracks added and left out, subtitles, chapters, tags and attached files; and again from the result.
   procedure Extras (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Text    : constant String :=
        "1" & ASCII.LF & "00:00:00,500 --> 00:00:01,250" & ASCII.LF & "one" & ASCII.LF & ASCII.LF
        & "2" & ASCII.LF & "00:00:02,000 --> 00:00:03,000" & ASCII.LF & "two" & ASCII.LF;
      Raw     : Byte_Array (1 .. Text'Length);
      Item    : Copying.Strand;
      Strands : Copying.Strand_Vectors.Vector;
      Options : Copying.Copy_Options;
      Report  : Copying.Copy_Report;
      Words   : Copying.Caption;
      File    : Writers.Attached_File;
      Source  : constant Content := Of_File (Film);
      Other   : constant Content := Of_File (Net_Folder & "rtp/mpeg2.mkv");
      S       : Status_Code;

      procedure Check (Data : Byte_Array; What : String; Container : Container_Kind) is
         Got  : constant Content := Of_Bytes (Data, What);
         Cues : Videolib.Subtitles.Cue_Track;
         Text_Track : Track_Id := No_Track;
      begin
         Assert (Natural (Got.Info.Tracks.Length) = 3, What & ": tracks" & Got.Info.Tracks.Length'Image);
         Assert (Got.Pictures.Last_Index = Source.Pictures.Last_Index, What & ": pictures");
         Assert (Got.Bytes = Other.Bytes, What & ": the sound of the other file");
         Assert (To_String (Got.Info.Title) = "A title", What & ": title " & To_String (Got.Info.Title));
         Assert (Natural (Got.Info.Chapters.Length) = 2, What & ": chapters" & Got.Info.Chapters.Length'Image);
         Assert (abs (Got.Info.Chapters (2).Start.Value - Key_Step) < 2_000_000
                   and then To_String (Got.Info.Chapters (2).Title) = "Second", What & ": the second chapter");
         for Track of Got.Info.Tracks loop
            if Track.Kind = Videolib.Tracks.Subtitle_Track then
               Text_Track := Track.Id;
               Assert (Index (Track.Language, "da") = 1, What & ": language " & To_String (Track.Language));
            end if;
         end loop;
         Videolib.Subtitles.Load_Memory (Data, Text_Track, Cues, S);
         Assert (S = Ok and then Videolib.Subtitles.Length (Cues) = 2, What & ": cues");
         Assert (abs (Videolib.Subtitles.Element (Cues, 1).Start - Second / 2) < 2_000_000
                   and then abs (Videolib.Subtitles.Element (Cues, 1).Finish - 1_250_000_000) < 2_000_000
                   and then To_String (Videolib.Subtitles.Element (Cues, 2).Text) = "two", What & ": the cues");
         if Container = Matroska then
            Assert (Natural (Got.Info.Attachments.Length) = 1
                      and then To_String (Got.Info.Attachments (1).Name) = "a.ttf"
                      and then Got.Info.Attachments (1).Size = 3, What & ": the attached file");
            Assert ((for some G of Got.Info.Tags => To_String (G.Value) = "Somebody"), What & ": the tag");
         end if;
      end Check;
   begin
      for K in Raw'Range loop
         Raw (K) := Character'Pos (Text (Integer (K)));
      end loop;
      Videolib.Subtitles.Parse (Raw, Videolib.Subtitles.SRT, Words.Cues, S);
      Assert (S = Ok, "the subtitles are read");
      Words.Language := +"dan";
      Options.Captions.Append (Words);
      Options.About.Title := +"A title";
      Options.About.Chapters.Append
        (Videolib.Metadata.Chapter'(Videolib.Timestamps.At_Tick (0), Videolib.Timestamps.At_Tick (Key_Step), +"First"));
      Options.About.Chapters.Append
        (Videolib.Metadata.Chapter'
           (Videolib.Timestamps.At_Tick (Key_Step), Videolib.Timestamps.At_Tick (2 * Key_Step), +"Second"));
      Options.About.Tags.Append (Videolib.Metadata.Tag'(No_Track, +"ARTIST", +"Somebody"));
      File.Name := +"a.ttf";
      File.Media_Type := +"font/ttf";
      for K in 1 .. 3 loop
         File.Data.Append (Byte (K));
      end loop;
      Options.About.Files.Append (File);
      for Track of Source.Info.Tracks loop
         if Track.Kind = Videolib.Tracks.Video_Track then
            Item.Tracks.Append (Track.Id);
         end if;
      end loop;
      Item.Pieces.Append (Part (Film, -1, -1));
      Strands.Append (Item);
      Item.Tracks.Clear;
      Item.Pieces.Clear;
      for Track of Other.Info.Tracks loop
         if Track.Kind = Videolib.Tracks.Audio_Track then
            Item.Tracks.Append (Track.Id);
         end if;
      end loop;
      Item.Pieces.Append (Part (Net_Folder & "rtp/mpeg2.mkv", -1, -1));
      Strands.Append (Item);
      for Container of Kind_List'[Matroska, MP4] loop
         declare
            Data   : constant Byte_Array := Copied (Strands, Container, Report, S, Options);
            Again  : Copying.Strand_Vectors.Vector;
            Memory : aliased Videolib.Sources.Source;
         begin
            Assert (S = Ok, Container'Image & ": " & S'Image);
            Check (Data, Container'Image, Container);
            Videolib.Sources.Open_Memory (Memory, Data, Videolib.Limits.Default_Limits, S);
            Assert (S = Ok, "a source in memory: " & S'Image);
            Item.Tracks.Clear;
            Item.Pieces.Clear;
            Item.Pieces.Append (Copying.Piece'(Source => Memory'Unchecked_Access, others => <>));
            Again.Append (Item);
            declare
               Second_Copy : constant Byte_Array := Copied (Again, Container, Report, S);
            begin
               Assert (S = Ok, Container'Image & " again: " & S'Image);
               Assert (Report.Files_Left_Out = 0, "every attached file is copied");
               Check (Second_Copy, Container'Image & " again", Container);
            end;
         end;
      end loop;
   end Extras;

   --  A sink of a program's own that is full after some bytes.
   --  @field Room What it takes.
   --  @field Ends How often it was told of the end, and Complete what it was told.
   type Sink is limited new Videolib.Outputs.Output_Adapter with record
      Room     : Byte_Count := Byte_Count'Last;
      Taken    : Videolib.Tracks.Byte_Vectors.Vector;
      Ends     : Natural := 0;
      Complete : Boolean := False;
      Refuses  : Boolean := False;
   end record;

   overriding procedure Append (Adapter : in out Sink; Data : Byte_Array; Status : out Status_Code);
   overriding procedure Rewrite
     (Adapter : in out Sink; Offset : Byte_Count; Data : Byte_Array; Status : out Status_Code);
   overriding procedure Finish (Adapter : in out Sink; Complete : Boolean; Status : out Status_Code);

   overriding procedure Append (Adapter : in out Sink; Data : Byte_Array; Status : out Status_Code) is
   begin
      if Byte_Count (Adapter.Taken.Length) + Data'Length > Adapter.Room then
         Status := Io_Error;
         return;
      end if;
      for B of Data loop
         Adapter.Taken.Append (B);
      end loop;
      Status := Ok;
   end Append;

   overriding procedure Rewrite
     (Adapter : in out Sink; Offset : Byte_Count; Data : Byte_Array; Status : out Status_Code) is
   begin
      for K in Data'Range loop
         Adapter.Taken.Replace_Element (Natural (Offset) + Natural (K - Data'First), Data (K));
      end loop;
      Status := Ok;
   end Rewrite;

   overriding procedure Finish (Adapter : in out Sink; Complete : Boolean; Status : out Status_Code) is
   begin
      Adapter.Ends := Adapter.Ends + 1;
      Adapter.Complete := Complete;
      Status := (if Adapter.Refuses then Io_Error else Ok);
   end Finish;

   type Sink_Access is access Sink;

   --  Turned and mirrored pictures stay so where a container can say it. FFmpeg showed files written this way right
   --  (docs/WRITING.md).
   procedure Turns (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Videolib.Frames.Orientation;
      Path : constant String := "fixtures/interop/webm_vp8_32x24.webm";
   begin
      for Container in Container_Kind loop
         if Container in Matroska | WebM | MP4 then
            for Turn in Videolib.Frames.Orientation loop
               declare
                  What   : constant String := Container'Image & " " & Turn'Image;
                  Source : Videolib.Readers.Reader;
                  Track  : Videolib.Tracks.Track_Info;
                  Packet : Videolib.Packets.Packet;
                  Target : aliased Videolib.Outputs.Output;
                  Writer : Writers.Writer;
                  Number : Track_Id;
                  S      : Status_Code;
               begin
                  Videolib.Readers.Open_File
                    (Source, Path, Videolib.Readers.Default_Options, Videolib.Limits.Default_Limits, S);
                  Assert (S = Ok, "opens: " & S'Image);
                  Track := Videolib.Readers.Inspect (Source).Tracks.First_Element;
                  Track.Video.Display := Turn;
                  Videolib.Outputs.Open_Memory (Target, S);
                  Writers.Open (Writer, Target'Access, Container, S);
                  Writers.Add_Track (Writer, Track, Number, S);
                  Assert (S = Ok, What & " takes the track: " & S'Image);
                  if S = Ok then
                     Videolib.Readers.Next_Packet (Source, Packet, S);
                     Writers.Write (Writer, Packet, S);
                     Writers.Finish (Writer, S);
                     Assert (S = Ok, What & " is written: " & S'Image);
                     declare
                        Data  : constant Byte_Array := Videolib.Outputs.Contents (Target);
                        Again : Videolib.Readers.Reader;
                     begin
                        Videolib.Readers.Open_Memory
                          (Again, Data, Videolib.Readers.Default_Options, Videolib.Limits.Default_Limits, S);
                        Assert (S = Ok, What & " opens: " & S'Image);
                        Assert (Videolib.Readers.Inspect (Again).Tracks.First_Element.Video.Display = Turn,
                                What & " is kept");
                     end;
                  end if;
               end;
            end loop;
         end if;
      end loop;
   end Turns;

   procedure Sinks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Strands : Copying.Strand_Vectors.Vector;
      Report  : Copying.Copy_Report;

      --  Write to a sink with some room.
      procedure Try
        (Container : Container_Kind; Layout : Layouts; Room : Byte_Count; Can_Rewrite : Boolean; To : out Sink_Access;
         Status    : out Status_Code; Refuses : Boolean := False)
      is
         Target  : aliased Videolib.Outputs.Output;
         Options : Copying.Copy_Options;
      begin
         To := new Sink;
         To.Room := Room;
         To.Refuses := Refuses;
         Options.About.Layout := Layout;
         Videolib.Outputs.Open_Adapter (Target, To, Can_Rewrite, Status);
         Assert (Status = Ok, "a sink opens");
         Copying.Copy (Strands, Target'Access, Container, Report, Status, Options);
         Assert (To.Ends = 1, Container'Image & ": the sink hears of the end once, not" & To.Ends'Image);
      end Try;

      To   : Sink_Access;
      S    : Status_Code;
      Size : Byte_Count;
   begin
      Strands.Append (Whole (Film));
      for Container of Film_Containers loop
         for Layout in Layouts loop
            if Container in MP4 | QuickTime or else Layout = Writers.Index_Last then
               Try (Container, Layout, Byte_Count'Last, True, To, S);
               if S = Unsupported_Feature and then Container = QuickTime and then Layout = Writers.Fragments then
                  Assert (not To.Complete, "nothing is complete");
               elsif S = Not_Seekable and then Layout = Writers.Index_First then
                  --  Room for the index can't be made in a sink that can't be read.
                  Assert (not To.Complete, "nothing is complete");
               else
                  Assert (S = Ok and then To.Complete, Container'Image & Layout'Image & " to a sink: " & S'Image);
                  Size := Byte_Count (To.Taken.Length);
                  for Room of Videolib.Tracks.Byte_Vectors.Vector'[1, 2, 3, 4, 5, 6] loop
                     Try (Container, Layout, (case Room is when 1 => 0, when 2 => 20, when 3 => 900,
                                                when 4 => Size / 2, when 5 => Size * 9 / 10, when others => Size - 1),
                          True, To, S);
                     Assert (S = Io_Error and then not To.Complete,
                             Container'Image & Layout'Image & " to a full sink:" & Room'Image & " " & S'Image);
                  end loop;
                  Try (Container, Layout, Byte_Count'Last, True, To, S, Refuses => True);
                  Assert (S = Io_Error, "the sink fails at the end: " & S'Image);
               end if;
            end if;
         end loop;
      end loop;
      --  Without changing anything written before.
      for Container of Kind_List'[Matroska, MPEG_TS] loop
         Try (Container, Writers.Index_Last, Byte_Count'Last, False, To, S);
         Assert (S = Ok and then To.Complete, Container'Image & " in one go: " & S'Image);
      end loop;
      Try (MP4, Writers.Fragments, Byte_Count'Last, False, To, S);
      Assert (S = Ok and then To.Complete, "fragments in one go: " & S'Image);
      Try (AVI, Writers.Index_Last, Byte_Count'Last, False, To, S);
      Assert (S /= Ok and then not To.Complete, "AVI has to be changed afterwards");
      --  Memory with a limit.
      declare
         Target : aliased Videolib.Outputs.Output;
      begin
         Videolib.Outputs.Open_Memory (Target, S, Max_Bytes => 10_000);
         Copying.Copy (Strands, Target'Access, Matroska, Report, S);
         Assert (S = Over_Limit and then Videolib.Outputs.Contents (Target)'Length = 0, "too much for memory");
      end;
   end Sinks;

   --  Cancels a copy when some of it is done.
   type Stopper is limited new Copying.Observer with record
      Token : Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
      After : Duration := 0.0;
      Seen  : Natural := 0;
      Last  : Duration := 0.0;
      Total : Duration := 0.0;
   end record;

   overriding procedure Report (Item : in out Stopper; Done, Total : Duration);

   overriding procedure Report (Item : in out Stopper; Done, Total : Duration) is
   begin
      Assert (Done >= Item.Last and then Done <= Total + 0.001, "progress goes forward");
      Item.Seen := Item.Seen + 1;
      Item.Last := Done;
      Item.Total := Total;
      if Done >= Item.After then
         Videolib.Limits.Cancel (Item.Token);
      end if;
   end Report;

   --  A target that is there stays as it is until the new one is whole, and nothing else stays in the folder.
   procedure Targets (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Folder : constant String := "fixtures/generated/targets";
      Old    : constant String := "fixtures/interop/y4m_gray_32x24.y4m";
      Before : Copying.Copy_Report;
      S      : Status_Code;

      function Files return Natural is
         Search : Ada.Directories.Search_Type;
         Found  : Ada.Directories.Directory_Entry_Type;
         Count  : Natural := 0;
      begin
         Ada.Directories.Start_Search
           (Search, Folder, "", [Ada.Directories.Ordinary_File => True, others => False]);
         while Ada.Directories.More_Entries (Search) loop
            Ada.Directories.Get_Next_Entry (Search, Found);
            Count := Count + 1;
         end loop;
         return Count;
      end Files;

      function Is_Old (Path : String) return Boolean is
        (Network_Media.Digest (Network_Media.File_Bytes (Path).all)
         = Network_Media.Digest (Network_Media.File_Bytes (Old).all));
   begin
      if Ada.Directories.Exists (Folder) then
         Ada.Directories.Delete_Tree (Folder);
      end if;
      Ada.Directories.Create_Path (Folder);
      for Container of Film_Containers loop
         declare
            Path : constant String := Folder & "/film." & Extension (Container);
         begin
            Ada.Directories.Copy_File (Old, Path);
            for Tenth in 0 .. 9 loop
               declare
                  Watcher : aliased Stopper;
                  Options : Copying.Copy_Options;
               begin
                  Watcher.After := Duration (Key_Step * Film_Parts / Second) * Tenth / 10;
                  Options.Token := Watcher.Token;
                  Options.Watcher := Watcher'Unchecked_Access;
                  Copying.Copy_File (Film, Path, Before, S, Replace => True, Options => Options);
                  Assert (S = Cancelled, Path & " is cancelled: " & S'Image);
                  Assert (Is_Old (Path) and then Files = 1, Path & " is as it was, and alone");
               end;
            end loop;
            Copying.Copy_File (Film, Path, Before, S);
            Assert (S = Invalid_Argument and then Is_Old (Path), Path & " is not replaced unasked: " & S'Image);
            --  The second piece is missing.
            declare
               Target  : aliased Videolib.Outputs.Output;
               Strands : Copying.Strand_Vectors.Vector;
               Item    : Copying.Strand := Whole (Film);
            begin
               Item.Pieces.Append (Part (Folder & "/nothing.mkv", -1, -1));
               Strands.Append (Item);
               Videolib.Outputs.Open_File (Target, Path, S);
               Assert (S = Ok, Path & " opens");
               Copying.Copy (Strands, Target'Access, Container, Before, S);
               Assert (S not in Ok | Invalid_Argument and then Before.Piece = 2, "a missing piece: " & S'Image);
               Assert (Is_Old (Path) and then Files = 1, Path & " is as it was after a failure");
            end;
            declare
               Watcher : aliased Stopper;
               Options : Copying.Copy_Options;
            begin
               Watcher.After := Duration'Last;
               Options.Watcher := Watcher'Unchecked_Access;
               Copying.Copy_File (Film, Path, Before, S, Replace => True, Options => Options);
               Assert (S = Ok and then not Is_Old (Path) and then Files = 1, Path & " is replaced: " & S'Image);
               Assert (Watcher.Seen > 10 and then abs (Watcher.Last - Watcher.Total) < 0.001, "progress is told");
            end;
            Ada.Directories.Delete_File (Path);
         end;
      end loop;
      Ada.Directories.Delete_Tree (Folder);
   end Targets;

   procedure Refusals (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Report : Copying.Copy_Report;
      S      : Status_Code;

      procedure Check (Item : Copying.Strand; Container : Container_Kind; Wanted : Status_Code; What : String) is
         Strands : Copying.Strand_Vectors.Vector;
      begin
         Strands.Append (Item);
         Assert (Copied (Strands, Container, Report, S)'Length = 0 and then S = Wanted, What & ": " & S'Image);
      end Check;

      Item  : Copying.Strand;
      None  : Copying.Strand_Vectors.Vector;
      Info  : constant Videolib.Metadata.Media_Info := Of_File (Film, Decode => False).Info;
   begin
      Assert (Copied (None, Matroska, Report, S)'Length = 0 and then S = Invalid_Argument, "nothing to copy");
      Check (Item, Matroska, Invalid_Argument, "a strand without a piece");
      Check (Whole (Film), FLV, Unsupported_Container, "a container that isn't written");
      Check (Whole (Film), IVF, Unsupported_Codec, "no track that the container takes");
      Item := Whole (Film);
      Item.Tracks.Append (77);
      Check (Item, Matroska, Invalid_Argument, "a track that isn't there");
      Item := (others => <>);
      Item.Pieces.Append (Part (Film, 2 * Second, Second));
      Check (Item, Matroska, Invalid_Argument, "an end before the beginning");
      Item := Whole (Film);
      Item.Pieces.Append (Part (Net_Folder & "rtp/mpeg2.mkv", -1, -1));
      Check (Item, Matroska, Unsupported_Feature, "pieces of other codecs");
      Assert (Report.Strand = 1 and then Report.Piece = 2, "the report names the piece");
      Copying.Copy_File (Film, "fixtures/generated/film.unknown", Report, S);
      Assert (S = Unsupported_Container and then not Ada.Directories.Exists ("fixtures/generated/film.unknown"),
              "an extension that means nothing");
      --  The writer itself.
      declare
         Target : aliased Videolib.Outputs.Output;
         Writer : Writers.Writer;
         Number : Track_Id;
         Packet : Videolib.Packets.Packet;
      begin
         Writers.Open (Writer, Target'Access, Matroska, S);
         Assert (S = Invalid_State, "an output that isn't open: " & S'Image);
         Videolib.Outputs.Open_Memory (Target, S);
         Writers.Open (Writer, Target'Access, Matroska, S);
         Assert (S = Ok and then Writers.Is_Open (Writer), "a writer opens: " & S'Image);
         Writers.Finish (Writer, S);
         Assert (S = Invalid_State, "a file without a track");
         Writers.Abandon (Writer);
         Assert (not Videolib.Outputs.Is_Open (Target), "given up without a track");
         Videolib.Outputs.Open_Memory (Target, S);
         Writers.Open (Writer, Target'Access, Matroska, S);
         Writers.Add_Track (Writer, Info.Tracks (1), Number, S);
         Assert (S = Ok, "a track: " & S'Image);
         Videolib.Packets.Create
           (Packet, (Track => Number + 1, PTS => Videolib.Timestamps.At_Tick (0), others => <>), [1, 2, 3], 100, S);
         Writers.Write (Writer, Packet, S);
         Assert (S = Invalid_Argument, "a packet of no track: " & S'Image);
         Videolib.Packets.Create (Packet, (Track => Number, others => <>), [1, 2, 3], 100, S);
         Writers.Write (Writer, Packet, S);
         Assert (S = Invalid_Argument, "a packet without a time: " & S'Image);
         Writers.Abandon (Writer);
         Assert (not Writers.Is_Open (Writer) and then not Videolib.Outputs.Is_Open (Target), "given up");
      end;
   end Refusals;

   --  Plain sound in MP4 keeps its length, and its place after a gap, in every layout.
   procedure Plain_Sound (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Videolib.Timestamps.Timestamp;
      Step : constant Tick := Second / 25;
   begin
      for Layout in Writers.Movie_Layout loop
         for Gap in Boolean loop
            declare
               What   : constant String := Layout'Image & (if Gap then " with a gap" else "");
               Target : aliased Videolib.Outputs.Output;
               Writer : Writers.Writer;
               Track  : Videolib.Tracks.Track_Info;
               Number : Track_Id;
               Packet : Videolib.Packets.Packet;
               S      : Status_Code;
               Got    : Content;
               Data   : Byte_Array (1 .. 4 * 1_920);
               Seen   : Natural := 0;
            begin
               Track.Kind := Videolib.Tracks.Audio_Track;
               Track.Codec := PCM_Audio;
               Track.Codec_Tag := +"A_PCM/INT/LIT";
               Track.Audio := (Rate_Known => True, Sample_Rate => 48_000, Channels_Known => True, Channels => 2,
                               Bits_Known => True, Bits_Per_Sample => 16, others => <>);
               Videolib.Outputs.Open_Memory (Target, S);
               Writers.Open (Writer, Target'Access, MP4, S, (Layout => Layout, others => <>));
               Writers.Add_Track (Writer, Track, Number, S);
               Assert (S = Ok, What & ": a track: " & S'Image);
               for K in 0 .. 24 loop
                  if not Gap or else K not in 10 .. 14 then
                     Data := [others => Byte (K + 1)];
                     Videolib.Packets.Create
                       (Packet,
                        (Track => Number, PTS => Videolib.Timestamps.At_Tick (Tick (K) * Step),
                         DTS => Videolib.Timestamps.At_Tick (Tick (K) * Step),
                         Duration => Videolib.Timestamps.At_Tick (Step), Keyframe => True, Random_Access => True,
                         others => <>),
                        Data, 100_000, S);
                     Writers.Write (Writer, Packet, S);
                     Assert (S = Ok, What & ": packet" & K'Image & ": " & S'Image);
                  end if;
               end loop;
               Writers.Finish (Writer, S);
               Assert (S = Ok, What & ": finished: " & S'Image);
               Got := Of_Bytes (Videolib.Outputs.Contents (Target), What);
               Assert (Got.Samples = (if Gap then 38_400 else 48_000), What & ": samples" & Got.Samples'Image);
               for P of Got.Sound loop
                  --  Everything after the gap is 200 ms later than it would be without.
                  Seen := Seen + Boolean'Pos (abs (P.From - 15 * Step) < Second / 1_000);
                  Assert (not Gap or else P.From < 10 * Step or else P.From > 15 * Step - Second / 1_000,
                          What & ": sound in the gap at" & P.From'Image);
               end loop;
               --  A packet may be as short as one frame.
               Assert (not Gap or else Seen >= 1, What & ": sound begins again where it should");
               if Layout /= Writers.Fragments then
                  Assert (Got.Info.Tracks (1).Duration /= Videolib.Timestamps.Unknown
                          and then abs (In_Nanoseconds (Got.Info.Tracks (1).Duration.Value,
                                                        Got.Info.Tracks (1).Time_Base) - Second) < Second / 1_000,
                          What & ": the length" & Got.Info.Tracks (1).Duration.Value'Image);
               end if;
            end;
         end loop;
      end loop;
   end Plain_Sound;

   overriding function Name (T : Test_Case) return AUnit.Message_String is (AUnit.Format ("writing"));

   overriding procedure Register_Tests (T : in out Test_Case) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Into_Matroska'Access, "M35-01 every sample in Matroska");
      Register_Routine (T, Into_WebM'Access, "M35-01 every sample in WebM");
      Register_Routine (T, Into_MP4'Access, "M35-01 every sample in MP4");
      Register_Routine (T, Into_MP4_First'Access, "M35-01 every sample in MP4 with its index first");
      Register_Routine (T, Into_Fragments'Access, "M35-01 every sample in fragmented MP4");
      Register_Routine (T, Into_QuickTime'Access, "M35-01 every sample in QuickTime");
      Register_Routine (T, Into_AVI'Access, "M35-01 every sample in AVI");
      Register_Routine (T, Into_TS'Access, "M35-01 every sample in transport streams");
      Register_Routine (T, Into_IVF'Access, "M35-01 every sample in IVF");
      Register_Routine (T, Into_Y4M'Access, "M35-01 every sample in Y4M");
      Register_Routine (T, Extras'Access, "M35-01 added and left out tracks, subtitles, chapters, tags and files");
      Register_Routine (T, Turns'Access, "M35-01 turned and mirrored pictures stay so");
      Register_Routine (T, Plain_Sound'Access, "M35-01 plain sound in MP4 keeps its length and its gaps");
      Register_Routine (T, Cuts'Access, "M35-02 cuts play without a gap");
      Register_Routine (T, Joins'Access, "M35-02 joins play without a gap");
      Register_Routine (T, Sinks'Access, "M35-02 full and failing sinks");
      Register_Routine (T, Targets'Access, "M35-02 a target appears whole or stays as it was");
      Register_Routine (T, Refusals'Access, "M35-02 what can't be written is refused");
   end Register_Tests;

end Videolib.Testing.Test_Writing;
