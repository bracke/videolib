package body Videolib.Internal.Codecs.MPEG2_Tables is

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

   procedure Fill (Target : in out Event_Table; Code : Unsigned_16; Item : Event) is
      Length : constant Positive := Positive (Item.Length);
   begin
      if Length <= 6 or else Shift_Right (Code, Length - 6) > 0 then
         declare
            Spare : constant Natural := Short_Bits - Length;
            First : constant Unsigned_32 := Shift_Left (Unsigned_32 (Code), Spare);
         begin
            Target.Short (First .. First + Shift_Left (Unsigned_32 (1), Spare) - 1) := [others => Item];
         end;
      else
         declare
            Spare : constant Natural := 6 + Long_Bits - Length;
            First : constant Unsigned_32 := Shift_Left (Unsigned_32 (Code), Spare);
         begin
            Target.Long (First .. First + Shift_Left (Unsigned_32 (1), Spare) - 1) := [others => Item];
         end;
      end if;
   end Fill;

   procedure Fill (Target : in out Event_Table; Events : Event_List; Last : Code_Word) is
   begin
      for E of Events loop
         Fill (Target, E.Code, (Unsigned_8 (E.Run), Unsigned_8 (E.Level), Unsigned_8 (E.Length)));
      end loop;
      Fill (Target, Last.Code, (End_Run, 0, Unsigned_8 (Last.Length)));
      Fill (Target, Escape.Code, (Escape_Run, 0, Unsigned_8 (Escape.Length)));
   end Fill;

begin
   Fill (Address_Lookup, Address_Words, Address_Bits);
   Fill (Pattern_Lookup, Pattern_Words, Pattern_Bits);
   Fill (Motion_Lookup, Motion_Words, Motion_Bits);
   Fill (Luma_Size_Lookup, Luma_Size_Words, Luma_Size_Bits);
   Fill (Chroma_Size_Lookup, Chroma_Size_Words, Chroma_Size_Bits);
   Fill (Zero_Table, Zero_Events, Zero_End);
   Fill (One_Table, One_Events, One_End);
end Videolib.Internal.Codecs.MPEG2_Tables;
