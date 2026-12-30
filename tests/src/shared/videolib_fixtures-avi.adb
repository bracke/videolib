package body Videolib_Fixtures.AVI is

   use Interfaces;
   use Ada.Strings.Unbounded;
   use type Ada.Streams.Stream_Element_Offset;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   function Flatten (File : Sparse_File) return Byte_Array is
      Result : Byte_Array (1 .. Offset (File.Size)) := [others => 0];
   begin
      for S of File.Segments loop
         for I in 0 .. Length (S.Data) - 1 loop
            Result (Offset (S.Start) + 1 + Offset (I)) := S.Data.Data (I);
         end loop;
      end loop;
      return Result;
   end Flatten;

   procedure Read
     (File   : Sparse_File;
      Offset : Interfaces.Unsigned_64;
      Buffer : out Byte_Array;
      Last   : out Ada.Streams.Stream_Element_Offset)
   is
      Count : Unsigned_64;
   begin
      Buffer := [others => 0];
      if Offset >= File.Size then
         Last := Buffer'First - 1;
         return;
      end if;
      Count := Unsigned_64'Min (Unsigned_64 (Buffer'Length), File.Size - Offset);
      Last := Buffer'First + Ada.Streams.Stream_Element_Offset (Count) - 1;
      for S of File.Segments loop
         declare
            S_First : constant Unsigned_64 := S.Start;
            S_End   : constant Unsigned_64 := S.Start + Unsigned_64 (Length (S.Data));
            First   : constant Unsigned_64 := Unsigned_64'Max (S_First, Offset);
            Finish  : constant Unsigned_64 := Unsigned_64'Min (S_End, Offset + Count);
         begin
            if First < Finish then
               for P in First .. Finish - 1 loop
                  Buffer (Buffer'First + Ada.Streams.Stream_Element_Offset (P - Offset)) :=
                    S.Data.Data (Natural (P - S_First));
               end loop;
            end if;
         end;
      end loop;
   end Read;

   function From (Data : Byte_Array) return Builder is
      B : Builder;
   begin
      Bytes (B, Data);
      return B;
   end From;

   ----------------------------------------------------------------------------------------------------------
   --  Sparse writer.
   ----------------------------------------------------------------------------------------------------------

   type Writer is record
      File          : Sparse_File;
      Current       : Builder;
      Current_Start : Unsigned_64 := 0;
   end record;

   function Position (W : Writer) return Unsigned_64 is (W.Current_Start + Unsigned_64 (Length (W.Current)));

   procedure Gap (W : in out Writer; Count : Unsigned_64) is
      Here : constant Unsigned_64 := Position (W);
   begin
      if Length (W.Current) > 0 then
         W.File.Segments.Append (Segment'(Start => W.Current_Start, Data => W.Current));
      end if;
      W.Current := (others => <>);
      W.Current_Start := Here + Count;
   end Gap;

   procedure Patch (W : in out Writer; At_Offset : Unsigned_64; Value : Unsigned_32) is
   begin
      if At_Offset >= W.Current_Start then
         Patch_U32_LE (W.Current, Natural (At_Offset - W.Current_Start), Value);
         return;
      end if;
      for S of W.File.Segments loop
         if At_Offset >= S.Start and then At_Offset + 4 <= S.Start + Unsigned_64 (Length (S.Data)) then
            Patch_U32_LE (S.Data, Natural (At_Offset - S.Start), Value);
            return;
         end if;
      end loop;
      raise Program_Error with "patch outside the stored segments";
   end Patch;

   procedure Patch_64 (W : in out Writer; At_Offset : Unsigned_64; Value : Unsigned_64) is
   begin
      Patch (W, At_Offset, Unsigned_32 (Value and 16#FFFF_FFFF#));
      Patch (W, At_Offset + 4, Unsigned_32 (Shift_Right (Value, 32)));
   end Patch_64;

   procedure Begin_Chunk (W : in out Writer; Id : String; Mark : out Unsigned_64) is
   begin
      Text (W.Current, Id);
      Mark := Position (W);
      U32_LE (W.Current, 0);
   end Begin_Chunk;

   procedure End_Chunk (W : in out Writer; Mark : Unsigned_64) is
      Size : constant Unsigned_64 := Position (W) - Mark - 4;
   begin
      if Size > 16#FFFF_FFFF# then
         raise Program_Error with "chunk beyond 4 GiB";
      end if;
      Patch (W, Mark, Unsigned_32 (Size));
      if Size mod 2 = 1 then
         U8 (W.Current, 0);
      end if;
   end End_Chunk;

   procedure Begin_List (W : in out Writer; Id, Kind : String; Mark : out Unsigned_64) is
   begin
      Begin_Chunk (W, Id, Mark);
      Text (W.Current, Kind);
   end Begin_List;

   function Two_Digits (N : Natural) return String is
     ([Character'Val (Character'Pos ('0') + N / 10), Character'Val (Character'Pos ('0') + N mod 10)]);

   function Chunk_Id (Streams : Stream_Array; N : Natural) return String is
     (Two_Digits (N)
      & (if Streams (Streams'First + N).Kind = Audio then "wb"
         elsif Streams (Streams'First + N).RGB then "db" else "dc"));

   ----------------------------------------------------------------------------------------------------------

   function Build (Streams : Stream_Array; Chunks : Chunk_Vectors.Vector; Layout : Options) return Sparse_File is
      W           : Writer;
      Riff, Hdrl  : Unsigned_64;
      Mark        : Unsigned_64;
      Movi        : Unsigned_64;
      Movi_Id     : Unsigned_64;
      Riff2, Movi2 : Unsigned_64 := 0;
      Movi2_Id    : Unsigned_64 := 0;
      N_Streams   : constant Natural := Streams'Length;
      Split       : constant Boolean := Layout.Split_At > 0;
      Last_First  : constant Natural :=
        (if Split then Layout.Split_At - 1 else Natural (Chunks.Length));
      Headers     : array (1 .. Natural (Chunks.Length)) of Unsigned_64 := [others => 0];
      Rec_Marks   : array (1 .. Natural (Chunks.Length)) of Unsigned_64 := [others => 0];
      type Mark_Array is array (0 .. 99) of Unsigned_64;
      Super_At    : Mark_Array := [others => 0];
      Std_At      : array (1 .. 2) of Mark_Array := [others => [others => 0]];
      Std_Size    : array (1 .. 2) of Mark_Array := [others => [others => 0]];
      Std_Count   : array (1 .. 2) of Mark_Array := [others => [others => 0]];
      First_Video : Natural := Streams'First;

      function Length_Of (N : Natural) return Unsigned_32 is
         Total : Unsigned_64 := 0;
         S     : constant Stream := Streams (Streams'First + N);
      begin
         for C of Chunks loop
            if C.Stream = N then
               Total := Total + (if S.Kind = Audio and then S.Sample_Size > 0
                                 then Unsigned_64 (Length (C.Data)) / Unsigned_64 (S.Sample_Size) else 1);
            end if;
         end loop;
         return Unsigned_32 (Total);
      end Length_Of;

      procedure Write_Chunks (From, To : Natural) is
         Rec : Unsigned_64 := 0;
      begin
         for K in From .. To loop
            if Layout.Rec_Lists and then (K - From) mod 2 = 0 then
               Begin_List (W, "LIST", "rec ", Rec);
               Rec_Marks (K) := Rec - 4;
            end if;
            Headers (K) := Position (W);
            Begin_Chunk (W, Chunk_Id (Streams, Chunks (K).Stream), Mark);
            Bytes (W.Current, To_Array (Chunks (K).Data));
            End_Chunk (W, Mark);
            if Layout.Rec_Lists and then ((K - From) mod 2 = 1 or else K = To) then
               End_Chunk (W, Rec);
            end if;
         end loop;
      end Write_Chunks;

      --  The standard indexes of one movi list, at its end.
      procedure Write_Standard (Part : Positive; From, To : Natural; Base : Unsigned_64) is
      begin
         for N in 0 .. N_Streams - 1 loop
            declare
               Count : Natural := 0;
               Start : constant Unsigned_64 := Position (W);
            begin
               for K in From .. To loop
                  if Chunks (K).Stream = N then
                     Count := Count + 1;
                  end if;
               end loop;
               Begin_Chunk (W, "ix" & Two_Digits (N), Mark);
               U16_LE (W.Current, 2);
               U8 (W.Current, 0);
               U8 (W.Current, 1);
               U32_LE (W.Current, Unsigned_32 (Count));
               Text (W.Current, Chunk_Id (Streams, N));
               U64_LE (W.Current, Base);
               U32_LE (W.Current, 0);
               for K in From .. To loop
                  if Chunks (K).Stream = N then
                     U32_LE (W.Current, Unsigned_32 (Headers (K) + 8 - Base));
                     U32_LE (W.Current, Unsigned_32 (Length (Chunks (K).Data))
                                        or (if Chunks (K).Key then 0 else 16#8000_0000#));
                  end if;
               end loop;
               End_Chunk (W, Mark);
               Std_At (Part) (N) := Start;
               Std_Size (Part) (N) := Position (W) - Start;
               Std_Count (Part) (N) := Unsigned_64 (Count);
            end;
         end loop;
      end Write_Standard;
   begin
      for I in Streams'Range loop
         if Streams (I).Kind = Video then
            First_Video := I;
            exit;
         end if;
      end loop;

      Begin_List (W, "RIFF", "AVI ", Riff);
      Begin_List (W, "LIST", "hdrl", Hdrl);
      Begin_Chunk (W, "avih", Mark);
      declare
         V      : constant Stream := Streams (First_Video);
         Frames : Natural := 0;
      begin
         for K in 1 .. Last_First loop
            if Chunks (K).Stream = First_Video - Streams'First then
               Frames := Frames + 1;
            end if;
         end loop;
         U32_LE (W.Current, Unsigned_32 (1_000_000 * Long_Long_Integer (V.Scale) / Long_Long_Integer (V.Rate)));
         U32_LE (W.Current, 0);
         U32_LE (W.Current, 0);
         U32_LE (W.Current, (if Layout.Index = No_Index then 0 else 16#10#));
         U32_LE (W.Current, Unsigned_32 (Frames));
         U32_LE (W.Current, 0);
         U32_LE (W.Current, Unsigned_32 (N_Streams));
         U32_LE (W.Current, 0);
         U32_LE (W.Current, Unsigned_32 (V.Width));
         U32_LE (W.Current, Unsigned_32 (abs V.Height));
         for R in 1 .. 4 loop
            U32_LE (W.Current, 0);
         end loop;
      end;
      End_Chunk (W, Mark);

      for N in 0 .. N_Streams - 1 loop
         declare
            S    : constant Stream := Streams (Streams'First + N);
            Strl : Unsigned_64;
         begin
            Begin_List (W, "LIST", "strl", Strl);
            Begin_Chunk (W, "strh", Mark);
            Text (W.Current, (if S.Kind = Video then "vids" else "auds"));
            if S.Kind = Audio then
               U32_LE (W.Current, 0);
            elsif S.RGB then
               Text (W.Current, "DIB ");
            else
               Text (W.Current, S.Compression);
            end if;
            U32_LE (W.Current, 0);
            U16_LE (W.Current, 0);
            U16_LE (W.Current, 0);
            U32_LE (W.Current, 0);
            U32_LE (W.Current, Unsigned_32 (S.Scale));
            U32_LE (W.Current, Unsigned_32 (S.Rate));
            U32_LE (W.Current, Unsigned_32 (S.Start));
            U32_LE (W.Current, Length_Of (N));
            U32_LE (W.Current, 0);
            U32_LE (W.Current, 16#FFFF_FFFF#);
            U32_LE (W.Current, Unsigned_32 (S.Sample_Size));
            U16_LE (W.Current, 0);
            U16_LE (W.Current, 0);
            U16_LE (W.Current, (if S.Kind = Video then S.Width else 0));
            U16_LE (W.Current, (if S.Kind = Video then abs S.Height else 0));
            End_Chunk (W, Mark);
            Begin_Chunk (W, "strf", Mark);
            if S.Kind = Video then
               U32_LE (W.Current, 40 + Unsigned_32 (S.Setup.Length));
               U32_LE (W.Current, Unsigned_32 (S.Width));
               U32_LE (W.Current, Unsigned_32 (Integer_64 (S.Height) mod 2 ** 32));
               U16_LE (W.Current, 1);
               U16_LE (W.Current, S.Bit_Count);
               if S.RGB then
                  U32_LE (W.Current, 0);
               else
                  Text (W.Current, S.Compression);
               end if;
               U32_LE (W.Current, 0);
               U32_LE (W.Current, 0);
               U32_LE (W.Current, 0);
               U32_LE (W.Current, 0);
               U32_LE (W.Current, 0);
               Append (W.Current, (Data => S.Setup));
            else
               declare
                  --  A stream of packets of any size has no size of a block.
                  Align : constant Natural :=
                    (if S.Sample_Size = 0 and then S.Format_Tag not in 1 | 3 | 6 | 7 | 16#FFFE# then 1
                     else S.Channels * ((S.Bits + 7) / 8));
               begin
                  U16_LE (W.Current, S.Format_Tag);
                  U16_LE (W.Current, S.Channels);
                  U32_LE (W.Current, Unsigned_32 (S.Sample_Rate));
                  U32_LE (W.Current, Unsigned_32 (S.Sample_Rate * Align));
                  U16_LE (W.Current, Align);
                  U16_LE (W.Current, S.Bits);
                  U16_LE (W.Current, 0);
               end;
            end if;
            End_Chunk (W, Mark);
            if Length (S.Name) > 0 then
               Begin_Chunk (W, "strn", Mark);
               Text (W.Current, To_String (S.Name));
               U8 (W.Current, 0);
               End_Chunk (W, Mark);
            end if;
            if S.Kind = Video and then S.Aspect_X > 0 then
               Begin_Chunk (W, "vprp", Mark);
               U32_LE (W.Current, 0);
               U32_LE (W.Current, 0);
               U32_LE (W.Current, Unsigned_32 (S.Rate / S.Scale));
               U32_LE (W.Current, Unsigned_32 (S.Width));
               U32_LE (W.Current, Unsigned_32 (abs S.Height));
               U32_LE (W.Current, Unsigned_32 (S.Aspect_X * 65_536 + S.Aspect_Y));
               U32_LE (W.Current, Unsigned_32 (S.Width));
               U32_LE (W.Current, Unsigned_32 (abs S.Height));
               U32_LE (W.Current, Unsigned_32 (S.Fields));
               End_Chunk (W, Mark);
            end if;
            if Layout.Index = OpenDML then
               Begin_Chunk (W, "indx", Mark);
               U16_LE (W.Current, 4);
               U8 (W.Current, (if Layout.Damage = Field_Index then 1 else 0));
               U8 (W.Current, 0);
               U32_LE (W.Current, (if Split or else Layout.Damage = Cyclic_Super_Index then 2 else 1));
               Text (W.Current, Chunk_Id (Streams, N));
               for R in 1 .. 3 loop
                  U32_LE (W.Current, 0);
               end loop;
               Super_At (N) := Position (W);
               for E in 1 .. 2 loop
                  U64_LE (W.Current, 0);
                  U32_LE (W.Current, 0);
                  U32_LE (W.Current, 0);
               end loop;
               End_Chunk (W, Mark);
            end if;
            End_Chunk (W, Strl);
         end;
      end loop;
      if Layout.Index = OpenDML then
         declare
            Odml : Unsigned_64;
            Total : Natural := 0;
         begin
            for C of Chunks loop
               if C.Stream = First_Video - Streams'First then
                  Total := Total + 1;
               end if;
            end loop;
            Begin_List (W, "LIST", "odml", Odml);
            Begin_Chunk (W, "dmlh", Mark);
            U32_LE (W.Current, Unsigned_32 (Total));
            End_Chunk (W, Mark);
            End_Chunk (W, Odml);
         end;
      end if;
      End_Chunk (W, Hdrl);

      if Length (Layout.Title) > 0 then
         declare
            Info : Unsigned_64;
         begin
            Begin_List (W, "LIST", "INFO", Info);
            Begin_Chunk (W, "INAM", Mark);
            Text (W.Current, To_String (Layout.Title));
            U8 (W.Current, 0);
            End_Chunk (W, Mark);
            End_Chunk (W, Info);
         end;
      end if;
      if Layout.Junk_Bytes > 0 then
         Begin_Chunk (W, "JUNK", Mark);
         for I in 1 .. Layout.Junk_Bytes loop
            U8 (W.Current, 0);
         end loop;
         End_Chunk (W, Mark);
      end if;

      Begin_List (W, "LIST", "movi", Movi);
      Movi_Id := Movi + 4;
      Write_Chunks (1, Last_First);
      if Layout.Index = OpenDML then
         Write_Standard (1, 1, Last_First, Movi_Id);
      end if;
      if Layout.Gap_In_First > 0 then
         Begin_Chunk (W, "JUNK", Mark);
         Gap (W, Layout.Gap_In_First);
         End_Chunk (W, Mark);
      end if;
      End_Chunk (W, Movi);

      if Layout.Index in Relative_Idx1 | Absolute_Idx1 then
         declare
            type Entry_Row is record
               Id     : String (1 .. 4);
               Flags  : Unsigned_32;
               Where  : Unsigned_64;
               Size   : Unsigned_32;
            end record;
            Rows  : array (1 .. 2 * Last_First) of Entry_Row;
            Count : Natural := 0;
            Data_Seen : Natural := 0;
            Base  : constant Unsigned_64 := (if Layout.Index = Relative_Idx1 then Movi_Id else 0);
         begin
            for K in 1 .. Last_First loop
               if Layout.Rec_Lists and then Rec_Marks (K) /= 0 then
                  Count := Count + 1;
                  Rows (Count) := ("rec ", 16#01#, Rec_Marks (K), 0);
               end if;
               Count := Count + 1;
               Data_Seen := Data_Seen + 1;
               Rows (Count) := (Chunk_Id (Streams, Chunks (K).Stream),
                                (if Chunks (K).Key then 16#10# else 0),
                                Headers (K),
                                Unsigned_32 (Length (Chunks (K).Data)));
               if Layout.Damage = Entry_Outside_Movi and then Data_Seen = 2 then
                  Rows (Count).Where := Rows (Count).Where + 16#0100_0000#;
               end if;
            end loop;
            if Layout.Damage = Decreasing_Offsets and then Count >= 2 then
               declare
                  T : constant Entry_Row := Rows (1);
               begin
                  Rows (1) := Rows (2);
                  Rows (2) := T;
               end;
            end if;
            Begin_Chunk (W, "idx1", Mark);
            for R of Rows (1 .. Count) loop
               Text (W.Current, R.Id);
               U32_LE (W.Current, R.Flags);
               U32_LE (W.Current, Unsigned_32 (R.Where - Base));
               U32_LE (W.Current, R.Size);
            end loop;
            End_Chunk (W, Mark);
         end;
      end if;
      End_Chunk (W, Riff);

      if Split then
         Begin_List (W, "RIFF", "AVIX", Riff2);
         Begin_List (W, "LIST", "movi", Movi2);
         Movi2_Id := Movi2 + 4;
         if Layout.Gap_In_Extension > 0 then
            declare
               Junk : Unsigned_64;
            begin
               Begin_Chunk (W, "JUNK", Junk);
               Gap (W, Layout.Gap_In_Extension);
               End_Chunk (W, Junk);
            end;
         end if;
         Write_Chunks (Layout.Split_At, Natural (Chunks.Length));
         if Layout.Index = OpenDML then
            Write_Standard (2, Layout.Split_At, Natural (Chunks.Length), Movi2_Id);
         end if;
         End_Chunk (W, Movi2);
         End_Chunk (W, Riff2);
      end if;

      if Layout.Index = OpenDML then
         for N in 0 .. N_Streams - 1 loop
            declare
               Second : constant Positive := (if Layout.Damage = Cyclic_Super_Index then 1 else 2);
            begin
               Patch_64 (W, Super_At (N), Std_At (1) (N));
               Patch (W, Super_At (N) + 8, Unsigned_32 (Std_Size (1) (N)));
               Patch (W, Super_At (N) + 12, Unsigned_32 (Std_Count (1) (N)));
               if Split or else Layout.Damage = Cyclic_Super_Index then
                  Patch_64 (W, Super_At (N) + 16, Std_At (Second) (N));
                  Patch (W, Super_At (N) + 24, Unsigned_32 (Std_Size (Second) (N)));
                  Patch (W, Super_At (N) + 28, Unsigned_32 (Std_Count (Second) (N)));
               end if;
            end;
         end loop;
      end if;

      Gap (W, 0);
      W.File.Size := W.Current_Start;
      return W.File;
   end Build;

   ----------------------------------------------------------------------------------------------------------

   function DIB_Frame (Width : Positive; Height : Integer; Bits : Positive; Frame : Natural) return Builder is
      B      : Builder;
      Rows   : constant Positive := abs Height;
      Per    : constant Positive := Bits / 8;
      Padded : constant Natural := (Width * Per + 3) / 4 * 4;
   begin
      for R in 0 .. Rows - 1 loop
         declare
            Y : constant Natural := (if Height > 0 then Rows - 1 - R else R);
         begin
            for X in 0 .. Width - 1 loop
               U8 (B, Sample (Gradient, 3, X, Y, Frame, Width));
               U8 (B, Sample (Gradient, 2, X, Y, Frame, Width));
               U8 (B, Sample (Gradient, 1, X, Y, Frame, Width));
               if Per = 4 then
                  U8 (B, 0);
               end if;
            end loop;
            for P in Width * Per + 1 .. Padded loop
               U8 (B, 0);
            end loop;
         end;
      end loop;
      return B;
   end DIB_Frame;

   function YUY2_Frame (Width, Height : Positive; Frame : Natural) return Builder is
      B : Builder;
   begin
      for Y in 0 .. Height - 1 loop
         for X in 0 .. Width / 2 - 1 loop
            U8 (B, Sample (Gradient, 1, 2 * X, Y, Frame, Width));
            U8 (B, Sample (Gradient, 2, X, Y, Frame, Width / 2));
            U8 (B, Sample (Gradient, 1, 2 * X + 1, Y, Frame, Width));
            U8 (B, Sample (Gradient, 3, X, Y, Frame, Width / 2));
         end loop;
      end loop;
      return B;
   end YUY2_Frame;

   function I420_Frame (Width, Height : Positive; Frame : Natural; Swap : Boolean := False) return Builder is
      B  : Builder;
      CW : constant Positive := (Width + 1) / 2;
      CH : constant Positive := (Height + 1) / 2;
   begin
      for Y in 0 .. Height - 1 loop
         for X in 0 .. Width - 1 loop
            U8 (B, Sample (Gradient, 1, X, Y, Frame, Width));
         end loop;
      end loop;
      for P in 1 .. 2 loop
         declare
            Plane : constant Positive := (if Swap then 4 - P else P + 1);
         begin
            for Y in 0 .. CH - 1 loop
               for X in 0 .. CW - 1 loop
                  U8 (B, Sample (Gradient, Plane, X, Y, Frame, CW));
               end loop;
            end loop;
         end;
      end loop;
      return B;
   end I420_Frame;

end Videolib_Fixtures.AVI;
