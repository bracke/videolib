with Ada.Strings.Unbounded;
with Videolib.Limits;
with Videolib.Sources;
private with Videolib.Internal.Network.Fetches;
with Videolib.Network.Rules;
private with Ada.Finalization;
private with Ada.Unchecked_Deallocation;

package Videolib.Network.Files is

   --  @summary
   --  A file on an HTTP server as a source for videolib.
   --  @description
   --  Attach a File to a Videolib.Sources.Source with Videolib.Sources.Open_Adapter and Capabilities, and open a
   --  reader or a session on that. What was read is kept in a bounded cache. Reading on uses the open connection;
   --  going elsewhere asks the server for the range there. Without ranges, the file can only be read forwards.
   --
   --  Read waits for the server, as long as the rules allow. Use an asynchronous session, or a player, so that nothing
   --  else waits with it.


   --  A file on a server.
   type File is limited new Videolib.Sources.Source_Adapter with private;

   --  Ask for a file.
   --  @param Item The file; closed first.
   --  @param Address Its address.
   --  @param Set The rules.
   --  @param Status Ok, or a status of Videolib.Internal.Network.Fetches.Open.
   --  @param Cache Bytes kept at most, at least one block of 64 KiB.
   --  @param Token Ends every wait when cancelled.
   procedure Open
     (Item    : in out File;
      Address : String;
      Set     : Videolib.Network.Rules.Rule_Set;
      Status  : out Videolib.Status_Code;
      Cache   : Videolib.Byte_Count := 8 * 1024 * 1024;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

   --  What Videolib.Sources.Open_Adapter is to be told.
   --  @param Item The open file.
   --  @return Its capabilities.
   function Capabilities (Item : File) return Videolib.Sources.Adapter_Capabilities;

   --  Close the connection and give up the cache. Idempotent.
   --  @param Item The file.
   procedure Close (Item : in out File);

   --  Bytes received from the server since Open.
   --  @param Item The file.
   --  @return The count.
   function Received (Item : File) return Videolib.Byte_Count;

   --  Requests made since Open.
   --  @param Item The file.
   --  @return The count.
   function Requests (Item : File) return Natural;

   --  Deliver bytes; see Videolib.Sources.Read.
   --  @param Adapter The file.
   --  @param Offset The offset of the first byte.
   --  @param Buffer The bytes.
   --  @param Last The index of the last one.
   --  @param Status Ok, or a failure; Integrity_Error when the file on the server was replaced meanwhile.
   overriding procedure Read
     (Adapter : in out File;
      Offset  : Videolib.Byte_Count;
      Buffer  : out Videolib.Byte_Array;
      Last    : out Videolib.Byte_Offset;
      Status  : out Videolib.Status_Code);

private

   --  The unit of the cache.
   Block_Size : constant := 65_536;

   --  Bytes read and dropped rather than asking for another range.
   Skip_Limit : constant := 4 * Block_Size;

   subtype Block_Data is Videolib.Byte_Array (1 .. Block_Size);

   --  A block of the file: its number, when it was used last, and how many bytes it has.
   type Block is record
      Number : Videolib.Byte_Count := 0;
      Used   : Videolib.Natural_64 := 0;
      Fill   : Videolib.Byte_Offset := 0;
      Data   : Block_Data := [others => 0];
   end record;
   type Block_Access is access Block;
   type Block_Array is array (Positive range <>) of Block_Access;
   type Blocks_Access is access Block_Array;

   --  Releases a block.
   procedure Free is new Ada.Unchecked_Deallocation (Block, Block_Access);
   --  Releases the table of blocks.
   procedure Free is new Ada.Unchecked_Deallocation (Block_Array, Blocks_Access);

   type File is limited new Ada.Finalization.Limited_Controlled and Videolib.Sources.Source_Adapter with record
      Transfer  : Videolib.Internal.Network.Fetches.Fetch;
      Set       : Videolib.Network.Rules.Rule_Set;
      Token     : Videolib.Limits.Cancellation_Token;
      Address   : Ada.Strings.Unbounded.Unbounded_String;
      Mark      : Ada.Strings.Unbounded.Unbounded_String;
      Opened    : Boolean := False;
      Ranges    : Boolean := False;
      Has_Total : Boolean := False;
      Total     : Videolib.Byte_Count := 0;
      Blocks    : Blocks_Access;
      Clock     : Videolib.Natural_64 := 0;
      Bytes     : Videolib.Byte_Count := 0;
      Asked     : Natural := 0;
   end record;

   --  Closes the file.
   --  @param Item The file being finalized.
   overriding procedure Finalize (Item : in out File);

end Videolib.Network.Files;
