--  @summary
--  Independent samples of streamed video (M34-01): HLS and DASH presentations written by FFmpeg offline.
--  @description
--  FFmpeg 6.1.1 made them once from its own test pictures and a tone, by tools/bin/make_net_samples; they are
--  committed under Directory. Each folder is pinned by one SHA-256 over the names and contents of its files. The
--  presentations hold the very packets of the files in the folder "files", which is what the tests check. FFmpeg is
--  never run by the tests.
package Videolib_Fixtures.Net_Samples is

   --  Where the samples are committed, relative to the repository root.
   Directory : constant String := "tests/fixtures/net";

   --  A folder of samples.
   --  @field Name Its name in Directory.
   --  @field Digest The SHA-256 of its files: for each, in the order of the names, its name, a line feed and its bytes.
   type Folder_Info is record
      Name   : not null access constant String;
      Digest : not null access constant String;
   end record;

   type Folder_List is array (Positive range <>) of Folder_Info;

   function Folders return Folder_List;

end Videolib_Fixtures.Net_Samples;
