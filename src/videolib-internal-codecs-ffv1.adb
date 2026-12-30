with Ada.Streams;
with Ada.Unchecked_Deallocation;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Internal.Bit_Readers;
with Videolib.Internal.Buffers;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;

package body Videolib.Internal.Codecs.FFV1 is

   use Videolib.Diagnostics;
   use Videolib.Pixel_Formats;
   use type Byte_Offset;
   use type Ada.Streams.Stream_Element;
   use type Videolib.Internal.Buffers.Byte_Array_Access;
   use type Videolib.Internal.Worker_Pools.Pool_Access;

   package Buffers renames Videolib.Internal.Buffers;
   package Bits renames Videolib.Internal.Bit_Readers;

   Output_Alignment : constant := 16;

   --  Bounds on what a configuration may ask for (RFC 9043 sections 4.1.2 and 4.2.13).
   Max_Context_Count : constant := 32_768;
   Max_Symbol_Exponent : constant := 31;
   --  The largest log2 of a chroma subsampling: one sample for 16.
   Max_Chroma_Shift    : constant := 4;

   procedure Free_States is new Ada.Unchecked_Deallocation (State_Array, State_Access);
   procedure Free_VLC is new Ada.Unchecked_Deallocation (VLC_Array, VLC_Access);
   procedure Free_Slices is new Ada.Unchecked_Deallocation (Slice_Context_Array, Slice_Context_Access);
   procedure Free_Samples is new Ada.Unchecked_Deallocation (Sample_Array, Sample_Access);
   procedure Free_Samples is new Ada.Unchecked_Deallocation (Large_Sample_Array, Large_Sample_Access);

   procedure Fail
     (Env    : in out Environment;
      Status : out Status_Code;
      Code   : Diagnostic_Code;
      Detail : String;
      Result : Status_Code := Malformed) is
   begin
      Add (Env.Diagnostics, Code, Detail => "FFV1: " & Detail);
      Status := Result;
   end Fail;

   ---------------------------------------------------------------------------------------------------------------
   --  CRC (section 4.9.3).

   type CRC_Table is array (Unsigned_8) of Unsigned_32;

   function Make_Table return CRC_Table is
      Result : CRC_Table;
   begin
      for B in Unsigned_8 loop
         declare
            V : Unsigned_32 := Shift_Left (Unsigned_32 (B), 24);
         begin
            for I in 1 .. 8 loop
               V := (if (V and 16#8000_0000#) /= 0 then Shift_Left (V, 1) xor 16#04C1_1DB7# else Shift_Left (V, 1));
            end loop;
            Result (B) := V;
         end;
      end loop;
      return Result;
   end Make_Table;

   Table : constant CRC_Table := Make_Table;

   function CRC (Data : Byte_Array) return Unsigned_32 is
      V : Unsigned_32 := 0;
   begin
      for B of Data loop
         V := Shift_Left (V, 8) xor Table (Unsigned_8 (Shift_Right (V, 24)) xor Unsigned_8 (B));
      end loop;
      return V;
   end CRC;

   ---------------------------------------------------------------------------------------------------------------
   --  Range coder (section 3.8.1), in closed mode: bytes beyond Stop read as zero.

   Default_Transition : constant Transition :=
     [0,  0,  0,  0,  0,  0,  0,  0, 20, 21, 22, 23, 24, 25, 26, 27,
      28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 37, 38, 39, 40, 41, 42,
      43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 56, 57,
      58, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73,
      74, 75, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88,
      89, 90, 91, 92, 93, 94, 94, 95, 96, 97, 98, 99, 100, 101, 102, 103,
      104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 114, 115, 116, 117, 118,
      119, 120, 121, 122, 123, 124, 125, 126, 127, 128, 129, 130, 131, 132, 133, 133,
      134, 135, 136, 137, 138, 139, 140, 141, 142, 143, 144, 145, 146, 147, 148, 149,
      150, 151, 152, 152, 153, 154, 155, 156, 157, 158, 159, 160, 161, 162, 163, 164,
      165, 166, 167, 168, 169, 170, 171, 171, 172, 173, 174, 175, 176, 177, 178, 179,
      180, 181, 182, 183, 184, 185, 186, 187, 188, 189, 190, 190, 191, 192, 194, 194,
      195, 196, 197, 198, 199, 200, 201, 202, 202, 204, 205, 206, 207, 208, 209, 209,
      210, 211, 212, 213, 215, 215, 216, 217, 218, 219, 220, 220, 222, 223, 224, 225,
      226, 227, 227, 229, 229, 230, 231, 232, 234, 234, 235, 236, 237, 238, 239, 240,
      241, 242, 243, 244, 245, 246, 247, 248, 248,  0,  0,  0,  0,  0,  0,  0];

   --  zero_state_i = 256 - one_state_(256 - i) (Figure 23); entry 0 has no partner and stays 0.
   function Zero_Of (One : Transition) return Transition is
      Result : Transition := [others => 0];
   begin
      for I in 1 .. 255 loop
         Result (I) := Unsigned_8 ((256 - Natural (One (256 - I))) mod 256);
      end loop;
      return Result;
   end Zero_Of;

   Default_Zero : constant Transition := Zero_Of (Default_Transition);

   type Range_Coder is record
      Data   : Buffers.Byte_Array_Access;
      Next   : Byte_Offset := 1;
      Stop   : Byte_Offset := 0;
      Start  : Byte_Offset := 1;
      Low    : Unsigned_32 := 0;
      Span   : Unsigned_32 := 16#FF00#;
      Ended  : Boolean := False;
      Failed : Boolean := False;
   end record;

   function Next_Byte (C : in out Range_Coder) return Unsigned_32 is
      V : Unsigned_32 := 0;
   begin
      if C.Next <= C.Stop then
         V := Unsigned_32 (C.Data (C.Next));
      end if;
      C.Next := C.Next + 1;
      return V;
   end Next_Byte;

   --  Figure 18, over Data (First .. Last).
   procedure Start (C : out Range_Coder; Data : Buffers.Byte_Array_Access; First, Last : Byte_Offset) is
   begin
      C := (Data => Data, Next => First, Stop => Last, Start => First, others => <>);
      declare
         High : constant Unsigned_32 := Next_Byte (C);
         Low  : constant Unsigned_32 := Next_Byte (C);
      begin
         C.Low := High * 256 + Low;
      end;
      if C.Next > C.Stop + 1 then
         C.Ended := True;
      end if;
      if C.Low >= C.Span then
         C.Low := C.Span;
         C.Ended := True;
      end if;
   end Start;

   --  The bytes the coder has read (j_i of section 3.8.1.1).
   function Consumed (C : Range_Coder) return Byte_Offset is (C.Next - C.Start);

   --  The part of the coder that changes with every bit, kept apart so that it can stay in registers.
   type Interval is record
      Low    : Unsigned_32;
      Span   : Unsigned_32;
      Failed : Boolean;
   end record;

   --  Figure 19, for a Span below 256.
   procedure Refill (C : in out Range_Coder; I : in out Interval)
   with Inline;

   procedure Refill (C : in out Range_Coder; I : in out Interval) is
   begin
      I.Span := I.Span * 256;
      I.Low := I.Low * 256;
      if not C.Ended then
         I.Low := I.Low + Next_Byte (C);
         if C.Next > C.Stop then
            C.Ended := True;
         end if;
      end if;
   end Refill;

   --  Figure 20 with the transition tables One and Zero: the decoded bit. The bits of noisy samples cannot be
   --  predicted, so both outcomes are computed and one is selected without a branch.
   procedure Get_Bit
     (C         : in out Range_Coder;
      I         : in out Interval;
      State     : in out Unsigned_8;
      One, Zero : Transition;
      Bit       : out Unsigned_32)
   with Inline_Always;

   procedure Get_Bit
     (C         : in out Range_Coder;
      I         : in out Interval;
      State     : in out Unsigned_8;
      One, Zero : Transition;
      Bit       : out Unsigned_32)
   is
      Index : constant Natural := Natural (State);
      Off   : constant Unsigned_32 := Shift_Right (I.Span * Unsigned_32 (State), 8);
      Rest  : constant Unsigned_32 := I.Span - Off;
      Mask  : Unsigned_32;
      Next  : constant Unsigned_32 := Unsigned_32 (Zero (Index));
   begin
      Bit := Boolean'Pos (I.Low >= Rest);
      Mask := 0 - Bit;
      I.Low := I.Low - (Rest and Mask);
      I.Span := Rest xor ((Rest xor Off) and Mask);
      State := Unsigned_8 ((Next xor ((Next xor Unsigned_32 (One (Index))) and Mask)) and 255);
      if I.Span < 256 or else I.Low > I.Span then
         if I.Span = 0 or else I.Low > I.Span then
            --  Only damaged data leaves Low beyond the range; the rest of the coder is meaningless. A failed coder
            --  reads zeros.
            I := (Low => 0, Span => 16#FF00#, Failed => True);
            Bit := 0;
         else
            Refill (C, I);
         end if;
      end if;
   end Get_Bit;

   function Get_Rac (C : in out Range_Coder; State : in out Unsigned_8; One, Zero : Transition) return Boolean is
      I   : Interval := (C.Low, C.Span, False);
      Bit : Unsigned_32;
   begin
      if C.Failed then
         return False;
      end if;
      Get_Bit (C, I, State, One, Zero, Bit);
      C.Low := I.Low;
      C.Span := I.Span;
      C.Failed := I.Failed;
      return Bit = 1;
   end Get_Rac;

   --  The states of one context.
   subtype Context_States is State_Array (0 .. Context_Size - 1);

   --  Figure 21: a symbol from the states of one context.
   procedure Read_Symbol
     (C         : in out Range_Coder;
      States    : in out Context_States;
      Signed    : Boolean;
      One, Zero : Transition;
      Value     : out Integer)
   is
      R   : Interval := (C.Low, C.Span, False);
      E   : Natural := 0;
      A   : Long_Long_Integer := 1;
      Bit : Unsigned_32;
   begin
      Value := 0;
      if C.Failed then
         return;
      end if;
      Get_Bit (C, R, States (0), One, Zero, Bit);
      if Bit = 0 and then not R.Failed then
         loop
            Get_Bit (C, R, States (1 + Natural'Min (E, 9)), One, Zero, Bit);
            exit when Bit = 0;
            E := E + 1;
            if E > Max_Symbol_Exponent - 1 then
               R.Failed := True;
               exit;
            end if;
         end loop;
         if not R.Failed then
            for I in reverse 0 .. E - 1 loop
               Get_Bit (C, R, States (22 + Natural'Min (I, 9)), One, Zero, Bit);
               A := A * 2 + Long_Long_Integer (Bit);
            end loop;
            if Signed then
               Get_Bit (C, R, States (11 + Natural'Min (E, 10)), One, Zero, Bit);
               --  -A if the bit is set, without a branch: the sign of noise cannot be predicted either.
               A := A * (1 - 2 * Long_Long_Integer (Bit));
            end if;
            if not R.Failed then
               Value := Integer (A);
            end if;
         end if;
      end if;
      C.Low := R.Low;
      C.Span := R.Span;
      C.Failed := R.Failed;
   end Read_Symbol;

   --  A symbol from the 32 states of States starting at Base.
   function Get_Symbol
     (C      : in out Range_Coder;
      States : in out State_Array;
      Base   : Natural;
      Signed : Boolean;
      One    : Transition;
      Zero   : Transition) return Integer
   is
      Value : Integer;
   begin
      Read_Symbol (C, States (Base .. Base + Context_Size - 1), Signed, One, Zero, Value);
      return Value;
   end Get_Symbol;

   ---------------------------------------------------------------------------------------------------------------
   --  Storage

   procedure Release_Slices (Codec : in out FFV1_Decoder) is
   begin
      if Codec.Slices /= null then
         for S of Codec.Slices.all loop
            for K in Slot loop
               Free_States (S.States (K));
               Free_VLC (S.VLC (K));
            end loop;
            if S.Bytes > 0 then
               Memory_Budget.Release (Codec.Account, S.Bytes);
               S.Bytes := 0;
            end if;
            S.Known := False;
         end loop;
      end if;
   end Release_Slices;

   --  Free the planes and the states of the slices.
   procedure Release_Planes (Codec : in out FFV1_Decoder) is
   begin
      Release_Slices (Codec);
      Free_Slices (Codec.Slices);
      for P of Codec.Planes loop
         Free_Samples (P.Data);
         Free_Samples (P.Large);
         P := (others => <>);
      end loop;
      if Codec.Plane_Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Codec.Plane_Bytes);
      end if;
      Codec.Plane_Bytes := 0;
   end Release_Planes;

   procedure Release_Storage (Codec : in out FFV1_Decoder) is
   begin
      Release_Planes (Codec);
      for I of Codec.Initial loop
         Free_States (I);
      end loop;
      if Codec.Initial_Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Codec.Initial_Bytes);
      end if;
      Codec.Initial_Bytes := 0;
      Codec.Configured := False;
      Codec.Has_Key := False;
   end Release_Storage;

   ---------------------------------------------------------------------------------------------------------------
   --  Parameters (sections 4.1 to 4.3).

   --  The pixel format the samples are delivered in: the one of the same subsampling, or else the next finer one, in
   --  which chroma samples are repeated.
   procedure Choose_Format (Codec : in out FFV1_Decoder) is
      Deep : constant Boolean := Codec.Bits > 8;
      H, V : Natural := 0;
   begin
      Codec.Repeat_H := 0;
      Codec.Repeat_V := 0;
      if Codec.RGB then
         Codec.Format :=
           (if Codec.Extra then (if Deep then GBRA_16 else GBRA_8) else (if Deep then GBR_16 else GBR_8));
         return;
      elsif not Codec.Chroma_Planes then
         Codec.Format :=
           (if Codec.Extra then (if Deep then Gray_Alpha_16 else Gray_Alpha_8) else (if Deep then Gray_16 else Gray_8));
         return;
      elsif not Codec.Extra and then not Deep and then Codec.Log2_H >= 2 and then Codec.Log2_V /= 1 then
         H := 2;
         V := (if Codec.Log2_V >= 2 then 2 else 0);
         Codec.Format := (if V = 2 then YUV410_8 else YUV411_8);
      else
         H := Natural'Min (Codec.Log2_H, 1);
         V := Natural'Min (Codec.Log2_V, 1);
         if Codec.Extra then
            --  No format with alpha has chroma for every column of every other row.
            V := Natural'Min (V, H);
            Codec.Format :=
              (if H = 0 then (if Deep then YUVA444_16 else YUVA444_8)
               elsif V = 0 then (if Deep then YUVA422_16 else YUVA422_8)
               else (if Deep then YUVA420_16 else YUVA420_8));
         else
            Codec.Format := YUV_Format (H, V, Deep);
         end if;
      end if;
      Codec.Repeat_H := Codec.Log2_H - H;
      Codec.Repeat_V := Codec.Log2_V - V;
   end Choose_Format;

   --  Read Parameters with C: those of a configuration record, or with In_Frame those of a key frame.
   procedure Read_Parameters
     (Codec    : in out FFV1_Decoder;
      Env      : in out Environment;
      C        : in out Range_Coder;
      In_Frame : Boolean;
      Status   : out Status_Code)
   is
      Place : constant String := (if In_Frame then "parameters" else "configuration record");
      State : State_Array (0 .. Context_Size - 1) := [others => 128];

      function U return Integer is (Get_Symbol (C, State, 0, False, Default_Transition, Default_Zero));
      function S return Integer is (Get_Symbol (C, State, 0, True, Default_Transition, Default_Zero));
      function B return Boolean is (Get_Rac (C, State (0), Default_Transition, Default_Zero));

      Version, Colorspace, Value : Integer;
   begin
      Status := Ok;
      Version := U;
      if C.Failed then
         Fail (Env, Status, Codec_Bad_Configuration, Place & " unreadable");
         return;
      elsif Version not in 0 | 1 | 3 then
         Fail (Env, Status, Codec_Unsupported_Tool, "version" & Version'Image & " (only versions 0, 1 and 3)",
               Unsupported_Profile);
         return;
      elsif In_Frame /= (Version <= 1) then
         --  Section 4.2.1.
         Fail (Env, Status, Codec_Bad_Configuration,
               "version" & Version'Image & (if In_Frame then " without" else " with") & " a configuration record");
         return;
      end if;
      if Version >= 3 then
         Codec.Micro_Version := Natural'Max (0, U);
      end if;
      if Version >= 3 and then Codec.Micro_Version < 4 then
         Fail (Env, Status, Codec_Unsupported_Tool,
               "micro_version" & Codec.Micro_Version'Image & " is a development variant", Unsupported_Profile);
         return;
      end if;
      Value := U;
      if Value not in 0 .. 2 then
         Fail (Env, Status, Codec_Bad_Configuration, "coder_type" & Value'Image);
         return;
      end if;
      Codec.Coder_Type := Value;
      Codec.One_State := Default_Transition;
      if Codec.Coder_Type = 2 then
         for I in 1 .. 255 loop
            Codec.One_State (I) := Unsigned_8 ((Integer (Default_Transition (I)) + S) mod 256);
         end loop;
      end if;
      Codec.Zero_State := Zero_Of (Codec.One_State);
      Colorspace := U;
      Value := (if Version = 0 then 8 else U);
      Codec.Bits := (if Value = 0 then 8 else Integer'Max (1, Value));
      Codec.Chroma_Planes := B;
      Codec.Log2_H := Natural'Max (0, U);
      Codec.Log2_V := Natural'Max (0, U);
      declare
         Extra : constant Boolean := B;
      begin
         Codec.Extra := Extra;
         if Version >= 3 then
            Codec.Num_H := Natural'Max (0, Integer'Min (U, Env.Bounds.Max_Side)) + 1;
            Codec.Num_V := Natural'Max (0, Integer'Min (U, Env.Bounds.Max_Side)) + 1;
            Value := U;
         else
            Codec.Num_H := 1;
            Codec.Num_V := 1;
            Value := 1;
         end if;
         if C.Failed then
            Fail (Env, Status, Codec_Bad_Configuration, Place & " unreadable");
            return;
         elsif Colorspace not in 0 .. 1 then
            Fail (Env, Status, Codec_Unsupported_Tool, "colorspace_type" & Colorspace'Image, Unsupported_Profile);
            return;
         elsif Value not in 1 .. Max_Table_Sets then
            Fail (Env, Status, Codec_Bad_Configuration, "quant_table_set_count" & Value'Image);
            return;
         elsif Codec.Bits not in 8 .. 16 then
            Fail (Env, Status, Codec_Unsupported_Tool, Codec.Bits'Image & "-bit samples (only 8 to 16 bits)",
                  Unsupported_Profile);
            return;
         end if;
      end;
      Codec.Set_Count := Value;
      Codec.RGB := Colorspace = 1;
      if Codec.RGB then
         if not Codec.Chroma_Planes or else Codec.Log2_H /= 0 or else Codec.Log2_V /= 0 then
            --  Section 4.2.5: these are not part of the specification.
            Fail (Env, Status, Codec_Bad_Configuration, "RGB with chroma subsampling or without chroma planes");
            return;
         end if;
      elsif not Codec.Chroma_Planes then
         --  The shifts describe no plane.
         Codec.Log2_H := 0;
         Codec.Log2_V := 0;
      elsif Codec.Log2_H > Max_Chroma_Shift or else Codec.Log2_V > Max_Chroma_Shift then
         Fail (Env, Status, Codec_Unsupported_Tool,
               "chroma subsampling 1/" & Natural'Image (2 ** Natural'Min (Codec.Log2_H, 8)) & " x 1/"
               & Natural'Image (2 ** Natural'Min (Codec.Log2_V, 8)), Unsupported_Profile);
         return;
      end if;
      Choose_Format (Codec);

      --  Quantization table sets (section 4.1); each set has its own states.
      for I in 0 .. Codec.Set_Count - 1 loop
         declare
            Scale : Natural := 1;
         begin
            for J in 0 .. 4 loop
               declare
                  Table_State : State_Array (0 .. Context_Size - 1) := [others => 128];
                  T : Quant_Table renames Codec.Tables (I) (J);
                  V : Natural := 0;
                  K : Natural := 0;
               begin
                  while K < 128 loop
                     declare
                        Len : constant Integer :=
                          Get_Symbol (C, Table_State, 0, False, Default_Transition, Default_Zero) + 1;
                     begin
                        if C.Failed or else Len < 1 or else Len > 128 - K then
                           Fail (Env, Status, Codec_Bad_Configuration, "quantization table run beyond 128 entries");
                           return;
                        end if;
                        for N in 1 .. Len loop
                           T (K) := Scale * V;
                           K := K + 1;
                        end loop;
                        V := V + 1;
                     end;
                  end loop;
                  for N in 1 .. 127 loop
                     T (256 - N) := -T (N);
                  end loop;
                  T (128) := -T (127);
                  if V > Max_Context_Count or else Scale > 2 * Max_Context_Count / (2 * V - 1) then
                     Fail (Env, Status, Codec_Bad_Configuration, "more than 32768 contexts");
                     return;
                  end if;
                  Scale := Scale * (2 * V - 1);
               end;
            end loop;
            Codec.Contexts (I) := (Scale + 1) / 2;
            if Codec.Contexts (I) > Max_Context_Count then
               Fail (Env, Status, Codec_Bad_Configuration, "more than 32768 contexts");
               return;
            end if;
         end;
      end loop;

      if Version < 3 then
         Codec.EC := False;
         Codec.Intra := False;
         if C.Failed then
            Fail (Env, Status, Codec_Bad_Configuration, Place & " unreadable");
         end if;
         return;
      end if;

      --  Initial states (section 4.2.15), each coded with k as its context.
      declare
         Delta_States : State_Array (0 .. Context_Size * Context_Size - 1) := [others => 128];
      begin
         for I in 0 .. Codec.Set_Count - 1 loop
            if B then
               declare
                  Count : constant Natural := Codec.Contexts (I);
                  Bytes : constant Byte_Count := Byte_Count (Count) * Context_Size;
               begin
                  Memory_Budget.Reserve (Codec.Account, Bytes, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  Codec.Initial_Bytes := Codec.Initial_Bytes + Bytes;
                  Codec.Initial (I) := new State_Array (0 .. Count * Context_Size - 1);
                  for J in 0 .. Count - 1 loop
                     for K in 0 .. Context_Size - 1 loop
                        declare
                           Pred : constant Integer :=
                             (if J = 0 then 128 else Integer (Codec.Initial (I) ((J - 1) * Context_Size + K)));
                           D    : constant Integer :=
                             Get_Symbol (C, Delta_States, K * Context_Size, True, Default_Transition, Default_Zero);
                        begin
                           Codec.Initial (I) (J * Context_Size + K) := Unsigned_8 ((Pred + D) mod 256);
                        end;
                     end loop;
                     Work_Budget.Charge (Env.Work, Context_Size, Status);
                     if Status /= Ok then
                        return;
                     end if;
                  end loop;
               end;
            end if;
         end loop;
      end;
      Value := U;
      if Value not in 0 .. 1 then
         Fail (Env, Status, Codec_Bad_Configuration, "ec" & Value'Image);
         return;
      end if;
      Codec.EC := Value = 1;
      Value := U;
      if Value not in 0 .. 1 then
         Fail (Env, Status, Codec_Bad_Configuration, "intra" & Value'Image);
         return;
      end if;
      Codec.Intra := Value = 1;
      if C.Failed then
         Fail (Env, Status, Codec_Bad_Configuration, Place & " unreadable");
         return;
      end if;
      --  Anything after is reserved_for_future_use and ignored (section 4.3.1).
   end Read_Parameters;

   procedure Read_Configuration
     (Codec  : in out FFV1_Decoder;
      Env    : in out Environment;
      Data   : Buffers.Byte_Array_Access;
      Status : out Status_Code)
   is
      C : Range_Coder;
   begin
      if Data'Length < 5 then
         Fail (Env, Status, Codec_Bad_Configuration, "configuration record shorter than its CRC");
         return;
      elsif CRC (Data.all) /= 0 then
         Fail (Env, Status, Codec_Checksum_Mismatch, "configuration record CRC mismatch", Integrity_Error);
         return;
      end if;
      Start (C, Data, Data'First, Data'Last - 4);
      Read_Parameters (Codec, Env, C, In_Frame => False, Status => Status);
   end Read_Configuration;

   --  Allocate the planes of the frame and the slice raster.
   procedure Prepare_Planes (Codec : in out FFV1_Decoder; Env : in out Environment; Status : out Status_Code) is
      Large  : constant Boolean := Codec.RGB and then Codec.Bits = 16;
      CW     : constant Positive := (Codec.Width + 2 ** Codec.Log2_H - 1) / 2 ** Codec.Log2_H;
      CH     : constant Positive := (Codec.Height + 2 ** Codec.Log2_V - 1) / 2 ** Codec.Log2_V;
      Luma   : constant Byte_Count := Byte_Count (Codec.Width) * Byte_Count (Codec.Height);
      Chroma : constant Byte_Count := Byte_Count (CW) * Byte_Count (CH);
      Raster : constant Natural_64 := Natural_64 (Codec.Num_H) * Natural_64 (Codec.Num_V);
      Bytes  : constant Byte_Count :=
        (if Large then 4 else 2)
        * (Luma * (if Codec.Extra then 2 else 1) + (if Codec.Chroma_Planes then 2 * Chroma else 0))
        + Byte_Count (Raster) * 128;

      procedure Make (P : Plane_Index; W, H : Positive) is
         Count : constant Positive := W * H;
      begin
         if Large then
            Codec.Planes (P) := (null, new Large_Sample_Array'(0 .. Count - 1 => 0), W, H);
         else
            Codec.Planes (P) := (new Sample_Array'(0 .. Count - 1 => 0), null, W, H);
         end if;
      end Make;
   begin
      Release_Planes (Codec);
      if Codec.Num_H > Codec.Width or else Codec.Num_V > Codec.Height then
         Fail (Env, Status, Codec_Bad_Configuration, "more slices than pixels");
         return;
      end if;
      Memory_Budget.Reserve (Codec.Account, Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      Codec.Plane_Bytes := Bytes;
      Make (1, Codec.Width, Codec.Height);
      if Codec.Chroma_Planes then
         Make (2, CW, CH);
         Make (3, CW, CH);
      end if;
      if Codec.Extra then
         Make (4, Codec.Width, Codec.Height);
      end if;
      Codec.Slices := new Slice_Context_Array (0 .. Natural (Raster) - 1);
   exception
      when Storage_Error =>
         Release_Planes (Codec);
         Status := Out_Of_Memory;
   end Prepare_Planes;

   overriding procedure Configure
     (Codec  : in out FFV1_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code) is
   begin
      if Track.Codec /= Videolib.FFV1 then
         Status := Invalid_Argument;
         return;
      end if;
      Release_Storage (Codec);
      Codec.Track := Track;
      Codec.Account := Env.Account;
      Codec.Workers := Env.Pool;
      if not Track.Video.Size_Known or else Track.Video.Coded_Width = 0 or else Track.Video.Coded_Height = 0 then
         Fail (Env, Status, Codec_Bad_Configuration, "the track gives no frame size");
         return;
      elsif Track.Video.Coded_Width > Env.Bounds.Max_Side or else Track.Video.Coded_Height > Env.Bounds.Max_Side
        or else Natural_64 (Track.Video.Coded_Width) * Natural_64 (Track.Video.Coded_Height)
                > Natural_64 (Env.Bounds.Max_Frame_Pixels)
      then
         Fail (Env, Status, Generic_Limit, "frame size beyond Max_Side or Max_Frame_Pixels", Over_Limit);
         return;
      elsif Byte_Count (Track.Codec_Private.Length) > Env.Bounds.Max_Metadata_Field then
         Fail (Env, Status, Codec_Bad_Configuration, "configuration record beyond Max_Metadata_Field", Over_Limit);
         return;
      end if;
      Codec.Width := Track.Video.Coded_Width;
      Codec.Height := Track.Video.Coded_Height;
      Codec.In_Frames := Track.Codec_Private.Is_Empty;
      if Codec.In_Frames then
         --  Versions 0 and 1: every key frame begins with the parameters.
         Codec.Configured := True;
         Status := Ok;
         return;
      end if;
      declare
         Record_Bytes : constant Buffers.Byte_Array_Access :=
           new Byte_Array (1 .. Byte_Offset (Track.Codec_Private.Length));
         procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Buffers.Byte_Array_Access);
         Copy : Buffers.Byte_Array_Access := Record_Bytes;
      begin
         for I in Record_Bytes'Range loop
            Record_Bytes (I) := Track.Codec_Private (Natural (I - 1) + Track.Codec_Private.First_Index);
         end loop;
         Read_Configuration (Codec, Env, Record_Bytes, Status);
         Free (Copy);
      end;
      if Status /= Ok then
         Release_Storage (Codec);
         return;
      end if;
      Prepare_Planes (Codec, Env, Status);
      if Status /= Ok then
         Release_Storage (Codec);
         return;
      end if;
      Codec.Configured := True;
      Codec.Has_Key := False;
      Status := Ok;
   end Configure;

   ---------------------------------------------------------------------------------------------------------------
   --  Slices (sections 4.4 to 4.9).

   type Slice_Span is record
      First : Byte_Offset := 1;
      Last  : Byte_Offset := 0;
   end record;

   type Slice_Spans is array (Positive range <>) of Slice_Span;

   function Median (A, B, C : Integer) return Integer is
     (Integer'Max (Integer'Min (A, B), Integer'Min (Integer'Max (A, B), C)));

   Log2_Run : constant array (0 .. 40) of Natural :=
     [0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 9, 10, 11, 12, 13, 14, 15,
      16, 17, 18, 19, 20, 21, 22, 23, 24];


   type Raster_Flags is array (Natural range <>) of Boolean;

   --  What decoding one slice's content needs, from its header.
   type Slice_Plan is record
      Coder     : Range_Coder;
      Index     : Natural := 0;
      Span      : Slice_Span;
      PX, PY    : Natural := 0;
      PW, PH    : Natural := 0;
      Tables    : Slot_Tables := [others => 0];
      Bit_Start : Byte_Offset := 1;
   end record;

   type Slice_Plans is array (Positive range <>) of Slice_Plan;

   --  How one slice's content ended.
   type Slice_Result is record
      Failed : Boolean := False;
      Code   : Diagnostic_Code := Codec_Bad_Bitstream;
      Status : Status_Code := Ok;
      Length : Natural := 0;
      Detail : String (1 .. 80) := [others => ' '];
   end record;

   type Slice_Results is array (Positive range <>) of Slice_Result;

   --  Floor division by two (the >> 1 of section 3.8.2.4 on signed values).
   function Half (V : Integer) return Integer is ((V - V mod 2) / 2);

   --  sign_extend of section 3.8.2.3.
   function Sign_Extend (V : Integer; Width : Positive) return Integer is
      M : constant Integer := V mod 2 ** Width;
   begin
      return (if M >= 2 ** (Width - 1) then M - 2 ** Width else M);
   end Sign_Extend;

   --  Figure 26; K is bounded by the caller.
   function Get_UR_Golomb (R : in out Bits.Reader; K : Natural; Width : Positive) return Integer is
   begin
      for Prefix in 0 .. 11 loop
         if Bits.Read_Flag (R) then
            return Integer (Bits.Read_Bits (R, K)) + Prefix * 2 ** K;
         end if;
      end loop;
      return Integer (Bits.Read_Bits (R, Width)) + 11;
   end Get_UR_Golomb;

   --  Figure 27.
   function Get_SR_Golomb (R : in out Bits.Reader; K : Natural; Width : Positive) return Integer is
      V : constant Integer := Get_UR_Golomb (R, K, Width);
   begin
      return (if V mod 2 = 1 then -(V / 2) - 1 else V / 2);
   end Get_SR_Golomb;

   --  The largest Golomb parameter a conforming state reaches is far below this; beyond it the reader fails.
   Max_Golomb_K : constant := 20;

   --  get_vlc_symbol of section 3.8.2.4.
   function Get_VLC_Symbol (R : in out Bits.Reader; S : in out VLC_State; Width : Positive) return Integer is
      I   : Integer := S.Count;
      K   : Natural := 0;
      V   : Integer;
      Ret : Integer;
   begin
      while I < S.Error_Sum loop
         K := K + 1;
         I := I + I;
         if K > Max_Golomb_K then
            Bits.Fail (R);
            return 0;
         end if;
      end loop;
      V := Get_SR_Golomb (R, K, Width);
      if 2 * S.Drift < -S.Count then
         V := -1 - V;
      end if;
      Ret := Sign_Extend (V + S.Bias, Width);
      S.Error_Sum := S.Error_Sum + abs V;
      S.Drift := S.Drift + V;
      if S.Count = 128 then
         S.Count := Half (S.Count);
         S.Drift := Half (S.Drift);
         S.Error_Sum := Half (S.Error_Sum);
      end if;
      S.Count := S.Count + 1;
      if S.Drift <= -S.Count then
         S.Bias := Integer'Max (S.Bias - 1, -128);
         S.Drift := Integer'Max (S.Drift + S.Count, -S.Count + 1);
      elsif S.Drift > 0 then
         S.Bias := Integer'Min (S.Bias + 1, 127);
         S.Drift := Integer'Min (S.Drift - S.Count, 0);
      end if;
      return Ret;
   end Get_VLC_Symbol;

   function Last_Slot (Codec : FFV1_Decoder) return Slot is (if Codec.Extra then 2 else 1);

   --  Allocate (or reset) the context state of a slice position for a key frame (sections 3.8.1.3, 3.8.2.5).
   procedure Initialise_Slice
     (Codec  : in out FFV1_Decoder;
      S      : in out Slice_Context;
      Tables : Slot_Tables;
      Width  : Positive;
      Height : Positive;
      Status : out Status_Code)
   is
      Needed : Byte_Count := 0;
      Last   : constant Slot := Last_Slot (Codec);
   begin
      for K in 0 .. Last loop
         Needed := Needed + Byte_Count (Codec.Contexts (Tables (K)))
           * (if Codec.Coder_Type = 0 then 16 else Context_Size);
      end loop;
      for K in Slot loop
         Free_States (S.States (K));
         Free_VLC (S.VLC (K));
      end loop;
      if S.Bytes > 0 then
         Memory_Budget.Release (Codec.Account, S.Bytes);
         S.Bytes := 0;
      end if;
      S.Known := False;
      Memory_Budget.Reserve (Codec.Account, Needed, Status);
      if Status /= Ok then
         return;
      end if;
      S.Bytes := Needed;
      begin
         for K in 0 .. Last loop
            declare
               Count : constant Natural := Codec.Contexts (Tables (K));
            begin
               if Codec.Coder_Type = 0 then
                  S.VLC (K) := new VLC_Array'(0 .. Count - 1 => (others => <>));
               elsif Codec.Initial (Tables (K)) /= null then
                  S.States (K) := new State_Array'(Codec.Initial (Tables (K)).all);
               else
                  S.States (K) := new State_Array'(0 .. Count * Context_Size - 1 => 128);
               end if;
            end;
         end loop;
      exception
         when Storage_Error =>
            Status := Out_Of_Memory;
            return;
      end;
      S.Known := True;
      S.Width := Width;
      S.Height := Height;
      S.Tables := Tables;
      Status := Ok;
   end Initialise_Slice;

   --  Charge the work of a slice of PW x PH: every Line of its content is charged its width plus one work units (the
   --  serial decoder's charge).
   procedure Charge_Content
     (Codec : FFV1_Decoder; Env : in out Environment; PW, PH : Natural; Status : out Status_Code)
   is
      HS    : constant Positive := 2 ** Codec.Log2_H;
      VS    : constant Positive := 2 ** Codec.Log2_V;
      Units : Natural_64 := Natural_64 (PH) * (Natural_64 (PW) + 1) * (if Codec.Extra then 2 else 1);
   begin
      if Codec.Chroma_Planes then
         Units := Units + 2 * Natural_64 ((PH + VS - 1) / VS) * (Natural_64 ((PW + HS - 1) / HS) + 1);
      end if;
      Status := Ok;
      Work_Budget.Charge (Env.Work, Units, Status);
   end Charge_Content;

   --  Read the header of the slice Span whose range coder C is positioned at it (sections 4.5 and 4.6), check
   --  it, prepare its context states and charge the work of its content; Plan then holds what decoding the
   --  content needs (C positioned after the header).
   procedure Read_Slice_Header
     (Codec  : in out FFV1_Decoder;
      Env    : in out Environment;
      C      : in out Range_Coder;
      Span   : Slice_Span;
      Key    : Boolean;
      Seen   : in out Raster_Flags;
      Plan   : out Slice_Plan;
      Status : out Status_Code)
   is
      Header : State_Array (0 .. Context_Size - 1) := [others => 128];

      function U return Integer is (Get_Symbol (C, Header, 0, False, Codec.One_State, Codec.Zero_State));

      SX, SY, SW, SH : Integer;
      Tables         : Slot_Tables := [others => 0];
   begin
      Plan := (others => <>);
      Status := Ok;
      SX := U;
      SY := U;
      SW := U + 1;
      SH := U + 1;
      for K in 0 .. Last_Slot (Codec) loop
         declare
            V : constant Integer := U;
         begin
            if V not in 0 .. Codec.Set_Count - 1 then
               Fail (Env, Status, Codec_Bad_Bitstream, "quant_table_set_index" & V'Image);
               return;
            end if;
            Tables (K) := V;
         end;
      end loop;
      declare
         Picture_Structure : constant Integer := U;
         Sar_Num           : constant Integer := U;
         Sar_Den           : constant Integer := U;
         pragma Unreferenced (Picture_Structure, Sar_Num, Sar_Den);
      begin
         null;
      end;
      if C.Failed then
         Fail (Env, Status, Codec_Bad_Bitstream, "slice header unreadable");
         return;
      elsif SX < 0 or else SY < 0 or else SW > Codec.Num_H - SX or else SH > Codec.Num_V - SY then
         Fail (Env, Status, Codec_Bad_Bitstream, "slice outside the slice raster");
         return;
      elsif Codec.Width * Codec.Height > 101_376 and then SW * SH > Codec.Num_H * Codec.Num_V / 4 then
         Fail (Env, Status, Codec_Bad_Bitstream, "slice larger than a quarter of the raster beyond CIF size");
         return;
      end if;
      for Y in SY .. SY + SH - 1 loop
         for X in SX .. SX + SW - 1 loop
            if Seen (Y * Codec.Num_H + X) then
               Fail (Env, Status, Codec_Bad_Bitstream, "slices overlap");
               return;
            end if;
            Seen (Y * Codec.Num_H + X) := True;
         end loop;
      end loop;

      Plan.Index := SY * Codec.Num_H + SX;
      declare
         PX : constant Natural := SX * Codec.Width / Codec.Num_H;
         PW : constant Natural := (SX + SW) * Codec.Width / Codec.Num_H - PX;
         PY : constant Natural := SY * Codec.Height / Codec.Num_V;
         PH : constant Natural := (SY + SH) * Codec.Height / Codec.Num_V - PY;
         HS : constant Positive := 2 ** Codec.Log2_H;
         VS : constant Positive := 2 ** Codec.Log2_V;
      begin
         if PW = 0 or else PH = 0 then
            Fail (Env, Status, Codec_Bad_Bitstream, "empty slice");
            return;
         elsif Codec.Chroma_Planes and then not Codec.RGB
           and then (PX / HS + (PW + HS - 1) / HS > Codec.Planes (2).Width
                     or else PY / VS + (PH + VS - 1) / VS > Codec.Planes (2).Height)
         then
            Fail (Env, Status, Codec_Bad_Bitstream, "slice chroma beyond the chroma plane");
            return;
         end if;
         if Key then
            Initialise_Slice (Codec, Codec.Slices (Plan.Index), Tables, SW, SH, Status);
            if Status /= Ok then
               return;
            end if;
         elsif not Codec.Slices (Plan.Index).Known or else Codec.Slices (Plan.Index).Width /= SW
           or else Codec.Slices (Plan.Index).Height /= SH or else Codec.Slices (Plan.Index).Tables /= Tables
         then
            Fail (Env, Status, Codec_Bad_Bitstream, "a non-key slice differs from the slice before it");
            return;
         end if;

         if Codec.Coder_Type = 0 then
            --  The range-coded header ends in sentinel mode (section 3.8.1.1.1).
            declare
               Sentinel : Unsigned_8 := 129;
               Ignored  : constant Boolean := Get_Rac (C, Sentinel, Codec.One_State, Codec.Zero_State);
               pragma Unreferenced (Ignored);
               At_Byte  : constant Byte_Offset := C.Start + Consumed (C) - 1;
            begin
               if C.Failed or else At_Byte > Span.Last + 1 then
                  Fail (Env, Status, Codec_Bad_Bitstream, "slice header beyond the slice");
                  return;
               end if;
               Plan.Bit_Start := At_Byte;
            end;
         end if;

         Plan.Span := Span;
         Plan.PX := PX;
         Plan.PY := PY;
         Plan.PW := PW;
         Plan.PH := PH;
         Plan.Tables := Tables;
         Plan.Coder := C;
         Charge_Content (Codec, Env, PW, PH, Status);
      end;
   end Read_Slice_Header;

   --  Sections 4.7 and 4.8 round a slice's chroma position down and its chroma size up, each for itself. A last
   --  slice that starts between two chroma samples may so end one short of the chroma plane: no slice codes the
   --  plane's last column or row. Such a column or row repeats the one before it.
   procedure Complete_Chroma (Codec : in out FFV1_Decoder; Plan : Slice_Plan) is
      HS   : constant Positive := 2 ** Codec.Log2_H;
      VS   : constant Positive := 2 ** Codec.Log2_V;
      Wide : constant Positive := Codec.Planes (2).Width;
      High : constant Positive := Codec.Planes (2).Height;
      --  The first column and row after the slice.
      X    : constant Positive := Plan.PX / HS + (Plan.PW + HS - 1) / HS;
      Y    : constant Positive := Plan.PY / VS + (Plan.PH + VS - 1) / VS;
      Side : constant Boolean := Plan.PX + Plan.PW = Codec.Width and then X < Wide;
      Foot : constant Boolean := Plan.PY + Plan.PH = Codec.Height and then Y < High;
   begin
      for P in Plane_Index range 2 .. 3 loop
         declare
            Data : Sample_Array renames Codec.Planes (P).Data.all;
         begin
            if Side then
               for Row in Plan.PY / VS .. Y - 1 loop
                  Data (Row * Wide + X) := Data (Row * Wide + X - 1);
               end loop;
            end if;
            if Foot then
               for Col in Plan.PX / HS .. (if Side then X else X - 1) loop
                  Data (Y * Wide + Col) := Data ((Y - 1) * Wide + Col);
               end loop;
            end if;
         end;
      end loop;
   end Complete_Chroma;

   --  Prepare the only slice of a frame of version 0 or 1, which has no header: it follows the key frame flag and the
   --  parameters.
   procedure Plan_Whole_Frame
     (Codec  : in out FFV1_Decoder;
      Env    : in out Environment;
      C      : Range_Coder;
      Span   : Slice_Span;
      Key    : Boolean;
      Plan   : out Slice_Plan;
      Status : out Status_Code) is
   begin
      Plan := (others => <>);
      Status := Ok;
      if Key then
         Initialise_Slice (Codec, Codec.Slices (0), [others => 0], 1, 1, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      if Codec.Coder_Type = 0 then
         --  The Golomb-Rice codes begin at the last byte the range coder has read.
         Plan.Bit_Start := C.Start + Consumed (C) - 1;
         if C.Failed or else Plan.Bit_Start > Span.Last + 1 then
            Fail (Env, Status, Codec_Bad_Bitstream, "parameters beyond the frame");
            return;
         end if;
      end if;
      Plan.Span := Span;
      Plan.PW := Codec.Width;
      Plan.PH := Codec.Height;
      Plan.Coder := C;
      Charge_Content (Codec, Env, Codec.Width, Codec.Height, Status);
   end Plan_Whole_Frame;

   --  Decode the content of the slice Plan (sections 4.7 and 4.8). It writes only the slice's area of the
   --  planes and its own context states, and records a failure in Result instead of reporting it.
   procedure Decode_Slice_Content
     (Codec  : in out FFV1_Decoder;
      Data   : Buffers.Byte_Array_Access;
      Plan   : in out Slice_Plan;
      Result : out Slice_Result)
   is
      C          : Range_Coder renames Plan.Coder;
      Width_Bits : constant Positive := (if Codec.RGB then Codec.Bits + 1 else Codec.Bits);
      Golomb     : constant Boolean := Codec.Coder_Type = 0;
      R          : Bits.Reader (Data);
      Status     : Status_Code := Ok;

      procedure Fail (Code : Diagnostic_Code; Detail : String; Code_Status : Status_Code := Malformed) is
         Length : constant Natural := Natural'Min (Detail'Length, Result.Detail'Length);
      begin
         Result.Failed := True;
         Result.Code := Code;
         Result.Status := Code_Status;
         Result.Length := Length;
         Result.Detail (1 .. Length) := Detail (Detail'First .. Detail'First + Length - 1);
         Status := Code_Status;
      end Fail;
   begin
      Result := (others => <>);
      if Golomb then
         Bits.Restrict (R, Plan.Bit_Start, Plan.Span.Last);
      end if;
      declare
         S  : Slice_Context renames Codec.Slices (Plan.Index);
         PX : constant Natural := Plan.PX;
         PW : constant Natural := Plan.PW;
         PY : constant Natural := Plan.PY;
         PH : constant Natural := Plan.PH;
         HS : constant Positive := 2 ** Codec.Log2_H;
         VS : constant Positive := 2 ** Codec.Log2_V;
         Run_Index : Natural := 0;
         --  Whether 16-bit samples are predicted as if they were signed (section 3.3.1).
         Signed    : constant Boolean := not Codec.RGB and then Codec.Bits = 16 and then not Golomb;

         --  One Line (section 4.8) of a plane with samples Data, rows of Row_Size, in the slice region (OX, OY, W).
         generic
            type Element is mod <>;
            type Elements is array (Natural range <>) of Element;
         procedure Decode_Any_Line
           (Data : in out Elements; Row_Size : Natural; K : Slot; OX, OY, W : Natural; Y : Natural);

         procedure Decode_Any_Line
           (Data : in out Elements; Row_Size : Natural; K : Slot; OX, OY, W : Natural; Y : Natural)
         is
            Q         : Quant_Set renames Codec.Tables (S.Tables (K));
            Limit     : constant Natural := Codec.Contexts (S.Tables (K));
            --  Samples are taken modulo 2 ** Width_Bits.
            Low_Bits  : constant Unsigned_32 := 2 ** Width_Bits - 1;
            Run_Mode  : Natural := 0;
            Run_Count : Integer := 0;

            --  Places of the line's first sample in this line and the two above it (used only where they exist).
            Here    : constant Natural := (OY + Y) * Row_Size + OX;
            Above   : constant Natural := (if Y >= 1 then Here - Row_Size else Here);
            Above_2 : constant Natural := (if Y >= 2 then Above - Row_Size else Here);

            --  The sample X of the line above, and of the one above that, with the border of section 3.1: lines
            --  above the slice are 0, and the last sample is repeated on the right.
            function Top (X : Natural) return Integer is
              (if Y = 0 then 0 else Integer (Data (Above + Natural'Min (X, W - 1))));
            function Top_2 (X : Natural) return Integer is
              (if Y < 2 then 0 else Integer (Data (Above_2 + X)));

            --  The neighbourhood of section 3.2 slides along the line: at X + 1 the left samples are the sample just
            --  decoded and the old L_1, the top-left and top samples are the old top and top-right samples, so only
            --  the new top-right and top-top samples are read. The border on the left is the first sample of the
            --  line above, and 0 beyond it.
            L_1 : Integer := Top (0);
            L_2 : Integer := 0;
            TL  : Integer := Top_2 (0);
            T_1 : Integer := Top (0);
            TR  : Integer := Top (1);
            T_2 : Integer := Top_2 (0);
            --  The sample decoded last.
            Last : Element := 0;

            --  A 16-bit sample taken as signed.
            function Turned (V : Integer) return Integer is (if V >= 32_768 then V - 65_536 else V);
         begin
            for X in 0 .. W - 1 loop
               if X > 0 then
                  L_2 := L_1;
                  L_1 := Integer (Last);
                  TL := T_1;
                  T_1 := TR;
                  TR := Top (X + 1);
                  T_2 := Top_2 (X);
               end if;
               declare
                  Ctx  : Integer := Q (0) ((L_1 - TL) mod 256) + Q (1) ((TL - T_1) mod 256)
                    + Q (2) ((T_1 - TR) mod 256) + Q (3) ((L_2 - L_1) mod 256) + Q (4) ((T_2 - T_1) mod 256);
                  Neg  : constant Boolean := Ctx < 0;
                  Diff : Integer := 0;
               begin
                  Ctx := abs Ctx;
                  if Ctx >= Limit then
                     Fail (Codec_Bad_Bitstream, "context beyond the context count");
                     return;
                  end if;
                  if not Golomb then
                     Diff := Get_Symbol (C, S.States (K).all, Ctx * Context_Size, True, Codec.One_State,
                                         Codec.Zero_State);
                  else
                     --  Run mode (sections 3.8.2.2 and 3.8.2.4.1).
                     if Ctx = 0 and then Run_Mode = 0 then
                        Run_Mode := 1;
                     end if;
                     if Run_Mode /= 0 then
                        if Run_Count = 0 and then Run_Mode = 1 then
                           if Bits.Read_Flag (R) then
                              Run_Count := 2 ** Log2_Run (Run_Index);
                              if X + Run_Count <= W and then Run_Index < Log2_Run'Last then
                                 Run_Index := Run_Index + 1;
                              end if;
                           else
                              Run_Count := (if Log2_Run (Run_Index) > 0
                                            then Integer (Bits.Read_Bits (R, Log2_Run (Run_Index))) else 0);
                              if Run_Index > 0 then
                                 Run_Index := Run_Index - 1;
                              end if;
                              Run_Mode := 2;
                           end if;
                        end if;
                        Run_Count := Run_Count - 1;
                        if Run_Count < 0 then
                           Run_Mode := 0;
                           Run_Count := 0;
                           Diff := Get_VLC_Symbol (R, S.VLC (K) (Ctx), Width_Bits);
                           if Diff >= 0 then
                              Diff := Diff + 1;
                           end if;
                        else
                           Diff := 0;
                        end if;
                     else
                        Diff := Get_VLC_Symbol (R, S.VLC (K) (Ctx), Width_Bits);
                     end if;
                  end if;
                  if Neg then
                     Diff := -Diff;
                  end if;
                  declare
                     Guess : constant Integer :=
                       (if Signed
                        then Median (Turned (L_1), Turned (T_1), Turned (L_1) + Turned (T_1) - Turned (TL))
                        else Median (L_1, T_1, L_1 + T_1 - TL));
                  begin
                     Last := Element ((Unsigned_32'Mod (Guess) + Unsigned_32'Mod (Diff)) and Low_Bits);
                  end;
                  Data (Here + X) := Last;
               end;
            end loop;
         end Decode_Any_Line;

         procedure Decode_Line_16 is new Decode_Any_Line (Unsigned_16, Sample_Array);
         procedure Decode_Line_32 is new Decode_Any_Line (Unsigned_32, Large_Sample_Array);

         procedure Decode_Line (P : Plane_Index; K : Slot; OX, OY, W : Natural; Y : Natural) is
            Store : Plane_Store renames Codec.Planes (P);
         begin
            if Store.Large = null then
               Decode_Line_16 (Store.Data.all, Store.Width, K, OX, OY, W, Y);
            else
               Decode_Line_32 (Store.Large.all, Store.Width, K, OX, OY, W, Y);
            end if;
         end Decode_Line;

         procedure Decode_Plane (P : Plane_Index; K : Slot; OX, OY, W, H : Natural) is
         begin
            Run_Index := 0;
            for Y in 0 .. H - 1 loop
               Decode_Line (P, K, OX, OY, W, Y);
               exit when Status /= Ok;
            end loop;
         end Decode_Plane;
      begin
         if not Codec.RGB then
            Decode_Plane (1, 0, PX, PY, PW, PH);
            if Codec.Chroma_Planes and then Status = Ok then
               --  Section 4.8.1 gives the chroma size of a slice but not its position: it starts at the
               --  chroma sample of the slice's first pixel, so a slice that starts between two chroma
               --  samples codes the shared column (or row) that its neighbour codes too.
               declare
                  CX : constant Natural := PX / HS;
                  CY : constant Natural := PY / VS;
                  CW : constant Natural := (PW + HS - 1) / HS;
                  CH : constant Natural := (PH + VS - 1) / VS;
               begin
                  Decode_Plane (2, 1, CX, CY, CW, CH);
                  if Status = Ok then
                     Decode_Plane (3, 1, CX, CY, CW, CH);
                  end if;
               end;
            end if;
            if Codec.Extra and then Status = Ok then
               Decode_Plane (4, 2, PX, PY, PW, PH);
            end if;
         else
            --  JPEG 2000 RCT: Lines interleaved by row, then plane (section 4.7).
            Run_Index := 0;
            for Y in 0 .. PH - 1 loop
               for P in 1 .. (if Codec.Extra then Plane_Index'(4) else 3) loop
                  Decode_Line (P, Slot (P / 2), PX, PY, PW, Y);
                  exit when Status /= Ok;
               end loop;
               exit when Status /= Ok;
            end loop;
         end if;
         if Status /= Ok then
            return;
         end if;

         if C.Failed or else R.Failed then
            Fail (Codec_Bad_Bitstream, "slice content beyond the slice");
         elsif Golomb and then not Codec.In_Frames then
            --  Padding to a byte boundary is zero, and the content ends at the footer (section 4.5).
            while not Bits.Byte_Aligned (R) loop
               if Bits.Read_Flag (R) then
                  Fail (Codec_Bad_Bitstream, "nonzero slice padding");
                  return;
               end if;
            end loop;
            if Bits.Bits_Left (R) /= 0 then
               Fail (Codec_Bad_Bitstream, "bytes between the slice content and its footer");
            end if;
         end if;
      end;
   end Decode_Slice_Content;


   --  Decode a frame of version 0 or 1.
   procedure Decode_Old_Frame
     (Codec  : in out FFV1_Decoder;
      Env    : in out Environment;
      Data   : Buffers.Byte_Array_Access;
      First  : Byte_Offset;
      Last   : Byte_Offset;
      Key    : out Boolean;
      Status : out Status_Code)
   is
      C         : Range_Coder;
      Key_State : Unsigned_8 := 128;
      Plan      : Slice_Plan;
      Result    : Slice_Result;
   begin
      Start (C, Data, First, Last);
      Key := Get_Rac (C, Key_State, Default_Transition, Default_Zero);
      if C.Failed then
         Fail (Env, Status, Codec_Bad_Bitstream, "keyframe flag unreadable");
         return;
      elsif Key then
         declare
            type Shape is record
               Extra, RGB, Chroma : Boolean;
               Bits, H, V         : Natural;
            end record;
            function Current return Shape is
              (Codec.Extra, Codec.RGB, Codec.Chroma_Planes, Codec.Bits, Codec.Log2_H, Codec.Log2_V);
            Before : constant Shape := Current;
         begin
            Read_Parameters (Codec, Env, C, In_Frame => True, Status => Status);
            if Status = Ok and then (Codec.Slices = null or else Before /= Current) then
               Prepare_Planes (Codec, Env, Status);
            end if;
            if Status /= Ok then
               --  What was read of the parameters doesn't describe the planes.
               Release_Planes (Codec);
               return;
            end if;
         end;
      elsif not Codec.Has_Key then
         Fail (Env, Status, Codec_Missing_Reference, "a non-key frame without the key frame before it");
         return;
      end if;
      Plan_Whole_Frame (Codec, Env, C, (First, Last), Key, Plan, Status);
      if Status = Ok then
         Decode_Slice_Content (Codec, Data, Plan, Result);
         if Result.Failed then
            Fail (Env, Status, Result.Code, Result.Detail (1 .. Result.Length), Result.Status);
         end if;
      end if;
   end Decode_Old_Frame;

   --  Locate the slices of a Frame from their footers and decode them (sections 4.4 and 4.9).
   procedure Decode_Frame
     (Codec  : in out FFV1_Decoder;
      Env    : in out Environment;
      Data   : Buffers.Byte_Array_Access;
      First  : Byte_Offset;
      Last   : Byte_Offset;
      Key    : out Boolean;
      Status : out Status_Code)
   is
      Raster : constant Positive := Codec.Num_H * Codec.Num_V;
      Footer : constant Byte_Offset := (if Codec.EC then 8 else 3);
      Spans  : Slice_Spans (1 .. Raster);
      Count  : Natural := 0;
      Pos    : Byte_Offset := Last + 1;
      Seen   : Raster_Flags (0 .. Raster - 1) := [others => False];
      C      : Range_Coder;
   begin
      Key := False;
      Status := Ok;
      while Pos > First loop
         if Pos - First < Footer then
            Fail (Env, Status, Codec_Bad_Bitstream, "slice footer before the frame start");
            return;
         end if;
         declare
            F    : constant Byte_Offset := Pos - Footer;
            Size : constant Byte_Offset :=
              Byte_Offset (Data (F)) * 65_536 + Byte_Offset (Data (F + 1)) * 256 + Byte_Offset (Data (F + 2));
         begin
            if Size > F - First then
               Fail (Env, Status, Codec_Bad_Bitstream, "slice_size beyond the frame start");
               return;
            elsif Count = Raster then
               Fail (Env, Status, Codec_Bad_Bitstream, "more slices than the slice raster holds");
               return;
            end if;
            if Codec.EC then
               if Data (F + 3) /= 0 then
                  Fail (Env, Status, Codec_Bad_Bitstream,
                        "slice error_status" & Ada.Streams.Stream_Element'Image (Data (F + 3)));
                  return;
               elsif CRC (Data (F - Size .. Pos - 1)) /= 0 then
                  Fail (Env, Status, Codec_Checksum_Mismatch, "slice CRC mismatch", Integrity_Error);
                  return;
               end if;
            end if;
            Count := Count + 1;
            Spans (Count) := (First => F - Size, Last => F - 1);
            Pos := F - Size;
         end;
      end loop;
      if Count = 0 then
         Fail (Env, Status, Codec_Bad_Bitstream, "a frame without slices");
         return;
      end if;

      Start (C, Data, First, Spans (Count).Last);
      declare
         Key_State : Unsigned_8 := 128;
      begin
         Key := Get_Rac (C, Key_State, Codec.One_State, Codec.Zero_State);
      end;
      if C.Failed then
         Fail (Env, Status, Codec_Bad_Bitstream, "keyframe flag unreadable");
         return;
      elsif not Key and then Codec.Intra then
         Fail (Env, Status, Codec_Bad_Bitstream, "a non-key frame in an intra-only stream");
         return;
      elsif not Key and then not Codec.Has_Key then
         Fail (Env, Status, Codec_Missing_Reference, "a non-key frame without the key frame before it");
         return;
      end if;
      if Key then
         Release_Slices (Codec);
      end if;
      --  The headers, in coded order (the spans were found from the end). Slice J's header is read only once
      --  the slices before it were planned; a header that fails ends the frame there.
      declare
         Plans   : Slice_Plans (1 .. Count);
         Results : Slice_Results (1 .. Count);
         Planned : Natural := 0;
         Failure : Status_Code := Ok;
         Disjoint : Boolean := True;
      begin
         for J in 1 .. Count loop
            declare
               I : constant Positive := Count - J + 1;
            begin
               if J /= 1 then
                  Start (C, Data, Spans (I).First, Spans (I).Last);
               end if;
               Read_Slice_Header (Codec, Env, C, Spans (I), Key, Seen, Plans (J), Failure);
               exit when Failure /= Ok;
               Planned := J;
               --  A slice that starts between two chroma samples codes a chroma column or row its neighbour
               --  codes too; such slices are decoded in order, as the later one's samples are kept.
               if Codec.Chroma_Planes and then not Codec.RGB
                 and then (Plans (J).PX mod 2 ** Codec.Log2_H /= 0 or else Plans (J).PY mod 2 ** Codec.Log2_V /= 0)
               then
                  Disjoint := False;
               end if;
            end;
         end loop;
         --  The contents: in coded order on the serial path, or at once when every slice writes its own samples
         --  only (slices never overlap, each has its own states and predicts from its own area).
         if Codec.Workers = null or else Planned < 2 or else not Disjoint then
            for J in 1 .. Planned loop
               Decode_Slice_Content (Codec, Data, Plans (J), Results (J));
               exit when Results (J).Failed;
            end loop;
         else
            declare
               type Slice_Job is new Worker_Pools.Job with null record;

               overriding procedure Run (Item : in out Slice_Job; Part : Natural);

               overriding procedure Run (Item : in out Slice_Job; Part : Natural) is
                  pragma Unreferenced (Item);
               begin
                  Decode_Slice_Content (Codec, Data, Plans (Part + 1), Results (Part + 1));
               end Run;

               Job : aliased Slice_Job;
            begin
               Worker_Pools.Execute (Codec.Workers.all, Job, Planned);
            end;
         end if;
         --  The first failing slice in coded order, else the failing header, else the coverage.
         for J in 1 .. Planned loop
            if Results (J).Failed then
               Fail (Env, Status, Results (J).Code, Results (J).Detail (1 .. Results (J).Length), Results (J).Status);
               return;
            end if;
         end loop;
         if Failure /= Ok then
            Status := Failure;
            return;
         end if;
         if Codec.Chroma_Planes and then not Codec.RGB and then not Disjoint then
            for Plan of Plans loop
               Complete_Chroma (Codec, Plan);
            end loop;
         end if;
      end;
      if (for some S of Seen => not S) then
         Fail (Env, Status, Codec_Bad_Bitstream, "slices do not cover the slice raster");
      end if;
   end Decode_Frame;

   overriding procedure Decode
     (Codec  : in out FFV1_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Payload     : Buffers.Shared_Buffer;
      First, Last : Byte_Offset;
      P_Info      : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Item);
      Key         : Boolean;
   begin
      if not Codec.Configured then
         Status := Invalid_State;
         return;
      end if;
      Packet_Bridge.Storage_Of (Item, Payload, First, Last);
      if Buffers.Is_Null (Payload) or else Last < First then
         Fail (Env, Status, Codec_Bad_Bitstream, "empty frame");
         return;
      end if;
      if Codec.In_Frames then
         Decode_Old_Frame (Codec, Env, Payload.Data, First, Last, Key, Status);
      else
         Decode_Frame (Codec, Env, Payload.Data, First, Last, Key, Status);
      end if;
      if Status /= Ok then
         --  The context states may be partly updated: decoding resumes at the next key frame.
         Codec.Has_Key := False;
         return;
      end if;
      Codec.Has_Key := True;

      declare
         Output  : Frame_Layout;
         Storage : Buffers.Shared_Buffer;
      begin
         Compute_Layout (Codec.Format, Codec.Width, Codec.Height, Codec.Bits, Output_Alignment, Output, Status);
         if Status /= Ok then
            return;
         end if;
         Buffers.Allocate (Storage, Env.Account, Output.Total_Bytes, Status);
         if Status /= Ok then
            return;
         end if;
         declare
            Target : Byte_Array renames Storage.Data.all;

            Deep    : constant Boolean := Codec.Bits > 8;
            Highest : constant Unsigned_32 := 2 ** Codec.Bits - 1;

            procedure Put (P : Plane_Number; Row, Col : Natural; V : Integer) is
               O    : constant Plane_Layout := Output.Planes (P);
               To   : constant Byte_Offset :=
                 1 + Byte_Offset (O.Offset + Byte_Count (Row) * O.Stride + Byte_Count (Col * O.Element_Bytes));
               Code : constant Unsigned_32 := Unsigned_32'Mod (V) and Highest;
            begin
               Target (To) := Ada.Streams.Stream_Element (Code and 255);
               if Deep then
                  Target (To + 1) := Ada.Streams.Stream_Element (Shift_Right (Code, 8));
               end if;
            end Put;

            --  Copy a plane whose samples are those of the frame.
            procedure Copy (From : Plane_Index; P : Plane_Number) is
               Source : Plane_Store renames Codec.Planes (From);
               O      : constant Plane_Layout := Output.Planes (P);
               Across : constant Natural := (if Is_Chroma (Codec.Format, P) then Codec.Repeat_H else 0);
               Down   : constant Natural := (if Is_Chroma (Codec.Format, P) then Codec.Repeat_V else 0);
            begin
               for Row in 0 .. O.Height - 1 loop
                  declare
                     To : constant Byte_Offset := 1 + Byte_Offset (O.Offset + Byte_Count (Row) * O.Stride);
                     At_Row : constant Natural := Row / 2 ** Down * Source.Width;
                  begin
                     if Deep then
                        for Col in 0 .. O.Width - 1 loop
                           declare
                              V : constant Unsigned_16 := Source.Data (At_Row + Col / 2 ** Across);
                           begin
                              Target (To + 2 * Byte_Offset (Col)) := Ada.Streams.Stream_Element (V and 255);
                              Target (To + 2 * Byte_Offset (Col) + 1) :=
                                Ada.Streams.Stream_Element (Shift_Right (V, 8));
                           end;
                        end loop;
                     elsif Across = 0 then
                        for Col in 0 .. O.Width - 1 loop
                           Target (To + Byte_Offset (Col)) :=
                             Ada.Streams.Stream_Element (Source.Data (At_Row + Col) and 255);
                        end loop;
                     else
                        for Col in 0 .. O.Width - 1 loop
                           Target (To + Byte_Offset (Col)) :=
                             Ada.Streams.Stream_Element (Source.Data (At_Row + Col / 2 ** Across) and 255);
                        end loop;
                     end if;
                  end;
               end loop;
            end Copy;

            --  The coded value I of a plane.
            function Coded (P : Plane_Index; I : Natural) return Integer is
              (if Codec.Planes (P).Large = null then Integer (Codec.Planes (P).Data (I))
               else Integer (Codec.Planes (P).Large (I)));

            --  Figure 9: with 9 to 15 bits and no alpha, green and blue have changed places.
            Changed : constant Boolean := Codec.Bits in 9 .. 15 and then not Codec.Extra;
         begin
            if Codec.RGB then
               --  Figure 7, with Cb and Cr offset by 1 << bits_per_raw_sample (section 3.7.2).
               for Row in 0 .. Codec.Height - 1 loop
                  for Col in 0 .. Codec.Width - 1 loop
                     declare
                        At_I : constant Natural := Row * Codec.Width + Col;
                        Cb   : constant Integer := Coded (2, At_I) - 2 ** Codec.Bits;
                        Cr   : constant Integer := Coded (3, At_I) - 2 ** Codec.Bits;
                        Base : constant Integer := Coded (1, At_I) - Half (Half (Cb + Cr));
                     begin
                        Put (1, Row, Col, (if Changed then Cb + Base else Base));
                        Put (2, Row, Col, (if Changed then Base else Cb + Base));
                        Put (3, Row, Col, Cr + Base);
                        if Codec.Extra then
                           Put (4, Row, Col, Coded (4, At_I));
                        end if;
                     end;
                  end loop;
               end loop;
            else
               Copy (1, 1);
               if Codec.Chroma_Planes then
                  Copy (2, 2);
                  Copy (3, 3);
               end if;
               if Codec.Extra then
                  Copy (4, Plane_Count (Codec.Format));
               end if;
            end if;
         end;
         declare
            Info : Videolib.Frames.Frame_Info;
            V    : Videolib.Tracks.Video_Description renames Codec.Track.Video;
         begin
            Info.Layout := Output;
            Info.Visible_Width := Codec.Width;
            Info.Visible_Height := Codec.Height;
            Info.Aspect_Known := V.Aspect_Known;
            Info.Sample_Aspect := V.Sample_Aspect;
            Info.Display := V.Display;
            --  FFV1 carries no colour description: the container's applies.
            Info.Colour := V.Colour;
            Info.PTS := (if P_Info.PTS.Known then P_Info.PTS else P_Info.DTS);
            Info.Duration := P_Info.Duration;
            Info.Time_Base := P_Info.Time_Base;
            Info.Keyframe := Key;
            Sink.Emit (Frame_Bridge.Make (Info, Storage));
         end;
      end;
      Status := Ok;
   end Decode;

   overriding procedure Flush
     (Codec  : in out FFV1_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      pragma Unreferenced (Codec, Env, Sink);
   begin
      --  Every frame is output by Decode: nothing is held back.
      Status := End_Of_Stream;
   end Flush;

   overriding procedure Reset (Codec : in out FFV1_Decoder; Env : in out Environment) is
      pragma Unreferenced (Env);
   begin
      Codec.Has_Key := False;
   end Reset;

   overriding procedure Close (Codec : in out FFV1_Decoder) is
   begin
      Release_Storage (Codec);
   end Close;

end Videolib.Internal.Codecs.FFV1;
