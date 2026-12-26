private with Ada.Finalization;
with Videolib.Internal.Memory_Budget;

--  @summary
--  Charged, reference-counted byte storage.
--  @description
--  A Shared_Buffer owns one heap Byte_Array charged to a memory account. Copies share the storage; the
--  last copy to go frees it and releases the charge. Allocate reserves first and allocates second, and an
--  allocation failure (Storage_Error) releases the reservation and reports Out_Of_Memory. Storage is
--  writable only through Data while the creator still holds the only copy; once shared it is read-only by
--  convention, which the packet and frame layers enforce by exposing constant views only.
package Videolib.Internal.Buffers is

   type Byte_Array_Access is access Byte_Array;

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

   --  Its length in bytes.
   function Length (Item : Shared_Buffer) return Byte_Count;

   --  The number of copies sharing it.
   function Use_Count (Item : Shared_Buffer) return Natural;

   --  Drop this copy.
   procedure Clear (Item : in out Shared_Buffer);

private
   type Storage_Cell is new Ada.Finalization.Limited_Controlled with record
      Bytes   : Byte_Array_Access := null;
      Charged : Byte_Count := 0;
      Account : Memory_Budget.Account;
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
