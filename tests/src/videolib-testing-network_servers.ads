with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Finalization;
with Ada.Strings.Unbounded;
with GNAT.Sockets;

--  @summary
--  An HTTP server on this computer for the tests, which also misbehaves when it is told to.
package Videolib.Testing.Network_Servers is

   use Ada.Strings.Unbounded;

   type Bytes_Access is access constant Videolib.Byte_Array;

   --  How a resource is served.
   --  @field Content Its bytes; null for none.
   --  @field Kind The Content-Type.
   --  @field Tag The ETag, with its quotes; empty for none.
   --  @field Ranges Whether ranges are served.
   --  @field Chunked Send it in chunks, without its size.
   --  @field Code The status when not 200 or 206.
   --  @field Location Where a redirect leads.
   --  @field Break_After Close the connection after so many bytes of an answer; 0 for never.
   --  @field Breaks How many answers break off so.
   --  @field Stall_After Send nothing more after so many bytes, but keep the connection; 0 for never.
   --  @field Pause Seconds between pieces of Piece bytes.
   --  @field Piece The size of the pieces with a Pause.
   --  @field Next_Tag The ETag of every answer after the first; empty for Tag.
   type Resource is record
      Content     : Bytes_Access;
      Kind        : Unbounded_String := To_Unbounded_String ("application/octet-stream");
      Tag         : Unbounded_String := To_Unbounded_String ("""one""");
      Ranges      : Boolean := True;
      Chunked     : Boolean := False;
      Code        : Positive := 200;
      Location    : Unbounded_String;
      Break_After : Videolib.Byte_Count := 0;
      Breaks      : Natural := 0;
      Stall_After : Videolib.Byte_Count := 0;
      Pause       : Duration := 0.0;
      Piece       : Positive := 1;
      Next_Tag    : Unbounded_String;
   end record;

   type Server is tagged limited private;

   --  Listen on a free port of 127.0.0.1.
   procedure Start (Item : in out Server);

   --  The address of a path that begins with "/".
   function Address (Item : Server; Path : String) return String;

   --  Serve a resource at a path, in place of what was there.
   procedure Put (Item : in out Server; Path : String; What : Resource);

   --  Serve text.
   procedure Put_Text (Item : in out Server; Path : String; Text : String; Kind : String := "text/plain");

   procedure Remove (Item : in out Server; Path : String);

   --  How often a path was asked for, whether it exists or not.
   function Hits (Item : Server; Path : String) return Natural;

   --  Stop listening and end every connection.
   procedure Stop (Item : in out Server);

private

   package Resource_Maps is new Ada.Containers.Indefinite_Ordered_Maps (String, Resource);
   package Count_Maps is new Ada.Containers.Indefinite_Ordered_Maps (String, Natural);

   protected type Shelf is
      procedure Put (Path : String; What : Resource);
      procedure Remove (Path : String);
      --  Take what is to be sent, counting the request and a break.
      procedure Ask (Path : String; What : out Resource; Found : out Boolean);
      function Hits (Path : String) return Natural;
      procedure Close;
      function Closing return Boolean;
   private
      Things : Resource_Maps.Map;
      Asked  : Count_Maps.Map;
      Over   : Boolean := False;
   end Shelf;
   type Shelf_Access is access Shelf;

   task type Listener is
      entry Start (Socket : GNAT.Sockets.Socket_Type; Shelf : Shelf_Access);
   end Listener;
   type Listener_Access is access Listener;

   type Server is new Ada.Finalization.Limited_Controlled with record
      Socket  : GNAT.Sockets.Socket_Type := GNAT.Sockets.No_Socket;
      Port    : Natural := 0;
      Things  : Shelf_Access;
      Works   : Listener_Access;
   end record;

   overriding procedure Finalize (Item : in out Server);

end Videolib.Testing.Network_Servers;
