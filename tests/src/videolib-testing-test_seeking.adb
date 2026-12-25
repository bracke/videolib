with Ada.Containers.Vectors;
with Ada.Streams;
with Interfaces;
with Imagelib;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs;
with Videolib.Internal.Frame_Bridge;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib.Rendering;
with Videolib.Seeking;
with Videolib.Sources;
with Videolib.Thumbnails;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.AVI;
with Videolib_Fixtures.AVI_Set;
with Videolib_Fixtures.GIF;
with Videolib_Fixtures.GIF_Set;
with Videolib_Fixtures.Matroska;
with Videolib_Fixtures.Matroska_Set;

package body Videolib.Testing.Test_Seeking is

   use Videolib.Testing.Support;
   use type Interfaces.Unsigned_64;
   use type Interfaces.Unsigned_32;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;
   use type Videolib.Readers.Seek_Mode;
   use type Videolib.Readers.Reader_State;
   use type Videolib.Seeking.Position_State;
   use type Videolib.Timestamps.Timestamp;

   package Seeking renames Videolib.Seeking;
   package Readers renames Videolib.Readers;
   package Decoders renames Videolib.Decoders;
   package Frames renames Videolib.Frames;
   package TS renames Videolib.Timestamps;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M9 seeking, stepping and thumbnails"));

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
   Ms       : constant := 1_000_000;

   ------------------------------------------------------------------------------------------------------------
   --  The oracle: a plain linear pass over the stream with the reader and the decoder, no Videolib.Seeking.

   --  One frame of the linear pass.
   type Reference is record
      Time : Tick := 0;
      Hash : Interfaces.Unsigned_64 := 0;
      Sync : Boolean := False;
   end record;

   package Reference_Vectors is new Ada.Containers.Vectors (Natural, Reference);
   subtype Reference_List is Reference_Vectors.Vector;

   --  FNV-1a over the visible bytes of every plane (padding between rows is not part of the picture).
   function Hash (F : Frames.Frame) return Interfaces.Unsigned_64 is
      Result : Interfaces.Unsigned_64 := 16#CBF29CE484222325#;
      procedure Take (Data : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout) is
      begin
         for Row in 0 .. Layout.Height - 1 loop
            for I in 0 .. Layout.Row_Bytes - 1 loop
               Result := (Result xor Interfaces.Unsigned_64
                            (Data (Data'First + Byte_Offset (Byte_Count (Row) * Layout.Stride + I))))
                 * 16#100000001B3#;
            end loop;
         end loop;
      end Take;
   begin
      for P in 1 .. Videolib.Pixel_Formats.Plane_Count (Frames.Info (F).Layout.Format) loop
         Frames.Read_Plane (F, P, Take'Access);
      end loop;
      return Result;
   end Hash;

   function Nanoseconds (F : Frames.Frame) return Tick is
      Info   : constant Frames.Frame_Info := Frames.Info (F);
      Result : Tick;
      S      : Status_Code;
   begin
      TS.Rescale (Info.PTS.Value, Info.Time_Base, TS.Nanoseconds, Result, S);
      return Result;
   end Nanoseconds;

   function Video_Track (R : Readers.Reader; Id : Track_Id := No_Track) return Videolib.Tracks.Track_Info is
      Found : Boolean;
   begin
      return Videolib.Metadata.Find_Track
        (Readers.Inspect (R), (if Id = No_Track then Readers.Selected_Video (R) else Id), Found);
   end Video_Track;

   --  Open Data and configure a decoder for its video track (Id, or the default one).
   procedure Open_Pair
     (R       : in out Readers.Reader;
      D       : in out Decoders.Decoder;
      Data    : Byte_Array;
      Id      : Track_Id := No_Track;
      Bounds  : Videolib.Limits.Limit_Set := Defaults)
   is
      S       : Status_Code;
      Options : Readers.Reader_Options := Readers.Default_Options;
   begin
      if Id /= No_Track then
         Options.Tracks.Append (Id);
      end if;
      Readers.Open_Memory (R, Data, Options, Bounds, S);
      Check_Status (S, Ok, "open");
      Decoders.Configure (D, Video_Track (R, Id), Readers.Container (R), Bounds, S);
      Check_Status (S, Ok, "configure");
   end Open_Pair;

   --  Every frame of the stream, in presentation order, with the sync flag of the packet that made it.
   function Linear (Data : Byte_Array; Id : Track_Id := No_Track) return Reference_List is
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      P      : Videolib.Packets.Packet;
      F      : Frames.Frame;
      S      : Status_Code;
      Result : Reference_List;
      Syncs  : Reference_List;
      Track  : Track_Id;
      procedure Collect is
      begin
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
            Result.Append (Reference'(Time => Nanoseconds (F), Hash => Hash (F), Sync => False));
         end loop;
      end Collect;
   begin
      Open_Pair (R, D, Data, Id);
      Track := Decoders.Track (D);
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         if Videolib.Packets.Info (P).Track = Track then
            declare
               Info : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
               T    : Tick;
               St   : Status_Code;
            begin
               if Info.PTS.Known then
                  TS.Rescale (Info.PTS.Value, Video_Track (R, Id).Time_Base, TS.Nanoseconds, T, St);
                  Syncs.Append (Reference'(Time => T, Hash => 0, Sync => Info.Keyframe));
               end if;
            end;
            Decoders.Submit (D, P, S);
            Collect;
         end if;
      end loop;
      Decoders.Drain (D, S);
      Collect;
      --  Frames come from packets one to one here: carry the packets' sync flags over by time.
      for I in Result.First_Index .. Result.Last_Index loop
         for Q of Syncs loop
            if Q.Time = Result (I).Time and then Q.Sync then
               Result (I).Sync := True;
            end if;
         end loop;
      end loop;
      Decoders.Close (D);
      Readers.Close (R);
      return Result;
   end Linear;

   --  The frame number Mode should give for Target, or -1 for End_Of_Stream.
   function Expected (List : Reference_List; Target : Tick; Mode : Readers.Seek_Mode) return Integer is
      Before, After : Integer := -1;
   begin
      for I in List.First_Index .. List.Last_Index loop
         if List (I).Time < Target then
            Before := I;
         elsif After < 0 then
            After := I;
         end if;
      end loop;
      case Mode is
         when Readers.Exact_At_Or_After =>
            return After;
         when Readers.Nearest_Frame =>
            if After < 0 then
               return Before;
            elsif Before < 0 then
               return After;
            end if;
            return (if Target - List (Before).Time <= List (After).Time - Target then Before else After);
         when Readers.Previous_Sync =>
            --  The last sync point at or before the target; before the first one, the first one.
            declare
               Chosen : Integer := -1;
            begin
               for I in List.First_Index .. List.Last_Index loop
                  if List (I).Sync and then (Chosen < 0 or else List (I).Time <= Target) then
                     Chosen := I;
                  end if;
               end loop;
               return Chosen;
            end;
         when Readers.Next_Sync =>
            for I in List.First_Index .. List.Last_Index loop
               if List (I).Sync and then List (I).Time >= Target then
                  return I;
               end if;
            end loop;
            return -1;
      end case;
   end Expected;

   type Mode_Array is array (Positive range <>) of Readers.Seek_Mode;
   All_Modes : constant Mode_Array :=
     [Readers.Exact_At_Or_After, Readers.Nearest_Frame, Readers.Previous_Sync, Readers.Next_Sync];

   type Tick_Array is array (Positive range <>) of Tick;

   --  Seek to every target in every mode on one reader and decoder, compare with the linear pass, then
   --  step forward and back from the frame found.
   procedure Check_Targets
     (Data    : Byte_Array;
      Targets : Tick_Array;
      Label   : String;
      Id      : Track_Id := No_Track;
      Modes   : Mode_Array := All_Modes)
   is
      List   : constant Reference_List := Linear (Data, Id);
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      N      : Seeking.Navigator;
      F      : Frames.Frame;
      Result : Readers.Seek_Result;
      S      : Status_Code;
   begin
      Check (not List.Is_Empty, Label & ": linear pass");
      Open_Pair (R, D, Data, Id);
      for Mode of Modes loop
         for Target of Targets loop
            declare
               Want : constant Integer := Expected (List, Target, Mode);
               Tag  : constant String := Label & " " & Mode'Image & Target'Image;
            begin
               Seeking.Seek_Frame (N, R, D, Target, Mode, F, Result, S);
               if Want < 0 then
                  Check_Status (S, End_Of_Stream, Tag);
                  Check (Seeking.State (N) = Seeking.At_End, Tag & ": at end");
                  Seeking.Step_Forward (N, R, D, F, S);
                  Check_Status (S, End_Of_Stream, Tag & ": no frame after the end");
               else
                  Check_Status (S, Ok, Tag);
                  if S = Ok then
                     Check (Hash (F) = List (Want).Hash, Tag & ": pixels of frame" & Want'Image);
                     Check (Result.Actual = TS.At_Tick (List (Want).Time), Tag & ": actual time");
                     Check (Result.Requested = Target, Tag & ": requested time");
                     Check (Result.Exact = (if Mode in Readers.Exact_At_Or_After | Readers.Nearest_Frame then True
                                            else List (Want).Time = Target), Tag & ": exactness");
                     Check (Frames.Info (F).Generation = Decoders.Generation (D), Tag & ": current generation");
                     Check (Seeking.State (N) = Seeking.At_Frame
                            and then Seeking.Time (N) = TS.At_Tick (List (Want).Time), Tag & ": position");
                     --  One step forward, one back.
                     Seeking.Step_Forward (N, R, D, F, S);
                     if Want = List.Last_Index then
                        Check_Status (S, End_Of_Stream, Tag & ": step after the last frame");
                     else
                        Check (S = Ok and then Hash (F) = List (Want + 1).Hash, Tag & ": step forward");
                        Seeking.Step_Backward (N, R, D, F, S);
                        Check (S = Ok and then Hash (F) = List (Want).Hash
                               and then Nanoseconds (F) = List (Want).Time, Tag & ": step back");
                     end if;
                  end if;
               end if;
            end;
         end loop;
      end loop;
      Frames.Release (F);
      Decoders.Close (D);
      Readers.Close (R);
   end Check_Targets;

   ------------------------------------------------------------------------------------------------------------
   --  Fixtures

   --  A 16x16 4:2:0 gradient at 25 fps, 10 frames (0 .. 360 ms).
   function Raw_Stream return Byte_Array is (Videolib_Fixtures.Y4M_Stream (16, 16, "420jpeg", 25, 1, 10));

   --  Six MJPEG pictures at 25 fps; the index marks frames 0 and 3 as key frames.
   function MJPEG_File
     (Index  : Videolib_Fixtures.AVI.Index_Mode := Videolib_Fixtures.AVI.Relative_Idx1;
      Damage : Videolib_Fixtures.AVI.Index_Damage := Videolib_Fixtures.AVI.Intact) return Byte_Array
   is
      use Videolib_Fixtures.AVI;
      Chunks : Chunk_Vectors.Vector := Videolib_Fixtures.AVI_Set.Pictures (6);
   begin
      for I in Chunks.First_Index .. Chunks.Last_Index loop
         Chunks (I).Key := (I - Chunks.First_Index) mod 3 = 0;
      end loop;
      return Build_Bytes ([1 => Videolib_Fixtures.AVI_Set.MJPEG_Stream (16, 16)], Chunks,
                          (Index => Index, Damage => Damage, others => <>));
   end MJPEG_File;

   function GIF_File return Byte_Array is
     (Videolib_Fixtures.GIF.Encode (Videolib_Fixtures.GIF_Set.Keyframe_Animation));

   ------------------------------------------------------------------------------------------------------------
   --  A fake codec with one frame of output delay, for the delayed-frame case. Payload: 'P' and a value for
   --  a visible 1x1 gray frame; 'U' and a value for a frame without a presentation time.

   type Delay_Codec is new Videolib.Internal.Codecs.Codec_Decoder with record
      Held : Frames.Frame;
   end record;

   overriding procedure Configure
     (Codec  : in out Delay_Codec;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out Delay_Codec;
      Item   : Videolib.Packets.Packet;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Sink   : in out Videolib.Internal.Codecs.Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out Delay_Codec;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Sink   : in out Videolib.Internal.Codecs.Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out Delay_Codec; Env : in out Videolib.Internal.Codecs.Environment);

   overriding procedure Close (Codec : in out Delay_Codec);

   overriding procedure Configure
     (Codec  : in out Delay_Codec;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Status : out Status_Code) is
   begin
      Status := Ok;
   end Configure;

   overriding procedure Decode
     (Codec  : in out Delay_Codec;
      Item   : Videolib.Packets.Packet;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Sink   : in out Videolib.Internal.Codecs.Frame_Sink'Class;
      Status : out Status_Code)
   is
      use Videolib.Internal;
      Data    : constant Byte_Array := Videolib.Packets.Payload (Item);
      L       : Videolib.Pixel_Formats.Frame_Layout;
      Storage : Buffers.Shared_Buffer;
      Info    : Frames.Frame_Info;
   begin
      if Data'Length /= 2 or else Data (Data'First) not in Character'Pos ('P') | Character'Pos ('U') then
         Status := Malformed;
         return;
      end if;
      Videolib.Pixel_Formats.Compute_Layout (Videolib.Pixel_Formats.Gray_8, 1, 1, 8, 1, L, Status);
      if Status /= Ok then
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, L.Total_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      Storage.Data (Storage.Data'First) := Data (Data'Last);
      Info.Layout := L;
      Info.Visible_Width := 1;
      Info.Visible_Height := 1;
      Info.Time_Base := Videolib.Packets.Info (Item).Time_Base;
      Info.PTS := (if Data (Data'First) = Character'Pos ('U') then TS.Unknown
                   else Videolib.Packets.Info (Item).PTS);
      if not Frames.Is_Null (Codec.Held) then
         Sink.Emit (Codec.Held);
      end if;
      Codec.Held := Frame_Bridge.Make (Info, Storage);
      Status := Ok;
   end Decode;

   overriding procedure Flush
     (Codec  : in out Delay_Codec;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Sink   : in out Videolib.Internal.Codecs.Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      if not Frames.Is_Null (Codec.Held) then
         Sink.Emit (Codec.Held);
         Frames.Release (Codec.Held);
      end if;
      Status := Ok;
   end Flush;

   overriding procedure Reset (Codec : in out Delay_Codec; Env : in out Videolib.Internal.Codecs.Environment) is
   begin
      Frames.Release (Codec.Held);
   end Reset;

   overriding procedure Close (Codec : in out Delay_Codec) is
   begin
      Frames.Release (Codec.Held);
   end Close;

   function New_Delay return Videolib.Internal.Codecs.Codec_Access is (new Delay_Codec);

   --  A Matroska file of eight fake frames at 40 ms; key frames at 0 and 160 ms; no cues. Kind is the
   --  payload kind of every frame.
   function Delayed_File (Kind : Character := 'P') return Byte_Array is
      use Videolib_Fixtures.Matroska;
      use Videolib_Fixtures.Matroska_Set;
      Blocks : Videolib_Fixtures.Builder := UInt (Timestamp_Id, 0);
   begin
      for K in 0 .. 7 loop
         Blocks := Blocks & Simple (1, 40 * K, From (Byte_Array'[Character'Pos (Kind), Byte (K)]), Key => K mod 4 = 0);
      end loop;
      return Videolib_Fixtures.To_Array
        (Wrap ("matroska", Basic_Info & Basic_Tracks (Codec => "V_FAKE_DELAY") & Element (Cluster_Id, Blocks)));
   end Delayed_File;

   ------------------------------------------------------------------------------------------------------------
   --  A seekable adapter that counts the bytes it serves, fails or cancels a token at a chosen call.

   type Counting_Adapter (Length : Byte_Offset) is limited new Videolib.Sources.Source_Adapter with record
      Data      : Byte_Array (1 .. Length);
      Calls     : Natural := 0;
      Served    : Byte_Count := 0;
      Fail_At   : Natural := 0;
      Cancel_At : Natural := 0;
      Token     : Videolib.Limits.Cancellation_Token;
   end record;

   overriding procedure Read
     (Adapter : in out Counting_Adapter;
      Offset  : Byte_Count;
      Buffer  : out Byte_Array;
      Last    : out Byte_Offset;
      Status  : out Status_Code);

   overriding procedure Read
     (Adapter : in out Counting_Adapter;
      Offset  : Byte_Count;
      Buffer  : out Byte_Array;
      Last    : out Byte_Offset;
      Status  : out Status_Code)
   is
      Count : Byte_Offset;
   begin
      Adapter.Calls := Adapter.Calls + 1;
      Last := Buffer'First - 1;
      if Adapter.Calls = Adapter.Cancel_At then
         Videolib.Limits.Cancel (Adapter.Token);
      end if;
      if Adapter.Calls = Adapter.Fail_At then
         Status := Io_Error;
         return;
      end if;
      Status := Ok;
      if Offset >= Byte_Count (Adapter.Length) then
         return;
      end if;
      Count := Byte_Offset'Min (Buffer'Length, Adapter.Length - Byte_Offset (Offset));
      Buffer (Buffer'First .. Buffer'First + Count - 1) :=
        Adapter.Data (Byte_Offset (Offset) + 1 .. Byte_Offset (Offset) + Count);
      Last := Buffer'First + Count - 1;
      Adapter.Served := Adapter.Served + Byte_Count (Count);
   end Read;

   ------------------------------------------------------------------------------------------------------------
   --  M9-01

   procedure Raw_Targets (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      --  Frames at 0, 40, .. 360 ms: on frames, between them, the tie at 60 ms, before the first, beyond the end.
      Check_Targets (Raw_Stream, [0, 40 * Ms, 50 * Ms, 60 * Ms, 61 * Ms, 359 * Ms, 360 * Ms, 361 * Ms, -5 * Ms,
                                  1_000 * Ms], "y4m");
   end Raw_Targets;

   procedure Raw_Pixels (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      N      : Seeking.Navigator;
      F      : Frames.Frame;
      Result : Readers.Seek_Result;
      S      : Status_Code;
   begin
      --  Independently of the linear pass: the samples of the generator's formula.
      Open_Pair (R, D, Raw_Stream);
      Seeking.Seek_Frame (N, R, D, 130 * Ms, Readers.Exact_At_Or_After, F, Result, S);
      Check (S = Ok and then Result.Actual = TS.At_Tick (160 * Ms), "frame 4");
      for Y in 0 .. 15 loop
         for X in 0 .. 15 loop
            Check (Frames.Sample (F, 1, X, Y) = Videolib_Fixtures.Sample (Videolib_Fixtures.Gradient, 1, X, Y, 4, 16),
                   "luma of frame 4 at" & X'Image & Y'Image);
         end loop;
      end loop;
      Check (Frames.Sample (F, 2, 3, 5) = Videolib_Fixtures.Sample (Videolib_Fixtures.Gradient, 2, 3, 5, 4, 8),
             "chroma of frame 4");
      Check (Result.Sync_Time = TS.At_Tick (120 * Ms), "every Y4M frame is a sync point");
      Decoders.Close (D);
      Readers.Close (R);
   end Raw_Pixels;

   procedure MJPEG_Targets (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Targets : constant Tick_Array := [0, 50 * Ms, 90 * Ms, 120 * Ms, 130 * Ms, 200 * Ms, 201 * Ms, -1, 500 * Ms];
   begin
      --  Pre-roll from the key frame at 0 or 120 ms; frames before the target are discarded.
      Check_Targets (MJPEG_File, Targets, "mjpeg idx1");
      Check_Targets (MJPEG_File (Videolib_Fixtures.AVI.OpenDML), Targets, "mjpeg OpenDML");
   end MJPEG_Targets;

   procedure GIF_Targets (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      --  Composed frames depend on their predecessors: replay from the sync point at frame 0 or 3.
      Check_Targets (GIF_File, [0, 45 * Ms * 10, 50 * Ms * 10, 250 * Ms, 300 * Ms, 690 * Ms, 2_000 * Ms, -1], "gif");
   end GIF_Targets;

   procedure Indexes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Targets : constant Tick_Array := [0, 90 * Ms, 200 * Ms, 500 * Ms];
      R       : Readers.Reader;
      D       : Decoders.Decoder;
   begin
      --  No index: a bounded lazy scan finds the sync points.
      Check_Targets (MJPEG_File (Videolib_Fixtures.AVI.No_Index), Targets, "mjpeg without index",
                     Modes => [Readers.Exact_At_Or_After, Readers.Nearest_Frame]);
      --  A malformed index is not trusted: the verified scan replaces it and seeking stays exact.
      declare
         Data : constant Byte_Array :=
           MJPEG_File (Videolib_Fixtures.AVI.Relative_Idx1, Videolib_Fixtures.AVI.Entry_Outside_Movi);
      begin
         Open_Pair (R, D, Data);
         Check (Videolib.Diagnostics.Contains (Readers.Inspect (R).Diagnostics,
                                               Videolib.Diagnostics.Avi_Index_Fallback_Scan), "index refused");
         Decoders.Close (D);
         Readers.Close (R);
         Check_Targets (Data, Targets, "mjpeg with a malformed index",
                        Modes => [Readers.Exact_At_Or_After, Readers.Nearest_Frame]);
      end;
      --  Matroska without cues: the lazy key index.
      Check_Targets (Videolib_Fixtures.To_Array (Videolib_Fixtures.Matroska_Set.MJPEG_Unknown_Sizes.File),
                     [0, 30 * Ms, 1_000 * Ms], "matroska without cues",
                     Modes => [Readers.Exact_At_Or_After, Readers.Nearest_Frame]);
   end Indexes;

   procedure Not_Seekable (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data    : constant Byte_Array := Raw_Stream;
      Adapter : aliased Counting_Adapter (Data'Length);
      Source  : aliased Videolib.Sources.Source;
      R       : Readers.Reader;
      D       : Decoders.Decoder;
      N       : Seeking.Navigator;
      F       : Frames.Frame;
      Result  : Readers.Seek_Result;
      S       : Status_Code;
   begin
      Adapter.Data := Data;
      Videolib.Sources.Open_Adapter (Source, Adapter'Access, (others => <>), Defaults, S);
      Readers.Open (R, Source, Readers.Default_Options, Defaults, S);
      Check_Status (S, Ok, "forward-only open");
      Decoders.Configure (D, Video_Track (R), Readers.Container (R), Defaults, S);
      for Mode of All_Modes loop
         Seeking.Seek_Frame (N, R, D, 80 * Ms, Mode, F, Result, S);
         Check_Status (S, Videolib.Not_Seekable, "forward-only " & Mode'Image);
         Check (Seeking.State (N) = Seeking.Not_Started, "position unchanged");
      end loop;
      Seeking.Step_Forward (N, R, D, F, S);
      Check (S = Ok and then Nanoseconds (F) = 0, "a refused seek consumed nothing");
      Seeking.Step_Forward (N, R, D, F, S);
      Check (S = Ok and then Nanoseconds (F) = 40 * Ms, "forward steps work");
      Seeking.Step_Backward (N, R, D, F, S);
      Check_Status (S, Videolib.Not_Seekable, "no backward step without random access");
      Check (Seeking.State (N) = Seeking.At_Frame and then Seeking.Time (N) = TS.At_Tick (40 * Ms), "kept");
      Seeking.Step_Forward (N, R, D, F, S);
      Check (S = Ok and then Nanoseconds (F) = 80 * Ms, "stepping goes on after the refusal");
      Decoders.Close (D);
      Readers.Close (R);
   end Not_Seekable;

   ------------------------------------------------------------------------------------------------------------
   --  M9-02

   procedure Thumbnail_Times (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      --  Monochrome full range: RGB equals luma, so the expected pixels are the generator's formula.
      Data    : constant Byte_Array :=
        Videolib_Fixtures.Y4M_Stream (16, 16, "mono", 25, 1, 10, Extra => " XCOLORRANGE=FULL");
      Image   : Imagelib.Image;
      Report  : Videolib.Thumbnails.Thumbnail_Report;
      S       : Status_Code;
      Request : Videolib.Thumbnails.Thumbnail_Request := Videolib.Thumbnails.Default_Request;

      procedure Check_Gray (Frame : Natural; Label : String) is
         Ok_All : Boolean := True;
      begin
         Check (Image.Width = 16 and then Image.Height = 16, Label & ": size kept (no enlargement)");
         for Y in 0 .. 15 loop
            for X in 0 .. 15 loop
               declare
                  V : constant Natural := Videolib_Fixtures.Sample (Videolib_Fixtures.Gradient, 1, X, Y, Frame, 16);
                  I : constant Natural := 4 * (Y * 16 + X);
               begin
                  Ok_All := Ok_All and then Natural (Image.Pixels.Element (I)) = V
                    and then Natural (Image.Pixels.Element (I + 1)) = V
                    and then Natural (Image.Pixels.Element (I + 2)) = V and then Image.Pixels.Element (I + 3) = 255;
               end;
            end loop;
         end loop;
         Check (Ok_All, Label & ": pixels of frame" & Frame'Image);
      end Check_Gray;
   begin
      Videolib.Thumbnails.Extract_Memory (Data, Request, Image, Report, S);
      Check_Status (S, Ok, "first frame");
      Check (Report.Actual = TS.At_Tick (0) and then Report.Time_Status = Ok and then Report.Exact
             and then not Report.Requested.Known, "first frame times");
      Check_Gray (0, "first frame");

      Request.Policy := Videolib.Thumbnails.At_Time;
      Request.Time := 130 * Ms;
      Videolib.Thumbnails.Extract_Memory (Data, Request, Image, Report, S);
      Check (S = Ok and then Report.Requested = TS.At_Tick (130 * Ms) and then Report.Actual = TS.At_Tick (160 * Ms),
             "at 130 ms: frame 4 at 160 ms");
      Check_Gray (4, "at 130 ms");

      Request.Mode := Readers.Nearest_Frame;
      Videolib.Thumbnails.Extract_Memory (Data, Request, Image, Report, S);
      Check (S = Ok and then Report.Actual = TS.At_Tick (120 * Ms), "nearest to 130 ms is frame 3");
      Check_Gray (3, "nearest");

      Request.Mode := Readers.Exact_At_Or_After;
      Request.Time := 10_000 * Ms;
      Videolib.Thumbnails.Extract_Memory (Data, Request, Image, Report, S);
      Check_Status (S, End_Of_Stream, "beyond the end");
      Check (Image.Width = 0 and then Image.Pixels.Is_Empty, "no image beyond the end");

      Request.Policy := Videolib.Thumbnails.At_Fraction;
      Request.Numerator := 1;
      Request.Denominator := 2;
      --  A YUV4MPEG2 stream does not declare its length: a fraction of it is explicitly unavailable.
      Videolib.Thumbnails.Extract_Memory (Data, Request, Image, Report, S);
      Check_Status (S, Timestamp_Unavailable, "no duration, no fraction");
      --  Six AVI frames at 25 fps last 240 ms; half is frame 3 at 120 ms.
      Videolib.Thumbnails.Extract_Memory (MJPEG_File, Request, Image, Report, S);
      Check (S = Ok and then Report.Requested = TS.At_Tick (120 * Ms) and then Report.Actual = TS.At_Tick (120 * Ms)
             and then Image.Width = 16, "half of 240 ms");
      Request.Numerator := 2;
      Request.Denominator := 3;
      Videolib.Thumbnails.Extract_Memory (MJPEG_File, Request, Image, Report, S);
      Check (S = Ok and then Report.Requested = TS.At_Tick (160 * Ms) and then Report.Actual = TS.At_Tick (160 * Ms),
             "two thirds of 240 ms");
      Request.Numerator := 1;
      Request.Denominator := 7;
      Videolib.Thumbnails.Extract_Memory (MJPEG_File, Request, Image, Report, S);
      Check (S = Ok and then Report.Requested = TS.At_Tick (34_285_714) and then Report.Actual = TS.At_Tick (40 * Ms),
             "a seventh, floored to nanoseconds");
      Request.Numerator := 3;
      Request.Denominator := 2;
      Videolib.Thumbnails.Extract_Memory (MJPEG_File, Request, Image, Report, S);
      Check_Status (S, Invalid_Argument, "a fraction above one");
   end Thumbnail_Times;

   procedure Thumbnail_Scaling (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data    : constant Byte_Array := Raw_Stream;
      Full    : Imagelib.Image;
      Image   : Imagelib.Image;
      Report  : Videolib.Thumbnails.Thumbnail_Report;
      Render  : Videolib.Rendering.Render_Report;
      S       : Status_Code;
      Request : Videolib.Thumbnails.Thumbnail_Request :=
        (Videolib.Thumbnails.Default_Request with delta Policy => Videolib.Thumbnails.At_Time, Time => 200 * Ms);
      R       : Readers.Reader;
      D       : Decoders.Decoder;
      N       : Seeking.Navigator;
      F       : Frames.Frame;
      Result  : Readers.Seek_Result;
   begin
      --  The thumbnail is the rendering of the frame the seek finds, scaled by the same rule.
      Open_Pair (R, D, Data);
      Seeking.Seek_Frame (N, R, D, 200 * Ms, Readers.Exact_At_Or_After, F, Result, S);
      Videolib.Rendering.Render (F, Full, Render, S);
      Check_Status (S, Ok, "full render");
      Decoders.Close (D);
      Readers.Close (R);

      Request.Render.Width := 8;
      Request.Render.Height := 8;
      Videolib.Thumbnails.Extract_Memory (Data, Request, Image, Report, S);
      Check_Status (S, Ok, "fitted thumbnail");
      declare
         Want : constant Imagelib.Image := Imagelib.Scale (Full, 8, 8);
      begin
         Check (Image.Width = 8 and then Image.Height = 8 and then Report.Render.Width = 8, "fitted within 8 x 8");
         Check (Imagelib.Byte_Vectors."=" (Image.Pixels, Want.Pixels), "scaled pixels");
      end;
      Request.Render.Mode := Videolib.Rendering.Exact_Size;
      Request.Render.Width := 20;
      Request.Render.Height := 10;
      Videolib.Thumbnails.Extract_Memory (Data, Request, Image, Report, S);
      Check (S = Ok and then Image.Width = 20 and then Image.Height = 10
             and then Imagelib.Byte_Vectors."=" (Image.Pixels, Imagelib.Scale (Full, 20, 10).Pixels), "exact size");
   end Thumbnail_Scaling;

   procedure Thumbnail_Unknown_Time (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data    : constant Byte_Array := Delayed_File ('U');
      R       : Readers.Reader;
      D       : Decoders.Decoder;
      N       : Seeking.Navigator;
      Image   : Imagelib.Image;
      Report  : Videolib.Thumbnails.Thumbnail_Report;
      S       : Status_Code;
   begin
      Videolib.Internal.Codecs.Test_Factory := New_Delay'Access;
      Open_Pair (R, D, Data, Id => 1);
      Videolib.Thumbnails.Extract (N, R, D, Videolib.Thumbnails.Default_Request, Image, Report, S);
      Check_Status (S, Ok, "a frame without a time still makes a thumbnail");
      Check (not Report.Actual.Known and then Report.Time_Status = Timestamp_Unavailable, "unknown time explicit");
      Check (Image.Width = 1 and then Image.Height = 1, "its image");
      Check (Seeking.State (N) = Seeking.Unknown_Position, "no position after a frame without a time");
      Videolib.Thumbnails.Extract
        (N, R, D, (Videolib.Thumbnails.Default_Request with delta Policy => Videolib.Thumbnails.At_Time, Time => 0),
         Image, Report, S);
      Check_Status (S, Timestamp_Unavailable, "no time seek without frame times");
      declare
         F : Frames.Frame;
      begin
         Seeking.Step_Forward (N, R, D, F, S);
         Check_Status (S, Invalid_State, "stepping needs a known position");
      end;
      Decoders.Close (D);
      Readers.Close (R);
      Videolib.Internal.Codecs.Test_Factory := null;
   end Thumbnail_Unknown_Time;

   ------------------------------------------------------------------------------------------------------------
   --  M9-03

   procedure Bounded_Preroll (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data   : constant Byte_Array := GIF_File;
      List   : constant Reference_List := Linear (Data);
      Tight  : constant Videolib.Limits.Limit_Set := (Defaults with delta Max_Seek_Scan_Packets => 3);
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      N      : Seeking.Navigator;
      F      : Frames.Frame;
      Result : Readers.Seek_Result;
      S      : Status_Code;
   begin
      Open_Pair (R, D, Data);
      --  Frame 7 needs five packets from the sync point at frame 3.
      Seeking.Seek_Frame (N, R, D, List (7).Time, Readers.Exact_At_Or_After, F, Result, S, Tight);
      Check_Status (S, Over_Limit, "pre-roll beyond Max_Seek_Scan_Packets");
      Check (Frames.Is_Null (F), "no frame from a failed seek");
      Check (Seeking.State (N) = Seeking.Unknown_Position, "position unknown after a failed seek");
      Seeking.Step_Forward (N, R, D, F, S);
      Check_Status (S, Invalid_State, "no step from an unknown position");
      Seeking.Step_Backward (N, R, D, F, S);
      Check_Status (S, Invalid_State, "no backward step from an unknown position");
      Seeking.Seek_Frame (N, R, D, List (5).Time, Readers.Exact_At_Or_After, F, Result, S, Tight);
      Check (S = Ok and then Hash (F) = List (5).Hash, "a seek within the bound recovers");
      Seeking.Seek_Frame (N, R, D, List (7).Time, Readers.Exact_At_Or_After, F, Result, S);
      Check (S = Ok and then Hash (F) = List (7).Hash, "default bounds suffice");

      --  Cancellation before anything moves keeps the position.
      declare
         Token : constant Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
      begin
         Videolib.Limits.Cancel (Token);
         Seeking.Seek_Frame (N, R, D, 0, Readers.Exact_At_Or_After, F, Result, S, Defaults, Token);
         Check_Status (S, Cancelled, "cancelled seek");
         Check (Seeking.State (N) = Seeking.At_Frame and then Seeking.Time (N) = TS.At_Tick (List (7).Time),
                "cancelled before moving: position kept");
      end;
      Decoders.Close (D);
      Readers.Close (R);
   end Bounded_Preroll;

   procedure Failed_Seeks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data : constant Byte_Array := Videolib_Fixtures.Y4M_Stream (160, 120, "420jpeg", 25, 1, 30);
      Frame_Bytes : constant Byte_Count := 160 * 120 * 3 / 2;
      Window      : constant Byte_Count := 64 * 1024;

      --  Open over a counting adapter.
      procedure Run (Fail_At, Cancel_At : Natural; Label : String) is
         Adapter : aliased Counting_Adapter (Data'Length);
         Source  : aliased Videolib.Sources.Source;
         R       : Readers.Reader;
         D       : Decoders.Decoder;
         N       : Seeking.Navigator;
         F       : Frames.Frame;
         Result  : Readers.Seek_Result;
         S       : Status_Code;
         Opened  : Natural;
      begin
         Adapter.Data := Data;
         Adapter.Token := Videolib.Limits.New_Token;
         Videolib.Sources.Open_Adapter
           (Source, Adapter'Access, (Seekable => True, Size_Known => True, Size => Data'Length, Live => False),
            Defaults, S);
         Readers.Open (R, Source, Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, Label & ": open");
         Decoders.Configure (D, Video_Track (R), Readers.Container (R), Defaults, S);
         Opened := Adapter.Calls;
         Adapter.Served := 0;
         Adapter.Fail_At := (if Fail_At > 0 then Opened + Fail_At else 0);
         Adapter.Cancel_At := (if Cancel_At > 0 then Opened + Cancel_At else 0);
         Seeking.Seek_Frame (N, R, D, 800 * Ms, Readers.Exact_At_Or_After, F, Result, S, Defaults, Adapter.Token);
         if Fail_At = 0 and then Cancel_At = 0 then
            Check_Status (S, Ok, Label);
            Check (Nanoseconds (F) = 800 * Ms and then Hash (F) /= 0, Label & ": frame 20");
            --  No hidden full-file read: the seek read about one frame, not the 30 before it.
            --  The YUV4MPEG2 frame index is built lazily by walking FRAME headers up to the target (sources read
            --  ahead in windows of 64 KiB): never beyond the frame after it.
            Check (Adapter.Served <= 22 * Frame_Bytes + 2 * Window, Label & ": first seek bytes"
                   & Adapter.Served'Image);
            --  Within the index, a seek reads the frame it decodes.
            Seeking.Seek_Frame (N, R, D, 400 * Ms, Readers.Exact_At_Or_After, F, Result, S);
            Adapter.Served := 0;
            Seeking.Seek_Frame (N, R, D, 800 * Ms, Readers.Exact_At_Or_After, F, Result, S);
            Check (S = Ok and then Nanoseconds (F) = 800 * Ms, Label & ": indexed seek");
            Check (Adapter.Served <= Frame_Bytes + 2 * Window, Label & ": indexed seek bytes" & Adapter.Served'Image);
            Adapter.Served := 0;
            Seeking.Step_Backward (N, R, D, F, S);
            Check (S = Ok and then Nanoseconds (F) = 760 * Ms, Label & ": step back");
            Check (Adapter.Served <= 3 * Frame_Bytes + 4 * Window, Label & ": step back reads two frames, bytes"
                   & Adapter.Served'Image);
            Check (Adapter.Served < Data'Length / 2, Label & ": far less than the file");
         else
            Check_Status (S, (if Fail_At > 0 then Io_Error else Cancelled), Label);
            Check (Frames.Is_Null (F), Label & ": no frame");
            Check (Seeking.State (N) = Seeking.Unknown_Position, Label & ": position unknown");
            Seeking.Step_Forward (N, R, D, F, S);
            Check_Status (S, Invalid_State, Label & ": no step");
            if Readers.State (R) /= Readers.Failed then
               Adapter.Fail_At := 0;
               Adapter.Cancel_At := 0;
               Seeking.Seek_Frame (N, R, D, 40 * Ms, Readers.Exact_At_Or_After, F, Result, S);
               Check (S = Ok and then Nanoseconds (F) = 40 * Ms, Label & ": a new seek recovers");
            else
               Seeking.Seek_Frame (N, R, D, 40 * Ms, Readers.Exact_At_Or_After, F, Result, S);
               Check_Status (S, Invalid_State, Label & ": a failed reader must be reopened");
            end if;
         end if;
         Decoders.Close (D);
         Readers.Close (R);
      end Run;
   begin
      Run (0, 0, "intact");
      Run (1, 0, "read failure during pre-roll");
      Run (0, 1, "cancelled during pre-roll");
   end Failed_Seeks;

   procedure No_Stale_Frames (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data   : constant Byte_Array := Raw_Stream;
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      N      : Seeking.Navigator;
      F, Old : Frames.Frame;
      Result : Readers.Seek_Result;
      S      : Status_Code;
   begin
      Open_Pair (R, D, Data);
      Seeking.Seek_Frame (N, R, D, 50 * Ms, Readers.Nearest_Frame, Old, Result, S);
      Check (S = Ok and then Nanoseconds (Old) = 40 * Ms, "nearest holds the next frame");
      Seeking.Seek_Frame (N, R, D, 200 * Ms, Readers.Exact_At_Or_After, F, Result, S);
      Check (Frames.Info (F).Generation > Frames.Info (Old).Generation, "a new generation after the seek");
      Seeking.Step_Forward (N, R, D, F, S);
      Check (S = Ok and then Nanoseconds (F) = 240 * Ms, "the held frame of the earlier seek is not delivered");
      --  A held frame, then the decoder is reset behind the navigator's back.
      Seeking.Seek_Frame (N, R, D, 50 * Ms, Readers.Nearest_Frame, F, Result, S);
      Decoders.Reset (D, S);
      Seeking.Step_Forward (N, R, D, F, S);
      Check_Status (S, Invalid_State, "an outside reset makes the position unknown");
      Check (Seeking.State (N) = Seeking.Unknown_Position, "unknown");
      --  The reader moved behind the navigator's back.
      Seeking.Seek_Frame (N, R, D, 80 * Ms, Readers.Exact_At_Or_After, F, Result, S);
      Readers.Seek (R, 1, 0, Readers.Previous_Sync, Result, S);
      Seeking.Step_Forward (N, R, D, F, S);
      Check_Status (S, Invalid_State, "an outside reader seek makes the position unknown");
      --  Forget hands the position back to the caller.
      Decoders.Reset (D, S);
      Seeking.Forget (N);
      Seeking.Step_Forward (N, R, D, F, S);
      Check (S = Ok and then Nanoseconds (F) = 0, "after Forget, stepping continues from the reader's position");
      --  A decoder of a track the reader does not have.
      Decoders.Close (D);
      Seeking.Seek_Frame (N, R, D, 0, Readers.Exact_At_Or_After, F, Result, S);
      Check_Status (S, Invalid_State, "an unconfigured decoder");
      Readers.Close (R);
   end No_Stale_Frames;

   ------------------------------------------------------------------------------------------------------------
   --  M9-04

   procedure Repeated_Seeks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data   : constant Byte_Array := GIF_File;
      List   : constant Reference_List := Linear (Data);
      Last   : constant Tick := List.Last_Element.Time;
      Seed   : Interfaces.Unsigned_32 := 12_345;
      F      : Frames.Frame;
      Result : Readers.Seek_Result;
      S      : Status_Code;
      Live, Peak : Byte_Count;
   begin
      for Cycle in 1 .. 25 loop
         declare
            R : Readers.Reader;
            D : Decoders.Decoder;
            N : Seeking.Navigator;
         begin
            Open_Pair (R, D, Data);
            for K in 1 .. 8 loop
               Seed := Seed * 1_103_515_245 + 12_345;
               declare
                  Target : constant Tick := Tick (Seed / 65_536) mod (Last + 100 * Ms);
                  Mode   : constant Readers.Seek_Mode :=
                    All_Modes (All_Modes'First + Natural (Seed mod 4));
                  Want   : constant Integer := Expected (List, Target, Mode);
               begin
                  Seeking.Seek_Frame (N, R, D, Target, Mode, F, Result, S);
                  if Want < 0 then
                     Check_Status (S, End_Of_Stream, "cycle" & Cycle'Image & Target'Image);
                  else
                     Check (S = Ok and then Hash (F) = List (Want).Hash, "cycle" & Cycle'Image & Target'Image);
                  end if;
               end;
            end loop;
            Frames.Release (F);
            Seeking.Forget (N);
            Decoders.Close (D);
            Decoders.Accounting (D, Live, Peak);
            Check (Live = 0, "nothing charged after close, cycle" & Cycle'Image & Live'Image);
            Readers.Close (R);
            Readers.Accounting (R, Live, Peak);
            Check (Live = 0, "reader charges nothing after close, cycle" & Cycle'Image & Live'Image);
         end;
      end loop;
   end Repeated_Seeks;

   procedure Retained_Frames (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data   : constant Byte_Array := Raw_Stream;
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      Kept   : array (1 .. 3) of Frames.Frame;
      Kept_Frame : constant array (1 .. 3) of Natural := [3, 5, 8];
      F      : Frames.Frame;
      Result : Readers.Seek_Result;
      S      : Status_Code;
      Live, Peak, Before : Byte_Count;
   begin
      Open_Pair (R, D, Data);
      declare
         N : Seeking.Navigator;
      begin
         for K in Kept'Range loop
            Seeking.Seek_Frame (N, R, D, Tick (K) * 100 * Ms, Readers.Exact_At_Or_After, Kept (K), Result, S);
            Check_Status (S, Ok, "retained seek" & K'Image);
         end loop;
         Seeking.Seek_Frame (N, R, D, 50 * Ms, Readers.Nearest_Frame, F, Result, S);
         Decoders.Accounting (D, Before, Peak);
         Frames.Release (F);
         Decoders.Accounting (D, Live, Peak);
         Check (Live < Before, "releasing the delivered frame returns its bytes");
         Before := Live;
         Seeking.Forget (N);
         Decoders.Accounting (D, Live, Peak);
         Check (Live < Before, "the frame held by the navigator is charged until Forget");
      end;
      Decoders.Close (D);
      Readers.Close (R);
      Decoders.Accounting (D, Live, Peak);
      Check (Live > 0, "the retained frames stay charged after close");
      Before := Live;
      for K in Kept'Range loop
         --  At or after 100, 200 and 300 ms: frames 3, 5 and 8.
         Check (Nanoseconds (Kept (K)) = Tick (Kept_Frame (K)) * 40 * Ms, "retained frame time" & K'Image);
         Check (Frames.Sample (Kept (K), 1, 1, 1) =
                  Videolib_Fixtures.Sample (Videolib_Fixtures.Gradient, 1, 1, 1, Kept_Frame (K), 16),
                "retained pixels valid after close" & K'Image);
         Frames.Release (Kept (K));
         Decoders.Accounting (D, Live, Peak);
         --  Each frame of the same layout returns the same charge: a third of what was retained.
         Check (Live * 3 = Before * Byte_Count (3 - K), "frame" & K'Image & " returns its charge" & Live'Image);
      end loop;
      Decoders.Accounting (D, Live, Peak);
      Check (Live = 0, "zero after the caller releases its frames");
   end Retained_Frames;

   procedure Delayed_Frames (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data   : constant Byte_Array := Delayed_File;
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      N      : Seeking.Navigator;
      F      : Frames.Frame;
      Result : Readers.Seek_Result;
      S      : Status_Code;

      procedure Expect (Value : Natural; Label : String) is
      begin
         Check (S = Ok and then not Frames.Is_Null (F) and then Frames.Sample (F, 1, 0, 0) = Value
                and then Nanoseconds (F) = Tick (Value) * 40 * Ms, Label & ": frame" & Value'Image);
      end Expect;
   begin
      Videolib.Internal.Codecs.Test_Factory := New_Delay'Access;
      --  The oracle and the generic checks apply to a delaying decoder too.
      Check_Targets (Data, [0, 100 * Ms, 160 * Ms, 200 * Ms, 279 * Ms, 280 * Ms, 281 * Ms, 900 * Ms], "delayed",
                     Id => 1);
      Open_Pair (R, D, Data, Id => 1);
      --  The last frame comes out of the decoder only when it is drained.
      Seeking.Seek_Frame (N, R, D, 280 * Ms, Readers.Exact_At_Or_After, F, Result, S);
      Expect (7, "last frame after the drain");
      Check (Result.Sync_Time = TS.At_Tick (160 * Ms), "from the key frame at 160 ms");
      Seeking.Step_Forward (N, R, D, F, S);
      Check_Status (S, End_Of_Stream, "after the last frame");
      --  Backward across a key frame: frame 4 is a sync point, frame 3 needs the earlier one.
      Seeking.Seek_Frame (N, R, D, 160 * Ms, Readers.Exact_At_Or_After, F, Result, S);
      Expect (4, "key frame");
      Seeking.Step_Backward (N, R, D, F, S);
      Expect (3, "step back across the key frame");
      Seeking.Step_Forward (N, R, D, F, S);
      Expect (4, "held frame");
      Seeking.Step_Forward (N, R, D, F, S);
      Expect (5, "decoding continues");
      --  Back to the first frame, then no further.
      Seeking.Seek_Frame (N, R, D, 40 * Ms, Readers.Exact_At_Or_After, F, Result, S);
      Seeking.Step_Backward (N, R, D, F, S);
      Expect (0, "first frame");
      Seeking.Step_Backward (N, R, D, F, S);
      Check_Status (S, End_Of_Stream, "nothing before the first frame");
      Check (Seeking.State (N) = Seeking.At_Frame and then Seeking.Time (N) = TS.At_Tick (0), "position kept");
      Seeking.Step_Forward (N, R, D, F, S);
      Expect (1, "forward after the refusal");
      --  A bound on all attempts together.
      Seeking.Seek_Frame (N, R, D, 160 * Ms, Readers.Exact_At_Or_After, F, Result, S);
      Seeking.Step_Backward (N, R, D, F, S, (Defaults with delta Max_Seek_Scan_Packets => 3));
      Check_Status (S, Over_Limit, "backward step bounded");
      Decoders.Close (D);
      Readers.Close (R);
      Videolib.Internal.Codecs.Test_Factory := null;
   end Delayed_Frames;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Raw_Targets'Access,
                        "M9-01 raw: targets on, between, before and after frames in every mode; steps");
      Register_Routine (T, Raw_Pixels'Access, "M9-01 raw: sought frame equals the generator's samples");
      Register_Routine (T, MJPEG_Targets'Access, "M9-01 MJPEG: pre-roll from index key frames, idx1 and OpenDML");
      Register_Routine (T, GIF_Targets'Access, "M9-01 GIF: composed frames after seeks to sync points");
      Register_Routine (T, Indexes'Access, "M9-01 missing and malformed indexes: verified scan, exact seeks");
      Register_Routine (T, Not_Seekable'Access, "M9-01 non-seekable input refuses seeks and backward steps");
      Register_Routine (T, Thumbnail_Times'Access, "M9-02 thumbnails at times and fractions with expected pixels");
      Register_Routine (T, Thumbnail_Scaling'Access, "M9-02 thumbnail scaling equals the rendering rule");
      Register_Routine (T, Thumbnail_Unknown_Time'Access, "M9-02 unknown frame time is explicit");
      Register_Routine (T, Bounded_Preroll'Access, "M9-03 bounded pre-roll, cancellation and state after failure");
      Register_Routine (T, Failed_Seeks'Access, "M9-03 failed and cancelled seeks; no hidden full-file read");
      Register_Routine (T, No_Stale_Frames'Access, "M9-03 no stale frames after seeks and outside changes");
      Register_Routine (T, Repeated_Seeks'Access, "M9-04 repeated seek and close with zero accounting after close");
      Register_Routine (T, Retained_Frames'Access, "M9-04 retained frame memory accounting");
      Register_Routine (T, Delayed_Frames'Access, "M9-04 delayed frames, drain and backward steps (fake decoder)");
   end Register_Tests;

end Videolib.Testing.Test_Seeking;
