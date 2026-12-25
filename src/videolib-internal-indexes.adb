package body Videolib.Internal.Indexes is

   procedure Start
     (Item        : in out Index;
      Account     : Memory_Budget.Account;
      Max_Entries : Natural_64;
      Entry_Cost  : Byte_Count := 48) is
   begin
      Clear (Item);
      Item.Account := Account;
      Item.Max_Entries := Max_Entries;
      Item.Entry_Cost := Entry_Cost;
   end Start;

   procedure Append (Item : in out Index; Time : Tick; Where : Position; Status : out Status_Code) is
   begin
      if Natural_64 (Item.Points.Length) >= Item.Max_Entries then
         Status := Over_Limit;
         return;
      end if;
      Memory_Budget.Reserve (Item.Account, Item.Entry_Cost, Status);
      if Status /= Ok then
         return;
      end if;
      Item.Charged := Item.Charged + Item.Entry_Cost;
      if not Item.Points.Is_Empty and then Time < Item.Points.Last_Element.Time then
         Item.Ordered := False;
      end if;
      Item.Points.Append (Sync_Point'(Time => Time, Where => Where));
   end Append;

   function Locate (Item : Index; Target : Tick; Choice : Side) return Natural is
      Count : constant Natural := Natural (Item.Points.Length);
   begin
      if Count = 0 then
         return 0;
      end if;
      if Item.Ordered then
         --  Binary search for the first entry later than the target (At_Or_Before) or at or after it.
         declare
            Low  : Natural := 1;
            High : Natural := Count + 1;
            Mid  : Natural;
         begin
            while Low < High loop
               Mid := Low + (High - Low) / 2;
               if (if Choice = At_Or_Before then Item.Points (Mid).Time <= Target
                   else Item.Points (Mid).Time < Target)
               then
                  Low := Mid + 1;
               else
                  High := Mid;
               end if;
            end loop;
            if Choice = At_Or_Before then
               return Low - 1;
            else
               return (if Low <= Count then Low else 0);
            end if;
         end;
      end if;
      declare
         Best : Natural := 0;
      begin
         for K in 1 .. Count loop
            declare
               T : constant Tick := Item.Points (K).Time;
            begin
               if Choice = At_Or_Before then
                  if T <= Target and then (Best = 0 or else T >= Item.Points (Best).Time) then
                     Best := K;
                  end if;
               elsif T >= Target and then (Best = 0 or else T < Item.Points (Best).Time) then
                  Best := K;
               end if;
            end;
         end loop;
         return Best;
      end;
   end Locate;

   procedure Clear (Item : in out Index) is
   begin
      if Item.Charged > 0 then
         Memory_Budget.Release (Item.Account, Item.Charged);
         Item.Charged := 0;
      end if;
      Item.Points.Clear;
      Item.Ordered := True;
   end Clear;

end Videolib.Internal.Indexes;
