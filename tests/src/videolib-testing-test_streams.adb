with Ada.Containers.Vectors;
with GNAT.MD5;
with Interfaces;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib.Sources;
with Videolib.Testing.Support;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib_Fixtures.MPEG;

package body Videolib.Testing.Test_Streams is

   use Videolib.Testing.Support;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element_Array;
   use type Videolib.Tracks.Track_Kind;

   package Decoders renames Videolib.Decoders;
   package Diagnostics renames Videolib.Diagnostics;
   package Frames renames Videolib.Frames;
   package Muxer renames Videolib_Fixtures.MPEG;
   package Packets renames Videolib.Packets;
   package Readers renames Videolib.Readers;

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

   --  25 pictures a second.
   Step : constant := 3_600;

   subtype Digest is String (1 .. 32);
   package Digest_Vectors is new Ada.Containers.Vectors (Positive, Digest);
   use type Digest_Vectors.Vector;
   use type Ada.Containers.Count_Type;
   package Tick_Vectors is new Ada.Containers.Vectors (Positive, Tick);
   use type Tick_Vectors.Vector;

   --  What reading and decoding a stream gave.
   type Outcome is record
      Opened    : Status_Code := Ok;
      Kind      : Container_Kind := Unknown_Container;
      Tracks    : Natural := 0;
      Seekable  : Boolean := False;
      Packets   : Natural := 0;
      Pictures  : Digest_Vectors.Vector;
      Times     : Tick_Vectors.Vector;
      Status    : Status_Code := Ok;
      Damaged   : Natural_64 := 0;
      Notes     : Diagnostics.Diagnostic_List;
   end record;

   overriding function Name (T : Test) return AUnit.Message_String is
     (AUnit.Format ("M24 transport and program streams"));

   function Digest_Of (F : Frames.Frame) return Digest is
      Info    : constant Frames.Frame_Info := Frames.Info (F);
      Context : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
      S       : Status_Code;
   begin
      for P in 1 .. Videolib.Pixel_Formats.Plane_Count (Info.Layout.Format) loop
         declare
            Size  : constant Videolib.Pixel_Formats.Plane_Layout := Info.Layout.Planes (P);
            Bytes : Byte_Array (1 .. Byte_Offset (Size.Width) * Byte_Offset (Size.Height));
         begin
            Frames.Copy_Plane (F, P, Bytes, Byte_Count (Size.Width), S);
            Check_Status (S, Ok, "plane copied");
            GNAT.MD5.Update (Context, Bytes);
         end;
      end loop;
      return GNAT.MD5.Digest (Context);
   end Digest_Of;

   --  Read what R, which was opened with status Opened, has of video track Number, and decode it.
   procedure Run
     (R : in out Readers.Reader; Opened : Status_Code; Result : out Outcome; Number : Positive := 1;
      Bounds : Videolib.Limits.Limit_Set := Defaults)
   is
      D : Decoders.Decoder;
      P : Packets.Packet;
      F : Frames.Frame;
      S : Status_Code := Opened;

      procedure Take is
         G : Status_Code;
      begin
         loop
            Decoders.Receive (D, F, G);
            exit when G /= Ok;
            Result.Pictures.Append (Digest_Of (F));
            Result.Times.Append (Frames.Info (F).PTS.Value);
         end loop;
      end Take;
   begin
      Result := (Opened => Opened, others => <>);
      if S = Ok then
         Result.Kind := Readers.Container (R);
         Result.Tracks := Natural (Readers.Inspect (R).Tracks.Length);
         Result.Seekable := Readers.Can_Seek (R);
         if Number > 1 then
            Readers.Select_Tracks (R, [Track_Id (Number)], S);
            Check_Status (S, Ok, "track selected");
         end if;
         Decoders.Configure
           (D, Readers.Inspect (R).Tracks (Number), Result.Kind, Bounds, S);
         while S = Ok loop
            Readers.Next_Packet (R, P, S);
            exit when S /= Ok;
            Result.Packets := Result.Packets + 1;
            Decoders.Submit (D, P, S);
            Take;
         end loop;
         Result.Status := S;
         if S = End_Of_Stream then
            Decoders.Drain (D, S);
            Take;
         end if;
         Result.Damaged := Decoders.Damaged_Pictures (D);
         Decoders.Close (D);
      end if;
      Result.Notes := Readers.Diagnostics (R);
      Readers.Close (R);
   end Run;

   function Run
     (Data : Byte_Array; Number : Positive := 1; Bounds : Videolib.Limits.Limit_Set := Defaults) return Outcome
   is
      R : Readers.Reader;
      S : Status_Code;
   begin
      return Result : Outcome do
         Readers.Open_Memory (R, Data, Readers.Default_Options, Bounds, S);
         Run (R, S, Result, Number, Bounds);
      end return;
   end Run;

   --  The packets of a file's first video or audio track as access units; times as in the file.
   function Units_Of (Path : String; Audio : Boolean := False) return Muxer.Unit_Vectors.Vector is
      R       : Readers.Reader;
      P       : Packets.Packet;
      S       : Status_Code;
      Options : Readers.Reader_Options := Readers.Default_Options;
      Result  : Muxer.Unit_Vectors.Vector;
   begin
      Options.Include_Audio := Audio;
      Readers.Open_File (R, Path, Options, Defaults, S);
      Check_Status (S, Ok, Path);
      if Audio then
         for T of Readers.Inspect (R).Tracks loop
            if T.Kind = Videolib.Tracks.Audio_Track then
               Readers.Select_Tracks (R, [T.Id], S);
               Check_Status (S, Ok, "sound selected");
            end if;
         end loop;
      end if;
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         declare
            Info  : constant Packets.Packet_Info := Packets.Info (P);
            Bytes : constant Byte_Array := Packets.Payload (P);
            Item  : Muxer.Unit;
         begin
            for B of Bytes loop
               Item.Data.Append (B);
            end loop;
            Item.PTS := (if Info.PTS.Known then Muxer.Ticks (Info.PTS.Value) else Muxer.No_Time);
            Item.DTS := (if Info.DTS.Known then Muxer.Ticks (Info.DTS.Value) else Item.PTS);
            Result.Append (Item);
         end;
      end loop;
      Check_Status (S, End_Of_Stream, Path & ": read");
      Readers.Close (R);
      return Result;
   end Units_Of;

   --  Pictures with a decoding time each, as an encoder writes them: one step apart, one before the first is shown.
   function Pictures return Muxer.Unit_Vectors.Vector is
   begin
      return Result : Muxer.Unit_Vectors.Vector := Units_Of ("fixtures/coded/es_mpeg2.m2v") do
         for I in 1 .. Result.Last_Index loop
            Result (I).DTS := Muxer.Ticks ((I - 2) * Step);
         end loop;
      end return;
   end Pictures;

   --  Item again, Offset later, as units of Source.
   function Later
     (Item : Muxer.Unit_Vectors.Vector; Offset : Tick; Source : Positive := 1) return Muxer.Unit_Vectors.Vector
   is
      Result : Muxer.Unit_Vectors.Vector := Item;
   begin
      for U of Result loop
         U.PTS := U.PTS + Muxer.Ticks (Offset);
         U.DTS := U.DTS + Muxer.Ticks (Offset);
         U.Source := Source;
      end loop;
      return Result;
   end Later;

   Video : constant Muxer.Stream := (others => <>);

   procedure Check_Same (Got, Want : Outcome; Label : String) is
   begin
      Check_Status (Got.Opened, Ok, Label & ": opened");
      Check_Status (Got.Status, End_Of_Stream, Label & ": read to the end");
      Check_Equal (Long_Long_Integer (Got.Pictures.Length), Long_Long_Integer (Want.Pictures.Length),
                   Label & ": pictures");
      Check (Got.Pictures = Want.Pictures, Label & ": the same pictures");
      Check (Got.Times = Want.Times, Label & ": the same times");
      Check (Got.Damaged = 0, Label & ": nothing damaged");
   end Check_Same;

   function Wanted return Outcome is
      R : Readers.Reader;
      S : Status_Code;
   begin
      return Result : Outcome do
         Readers.Open_File (R, "fixtures/coded/es_mpeg2.m2v", Readers.Default_Options, Defaults, S);
         Run (R, S, Result);
         Check_Status (Result.Status, End_Of_Stream, "the pictures themselves");
      end return;
   end Wanted;

   ------------------------------------------------------------------------------------------------------------
   --  M24-01

   procedure Packet_Sizes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Want  : constant Outcome := Wanted;
      Units : constant Muxer.Unit_Vectors.Vector := Later (Pictures, 90_000);
   begin
      for Stride of Tick_Vectors.Vector'[188, 192, 204] loop
         for Lead of Tick_Vectors.Vector'[0, 1, 100, 187] loop
            declare
               Label : constant String := "packets of" & Stride'Image & " after" & Lead'Image;
               Got   : constant Outcome := Run (Muxer.Transport ([Video], Units, Positive (Stride), Natural (Lead)));
            begin
               Check_Same (Got, Want, Label);
               Check (Got.Kind = MPEG_TS and then Got.Seekable and then Got.Tracks = 1, Label & ": described");
            end;
         end loop;
      end loop;
      Check_Same (Run (Muxer.Packs ([Video], Units)), Want, "program stream");
   end Packet_Sizes;

   procedure Programs (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Want   : constant Outcome := Wanted;
      Single : constant Muxer.Unit_Vectors.Vector := Pictures;
      Units  : Muxer.Unit_Vectors.Vector;
      Second : constant Muxer.Stream := (Program => 2, PID => 16#200#, others => <>);
      Got    : Outcome;
   begin
      --  The clocks of the two programs are a day apart; the second one's lacks the first unit's picture type order.
      for I in 1 .. Single.Last_Index loop
         Units.Append (Later ([Single (I)], 90_000));
         Units.Append (Later ([Single (I)], 5_000_000_000, 2));
      end loop;
      for Number in 1 .. 2 loop
         Got := Run (Muxer.Transport ([Video, Second], Units), Number);
         Check_Same (Got, Want, "program" & Number'Image);
         Check (Got.Tracks = 2, "both programs are described");
      end loop;
   end Programs;

   procedure Clocks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Want  : constant Outcome := Wanted;
      Units : Muxer.Unit_Vectors.Vector;
      Got   : Outcome;
      Count : constant Tick := Tick (Want.Pictures.Length);
   begin
      for Offset of Tick_Vectors.Vector'[2 ** 33 - 1, 2 ** 33 - 5 * Step, 2 ** 33 - 7 * Step - 1] loop
         Check_Same (Run (Muxer.Transport ([Video], Later (Pictures, Offset))), Want, "wrap" & Offset'Image);
         Check_Same (Run (Muxer.Packs ([Video], Later (Pictures, Offset))), Want, "wrap in packs" & Offset'Image);
      end loop;
      --  Two recordings one after the other: the second starts at a time that has nothing to do with the first.
      for Offset of Tick_Vectors.Vector'[90_000_000, 0] loop
         Units := Later (Pictures, 45_000_000);
         Units.Append (Later (Pictures, Offset));
         Got := Run (Muxer.Transport ([Video], Units));
         Check_Status (Got.Status, End_Of_Stream, "joined files");
         Check_Equal (Long_Long_Integer (Got.Pictures.Length), 2 * Long_Long_Integer (Count),
                      "pictures of joined files");
         for I in 1 .. Positive (Count) loop
            Check (Got.Pictures (I) = Want.Pictures (I)
                   and then Got.Pictures (I + Positive (Count)) = Want.Pictures (I),
                   "joined files: picture" & I'Image);
         end loop;
         for I in 2 .. Got.Times.Last_Index loop
            Check (Got.Times (I) - Got.Times (I - 1) in 1 .. 25 * Step,
                   "joined files: time" & I'Image & Tick'Image (Got.Times (I - 1)) & Tick'Image (Got.Times (I)));
         end loop;
         Check (Diagnostics.Contains (Got.Notes, Diagnostics.Mpeg_Clock_Jump), "the jump is reported");
      end loop;
   end Clocks;

   ------------------------------------------------------------------------------------------------------------
   --  M24-02

   --  A source that counts what it serves.
   type Counting_Adapter (Data : not null access constant Byte_Array) is
     limited new Videolib.Sources.Source_Adapter with
   record
      Served : Byte_Count := 0;
   end record;

   overriding procedure Read
     (Adapter : in out Counting_Adapter; Offset : Byte_Count; Buffer : out Byte_Array; Last : out Byte_Offset;
      Status  : out Status_Code);

   overriding procedure Read
     (Adapter : in out Counting_Adapter; Offset : Byte_Count; Buffer : out Byte_Array; Last : out Byte_Offset;
      Status  : out Status_Code)
   is
      From  : constant Byte_Offset := Adapter.Data'First + Byte_Offset (Offset);
      Count : constant Byte_Offset :=
        Byte_Offset'Max (0, Byte_Offset'Min (Buffer'Length, Adapter.Data'Last - From + 1));
   begin
      Status := Ok;
      Buffer (Buffer'First .. Buffer'First + Count - 1) := Adapter.Data (From .. From + Count - 1);
      Last := Buffer'First + Count - 1;
      Adapter.Served := Adapter.Served + Byte_Count (Count);
   end Read;

   type Array_Access is access constant Byte_Array;

   procedure Bounded_Reads (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      MB       : constant := 1024 * 1024;
      Once     : Muxer.Unit_Vectors.Vector := Pictures;
      Cycle    : constant Tick := Tick (Once.Length) * Step;
      Turns    : constant := 45;
      Units    : Muxer.Unit_Vectors.Vector;
   begin
      --  Zero bytes after a picture are allowed.
      for U of Once loop
         U.Data.Append (Videolib_Fixtures.Byte'(0), 60_000);
      end loop;
      for I in 0 .. Tick'(Turns - 1) loop
         Units.Append (Later (Once, 90_000 + I * Cycle));
      end loop;
      for Packed in Boolean loop
         declare
            Label   : constant String := (if Packed then "program stream" else "transport stream");
            Data    : constant Array_Access :=
              new Byte_Array'(if Packed then Muxer.Packs ([Video], Units) else Muxer.Transport ([Video], Units));
            Adapter : aliased Counting_Adapter (Data);
            Source  : aliased Videolib.Sources.Source;
            R       : Readers.Reader;
            P       : Packets.Packet;
            S       : Status_Code;
            Info    : Videolib.Timestamps.Timestamp;
            Place   : Readers.Seek_Result;
            Before  : Byte_Count;
            Nanos   : Tick;
         begin
            Check (Data'Length > 32 * MB, Label & ": long enough" & Data'Length'Image);
            Videolib.Sources.Open_Adapter
              (Source, Adapter'Unchecked_Access,
               (Seekable => True, Size_Known => True, Size => Byte_Count (Data'Length), Live => False),
               Defaults, S);
            Check_Status (S, Ok, "source");
            Readers.Open (R, Source, Readers.Default_Options, Defaults, S);
            Check_Status (S, Ok, Label & ": opened");
            Check (Adapter.Served <= 6 * MB, Label & ": opening reads" & Adapter.Served'Image);
            Info := Readers.Inspect (R).Tracks (1).Duration;
            Check (Info.Known and then Info.Value = Turns * Cycle, Label & ": duration" & Info.Value'Image);
            for Turn of Tick_Vectors.Vector'[40, 3, 22, 0, 44] loop
               Before := Adapter.Served;
               Videolib.Timestamps.Rescale
                 (Turn * Cycle + 5 * Step, Videolib.Timestamps.Make (1, 90_000), Videolib.Timestamps.Nanoseconds,
                  Nanos, S);
               Readers.Seek (R, 1, Nanos, Readers.Previous_Sync, Place, S);
               Check_Status (S, Ok, Label & ": seek");
               Readers.Next_Packet (R, P, S);
               Check_Status (S, Ok, Label & ": packet after the seek");
               Check (Packets.Info (P).PTS.Value = Turn * Cycle + Tick (Once (1).PTS)
                      and then Packets.Info (P).Random_Access,
                      Label & ": lands on the key picture of turn" & Turn'Image & Packets.Info (P).PTS.Value'Image);
               Check (Adapter.Served - Before <= 8 * MB,
                      Label & ": a seek reads" & Byte_Count'Image (Adapter.Served - Before));
            end loop;
            Readers.Close (R);
         end;
      end loop;
   end Bounded_Reads;

   procedure Forward_Only (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Want : constant Outcome := Wanted;
   begin
      for Packed in Boolean loop
         declare
            Units   : constant Muxer.Unit_Vectors.Vector := Later (Pictures, 2 ** 33 - 5 * Step);
            Data    : constant Byte_Array :=
              (if Packed then Muxer.Packs ([Video], Units) else Muxer.Transport ([Video], Units));
            Adapter : aliased Chunked_Adapter (Data'Length);
            Source  : aliased Videolib.Sources.Source;
            R       : Readers.Reader;
            S       : Status_Code;
            Got     : Outcome;
         begin
            Adapter.Data := Data;
            Adapter.Chunk := 777;
            Videolib.Sources.Open_Adapter (Source, Adapter'Unchecked_Access, (others => <>), Defaults, S);
            Check_Status (S, Ok, "source");
            Readers.Open (R, Source, Readers.Default_Options, Defaults, S);
            Run (R, S, Got);
            Check_Same (Got, Want, "read forward only");
            Check (not Got.Seekable, "a source read forward only cannot seek");
         end;
      end loop;
   end Forward_Only;

   ------------------------------------------------------------------------------------------------------------
   --  M24-03

   --  Data without the packets of 188 bytes First .. Last, counted from 1.
   function Without (Data : Byte_Array; First, Last : Positive) return Byte_Array is
     (Data (Data'First .. Data'First + 188 * Byte_Offset (First - 1) - 1)
      & Data (Data'First + 188 * Byte_Offset (Last) .. Data'Last));

   procedure Loss (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Want  : constant Outcome := Wanted;
      Count : constant Positive := Positive (Want.Pictures.Length);
      Units : Muxer.Unit_Vectors.Vector := Later (Pictures, 90_000);
   begin
      Units.Append (Later (Pictures, 90_000 + Tick (Count) * Step));
      Units.Append (Later (Pictures, 90_000 + 2 * Tick (Count) * Step));
      declare
         Data  : constant Byte_Array := Muxer.Transport ([Video], Units);
         Total : constant Positive := Data'Length / 188;
         Got   : Outcome;
         Place : Positive := 12;
      begin
         while Place < 2 * Total / 3 - 8 loop
            for Many in 1 .. 2 loop
               Got := Run (Without (Data, Place, Place + 6 * Many - 6));
               Check_Status (Got.Status, End_Of_Stream, "lost at" & Place'Image);
               --  The last turn is whole. Time starts with the first picture that is left.
               Check (Natural (Got.Pictures.Length) in Count .. 3 * Count, "pictures after a loss");
               for I in 0 .. Count - 1 loop
                  Check (Got.Pictures (Got.Pictures.Last_Index - I) = Want.Pictures (Count - I)
                         and then Got.Times.Last_Element - Got.Times (Got.Times.Last_Index - I)
                                  = Want.Times.Last_Element - Want.Times (Count - I),
                         "lost at" & Place'Image & ": picture" & I'Image & " from the end"
                         & Tick'Image (Got.Times (Got.Times.Last_Index - I)) & Tick'Image (Want.Times (Count - I)));
               end loop;
               for I in 2 .. Got.Times.Last_Index loop
                  Check (Got.Times (I) > Got.Times (I - 1), "lost at" & Place'Image & ": times rise");
               end loop;
            end loop;
            Place := Place + 11;
         end loop;
         Got := Run (Without (Data, Total / 2, Total / 2));
         Check (Diagnostics.Contains (Got.Notes, Diagnostics.Mpeg_Packets_Lost), "the loss is reported");
         --  A packet sent twice is no loss.
         Got := Run (Data (Data'First .. Data'First + 188 * 20 - 1) & Data (Data'First + 188 * 19 .. Data'Last));
         Check (Got.Pictures.Length = 3 * Want.Pictures.Length
                and then not Diagnostics.Contains (Got.Notes, Diagnostics.Mpeg_Packets_Lost), "a repeated packet");
         --  Bytes between packets.
         Got := Run (Data (Data'First .. Data'First + 188 * 19 - 1) & Byte_Array'[1 .. 77 => 5]
                     & Data (Data'First + 188 * 19 .. Data'Last));
         --  Data may be missing there: the picture in progress is given up.
         Check (Got.Pictures.Length in 2 * Want.Pictures.Length .. 3 * Want.Pictures.Length
                and then Diagnostics.Contains (Got.Notes, Diagnostics.Mpeg_Sync_Lost), "bytes between packets");
      end;
   end Loss;

   procedure Changing_Tables (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Want  : constant Outcome := Wanted;
      Count : constant Positive := Positive (Want.Pictures.Length);
      Units : Muxer.Unit_Vectors.Vector := Later (Pictures, 90_000);
      Moved : constant Muxer.Stream := (Later_PID => 16#123#, Changes_At => Count + 1, others => <>);
      Got   : Outcome;
   begin
      Units.Append (Later (Pictures, 90_000 + Tick (Count) * Step));
      Got := Run (Muxer.Transport ([Moved], Units));
      Check_Status (Got.Status, End_Of_Stream, "a stream that moves");
      Check (Got.Tracks = 1, "one track");
      Check (Diagnostics.Contains (Got.Notes, Diagnostics.Mpeg_Streams_Changed), "the change is reported");
      Check_Equal (Long_Long_Integer (Got.Pictures.Length), 2 * Long_Long_Integer (Count), "pictures of both parts");
      for I in 1 .. Count loop
         Check (Got.Pictures (I + Count) = Want.Pictures (I)
                and then Got.Times (I + Count) = Want.Times (I) + Tick (Count) * Step,
                "after the change: picture" & I'Image);
      end loop;
      --  A table with a wrong check value is not used: the next one is.
      declare
         Data : Byte_Array := Muxer.Transport ([Video], Later (Pictures, 90_000));
      begin
         Data (Data'First + 188 + 20) := Data (Data'First + 188 + 20) xor 1;
         Got := Run (Data);
         Check_Status (Got.Status, End_Of_Stream, "a damaged table");
         Check (Diagnostics.Contains (Got.Notes, Diagnostics.Mpeg_Bad_Table), "the damaged table is reported");
      end;
   end Changing_Tables;

   ------------------------------------------------------------------------------------------------------------
   --  Sound that no other sample has in these containers

   procedure Check_Sound
     (Frames_In : Muxer.Unit_Vectors.Vector; Kind : Natural; Codec : Codec_Id; Head : Natural; Packed : Boolean;
      Label     : String)
   is
      Sound   : constant Muxer.Stream := (PID => 16#101#, Kind => Kind, Stream_Id => 16#C0#, others => <>);
      Units   : Muxer.Unit_Vectors.Vector := Later (Pictures, 90_000);
      Options : Readers.Reader_Options := Readers.Default_Options;
      R       : Readers.Reader;
      P       : Packets.Packet;
      S       : Status_Code;
      Next    : Positive := 1;
      Id      : Track_Id := No_Track;
   begin
      for F of Frames_In loop
         Units.Append (Later ([F], 90_000, 2));
      end loop;
      Options.Include_Audio := True;
      Readers.Open_Memory
        (R, (if Packed then Muxer.Packs ([Video, Sound], Units) else Muxer.Transport ([Video, Sound], Units)), Options,
         Defaults, S);
      Check_Status (S, Ok, Label);
      for T of Readers.Inspect (R).Tracks loop
         if T.Kind = Videolib.Tracks.Audio_Track then
            Check (T.Codec = Codec and then T.Support = Ok, Label & ": codec " & T.Codec'Image & T.Support'Image);
            Id := T.Id;
         end if;
      end loop;
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         if Packets.Info (P).Track = Id then
            declare
               Got  : constant Byte_Array := Packets.Payload (P);
               Want : constant Videolib_Fixtures.Builder := (Data => Frames_In (Next).Data);
               Raw  : constant Byte_Array := Want.To_Array;
            begin
               Check (Got = Raw (Raw'First + Byte_Offset (Head) .. Raw'Last), Label & ": frame" & Next'Image);
            end;
            Next := Next + 1;
         end if;
      end loop;
      Check_Status (S, End_Of_Stream, Label & ": read to the end");
      Check (Next = Frames_In.Last_Index + 1, Label & ": frames" & Next'Image);
   end Check_Sound;

   procedure Sound_Frames (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Layer_1 : Muxer.Unit_Vectors.Vector;
      Coded   : Muxer.Unit_Vectors.Vector := Units_Of ("fixtures/interop/audio/ts_mpeg2_aac.ts", Audio => True);
   begin
      --  Layer I, 48 kHz stereo, 128 kbit/s: 128 bytes and 8 ms a frame; no subband has bits, the rest is free.
      for I in 0 .. 39 loop
         declare
            B : Videolib_Fixtures.Builder;
         begin
            B.U32_BE (16#FFFF_4400#);
            for K in 5 .. 128 loop
               B.U8 (if K <= 36 then 0 else (I * 7 + K) mod 128);
            end loop;
            Layer_1.Append (Muxer.Unit'(Source => 1, Data => B.Data, PTS => Muxer.Ticks (I) * 720,
                                                DTS => Muxer.Ticks (I) * 720));
         end;
      end loop;
      for Packed in Boolean loop
         Check_Sound (Layer_1, 3, MP1, 0, Packed, "Layer I" & Packed'Image);
      end loop;
      --  AAC-LC, 44.1 kHz stereo, each frame with its ADTS header.
      for U of Coded loop
         declare
            Size : constant Natural := Natural (U.Data.Length) + 7;
            B    : Videolib_Fixtures.Builder;
         begin
            B.U24_BE (16#FFF150#);
            B.U8 (16#80# + Size / 2_048);
            B.U16_BE ((Size mod 2_048) * 32 + 16#1F#);
            B.U8 (16#FC#);
            B.Data.Append_Vector (U.Data);
            U.Data := B.Data;
         end;
      end loop;
      Check_Sound (Coded, 15, AAC, 7, True, "AAC in packs");
   end Sound_Frames;

   ------------------------------------------------------------------------------------------------------------
   --  M24-04

   procedure Scrambled (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Want   : constant Outcome := Wanted;
      Locked : constant Muxer.Stream := (Scrambled => True, others => <>);
      Second : constant Muxer.Stream := (Program => 2, PID => 16#200#, Scrambled => True, others => <>);
      Units  : Muxer.Unit_Vectors.Vector := Later (Pictures, 90_000);
      Got    : Outcome;
   begin
      Got := Run (Muxer.Transport ([Locked], Units));
      Check_Status (Got.Opened, Protected_Content, "a scrambled transport stream");
      Check (Diagnostics.Contains (Got.Notes, Diagnostics.Mpeg_Scrambled), "it is reported");
      Got := Run (Muxer.Packs ([Locked], Units));
      Check_Status (Got.Opened, Protected_Content, "a scrambled program stream");
      --  The other program plays.
      Units.Append (Later (Pictures, 90_000, 2));
      Got := Run (Muxer.Transport ([Video, Second], Units));
      Check_Same (Got, Want, "one program in the clear");
   end Scrambled;

   procedure Limits_And_Damage (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Tight : constant Videolib.Limits.Limit_Set := Videolib.Limits.Fuzz_Limits;
      Many  : Muxer.Stream_List (1 .. 40);
      Units : constant Muxer.Unit_Vectors.Vector := Later (Pictures, 90_000);
      Got   : Outcome;
      State : Interfaces.Unsigned_32 := 2_463_534_242;
      use Interfaces;

      function Next (Below : Positive) return Natural is
      begin
         State := State xor Shift_Left (State, 13);
         State := State xor Shift_Right (State, 17);
         State := State xor Shift_Left (State, 5);
         return Natural (State mod Unsigned_32 (Below));
      end Next;
   begin
      Got := Run (Muxer.Transport ([Video], Units), Bounds => (Defaults with delta Max_Packet_Bytes => 1_000));
      Check (Over_Limit in Got.Opened | Got.Status, "a picture above the packet limit: " & Got.Status'Image);
      Got := Run (Muxer.Transport ([Video], Units), Bounds => (Defaults with delta Max_Session_Memory => 20_000));
      Check (Over_Limit in Got.Opened | Got.Status, "too little memory: " & Got.Opened'Image);
      for I in Many'Range loop
         Many (I) := (PID => 16#100# + I, others => <>);
      end loop;
      Got := Run (Muxer.Transport (Many (1 .. 30), Units), Bounds => (Defaults with delta Max_Tracks => 8));
      Check (Got.Opened in Ok | Over_Limit and then Got.Tracks <= 8, "more streams than allowed" & Got.Tracks'Image);
      --  Damage anywhere ends with a status.
      for Packed in Boolean loop
         declare
            Whole : constant Byte_Array :=
              (if Packed then Muxer.Packs ([Video], Units) else Muxer.Transport ([Video], Units));
         begin
            for Turn in 1 .. 150 loop
               declare
                  Data : Byte_Array := Whole;
                  Last : Byte_Offset := Data'Last;
               begin
                  for K in 1 .. 1 + Next (12) loop
                     Data (Data'First + Byte_Offset (Next (Data'Length))) := Videolib_Fixtures.Byte (Next (256));
                  end loop;
                  if Turn mod 5 = 0 then
                     Last := Data'First + Byte_Offset (Next (Data'Length));
                  end if;
                  Got := Run (Data (Data'First .. Last), Bounds => Tight);
                  Check (Got.Opened /= Invalid_State
                         and then (if Got.Opened = Ok then Got.Status else Got.Opened)
                                  in End_Of_Stream | Malformed | Truncated | Integrity_Error | Over_Limit
                           | Unsupported_Container | Unsupported_Codec .. Protected_Content | Unknown_Format,
                         "damaged" & Turn'Image & " " & Got.Opened'Image & " " & Got.Status'Image);
               end;
            end loop;
         end;
      end loop;
   end Limits_And_Damage;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Packet_Sizes'Access, "M24-01 packets of 188, 192 and 204 bytes, cut starts, packs");
      Register_Routine (T, Programs'Access, "M24-01 several programs with clocks of their own");
      Register_Routine (T, Clocks'Access, "M24-01 clocks that wrap, and joined files");
      Register_Routine (T, Sound_Frames'Access, "M24-01 Layer I, and AAC in a program stream: frame for frame");
      Register_Routine (T, Bounded_Reads'Access, "M24-02 duration and seeks read a small part of a long file");
      Register_Routine (T, Forward_Only'Access, "M24-02 sources read forward only");
      Register_Routine (T, Loss'Access, "M24-03 lost, repeated and misplaced packets: on at the next access point");
      Register_Routine (T, Changing_Tables'Access, "M24-03 streams that move, and damaged tables");
      Register_Routine (T, Scrambled'Access, "M24-04 scrambled streams are refused");
      Register_Routine (T, Limits_And_Damage'Access, "M24-04 limits, and random damage ends with a status");
   end Register_Tests;

end Videolib.Testing.Test_Streams;
