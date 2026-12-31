with Ada.Command_Line;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Ada.Unchecked_Deallocation;
with Project_Tools.Processes;
with Videolib_Fixtures.External;
with Videolib_Fixtures.Layers;
with Videolib_Tool_Support;
with Zlib;

--  Fetch the external conformance corpora at their pinned commits (docs/TESTING.md).
--
--     alr --chdir=tools exec -- ./bin/fetch_vectors [--verify]
--
--  Clones the VP8 corpus with git into tests/fixtures/external (a directory git ignores), without line-end
--  conversion (the digests are of the committed bytes), and checks out the pinned commit; downloads each VP9,
--  MP4 and AVC conformance file that is missing or differs with curl, those of Extended HE-AAC and
--  some of H.264 with several views as parts of archives. Every file is then verified against the
--  digests in Videolib_Fixtures.External. A git corpus already present is only verified.
--  --verify never fetches. The exit status is nonzero when a corpus cannot be fetched or a file is missing or differs.
procedure Fetch_Vectors is
   use Ada.Strings.Unbounded;
   package Processes renames Project_Tools.Processes;
   package External renames Videolib_Fixtures.External;
   function A (Value : String) return Unbounded_String renames Processes.Argument;

   Root     : constant String := Videolib_Tool_Support.Root;
   Base     : constant String := Root & "/tests/fixtures/external";
   Verify   : constant Boolean :=
     Ada.Command_Line.Argument_Count = 1 and then Ada.Command_Line.Argument (1) = "--verify";
   Failures : Natural := 0;

   procedure Corpus (Name, Repository, Commit : String; Files : External.Corpus_Files) is
      Target : constant String := Base & "/" & Name;
   begin
      if not Ada.Directories.Exists (Target) then
         if Verify then
            Ada.Text_IO.Put_Line ("fetch_vectors: " & Name & " is missing");
            Failures := Failures + 1;
            return;
         end if;
         Ada.Directories.Create_Path (Base);
         declare
            Git : constant String := Processes.Locate_Command ("git");
         begin
            if Processes.Run_Status
                 ("clone " & Name, Base, Git,
                  Processes.Arguments ([A ("clone"), A ("--quiet"), A ("--config"), A ("core.autocrlf=false"),
                                        A (Repository), A (Name)])) /= 0
              or else Processes.Run_Status
                ("check out " & Commit, Target, Git,
                 Processes.Arguments ([A ("-c"), A ("advice.detachedHead=false"), A ("checkout"), A ("--quiet"),
                                       A (Commit)])) /= 0
            then
               Ada.Text_IO.Put_Line ("fetch_vectors: could not fetch " & Name & " from " & Repository);
               Failures := Failures + 1;
               return;
            end if;
         end;
      end if;
      declare
         Bad : constant String := External.Mismatches (Target, Files);
      begin
         if Bad = "" then
            Ada.Text_IO.Put_Line ("fetch_vectors: " & Name & " verified ("
                                  & Videolib_Tool_Support.Image (Long_Long_Integer (Files'Length)) & " files)");
         else
            Ada.Text_IO.Put_Line ("fetch_vectors: " & Name & " differs from the pinned corpus: " & Bad);
            Failures := Failures + 1;
         end if;
      end;
   end Corpus;

   --  A corpus served as individual files: download every file that is missing or differs, in batches of one
   --  curl run each, then verify the whole directory.
   procedure Downloaded_Corpus (Name, Base_URL : String; Files : External.Corpus_Files) is
      Target : constant String := Base & "/" & Name;
      Batch  : constant := 40;
      Wanted : Processes.Argument_Vectors.Vector;
      Count  : Natural := 0;
      Fetched : Natural := 0;

      procedure Fetch_Batch is
      begin
         if Count = 0 then
            return;
         end if;
         if Processes.Run_Status ("download " & Name, Target, Processes.Locate_Command ("curl"), Wanted) /= 0 then
            Ada.Text_IO.Put_Line ("fetch_vectors: could not download part of " & Name & " from " & Base_URL);
            Failures := Failures + 1;
         end if;
         Fetched := Fetched + Count;
         Wanted.Clear;
         Count := 0;
      end Fetch_Batch;
   begin
      if not Verify then
         Ada.Directories.Create_Path (Target);
         for F of Files loop
            if not External.Matches (Target, F) then
               if Count = 0 then
                  Wanted.Append (A ("--fail"));
                  Wanted.Append (A ("--silent"));
                  Wanted.Append (A ("--show-error"));
                  Wanted.Append (A ("--location"));
                  Wanted.Append (A ("--retry"));
                  Wanted.Append (A ("5"));
                  Wanted.Append (A ("--retry-all-errors"));
               end if;
               Wanted.Append (A ("--output"));
               Wanted.Append (A (F.Name.all));
               Wanted.Append (A (Base_URL & F.Name.all));
               Count := Count + 1;
               if Count = Batch then
                  Fetch_Batch;
               end if;
            end if;
         end loop;
         Fetch_Batch;
         if Fetched > 0 then
            Ada.Text_IO.Put_Line ("fetch_vectors: " & Name & ": downloaded "
                                  & Videolib_Tool_Support.Image (Long_Long_Integer (Fetched)) & " files");
         end if;
      elsif not Ada.Directories.Exists (Target) then
         Ada.Text_IO.Put_Line ("fetch_vectors: " & Name & " is missing");
         Failures := Failures + 1;
         return;
      end if;
      declare
         Bad : constant String := External.Mismatches (Target, Files);
      begin
         if Bad = "" then
            Ada.Text_IO.Put_Line ("fetch_vectors: " & Name & " verified ("
                                  & Videolib_Tool_Support.Image (Long_Long_Integer (Files'Length)) & " files)");
         else
            Ada.Text_IO.Put_Line ("fetch_vectors: " & Name & " differs from the pinned corpus: " & Bad);
            Failures := Failures + 1;
         end if;
      end;
   end Downloaded_Corpus;

   --  A file of an archive on a server, or, with an empty URL, one that is not to be fetched this way.
   --  @field File Its name and digest.
   --  @field URL The archive.
   --  @field Place Where its compressed data lies.
   type Archived_File is record
      File  : External.Corpus_File;
      URL   : Unbounded_String;
      Place : External.Archive_Place;
   end record;

   type Archived_Files is array (Positive range <>) of Archived_File;

   --  Take the missing ones of Files out of their archives, downloading only the parts that hold them, at the same
   --  time, and verify them.
   procedure Unpacked_Corpus (Name : String; Files : Archived_Files) is
      Target : constant String := Base & "/" & Name;
      Items  : Processes.Argument_Vectors.Vector;

      function Image (Value : Long_Long_Integer) return String is (Videolib_Tool_Support.Image (Value));

      --  The compressed data of file K.
      function Part (K : Positive) return String is ("part" & Image (Long_Long_Integer (K)) & ".tmp");

      function Is_Wanted (F : Archived_File) return Boolean is
        (Length (F.URL) > 0 and then not External.Matches (Target, F.File));

      procedure Unpack (K : Positive) is
         use Ada.Streams.Stream_IO;
         use type Ada.Streams.Stream_Element_Offset;
         use type Zlib.Status_Code;
         --  Megabytes, too much for the stack.
         type Bytes_Access is access Ada.Streams.Stream_Element_Array;
         type Input_Access is access Zlib.Byte_Array;
         procedure Free is new Ada.Unchecked_Deallocation (Ada.Streams.Stream_Element_Array, Bytes_Access);
         procedure Free is new Ada.Unchecked_Deallocation (Zlib.Byte_Array, Input_Access);
         Place  : External.Archive_Place renames Files (K).Place;
         File   : File_Type;
         Packed : Bytes_Access := new Ada.Streams.Stream_Element_Array
                    (1 .. Ada.Streams.Stream_Element_Offset (Place.Packed));
         Input  : Input_Access := new Zlib.Byte_Array (1 .. Place.Packed);
         Last   : Ada.Streams.Stream_Element_Offset;
         Code   : Zlib.Status_Code;
      begin
         Open (File, In_File, Target & "/" & Part (K));
         Read (File, Packed.all, Last);
         Close (File);
         for I in 1 .. Natural (Last) loop
            Input (I) := Zlib.Byte (Packed (Ada.Streams.Stream_Element_Offset (I)));
         end loop;
         Free (Packed);
         declare
            Data : constant Zlib.Byte_Array :=
              Zlib.Inflate_Limited (Input (1 .. Natural (Last)), Zlib.Raw_Deflate, Place.Size, Code);
            Copy : Bytes_Access;
         begin
            Free (Input);
            if Code /= Zlib.Ok then
               Ada.Text_IO.Put_Line ("fetch_vectors: could not unpack " & Files (K).File.Name.all);
               return;
            end if;
            Copy := new Ada.Streams.Stream_Element_Array (1 .. Data'Length);
            for I in Copy'Range loop
               Copy (I) := Ada.Streams.Stream_Element (Data (Data'First + Natural (I) - 1));
            end loop;
            Create (File, Out_File, Target & "/" & Files (K).File.Name.all);
            Write (File, Copy.all);
            Close (File);
            Free (Copy);
         end;
      end Unpack;
   begin
      if Verify then
         return;
      end if;
      Ada.Directories.Create_Path (Target);
      Items.Append (A ("--parallel"));
      for K in Files'Range loop
         if Is_Wanted (Files (K)) then
            if Natural (Items.Length) > 1 then
               Items.Append (A ("--next"));
            end if;
            for Text of Processes.Argument_Items'
                          [A ("--fail"), A ("--silent"), A ("--show-error"), A ("--location"), A ("--retry"), A ("3"),
                           A ("--range"), A (Image (Files (K).Place.First) & "-"
                                             & Image (Files (K).Place.First
                                                      + Long_Long_Integer (Files (K).Place.Packed) - 1)),
                           A ("--output"), A (Part (K)), Files (K).URL]
            loop
               Items.Append (Text);
            end loop;
         end if;
      end loop;
      if Natural (Items.Length) > 1
        and then Processes.Run_Status ("download " & Name, Target, Processes.Locate_Command ("curl"), Items) /= 0
      then
         Ada.Text_IO.Put_Line ("fetch_vectors: could not fetch every file of " & Name);
      end if;
      for K in Files'Range loop
         if Ada.Directories.Exists (Target & "/" & Part (K)) then
            Unpack (K);
            Ada.Directories.Delete_File (Target & "/" & Part (K));
         end if;
         if Is_Wanted (Files (K)) then
            --  Not to be asked for on its own, which the archive does not offer.
            Ada.Text_IO.Put_Line ("fetch_vectors: " & Files (K).File.Name.all & " is missing or differs");
            Failures := Failures + 1;
         end if;
      end loop;
   end Unpacked_Corpus;

   --  The files of Extended HE-AAC.
   function Unified_Files return Archived_Files is
     ([for K in External.USAC_Files'Range =>
         (External.USAC_Files (K), To_Unbounded_String (External.USAC_Archive_URL), External.USAC_Places (K))]);

   --  The files with several views or layers that the server offers in archives, and those that it offers as they are.
   package Layers renames Videolib_Fixtures.Layers;

   function Packed_Layers (List : Layers.Layer_Files) return Archived_Files is
     ([for K in List'Range =>
         (List (K).File,
          (if List (K).Archive.all = "" then Null_Unbounded_String
           else To_Unbounded_String (Layers.Address (List (K).Place) & List (K).Archive.all)),
          (if List (K).Archive.all = "" then (0, 1, 1) else (List (K).First, List (K).Packed, List (K).Size)))]);

   function Plain_Layers return External.Corpus_Files is
      Result : External.Corpus_Files (Layers.Files'Range);
      Count  : Natural := 0;
   begin
      for F of Layers.Files loop
         if F.Archive.all = "" then
            Count := Count + 1;
            Result (Count) := F.File;
         end if;
      end loop;
      return Result (1 .. Count);
   end Plain_Layers;
begin
   Corpus (External.VP8_Directory, External.VP8_Repository, External.VP8_Commit, External.VP8_Files);
   Downloaded_Corpus (External.VP9_Directory, External.VP9_Base_URL, External.VP9_Files);
   Downloaded_Corpus (External.MP4_Directory, External.MP4_Media_URL, External.MP4_Media_Files);
   Downloaded_Corpus (External.MP4_Directory, External.MP4_Dump_URL, External.MP4_Dump_Files);
   Downloaded_Corpus (External.AVC_Directory, External.AVC_Base_URL, External.AVC_Files);
   Downloaded_Corpus (External.AVC_Directory, External.AVC_High_Base_URL, External.AVC_High_Files);
   Downloaded_Corpus (External.MPEG4_Directory, External.MPEG4_Base_URL, External.MPEG4_Files);
   Downloaded_Corpus (External.MPEG4_Directory, External.Microsoft_Base_URL, External.Microsoft_Files);
   Downloaded_Corpus (External.MPEG2_Directory, External.MPEG1_Base_URL, External.MPEG1_Files);
   Downloaded_Corpus (External.MPEG2_Directory, External.MPEG2_Base_URL, External.MPEG2_Files);
   Downloaded_Corpus (External.Streams_Directory, External.MPEG_TS_Base_URL, External.Transport_Files);
   Downloaded_Corpus (External.Streams_Directory, External.MPEG2_Base_URL, External.Recording_Files);
   Downloaded_Corpus (External.Theora_Directory, External.Theora_Base_URL, External.Theora_Files);
   Downloaded_Corpus (External.Flash_Directory, External.VP3_Base_URL, External.VP3_Files);
   Downloaded_Corpus (External.Flash_Directory, External.QuickTime_VP3_Base_URL, External.QuickTime_VP3_Files);
   Downloaded_Corpus (External.Flash_Directory, External.Ogg_Base_URL, External.Ogg_Files);
   Downloaded_Corpus (External.Flash_Directory, External.VP6_Base_URL, External.VP6_Files);
   Downloaded_Corpus (External.Flash_Directory, External.Flash_VP6_Base_URL, External.Flash_VP6_Files);
   Downloaded_Corpus (External.Flash_Directory, External.FLV_Base_URL, External.FLV_Files);
   Downloaded_Corpus (External.Flash_Directory, External.Screen_Base_URL, External.Screen_Files);
   Downloaded_Corpus (External.Windows_Directory, External.Windows_VC1_URL, External.Windows_VC1_Files);
   Downloaded_Corpus (External.Windows_Directory, External.Windows_8_URL, External.Windows_8_Files);
   Downloaded_Corpus (External.Windows_Directory, External.Windows_ASF_URL, External.Windows_ASF_Files);
   Downloaded_Corpus (External.Windows_Directory, External.Windows_Encoder_URL, External.Windows_Encoder_Files);
   Downloaded_Corpus (External.Windows_Directory, External.Windows_Sizes_URL, External.Windows_Sizes_Files);
   Downloaded_Corpus (External.Windows_Directory, External.Windows_X8_URL, External.Windows_X8_Files);
   Downloaded_Corpus (External.Windows_Directory, External.Windows_Phone_URL, External.Windows_Phone_Files);
   Downloaded_Corpus (External.Windows_Directory, External.Windows_Pro_URL, External.Windows_Pro_Files);
   Downloaded_Corpus (External.Windows_Directory, External.Windows_Lossless_URL, External.Windows_Lossless_Files);
   Downloaded_Corpus (External.Windows_Directory, External.Windows_Voice_URL, External.Windows_Voice_Files);
   Downloaded_Corpus (External.Studio_Directory, External.Studio_ProRes_URL, External.Studio_ProRes_Files);
   Downloaded_Corpus (External.Studio_Directory, External.Studio_VC3_URL, External.Studio_VC3_Files);
   Downloaded_Corpus (External.Studio_Directory, External.Studio_MXF_URL, External.Studio_MXF_Files);
   Downloaded_Corpus (External.DTS_Directory, External.DTS_Base_URL, External.DTS_Files);
   Downloaded_Corpus (External.DTS_Directory, External.DTS_HD_Base_URL, External.DTS_HD_Files);
   Downloaded_Corpus (External.MLP_Directory, External.MLP_Base_URL, External.MLP_Files);
   Downloaded_Corpus (Layers.Directory, Layers.Address (Layers.Views), Plain_Layers);
   Unpacked_Corpus (Layers.Directory, Packed_Layers (Layers.Files));
   Unpacked_Corpus (Layers.Directory, Packed_Layers (Layers.Scaled_Files));
   Unpacked_Corpus (External.USAC_Directory, Unified_Files);
   if Verify then
      Downloaded_Corpus (External.USAC_Directory, "", External.USAC_Files);
      if Layers.Mismatches (Base) /= "" then
         Ada.Text_IO.Put_Line ("fetch_vectors: " & Layers.Directory & " differs: " & Layers.Mismatches (Base));
         Failures := Failures + 1;
      end if;
   end if;
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Fetch_Vectors;
