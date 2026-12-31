with Ada.Real_Time;
with Ada.Strings.Unbounded;
with Videolib.Limits;
with Videolib.Network.Rules;
private with Http_Client.Response_Streams;

package Videolib.Internal.Network.Fetches is

   --  @summary
   --  One resource, or a range of it, read over HTTP or HTTPS.
   --  @description
   --  A Fetch asks for a resource and gives its bytes in order. Redirects are followed one by one, each checked against
   --  the rules. A transfer that stalls, or creeps along slower than the rules allow, ends with Timed_Out. When the
   --  connection breaks and the server serves ranges, the transfer goes on where it stopped, provided that the
   --  resource is still the same. Certificates are always verified.


   --  A transfer.
   type Fetch is limited private;

   --  Ask for a resource.
   --  @param Item The transfer; what it did before is given up.
   --  @param Address The address.
   --  @param Set The rules.
   --  @param Status Ok; Invalid_Argument when the rules forbid the address or one it leads to; Unreadable when the
   --  server refuses it or does not have it; Not_Seekable when it does not serve ranges and From is not 0; Io_Error;
   --  Timed_Out; or Cancelled.
   --  @param Origin The address the caller gave, for the rule on other hosts; empty for Address itself.
   --  @param Parent The address of the document that named this one; empty for the caller's own.
   --  @param From The first byte wanted.
   --  @param Count How many bytes; 0 for all that follow.
   --  @param Token Ends the transfer when cancelled.
   procedure Open
     (Item    : in out Fetch;
      Address : String;
      Set     : Videolib.Network.Rules.Rule_Set;
      Status  : out Videolib.Status_Code;
      Origin  : String := "";
      Parent  : String := "";
      From    : Videolib.Byte_Count := 0;
      Count   : Videolib.Byte_Count := 0;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

   --  The next bytes.
   --  @param Item The transfer.
   --  @param Buffer The bytes.
   --  @param Last The index of the last one; Buffer'First - 1 at the end.
   --  @param Status Ok; Timed_Out; Cancelled; Truncated when the resource ended early; Io_Error; or Invalid_State.
   procedure Read
     (Item   : in out Fetch;
      Buffer : out Videolib.Byte_Array;
      Last   : out Videolib.Byte_Offset;
      Status : out Videolib.Status_Code);

   --  Close the connection. Idempotent.
   --  @param Item The transfer.
   procedure Close (Item : in out Fetch);

   --  Whether Read may be called.
   --  @param Item The transfer.
   --  @return True between Open and Close.
   function Is_Open (Item : Fetch) return Boolean;

   --  The address after redirects, to which the references in a document are relative.
   --  @param Item The transfer.
   --  @return The address.
   function Final_Address (Item : Fetch) return String;

   --  Whether the size of the whole resource is known.
   --  @param Item The transfer.
   --  @return True when Size is meaningful.
   function Size_Known (Item : Fetch) return Boolean;

   --  The size of the whole resource.
   --  @param Item The transfer.
   --  @return The bytes.
   function Size (Item : Fetch) return Videolib.Byte_Count;

   --  Whether the server serves ranges of it.
   --  @param Item The transfer.
   --  @return True when it answered with one or announced them.
   function Serves_Ranges (Item : Fetch) return Boolean;

   --  The place in the resource of the next byte that Read gives.
   --  @param Item The transfer.
   --  @return The offset.
   function Position (Item : Fetch) return Videolib.Byte_Count;

   --  The server's time, from its Date header.
   --  @param Item The transfer.
   --  @param Time Nanoseconds since 1970.
   --  @param Known Whether the server told it.
   procedure Get_Date (Item : Fetch; Time : out Videolib.Tick; Known : out Boolean);

   --  What identifies this version of the resource: its strong ETag, else its Last-Modified.
   --  @param Item The transfer.
   --  @return The text; empty when the server names neither.
   function Version (Item : Fetch) return String;

private

   type Fetch is limited record
      Stream    : Http_Client.Response_Streams.Streaming_Response;
      Active    : Boolean := False;
      Set       : Videolib.Network.Rules.Rule_Set;
      Token     : Videolib.Limits.Cancellation_Token;
      Address   : Ada.Strings.Unbounded.Unbounded_String;
      Origin    : Ada.Strings.Unbounded.Unbounded_String;
      Parent    : Ada.Strings.Unbounded.Unbounded_String;
      Final     : Ada.Strings.Unbounded.Unbounded_String;
      Mark      : Ada.Strings.Unbounded.Unbounded_String;
      Date      : Ada.Strings.Unbounded.Unbounded_String;
      --  Where Read stands, and where it ends when that is known.
      Next      : Videolib.Byte_Count := 0;
      Stop      : Videolib.Byte_Count := 0;
      Has_Stop  : Boolean := False;
      Total     : Videolib.Byte_Count := 0;
      Has_Total : Boolean := False;
      Ranges    : Boolean := False;
      Tried     : Natural := 0;
      --  The current stretch over which the speed is measured: the time spent waiting for bytes, and how many came.
      Spent     : Ada.Real_Time.Time_Span := Ada.Real_Time.Time_Span_Zero;
      Got       : Videolib.Byte_Count := 0;
   end record;

end Videolib.Internal.Network.Fetches;
