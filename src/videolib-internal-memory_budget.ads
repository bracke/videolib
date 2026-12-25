private with Videolib.Internal.Shared_Objects;

--  @summary
--  A shared, synchronised memory account: reserve before allocating, release on every exit path.
--  @description
--  An Account is shared by a session and by every charged object it produced (packets, frames, caches),
--  so a frame the caller retains keeps the account alive and keeps its bytes charged until it is released.
--  Reservations above the limit are refused with Over_Limit; nothing is allocated for them. A test hook
--  makes a chosen later reservation report Out_Of_Memory, to exercise rollback paths.
package Videolib.Internal.Memory_Budget is

   --  A shared account; copies designate the same account.
   type Account is tagged private;

   --  A new account.
   function Create (Limit : Byte_Count) return Account;

   --  Whether the account was created.
   function Is_Active (Item : Account) return Boolean;

   --  Charge Bytes: Ok, Over_Limit (nothing charged), Out_Of_Memory (injected failure) or Invalid_State
   --  (an account never created).
   procedure Reserve (Item : Account; Bytes : Byte_Count; Status : out Status_Code);

   --  Release Bytes charged earlier.
   procedure Release (Item : Account; Bytes : Byte_Count);

   --  Bytes charged now.
   function Live (Item : Account) return Byte_Count;

   --  The highest Live so far.
   function Peak (Item : Account) return Byte_Count;

   --  The limit.
   function Limit (Item : Account) return Byte_Count;

   --  Reservations made and refused so far.
   procedure Counts (Item : Account; Granted : out Natural_64; Refused : out Natural_64);

   --  Lower the limit (never raises it).
   procedure Tighten (Item : Account; New_Limit : Byte_Count);

   --  Test hook: the reservation after Skip more successful ones reports Out_Of_Memory, once.
   procedure Inject_Failure (Item : Account; Skip : Natural);

private
   protected type Ledger is
      procedure Set_Limit (Value : Byte_Count);
      procedure Reserve (Bytes : Byte_Count; Status : out Status_Code);
      procedure Release (Bytes : Byte_Count);
      procedure Inject (Skip : Natural);
      function Live return Byte_Count;
      function Peak return Byte_Count;
      function Limit return Byte_Count;
      function Granted return Natural_64;
      function Refused return Natural_64;
   private
      Max          : Byte_Count := 0;
      Used         : Byte_Count := 0;
      High         : Byte_Count := 0;
      Grants       : Natural_64 := 0;
      Refusals     : Natural_64 := 0;
      Fail_Pending : Boolean := False;
      Fail_Skip    : Natural := 0;
   end Ledger;

   package Ledgers is new Videolib.Internal.Shared_Objects (Ledger);

   type Account is tagged record
      Shared : Ledgers.Handle;
   end record;
end Videolib.Internal.Memory_Budget;
