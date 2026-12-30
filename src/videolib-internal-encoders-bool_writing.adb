with Ada.Unchecked_Deallocation;

package body Videolib.Internal.Encoders.Bool_Writing is

   use type Byte;
   use type Byte_Offset;

   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Bytes_Access);

   overriding procedure Finalize (Item : in out Bool_Encoder) is
   begin
      Free (Item.Held);
   end Finalize;

   procedure Start (E : in out Bool_Encoder) is
   begin
      E.Fill := 0;
      E.Low := 0;
      E.Extra := 0;
      E.Span := 255;
   end Start;

   --  Move whole bytes from Low to Held until fewer than eight bits lie behind the point.
   procedure Drain (E : in out Bool_Encoder) is
      Whole : Unsigned_64;
   begin
      if E.Held = null then
         E.Held := new Byte_Array (1 .. 4_096);
      elsif E.Fill + 8 > E.Held'Last then
         declare
            Larger : constant Bytes_Access := new Byte_Array (1 .. 2 * E.Held'Last);
         begin
            Larger (1 .. E.Fill) := E.Held (1 .. E.Fill);
            Free (E.Held);
            E.Held := Larger;
         end;
      end if;
      if Shift_Right (E.Low, E.Extra + 8) > 0 then
         --  A carry goes into the bytes before.
         declare
            Place : Byte_Offset := E.Fill;
         begin
            while E.Held (Place) = 255 loop
               E.Held (Place) := 0;
               Place := Place - 1;
            end loop;
            E.Held (Place) := E.Held (Place) + 1;
         end;
         E.Low := E.Low and (Shift_Left (1, E.Extra + 8) - 1);
      end if;
      while E.Extra >= 8 loop
         Whole := Shift_Right (E.Low, E.Extra);
         E.Fill := E.Fill + 1;
         E.Held (E.Fill) := Byte (Whole);
         E.Low := E.Low and (Shift_Left (1, E.Extra) - 1);
         E.Extra := E.Extra - 8;
      end loop;
   end Drain;

   procedure Put (E : in out Bool_Encoder; Value : Bin; Zero : Probability) is
      Split : constant Positive := 1 + (E.Span - 1) * Zero / 256;
      Span  : Natural;
   begin
      if Value = 1 then
         E.Low := E.Low + Unsigned_64 (Split);
         Span := E.Span - Split;
      else
         Span := Split;
      end if;
      while Span < 128 loop
         Span := 2 * Span;
         E.Low := Shift_Left (E.Low, 1);
         E.Extra := E.Extra + 1;
      end loop;
      E.Span := Span;
      if E.Extra >= 40 then
         Drain (E);
      end if;
   end Put;

   procedure Put_Flag (E : in out Bool_Encoder; Value : Boolean) is
   begin
      Put (E, Boolean'Pos (Value), 128);
   end Put_Flag;

   procedure Put_Literal (E : in out Bool_Encoder; Value : Natural; Bits : Natural) is
   begin
      for K in reverse 0 .. Bits - 1 loop
         Put (E, Value / 2 ** K mod 2, 128);
      end loop;
   end Put_Literal;

   procedure Put_Signed (E : in out Bool_Encoder; Value : Integer; Bits : Natural) is
   begin
      Put_Flag (E, Value /= 0);
      if Value /= 0 then
         Put_Literal (E, abs Value, Bits);
         Put_Flag (E, Value < 0);
      end if;
   end Put_Signed;

   procedure Finish (E : in out Bool_Encoder) is
   begin
      Drain (E);
      --  What is left: the byte before the point, and Extra bits.
      E.Low := Shift_Left (E.Low, 16 - E.Extra);
      E.Extra := 16;
      Drain (E);
   end Finish;

   function Length (E : Bool_Encoder) return Natural is (Natural (E.Fill));

   procedure Append (E : Bool_Encoder; To : in out Byte_Lists.Byte_List) is
   begin
      To.Add (E.Held (1 .. E.Fill));
   end Append;

   function Best_Probability (B : Branch) return Probability is
      Sum : constant Integer_64 := Integer_64 (B (0)) + Integer_64 (B (1));
   begin
      return (if Sum = 0 then 128
              else Natural (Integer_64'Max (1, Integer_64'Min (255, (Integer_64 (B (0)) * 256 + Sum / 2) / Sum))));
   end Best_Probability;

   function Cost_Of (B : Branch; Zero : Probability) return Integer_64 is
     (Integer_64 (B (0)) * Integer_64 (Cost (0, Zero)) + Integer_64 (B (1)) * Integer_64 (Cost (1, Zero)));

end Videolib.Internal.Encoders.Bool_Writing;
