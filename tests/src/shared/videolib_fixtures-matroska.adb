with Ada.Unchecked_Conversion;

package body Videolib_Fixtures.Matroska is

   use Interfaces;

   function Id_Bytes (Id : U32) return Builder is
      B : Builder;
   begin
      if Id >= 16#1000_0000# then
         B.U32_BE (Id);
      elsif Id >= 16#20_0000# then
         B.U24_BE (Natural (Id));
      elsif Id >= 16#4000# then
         B.U16_BE (Natural (Id));
      else
         B.U8 (Natural (Id));
      end if;
      return B;
   end Id_Bytes;

   function Size_Bytes (Size : U64; Length : Natural := 0) return Builder is
      B : Builder;
      N : Natural := Length;
   begin
      if N = 0 then
         N := 1;
         --  The all-ones value of a length is reserved for unknown sizes.
         while Size >= Shift_Left (1, 7 * N) - 1 loop
            N := N + 1;
         end loop;
      end if;
      declare
         Value : constant U64 := Size or Shift_Left (1, 7 * N);
      begin
         for K in reverse 0 .. N - 1 loop
            B.U8 (Natural (Shift_Right (Value, 8 * K) and 16#FF#));
         end loop;
      end;
      return B;
   end Size_Bytes;

   function Element (Id : U32; Content : Builder; Size_Length : Natural := 0) return Builder is
      B : Builder := Id_Bytes (Id);
   begin
      B.Append (Size_Bytes (U64 (Length (Content)), Size_Length));
      B.Append (Content);
      return B;
   end Element;

   function Unknown_Size (Id : U32; Content : Builder) return Builder is
      B : Builder := Id_Bytes (Id);
   begin
      B.U8 (16#01#);
      for K in 1 .. 7 loop
         B.U8 (16#FF#);
      end loop;
      B.Append (Content);
      return B;
   end Unknown_Size;

   function Declared (Id : U32; Size : U64; Content : Builder) return Builder is
      B : Builder := Id_Bytes (Id);
   begin
      B.Append (Size_Bytes (Size, 8));
      B.Append (Content);
      return B;
   end Declared;

   function UInt (Id : U32; Value : U64; Width : Natural := 0) return Builder is
      C : Builder;
      N : Natural := Width;
   begin
      if N = 0 then
         N := 1;
         while N < 8 and then Shift_Right (Value, 8 * N) /= 0 loop
            N := N + 1;
         end loop;
      end if;
      for K in reverse 0 .. N - 1 loop
         C.U8 (Natural (Shift_Right (Value, 8 * K) and 16#FF#));
      end loop;
      return Element (Id, C);
   end UInt;

   function SInt (Id : U32; Value : Integer_64) return Builder is
      C : Builder;
      N : Natural := 1;
      Bits : constant U64 := U64'Mod (Value);
   begin
      while N < 8 and then not (Value >= -(2 ** (8 * N - 1)) and then Value < 2 ** (8 * N - 1)) loop
         N := N + 1;
      end loop;
      for K in reverse 0 .. N - 1 loop
         C.U8 (Natural (Shift_Right (Bits, 8 * K) and 16#FF#));
      end loop;
      return Element (Id, C);
   end SInt;

   function Float_64 (Id : U32; Value : Long_Float) return Builder is
      function Bits_Of is new Ada.Unchecked_Conversion (Long_Float, U64);
      C : Builder;
   begin
      C.U64_BE (Bits_Of (Value));
      return Element (Id, C);
   end Float_64;

   function From (Data : Byte_Array) return Builder is
      B : Builder;
   begin
      B.Bytes (Data);
      return B;
   end From;

   function From (Data : String) return Builder is
      B : Builder;
   begin
      B.Text (Data);
      return B;
   end From;

   function "&" (Left, Right : Builder) return Builder is
      B : Builder := Left;
   begin
      B.Append (Right);
      return B;
   end "&";

   function Str (Id : U32; Value : String) return Builder is (Element (Id, From (Value)));

   function Bin (Id : U32; Value : Byte_Array) return Builder is (Element (Id, From (Value)));

   function CRC_32 (Data : Builder) return U32 is
      CRC : U32 := 16#FFFF_FFFF#;
   begin
      for B of Data.Data loop
         CRC := CRC xor U32 (B);
         for K in 1 .. 8 loop
            if (CRC and 1) = 1 then
               CRC := Shift_Right (CRC, 1) xor 16#EDB8_8320#;
            else
               CRC := Shift_Right (CRC, 1);
            end if;
         end loop;
      end loop;
      return CRC xor 16#FFFF_FFFF#;
   end CRC_32;

   function With_CRC (Id : U32; Content : Builder; Corrupt : Boolean := False) return Builder is
      C     : Builder;
      Value : constant U32 := (if Corrupt then not CRC_32 (Content) else CRC_32 (Content));
   begin
      C.U32_LE (Value);
      return Element (Id, Element (16#BF#, C) & Content);
   end With_CRC;

   function Header (Doc : String; Read_Version : U64 := 1; Doc_Read : U64 := 2) return Builder is
     (Element (EBML_Id,
               UInt (16#4286#, 1) & UInt (16#42F7#, Read_Version) & UInt (16#42F2#, 4) & UInt (16#42F3#, 8)
               & Str (16#4282#, Doc) & UInt (16#4287#, 4) & UInt (16#4285#, Doc_Read)));

   function Block_Data
     (Track       : Positive;
      Relative    : Integer;
      Frames      : Frame_Vectors.Vector;
      Lacing      : Lacing_Kind := No_Lacing;
      Key         : Boolean := True;
      Discardable : Boolean := False) return Builder
   is
      B     : Builder := Size_Bytes (U64 (Track));
      Flags : Natural := 0;
      Count : constant Natural := Natural (Frames.Length);
   begin
      B.U16_BE (Natural (if Relative < 0 then Relative + 65_536 else Relative));
      if Key then
         Flags := Flags + 16#80#;
      end if;
      if Discardable then
         Flags := Flags + 1;
      end if;
      Flags := Flags + (case Lacing is
                           when No_Lacing => 0,
                           when Xiph_Lacing => 2,
                           when Fixed_Lacing => 4,
                           when EBML_Lacing => 6);
      B.U8 (Flags);
      if Lacing /= No_Lacing then
         B.U8 (Count - 1);
      end if;
      case Lacing is
         when No_Lacing | Fixed_Lacing =>
            null;
         when Xiph_Lacing =>
            for K in 1 .. Count - 1 loop
               declare
                  Size : Natural := Length (Frames (K));
               begin
                  while Size >= 255 loop
                     B.U8 (255);
                     Size := Size - 255;
                  end loop;
                  B.U8 (Size);
               end;
            end loop;
         when EBML_Lacing =>
            B.Append (Size_Bytes (U64 (Length (Frames (1)))));
            for K in 2 .. Count - 1 loop
               declare
                  Diff : constant Integer := Length (Frames (K)) - Length (Frames (K - 1));
                  N    : Natural := 1;
               begin
                  while abs Diff >= 2 ** (7 * N - 1) - 1 loop
                     N := N + 1;
                  end loop;
                  B.Append (Size_Bytes (U64 (Diff + (2 ** (7 * N - 1) - 1)), N));
               end;
            end loop;
      end case;
      for F of Frames loop
         B.Append (F);
      end loop;
      return B;
   end Block_Data;

   function One (Frame : Builder) return Frame_Vectors.Vector is
      V : Frame_Vectors.Vector;
   begin
      V.Append (Frame);
      return V;
   end One;

   function Simple
     (Track : Positive; Relative : Integer; Frame : Builder; Key : Boolean := True; Discardable : Boolean := False)
      return Builder is
     (Element (Simple_Block_Id, Block_Data (Track, Relative, One (Frame), No_Lacing, Key, Discardable)));

   function Laced (Track : Positive; Relative : Integer; Frames : Frame_Vectors.Vector; Lacing : Lacing_Kind)
      return Builder is
     (Element (Simple_Block_Id, Block_Data (Track, Relative, Frames, Lacing)));

   function Group (Track : Positive; Relative : Integer; Frame : Builder; Duration : U64 := 0; Reference : Integer := 0)
      return Builder
   is
      C : Builder := Element (Block_Id, Block_Data (Track, Relative, One (Frame), No_Lacing, Key => False));
   begin
      if Duration > 0 then
         C.Append (UInt (Block_Duration_Id, Duration));
      end if;
      if Reference /= 0 then
         C.Append (SInt (Reference_Id, Integer_64 (Reference)));
      end if;
      return Element (Block_Group_Id, C);
   end Group;

end Videolib_Fixtures.Matroska;
