with Ada.Unchecked_Conversion;
with System;

package body Videolib.Internal.Edge_Filters is

   use Sample_Filters;
   use type System.Bit_Order;

   subtype Lane is Natural range 0 .. 7;
   subtype Eight is Pixel_Array (Lane);

   --  The samples across the edge: P7 .. P0 are 0 .. 7 and Q0 .. Q7 are 8 .. 15.
   type Block is array (0 .. 15) of Eight;

   type Words is array (Lane) of Unsigned_16;
   type Octets is array (Lane) of Unsigned_64;

   function As_Word is new Ada.Unchecked_Conversion (Eight, Unsigned_64);
   function As_Eight is new Ada.Unchecked_Conversion (Unsigned_64, Eight);

   type Quads is array (0 .. 1) of Unsigned_64;
   function As_Quads is new Ada.Unchecked_Conversion (Words, Quads);

   All_Ones : constant Unsigned_16 := 16#FFFF#;

   function Distance (A, B : Unsigned_16) return Unsigned_16 is
     (Greater (A, B) - Lesser (A, B))
   with Inline_Always;

   function Chosen (Mask, Yes, No : Unsigned_16) return Unsigned_16 is ((Yes and Mask) or (No and not Mask))
   with Inline_Always;

   --  Clamp a signed value stored with offset 1024 to -128 .. 127.
   function Clamp_Signed (Value : Unsigned_16) return Unsigned_16 is
     (Lesser (Greater (Value, 1_024 - 128), 1_024 + 127))
   with Inline_Always;

   --  Clamp a sample stored with offset 256 to 0 .. 255, without the offset.
   function Clamp_Sample (Value : Unsigned_16) return Unsigned_16 is
     (Lesser (Greater (Value, 256), 511) - 256)
   with Inline_Always;

   function Byte_Of (Value : Unsigned_16) return Unsigned_8 is (Unsigned_8 (Value and 255))
   with Inline_Always;

   --  Exchange rows and columns of eight by eight bytes.
   procedure Transpose (V : in out Octets)
   with Inline_Always;

   procedure Transpose (V : in out Octets) is
      Little : constant Boolean := System.Default_Bit_Order = System.Low_Order_First;

      --  Exchange the parts of A and B that lie across the diagonal, Shift bits apart.
      procedure Swap (A, B : in out Unsigned_64; Shift : Natural; Mask : Unsigned_64)
      with Inline_Always;

      procedure Swap (A, B : in out Unsigned_64; Shift : Natural; Mask : Unsigned_64) is
         T : Unsigned_64;
      begin
         if Little then
            T := (Shift_Right (A, Shift) xor B) and Mask;
            B := B xor T;
            A := A xor Shift_Left (T, Shift);
         else
            T := (Shift_Right (B, Shift) xor A) and Mask;
            A := A xor T;
            B := B xor Shift_Left (T, Shift);
         end if;
      end Swap;
   begin
      for I in 0 .. 3 loop
         Swap (V (2 * I), V (2 * I + 1), 8, 16#00FF_00FF_00FF_00FF#);
      end loop;
      for I in 0 .. 1 loop
         Swap (V (4 * I), V (4 * I + 2), 16, 16#0000_FFFF_0000_FFFF#);
         Swap (V (4 * I + 1), V (4 * I + 3), 16, 16#0000_FFFF_0000_FFFF#);
      end loop;
      for I in 0 .. 3 loop
         Swap (V (I), V (I + 4), 32, 16#0000_0000_FFFF_FFFF#);
      end loop;
   end Transpose;

   --  Which samples of the edge are filtered at all, and which have a high variance beside it.
   procedure Classify
     (P3, P2, P1, P0, Q0, Q1, Q2, Q3    : Eight;
      Edge, Interior, Hev, Use_Interior : Unsigned_16;
      Active, High                      : out Words)
   with Inline_Always;

   procedure Classify
     (P3, P2, P1, P0, Q0, Q1, Q2, Q3    : Eight;
      Edge, Interior, Hev, Use_Interior : Unsigned_16;
      Active, High                      : out Words) is
   begin
      for I in Lane loop
         pragma Loop_Optimize (No_Unroll, Vector);
         declare
            P32 : constant Unsigned_16 := Distance (Unsigned_16 (P3 (I)), Unsigned_16 (P2 (I)));
            P21 : constant Unsigned_16 := Distance (Unsigned_16 (P2 (I)), Unsigned_16 (P1 (I)));
            P10 : constant Unsigned_16 := Distance (Unsigned_16 (P1 (I)), Unsigned_16 (P0 (I)));
            Q10 : constant Unsigned_16 := Distance (Unsigned_16 (Q1 (I)), Unsigned_16 (Q0 (I)));
            Q21 : constant Unsigned_16 := Distance (Unsigned_16 (Q2 (I)), Unsigned_16 (Q1 (I)));
            Q32 : constant Unsigned_16 := Distance (Unsigned_16 (Q3 (I)), Unsigned_16 (Q2 (I)));
            PQ0 : constant Unsigned_16 := Distance (Unsigned_16 (P0 (I)), Unsigned_16 (Q0 (I)));
            PQ1 : constant Unsigned_16 := Distance (Unsigned_16 (P1 (I)), Unsigned_16 (Q1 (I)));
         begin
            Active (I) := not
              (Beyond (PQ0 * 2 + Shift_Right (PQ1, 1), Edge)
               or (Use_Interior
                   and (Beyond (P32, Interior) or Beyond (P21, Interior) or Beyond (P10, Interior)
                        or Beyond (Q10, Interior) or Beyond (Q21, Interior) or Beyond (Q32, Interior))));
            High (I) := Beyond (P10, Hev) or Beyond (Q10, Hev);
         end;
      end loop;
   end Classify;

   --  The common adjustment of P0 and Q0 where On is set, with P1 - Q1 counted where Outer is set, and the one of P1
   --  and Q1 where Side is set.
   procedure Adjust
     (P1, P0, Q0, Q1     : Eight;
      On, Outer, Side    : Words;
      N_P1, N_P0         : out Eight;
      N_Q0, N_Q1         : out Eight)
   with Inline_Always;

   procedure Adjust
     (P1, P0, Q0, Q1     : Eight;
      On, Outer, Side    : Words;
      N_P1, N_P0         : out Eight;
      N_Q0, N_Q1         : out Eight) is
   begin
      for I in Lane loop
         pragma Loop_Optimize (No_Unroll, Vector);
         declare
            A1 : constant Unsigned_16 := Unsigned_16 (P1 (I));
            A0 : constant Unsigned_16 := Unsigned_16 (P0 (I));
            B0 : constant Unsigned_16 := Unsigned_16 (Q0 (I));
            B1 : constant Unsigned_16 := Unsigned_16 (Q1 (I));
            A  : constant Unsigned_16 :=
              Clamp_Signed (1_024 + ((Clamp_Signed (1_024 + A1 - B1) - 1_024) and Outer (I)) + 3 * (B0 - A0));
            --  (a + 4) >> 3 and (a + 3) >> 3 with offset 128, and (F1 + 1) >> 1 with offset 64.
            F1 : constant Unsigned_16 := Shift_Right (Lesser (A + 4, 1_024 + 127), 3);
            F2 : constant Unsigned_16 := Shift_Right (Lesser (A + 3, 1_024 + 127), 3);
            F3 : constant Unsigned_16 := Shift_Right (F1 + 1, 1);
         begin
            N_P1 (I) := Byte_Of (Chosen (Side (I), Clamp_Sample (256 - 64 + A1 + F3), A1));
            N_P0 (I) := Byte_Of (Chosen (On (I), Clamp_Sample (256 - 128 + A0 + F2), A0));
            N_Q0 (I) := Byte_Of (Chosen (On (I), Clamp_Sample (256 + 128 + B0 - F1), B0));
            N_Q1 (I) := Byte_Of (Chosen (Side (I), Clamp_Sample (256 + 64 + B1 - F3), B1));
         end;
      end loop;
   end Adjust;

   --  w of the macroblock filter with offset 128.
   function Macroblock_Weight (P1, P0, Q0, Q1 : Eight) return Words
   with Inline_Always;

   function Macroblock_Weight (P1, P0, Q0, Q1 : Eight) return Words is
   begin
      return W : Words do
         for I in Lane loop
            pragma Loop_Optimize (No_Unroll, Vector);
            W (I) :=
              Clamp_Signed (Clamp_Signed (1_024 + Unsigned_16 (P1 (I)) - Unsigned_16 (Q1 (I)))
                            + 3 * (Unsigned_16 (Q0 (I)) - Unsigned_16 (P0 (I)))) - (1_024 - 128);
         end loop;
      end return;
   end Macroblock_Weight;

   --  Move P up and Q down by (Factor * w + 63) >> 7 where On is set; the term has the offset Factor.
   procedure Spread (P, Q : in out Eight; W, On : Words; Factor : Unsigned_16)
   with Inline_Always;

   procedure Spread (P, Q : in out Eight; W, On : Words; Factor : Unsigned_16) is
      Old_P : constant Eight := P;
      Old_Q : constant Eight := Q;
      New_P, New_Q : Eight;
   begin
      for I in Lane loop
         pragma Loop_Optimize (No_Unroll, Vector);
         declare
            A : constant Unsigned_16 := Shift_Right (Factor * W (I) + 63, 7);
            X : constant Unsigned_16 := Unsigned_16 (Old_P (I));
            Y : constant Unsigned_16 := Unsigned_16 (Old_Q (I));
         begin
            New_P (I) := Byte_Of (Chosen (On (I), Clamp_Sample (256 - Factor + X + A), X));
            New_Q (I) := Byte_Of (Chosen (On (I), Clamp_Sample (256 + Factor + Y - A), Y));
         end;
      end loop;
      P := New_P;
      Q := New_Q;
   end Spread;

   function None (Mask : Words) return Boolean is
     (As_Quads (Mask) = [0, 0])
   with Inline_Always;

   --  Everything but the flat filters. Active tells which samples of the edge are filtered at all.
   procedure Filter_Near
     (B        : in out Block;
      Kind     : Filter_Kind;
      Edge     : Threshold;
      Interior : Threshold;
      Hev      : Threshold;
      Active   : out Words)
   is
      P1 : constant Eight := B (6);
      P0 : constant Eight := B (7);
      Q0 : constant Eight := B (8);
      Q1 : constant Eight := B (9);
      High, On, Outer, Side : Words;
      N_P1, N_P0, N_Q0, N_Q1 : Eight;
      --  Masks chosen by the kind: whether P1 - Q1 always counts, whether P1 and Q1 may change, and whether samples
      --  of low variance are left to the macroblock filter.
      Always  : constant Unsigned_16 := (if Kind in Simple | Macroblock then All_Ones else 0);
      Inner   : constant Unsigned_16 := (if Kind in Simple | Macroblock then 0 else All_Ones);
      Low_Too : constant Unsigned_16 := (if Kind = Macroblock then 0 else All_Ones);
   begin
      Classify (B (4), B (5), P1, P0, Q0, Q1, B (10), B (11), Edge, Interior, Hev,
                (if Kind = Simple then 0 else All_Ones), Active, High);
      if None (Active) then
         return;
      end if;
      for I in Lane loop
         pragma Loop_Optimize (No_Unroll, Vector);
         On (I) := Active (I) and (High (I) or Low_Too);
         Outer (I) := High (I) or Always;
         Side (I) := Active (I) and Inner and not High (I);
      end loop;
      Adjust (P1, P0, Q0, Q1, On, Outer, Side, N_P1, N_P0, N_Q0, N_Q1);
      B (6) := N_P1;
      B (7) := N_P0;
      B (8) := N_Q0;
      B (9) := N_Q1;
      if Kind = Macroblock then
         declare
            W : constant Words := Macroblock_Weight (P1, P0, Q0, Q1);
         begin
            for I in Lane loop
               pragma Loop_Optimize (No_Unroll, Vector);
               On (I) := Active (I) and not High (I);
            end loop;
            Spread (B (7), B (8), W, On, 27);
            Spread (B (6), B (9), W, On, 18);
            Spread (B (5), B (10), W, On, 9);
         end;
      end if;
   end Filter_Near;

   --  (Total + Here) >> Bits where Mask is set, else Before.
   function Means (Here, Before : Eight; Total, Mask : Words; Bits : Positive) return Eight
   with Inline_Always;

   function Means (Here, Before : Eight; Total, Mask : Words; Bits : Positive) return Eight is
   begin
      return Result : Eight do
         for I in Lane loop
            pragma Loop_Optimize (No_Unroll, Vector);
            Result (I) :=
              Byte_Of (Chosen (Mask (I), Shift_Right (Total (I) + Unsigned_16 (Here (I)), Bits),
                               Unsigned_16 (Before (I))));
         end loop;
      end return;
   end Means;

   function Moved (Total : Words; Leaving, Coming : Eight) return Words
   with Inline_Always;

   function Moved (Total : Words; Leaving, Coming : Eight) return Words is
   begin
      return Result : Words do
         for I in Lane loop
            pragma Loop_Optimize (No_Unroll, Vector);
            Result (I) := Total (I) + Unsigned_16 (Coming (I)) - Unsigned_16 (Leaving (I));
         end loop;
      end return;
   end Moved;

   --  The wide filter process of VP9 (section 8.8.5.3) over N + 1 samples on both sides of the edge, where Mask is
   --  set: every result is the rounded mean of the 2 * N + 1 samples around it (those beyond the last one are
   --  the last one) and of the sample itself, kept as a running sum.
   procedure Filter_Flat (B : in out Block; Old : Block; N : Positive; Bits : Positive; Mask : Words)
   with Pre => N in 3 | 7;

   procedure Filter_Flat (B : in out Block; Old : Block; N : Positive; Bits : Positive; Mask : Words) is
      First : constant Natural := 7 - N;
      Last  : constant Natural := 8 + N;
      Half  : constant Unsigned_16 := Shift_Left (1, Bits - 1);
      Sum   : Words := [others => Half];

      procedure Add (Sample : Eight; Times : Unsigned_16)
      with Inline_Always;

      procedure Add (Sample : Eight; Times : Unsigned_16) is
      begin
         for I in Lane loop
            pragma Loop_Optimize (No_Unroll, Vector);
            Sum (I) := Sum (I) + Times * Unsigned_16 (Sample (I));
         end loop;
      end Add;
   begin
      --  The window of the first result: First - N + 1 .. First + N + 1.
      Add (Old (First), Unsigned_16 (N));
      for K in First + 1 .. First + N + 1 loop
         Add (Old (K), 1);
      end loop;
      for K in First + 1 .. Last - 1 loop
         declare
            Here    : constant Eight := Old (K);
            Leaving : constant Eight := Old (Natural'Max (First, K - N));
            Coming  : constant Eight := Old (Natural'Min (Last, K + N + 1));
            Total   : constant Words := Sum;
         begin
            B (K) := Means (Here, B (K), Total, Mask, Bits);
            Sum := Moved (Total, Leaving, Coming);
         end;
      end loop;
   end Filter_Flat;

   --  Narrow Mask to the samples whose neighbours From .. To before and after the edge differ from P0 and Q0 by at
   --  most 1; Any tells whether one is left.
   procedure Keep_Flat (Old : Block; From, To : Positive; Mask : in out Words; Any : out Boolean)
   with Pre => To <= 7;

   procedure Keep_Flat (Old : Block; From, To : Positive; Mask : in out Words; Any : out Boolean) is
      P0 : constant Eight := Old (7);
      Q0 : constant Eight := Old (8);
   begin
      for K in From .. To loop
         declare
            P : constant Eight := Old (7 - K);
            Q : constant Eight := Old (8 + K);
         begin
            for I in Lane loop
               pragma Loop_Optimize (No_Unroll, Vector);
               Mask (I) := Mask (I)
                 and not (Beyond (Distance (Unsigned_16 (P (I)), Unsigned_16 (P0 (I))), 1)
                          or Beyond (Distance (Unsigned_16 (Q (I)), Unsigned_16 (Q0 (I))), 1));
            end loop;
         end;
      end loop;
      Any := not None (Mask);
   end Keep_Flat;

   procedure Filter
     (Data          : in out Pixel_Array;
      Q0            : Natural;
      Across, Along : Positive;
      Count         : Positive;
      Kind          : Filter_Kind;
      Edge          : Threshold;
      Interior      : Threshold;
      Hev           : Threshold)
   is
      Reach : constant Positive := (if Kind = Flat_16 then 8 else 4);
      B     : Block := [others => [others => 0]];
      Mask  : Words;
      --  The furthest sample from the edge that was changed, counted from 1.
      Changed : Positive := (if Kind = Macroblock then 3 else 2);

      --  Eight samples across the edge from place First of the block on, for an edge between columns.
      procedure Load_Columns (First : Natural) is
         V : Octets := [others => 0];
      begin
         for I in 0 .. Count - 1 loop
            declare
               From : constant Natural := Q0 + I * Along + First - 8;
            begin
               V (I) := As_Word (Data (From .. From + 7));
            end;
         end loop;
         Transpose (V);
         for K in Lane loop
            B (First + K) := As_Eight (V (K));
         end loop;
      end Load_Columns;

      procedure Store_Columns (First : Natural) is
         V : Octets;
      begin
         for K in Lane loop
            V (K) := As_Word (B (First + K));
         end loop;
         Transpose (V);
         for I in 0 .. Count - 1 loop
            declare
               To : constant Natural := Q0 + I * Along + First - 8;
            begin
               Data (To .. To + 7) := As_Eight (V (I));
            end;
         end loop;
      end Store_Columns;
   begin
      if Across = 1 then
         if Reach = 8 then
            Load_Columns (0);
            Load_Columns (8);
         else
            Load_Columns (4);
         end if;
      elsif Count = 8 then
         for K in 8 - Reach .. 7 + Reach loop
            declare
               From : constant Natural := Q0 + K * Across - 8 * Across;
            begin
               B (K) := Data (From .. From + 7);
            end;
         end loop;
      else
         for K in 8 - Reach .. 7 + Reach loop
            declare
               From : constant Natural := Q0 + K * Across - 8 * Across;
            begin
               B (K) (0 .. 3) := Data (From .. From + 3);
            end;
         end loop;
      end if;

      declare
         Old : constant Block := B;
         Any : Boolean;
      begin
         Filter_Near (B, Kind, Edge, Interior, Hev, Mask);
         if None (Mask) then
            return;
         end if;
         if Kind in Flat_8 | Flat_16 then
            Keep_Flat (Old, 1, 3, Mask, Any);
            if Any then
               Filter_Flat (B, Old, 3, 3, Mask);
               Changed := 3;
               if Kind = Flat_16 then
                  Keep_Flat (Old, 4, 7, Mask, Any);
                  if Any then
                     Filter_Flat (B, Old, 7, 4, Mask);
                     Changed := 7;
                  end if;
               end if;
            end if;
         end if;
      end;

      if Across = 1 then
         if Changed > 4 then
            Store_Columns (0);
            Store_Columns (8);
         else
            Store_Columns (4);
         end if;
      else
         for K in 8 - Changed .. 7 + Changed loop
            declare
               To : constant Natural := Q0 + K * Across - 8 * Across;
            begin
               if Count = 8 then
                  Data (To .. To + 7) := B (K);
               else
                  Data (To .. To + 3) := B (K) (0 .. 3);
               end if;
            end;
         end loop;
      end if;
   end Filter;

end Videolib.Internal.Edge_Filters;
