with Ada.Finalization;
with Ada.Strings.Unbounded;
with Videolib.Limits;
with Videolib.Internal.Network.Playlists;
with Videolib.Network.Rules;

package Videolib.Internal.Network.Downloads is

   --  @summary
   --  Resources read whole into memory.

   use type Videolib.Byte_Offset;

   type Bytes_Access is access Videolib.Byte_Array;

   --  Bytes 1 .. Last of Data.all; Data may be longer, or null while nothing was read.
   type Buffer is new Ada.Finalization.Limited_Controlled with record
      Data : Bytes_Access;
      Last : Videolib.Byte_Offset := 0;
   end record;

   overriding procedure Finalize (Item : in out Buffer);

   --  Make room for Count bytes, keeping those there are.
   procedure Reserve (Item : in out Buffer; Count : Videolib.Byte_Offset);

   --  Add bytes at the end.
   procedure Append (Item : in out Buffer; Data : Videolib.Byte_Array);

   --  The bytes as text.
   function Text (Item : Buffer) return String;

   --  Where and how something is fetched.
   type Context is record
      Set    : Videolib.Network.Rules.Rule_Set;
      Origin : Ada.Strings.Unbounded.Unbounded_String;
      Token  : Videolib.Limits.Cancellation_Token;
   end record;

   --  Read a resource and append it to Item. Final is its address after redirects. More than Maximum bytes are
   --  Over_Limit; a range that comes back shorter than asked is Truncated.
   procedure Get
     (Item    : in out Buffer;
      Where   : Videolib.Internal.Network.Playlists.Resource;
      Parent  : String;
      Rules   : Context;
      Maximum : Videolib.Byte_Count;
      Final   : out Ada.Strings.Unbounded.Unbounded_String;
      Status  : out Videolib.Status_Code);

end Videolib.Internal.Network.Downloads;
