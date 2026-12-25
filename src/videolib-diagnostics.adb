with Ada.Characters.Handling;

package body Videolib.Diagnostics is

   --  The longest prefix of Text of at most Max bytes that does not end inside a UTF-8 sequence.
   function UTF8_Prefix_Length (Text : String; Max : Natural) return Natural is
      Last : Natural := Natural'Min (Text'Length, Max);
   begin
      if Last = Text'Length then
         return Last;
      end if;
      --  Back off continuation bytes (2#10xxxxxx#) so the cut falls before a lead byte.
      while Last > 0
        and then Character'Pos (Text (Text'First + Last)) in 16#80# .. 16#BF#
      loop
         Last := Last - 1;
      end loop;
      return Last;
   end UTF8_Prefix_Length;

   function Make
     (Code     : Diagnostic_Code;
      Severity : Severity_Level := Error;
      Detail   : String := "";
      Offset   : Long_Long_Integer := -1;
      Track    : Track_Id := No_Track) return Diagnostic
   is
      Result : Diagnostic;
      Length : constant Natural := UTF8_Prefix_Length (Detail, Max_Detail);
   begin
      Result.Code := Code;
      Result.Severity := Severity;
      Result.Track := Track;
      if Offset >= 0 then
         Result.Offset_Known := True;
         Result.Offset := Byte_Count (Offset);
      end if;
      Result.Length := Length;
      Result.Detail (1 .. Length) := Detail (Detail'First .. Detail'First + Length - 1);
      return Result;
   end Make;

   procedure Add (List : in out Diagnostic_List; Item : Diagnostic) is
   begin
      if List.Count < Max_Diagnostics then
         List.Count := List.Count + 1;
         List.Items (List.Count) := Item;
      elsif List.Dropped < Natural_64'Last then
         List.Dropped := List.Dropped + 1;
      end if;
   end Add;

   procedure Add
     (List     : in out Diagnostic_List;
      Code     : Diagnostic_Code;
      Severity : Severity_Level := Error;
      Detail   : String := "";
      Offset   : Long_Long_Integer := -1;
      Track    : Track_Id := No_Track) is
   begin
      Add (List, Make (Code, Severity, Detail, Offset, Track));
   end Add;

   function Contains (List : Diagnostic_List; Code : Diagnostic_Code) return Boolean is
     (for some I in 1 .. List.Count => List.Items (I).Code = Code);

   function Code_Image (Code : Diagnostic_Code) return String is
     (Ada.Characters.Handling.To_Lower (Diagnostic_Code'Image (Code)));

end Videolib.Diagnostics;
