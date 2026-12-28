with Interfaces;

package body Videolib.Internal.Codecs.MPEG4_Texture is

   use Interfaces;
   use type MPEG4_Samples.Term;

   procedure Read_Symbol
     (S : in out Bit_Source; Table : Symbol_Lookup; Bits : Positive; Symbol : out Natural; Valid : in out Boolean)
   is
      Found : constant Symbol_Entry := Table (Peek (S, Bits));
   begin
      Symbol := Natural (Found.Symbol);
      Skip (S, Natural (Found.Length));
      if Found.Length = 0 or else S.Overrun then
         Valid := False;
      end if;
   end Read_Symbol;

   procedure Read_Events
     (S     : in out Bit_Source;
      Table : Event_Table;
      Style : Escape_Style;
      Scan  : Scan_Table;
      First : Block_Position;
      Block : in out Level_Block;
      Valid : in out Boolean)
   is
      Bits  : constant Positive := (if Table.Top = 2 ** 15 - 1 then 15 else 12);
      Place : Natural := First;
      Found : Event_Entry;
      Last  : Boolean;
      Run   : Natural;
      Value : Integer;

      --  An event after the first or second escape, whose level or run is raised.
      procedure Read_Raised (Raise_Level : Boolean) is
      begin
         Found := Table.Codes (Peek (S, Bits));
         Skip (S, Natural (Found.Length));
         if Found.Length = 0 or else Found.Level = 0 then
            Valid := False;
            return;
         end if;
         Last := Found.Last;
         Run := Natural (Found.Run);
         Value := Integer (Found.Level);
         if Raise_Level then
            Value := Value + Table.Max_Level (Last, Run);
         else
            Run := Run + Table.Max_Run (Last, Value) + (if Style = Swapped then 0 else 1);
         end if;
         if Flag (S) then
            Value := -Value;
         end if;
      end Read_Raised;

      procedure Read_Escape is
      begin
         case Style is
            when Three_Ways =>
               if not Flag (S) then
                  Read_Raised (Raise_Level => True);
               elsif not Flag (S) then
                  Read_Raised (Raise_Level => False);
               else
                  Last := Flag (S);
                  Run := Read (S, 6);
                  Valid := Valid and then Flag (S);
                  Value := Read_Signed (S, 12);
                  Valid := Valid and then Flag (S);
               end if;
            when Reversible =>
               Valid := Valid and then Flag (S);
               Last := Flag (S);
               Run := Read (S, 6);
               Valid := Valid and then Flag (S);
               Value := Read (S, 11);
               Valid := Valid and then Read (S, 5) = Natural'(16);
               if Flag (S) then
                  Value := -Value;
               end if;
            when Plain =>
               Last := Flag (S);
               Run := Read (S, 6);
               Value := Read_Signed (S, 8);
               if Value = -128 then
                  --  The low five bits come first.
                  Value := Read (S, 5);
                  Value := Value + 32 * Read_Signed (S, 6);
               end if;
            when Sized =>
               declare
                  Long : constant Boolean := Flag (S);
               begin
                  Last := Flag (S);
                  Run := Read (S, 6);
                  Value := Read_Signed (S, (if Long then 11 else 7));
               end;
            when Short =>
               Last := Flag (S);
               Run := Read (S, 6);
               Value := Read_Signed (S, 8);
            when Swapped | Swapped_Longer =>
               if Flag (S) then
                  Read_Raised (Raise_Level => True);
               elsif Flag (S) then
                  Read_Raised (Raise_Level => False);
               else
                  Last := Flag (S);
                  Run := Read (S, 6);
                  Value := Read_Signed (S, 8);
               end if;
         end case;
      end Read_Escape;
   begin
      loop
         Found := Table.Codes (Peek (S, Bits));
         Skip (S, Natural (Found.Length));
         if Found.Length = 0 then
            Valid := False;
            return;
         elsif Found.Level = 0 then
            Last := True;
            Run := 0;
            Value := 0;
            Read_Escape;
         else
            Last := Found.Last;
            Run := Natural (Found.Run);
            Value := (if Flag (S) then -Integer (Found.Level) else Integer (Found.Level));
         end if;
         Place := Place + Run;
         --  Some encoders of Microsoft's format write a last level just past the end.
         exit when Place = 64 and then Style in Swapped | Swapped_Longer and then Valid and then Last
           and then Value = -1;
         if not Valid or else S.Overrun or else Place > 63 then
            Valid := False;
            return;
         end if;
         Block (Scan (Place)) := Confined (Value);
         exit when Last;
         Place := Place + 1;
         if Place > 63 then
            Valid := False;
            return;
         end if;
      end loop;
   end Read_Events;

   function Clipped (Value : Integer) return MPEG4_Samples.Coefficient is
     (MPEG4_Samples.Coefficient (Integer'Max (-2_048, Integer'Min (2_047, Value))));

   procedure Scale_H263
     (Block : Level_Block; Q : Quantizer; DC_Scale : Natural; Result : out MPEG4_Samples.Coefficient_Block)
   is
      Offset : constant Natural := (if Q mod 2 = 1 then Q else Q - 1);
   begin
      for I in Block'Range loop
         Result (I) :=
           Clipped ((if Block (I) = 0 then 0
                     elsif Block (I) > 0 then 2 * Q * Block (I) + Offset
                     else 2 * Q * Block (I) - Offset));
      end loop;
      if DC_Scale > 0 then
         Result (0) := Clipped (Block (0) * DC_Scale);
      end if;
   end Scale_H263;

   procedure Scale_MPEG
     (Block    : Level_Block;
      Q        : Quantizer;
      Matrix   : Weight_Matrix;
      DC_Scale : Natural;
      Result   : out MPEG4_Samples.Coefficient_Block)
   is
      Extra : constant Natural := (if DC_Scale > 0 then 0 else 1);
      Sum   : MPEG4_Samples.Term := 0;
      Size  : Natural;
   begin
      for I in Block'Range loop
         if I = 0 and then DC_Scale > 0 then
            Result (0) := Clipped (Block (0) * DC_Scale);
         elsif Block (I) = 0 then
            Result (I) := 0;
         else
            Size := (2 * abs Block (I) + Extra) * Q * Matrix (I) / 16;
            Result (I) := Clipped (if Block (I) > 0 then Size else -Size);
         end if;
         Sum := Sum + Result (I);
      end loop;
      if Sum mod 2 = 0 then
         --  Change the lowest bit of the last coefficient.
         Result (63) := (if Result (63) mod 2 = 0 then Result (63) + 1 else Result (63) - 1);
      end if;
   end Scale_MPEG;

end Videolib.Internal.Codecs.MPEG4_Texture;
