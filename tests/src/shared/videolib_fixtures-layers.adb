package body Videolib_Fixtures.Layers is

   function Mismatches (Path : String) return String is
      Wanted : External.Corpus_Files (1 .. Files'Length + Scaled_Files'Length);
   begin
      for K in Files'Range loop
         Wanted (K) := Files (K).File;
      end loop;
      for K in Scaled_Files'Range loop
         Wanted (Files'Length + K) := Scaled_Files (K).File;
      end loop;
      return External.Mismatches (Path & "/" & Directory, Wanted);
   end Mismatches;

end Videolib_Fixtures.Layers;
