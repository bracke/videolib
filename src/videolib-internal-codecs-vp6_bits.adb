package body Videolib.Internal.Codecs.VP6_Bits is

   function Next_Byte (D : in out Range_Decoder) return Natural is
   begin
      if D.Next <= D.Last then
         D.Next := D.Next + 1;
         return Natural (D.Data (D.Next - 1));
      end if;
      D.Missing := Natural'Min (D.Missing, Natural'Last - 1) + 1;
      return 0;
   end Next_Byte;

   procedure Start
     (D : out Range_Decoder; Data : Buffers.Byte_Array_Access; First, Last : Byte_Offset; Valid : out Boolean)
   is
      High, Low : Natural;
   begin
      D := (Data => Data, Next => First, Last => Last, others => <>);
      High := Next_Byte (D);
      Low := Next_Byte (D);
      D.Value := 256 * High + Low;
      --  The value of a coded sequence is below one, and reading keeps it so.
      Valid := First <= Last and then D.Value < 256 * D.Span;
   end Start;

   function Read (D : in out Range_Decoder; Chance : Prob) return Boolean is
      Split : constant Positive := 1 + (D.Span - 1) * Chance / 256;
      One   : constant Boolean := D.Value >= 256 * Split;
      Span  : Positive := (if One then D.Span - Split else Split);
      Value : Natural := (if One then D.Value - 256 * Split else D.Value);
   begin
      while Span < 128 loop
         Span := 2 * Span;
         Value := 2 * Value;
         if D.Shifts = 7 then
            D.Shifts := 0;
            declare
               More : constant Natural := Next_Byte (D);
            begin
               Value := Value + More;
            end;
         else
            D.Shifts := D.Shifts + 1;
         end if;
      end loop;
      D.Span := Span;
      D.Value := Value;
      return One;
   end Read;

   function Number (D : in out Range_Decoder; Bits : Natural) return Natural is
      Result : Natural := 0;
   begin
      for K in 1 .. Bits loop
         Result := 2 * Result + (if Flag (D) then 1 else 0);
      end loop;
      return Result;
   end Number;

   procedure Skip (D : in out Range_Decoder; Bits : Positive) is
      Ignored : Boolean;
   begin
      for K in 1 .. Bits loop
         Ignored := Flag (D);
      end loop;
      pragma Unreferenced (Ignored);
   end Skip;

   function Chance (D : in out Range_Decoder) return Prob is
      Value : constant Natural := 2 * Number (D, 7);
   begin
      return Natural'Max (1, Value);
   end Chance;

   function Read (D : in out Range_Decoder; T : Tree; Chances : Prob_List) return Natural is
      At_Branch : Integer := T'First;
   begin
      loop
         At_Branch :=
           (if Read (D, Chances (Chances'First + T (At_Branch).Chance)) then T (At_Branch).One
            else T (At_Branch).Zero);
         exit when At_Branch <= 0;
      end loop;
      return -At_Branch;
   end Read;

   procedure Make_Code (Chances : Prob_List; Places : Symbol_List; Code : out Node_List) is
      Nodes : constant Positive := Code'Last (1);

      --  A symbol negated, or a node, and its share of 256.
      type Entry_Record is record
         Name  : Integer := 0;
         Share : Natural := 0;
      end record;
      Queue  : array (1 .. Nodes + 1) of Entry_Record;
      Shares : array (0 .. 2 * Nodes) of Natural := [others => 0];
      Length : Natural := 0;

      procedure Insert (Item : Entry_Record; Before_Equals : Boolean) is
         Place : Positive := Length + 1;
      begin
         while Place > 1
           and then (Queue (Place - 1).Share > Item.Share
                     or else (Before_Equals and then Queue (Place - 1).Share = Item.Share))
         loop
            Queue (Place) := Queue (Place - 1);
            Place := Place - 1;
         end loop;
         Queue (Place) := Item;
         Length := Length + 1;
      end Insert;
   begin
      Code := [others => [others => 0]];
      Shares (Nodes + 1) := 256;
      for N in 0 .. Nodes - 1 loop
         declare
            Whole : constant Natural := Shares (Nodes + 1 + N);
            Part  : constant Prob := Chances (Chances'First + N);
         begin
            Shares (Places (Places'First + 2 * N)) := Natural'Max (1, Whole * Part / 256);
            Shares (Places (Places'First + 2 * N + 1)) := Natural'Max (1, Whole * (255 - Part) / 256);
         end;
      end loop;
      --  Of equal shares the later symbol comes first, and a new node before them all.
      for Symbol in 0 .. Nodes loop
         Insert ((-Symbol, Shares (Symbol)), Before_Equals => True);
      end loop;
      for Node in reverse 1 .. Nodes loop
         declare
            Zero : constant Entry_Record := Queue (1);
            One  : constant Entry_Record := Queue (2);
         begin
            Code (Node, 0) := Zero.Name;
            Code (Node, 1) := One.Name;
            Queue (1 .. Length - 2) := Queue (3 .. Length);
            Length := Length - 2;
            Insert ((Node, Zero.Share + One.Share), Before_Equals => True);
         end;
      end loop;
   end Make_Code;

end Videolib.Internal.Codecs.VP6_Bits;
