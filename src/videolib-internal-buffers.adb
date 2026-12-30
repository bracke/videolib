with Ada.Unchecked_Deallocation;
with System.Atomic_Operations.Integer_Arithmetic;

package body Videolib.Internal.Buffers is

   package Atomics is new System.Atomic_Operations.Integer_Arithmetic (Counter);

   type Counter_Access is access all Counter;

   procedure Free_Bytes is new Ada.Unchecked_Deallocation (Byte_Array, Byte_Array_Access);
   procedure Free_Cell is new Ada.Unchecked_Deallocation (Storage_Cell, Cell_Access);
   procedure Free_Counter is new Ada.Unchecked_Deallocation (Counter, Counter_Access);

   procedure Free_Source is new Ada.Unchecked_Deallocation (Late_Source'Class, Late_Access);

   protected body Fetch_Turn is
      entry Take when not Taken is
      begin
         Taken := True;
      end Take;

      procedure Give is
      begin
         Taken := False;
      end Give;
   end Fetch_Turn;

   overriding procedure Finalize (Cell : in out Storage_Cell) is
   begin
      if Cell.Source /= null then
         Free_Source (Cell.Source);
      end if;
      if Cell.Bytes /= null then
         Free_Bytes (Cell.Bytes);
      end if;
      if Cell.Charged > 0 then
         Memory_Budget.Release (Cell.Account, Cell.Charged);
         Cell.Charged := 0;
      end if;
   end Finalize;

   function Null_Buffer return Shared_Buffer is (Ada.Finalization.Controlled with Cell => null, Count => null);

   procedure Allocate
     (Item     : out Shared_Buffer;
      Account  : Memory_Budget.Account;
      Length   : Byte_Count;
      Status   : out Status_Code;
      Reserved : Boolean := False)
   is
      Charge : Byte_Count;
   begin
      Item := Null_Buffer;
      if Length > Byte_Count (Byte_Offset'Last) - Overhead then
         Status := Over_Limit;
         return;
      end if;
      Charge := Length + Overhead;
      if Reserved then
         Status := Ok;
      else
         Memory_Budget.Reserve (Account, Charge, Status);
      end if;
      if Status /= Ok then
         return;
      end if;
      declare
         Cell  : Cell_Access := null;
         Count : Counter_Access := null;
      begin
         Cell := new Storage_Cell;
         Cell.Account := Account;
         Cell.Charged := Charge;
         Cell.Bytes := new Byte_Array'(1 .. Byte_Offset (Length) => 0);
         Count := new Counter'(1);
         Item.Cell := Cell;
         Item.Count := Count;
      exception
         when Storage_Error =>
            if Cell /= null then
               --  Finalising the cell frees what was allocated and releases the charge.
               Free_Cell (Cell);
            else
               Memory_Budget.Release (Account, Charge);
            end if;
            if Count /= null then
               Free_Counter (Count);
            end if;
            Item := Null_Buffer;
            Status := Out_Of_Memory;
      end;
   end Allocate;

   procedure Allocate_Copy
     (Item    : out Shared_Buffer;
      Account : Memory_Budget.Account;
      Data    : Byte_Array;
      Status  : out Status_Code) is
   begin
      Allocate (Item, Account, Byte_Count (Data'Length), Status);
      if Status = Ok then
         Item.Cell.Bytes.all := Data;
      end if;
   end Allocate_Copy;

   function Is_Null (Item : Shared_Buffer) return Boolean is (Item.Cell = null);

   function Data (Item : Shared_Buffer) return not null Byte_Array_Access is
      Cell : constant Cell_Access := Item.Cell;
   begin
      if Cell.Waiting then
         Cell.Source.Turn.Take;
         begin
            if Cell.Waiting then
               Fill (Cell.Source.all, Cell.Bytes.all);
               Cell.Waiting := False;
            end if;
         exception
            when others =>
               Cell.Source.Turn.Give;
               raise;
         end;
         Cell.Source.Turn.Give;
      end if;
      return Cell.Bytes;
   end Data;

   procedure Attach (Item : Shared_Buffer; Source : not null Late_Access) is
   begin
      Item.Cell.Source := Source;
      Item.Cell.Waiting := True;
   end Attach;

   function Source_Of (Item : Shared_Buffer) return Late_Access is
     (if Item.Cell = null then null else Item.Cell.Source);

   function Length (Item : Shared_Buffer) return Byte_Count is
     (if Item.Cell = null then 0 else Byte_Count (Item.Cell.Bytes'Length));

   function Use_Count (Item : Shared_Buffer) return Natural is
     (if Item.Count = null then 0 else Natural (Item.Count.all));

   procedure Clear (Item : in out Shared_Buffer) is
      Cell  : Cell_Access := Item.Cell;
      Count : Counter_Access := Counter_Access (Item.Count);
   begin
      Item.Cell := null;
      Item.Count := null;
      if Cell /= null and then Atomics.Atomic_Fetch_And_Subtract (Count.all, 1) = 1 then
         Free_Cell (Cell);
         Free_Counter (Count);
      end if;
   end Clear;

   overriding procedure Adjust (Item : in out Shared_Buffer) is
   begin
      if Item.Count /= null then
         Atomics.Atomic_Add (Item.Count.all, 1);
      end if;
   end Adjust;

   overriding procedure Finalize (Item : in out Shared_Buffer) is
   begin
      Clear (Item);
   end Finalize;

end Videolib.Internal.Buffers;
