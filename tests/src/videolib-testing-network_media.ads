with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with GNAT.MD5;
with Videolib.Readers;
with Videolib.Network.Rules;
with Videolib.Network.Streams;
with Videolib.Testing.Network_Servers;

--  @summary
--  What the tests of streams share: samples to serve, and streams decoded and compared with files.
package Videolib.Testing.Network_Media is

   use Ada.Strings.Unbounded;
   package Net renames Videolib.Network.Streams;

   Folder : constant String := "fixtures/net/";
   Second : constant := 1_000_000_000;

   Quick : constant Videolib.Network.Rules.Rule_Set := (Stall_Limit => 1, Connect_Limit => 2, Retries => 1,
      others => <>);

   type Unbounded_List is array (Positive range <>) of Unbounded_String;

   function "+" (Value : String) return Unbounded_String renames To_Unbounded_String;

   type Unit is record
      Time   : Tick := 0;
      Length : Tick := 0;
      Width  : Natural := 0;
      Digest : GNAT.MD5.Message_Digest := [others => ' '];
   end record;
   package Unit_Vectors is new Ada.Containers.Vectors (Positive, Unit);

   type Result_Set is record
      Pictures : Unit_Vectors.Vector;
      --  The coded packets, and the first decoded sample's time.
      Sound    : Unit_Vectors.Vector;
      Samples  : Natural_64 := 0;
      Loudness : Long_Float := 0.0;
      Status   : Status_Code := Ok;
      Damaged  : Natural_64 := 0;
   end record;

   With_Sound : constant Videolib.Readers.Reader_Options := (Include_Audio => True, others => <>);

   Low_Only  : constant Net.Stream_Options := (Max_Width => 64, others => <>);
   High_Only : constant Net.Stream_Options := (First_Bandwidth => 10_000_000, Ahead => 100 * Second, others => <>);

   type Fillable is access all Byte_Array;

   function File_Bytes (Path : String) return Network_Servers.Bytes_Access;

   function Held (Data : Byte_Array) return Network_Servers.Bytes_Access;

   --  Serve every file of a folder of samples below "/" & Name & "/".
   procedure Serve (Server : in out Network_Servers.Server; Name : String);

   function Digest (Data : Byte_Array) return GNAT.MD5.Message_Digest is (GNAT.MD5.Digest (Data));

   --  Read and decode until the end, or until Most pictures.
   procedure Collect
     (Reader : in out Videolib.Readers.Reader; Result : out Result_Set; Most : Natural := Natural'Last);

   --  The pictures and the sound of a sample file.
   function Of_File (Name : String) return Result_Set;

   --  Compare; the first picture may be 0.1 seconds apart, and all others by as much, within Slack.
   procedure Compare
     (Got, Wanted : Result_Set; What : String; Slack : Tick := 1_100_000; Missing_Sound : Natural := 0);

   procedure Open
     (Stream  : aliased in out Net.Stream; Reader : in out Videolib.Readers.Reader; Address : String;
      Options : Net.Stream_Options := Net.Default_Options; Set : Videolib.Network.Rules.Rule_Set := Quick);

   --  Everything a stream gives from its start.
   function Of_Stream
     (Address : String; Options : Net.Stream_Options := Net.Default_Options;
      Set     : Videolib.Network.Rules.Rule_Set := Quick) return Result_Set;

   --  The arguments that are not empty, each with a line feed.
   function Lines (A, B, C, D, E, F, G, H : String := "") return String;

   function Image (N : Natural) return String;

   --  Bytes of this program in memory; 0 where that can't be asked.
   function Memory_Used return Natural_64;

end Videolib.Testing.Network_Media;
