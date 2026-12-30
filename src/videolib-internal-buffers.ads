with Ada.Finalization;
with Videolib.Internal.Memory_Budget;

--  @summary
--  Charged, reference-counted byte storage.
--  @description
--  A Shared_Buffer owns one heap Byte_Array charged to a memory account. Copies share the storage; the
--  last copy to go frees it and releases the charge. Allocate reserves first and allocates second, and an
--  allocation failure (Storage_Error) releases the reservation and reports Out_Of_Memory. Storage is
--  writable only through Data while the creator still holds the only copy; once shared it is read-only by
--  convention, which the packet and frame layers enforce by exposing constant views only.
--
--  A buffer may have a source of its bytes elsewhere, on a graphics card: they are fetched when Data is first asked
--  for, by whichever task that is, and never when nobody asks.
package Videolib.Internal.Buffers is

   type Byte_Array_Access is access Byte_Array;

   --  Where the bytes of a buffer come from when they are first needed. It lives as long as the buffer.
   type Late_Source is abstract limited new Ada.Finalization.Limited_Controlled with private;
   type Late_Access is access Late_Source'Class;

   --  Write all bytes that the buffer is to have. This cannot fail.
   procedure Fill (From : in out Late_Source; Target : in out Byte_Array) is abstract;

   --  Shared charged storage, or null.
   type Shared_Buffer is tagged private;

   --  The null buffer.
   function Null_Buffer return Shared_Buffer;

   --  The bookkeeping charged with every buffer, so that a flood of empty buffers is charged too.
   Overhead : constant Byte_Count := 64;

   --  Reserve and allocate Length bytes (zero-filled) from Account. With Reserved the caller has already
   --  reserved Length + Overhead bytes there: the buffer takes that charge over, and on failure releases it.
   procedure Allocate
     (Item     : out Shared_Buffer;
      Account  : Memory_Budget.Account;
      Length   : Byte_Count;
      Status   : out Status_Code;
      Reserved : Boolean := False);

   --  Allocate and fill from Data.
   procedure Allocate_Copy
     (Item    : out Shared_Buffer;
      Account : Memory_Budget.Account;
      Data    : Byte_Array;
      Status  : out Status_Code);

   function Is_Null (Item : Shared_Buffer) return Boolean;

   --  The storage, indexed from 1.
   function Data (Item : Shared_Buffer) return not null Byte_Array_Access
     with Pre => not Is_Null (Item);

   --  Give the only copy of a buffer a source, which it takes over.
   procedure Attach (Item : Shared_Buffer; Source : not null Late_Access)
     with Pre => not Is_Null (Item) and then Use_Count (Item) = 1 and then Source_Of (Item) = null;

   --  The source of its bytes, also after they were fetched; null for most buffers.
   function Source_Of (Item : Shared_Buffer) return Late_Access;

   --  Its length in bytes.
   function Length (Item : Shared_Buffer) return Byte_Count;

   --  The number of copies sharing it.
   function Use_Count (Item : Shared_Buffer) return Natural;

   --  Drop this copy.
   procedure Clear (Item : in out Shared_Buffer);

private
   --  Lets one task fetch while others that need the bytes wait.
   protected type Fetch_Turn is
      entry Take;
      procedure Give;
   private
      Taken : Boolean := False;
   end Fetch_Turn;

   type Late_Source is abstract limited new Ada.Finalization.Limited_Controlled with record
      Turn : Fetch_Turn;
   end record;

   type Storage_Cell is new Ada.Finalization.Limited_Controlled with record
      Bytes   : Byte_Array_Access := null;
      Charged : Byte_Count := 0;
      Account : Memory_Budget.Account;
      Source  : Late_Access := null;
      Waiting : Boolean := False with Atomic;   --  the bytes were not fetched yet
   end record;
   overriding procedure Finalize (Cell : in out Storage_Cell);

   type Cell_Access is access Storage_Cell;

   type Counter is range 0 .. 2 ** 31 - 1 with Atomic;

   type Shared_Buffer is new Ada.Finalization.Controlled with record
      Cell  : Cell_Access := null;
      Count : access Counter := null;
   end record;
   overriding procedure Adjust (Item : in out Shared_Buffer);
   overriding procedure Finalize (Item : in out Shared_Buffer);
end Videolib.Internal.Buffers;
