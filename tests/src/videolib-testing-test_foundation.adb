with Ada.Directories;
with Ada.Real_Time;
with GNAT.OS_Lib;
with Hostkit.Fs;
with Interfaces;
with Videolib.Diagnostics;
with Videolib.Limits;
with Videolib.Sources;
with Videolib.Timestamps;
with Videolib.Formats;
with Videolib.Internal.Buffers;
with Videolib.Internal.Checked;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Work_Budget;
with Videolib.Testing.Support;

package body Videolib.Testing.Test_Foundation is

   use Videolib.Testing.Support;
   use Videolib.Timestamps;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;
   use type Interfaces.Integer_128;

   function Name (T : Test) return AUnit.Message_String is
     (AUnit.Format ("M1 foundation"));

   ------------------------------------------------------------------------------------------------------------
   --  M1-01 exact rational conversions.

   procedure Rational_Conversions (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      R : Tick;
      S : Status_Code;
      NTSC : constant Time_Base := Make (1001, 30000);
   begin
      Check (Make (2002, 60000) = NTSC and then Is_Reduced (NTSC), "time bases are reduced");
      Rescale (90_000, MPEG_Clock, Milliseconds, R, S);
      Check_Status (S, Ok, "90 kHz to ms");
      Check_Equal (Long_Long_Integer (R), 1_000, "one second of 90 kHz ticks");
      Rescale (1, NTSC, Nanoseconds, R, S, Toward_Negative);
      Check_Equal (Long_Long_Integer (R), 33_366_666, "1001/30000 s floored");
      Rescale (1, NTSC, Nanoseconds, R, S, Toward_Positive);
      Check_Equal (Long_Long_Integer (R), 33_366_667, "1001/30000 s ceiling");
      Rescale (1, NTSC, Nanoseconds, R, S, Nearest_Half_Down);
      Check_Equal (Long_Long_Integer (R), 33_366_667, "1001/30000 s nearest");
      Rescale (-1, MPEG_Clock, Nanoseconds, R, S, Toward_Negative);
      Check_Equal (Long_Long_Integer (R), -11_112, "negative floored toward minus infinity");
      Rescale (-1, MPEG_Clock, Nanoseconds, R, S, Toward_Positive);
      Check_Equal (Long_Long_Integer (R), -11_111, "negative ceiling");
      --  Ties: 1 tick of 1/2000 s is exactly 0.5 ms; Nearest_Half_Down takes the earlier.
      Rescale (1, Make (1, 2000), Milliseconds, R, S, Nearest_Half_Down);
      Check_Equal (Long_Long_Integer (R), 0, "half rounds down");
      Rescale (-1, Make (1, 2000), Milliseconds, R, S, Nearest_Half_Down);
      Check_Equal (Long_Long_Integer (R), -1, "negative half rounds toward earlier");
      declare
         U : Timestamp;
      begin
         Rescale (Unknown, MPEG_Clock, Nanoseconds, U, S);
         Check (S = Ok and then not U.Known, "unknown stays unknown");
      end;
      Rescale (Tick'Last, Seconds, Nanoseconds, R, S);
      Check_Status (S, Over_Limit, "overflow is reported");
      Rescale (Tick'Last, Nanoseconds, Seconds, R, S);
      Check_Status (S, Ok, "large values that fit convert");
      Check_Equal (Long_Long_Integer (R), 9_223_372_036, "Tick'Last ns in seconds");
      --  Near-overflow terms: both bases with huge coprime terms.
      Rescale (Tick'Last / 3, Make (Positive_64'Last - 1, Positive_64'Last), Make (1, Positive_64'Last - 1), R, S);
      Check_Status (S, Over_Limit, "huge intermediate products do not wrap");
      Check (Compare (1, Milliseconds, 90, MPEG_Clock) = 0, "1 ms equals 90 ticks");
      Check (Compare (1, Milliseconds, 91, MPEG_Clock) < 0, "1 ms is before 91 ticks");
      Check (Compare (-1, Milliseconds, -91, MPEG_Clock) > 0, "negative comparison");
      --  No drift: every frame time of a two-hour NTSC stream is the exact floor.
      for K in Natural_64 range 0 .. 215_999 loop
         Frame_Time (K, 30_000, 1_001, Nanoseconds, R, S);
         if Long_Long_Integer (R)
           /= Long_Long_Integer (Interfaces.Integer_128 (K) * 1_001 * 1_000_000_000 / 30_000)
         then
            Check (False, "frame time drifted at frame" & Natural_64'Image (K));
         end if;
      end loop;
      Frame_Time (216_000, 30_000, 1_001, Nanoseconds, R, S);
      Check_Equal (Long_Long_Integer (R), 7_207_200_000_000, "two hours of 29.97 fps is exactly 7207.2 s");
   end Rational_Conversions;

   ------------------------------------------------------------------------------------------------------------
   --  M1-02 sources.

   procedure Memory_And_File_Sources (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data : constant Byte_Array := [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];
      Src  : Videolib.Sources.Source;
      S    : Status_Code;
      Buf  : Byte_Array (1 .. 4) := [others => 16#EE#];
      Last : Byte_Offset;
   begin
      Videolib.Sources.Open_Memory (Src, Data, Videolib.Limits.Default_Limits, S);
      Check_Status (S, Ok, "open memory");
      Check (Videolib.Sources.Can_Seek (Src) and then Videolib.Sources.Size (Src) = 10, "memory is seekable, sized");
      Videolib.Sources.Read_At (Src, 8, Buf, Last, S);
      Check (S = Ok and then Last = 2 and then Buf (1 .. 2) = [9, 10], "partial read at the end");
      Videolib.Sources.Read_At (Src, 10, Buf, Last, S);
      Check (S = Ok and then Last = 0, "end of data is zero bytes, not zeros");
      Videolib.Sources.Read_Exact_At (Src, 7, Buf, S);
      Check_Status (S, Truncated, "exact read past the end");
      Videolib.Sources.Close (Src, S);
      Check_Status (S, Ok, "close");
      Videolib.Sources.Close (Src, S);
      Check_Status (S, Ok, "close is idempotent");

      Write_File (Scratch_Path ("m1_source.bin"), Data);
      Videolib.Sources.Open_File (Src, Scratch_Path ("m1_source.bin"), Videolib.Limits.Default_Limits, S);
      Check_Status (S, Ok, "open file");
      Videolib.Sources.Read_Exact_At (Src, 2, Buf, S);
      Check (S = Ok and then Buf = [3, 4, 5, 6], "file read at an offset");
      Videolib.Sources.Acquire (Src);
      Videolib.Sources.Close (Src, S);
      Check_Status (S, Invalid_State, "close refused while leased");
      Videolib.Sources.Release (Src);
      Videolib.Sources.Close (Src, S);
      Check_Status (S, Ok, "close after the lease returned");
      Videolib.Sources.Open_File (Src, Scratch_Path ("does_not_exist.bin"), Videolib.Limits.Default_Limits, S);
      Check_Status (S, Unreadable, "missing file");
   end Memory_And_File_Sources;

   procedure Regular_Files_Only (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Strict : constant Videolib.Limits.Limit_Set := (Videolib.Limits.Default_Limits with delta Regular_Only => True);
      File   : constant String := Scratch_Path ("m1_regular.bin");
      Link   : constant String := Scratch_Path ("m1_link.bin");
      Src    : Videolib.Sources.Source;
      S      : Status_Code;
      Buf    : Byte_Array (1 .. 4) := [others => 16#EE#];
      Gone   : Boolean;
   begin
      Check (Videolib.Limits.Is_Valid (Strict), "the limit is valid");
      Check (Videolib.Limits.Tighten (Videolib.Limits.Default_Limits, Strict).Regular_Only
             and then Videolib.Limits.Tighten (Strict, Videolib.Limits.Default_Limits).Regular_Only,
             "tightening keeps the limit");
      Write_File (File, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
      Videolib.Sources.Open_File (Src, File, Strict, S);
      Check_Status (S, Ok, "regular file");
      Check (Videolib.Sources.Can_Seek (Src) and then Videolib.Sources.Size (Src) = 10, "seekable, sized");
      Videolib.Sources.Read_Exact_At (Src, 2, Buf, S);
      Check (S = Ok and then Buf = [3, 4, 5, 6], "read at an offset");
      Videolib.Sources.Close (Src, S);
      Check_Status (S, Ok, "close");
      Videolib.Sources.Open_File (Src, Scratch_Path ("does_not_exist.bin"), Strict, S);
      Check_Status (S, Unreadable, "missing file");
      Videolib.Sources.Open_File (Src, Ada.Directories.Containing_Directory (File), Strict, S);
      Check_Status (S, Unreadable, "directory");

      --  Windows may refuse to make links; then there is nothing to open.
      GNAT.OS_Lib.Delete_File (Link, Gone);
      if Hostkit.Fs.Create_Link (Ada.Directories.Full_Name (File), Link) then
         Videolib.Sources.Open_File (Src, Link, Strict, S);
         Check_Status (S, Unreadable, "symbolic link");
         Videolib.Sources.Open_File (Src, Link, Videolib.Limits.Default_Limits, S);
         Check_Status (S, Ok, "a link opens without the limit");
         Videolib.Sources.Close (Src, S);
         GNAT.OS_Lib.Delete_File (Link, Gone);
      end if;
   end Regular_Files_Only;

   procedure Adapter_Sources (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Bytes : Byte_Array (1 .. 100_000);
      S     : Status_Code;
      Buf   : Byte_Array (1 .. 1_000);
      Last  : Byte_Offset;
   begin
      for I in Bytes'Range loop
         Bytes (I) := Byte (I mod 251);
      end loop;
      --  Short reads are assembled by Read_Exact_At.
      declare
         A   : aliased Chunked_Adapter (Bytes'Length);
         Src : Videolib.Sources.Source;
      begin
         A.Data := Bytes;
         A.Chunk := 7;
         Videolib.Sources.Open_Adapter (Src, A'Access, (Seekable => True, Size_Known => True, Size => 100_000,
                                                        Live => False), Videolib.Limits.Default_Limits, S);
         Check_Status (S, Ok, "open seekable adapter");
         Videolib.Sources.Read_Exact_At (Src, 50_000, Buf, S);
         Check (S = Ok and then Buf (1) = Bytes (50_001) and then Buf (1_000) = Bytes (51_000),
                "short reads assembled");
         Videolib.Sources.Read_Exact_At (Src, 99_500, Buf, S);
         Check_Status (S, Truncated, "end of final input");
         Check (A.Calls < 1_000, "no spinning on end of data");
      end;
      --  Forward-only: earlier offsets outside the window are refused.
      declare
         A   : aliased Chunked_Adapter (Bytes'Length);
         Src : Videolib.Sources.Source;
      begin
         A.Data := Bytes;
         A.Chunk := 70_000;
         Videolib.Sources.Open_Adapter (Src, A'Access, (others => <>), Videolib.Limits.Default_Limits, S);
         Videolib.Sources.Read_Exact_At (Src, 10, Buf (1 .. 10), S);
         Check (S = Ok and then Buf (1) = Bytes (11), "forward read");
         Videolib.Sources.Read_Exact_At (Src, 0, Buf (1 .. 10), S);
         Check (S = Ok and then Buf (1) = Bytes (1), "re-read inside the cache window");
         Videolib.Sources.Read_Exact_At (Src, 80_000, Buf (1 .. 10), S);
         Check (S = Ok and then Buf (1) = Bytes (80_001), "skip forward by reading");
         Videolib.Sources.Read_Exact_At (Src, 5, Buf (1 .. 10), S);
         Check_Status (S, Not_Seekable, "backward outside the window");
      end;
      --  Failing, live and cancelling adapters.
      declare
         A   : aliased Chunked_Adapter (Bytes'Length);
         Src : Videolib.Sources.Source;
      begin
         A.Data := Bytes;
         A.Fail_At_Call := 2;
         A.Chunk := 10;
         Videolib.Sources.Open_Adapter (Src, A'Access, (Seekable => True, others => <>),
                                        Videolib.Limits.Default_Limits, S);
         Videolib.Sources.Read_At (Src, 0, Buf (1 .. 10), Last, S);
         Check_Status (S, Ok, "first call succeeds");
         Videolib.Sources.Read_At (Src, 70_000, Buf (1 .. 10), Last, S);
         Check_Status (S, Io_Error, "adapter failure propagates");
         A.Fail_With := Cancelled;
         Videolib.Sources.Read_At (Src, 80_000, Buf (1 .. 10), Last, S);
         Check_Status (S, Cancelled, "adapter cancellation propagates");
      end;
      declare
         A   : aliased Chunked_Adapter (10);
         Src : Videolib.Sources.Source;
      begin
         A.Data := Bytes (1 .. 10);
         A.Live := True;
         Videolib.Sources.Open_Adapter (Src, A'Access, (Seekable => True, Live => True, others => <>),
                                        Videolib.Limits.Default_Limits, S);
         Videolib.Sources.Read_Exact_At (Src, 5, Buf (1 .. 10), S);
         Check_Status (S, Need_Input, "live input ended for now");
      end;
   end Adapter_Sources;

   --  An adapter that tries to read its own source from inside its callback.
   type Reentrant_Adapter is limited new Videolib.Sources.Source_Adapter with record
      Target : access Videolib.Sources.Source;
      Inner  : Status_Code := Ok;
   end record;

   overriding procedure Read
     (Adapter : in out Reentrant_Adapter;
      Offset  : Byte_Count;
      Buffer  : out Byte_Array;
      Last    : out Byte_Offset;
      Status  : out Status_Code)
   is
      pragma Unreferenced (Offset);
      Inner_Buffer : Byte_Array (1 .. 1);
      Inner_Last   : Byte_Offset;
   begin
      Videolib.Sources.Read_At (Adapter.Target.all, 0, Inner_Buffer, Inner_Last, Adapter.Inner);
      Buffer := [others => 1];
      Last := Buffer'Last;
      Status := Ok;
   end Read;

   procedure Reentrancy (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Src : aliased Videolib.Sources.Source;
      A   : aliased Reentrant_Adapter;
      S   : Status_Code;
      Buf : Byte_Array (1 .. 4);
      Last : Byte_Offset;
   begin
      A.Target := Src'Unchecked_Access;
      Videolib.Sources.Open_Adapter (Src, A'Access, (Seekable => True, others => <>),
                                     Videolib.Limits.Default_Limits, S);
      Videolib.Sources.Read_At (Src, 0, Buf, Last, S);
      Check_Status (A.Inner, Invalid_State, "re-entrant read is refused");
      Check_Status (S, Ok, "outer read completes");
   end Reentrancy;

   ------------------------------------------------------------------------------------------------------------
   --  M1-03 budgets, cancellation and bounded diagnostics.

   procedure Budgets (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Internal;
      A : constant Memory_Budget.Account := Memory_Budget.Create (1_000);
      S : Status_Code;
      B : Buffers.Shared_Buffer;
   begin
      Memory_Budget.Reserve (A, 600, S);
      Check_Status (S, Ok, "reserve within the limit");
      Memory_Budget.Reserve (A, 500, S);
      Check_Status (S, Over_Limit, "reserve beyond the limit");
      Check (Memory_Budget.Live (A) = 600, "a refused reservation charges nothing");
      Memory_Budget.Release (A, 600);
      Check (Memory_Budget.Live (A) = 0 and then Memory_Budget.Peak (A) = 600, "release and peak");
      Buffers.Allocate (B, A, 100, S);
      Check (S = Ok and then Memory_Budget.Live (A) > 100, "buffer charged with overhead");
      declare
         Copy : constant Buffers.Shared_Buffer := B;
      begin
         Check (Copy.Use_Count = 2, "copies share");
      end;
      B.Clear;
      Check (Memory_Budget.Live (A) = 0, "last copy releases its charge");
      Memory_Budget.Inject_Failure (A, 0);
      Buffers.Allocate (B, A, 10, S);
      Check_Status (S, Out_Of_Memory, "injected allocation failure");
      Check (Memory_Budget.Live (A) = 0 and then B.Is_Null, "rollback after failure");
      Buffers.Allocate (B, A, 10_000, S);
      Check_Status (S, Over_Limit, "buffer beyond the account");
      Memory_Budget.Tighten (A, 2_000_000);
      Check (Memory_Budget.Limit (A) = 1_000, "tighten never raises a limit");
   end Budgets;

   procedure Work_And_Cancellation (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Internal;
      Token : constant Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
      W     : Work_Budget.Budget := Work_Budget.Start (100, Token);
      S     : Status_Code := Ok;
   begin
      Work_Budget.Charge (W, 60, S);
      Work_Budget.Charge (W, 40, S);
      Check_Status (S, Ok, "exactly at the limit");
      Work_Budget.Charge (W, 1, S);
      Check_Status (S, Over_Limit, "past the limit");
      Work_Budget.Restart (W);
      S := Ok;
      Work_Budget.Charge (W, 1, S);
      Check_Status (S, Ok, "restart");
      Videolib.Limits.Cancel (Token);
      Work_Budget.Charge (W, 1, S);
      Check_Status (S, Cancelled, "cancellation seen by the next charge");
      Check (not Videolib.Limits.Is_Cancelled (Videolib.Limits.No_Token), "no token is never cancelled");
      declare
         D : Work_Budget.Budget :=
           Work_Budget.Start (Natural_64'Last / 2, Videolib.Limits.No_Token, Ada.Real_Time.Microseconds (1));
         Deadline_Status : Status_Code := Ok;
      begin
         delay 0.01;
         for I in 1 .. 10_000 loop
            Work_Budget.Charge (D, 1, Deadline_Status);
            exit when Deadline_Status /= Ok;
         end loop;
         Check_Status (Deadline_Status, Timed_Out, "deadline");
      end;
   end Work_And_Cancellation;

   procedure Bounded_Diagnostics (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Diagnostics;
      L : Diagnostic_List := Empty;
      Long : constant String := [1 .. 300 => 'x'];
      --  "a" then 80 two-byte characters: the 160-byte cut would split the last one.
      Accents : String (1 .. 161);
   begin
      for I in 1 .. 100 loop
         Add (L, Generic_Malformed, Detail => Long);
      end loop;
      Check (L.Count = Max_Diagnostics and then L.Dropped = 68, "list bounded, drops counted");
      Check (Detail_Text (L.Items (1))'Length = Max_Detail, "detail truncated");
      Accents (1) := 'a';
      for I in 0 .. 79 loop
         Accents (2 + 2 * I) := Character'Val (16#C3#);
         Accents (3 + 2 * I) := Character'Val (16#A9#);
      end loop;
      declare
         D : constant Diagnostic := Make (Generic_Malformed, Detail => Accents);
      begin
         Check (D.Length = 159, "truncated at a UTF-8 boundary");
      end;
      Check (Videolib.Limits.Is_Valid (Videolib.Limits.Default_Limits)
             and then Videolib.Limits.Is_Valid (Videolib.Limits.Fuzz_Limits), "limit sets valid");
      Check (not Videolib.Limits.Is_Valid ((Videolib.Limits.Default_Limits with delta Max_Workers => 100)),
             "hard maxima enforced");
      Check (Videolib.Limits.Tighten (Videolib.Limits.Default_Limits, Videolib.Limits.Fuzz_Limits).Max_Side = 1_024,
             "tighten takes the minimum");
   end Bounded_Diagnostics;

   ------------------------------------------------------------------------------------------------------------
   --  M1-04 checked arithmetic and non-raising boundaries.

   procedure Checked_Arithmetic (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Internal.Checked;
      use type Interfaces.Unsigned_128;
      Ok_Flag : Boolean := True;
      C : Byte_Count;
      Q, R : Unsigned_Wide;
   begin
      Add (Byte_Count'Last, 1, C, Ok_Flag);
      Check (not Ok_Flag, "addition overflow detected");
      Ok_Flag := True;
      Multiply (Byte_Count (2 ** 32), Byte_Count (2 ** 31), C, Ok_Flag);
      Check (not Ok_Flag, "multiplication overflow detected");
      Ok_Flag := True;
      Multiply_Divide (2 ** 126, 2 ** 64, 2 ** 70, Q, R, Ok_Flag);
      Check (Ok_Flag and then Q = 2 ** 120 and then R = 0, "256-bit intermediate");
      Multiply_Divide (2 ** 126, 2 ** 126, 3, Q, R, Ok_Flag);
      Check (not Ok_Flag, "quotient overflow detected");
      Check (Fits (10, 5, 15) and then not Fits (10, 6, 15) and then not Fits (16, 0, 15), "range checks");
   end Checked_Arithmetic;

   procedure Detect_Never_Raises (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Seed : Interfaces.Unsigned_32 := 12_345;
      Kind : Container_Kind;
      S    : Status_Code;
      function Next return Byte is
         use type Interfaces.Unsigned_32;
      begin
         Seed := Seed * 1_103_515_245 + 12_345;
         return Byte (Interfaces.Shift_Right (Seed, 16) and 16#FF#);
      end Next;
   begin
      for Length in 0 .. 64 loop
         for Trial in 1 .. 50 loop
            declare
               Data : Byte_Array (1 .. Byte_Offset (Length));
            begin
               for B of Data loop
                  B := Next;
               end loop;
               --  Seed signatures now and then.
               if Length >= 4 and then Trial mod 5 = 0 then
                  Data (1 .. 4) := [16#1A#, 16#45#, 16#DF#, 16#A3#];
               end if;
               Videolib.Formats.Detect (Data, Kind, S);
               Check (S in Ok | Need_Input | Unknown_Format, "detect status");
            end;
         end loop;
      end loop;
   end Detect_Never_Raises;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Rational_Conversions'Access, "M1-01 exact rational conversions without drift");
      Register_Routine (T, Memory_And_File_Sources'Access, "M1-02 memory and file sources");
      Register_Routine (T, Regular_Files_Only'Access, "M1-02 regular files only: links and directories refused");
      Register_Routine (T, Adapter_Sources'Access, "M1-02 adapter sources: short reads, forward-only, failures");
      Register_Routine (T, Reentrancy'Access, "M1-02 re-entrant adapter use refused");
      Register_Routine (T, Budgets'Access, "M1-03 memory budget with rollback and injected failure");
      Register_Routine (T, Work_And_Cancellation'Access, "M1-03 work limit, cancellation and deadline");
      Register_Routine (T, Bounded_Diagnostics'Access, "M1-03 bounded diagnostics and limit policy");
      Register_Routine (T, Checked_Arithmetic'Access, "M1-04 checked arithmetic");
      Register_Routine (T, Detect_Never_Raises'Access, "M1-04 detection of random bytes never raises");
   end Register_Tests;

end Videolib.Testing.Test_Foundation;
