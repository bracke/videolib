with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;
with Videolib.Decoders;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Readers;
with Videolib.Readers.Testing;
with Videolib.Sources;
with Videolib.Tracks;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;
with Videolib_Fixtures.Catalogue;
with Videolib_Fixtures.MP4.Fragments;

package body Videolib.Testing.Test_Robustness is

   use Ada.Strings.Unbounded;
   use Videolib.Testing.Support;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Streams.Stream_Element_Offset;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M1 robustness of every container"));

   type Bytes_Access is access Byte_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Bytes_Access);

   type Seed is record
      Name : Unbounded_String;
      Data : Bytes_Access;
   end record;
   package Seed_Vectors is new Ada.Containers.Vectors (Positive, Seed);

   type Tick_Array is array (Positive range <>) of Tick;

   package Packet_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Packets.Packet, Videolib.Packets."=");

   --  Files beyond this size only repeat the structures of smaller ones.
   Max_Seed : constant := 16_384;

   function Load (Path : String) return Bytes_Access is
      use Ada.Streams.Stream_IO;
      F      : File_Type;
      Result : Bytes_Access;
      Last   : Byte_Offset;
   begin
      Open (F, In_File, Path);
      Result := new Byte_Array (1 .. Byte_Offset (Size (F)));
      Read (F, Result.all, Last);
      Close (F);
      Check (Last = Result'Last, Path & ": read whole");
      return Result;
   end Load;

   --  The generated and committed files whose name has one of two extensions.
   function Seeds (First, Second : String) return Seed_Vectors.Vector is
      Result : Seed_Vectors.Vector;

      function Wanted (File : String) return Boolean is
        (Ada.Directories.Extension (File) in First | Second);

      procedure Add_Directory (Path : String) is
         use Ada.Directories;
         Search : Search_Type;
         Item   : Directory_Entry_Type;
      begin
         Start_Search (Search, Path, "*", [Ordinary_File => True, others => False]);
         while More_Entries (Search) loop
            Get_Next_Entry (Search, Item);
            if Wanted (Simple_Name (Item)) and then Size (Item) <= Max_Seed
              and then (Build_Options.With_AVC or else Ada.Strings.Fixed.Index (Simple_Name (Item), "_avc_") = 0)
            then
               Result.Append (Seed'(To_Unbounded_String (Simple_Name (Item)), Load (Full_Name (Item))));
            end if;
         end loop;
         End_Search (Search);
      end Add_Directory;
   begin
      for I in 1 .. Videolib_Fixtures.Catalogue.Count loop
         if Wanted (Videolib_Fixtures.Catalogue.Name (I)) then
            declare
               Data : constant Byte_Array := Videolib_Fixtures.Catalogue.Build (I);
            begin
               if Data'Length <= Max_Seed then
                  Result.Append (Seed'(To_Unbounded_String (Videolib_Fixtures.Catalogue.Name (I)),
                                       new Byte_Array'(Data)));
               end if;
            end;
         end if;
      end loop;
      if Wanted ("fragments.mp4") then
         Result.Append (Seed'(To_Unbounded_String ("fragments.mp4"),
                              new Byte_Array'(Videolib_Fixtures.MP4.Fragments.Example.File.To_Array)));
      end if;
      Add_Directory ("fixtures/interop");
      Add_Directory ("fixtures/interop/audio");
      Check (not Result.Is_Empty, "files of " & First);
      return Result;
   end Seeds;

   procedure Release (Items : in out Seed_Vectors.Vector) is
   begin
      for Item of Items loop
         Free (Item.Data);
      end loop;
      Items.Clear;
   end Release;

   --  What reading a file to its end came to.
   type Outcome is record
      Opened  : Boolean := False;
      Status  : Status_Code := Ok;
      Packets : Packet_Vectors.Vector;
      Notes   : Natural := 0;
   end record;

   --  Read every track to the end, then seek back to the start and into the middle of the first track.
   procedure Finish (R : in out Videolib.Readers.Reader; Result : in out Outcome; Keep : Boolean) is
      All_Tracks : Videolib.Tracks.Track_Id_Vectors.Vector;
      P          : Videolib.Packets.Packet;
      Landing    : Videolib.Readers.Seek_Result;
      Limit      : constant := 20_000;
      Count      : Natural := 0;
   begin
      Result.Opened := True;
      for T of Videolib.Readers.Inspect (R).Tracks loop
         All_Tracks.Append (T.Id);
      end loop;
      if All_Tracks.Is_Empty then
         return;
      end if;
      Videolib.Readers.Select_Tracks (R, All_Tracks, Result.Status);
      Check_Status (Result.Status, Ok, "every track can be selected");
      loop
         Videolib.Readers.Next_Packet (R, P, Result.Status);
         exit when Result.Status /= Ok;
         Count := Count + 1;
         Check (Count < Limit, "the packets end");
         if Keep then
            Result.Packets.Append (P);
         end if;
      end loop;
      if Result.Status = End_Of_Stream and then Videolib.Readers.Can_Seek (R) then
         for Target of Tick_Array'[0, 50_000_000, Tick'Last] loop
            Videolib.Readers.Seek (R, All_Tracks.First_Element, Target, Videolib.Readers.Previous_Sync, Landing,
                                   Result.Status);
            if Result.Status = Invalid_Argument then
               --  The target has no value in the track's time base: refused, the position is unchanged.
               Result.Status := Ok;
            end if;
            exit when Result.Status not in Ok | End_Of_Stream | Not_Seekable | Timestamp_Unavailable;
            Videolib.Readers.Next_Packet (R, P, Result.Status);
            exit when Result.Status not in Ok | End_Of_Stream;
         end loop;
      end if;
   end Finish;

   function Read_Memory
     (Data : Byte_Array; Bounds : Videolib.Limits.Limit_Set; Keep : Boolean := False) return Outcome
   is
      R      : Videolib.Readers.Reader;
      Result : Outcome;
   begin
      Videolib.Readers.Testing.Accept_Any_Tracks (R);
      Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Bounds, Result.Status);
      if Result.Status = Ok then
         Finish (R, Result, Keep);
      end if;
      Result.Notes := Videolib.Readers.Diagnostics (R).Count;
      return Result;
   end Read_Memory;

   --  An adapter over fixed bytes that sets a cancellation token at a chosen call.
   type Cancelling_Adapter is limited new Chunked_Adapter with record
      Token     : Videolib.Limits.Cancellation_Token;
      Cancel_At : Natural := 0;
   end record;

   overriding procedure Read
     (Adapter : in out Cancelling_Adapter;
      Offset  : Byte_Count;
      Buffer  : out Byte_Array;
      Last    : out Byte_Offset;
      Status  : out Status_Code) is
   begin
      if Adapter.Calls + 1 = Adapter.Cancel_At then
         Videolib.Limits.Cancel (Adapter.Token);
      end if;
      Read (Chunked_Adapter (Adapter), Offset, Buffer, Last, Status);
   end Read;

   --  Read through an adapter that serves a few bytes per call.
   procedure Read_Adapter
     (Data      : Byte_Array;
      Seekable  : Boolean;
      Fail_At   : Natural;
      Cancel_At : Natural;
      Result    : out Outcome;
      Calls     : out Natural;
      Chunk     : Byte_Offset := 0;
      Keep      : Boolean := False)
   is
      Input   : aliased Cancelling_Adapter (Data'Length);
      Source  : aliased Videolib.Sources.Source;
      R       : Videolib.Readers.Reader;
      Options : Videolib.Readers.Reader_Options := Videolib.Readers.Default_Options;
      Status  : Status_Code;
   begin
      Result := (others => <>);
      Input.Data := Data;
      --  Small enough that most fields are a call of their own, and at most some 400 calls per pass.
      Input.Chunk := (if Chunk > 0 then Chunk else Byte_Offset'Max (4, Data'Length / 400));
      Input.Fail_At_Call := Fail_At;
      Input.Fail_With := Io_Error;
      Input.Cancel_At := Cancel_At;
      Input.Token := Videolib.Limits.New_Token;
      Options.Token := Input.Token;
      Videolib.Sources.Open_Adapter
        (Source, Input'Access,
         (Seekable => Seekable, Size_Known => Seekable, Size => (if Seekable then Data'Length else 0),
          Live => False),
         Videolib.Limits.Fuzz_Limits, Status);
      Check_Status (Status, Ok, "adapter opened");
      Videolib.Readers.Testing.Accept_Any_Tracks (R);
      Videolib.Readers.Open (R, Source, Options, Videolib.Limits.Fuzz_Limits, Result.Status);
      if Result.Status = Ok then
         Finish (R, Result, Keep => Keep);
      end if;
      Calls := Input.Calls;
      Videolib.Readers.Close (R);
      Videolib.Sources.Close (Source, Status);
   end Read_Adapter;

   function Label (Item : Seed; Text : String) return String is (To_String (Item.Name) & ": " & Text);

   --  A failing read is reported as what it is: never as the end, damage or success.
   procedure Failing_Reads (First, Second : String) is
      Items : Seed_Vectors.Vector := Seeds (First, Second);
      Got   : Outcome;
      Total : Natural;
      Calls : Natural;
   begin
      for Item of Items loop
         for Seekable in Boolean loop
            Read_Adapter (Item.Data.all, Seekable, 0, 0, Got, Total);
            declare
               Step : constant Positive := Positive'Max (1, Total / 250);
               At_Call : Positive := 1;
            begin
               while At_Call <= Total loop
                  Read_Adapter (Item.Data.all, Seekable, At_Call, 0, Got, Calls);
                  Check (Calls >= At_Call, Label (Item, "call" & At_Call'Image & " reached"));
                  Check_Status (Got.Status, Io_Error,
                                Label (Item, "read failure at call" & At_Call'Image & " of" & Total'Image
                                       & (if Seekable then " (seekable)" else " (forward-only)")));
                  At_Call := At_Call + Step;
               end loop;
            end;
         end loop;
      end loop;
      Release (Items);
   end Failing_Reads;

   --  A cancelled reader says so, or had already finished; every file is long enough to be caught.
   procedure Cancelled_Reads (First, Second : String) is
      Items  : Seed_Vectors.Vector := Seeds (First, Second);
      Got    : Outcome;
      Whole  : Outcome;
      Total  : Natural;
      Calls  : Natural;
      Caught : Natural := 0;
   begin
      for Item of Items loop
         Read_Adapter (Item.Data.all, True, 0, 0, Whole, Total);
         declare
            Step    : constant Positive := Positive'Max (1, Total / 60);
            At_Call : Positive := 1;
         begin
            while At_Call <= Total loop
               Read_Adapter (Item.Data.all, True, 0, At_Call, Got, Calls);
               Check (Got.Status in Cancelled | Whole.Status,
                      Label (Item, "cancelled at call" & At_Call'Image & ": " & Status_Image (Got.Status)));
               if Got.Status = Cancelled then
                  Caught := Caught + 1;
               end if;
               At_Call := At_Call + Step;
            end loop;
         end;
      end loop;
      Check (Caught > 0, "cancellation is seen");
      Release (Items);
   end Cancelled_Reads;

   function Same (Left, Right : Videolib.Packets.Packet) return Boolean is
     (Videolib.Packets.Info (Left).Track = Videolib.Packets.Info (Right).Track
      and then Videolib.Packets.Payload (Left) = Videolib.Packets.Payload (Right));

   --  A source that gives a few bytes at a time has the same packets as one that gives all: no field that comes in
   --  parts is taken for the end of the file.
   procedure Short_Reads (First, Second : String) is
      Items : Seed_Vectors.Vector := Seeds (First, Second);
      Calls : Natural;
   begin
      for Item of Items loop
         declare
            Whole : constant Outcome := Read_Memory (Item.Data.all, Videolib.Limits.Fuzz_Limits, Keep => True);
            Got   : Outcome;
         begin
            for Chunk in Byte_Offset range 5 .. 7 loop
               Read_Adapter (Item.Data.all, True, 0, 0, Got, Calls, Chunk => Chunk, Keep => True);
               Check (Got.Status = Whole.Status and then Got.Packets.Last_Index = Whole.Packets.Last_Index
                      and then (for all I in 1 .. Got.Packets.Last_Index => Same (Got.Packets (I), Whole.Packets (I))),
                      Label (Item, "reads of" & Chunk'Image & " bytes:" & Got.Packets.Last_Index'Image & " of"
                             & Whole.Packets.Last_Index'Image & " packets, " & Status_Image (Got.Status)));
            end loop;
         end;
      end loop;
      Release (Items);
   end Short_Reads;

   --  The packets of a file cut short are those of the whole file, up to a point.
   procedure Truncated_Files (First, Second : String) is
      Items : Seed_Vectors.Vector := Seeds (First, Second);
   begin
      for Item of Items loop
         declare
            Whole : constant Outcome := Read_Memory (Item.Data.all, Videolib.Limits.Fuzz_Limits, Keep => True);
            Step  : constant Byte_Offset := Byte_Offset'Max (1, Item.Data'Length / 500);
            Size  : Byte_Offset := 0;
         begin
            Check (Whole.Opened, Label (Item, "whole file opens"));
            while Size < Item.Data'Length loop
               declare
                  Cut : constant Outcome :=
                    Read_Memory (Item.Data (1 .. Size), Videolib.Limits.Fuzz_Limits, Keep => True);
               begin
                  Check (Natural (Cut.Packets.Length) <= Natural (Whole.Packets.Length),
                         Label (Item, "cut at" & Size'Image & ": no packet more than the whole file"));
                  for I in 1 .. Cut.Packets.Last_Index loop
                     Check (Same (Cut.Packets (I), Whole.Packets (I)),
                            Label (Item, "cut at" & Size'Image & ": packet" & I'Image & " is the whole file's"));
                  end loop;
                  Check (Cut.Status not in Io_Error | Out_Of_Memory | Invalid_State | Invalid_Argument | Would_Block,
                         Label (Item, "cut at" & Size'Image & ": " & Status_Image (Cut.Status)));
               exception
                  when E : Constraint_Error | Program_Error | Storage_Error =>
                     Check (False, Label (Item, "cut at" & Size'Image & " raised "
                                          & Ada.Exceptions.Exception_Information (E)));
               end;
               Size := Size + Step;
            end loop;
         end;
      end loop;
      Release (Items);
   end Truncated_Files;

   --  Overwriting any field gives a status about the data and, for damage, a diagnostic; never an exception.
   procedure Damaged_Fields (First, Second : String) is
      Items : Seed_Vectors.Vector := Seeds (First, Second);
      type Change is (Zero_Word, Ones_Word, Next_Byte, High_Bit);
      Head  : constant := 1_400;
      Tail  : constant := 400;
   begin
      for Item of Items loop
         for Position in Item.Data'Range loop
            if Position <= Head or else Position > Item.Data'Last - Tail then
               for Kind in Change loop
                  declare
                     Data : Byte_Array := Item.Data.all;
                     Last : constant Byte_Offset := Byte_Offset'Min (Position + 3, Data'Last);
                     Got  : Outcome;
                  begin
                     case Kind is
                        when Zero_Word => Data (Position .. Last) := [others => 0];
                        when Ones_Word => Data (Position .. Last) := [others => 255];
                        when Next_Byte => Data (Position) := Data (Position) + 1;
                        when High_Bit  => Data (Position) := Data (Position) xor 128;
                     end case;
                     Got := Read_Memory (Data, Videolib.Limits.Fuzz_Limits);
                     Check (Got.Status not in Io_Error | Out_Of_Memory | Invalid_State | Invalid_Argument
                                              | Would_Block | Need_Output | Cancelled,
                            Label (Item, Kind'Image & " at" & Position'Image & ": " & Status_Image (Got.Status)));
                     Check (Got.Status not in Malformed | Integrity_Error or else Got.Notes > 0,
                            Label (Item, Kind'Image & " at" & Position'Image & ": damage has a diagnostic"));
                  exception
                     when E : Constraint_Error | Program_Error | Storage_Error =>
                        Check (False, Label (Item, Kind'Image & " at" & Position'Image & " raised "
                                             & Ada.Exceptions.Exception_Information (E)));
                  end;
               end loop;
            end if;
         end loop;
      end loop;
      Release (Items);
   end Damaged_Fields;

   --  Under any memory, work, index, packet, metadata or track bound a file reads as without it or is over limit.
   procedure Every_Bound (First, Second : String) is
      Items : Seed_Vectors.Vector := Seeds (First, Second);
      Over  : Natural := 0;
      type Bound is (Memory, Work, Probe, Index_Entries, Packet_Size, Metadata, Field, Tracks, Depth, Side, Scan);

      function With_Bound (Kind : Bound; Value : Positive) return Videolib.Limits.Limit_Set is
         L : Videolib.Limits.Limit_Set := Videolib.Limits.Fuzz_Limits;
      begin
         case Kind is
            when Memory        => L.Max_Session_Memory := Byte_Count (Value);
            when Work          =>
               L.Max_Work_Units := Natural_64 (Value);
               L.Max_Probe_Read_Bytes := 1;
            when Probe         => L.Max_Probe_Read_Bytes := Byte_Count (Value);
            when Index_Entries => L.Max_Index_Entries := Natural_64 (Value);
            when Packet_Size   => L.Max_Packet_Bytes := Byte_Count (Value);
            when Metadata      => L.Max_Metadata_Bytes := Byte_Count (Value);
            when Field         => L.Max_Metadata_Field := Byte_Count (Value);
            when Tracks        => L.Max_Tracks := Value;
            when Depth         => L.Max_Parse_Depth := Positive'Min (Value, 64);
            when Side          => L.Max_Side := Positive'Min (Value, 1_024);
            when Scan          =>
               L.Max_Seek_Scan_Bytes := Byte_Count (Value);
               L.Max_Seek_Scan_Packets := Natural_64 (Value);
         end case;
         return L;
      end With_Bound;
   begin
      for Item of Items loop
         declare
            Whole : constant Outcome := Read_Memory (Item.Data.all, Videolib.Limits.Fuzz_Limits);
         begin
            for Kind in Bound loop
               for Shift in 0 .. 20 loop
                  for Extra in 0 .. 1 loop
                     declare
                        Value : constant Positive := 2 ** Shift + Extra * (2 ** Shift) / 2;
                        L     : constant Videolib.Limits.Limit_Set := With_Bound (Kind, Value);
                        Got   : Outcome;
                     begin
                        if Videolib.Limits.Is_Valid (L) then
                           Got := Read_Memory (Item.Data.all, L);
                           Check (Got.Status in Over_Limit | Whole.Status | End_Of_Stream | Ok,
                                  Label (Item, Kind'Image & Value'Image & ": " & Status_Image (Got.Status)));
                           if Got.Status = Over_Limit then
                              Over := Over + 1;
                           end if;
                        end if;
                     exception
                        when E : Constraint_Error | Program_Error | Storage_Error =>
                           Check (False, Label (Item, Kind'Image & Value'Image & " raised "
                                                & Ada.Exceptions.Exception_Information (E)));
                     end;
                  end loop;
               end loop;
            end loop;
         end;
      end loop;
      Check (Over > 0, "bounds are met");
      Release (Items);
   end Every_Bound;

   --  Damage inside packets reaches the decoder: it gives a status about the data and never raises.
   procedure Damaged_Packets (First, Second : String) is
      Items : Seed_Vectors.Vector := Seeds (First, Second);

      --  Decode one packet of a track with a fresh decoder.
      function Decode
        (Track  : Videolib.Tracks.Track_Info;
         Kind   : Container_Kind;
         Info   : Videolib.Packets.Packet_Info;
         Data   : Byte_Array;
         Bounds : Videolib.Limits.Limit_Set) return Status_Code
      is
         D      : Videolib.Decoders.Decoder;
         P      : Videolib.Packets.Packet;
         F      : Videolib.Frames.Frame;
         Status : Status_Code;
      begin
         Videolib.Decoders.Configure (D, Track, Kind, Bounds, Status, Workers => 1);
         if Status /= Ok then
            return Status;
         end if;
         Videolib.Packets.Create (P, Info, Data, Byte_Count'Max (1, Data'Length), Status);
         Check_Status (Status, Ok, "packet");
         Videolib.Decoders.Submit (D, P, Status);
         if Status = Ok then
            Videolib.Decoders.Drain (D, Status);
         end if;
         while Status = Ok loop
            Videolib.Decoders.Receive (D, F, Status);
         end loop;
         return Status;
      end Decode;

      Decoded : Natural := 0;
      Refused : Natural := 0;

      procedure Try
        (Item   : Seed;
         Text   : String;
         Track  : Videolib.Tracks.Track_Info;
         Kind   : Container_Kind;
         Info   : Videolib.Packets.Packet_Info;
         Data   : Byte_Array;
         Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Fuzz_Limits)
      is
         Got : Status_Code;
      begin
         Got := Decode (Track, Kind, Info, Data, Bounds);
         Check (Got in End_Of_Stream | Malformed | Truncated | Integrity_Error | Over_Limit | Unsupported_Feature
                       | Unsupported_Profile | Unsupported_Codec,
                Label (Item, Text & ": " & Status_Image (Got)));
         if Got = End_Of_Stream then
            Decoded := Decoded + 1;
         else
            Refused := Refused + 1;
         end if;
      exception
         when E : Constraint_Error | Program_Error | Storage_Error =>
            Check (False, Label (Item, Text & " raised " & Ada.Exceptions.Exception_Information (E)));
      end Try;
   begin
      for Item of Items loop
         declare
            R      : Videolib.Readers.Reader;
            P      : Videolib.Packets.Packet;
            Track  : Videolib.Tracks.Track_Info;
            Found  : Boolean;
            Status : Status_Code;
         begin
            Videolib.Readers.Open_Memory
              (R, Item.Data.all, Videolib.Readers.Default_Options, Videolib.Limits.Fuzz_Limits, Status);
            Check_Status (Status, Ok, Label (Item, "opened"));
            Track := Videolib.Metadata.Find_Track
              (Videolib.Readers.Inspect (R), Videolib.Readers.Selected_Video (R), Found);
            if Found and then Track.Codec in MJPEG | GIF_Animation | Raw_Video then
               Videolib.Readers.Next_Packet (R, P, Status);
               Check_Status (Status, Ok, Label (Item, "first packet"));
               declare
                  Kind  : constant Container_Kind := Videolib.Readers.Inspect (R).Container;
                  Info  : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
                  Data  : constant Byte_Array := Videolib.Packets.Payload (P);
                  Step  : constant Byte_Offset := Byte_Offset'Max (1, Data'Length / 800);
                  Place : Byte_Offset := Data'First;
                  Other : Videolib.Tracks.Track_Info;
               begin
                  Check_Status (Decode (Track, Kind, Info, Data, Videolib.Limits.Fuzz_Limits), End_Of_Stream,
                                Label (Item, "undamaged"));
                  while Place <= Data'Last loop
                     Try (Item, "cut at" & Place'Image, Track, Kind, Info, Data (Data'First .. Place - 1));
                     for Value of Byte_Array'[0, 1, 16#D9#, 16#FF#] loop
                        declare
                           Changed : Byte_Array := Data;
                        begin
                           Changed (Place) := Value;
                           Try (Item, "byte" & Place'Image & " =" & Value'Image, Track, Kind, Info, Changed);
                        end;
                     end loop;
                     Place := Place + Step;
                  end loop;
                  for Shift in 4 .. 24 loop
                     Try (Item, "memory 2 **" & Shift'Image, Track, Kind, Info, Data,
                          (Videolib.Limits.Fuzz_Limits with delta Max_Session_Memory => 2 ** Shift));
                  end loop;
                  Other := Track;
                  Other.Codec_Private.Clear;
                  Try (Item, "no private data", Other, Kind, Info, Data);
                  Other := Track;
                  Other.Video.Coded_Width := 0;
                  Try (Item, "width 0", Other, Kind, Info, Data);
                  Other.Video.Coded_Width := 1_000_000;
                  Try (Item, "width 1_000_000", Other, Kind, Info, Data);
                  Other.Video.Coded_Width := Track.Video.Coded_Width + 1;
                  Try (Item, "another width", Other, Kind, Info, Data);
                  Try (Item, "two pictures", Track, Kind, Info, Data & Data);
               end;
            end if;
         end;
      end loop;
      Check (Decoded > 0 and then Refused > 0, "some damage is refused and some is not visible");
      Release (Items);
   end Damaged_Packets;

   generic
      First, Second : String;
      with procedure Sweep (First, Second : String);
   procedure Routine (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Routine (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Sweep (First, Second);
   end Routine;

   procedure Fail_AVI is new Routine ("avi", "avi", Failing_Reads);
   procedure Fail_MP4 is new Routine ("mp4", "mov", Failing_Reads);
   procedure Fail_MKV is new Routine ("mkv", "webm", Failing_Reads);
   procedure Fail_GIF is new Routine ("gif", "gif", Failing_Reads);
   procedure Fail_Raw is new Routine ("y4m", "ivf", Failing_Reads);
   procedure Cancel_AVI is new Routine ("avi", "avi", Cancelled_Reads);
   procedure Cancel_MP4 is new Routine ("mp4", "mov", Cancelled_Reads);
   procedure Cancel_MKV is new Routine ("mkv", "webm", Cancelled_Reads);
   procedure Cancel_GIF is new Routine ("gif", "gif", Cancelled_Reads);
   procedure Cancel_Raw is new Routine ("y4m", "ivf", Cancelled_Reads);
   procedure Short_AVI is new Routine ("avi", "avi", Short_Reads);
   procedure Short_MP4 is new Routine ("mp4", "mov", Short_Reads);
   procedure Short_MKV is new Routine ("mkv", "webm", Short_Reads);
   procedure Short_GIF is new Routine ("gif", "gif", Short_Reads);
   procedure Short_Raw is new Routine ("y4m", "ivf", Short_Reads);
   procedure Cut_AVI is new Routine ("avi", "avi", Truncated_Files);
   procedure Cut_MP4 is new Routine ("mp4", "mov", Truncated_Files);
   procedure Cut_MKV is new Routine ("mkv", "webm", Truncated_Files);
   procedure Cut_GIF is new Routine ("gif", "gif", Truncated_Files);
   procedure Cut_Raw is new Routine ("y4m", "ivf", Truncated_Files);
   procedure Damage_AVI is new Routine ("avi", "avi", Damaged_Fields);
   procedure Damage_MP4 is new Routine ("mp4", "mov", Damaged_Fields);
   procedure Damage_MKV is new Routine ("mkv", "webm", Damaged_Fields);
   procedure Damage_GIF is new Routine ("gif", "gif", Damaged_Fields);
   procedure Damage_Raw is new Routine ("y4m", "ivf", Damaged_Fields);
   procedure Bound_AVI is new Routine ("avi", "avi", Every_Bound);
   procedure Bound_MP4 is new Routine ("mp4", "mov", Every_Bound);
   procedure Bound_MKV is new Routine ("mkv", "webm", Every_Bound);
   procedure Bound_GIF is new Routine ("gif", "gif", Every_Bound);
   procedure Bound_Raw is new Routine ("y4m", "ivf", Every_Bound);

   procedure Packet_AVI is new Routine ("avi", "avi", Damaged_Packets);
   procedure Packet_GIF is new Routine ("gif", "gif", Damaged_Packets);

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Fail_AVI'Access, "M1-02 AVI: a read failure at call after call is an I/O error");
      Register_Routine (T, Fail_MP4'Access, "M1-02 MP4: a read failure at call after call is an I/O error");
      Register_Routine (T, Fail_MKV'Access, "M1-02 Matroska: a read failure at call after call is an I/O error");
      Register_Routine (T, Fail_GIF'Access, "M1-02 GIF: a read failure at call after call is an I/O error");
      Register_Routine (T, Fail_Raw'Access, "M1-02 Y4M and IVF: a read failure at call after call is an I/O error");
      Register_Routine (T, Short_AVI'Access, "M1-02 AVI: short reads give the same packets");
      Register_Routine (T, Short_MP4'Access, "M1-02 MP4: short reads give the same packets");
      Register_Routine (T, Short_MKV'Access, "M1-02 Matroska: short reads give the same packets");
      Register_Routine (T, Short_GIF'Access, "M1-02 GIF: short reads give the same packets");
      Register_Routine (T, Short_Raw'Access, "M1-02 Y4M and IVF: short reads give the same packets");
      Register_Routine (T, Cancel_AVI'Access, "M1-03 AVI: cancellation throughout the calls");
      Register_Routine (T, Cancel_MP4'Access, "M1-03 MP4: cancellation throughout the calls");
      Register_Routine (T, Cancel_MKV'Access, "M1-03 Matroska: cancellation throughout the calls");
      Register_Routine (T, Cancel_GIF'Access, "M1-03 GIF: cancellation throughout the calls");
      Register_Routine (T, Cancel_Raw'Access, "M1-03 Y4M and IVF: cancellation throughout the calls");
      Register_Routine (T, Bound_AVI'Access, "M1-03 AVI: every bound at every size");
      Register_Routine (T, Bound_MP4'Access, "M1-03 MP4: every bound at every size");
      Register_Routine (T, Bound_MKV'Access, "M1-03 Matroska: every bound at every size");
      Register_Routine (T, Bound_GIF'Access, "M1-03 GIF: every bound at every size");
      Register_Routine (T, Bound_Raw'Access, "M1-03 Y4M and IVF: every bound at every size");
      Register_Routine (T, Cut_AVI'Access, "M1-04 AVI: a file cut anywhere gives the packets before the cut");
      Register_Routine (T, Cut_MP4'Access, "M1-04 MP4: a file cut anywhere gives the packets before the cut");
      Register_Routine (T, Cut_MKV'Access, "M1-04 Matroska: a file cut anywhere gives the packets before the cut");
      Register_Routine (T, Cut_GIF'Access, "M1-04 GIF: a file cut anywhere gives the packets before the cut");
      Register_Routine (T, Cut_Raw'Access, "M1-04 Y4M and IVF: a file cut anywhere gives the packets before the cut");
      Register_Routine (T, Damage_AVI'Access, "M1-04 AVI: every damaged field has a status and a diagnostic");
      Register_Routine (T, Damage_MP4'Access, "M1-04 MP4: every damaged field has a status and a diagnostic");
      Register_Routine (T, Damage_MKV'Access, "M1-04 Matroska: every damaged field has a status and a diagnostic");
      Register_Routine (T, Damage_GIF'Access, "M1-04 GIF: every damaged field has a status and a diagnostic");
      Register_Routine (T, Damage_Raw'Access, "M1-04 Y4M and IVF: every damaged field has a status and a diagnostic");
      Register_Routine (T, Packet_AVI'Access, "M4-03 MJPEG and raw decoders: every damaged packet has a status");
      Register_Routine (T, Packet_GIF'Access, "M5-03 GIF decoder: every damaged packet has a status");
   end Register_Tests;

end Videolib.Testing.Test_Robustness;
