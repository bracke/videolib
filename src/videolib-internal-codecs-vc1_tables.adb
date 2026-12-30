package body Videolib.Internal.Codecs.VC1_Tables is

   use MPEG4_Bits;

   --  The codes of high rates, and what their longest levels and runs are.
   type High_Rate_Set is record
      Intra, Inter : Limit_Table := [others => [others => 0]];
   end record;
   High_Levels, High_Runs : High_Rate_Set;

   High_Intra_Book : Code_Book (High_Rate_Intra_Events'Length);
   High_Inter_Book : Code_Book (High_Rate_Inter_Events'Length);

   procedure Fill
     (Book : in out Code_Book; Events : Long_Event_List; Levels : in out Limit_Table; Runs : in out Limit_Table)
   is
      Codes : Code_List (Events'Range);
   begin
      for K in Events'Range loop
         declare
            E : Long_Event renames Events (K);
         begin
            Codes (K) := (E.Code, E.Length);
            if E.Level > 0 then
               Levels (E.Last, E.Run) := Natural'Max (Levels (E.Last, E.Run), E.Level);
               Runs (E.Last, E.Level) := Natural'Max (Runs (E.Last, E.Level), E.Run);
            end if;
         end;
      end loop;
      Fill (Book, Codes);
   end Fill;

   procedure Read_Long
     (S     : in out Bit_Source;
      Book  : Code_Book;
      List  : Long_Event_List;
      Run   : out Block_Position;
      Level : out Block_Position;
      Last  : out Boolean;
      Valid : in out Boolean)
   is
      Symbol : Natural;
   begin
      Read_Code (S, Book, Symbol, Valid);
      if Valid then
         Run := List (Symbol).Run;
         Level := List (Symbol).Level;
         Last := List (Symbol).Last;
      else
         Run := 0;
         Level := 1;
         Last := True;
      end if;
   end Read_Long;

   procedure Read_Short
     (S     : in out Bit_Source;
      Table : Event_Table;
      Bits  : Positive;
      Run   : out Block_Position;
      Level : out Block_Position;
      Last  : out Boolean;
      Valid : in out Boolean)
   is
      Item : constant Event_Entry := Table.Codes (Peek (S, Bits));
   begin
      Run := Natural (Item.Run);
      Level := Natural (Item.Level);
      Last := Item.Last;
      Skip (S, Natural (Item.Length));
      if Item.Length = 0 or else S.Overrun then
         Level := 1;
         Last := True;
         Valid := False;
      end if;
   end Read_Short;

   procedure Read_Event
     (S     : in out MPEG4_Bits.Bit_Source;
      Set   : Event_Set;
      Run   : out Block_Position;
      Level : out Block_Position;
      Last  : out Boolean;
      Valid : in out Boolean) is
   begin
      case Set is
         when High_Rate_Intra =>
            Read_Long (S, High_Intra_Book, High_Rate_Intra_Events, Run, Level, Last, Valid);
         when High_Rate_Inter =>
            Read_Long (S, High_Inter_Book, High_Rate_Inter_Events, Run, Level, Last, Valid);
         when High_Motion_Intra =>
            Read_Short (S, High_Intra_Table, 15, Run, Level, Last, Valid);
         when High_Motion_Inter =>
            Read_Short (S, High_Inter_Table, 15, Run, Level, Last, Valid);
         when Low_Motion_Intra =>
            Read_Short (S, Low_Intra_Table, 15, Run, Level, Last, Valid);
         when Low_Motion_Inter =>
            Read_Short (S, Low_Inter_Table, 15, Run, Level, Last, Valid);
         when Mid_Rate_Intra =>
            Read_Short (S, Intra_Table, 12, Run, Level, Last, Valid);
         when Mid_Rate_Inter =>
            Read_Short (S, Inter_Table, 12, Run, Level, Last, Valid);
      end case;
   end Read_Event;

   function Max_Level (Set : Event_Set; Last : Boolean; Run : Block_Position) return Natural is
     (case Set is
         when High_Rate_Intra   => High_Levels.Intra (Last, Run),
         when High_Rate_Inter   => High_Levels.Inter (Last, Run),
         when High_Motion_Intra => High_Intra_Table.Max_Level (Last, Run),
         when High_Motion_Inter => High_Inter_Table.Max_Level (Last, Run),
         when Low_Motion_Intra  => Low_Intra_Table.Max_Level (Last, Run),
         when Low_Motion_Inter  => Low_Inter_Table.Max_Level (Last, Run),
         when Mid_Rate_Intra    => Intra_Table.Max_Level (Last, Run),
         when Mid_Rate_Inter    => Inter_Table.Max_Level (Last, Run));

   function Max_Run (Set : Event_Set; Last : Boolean; Level : Block_Position) return Natural is
     (case Set is
         when High_Rate_Intra   => High_Runs.Intra (Last, Level),
         when High_Rate_Inter   => High_Runs.Inter (Last, Level),
         when High_Motion_Intra => High_Intra_Table.Max_Run (Last, Level),
         when High_Motion_Inter => High_Inter_Table.Max_Run (Last, Level),
         when Low_Motion_Intra  => Low_Intra_Table.Max_Run (Last, Level),
         when Low_Motion_Inter  => Low_Inter_Table.Max_Run (Last, Level),
         when Mid_Rate_Intra    => Intra_Table.Max_Run (Last, Level),
         when Mid_Rate_Inter    => Inter_Table.Max_Run (Last, Level));

begin
   for K in Four_Vector_Patterns'Range loop
      Fill (Four_Vector_Pattern_Books (K), Four_Vector_Patterns (K));
   end loop;
   for K in Two_Vector_Patterns'Range loop
      Fill (Two_Vector_Pattern_Books (K), Two_Vector_Patterns (K));
   end loop;
   for K in Interlaced_Patterns'Range loop
      Fill (Interlaced_Pattern_Books (K), Interlaced_Patterns (K));
   end loop;
   for K in Two_Field_Vectors'Range loop
      Fill (Two_Field_Vector_Books (K), Two_Field_Vectors (K));
   end loop;
   for K in One_Field_Vectors'Range loop
      Fill (One_Field_Vector_Books (K), One_Field_Vectors (K));
   end loop;
   for K in Mixed_Modes'Range loop
      Fill (Mixed_Mode_Books (K), Mixed_Modes (K));
   end loop;
   for K in Single_Modes'Range loop
      Fill (Single_Mode_Books (K), Single_Modes (K));
   end loop;
   for K in Four_Vector_Modes'Range loop
      Fill (Four_Vector_Mode_Books (K), Four_Vector_Modes (K));
   end loop;
   for K in Two_Vector_Modes'Range loop
      Fill (Two_Vector_Mode_Books (K), Two_Vector_Modes (K));
   end loop;
   for K in Patterns'Range loop
      Fill (Pattern_Books (K), Patterns (K));
   end loop;
   for K in Vectors'Range loop
      Fill (Vector_Books (K), Vectors (K));
   end loop;
   for K in Macroblock_Transforms'Range loop
      Fill (Macroblock_Transform_Books (K), Macroblock_Transforms (K));
   end loop;
   for K in Block_Transforms'Range loop
      Fill (Block_Transform_Books (K), Block_Transforms (K));
   end loop;
   for K in Part_Patterns'Range loop
      Fill (Part_Pattern_Books (K), Part_Patterns (K));
   end loop;
   Fill (High_Intra_Book, High_Rate_Intra_Events, High_Levels.Intra, High_Runs.Intra);
   Fill (High_Inter_Book, High_Rate_Inter_Events, High_Levels.Inter, High_Runs.Inter);
end Videolib.Internal.Codecs.VC1_Tables;
