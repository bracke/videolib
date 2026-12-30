with Ada.Containers.Indefinite_Vectors;

package Videolib.Network.Rules is

   --  @summary
   --  Which addresses may be connected to, and the limits of every transfer.
   --  @description
   --  A playlist or manifest can name any address, and a server can redirect to any other. Each one is checked against
   --  the caller's rules before a connection is opened, redirects included.
   --
   --  Hosts are compared by name, as written in the address; what a name resolves to is not examined. A program that
   --  must keep servers out of its own network therefore lists the hosts it trusts.


   --  Hosts by name.
   package Host_Lists is new Ada.Containers.Indefinite_Vectors (Positive, String);

   --  The rules and limits.
   --  @field Allow_HTTP Whether addresses without encryption are allowed.
   --  @field Allow_Downgrade Whether something fetched over HTTPS may lead to an address of plain HTTP.
   --  @field Allow_Other_Hosts Whether playlists, manifests and redirects may lead to hosts other than the first
   --  address's. Not used when Hosts names some.
   --  @field Hosts When not empty, only these hosts are allowed: names, or "*.example.org" for every name below it.
   --  @field Max_Redirects The most redirects followed for one transfer.
   --  @field Connect_Limit Seconds within which a connection must open.
   --  @field Stall_Limit Seconds without data after which a transfer has failed.
   --  @field Least_Speed Bytes per second that a transfer must reach on average over every Stall_Limit.
   --  @field Retries How often a failed transfer is tried again, going on where it stopped.
   --  @field Max_Document Bytes of the longest playlist, manifest or key.
   --  @field Max_Segment Bytes of the longest segment.
   type Rule_Set is record
      Allow_HTTP        : Boolean := True;
      Allow_Downgrade   : Boolean := False;
      Allow_Other_Hosts : Boolean := True;
      Hosts             : Host_Lists.Vector;
      Max_Redirects     : Natural := 5;
      Connect_Limit     : Positive := 10;
      Stall_Limit       : Positive := 10;
      Least_Speed       : Natural := 256;
      Retries           : Natural := 3;
      Max_Document      : Videolib.Byte_Count := 4 * 1024 * 1024;
      Max_Segment       : Videolib.Byte_Count := 128 * 1024 * 1024;
   end record;

   --  Whether an address may be connected to.
   --  @param Set The rules.
   --  @param Address The address.
   --  @param Origin The address the caller gave; the same as Address for that one itself.
   --  @param From The address that led to this one; empty for the caller's own.
   --  @return True when the rules allow it.
   function Allowed (Set : Rule_Set; Address, Origin : String; From : String := "") return Boolean;

end Videolib.Network.Rules;
