package body Shader_Assembler is

   type Word_List is array (Positive range <>) of Unsigned_32;
   None : constant Word_List (1 .. 0) := [others => 0];

   --  Storage classes.
   Input_Class   : constant := 1;
   Local_Class   : constant := 7;
   Buffer_Class  : constant := 12;

   procedure Put (To : in out Word_Vectors.Vector; Operation : Unsigned_32; Operands : Word_List) is
   begin
      To.Append (Shift_Left (Unsigned_32 (Operands'Length + 1), 16) or Operation);
      for Word of Operands loop
         To.Append (Word);
      end loop;
   end Put;

   function New_Id (P : in out Program) return Id is
   begin
      P.Last := P.Last + 1;
      return P.Last;
   end New_Id;

   --  Text in words, ended by a zero byte.
   function Text (Item : String) return Word_List is
      Result : Word_List (1 .. Item'Length / 4 + 1) := [others => 0];
   begin
      for K in 0 .. Item'Length - 1 loop
         Result (K / 4 + 1) := @ or Shift_Left (Unsigned_32 (Character'Pos (Item (Item'First + K))), 8 * (K mod 4));
      end loop;
      return Result;
   end Text;

   function Type_Of (P : Program; Kind : Shape) return Id is
     (case Kind is when Whole => P.Int, when Long_Whole => P.Big, when Truth => P.Flag);

   --  An instruction with a result.
   function Compute (P : in out Program; Operation : Unsigned_32; Kind : Shape; Operands : Word_List) return Value is
      Name : constant Id := New_Id (P);
   begin
      Put (P.Code, Operation, [Type_Of (P, Kind), Name] & Operands);
      return (Name, Kind);
   end Compute;

   --  An instruction of the extended set GLSL.std.450.
   function Extended (P : in out Program; Number : Unsigned_32; Kind : Shape; Operands : Word_List) return Value is
     (Compute (P, 12, Kind, [P.Extended, Number] & Operands));

   procedure Check (Item : Value; Kind : Shape) is
   begin
      if Item.Name = 0 or else Item.Kind /= Kind then
         raise Program_Error with "a value of another kind is needed: " & Kind'Image;
      end if;
   end Check;

   function Two (P : in out Program; Operation : Unsigned_32; Kind, Result : Shape; A, B : Value) return Value is
   begin
      Check (A, Kind);
      Check (B, Kind);
      return Compute (P, Operation, Result, [A.Name, B.Name]);
   end Two;

   function Constant_Of (P : in out Program; Item : Long_Long_Integer; Kind : Shape) return Value is
      Bits : constant Unsigned_64 := Unsigned_64'Mod (Item);
      Low  : constant Unsigned_32 := Unsigned_32 (Bits and 16#FFFF_FFFF#);
      Name : Id;
   begin
      for C of P.Constants loop
         if C.Item = Item and then C.Kind = Kind then
            return (C.Name, Kind);
         end if;
      end loop;
      Name := New_Id (P);
      if Kind = Long_Whole then
         Put (P.Kinds, 43, [P.Big, Name, Low, Unsigned_32 (Shift_Right (Bits, 32))]);
      else
         Put (P.Kinds, 43, [P.Int, Name, Low]);
      end if;
      P.Constants.Append (Constant_Entry'(Item, Kind, Name));
      return (Name, Kind);
   end Constant_Of;

   procedure Start (P : in out Program; Buffers : Positive; Side : Positive := 8) is
      Words, Block, To_Block : Id;
      Position : Id;
   begin
      P.Side := Side;
      P.Nothing := New_Id (P);
      P.Flag := New_Id (P);
      P.Int := New_Id (P);
      P.Big := New_Id (P);
      P.Triple := New_Id (P);
      P.Extended := New_Id (P);
      P.Main := New_Id (P);
      P.Function_Kind := New_Id (P);
      P.Place_Input := New_Id (P);
      P.To_Word := New_Id (P);
      P.To_Int := New_Id (P);
      P.To_Big := New_Id (P);
      Words := New_Id (P);
      Block := New_Id (P);
      To_Block := New_Id (P);
      Position := New_Id (P);

      --  OpDecorate: ArrayStride 4, Block, Offset 0, BuiltIn GlobalInvocationId.
      Put (P.Marks, 71, [Words, 6, 4]);
      Put (P.Marks, 71, [Block, 2]);
      Put (P.Marks, 72, [Block, 0, 35, 0]);
      Put (P.Marks, 71, [P.Place_Input, 11, 28]);

      Put (P.Kinds, 19, [1 => P.Nothing]);
      Put (P.Kinds, 20, [1 => P.Flag]);
      Put (P.Kinds, 21, [P.Int, 32, 1]);
      Put (P.Kinds, 21, [P.Big, 64, 1]);
      Put (P.Kinds, 23, [P.Triple, P.Int, 3]);
      Put (P.Kinds, 33, [P.Function_Kind, P.Nothing]);
      Put (P.Kinds, 32, [Position, Input_Class, P.Triple]);
      Put (P.Kinds, 59, [Position, P.Place_Input, Input_Class]);
      Put (P.Kinds, 32, [P.To_Int, Local_Class, P.Int]);
      Put (P.Kinds, 32, [P.To_Big, Local_Class, P.Big]);
      Put (P.Kinds, 29, [Words, P.Int]);
      Put (P.Kinds, 30, [Block, Words]);
      Put (P.Kinds, 32, [To_Block, Buffer_Class, Block]);
      Put (P.Kinds, 32, [P.To_Word, Buffer_Class, P.Int]);
      for K in 0 .. Buffers - 1 loop
         P.Buffers (K) := New_Id (P);
         Put (P.Kinds, 59, [To_Block, P.Buffers (K), Buffer_Class]);
         --  DescriptorSet 0 and Binding K.
         Put (P.Marks, 71, [P.Buffers (K), 34, 0]);
         Put (P.Marks, 71, [P.Buffers (K), 33, Unsigned_32 (K)]);
      end loop;
      declare
         Whole_Place : constant Id := New_Id (P);
      begin
         Put (P.Code, 61, [P.Triple, Whole_Place, P.Place_Input]);
         P.X := Compute (P, 81, Whole, [Whole_Place, 0]);
         P.Y := Compute (P, 81, Whole, [Whole_Place, 1]);
      end;
   end Start;

   procedure Finish (P : in out Program; Words : out Word_Vectors.Vector) is
      Label : constant Id := New_Id (P);
   begin
      if not P.Blocks.Is_Empty then
         raise Program_Error with "a block has not ended";
      end if;
      Words.Clear;
      --  Magic number, version 1.3, no registered generator, bound, schema.
      Words.Append (16#0723_0203#);
      Words.Append (16#0001_0300#);
      Words.Append (0);
      Words.Append (P.Last + 1);
      Words.Append (0);
      --  Capabilities Shader and Int64; the extended set; Logical addressing with the GLSL450 memory model.
      Put (Words, 17, [1 => 1]);
      Put (Words, 17, [1 => 11]);
      Put (Words, 11, [P.Extended] & Text ("GLSL.std.450"));
      Put (Words, 14, [0, 1]);
      --  A GLCompute entry point, and its LocalSize.
      Put (Words, 15, [5, P.Main] & Text ("main") & [P.Place_Input]);
      Put (Words, 16, [P.Main, 17, Unsigned_32 (P.Side), Unsigned_32 (P.Side), 1]);
      Words.Append (P.Marks);
      Words.Append (P.Kinds);
      Put (Words, 54, [P.Nothing, P.Main, 0, P.Function_Kind]);
      Put (Words, 248, [1 => Label]);
      Words.Append (P.Locals);
      Words.Append (P.Code);
      Put (Words, 253, None);
      Put (Words, 56, None);
   end Finish;

   function Column (P : Program) return Value is (P.X);
   function Row (P : Program) return Value is (P.Y);

   function Number (P : in out Program; Item : Integer) return Value is
     (Constant_Of (P, Long_Long_Integer (Item), Whole));
   function Long_Number (P : in out Program; Item : Long_Long_Integer) return Value is
     (Constant_Of (P, Item, Long_Whole));

   --  The place of a word in a buffer.
   function Place (P : in out Program; Buffer : Natural; Index : Value) return Id is
      Zero : constant Value := Number (P, 0);
      Name : constant Id := New_Id (P);
   begin
      Check (Index, Whole);
      Put (P.Code, 65, [P.To_Word, Name, P.Buffers (Buffer), Zero.Name, Index.Name]);
      return Name;
   end Place;

   function Load (P : in out Program; Buffer : Natural; Index : Value) return Value is
      Where : constant Id := Place (P, Buffer, Index);
   begin
      return Compute (P, 61, Whole, [1 => Where]);
   end Load;

   procedure Store (P : in out Program; Buffer : Natural; Index : Value; Item : Value) is
      Where : constant Id := Place (P, Buffer, Index);
   begin
      Check (Item, Whole);
      Put (P.Code, 62, [Where, Item.Name]);
   end Store;

   function Add (P : in out Program; A, B : Value) return Value is (Two (P, 128, Whole, Whole, A, B));
   function Subtract (P : in out Program; A, B : Value) return Value is (Two (P, 130, Whole, Whole, A, B));
   function Multiply (P : in out Program; A, B : Value) return Value is (Two (P, 132, Whole, Whole, A, B));
   function Both (P : in out Program; A, B : Value) return Value is (Two (P, 199, Whole, Whole, A, B));
   function Either (P : in out Program; A, B : Value) return Value is (Two (P, 197, Whole, Whole, A, B));
   function Up (P : in out Program; A, Bits : Value) return Value is (Two (P, 196, Whole, Whole, A, Bits));
   function Down (P : in out Program; A, Bits : Value) return Value is (Two (P, 195, Whole, Whole, A, Bits));
   function Down_Bits (P : in out Program; A, Bits : Value) return Value is (Two (P, 194, Whole, Whole, A, Bits));
   function Least (P : in out Program; A, B : Value) return Value is
     (Extended (P, 39, Whole, [A.Name, B.Name]));
   function Most (P : in out Program; A, B : Value) return Value is
     (Extended (P, 42, Whole, [A.Name, B.Name]));
   function Highest_Bit (P : in out Program; A : Value) return Value is
     (Extended (P, 75, Whole, [1 => A.Name]));

   function Long (P : in out Program; A : Value) return Value is
   begin
      Check (A, Whole);
      return Compute (P, 114, Long_Whole, [1 => A.Name]);
   end Long;

   function Short (P : in out Program; A : Value) return Value is
   begin
      Check (A, Long_Whole);
      return Compute (P, 114, Whole, [1 => A.Name]);
   end Short;

   function Long_Add (P : in out Program; A, B : Value) return Value is
     (Two (P, 128, Long_Whole, Long_Whole, A, B));
   function Long_Subtract (P : in out Program; A, B : Value) return Value is
     (Two (P, 130, Long_Whole, Long_Whole, A, B));
   function Long_Multiply (P : in out Program; A, B : Value) return Value is
     (Two (P, 132, Long_Whole, Long_Whole, A, B));
   function Long_Quotient (P : in out Program; A, B : Value) return Value is
     (Two (P, 135, Long_Whole, Long_Whole, A, B));

   function Long_Down (P : in out Program; A : Value; Bits : Natural) return Value is
      Shift : constant Value := Number (P, Bits);
   begin
      Check (A, Long_Whole);
      return Compute (P, 195, Long_Whole, [A.Name, Shift.Name]);
   end Long_Down;

   --  The extended set need not know 64 bits, so that these compare and choose.
   function Long_Least (P : in out Program; A, B : Value) return Value is
      Smaller : constant Value := Two (P, 177, Long_Whole, Truth, A, B);
   begin
      return Choose (P, Smaller, A, B);
   end Long_Least;

   function Long_Most (P : in out Program; A, B : Value) return Value is
      Smaller : constant Value := Two (P, 177, Long_Whole, Truth, A, B);
   begin
      return Choose (P, Smaller, B, A);
   end Long_Most;

   function Equal (P : in out Program; A, B : Value) return Value is (Two (P, 170, Whole, Truth, A, B));
   function Less (P : in out Program; A, B : Value) return Value is (Two (P, 177, Whole, Truth, A, B));

   function Choose (P : in out Program; Condition, Yes, No : Value) return Value is
   begin
      Check (Condition, Truth);
      Check (No, Yes.Kind);
      return Compute (P, 169, Yes.Kind, [Condition.Name, Yes.Name, No.Name]);
   end Choose;

   function Declare_Variable (P : in out Program; Is_Long : Boolean := False) return Variable is
      Name : constant Id := New_Id (P);
   begin
      Put (P.Locals, 59, [(if Is_Long then P.To_Big else P.To_Int), Name, Local_Class]);
      return (Name, (if Is_Long then Long_Whole else Whole));
   end Declare_Variable;

   function Get (P : in out Program; Item : Variable) return Value is (Compute (P, 61, Item.Kind, [1 => Item.Name]));

   procedure Set (P : in out Program; Item : Variable; To : Value) is
   begin
      Check (To, Item.Kind);
      Put (P.Code, 62, [Item.Name, To.Name]);
   end Set;

   procedure Begin_If (P : in out Program; Condition : Value) is
      Within : constant Id := New_Id (P);
      Merge  : constant Id := New_Id (P);
   begin
      Check (Condition, Truth);
      Put (P.Code, 247, [Merge, 0]);
      Put (P.Code, 250, [Condition.Name, Within, Merge]);
      Put (P.Code, 248, [1 => Within]);
      P.Blocks.Append (Open_Block'(Merge => Merge, others => <>));
   end Begin_If;

   procedure End_If (P : in out Program) is
      Block : constant Open_Block := P.Blocks.Last_Element;
   begin
      if Block.Head /= 0 then
         raise Program_Error with "a loop has not ended";
      end if;
      P.Blocks.Delete_Last;
      Put (P.Code, 249, [1 => Block.Merge]);
      Put (P.Code, 248, [1 => Block.Merge]);
   end End_If;

   procedure Begin_Loop (P : in out Program; Count : Value; Index : out Value) is
      Block  : Open_Block;
      Test   : constant Id := New_Id (P);
      Within : constant Id := New_Id (P);
      Going  : Value;
   begin
      Check (Count, Whole);
      Block.Head := New_Id (P);
      Block.Merge := New_Id (P);
      Block.Next := New_Id (P);
      Block.Counter := Declare_Variable (P);
      Set (P, Block.Counter, Number (P, 0));
      Put (P.Code, 249, [1 => Block.Head]);
      Put (P.Code, 248, [1 => Block.Head]);
      Put (P.Code, 246, [Block.Merge, Block.Next, 0]);
      Put (P.Code, 249, [1 => Test]);
      Put (P.Code, 248, [1 => Test]);
      Index := Get (P, Block.Counter);
      Going := Less (P, Index, Count);
      Put (P.Code, 250, [Going.Name, Within, Block.Merge]);
      Put (P.Code, 248, [1 => Within]);
      P.Blocks.Append (Block);
   end Begin_Loop;

   procedure End_Loop (P : in out Program) is
      Block : constant Open_Block := P.Blocks.Last_Element;
   begin
      if Block.Head = 0 then
         raise Program_Error with "a condition has not ended";
      end if;
      P.Blocks.Delete_Last;
      Put (P.Code, 249, [1 => Block.Next]);
      Put (P.Code, 248, [1 => Block.Next]);
      Set (P, Block.Counter, Add (P, Get (P, Block.Counter), Number (P, 1)));
      Put (P.Code, 249, [1 => Block.Head]);
      Put (P.Code, 248, [1 => Block.Merge]);
   end End_Loop;

end Shader_Assembler;
