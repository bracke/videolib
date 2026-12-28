with Ada.Characters.Handling;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Strings.Fixed;
with Ada.Unchecked_Deallocation;
with Textrender.Font_Faces;

package body Videolib.Internal.Font_Sets is

   use type Fonts.Load_Result;
   use type Ada.Directories.File_Kind;
   use type Byte;
   use type Byte_Offset;

   function Lower (Text : String) return String renames Ada.Characters.Handling.To_Lower;

   function Has (Text, Part : String) return Boolean is (Ada.Strings.Fixed.Index (Text, Part) > 0);

   --  No more faces than this are kept, nor folders opened this deep.
   Max_Faces : constant := 20_000;
   Max_Depth : constant := 8;

   procedure Free is new Ada.Unchecked_Deallocation (Fonts.Font, Font_Access);

   --  Textrender checks most of a font but may still raise Constraint_Error on numbers that lead nowhere. Such a
   --  font is not used any more.
   procedure Give_Up (Item : in out Font_Set; Id : Face_Id) is
      F : Face renames Item.Faces.Reference (Id);
   begin
      if F.Font /= null then
         Fonts.Reset (F.Font.all);
         Free (F.Font);
      end if;
      F.Failed := True;
   end Give_Up;

   overriding procedure Finalize (Item : in out Font_Set) is
   begin
      for F of Item.Faces loop
         if F.Font /= null then
            Fonts.Reset (F.Font.all);
            Free (F.Font);
         end if;
      end loop;
      Item.Faces.Clear;
      Item.Found.Clear;
   end Finalize;

   procedure Name_It (Item : in out Face; Family, Style, Full : String) is
      Look : constant String := Lower (Style);
   begin
      Item.Family := To_Unbounded_String (Lower (Family));
      Item.Full := To_Unbounded_String (Lower (Full));
      Item.Bold :=
        (Has (Look, "bold") and then not Has (Look, "semibold") and then not Has (Look, "demibold"))
        or else Has (Look, "black") or else Has (Look, "heavy");
      Item.Italic := Has (Look, "italic") or else Has (Look, "oblique");
      Item.Plain := not (Has (Look, "light") or else Has (Look, "thin") or else Has (Look, "medium")
                         or else Has (Look, "cond") or else Has (Look, "black") or else Has (Look, "heavy")
                         or else Has (Look, "semi") or else Has (Look, "demi") or else Has (Look, "extra")
                         or else Has (Look, "narrow") or else Has (Look, "ultra"));
   end Name_It;

   ------------------------------------------------------------------------------------------------------------
   --  Fonts in memory

   --  A name of a loaded font, in ASCII with "?" for others; those of Windows come before those of the Macintosh.
   function Name_Of (Font : Fonts.Font; Id : Natural) return String is
      Table  : constant Natural := Fonts.Table_Offset (Font, "name");
      Length : constant Natural := Fonts.Table_Length (Font, "name");
      Result : Unbounded_String;
   begin
      if Table = 0 or else Length < 6 or else not Fonts.Has_Bytes (Font, Table, Length) then
         return "";
      end if;
      for R in 0 .. Natural'Min (Fonts.U16 (Font, Table + 2), (Length - 6) / 12) - 1 loop
         declare
            Base  : constant Natural := Table + 6 + 12 * R;
            Wide  : constant Boolean := Fonts.U16 (Font, Base) /= 1;
            Bytes : constant Natural := Natural'Min (400, Fonts.U16 (Font, Base + 8));
            First : constant Natural := Fonts.U16 (Font, Table + 4) + Fonts.U16 (Font, Base + 10);
         begin
            if Fonts.U16 (Font, Base + 6) = Id and then First <= Length and then Bytes <= Length - First
              and then (Result = Null_Unbounded_String or else Fonts.U16 (Font, Base + 4) = 16#409#)
            then
               Result := Null_Unbounded_String;
               for I in 0 .. (if Wide then Bytes / 2 else Bytes) - 1 loop
                  declare
                     Code : constant Natural :=
                       (if Wide then Fonts.U16 (Font, Table + First + 2 * I)
                        else Fonts.Byte_At (Font, Table + First + I));
                  begin
                     Append (Result, (if Code in 32 .. 126 then Character'Val (Code) else '?'));
                  end;
               end loop;
            end if;
         end;
      end loop;
      return To_String (Result);
   end Name_Of;

   procedure Add_Memory (Item : in out Font_Set; Data : Byte_Array; Good : out Boolean) is
      New_Font : Font_Access;
   begin
      Good := False;
      for Index in 0 .. 63 loop
         exit when Item.Faces.Last_Index >= Max_Faces;
         New_Font := new Fonts.Font;
         if Fonts.Load_From_Memory (New_Font.all, Data, Index) /= Fonts.Loaded then
            Free (New_Font);
            exit;
         end if;
         declare
            New_Face : Face;
            Family_1 : constant String := Name_Of (New_Font.all, 1);
            Style_1  : constant String := Name_Of (New_Font.all, 2);
            Full_1   : constant String := Name_Of (New_Font.all, 4);
            Family_2 : constant String := Name_Of (New_Font.all, 16);
            Style_2  : constant String := Name_Of (New_Font.all, 17);
         begin
            Name_It (New_Face, Family_1, Style_1, Full_1);
            New_Face.Embedded := True;
            New_Face.Font := New_Font;
            Item.Faces.Append (New_Face);
            if Family_2 /= "" and then Family_2 /= Family_1 then
               --  Under both of its names; the font itself is loaded twice.
               New_Font := new Fonts.Font;
               if Fonts.Load_From_Memory (New_Font.all, Data, Index) = Fonts.Loaded then
                  Name_It (New_Face, Family_2, (if Style_2 = "" then Style_1 else Style_2), Full_1);
                  New_Face.Font := New_Font;
                  Item.Faces.Append (New_Face);
               else
                  Free (New_Font);
               end if;
            end if;
            Good := True;
         end;
         --  Only a collection has more: it begins with "ttcf".
         exit when Data'Length < 4 or else Data (Data'First) /= 16#74# or else Data (Data'First + 1) /= 16#74#
           or else Data (Data'First + 2) /= 16#63#;
      end loop;
      Item.Found.Clear;
   exception
      when Constraint_Error =>
         --  As in Give_Up; the faces before the damaged one stay.
         if New_Font /= null and then (for all F of Item.Faces => F.Font /= New_Font) then
            Fonts.Reset (New_Font.all);
            Free (New_Font);
         end if;
         Item.Found.Clear;
   end Add_Memory;

   ------------------------------------------------------------------------------------------------------------
   --  Fonts in folders

   procedure Add_Folder (Item : in out Font_Set; Path : String) is

      procedure Add_File (Name : String) is
         Total : constant Natural := Natural'Min (64, Fonts.Face_Count (Name));
      begin
         for Index in 0 .. Natural'Max (1, Total) - 1 loop
            exit when Item.Faces.Last_Index >= Max_Faces;
            declare
               D        : constant Textrender.Font_Faces.Face_Description :=
                 Textrender.Font_Faces.Describe (Name, Index);
               New_Face : Face;
            begin
               if D.Valid then
                  Name_It (New_Face, To_String (D.Family), To_String (D.Style), To_String (D.Full_Name));
                  New_Face.Path := To_Unbounded_String (Name);
                  New_Face.Index := Index;
                  New_Face.Mono := D.Fixed_Pitch;
                  Item.Faces.Append (New_Face);
               end if;
            end;
         end loop;
      end Add_File;

      package Names is new Ada.Containers.Vectors (Positive, Unbounded_String);
      package Name_Sorting is new Names.Generic_Sorting;

      procedure Look_In (Folder : String; Depth : Natural) is
         Search  : Ada.Directories.Search_Type;
         Found   : Ada.Directories.Directory_Entry_Type;
         Files   : Names.Vector;
         Folders : Names.Vector;
      begin
         Ada.Directories.Start_Search
           (Search, Folder, "",
            [Ada.Directories.Ordinary_File => True, Ada.Directories.Directory => True, others => False]);
         while Ada.Directories.More_Entries (Search) loop
            Ada.Directories.Get_Next_Entry (Search, Found);
            declare
               Name      : constant String := Ada.Directories.Simple_Name (Found);
               Extension : constant String := Lower (Ada.Directories.Extension (Name));
            begin
               if Ada.Directories.Kind (Found) = Ada.Directories.Directory then
                  if Name (Name'First) /= '.' then
                     Folders.Append (To_Unbounded_String (Ada.Directories.Full_Name (Found)));
                  end if;
               elsif Extension in "ttf" | "otf" | "ttc" | "otc" then
                  Files.Append (To_Unbounded_String (Ada.Directories.Full_Name (Found)));
               end if;
            end;
         end loop;
         Ada.Directories.End_Search (Search);
         --  In an order that does not depend on the file system.
         Name_Sorting.Sort (Files);
         Name_Sorting.Sort (Folders);
         for F of Files loop
            Add_File (To_String (F));
         end loop;
         if Depth < Max_Depth then
            for F of Folders loop
               Look_In (To_String (F), Depth + 1);
            end loop;
         end if;
      exception
         when Ada.Directories.Name_Error | Ada.Directories.Use_Error =>
            --  A folder that may not be read has no fonts for us.
            null;
      end Look_In;
   begin
      if Path /= "" and then Ada.Directories.Exists (Path)
        and then Ada.Directories.Kind (Path) = Ada.Directories.Directory
      then
         Look_In (Path, 0);
      end if;
      Item.Found.Clear;
   end Add_Folder;

   procedure Add_System_Folders (Item : in out Font_Set) is

      procedure Add_Under (Variable, Folder : String) is
      begin
         if Ada.Environment_Variables.Exists (Variable) and then Ada.Environment_Variables.Value (Variable) /= "" then
            Add_Folder (Item, Ada.Environment_Variables.Value (Variable) & Folder);
         end if;
      end Add_Under;
   begin
      if Ada.Environment_Variables.Exists ("WINDIR") then
         Add_Under ("WINDIR", "\Fonts");
         Add_Under ("LOCALAPPDATA", "\Microsoft\Windows\Fonts");
      else
         Add_Folder (Item, "/usr/share/fonts");
         Add_Folder (Item, "/usr/local/share/fonts");
         Add_Under ("HOME", "/.local/share/fonts");
         Add_Under ("HOME", "/.fonts");
         Add_Folder (Item, "/System/Library/Fonts");
         Add_Folder (Item, "/Library/Fonts");
         Add_Under ("HOME", "/Library/Fonts");
      end if;
   end Add_System_Folders;

   ------------------------------------------------------------------------------------------------------------
   --  Loading

   procedure Prepare (Item : in out Font_Set; Id : Face_Id) is
      F : Face renames Item.Faces.Reference (Id);
   begin
      if F.Font = null and then not F.Failed then
         F.Font := new Fonts.Font;
         if Fonts.Load_Mapped (F.Font.all, Fonts.Face_Path (To_String (F.Path), F.Index)) /= Fonts.Loaded then
            Free (F.Font);
            F.Failed := True;
         end if;
      end if;
      if F.Font /= null and then not F.Known then
         F.Known := True;
         declare
            Font  : Fonts.Font renames F.Font.all;
            OS_2  : constant Natural := Fonts.Table_Offset (Font, "OS/2");
            Post  : constant Natural := Fonts.Table_Offset (Font, "post");
            Up    : Integer := Fonts.Ascent (Font);
            Down  : Integer := -Fonts.Descent (Font);
         begin
            F.Sizes.Per_Em := Fonts.Units_Per_Em (Font);
            F.Sizes.Underline_At := -F.Sizes.Per_Em / 10;
            F.Sizes.Underline_Thickness := F.Sizes.Per_Em / 20;
            F.Sizes.Strike_At := F.Sizes.Per_Em / 4;
            F.Sizes.Strike_Thickness := F.Sizes.Per_Em / 20;
            if OS_2 > 0 and then Fonts.Has_Bytes (Font, OS_2, 78) then
               F.Sizes.Strike_Thickness := Fonts.I16 (Font, OS_2 + 26);
               F.Sizes.Strike_At := Fonts.I16 (Font, OS_2 + 28);
               --  The heights that Windows, and so SubStation Alpha, gives a line.
               if Fonts.I16 (Font, OS_2 + 74) + Fonts.I16 (Font, OS_2 + 76) /= 0 then
                  Up := Fonts.I16 (Font, OS_2 + 74);
                  Down := Fonts.I16 (Font, OS_2 + 76);
               end if;
            end if;
            if Post > 0 and then Fonts.Has_Bytes (Font, Post, 12) then
               F.Sizes.Underline_At := Fonts.I16 (Font, Post + 8);
               F.Sizes.Underline_Thickness := Fonts.I16 (Font, Post + 10);
            end if;
            if Up + Down <= 0 then
               Up := F.Sizes.Per_Em;
               Down := 0;
            end if;
            F.Sizes.Up := Natural (Integer'Max (0, Up));
            F.Sizes.Down := Natural (Integer'Max ((if Up > 0 then 0 else 1), Down));
         end;
      end if;
   end Prepare;

   function Usable (Item : in out Font_Set; Id : Face_Id) return Boolean is
   begin
      if Id not in 1 .. Item.Faces.Last_Index then
         return False;
      end if;
      begin
         Prepare (Item, Id);
      exception
         when Constraint_Error =>
            Give_Up (Item, Id);
      end;
      return Item.Faces (Id).Font /= null;
   end Usable;

   function Measures_Of (Item : in out Font_Set; Face : Face_Id) return Measures is
     (if Usable (Item, Face) then Item.Faces (Face).Sizes else (others => <>));

   procedure Use_Font
     (Item : in out Font_Set; Face : Face_Id; Process : not null access procedure (Font : Fonts.Font)) is
   begin
      if Usable (Item, Face) then
         Process (Item.Faces (Face).Font.all);
      end if;
   exception
      when Constraint_Error =>
         Give_Up (Item, Face);
   end Use_Font;

   ------------------------------------------------------------------------------------------------------------
   --  Finding

   --  Families that stand for one another, the best first, separated by "|".
   function Relatives (Family : String) return String is
     (if Family in "sans-serif" | "sans" | "system-ui" | "default" | "proportionalsansserif" then
        "dejavu sans|noto sans|liberation sans|arial|helvetica neue|helvetica|segoe ui|freesans|ubuntu"
      elsif Family in "serif" | "proportionalserif" then
        "dejavu serif|noto serif|liberation serif|times new roman|times|freeserif|georgia"
      elsif Family in "monospace" | "monospacesansserif" | "monospaceserif" then
        "dejavu sans mono|noto sans mono|liberation mono|courier new|consolas|menlo|courier|freemono"
      elsif Family = "cursive" then
        "comic sans ms|comic neue|apple chancery|zapfino|tex gyre chorus|z003|urw chancery l"
      elsif Family = "fantasy" then "impact|papyrus|anton"
      elsif Family in "arial" | "helvetica" | "helvetica neue" | "tahoma" | "verdana" | "segoe ui" | "calibri" then
        "arial|helvetica|liberation sans|carlito|dejavu sans|noto sans|freesans"
      elsif Family in "times new roman" | "times" | "georgia" | "cambria" then
        "times new roman|times|liberation serif|caladea|dejavu serif|noto serif|freeserif"
      elsif Family in "courier new" | "courier" | "consolas" | "menlo" | "lucida console" then
        "courier new|courier|liberation mono|dejavu sans mono|noto sans mono|freemono"
      else "");

   function Best_Of (Item : in out Font_Set; Family : String; Bold, Italic : Boolean) return Face_Id is
      Best       : Face_Id := 0;
      Best_Score : Natural := 0;
      Score      : Natural;
   begin
      if Family = "" then
         return 0;
      end if;
      for Id in 1 .. Item.Faces.Last_Index loop
         declare
            F : Face renames Item.Faces.Reference (Id);
         begin
            if F.Family = Family or else F.Full = Family then
               Score := 1
                 + (if F.Bold = Bold then 8 else 0) + (if F.Italic = Italic then 4 else 0)
                 + (if F.Plain then 16 else 0) + (if F.Embedded then 2 else 0)
                 + (if F.Family /= Family then 24 else 0);
               if Score > Best_Score then
                  Best_Score := Score;
                  Best := Id;
               end if;
            end if;
         end;
      end loop;
      return (if Best > 0 and then Usable (Item, Best) then Best else 0);
   end Best_Of;

   function Find_Family (Item : in out Font_Set; Family : String; Bold, Italic : Boolean) return Face_Id is
      Result : Face_Id := Best_Of (Item, Family, Bold, Italic);
      Others_Of : constant String := Relatives (Family) & "|";
      First  : Positive := 1;
   begin
      for I in Others_Of'Range loop
         exit when Result > 0;
         if Others_Of (I) = '|' then
            Result := Best_Of (Item, Others_Of (First .. I - 1), Bold, Italic);
            First := I + 1;
         end if;
      end loop;
      return Result;
   end Find_Family;

   function Find
     (Item     : in out Font_Set;
      Family   : String;
      Fallback : String;
      Bold     : Boolean;
      Italic   : Boolean) return Face_Id
   is
      Name   : constant String := Lower (Family);
      Result : Face_Id := Find_Family (Item, Name, Bold, Italic);
   begin
      if Result = 0 then
         Result := Find_Family (Item, Lower (Fallback), Bold, Italic);
      end if;
      if Result = 0 then
         Result := Find_Family (Item, "sans-serif", Bold, Italic);
      end if;
      for Id in 1 .. Item.Faces.Last_Index loop
         exit when Result > 0;
         if Usable (Item, Id) then
            Result := Id;
         end if;
      end loop;
      return Result;
   end Find;

   function Has_Code (Item : in out Font_Set; Id : Face_Id; Code : Code_Point) return Boolean is
   begin
      return Usable (Item, Id) and then Fonts.Has_Glyph (Item.Faces (Id).Font.all, Code)
        and then not Fonts.Is_Bitmap_Only (Item.Faces (Id).Font.all);
   exception
      when Constraint_Error =>
         Give_Up (Item, Id);
         return False;
   end Has_Code;

   function Find_For
     (Item : in out Font_Set; Preferred : Face_Id; Code : Code_Point; Bold, Italic : Boolean) return Face_Id
   is
      Asked  : constant Query := (Code, Preferred, Bold, Italic);
      Place  : Answers.Cursor;
      Result : Face_Id := 0;

      procedure Try (Id : Face_Id) is
      begin
         if Result = 0 and then Id > 0 and then Has_Code (Item, Id, Code) then
            Result := Id;
         end if;
      end Try;
   begin
      if Has_Code (Item, Preferred, Code) then
         return Preferred;
      end if;
      Place := Item.Found.Find (Asked);
      if Answers.Has_Element (Place) then
         return Answers.Element (Place);
      end if;
      Try (Find_Family (Item, "sans-serif", Bold, Italic));
      Try (Find_Family (Item, "noto sans cjk jp", Bold, Italic));
      Try (Find_Family (Item, "noto sans arabic", Bold, Italic));
      Try (Find_Family (Item, "noto sans hebrew", Bold, Italic));
      Try (Find_Family (Item, "noto sans symbols2", Bold, Italic));
      --  Then any, those with the look first. This opens each font once.
      for Pass in 1 .. 2 loop
         for Id in 1 .. Item.Faces.Last_Index loop
            exit when Result > 0;
            if Pass = 2
              or else (Item.Faces (Id).Bold = Bold and then Item.Faces (Id).Italic = Italic
                       and then Item.Faces (Id).Plain)
            then
               Try (Id);
            end if;
         end loop;
      end loop;
      if Natural (Item.Found.Length) < 100_000 then
         Item.Found.Insert (Asked, Result);
      end if;
      return Result;
   end Find_For;

end Videolib.Internal.Font_Sets;
