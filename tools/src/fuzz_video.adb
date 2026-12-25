with Ada.Command_Line;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Real_Time;
with Ada.Streams;
with Ada.Text_IO;
with Interfaces;
with Videolib;
with Videolib.Limits;
with Videolib_Fixtures.Catalogue;
with Videolib_Tool_Support;

--  Deterministic mutation fuzzing of every catalogue fixture through the reader and decoder under
--  Videolib.Limits.Fuzz_Limits. A run fails when any input raises an exception or takes longer than the
--  per-input time bound; the failing input is written to tests/fixtures/generated/ for reproduction.
--
--     alr --chdir=tools exec -- ./bin/fuzz_video [--iterations N] [--seed S]
--
--  Mutations: bit flips, byte overwrites with boundary values, truncation, insertion, deletion, chunk
--  duplication and size-field corruption (32-bit words set to 0, 1, 2**31 and 2**32 - 1).
procedure Fuzz_Video is
   use Interfaces;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Real_Time.Time_Span;
   use type Ada.Real_Time.Time;
   subtype Byte_Array is Videolib_Fixtures.Byte_Array;
   subtype Byte is Videolib_Fixtures.Byte;

   Iterations : Natural := 200;
   Seed       : Unsigned_64 := 16#5EED#;
   Bound      : constant Ada.Real_Time.Time_Span := Ada.Real_Time.Seconds (5);
   Failures   : Natural := 0;
   Runs       : Natural := 0;

   function Next return Unsigned_64 is
   begin
      --  SplitMix64.
      Seed := Seed + 16#9E37_79B9_7F4A_7C15#;
      declare
         Z : Unsigned_64 := Seed;
      begin
         Z := (Z xor Shift_Right (Z, 30)) * 16#BF58_476D_1CE4_E5B9#;
         Z := (Z xor Shift_Right (Z, 27)) * 16#94D0_49BB_1331_11EB#;
         return Z xor Shift_Right (Z, 31);
      end;
   end Next;

   function Below (Limit : Positive) return Natural is (Natural (Next mod Unsigned_64 (Limit)));

   function Mutate (Data : Byte_Array) return Byte_Array is
      Length : constant Natural := Data'Length;
      At_Pos : constant Ada.Streams.Stream_Element_Offset :=
        Data'First + Ada.Streams.Stream_Element_Offset (Below (Length));
   begin
      case Below (7) is
         when 0 =>
            declare
               Result : Byte_Array := Data;
            begin
               for Flip in 1 .. 1 + Below (8) loop
                  declare
                     I : constant Ada.Streams.Stream_Element_Offset :=
                       Data'First + Ada.Streams.Stream_Element_Offset (Below (Length));
                  begin
                     Result (I) := Result (I) xor Byte (2 ** Below (8));
                  end;
               end loop;
               return Result;
            end;
         when 1 =>
            declare
               Result : Byte_Array := Data;
               Values : constant array (0 .. 5) of Byte := [0, 1, 16#7F#, 16#80#, 16#FE#, 16#FF#];
            begin
               Result (At_Pos) := Values (Below (6));
               return Result;
            end;
         when 2 =>
            return Data (Data'First .. At_Pos - 1);
         when 3 =>
            return Data (Data'First .. At_Pos) & Byte (Below (256)) & Data (At_Pos + 1 .. Data'Last);
         when 4 =>
            return Data (Data'First .. At_Pos - 1) & Data (At_Pos + 1 .. Data'Last);
         when 5 =>
            declare
               Span : constant Ada.Streams.Stream_Element_Offset :=
                 Ada.Streams.Stream_Element_Offset'Min (Data'Last - At_Pos + 1,
                                                        Ada.Streams.Stream_Element_Offset (1 + Below (64)));
            begin
               return Data (Data'First .. At_Pos + Span - 1) & Data (At_Pos .. Data'Last);
            end;
         when others =>
            declare
               Result : Byte_Array := Data;
               Words  : constant array (0 .. 3) of Unsigned_32 := [0, 1, 2 ** 31, Unsigned_32'Last];
               W      : constant Unsigned_32 := Words (Below (4));
            begin
               if At_Pos + 3 <= Data'Last then
                  for K in 0 .. 3 loop
                     Result (At_Pos + Ada.Streams.Stream_Element_Offset (K)) :=
                       Byte (Shift_Right (W, 8 * (3 - K)) and 16#FF#);
                  end loop;
               end if;
               return Result;
            end;
      end case;
   end Mutate;

   procedure Save (Name : String; Data : Byte_Array) is
      Dir : constant String := Videolib_Tool_Support.Root & "/tests/fixtures/generated";
   begin
      Ada.Directories.Create_Path (Dir);
      Videolib_Tool_Support.Write_Bytes (Dir & "/" & Name, Data);
      Ada.Text_IO.Put_Line ("  input saved as tests/fixtures/generated/" & Name);
   end Save;

   Index : Positive := 1;
begin
   while Index <= Ada.Command_Line.Argument_Count loop
      if Ada.Command_Line.Argument (Index) = "--iterations" and then Index < Ada.Command_Line.Argument_Count then
         Iterations := Natural'Value (Ada.Command_Line.Argument (Index + 1));
         Index := Index + 2;
      elsif Ada.Command_Line.Argument (Index) = "--seed" and then Index < Ada.Command_Line.Argument_Count then
         Seed := Unsigned_64'Value (Ada.Command_Line.Argument (Index + 1));
         Index := Index + 2;
      else
         Ada.Text_IO.Put_Line ("usage: fuzz_video [--iterations N] [--seed S]");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
   end loop;

   for Fixture in 1 .. Videolib_Fixtures.Catalogue.Count loop
      declare
         Original : constant Byte_Array := Videolib_Fixtures.Catalogue.Build (Fixture);
      begin
         for Iteration in 1 .. Iterations loop
            declare
               Case_Seed : constant Unsigned_64 := Seed;
               Input     : constant Byte_Array := Mutate (Mutate (Original));
               Frames    : Natural;
               Status    : Videolib.Status_Code;
               Start     : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;
               Name      : constant String :=
                 "fuzz_" & Videolib_Fixtures.Catalogue.Name (Fixture) & "_" & Videolib_Tool_Support.Hex (Case_Seed)
                 & ".bin";
            begin
               Runs := Runs + 1;
               begin
                  Videolib_Tool_Support.Decode_All
                    (Input, Videolib.Limits.Fuzz_Limits, Frames, Status, Exercise => True);
                  if Ada.Real_Time.Clock - Start > Bound then
                     Ada.Text_IO.Put_Line ("SLOW " & Name);
                     Save (Name, Input);
                     Failures := Failures + 1;
                  end if;
               exception
                  when E : others =>
                     Ada.Text_IO.Put_Line ("RAISED " & Name & ": " & Ada.Exceptions.Exception_Information (E));
                     Save (Name, Input);
                     Failures := Failures + 1;
               end;
            end;
         end loop;
      end;
   end loop;
   Ada.Text_IO.Put_Line ("fuzz_video:" & Runs'Image & " inputs," & Failures'Image & " failures");
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Fuzz_Video;
