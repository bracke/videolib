package body Videolib.Internal.Codecs.MPEG4_Tables is

   --  Fill the entries of every bit pattern that starts with a code. A code of length 0 does not exist.
   procedure Fill (Target : in out Symbol_Lookup; Words : Word_List; Bits : Positive) is
   begin
      for Symbol in Words'Range loop
         if Words (Symbol).Length > 0 then
            declare
               Spare : constant Natural := Bits - Words (Symbol).Length;
               First : constant Unsigned_32 := Shift_Left (Unsigned_32 (Words (Symbol).Code), Spare);
            begin
               for I in First .. First + Shift_Left (Unsigned_32 (1), Spare) - 1 loop
                  Target (I) := (Unsigned_8 (Symbol), Unsigned_8 (Words (Symbol).Length));
               end loop;
            end;
         end if;
      end loop;
   end Fill;

   procedure Fill (Target : in out Event_Table; Events : Event_List; Bits : Positive) is
   begin
      for E of Events loop
         declare
            Spare : constant Natural := Bits - E.Length;
            First : constant Unsigned_32 := Shift_Left (Unsigned_32 (E.Code), Spare);
         begin
            for I in First .. First + Shift_Left (Unsigned_32 (1), Spare) - 1 loop
               Target.Codes (I) := (Unsigned_8 (E.Run), Unsigned_8 (E.Level), Unsigned_8 (E.Length), E.Last);
            end loop;
            if E.Level > 0 then
               Target.Max_Level (E.Last, E.Run) := Natural'Max (Target.Max_Level (E.Last, E.Run), E.Level);
               Target.Max_Run (E.Last, E.Level) := Natural'Max (Target.Max_Run (E.Last, E.Level), E.Run);
            end if;
         end;
      end loop;
   end Fill;

begin
   Fill (Intra_Type_Lookup, Intra_Types, 9);
   Fill (Inter_Type_Lookup, Inter_Types, 13);
   Fill (Pattern_Lookup, Luma_Patterns, 6);
   Fill (Vector_Lookup, Vector_Magnitudes, 12);
   Fill (Luma_Size_Lookup, Luma_DC_Sizes, 11);
   Fill (Chroma_Size_Lookup, Chroma_DC_Sizes, 12);
   Fill (Inter_Table, Inter_Events, 12);
   Fill (Intra_Table, Intra_Events, 12);
   Fill (Advanced_Table, Advanced_Events, 12);
   Fill (Reversible_Inter_Table, Reversible_Inter_Events, 15);
   Fill (Reversible_Intra_Table, Reversible_Intra_Events, 15);
end Videolib.Internal.Codecs.MPEG4_Tables;
