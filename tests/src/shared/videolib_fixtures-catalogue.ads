--  @summary
--  The named fixture catalogue shared by the tests and the tools.
--  @description
--  Every generated fixture has a stable name, a one-line description and a deterministic builder.
--  tests/fixtures/MANIFEST.md records each one's size and FNV-1a digest; check_fixtures compares them, so a
--  change to a generator is visible in review.
package Videolib_Fixtures.Catalogue is

   --  The number of fixtures.
   function Count return Positive;

   --  The file name of fixture Index.
   function Name (Index : Positive) return String
     with Pre => Index <= Count;

   --  What fixture Index exercises.
   function Description (Index : Positive) return String
     with Pre => Index <= Count;

   --  The bytes of fixture Index.
   function Build (Index : Positive) return Byte_Array
     with Pre => Index <= Count;

   --  The number of video frames fixture Index holds (packets of track 1 when no video track decodes yet).
   function Frame_Count (Index : Positive) return Natural
     with Pre => Index <= Count;

   --  The index of the fixture called Fixture_Name, or 0.
   function Find (Fixture_Name : String) return Natural;

end Videolib_Fixtures.Catalogue;
