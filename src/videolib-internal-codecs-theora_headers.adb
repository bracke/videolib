package body Videolib.Internal.Codecs.Theora_Headers is

   use MPEG4_Bits;

   --  The packet type and the six letters every header begins with.
   function Begins (S : in out Bit_Source; Kind : Unsigned_32) return Boolean is
      Found : constant Unsigned_32 := Read (S, 8);
      Upper : constant Unsigned_32 := Read (S, 24);
      Lower : constant Unsigned_32 := Read (S, 24);
   begin
      return Found = Kind and then Upper = 16#74_68_65# and then Lower = 16#6F_72_61#;
   end Begins;

   procedure Read_Identification
     (S : in out MPEG4_Bits.Bit_Source; Item : out Identification; Result : out Fault)
   is
      Major, Minor : Natural;
      Format, Rest : Natural;
   begin
      Item := (others => <>);
      Result := Damaged;
      if not Begins (S, 16#80#) then
         return;
      end if;
      Major := Read (S, 8);
      Minor := Read (S, 8);
      Item.Revision := Read (S, 8);
      if Major /= 3 or else Minor /= 2 then
         Result := Unsupported;
         return;
      end if;
      Item.Columns := Read (S, 16);
      Item.Rows := Read (S, 16);
      Item.Width := Read (S, 24);
      Item.Height := Read (S, 24);
      Item.Left := Read (S, 8);
      Item.Bottom := Read (S, 8);
      Item.Rate_Top := Read (S, 32);
      Item.Rate_Bottom := Read (S, 32);
      Item.Aspect_Width := Read (S, 24);
      Item.Aspect_Height := Read (S, 24);
      Item.Colour_Space := Read (S, 8);
      Skip (S, 24 + 6);
      Item.Key_Shift := Read (S, 5);
      Format := Read (S, 2);
      Rest := Read (S, 3);
      if S.Overrun or else Item.Columns = 0 or else Item.Rows = 0 or else Item.Width = 0 or else Item.Height = 0
        or else Item.Left + Item.Width > 16 * Item.Columns or else Item.Bottom + Item.Height > 16 * Item.Rows
        or else Item.Rate_Top = 0 or else Item.Rate_Bottom = 0
      then
         return;
      elsif Format = 1 or else Rest /= 0 then
         Result := Unsupported;
         return;
      end if;
      Item.Sampling := (case Format is when 0 => Sampling_420, when 2 => Sampling_422, when others => Sampling_444);
      Result := None;
   end Read_Identification;

   --  The bits needed to write a number.
   function Bits_Of (Value : Natural) return Natural is
      Rest : Natural := Value;
   begin
      return Count : Natural := 0 do
         while Rest > 0 loop
            Rest := Rest / 2;
            Count := Count + 1;
         end loop;
      end return;
   end Bits_Of;

   --  Fill the lookup of a table whose nodes are known. Without nodes no bits at all lead to token Root.
   procedure Make_Fast (Table : in out Code_Table; Root : Link; Has_Nodes : Boolean) is
   begin
      for I in Table.Fast'Range loop
         declare
            Value  : Link := Root;
            Length : Natural := 0;
         begin
            --  The root is node 0, which nothing else leads to.
            while Length < Fast_Bits and then (Value < 0 or else (Length = 0 and then Has_Nodes)) loop
               Value := Table.Nodes (-Value) ((I / 2 ** (Fast_Bits - 1 - Length)) mod 2);
               Length := Length + 1;
            end loop;
            Table.Fast (I) := (Value, Length);
         end;
      end loop;
   end Make_Fast;

   procedure Read_Codes (S : in out Bit_Source; Table : in out Code_Table; Valid : in out Boolean) is
      Nodes  : Natural := 0;
      Leaves : Natural := 0;

      --  Read a tree, and give its token or the number of its node.
      procedure Read_Tree (Depth : Natural; Result : out Link) is
         Own : Natural;
      begin
         Result := 0;
         if not Valid or else S.Overrun or else Depth > 32 then
            Valid := False;
         elsif Flag (S) then
            Leaves := Leaves + 1;
            Valid := Leaves <= 32;
            Result := Read (S, 5);
         elsif Nodes = 31 then
            --  More nodes have more than 32 leaves.
            Valid := False;
         else
            Own := Nodes;
            Nodes := Nodes + 1;
            for Bit in 0 .. 1 loop
               Read_Tree (Depth + 1, Table.Nodes (Own) (Bit));
            end loop;
            Result := -Own;
         end if;
      end Read_Tree;

      Root : Link;
   begin
      Table.Nodes := [others => [others => 0]];
      Read_Tree (0, Root);
      if Valid then
         Make_Fast (Table, Root, Has_Nodes => Nodes > 0);
      end if;
   end Read_Codes;

   procedure Read_Ranges
     (S : in out Bit_Source; Item : in out Setup; Matrices : Positive; Valid : in out Boolean)
   is
      Width : constant Natural := Bits_Of (Matrices - 1);
   begin
      for Kind in Block_Kind loop
         for Plane in Plane_Number loop
            if (Kind = Intra_Block and then Plane = 1) or else Flag (S) then
               declare
                  Fresh  : Quality_Ranges;
                  Start  : Natural := 0;
                  Matrix : Natural := Read (S, Width);
                  Size   : Positive;
               begin
                  loop
                     if Matrix >= Matrices or else S.Overrun then
                        Valid := False;
                        return;
                     end if;
                     Fresh.Entries (Fresh.Count) := (Start, Matrix);
                     exit when Start = 63;
                     Size := Read (S, Bits_Of (62 - Start)) + 1;
                     if Start + Size > 63 then
                        Valid := False;
                        return;
                     end if;
                     Start := Start + Size;
                     Fresh.Count := Fresh.Count + 1;
                     Matrix := Read (S, Width);
                  end loop;
                  Item.Ranges (Kind, Plane) := Fresh;
               end;
            elsif Kind = Inter_Block and then Flag (S) then
               Item.Ranges (Kind, Plane) := Item.Ranges (Intra_Block, Plane);
            elsif Plane > 1 then
               Item.Ranges (Kind, Plane) := Item.Ranges (Kind, Plane - 1);
            else
               Item.Ranges (Kind, Plane) := Item.Ranges (Intra_Block, 3);
            end if;
         end loop;
      end loop;
   end Read_Ranges;

   procedure Read_Setup (S : in out MPEG4_Bits.Bit_Source; Item : in out Setup; Result : out Fault) is
      Width    : Natural;
      Matrices : Positive;
      Valid    : Boolean := True;
   begin
      Result := Damaged;
      if not Begins (S, 16#82#) then
         return;
      end if;
      Width := Read (S, 3);
      for Limit of Item.Limits loop
         Limit := Read (S, Width);
      end loop;
      Width := Read (S, 4) + 1;
      for Scale of Item.AC_Scales loop
         Scale := Read (S, Width);
      end loop;
      Width := Read (S, 4) + 1;
      for Scale of Item.DC_Scales loop
         Scale := Read (S, Width);
      end loop;
      Matrices := Read (S, 9) + 1;
      if S.Overrun or else Matrices > Item.Matrices'Length then
         return;
      end if;
      for M in 0 .. Matrices - 1 loop
         for Value of Item.Matrices (M) loop
            Value := Read (S, 8);
         end loop;
         if S.Overrun then
            return;
         end if;
      end loop;
      Read_Ranges (S, Item, Matrices, Valid);
      for Table of Item.Codes loop
         exit when not Valid;
         Read_Codes (S, Table, Valid);
      end loop;
      if Valid and then not S.Overrun then
         Result := None;
      end if;
   end Read_Setup;

   procedure Set_VP3 (Item : out Setup) is
      Next  : Natural range 0 .. 32;
      Nodes : Natural range 0 .. 32;

      --  Codes in ascending order are the leaves of the tree from left to right.
      procedure Make_Tree (Codes : Code_List; Table : in out Code_Table; Depth : Natural; Result : out Link) is
         Own   : Natural;
         Child : Link;
      begin
         if Codes (Next).Length = Depth then
            Result := Codes (Next).Token;
            Next := Next + 1;
         else
            Own := Nodes;
            Nodes := Nodes + 1;
            for Bit in 0 .. 1 loop
               Make_Tree (Codes, Table, Depth + 1, Child);
               Table.Nodes (Own) (Bit) := Child;
            end loop;
            Result := -Own;
         end if;
      end Make_Tree;

      Root : Link;
   begin
      Item.Limits := VP3_Limits;
      Item.AC_Scales := VP3_AC_Scales;
      Item.DC_Scales := VP3_DC_Scales;
      Item.Matrices := [others => [others => 0]];
      Item.Matrices (VP3_Matrices'Range) := VP3_Matrices;
      for Kind in Block_Kind loop
         for Plane in Plane_Number loop
            declare
               Matrix : constant Matrix_Number :=
                 (if Kind = Inter_Block then 2 elsif Plane = 1 then 0 else 1);
            begin
               Item.Ranges (Kind, Plane) :=
                 (Count => 1, Entries => [0 => (0, Matrix), 1 => (63, Matrix), others => <>]);
            end;
         end loop;
      end loop;
      for T in Item.Codes'Range loop
         Next := 0;
         Nodes := 0;
         Item.Codes (T).Nodes := [others => [others => 0]];
         Make_Tree (VP3_Codes (T), Item.Codes (T), 0, Root);
         Make_Fast (Item.Codes (T), Root, Has_Nodes => True);
      end loop;
   end Set_VP3;

   procedure Compute_Steps
     (Item : Setup; Kind : Block_Kind; Plane : Plane_Number; Level : Quality; Steps : out Step_Matrix)
   is
      Ranges : Quality_Ranges renames Item.Ranges (Kind, Plane);
      Upper  : Positive := 1;
   begin
      while Upper < Ranges.Count and then Ranges.Entries (Upper).Start < Level loop
         Upper := Upper + 1;
      end loop;
      declare
         From : Range_Entry renames Ranges.Entries (Upper - 1);
         To   : Range_Entry renames Ranges.Entries (Upper);
         Size : constant Positive := To.Start - From.Start;
      begin
         for C in Place loop
            declare
               Base  : constant Natural :=
                 (2 * (To.Start - Level) * Item.Matrices (From.Matrix) (C)
                  + 2 * (Level - From.Start) * Item.Matrices (To.Matrix) (C) + Size) / (2 * Size);
               Scale : constant Natural := (if C = 0 then Item.DC_Scales (Level) else Item.AC_Scales (Level));
               Least : constant Positive := (if C = 0 then 16 else 8) * (if Kind = Intra_Block then 1 else 2);
            begin
               Steps (C) := Integer'Max (Least, Integer'Min (4_096, Scale * Base / 100 * 4));
            end;
         end loop;
      end;
   end Compute_Steps;

   function Read_Token (S : in out MPEG4_Bits.Bit_Source; Table : Code_Table) return Natural is
      Found : constant Fast_Entry := Table.Fast (Natural (Peek (S, Fast_Bits)));
      Value : Link := Found.Value;
   begin
      Skip (S, Found.Length);
      while Value < 0 loop
         Value := Table.Nodes (-Value) (Read (S, 1));
      end loop;
      return Value;
   end Read_Token;

   function Find_Packets (Item : Videolib.Tracks.Byte_Vectors.Vector; Spans : out Span_List) return Boolean is
      Length : constant Natural := Natural (Item.Length);
      Next   : Natural := 1;
      Size   : Natural;
      Sizes  : array (1 .. 2) of Natural := [others => 0];
   begin
      Spans := [others => <>];
      if Length < 4 or else Natural (Item.Element (0)) /= 2 then
         return False;
      end if;
      for Total of Sizes loop
         loop
            if Next >= Length then
               return False;
            end if;
            Size := Natural (Item.Element (Next));
            Next := Next + 1;
            Total := Total + Size;
            exit when Size < 255;
         end loop;
      end loop;
      if Sizes (1) = 0 or else Sizes (2) = 0 or else Next + Sizes (1) + Sizes (2) >= Length then
         return False;
      end if;
      Spans := [(Next, Next + Sizes (1) - 1), (Next + Sizes (1), Next + Sizes (1) + Sizes (2) - 1),
                (Next + Sizes (1) + Sizes (2), Length - 1)];
      return True;
   end Find_Packets;

end Videolib.Internal.Codecs.Theora_Headers;
