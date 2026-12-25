package body Videolib.Internal.Work_Budget is

   use type Ada.Real_Time.Time;
   use type Ada.Real_Time.Time_Span;

   --  Read the clock at most once per this many charges.
   Clock_Interval : constant := 4_096;

   function Start
     (Limit    : Natural_64;
      Token    : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token;
      Deadline : Ada.Real_Time.Time_Span := Ada.Real_Time.Time_Span_Zero) return Budget
   is
      Result : Budget;
   begin
      Result.Limit := Limit;
      Result.Token := Token;
      if Deadline > Ada.Real_Time.Time_Span_Zero then
         Result.Has_Deadline := True;
         Result.Deadline := Ada.Real_Time.Clock + Deadline;
      end if;
      return Result;
   end Start;

   procedure Check (Item : in out Budget; Status : in out Status_Code) is
   begin
      if Status /= Ok then
         return;
      end if;
      if Videolib.Limits.Is_Cancelled (Item.Token) then
         Status := Cancelled;
      elsif Item.Has_Deadline then
         Item.Since_Clock := Item.Since_Clock + 1;
         if Item.Since_Clock >= Clock_Interval then
            Item.Since_Clock := 0;
            if Ada.Real_Time.Clock > Item.Deadline then
               Status := Timed_Out;
            end if;
         end if;
      end if;
   end Check;

   procedure Charge (Item : in out Budget; Units : Natural_64; Status : in out Status_Code) is
   begin
      if Status /= Ok then
         return;
      end if;
      if Units > Item.Limit or else Item.Used > Item.Limit - Units then
         Item.Used := Item.Limit;
         Status := Over_Limit;
         return;
      end if;
      Item.Used := Item.Used + Units;
      Check (Item, Status);
   end Charge;

   procedure Restart (Item : in out Budget) is
   begin
      Item.Used := 0;
      Item.Since_Clock := 0;
   end Restart;

end Videolib.Internal.Work_Budget;
