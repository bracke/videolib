package body Videolib_Fixtures is

   use Interfaces;
   use type Ada.Streams.Stream_Element_Offset;

   procedure U8 (B : in out Builder; Value : Natural) is
   begin
      B.Data.Append (Byte (Value mod 256));
   end U8;

   procedure U16_LE (B : in out Builder; Value : Natural) is
   begin
      U8 (B, Value mod 256);
      U8 (B, (Value / 256) mod 256);
   end U16_LE;

   procedure U32_LE (B : in out Builder; Value : Unsigned_32) is
   begin
      for I in 0 .. 3 loop
         U8 (B, Natural (Shift_Right (Value, 8 * I) and 16#FF#));
      end loop;
   end U32_LE;

   procedure U64_LE (B : in out Builder; Value : Unsigned_64) is
   begin
      for I in 0 .. 7 loop
         U8 (B, Natural (Shift_Right (Value, 8 * I) and 16#FF#));
      end loop;
   end U64_LE;

   procedure U16_BE (B : in out Builder; Value : Natural) is
   begin
      U8 (B, (Value / 256) mod 256);
      U8 (B, Value mod 256);
   end U16_BE;

   procedure U24_BE (B : in out Builder; Value : Natural) is
   begin
      U8 (B, (Value / 65_536) mod 256);
      U8 (B, (Value / 256) mod 256);
      U8 (B, Value mod 256);
   end U24_BE;

   procedure U32_BE (B : in out Builder; Value : Unsigned_32) is
   begin
      for I in reverse 0 .. 3 loop
         U8 (B, Natural (Shift_Right (Value, 8 * I) and 16#FF#));
      end loop;
   end U32_BE;

   procedure U64_BE (B : in out Builder; Value : Unsigned_64) is
   begin
      for I in reverse 0 .. 7 loop
         U8 (B, Natural (Shift_Right (Value, 8 * I) and 16#FF#));
      end loop;
   end U64_BE;

   procedure Text (B : in out Builder; Value : String) is
   begin
      for C of Value loop
         U8 (B, Character'Pos (C));
      end loop;
   end Text;

   procedure Bytes (B : in out Builder; Value : Byte_Array) is
   begin
      for X of Value loop
         B.Data.Append (X);
      end loop;
   end Bytes;

   procedure Append (B : in out Builder; Other : Builder) is
   begin
      B.Data.Append_Vector (Other.Data);
   end Append;

   procedure Patch_U32_LE (B : in out Builder; Position : Natural; Value : Unsigned_32) is
   begin
      for I in 0 .. 3 loop
         B.Data (Position + I) := Byte (Shift_Right (Value, 8 * I) and 16#FF#);
      end loop;
   end Patch_U32_LE;

   procedure Patch_U32_BE (B : in out Builder; Position : Natural; Value : Unsigned_32) is
   begin
      for I in 0 .. 3 loop
         B.Data (Position + I) := Byte (Shift_Right (Value, 8 * (3 - I)) and 16#FF#);
      end loop;
   end Patch_U32_BE;

   --  Large fixtures must not pass through the primary stack: the result is built in place.
   function To_Array (B : Builder) return Byte_Array is
   begin
      return Result : Byte_Array (1 .. Ada.Streams.Stream_Element_Offset (B.Data.Length)) do
         for I in Result'Range loop
            Result (I) := B.Data (Natural (I - 1));
         end loop;
      end return;
   end To_Array;

   function Sample
     (Kind : Pattern; Plane : Positive; X, Y : Natural; Frame : Natural; Width : Positive) return Natural is
   begin
      case Kind is
         when Gradient =>
            case Plane is
               when 1 => return (X * 7 + Y * 13 + Frame * 29) mod 256;
               when 2 => return (X * 3 + Y * 5 + Frame * 11 + 64) mod 256;
               when 3 => return (X * 11 + Y * 2 + Frame * 17 + 128) mod 256;
               when others => return (X + Y * 3 + Frame * 5 + 200) mod 256;
            end case;
         when Bars =>
            declare
               Bar : constant Natural := (X * 8) / Width;
            begin
               case Plane is
                  when 1 => return 16 + Bar * 27;
                  when 2 => return (if Bar mod 2 = 0 then 90 else 166);
                  when 3 => return (if Bar / 2 mod 2 = 0 then 60 else 200);
                  when others => return 255 - Bar * 30;
               end case;
            end;
         when Moving_Block =>
            declare
               Left   : constant Natural := (Frame * 2) mod Width;
               Inside : constant Boolean := X >= Left and then X < Left + 4 and then Y < 4;
            begin
               case Plane is
                  when 1 => return (if Inside then 235 else 16);
                  when others => return (if Inside then 200 else 128);
               end case;
            end;
      end case;
   end Sample;

   function Deep_Sample
     (Kind : Pattern; Plane : Positive; X, Y : Natural; Frame : Natural; Width : Positive; Depth : Positive)
      return Natural is
   begin
      return (Sample (Kind, Plane, X, Y, Frame, Width) * 2 ** (Depth - 8) + (X + Y) mod 2 ** (Depth - 8))
        mod 2 ** Depth;
   end Deep_Sample;

   function FNV (Data : Byte_Array) return Unsigned_64 is
      Hash : Unsigned_64 := 16#CBF2_9CE4_8422_2325#;
   begin
      for B of Data loop
         Hash := (Hash xor Unsigned_64 (B)) * 16#0000_0100_0000_01B3#;
      end loop;
      return Hash;
   end FNV;

   procedure Y4M_Planes
     (Chroma : String; Width, Height : Positive; Planes : out Positive; Chroma_W, Chroma_H : out Positive) is
   begin
      if Chroma = "mono" then
         Planes := 1;
         Chroma_W := 1;
         Chroma_H := 1;
      elsif Chroma = "444" then
         Planes := 3;
         Chroma_W := Width;
         Chroma_H := Height;
      elsif Chroma = "422" then
         Planes := 3;
         Chroma_W := (Width + 1) / 2;
         Chroma_H := Height;
      else
         Planes := 3;
         Chroma_W := (Width + 1) / 2;
         Chroma_H := (Height + 1) / 2;
      end if;
   end Y4M_Planes;

   function Image (Value : Natural) return String is
      S : constant String := Natural'Image (Value);
   begin
      return S (S'First + 1 .. S'Last);
   end Image;

   function Y4M_Stream
     (Width, Height : Positive;
      Chroma        : String;
      Rate_N        : Natural;
      Rate_D        : Natural;
      Frames        : Natural;
      Kind          : Pattern := Gradient;
      Extra         : String := "";
      Frame_Extra   : String := "") return Byte_Array
   is
      B : Builder;
      Planes : Positive;
      CW, CH : Positive;
   begin
      Text (B, "YUV4MPEG2 W" & Image (Width) & " H" & Image (Height));
      if Rate_N > 0 or else Rate_D > 0 then
         Text (B, " F" & Image (Rate_N) & ":" & Image (Rate_D));
      end if;
      Text (B, " A1:1 C" & Chroma & Extra);
      U8 (B, 10);
      Y4M_Planes (Chroma, Width, Height, Planes, CW, CH);
      for F in 0 .. Frames - 1 loop
         Text (B, "FRAME" & Frame_Extra);
         U8 (B, 10);
         for P in 1 .. Planes loop
            declare
               W : constant Positive := (if P = 1 then Width else CW);
               H : constant Positive := (if P = 1 then Height else CH);
            begin
               for Y in 0 .. H - 1 loop
                  for X in 0 .. W - 1 loop
                     U8 (B, Sample (Kind, P, X, Y, F, W));
                  end loop;
               end loop;
            end;
         end loop;
      end loop;
      return To_Array (B);
   end Y4M_Stream;

end Videolib_Fixtures;
