with Ada.Characters.Handling;
with Ada.Containers;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Videolib;
with Videolib.Capabilities;
with Videolib.Diagnostics;

package body Videolib_Checks is

   use Ada.Strings.Unbounded;
   use Ada.Strings.Fixed;
   use type Ada.Containers.Count_Type;
   LF : constant Character := ASCII.LF;

   function Ends_With (S, Suffix : String) return Boolean is
     (S'Length >= Suffix'Length and then S (S'Last - Suffix'Length + 1 .. S'Last) = Suffix);

   function Starts_With (S, Prefix : String) return Boolean is
     (S'Length >= Prefix'Length and then S (S'First .. S'First + Prefix'Length - 1) = Prefix);

   type Suffix_Access is access constant String;
   type Suffix_List is array (Positive range <>) of Suffix_Access;

   Foreign_Suffixes : constant Suffix_List :=
     [new String'(".py"), new String'(".pyc"), new String'(".sh"), new String'(".bash"), new String'(".zsh"),
      new String'(".ps1"), new String'(".bat"), new String'(".cmd"), new String'(".c"), new String'(".h"),
      new String'(".cc"), new String'(".cpp"), new String'(".cxx"), new String'(".hpp"), new String'(".js"),
      new String'(".ts"), new String'(".pl"), new String'(".rb"), new String'(".go"), new String'(".rs"),
      new String'(".java"), new String'(".s"), new String'(".asm")];

   function Is_Foreign_Source (Name : String) return Boolean is
      Lower : constant String := Ada.Characters.Handling.To_Lower (Name);
   begin
      for Suffix of Foreign_Suffixes loop
         if Ends_With (Lower, Suffix.all) then
            return True;
         end if;
      end loop;
      return False;
   end Is_Foreign_Source;

   --  Whether a file is an MPEG transport stream, which shares its ".ts" with a programming language: packets of
   --  188 bytes that begin with the byte 47 hexadecimal.
   function Is_Transport_Stream (Path : String) return Boolean is
      use Ada.Streams;
      File  : Stream_IO.File_Type;
      Bytes : Stream_Element_Array (1 .. 377);
      Last  : Stream_Element_Offset;
   begin
      if not Ends_With (Ada.Characters.Handling.To_Lower (Path), ".ts") then
         return False;
      end if;
      Stream_IO.Open (File, Stream_IO.In_File, Path);
      Stream_IO.Read (File, Bytes, Last);
      Stream_IO.Close (File);
      return Last = Bytes'Last and then Bytes (1) = 16#47# and then Bytes (189) = 16#47#
        and then Bytes (377) = 16#47#;
   end Is_Transport_Stream;

   function Foreign_Sources (Root : String) return Findings is
      Result : Findings;
      --  Fetched third-party corpora: ignored by git, never committed (docs/TESTING.md).
      External : constant String := Ada.Directories.Full_Name (Root & "/tests/fixtures/external");

      procedure Walk (Dir : String) is
         use Ada.Directories;
         Search : Search_Type;
         Item   : Directory_Entry_Type;
      begin
         Start_Search (Search, Dir, "");
         while More_Entries (Search) loop
            Get_Next_Entry (Search, Item);
            declare
               Name : constant String := Simple_Name (Item);
            begin
               if Name in "." | ".." | ".git" | "obj" | "bin" | "lib" | "alire" | "config" | "artifacts"
                 | "generated"
               then
                  null;
               elsif Kind (Item) = Directory and then Full_Name (Item) = External then
                  null;
               elsif Kind (Item) = Directory then
                  Walk (Full_Name (Item));
               elsif Kind (Item) = Ordinary_File and then Is_Foreign_Source (Name)
                 and then not Is_Transport_Stream (Full_Name (Item))
               then
                  Result.Append (Full_Name (Item));
               end if;
            end;
         end loop;
         End_Search (Search);
      end Walk;
   begin
      Walk (Root);
      return Result;
   end Foreign_Sources;

   --  Call Visit for every line of Text.
   procedure For_Each_Line (Text : String; Visit : not null access procedure (Line : String)) is
      First : Positive := Text'First;
      Last  : Natural;
   begin
      while First <= Text'Last loop
         Last := Index (Text (First .. Text'Last), [LF]);
         if Last = 0 then
            Last := Text'Last + 1;
         end if;
         Visit (Text (First .. Last - 1));
         First := Last + 1;
      end loop;
   end For_Each_Line;

   function Missing_Acceptance_IDs (Plan : String; Milestones : String; Evidence : String) return Findings is
      Result : Findings;

      procedure Visit (Line : String) is
         Trimmed : constant String := Trim (Line, Ada.Strings.Left);
      begin
         if Starts_With (Trimmed, "- M") then
            declare
               Colon : constant Natural := Index (Trimmed, ":");
               Dash  : constant Natural := Index (Trimmed (Trimmed'First + 2 .. Trimmed'Last), "-");
            begin
               if Colon > 0 and then Dash > 0 and then Dash < Colon then
                  declare
                     Id        : constant String := Trimmed (Trimmed'First + 2 .. Colon - 1);
                     Milestone : constant String := Trimmed (Trimmed'First + 2 .. Dash - 1);
                  begin
                     if Index (" " & Milestones & " ", " " & Milestone & " ") > 0
                       and then Index (Evidence, Id) = 0
                     then
                        Result.Append (Id);
                     end if;
                  end;
               end if;
            end;
         end if;
      end Visit;
   begin
      For_Each_Line (Plan, Visit'Access);
      return Result;
   end Missing_Acceptance_IDs;

   Begin_Mark : constant String := "<!-- support:begin -->";
   End_Mark   : constant String := "<!-- support:end -->";

   function Support_Table return String is
      use Videolib;
      use Videolib.Capabilities;
      T : Unbounded_String;
   begin
      Append (T, Begin_Mark & LF & LF & "### Containers" & LF & LF & "| Container | Support |" & LF
              & "|---|---|" & LF);
      for K in Container_Kind range Container_Kind'Succ (Unknown_Container) .. Container_Kind'Last loop
         Append (T, "| " & Container_Image (K) & " | " & Level_Image (Container_Support (K)) & " |" & LF);
      end loop;
      Append (T, LF & "### Verified container and codec bindings" & LF & LF & "| Container | Codec | Build | Profile |"
              & LF & "|---|---|---|---|" & LF);
      for K in Demuxed_Container loop
         for C in Codec_Id loop
            if Binding_Support (K, C) = Verified then
               Append (T, "| " & Container_Image (K) & " | " & Codec_Image (C) & " | "
                       & (if Is_Patented_Format (C) then "patented" else "every") & " | " & Verified_Profile (K, C)
                       & " |" & LF);
            end if;
         end loop;
      end loop;
      Append (T, LF & "### On the graphics card" & LF & LF
              & "| Codec | Support | Profile |" & LF & "|---|---|---|" & LF);
      for C in Codec_Id loop
         if Card_Support (C) /= Unsupported then
            Append (T, "| " & Codec_Image (C) & " | " & Level_Image (Card_Support (C)) & " | " & Card_Profile (C)
                    & " |" & LF);
         end if;
      end loop;
      Append (T, LF & "### Features" & LF & LF & "| Feature | Support |" & LF & "|---|---|" & LF);
      for F in Feature loop
         Append (T, "| " & Ada.Characters.Handling.To_Lower (Feature'Image (F)) & " | "
                 & Level_Image (Feature_Support (F)) & " |" & LF);
      end loop;
      Append (T, LF & End_Mark);
      return To_String (T);
   end Support_Table;

   function Unsupported_Claims (Doc : String) return Findings is
      Result : Findings;
      First  : constant Natural := Index (Doc, Begin_Mark);
      Last   : constant Natural := Index (Doc, End_Mark);
      Table  : constant String := Support_Table;
   begin
      if First = 0 or else Last < First then
         Result.Append ("the support block markers are missing");
         return Result;
      end if;
      declare
         Listed : constant String := Doc (First .. Last + End_Mark'Length - 1);
         Want   : Findings;
         Have   : Findings;
         procedure Add_Want (Line : String) is
         begin
            Want.Append (Line);
         end Add_Want;
         procedure Add_Have (Line : String) is
         begin
            Have.Append (Line);
         end Add_Have;
      begin
         For_Each_Line (Table, Add_Want'Access);
         For_Each_Line (Listed, Add_Have'Access);
         for Line of Have loop
            if not Want.Contains (Line) then
               Result.Append ("documented but not reported by the library: " & Line);
            end if;
         end loop;
         for Line of Want loop
            if not Have.Contains (Line) then
               Result.Append ("reported by the library but not documented: " & Line);
            end if;
         end loop;
         if Result.Is_Empty and then Listed /= Table then
            Result.Append ("the support block is out of order; rewrite it with check_support --write");
         end if;
      end;
      return Result;
   end Unsupported_Claims;

   function Unlicensed_Fixtures (Manifest : String) return Findings is
      Result : Findings;

      procedure Visit (Line : String) is
         Columns : constant Natural := Count (Line, "|");
      begin
         if Starts_With (Line, "| ") and then not Starts_With (Line, "| Fixture")
           and then not Starts_With (Line, "|---")
         then
            --  | name | size | digest | description | licence |
            if Columns < 6 then
               Result.Append (Line);
            else
               declare
                  Last_Bar  : constant Natural := Index (Line, "|", Ada.Strings.Backward);
                  Prior_Bar : constant Natural := Index (Line (Line'First .. Last_Bar - 1), "|", Ada.Strings.Backward);
               begin
                  if Trim (Line (Prior_Bar + 1 .. Last_Bar - 1), Ada.Strings.Both) = "" then
                     Result.Append (Line);
                  end if;
               end;
            end if;
         end if;
      end Visit;
   begin
      For_Each_Line (Manifest, Visit'Access);
      return Result;
   end Unlicensed_Fixtures;

   function Undocumented (Spec : String; Name : String) return Findings is
      Result     : Findings;
      Previous   : Unbounded_String;
      In_Private : Boolean := False;
      Open_Parens : Integer := 0;

      procedure Visit (Line : String) is
         T : constant String := Trim (Line, Ada.Strings.Both);
         Level : constant Natural := (if T = "" then 0 else Index_Non_Blank (Line) - Line'First);
         function Declares return Boolean is
           (Starts_With (T, "procedure ") or else Starts_With (T, "function ") or else Starts_With (T, "type ")
            or else Starts_With (T, "subtype ") or else Starts_With (T, "overriding procedure ")
            or else Starts_With (T, "overriding function "));
      begin
         if T = "private" then
            In_Private := True;
         end if;
         if not In_Private and then Open_Parens <= 0 and then Level = 3 and then Declares then
            declare
               P : constant String := Trim (To_String (Previous), Ada.Strings.Both);
            begin
               if not Starts_With (P, "--") then
                  Result.Append (Name & ": " & T);
               end if;
            end;
         end if;
         if not Starts_With (T, "--") then
            Open_Parens := Natural'Max (0, Open_Parens + Count (T, "(") - Count (T, ")"));
         end if;
         if T /= "" then
            Previous := To_Unbounded_String (T);
         else
            Previous := Null_Unbounded_String;
         end if;
      end Visit;
   begin
      if Index (Spec, "--  @summary") = 0 then
         Result.Append (Name & ": no @summary");
      end if;
      For_Each_Line (Spec, Visit'Access);
      return Result;
   end Undocumented;

   function Unlisted_Codes (Doc : String) return Findings is
      Result : Findings;
   begin
      for S in Videolib.Status_Code loop
         if Index (Doc, "`" & Videolib.Status_Image (S) & "`") = 0 then
            Result.Append ("status " & Videolib.Status_Image (S));
         end if;
      end loop;
      for C in Videolib.Diagnostics.Diagnostic_Code loop
         if Index (Doc, "`" & Videolib.Diagnostics.Code_Image (C) & "`") = 0 then
            Result.Append ("diagnostic " & Videolib.Diagnostics.Code_Image (C));
         end if;
      end loop;
      return Result;
   end Unlisted_Codes;

   function Weakened_Project (Project : String) return Findings is
      Result : Findings;
      Common : constant Natural := Index (Project, "Common_Switches :=");
      Use_Clause : constant String := "for Default_Switches (""Ada"") use";
      From   : Positive := Project'First;
   begin
      if Common = 0 then
         Result.Append ("videolib.gpr: no Common_Switches");
      else
         declare
            Stop : constant Natural := Index (Project (Common .. Project'Last), ";");
            List : constant String := Project (Common .. (if Stop = 0 then Project'Last else Stop));
         begin
            for Switch of String_Vectors.Vector'["""-gnata""", """-gnato""", """-gnatVa"""] loop
               if Index (List, Switch) = 0 then
                  Result.Append ("videolib.gpr: Common_Switches lacks " & Switch);
               end if;
            end loop;
         end;
      end if;
      loop
         declare
            At_Use : constant Natural := Index (Project (From .. Project'Last), Use_Clause);
         begin
            exit when At_Use = 0;
            declare
               After : constant Positive := At_Use + Use_Clause'Length;
            begin
               if Index (Project (After .. Project'Last), "Common_Switches") /= After + 1 then
                  Result.Append ("videolib.gpr: a build mode's switches do not start from Common_Switches");
               end if;
               From := After;
            end;
         end;
      end loop;
      for Switch of String_Vectors.Vector'["""-gnatp""", """-gnato0""", """-gnatVn"""] loop
         if Index (Project, Switch) > 0 then
            Result.Append ("videolib.gpr: " & Switch & " suppresses checks");
         end if;
      end loop;
      return Result;
   end Weakened_Project;

   function Weakened_Source (Text : String; Name : String) return Findings is
      Lower  : constant String := Ada.Characters.Handling.To_Lower (Text);
      Result : Findings;
      From   : Positive := Lower'First;
   begin
      if Index (Lower, "pragma suppress") > 0 then
         Result.Append (Name & ": pragma Suppress");
      end if;
      loop
         declare
            At_Policy : constant Natural := Index (Lower (From .. Lower'Last), "assertion_policy");
         begin
            exit when At_Policy = 0;
            declare
               Stop : constant Natural := Index (Lower (At_Policy .. Lower'Last), ";");
            begin
               if Index (Lower (At_Policy .. (if Stop = 0 then Lower'Last else Stop)), "ignore") > 0 then
                  Result.Append (Name & ": an Assertion_Policy ignores assertions");
               end if;
               From := At_Policy + 1;
            end;
         end;
      end loop;
      return Result;
   end Weakened_Source;

   --  Text with the first occurrence of Old replaced by New_Text (Text itself when Old does not occur).
   function Replace (Text, Old, New_Text : String) return String is
      At_Old : constant Natural := Index (Text, Old);
   begin
      if At_Old = 0 then
         return Text;
      end if;
      return Text (Text'First .. At_Old - 1) & New_Text & Text (At_Old + Old'Length .. Text'Last);
   end Replace;

   function Self_Test return Findings is
      Result : Findings;
      Plan   : constant String := "### M9" & LF & "- M9-01: one" & LF & "- M9-02: two" & LF & "- M8-01: other" & LF;
      Good_Manifest : constant String :=
        "| Fixture | Size | FNV-1a | Description | Licence |" & LF & "|---|---|---|---|---|" & LF
        & "| a.y4m | 1 | 00 | x | MIT |" & LF;
      Bad_Manifest : constant String :=
        "| Fixture | Size | FNV-1a | Description | Licence |" & LF & "| a.y4m | 1 | 00 | x |  |" & LF;
      Spec_Good : constant String :=
        "--  @summary" & LF & "--  S." & LF & "package P is" & LF & LF & "   --  A." & LF & "   procedure A;" & LF
        & "end P;" & LF;
      Spec_Bad : constant String :=
        "--  @summary" & LF & "--  S." & LF & "package P is" & LF & LF & "   procedure A;" & LF & "end P;" & LF;
      Doc : constant String := "x" & LF & Support_Table & LF;
      Overclaim : constant String :=
        Doc (Doc'First .. Index (Doc, End_Mark) - 1) & "| Matroska | AV1 | everything |" & LF & End_Mark & LF;
   begin
      if not Is_Foreign_Source ("tools/gen.py") or else not Is_Foreign_Source ("run.SH")
        or else not Is_Foreign_Source ("x.c") or else Is_Foreign_Source ("x.adb")
      then
         Result.Append ("foreign source extensions are not recognised");
      end if;
      if Missing_Acceptance_IDs (Plan, "M9", "M9-01 M9-02").Length /= 0
        or else Missing_Acceptance_IDs (Plan, "M9", "M9-01").Length /= 1
      then
         Result.Append ("a missing acceptance ID is not rejected");
      end if;
      if Unsupported_Claims (Doc).Length /= 0 or else Unsupported_Claims (Overclaim).Length = 0
        or else Unsupported_Claims ("no markers").Length = 0
      then
         Result.Append ("an unsupported claim is not rejected");
      end if;
      if Unlicensed_Fixtures (Good_Manifest).Length /= 0 or else Unlicensed_Fixtures (Bad_Manifest).Length /= 1 then
         Result.Append ("a fixture without a licence is not rejected");
      end if;
      if Undocumented (Spec_Good, "p.ads").Length /= 0 or else Undocumented (Spec_Bad, "p.ads").Length /= 1 then
         Result.Append ("an undocumented public declaration is not rejected");
      end if;
      if Unlisted_Codes ("`ok`").Is_Empty then
         Result.Append ("an unlisted status or diagnostic is not rejected");
      end if;
      declare
         Good : constant String :=
           "Common_Switches := (""-gnat2022"", ""-gnata"", ""-gnato"", ""-gnatVa"");" & LF
           & "for Default_Switches (""Ada"") use Common_Switches & (""-O2"");" & LF;
      begin
         if not Weakened_Project (Good).Is_Empty
           or else Weakened_Project (Replace (Good, """-gnato"", ", "")).Is_Empty
           or else Weakened_Project (Replace (Good, "use Common_Switches &", "use")).Is_Empty
           or else Weakened_Project (Replace (Good, """-O2""", """-O2"", ""-gnatp""")).Is_Empty
         then
            Result.Append ("weakened project checks are not rejected");
         end if;
      end;
      if not Weakened_Source ("pragma Assertion_Policy (Check);", "a.adb").Is_Empty
        or else Weakened_Source ("pragma Suppress (All_Checks);", "a.adb").Is_Empty
        or else Weakened_Source ("PRAGMA SUPPRESS (Range_Check);", "a.adb").Is_Empty
        or else Weakened_Source ("pragma Assertion_Policy (Pre => Ignore);", "a.adb").Is_Empty
      then
         Result.Append ("suppressed checks in a source are not rejected");
      end if;
      return Result;
   end Self_Test;

end Videolib_Checks;
