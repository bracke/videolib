with Ada.Unchecked_Conversion;
with System;

package body Videolib.Internal.Row_Kernels is

   use type Byte_Offset;

   --  Loops of at most 16 steps are unrolled before the compiler looks for vectors; these are longer.
   Block : constant := 64;

   subtype Samples is Byte_Array (0 .. Block - 1);
   subtype Words is Word_Array (0 .. Block - 1);
   subtype Pairs is Byte_Array (0 .. 2 * Block - 1);
   subtype Quadruples is Byte_Array (0 .. 4 * Block - 1);

   --  Several bytes are put together in one lane of a vector and stored at once: byte I of a lane in memory is
   --  shifted by I bytes on a little-endian machine, and from the other end on a big-endian one.
   type Lanes is array (Byte_Offset range 0 .. Block - 1) of Unsigned_32;

   function As_Bytes is new Ada.Unchecked_Conversion (Lanes, Quadruples);
   function As_Bytes is new Ada.Unchecked_Conversion (Words, Pairs);

   use type System.Bit_Order;
   Little : constant Boolean := System.Default_Bit_Order = System.Low_Order_First;

   function Blend_Block (A, B : Samples; WA, WB : Unsigned_16) return Words
     with Inline_Always;

   function Blend_Block (A, B : Samples; WA, WB : Unsigned_16) return Words is
   begin
      return Sum : Words do
         for I in Words'Range loop
            Sum (I) := Unsigned_16 (A (I)) * WA + Unsigned_16 (B (I)) * WB;
         end loop;
      end return;
   end Blend_Block;

   procedure Blend (A, B : Byte_Array; WA, WB : Unsigned_16; Sum : out Word_Array) is
      Done : Byte_Offset := 0;
   begin
      while A'Length - Done >= Block loop
         Sum (Sum'First + Done .. Sum'First + Done + Block - 1) :=
           Blend_Block (A (A'First + Done .. A'First + Done + Block - 1),
                        B (B'First + Done .. B'First + Done + Block - 1), WA, WB);
         Done := Done + Block;
      end loop;
      for I in Done .. A'Length - 1 loop
         Sum (Sum'First + I) := Unsigned_16 (A (A'First + I)) * WA + Unsigned_16 (B (B'First + I)) * WB;
      end loop;
   end Blend;

   --  A sum of weights 16 divided by 16: at most 255.
   function Settled (Sum : Unsigned_16) return Byte is (Byte (Shift_Right (Sum + 8, 4) and 255))
     with Inline_Always;

   function Double_Block (Before, Here, After : Words; W : Doubling) return Pairs
     with Inline_Always;

   function Double_Block (Before, Here, After : Words; W : Doubling) return Pairs is
      Even, Odd, Both : Words;
   begin
      for I in Words'Range loop
         Even (I) := Shift_Right (Before (I) * W.Even_Before + Here (I) * W.Even_Here + 8, 4);
      end loop;
      for I in Words'Range loop
         Odd (I) := Shift_Right (Here (I) * W.Odd_Here + After (I) * W.Odd_After + 8, 4);
      end loop;
      for I in Words'Range loop
         Both (I) := (if Little then Even (I) or Shift_Left (Odd (I), 8) else Shift_Left (Even (I), 8) or Odd (I));
      end loop;
      return As_Bytes (Both);
   end Double_Block;

   procedure Double (Sum : Word_Array; Weights : Doubling; Result : out Byte_Array) is
      Count : constant Byte_Offset := Sum'Length - 2;
      First : constant Byte_Offset := Sum'First + 1;
      Done  : Byte_Offset := 0;
   begin
      while Count - Done >= Block loop
         Result (Result'First + 2 * Done .. Result'First + 2 * Done + 2 * Block - 1) :=
           Double_Block (Sum (First + Done - 1 .. First + Done + Block - 2),
                         Sum (First + Done .. First + Done + Block - 1),
                         Sum (First + Done + 1 .. First + Done + Block), Weights);
         Done := Done + Block;
      end loop;
      for I in Done .. Count - 1 loop
         Result (Result'First + 2 * I) :=
           Settled (Sum (First + I - 1) * Weights.Even_Before + Sum (First + I) * Weights.Even_Here);
         Result (Result'First + 2 * I + 1) :=
           Settled (Sum (First + I) * Weights.Odd_Here + Sum (First + I + 1) * Weights.Odd_After);
      end loop;
   end Double;

   procedure Settle (Sum : Word_Array; Result : out Byte_Array) is
   begin
      for I in 0 .. Byte_Offset'(Sum'Length) - 1 loop
         Result (Result'First + I) := Settled (4 * Sum (Sum'First + I));
      end loop;
   end Settle;

   --  The base 2 ** 29 of a sum after its division by 65536.
   Zero : constant := 2 ** 13;

   --  A sum without its base, clamped to 0 .. 255.
   function Clamped (Sum : Unsigned_32) return Unsigned_32
     with Inline_Always;

   function Clamped (Sum : Unsigned_32) return Unsigned_32 is
      Whole : constant Unsigned_32 := Shift_Right (Sum, 16);
      Above : constant Unsigned_32 := (if Whole < Zero then 0 else Whole - Zero);
   begin
      return (if Above > 255 then 255 else Above);
   end Clamped;

   function Convert_Block (Y, Cb, Cr : Samples; Terms : Matrix_Terms) return Quadruples
     with Inline_Always;

   function Convert_Block (Y, Cb, Cr : Samples; Terms : Matrix_Terms) return Quadruples is
      L, U, V, R, G, B, Pixels : Lanes;
   begin
      for I in Lanes'Range loop
         L (I) := Unsigned_32 (Y (I)) * Terms.Luma;
      end loop;
      for I in Lanes'Range loop
         U (I) := Unsigned_32 (Cb (I));
      end loop;
      for I in Lanes'Range loop
         V (I) := Unsigned_32 (Cr (I));
      end loop;
      for I in Lanes'Range loop
         R (I) := Clamped (L (I) + V (I) * Terms.R_Cr + Terms.R_Base);
      end loop;
      for I in Lanes'Range loop
         G (I) := Clamped (L (I) + U (I) * Terms.G_Cb + V (I) * Terms.G_Cr + Terms.G_Base);
      end loop;
      for I in Lanes'Range loop
         B (I) := Clamped (L (I) + U (I) * Terms.B_Cb + Terms.B_Base);
      end loop;
      for I in Lanes'Range loop
         Pixels (I) :=
           (if Little then R (I) or Shift_Left (G (I), 8) or Shift_Left (B (I), 16) or 16#FF00_0000#
            else Shift_Left (R (I), 24) or Shift_Left (G (I), 16) or Shift_Left (B (I), 8) or 16#FF#);
      end loop;
      return As_Bytes (Pixels);
   end Convert_Block;

   procedure To_RGBA (Y, Cb, Cr : Byte_Array; Terms : Matrix_Terms; Pixels : out Byte_Array) is
      Done : Byte_Offset := 0;
   begin
      while Y'Length - Done >= Block loop
         Pixels (Pixels'First + 4 * Done .. Pixels'First + 4 * Done + 4 * Block - 1) :=
           Convert_Block (Y (Y'First + Done .. Y'First + Done + Block - 1),
                          Cb (Cb'First + Done .. Cb'First + Done + Block - 1),
                          Cr (Cr'First + Done .. Cr'First + Done + Block - 1), Terms);
         Done := Done + Block;
      end loop;
      if Done < Y'Length then
         declare
            Rest         : constant Byte_Offset := Y'Length - Done;
            Y1, Cb1, Cr1 : Samples := [others => 0];
            Out_Block    : Quadruples;
         begin
            Y1 (0 .. Rest - 1) := Y (Y'First + Done .. Y'Last);
            Cb1 (0 .. Rest - 1) := Cb (Cb'First + Done .. Cb'Last);
            Cr1 (0 .. Rest - 1) := Cr (Cr'First + Done .. Cr'Last);
            Out_Block := Convert_Block (Y1, Cb1, Cr1, Terms);
            Pixels (Pixels'First + 4 * Done .. Pixels'Last) := Out_Block (0 .. 4 * Rest - 1);
         end;
      end if;
   end To_RGBA;

end Videolib.Internal.Row_Kernels;
