with Ada.Real_Time;
with Videolib.Limits;

--  @summary
--  Per-operation work accounting, cancellation and deadline checks.
--  @description
--  Charge adds units and reports Over_Limit once the limit is passed, Cancelled once the token is set and
--  Timed_Out once the optional deadline passed. Status arguments are sticky: once a charge fails, later
--  charges leave the failure in place, so a loop may charge unconditionally and test once.
package Videolib.Internal.Work_Budget is

   --  The work state of one operation.
   type Budget is record
      Limit        : Natural_64 := 0;
      Used         : Natural_64 := 0;
      Token        : Videolib.Limits.Cancellation_Token;
      Has_Deadline : Boolean := False;
      Deadline     : Ada.Real_Time.Time := Ada.Real_Time.Time_First;
      Since_Clock  : Natural := 0;
   end record;

   --  A budget for one operation.
   function Start
     (Limit    : Natural_64;
      Token    : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token;
      Deadline : Ada.Real_Time.Time_Span := Ada.Real_Time.Time_Span_Zero) return Budget;

   --  Charge Units; Status is left alone unless it is Ok.
   procedure Charge (Item : in out Budget; Units : Natural_64; Status : in out Status_Code);

   --  Check cancellation and deadline without charging.
   procedure Check (Item : in out Budget; Status : in out Status_Code);

   --  Start a new operation's count, keeping the token and deadline.
   procedure Restart (Item : in out Budget);

end Videolib.Internal.Work_Budget;
