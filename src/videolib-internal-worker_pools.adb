with Ada.Unchecked_Deallocation;

package body Videolib.Internal.Worker_Pools is

   use Ada.Exceptions;

   --  A helper takes parts until the pool stops.
   task type Helper (Control : not null Dispatcher_Access);

   protected body Dispatcher is

      procedure Offer (Work : Job_Access; Parts : Natural) is
      begin
         Current := Work;
         Total := Parts;
         Next := 0;
         Done := 0;
         Running := 0;
         Has_Error := False;
         Error_Part := Natural'Last;
      end Offer;

      procedure Extend is
      begin
         Total := Total + 1;
      end Extend;

      procedure Truncate is
      begin
         Total := Next;
      end Truncate;

      entry Take (Work : out Job_Access; Part : out Natural; Stopping : out Boolean)
        when Stopped or else (Current /= null and then Next < Total) is
      begin
         Work := Current;
         Part := Next;
         Stopping := Stopped;
         if not Stopped then
            Next := Next + 1;
            Running := Running + 1;
            Most := Natural'Max (Most, Running);
         end if;
      end Take;

      procedure Try_Take (Work : out Job_Access; Part : out Natural; Found : out Boolean) is
      begin
         Work := Current;
         Part := Next;
         Found := Current /= null and then Next < Total;
         if Found then
            Next := Next + 1;
            Running := Running + 1;
            Most := Natural'Max (Most, Running);
         end if;
      end Try_Take;

      procedure Finish (Part : Natural; Failed : Boolean; Occurrence : Exception_Occurrence) is
      begin
         Done := Done + 1;
         Running := Running - 1;
         if Failed and then Part < Error_Part then
            Save_Occurrence (Error, Occurrence);
            Has_Error := True;
            Error_Part := Part;
         end if;
      end Finish;

      entry Await when Done = Total is
      begin
         Current := null;
      end Await;

      procedure Failure (Failed : out Boolean; Occurrence : out Exception_Occurrence) is
      begin
         Failed := Has_Error;
         if Has_Error then
            Save_Occurrence (Occurrence, Error);
         end if;
      end Failure;

      procedure Shut_Down is
      begin
         Stopped := True;
      end Shut_Down;

      function Peak return Natural is (Most);
   end Dispatcher;

   --  Run one part, capturing what it raises.
   procedure Run_Part (Work : Job_Access; Part : Natural; Failed : out Boolean; Occurrence : out Exception_Occurrence)
   is
   begin
      Failed := False;
      Work.Run (Part);
   exception
      when E : others =>
         Failed := True;
         Save_Occurrence (Occurrence, E);
   end Run_Part;

   task body Helper is
      Work     : Job_Access;
      Part     : Natural;
      Stopping : Boolean;
   begin
      loop
         Control.Take (Work, Part, Stopping);
         exit when Stopping;
         declare
            Failed     : Boolean;
            Occurrence : Exception_Occurrence;
         begin
            Run_Part (Work, Part, Failed, Occurrence);
            Control.Finish (Part, Failed, Occurrence);
         end;
      end loop;
   end Helper;

   procedure Free is new Ada.Unchecked_Deallocation (Helper, Helper_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Dispatcher, Dispatcher_Access);

   procedure Start (Item : in out Pool; Helpers : Natural) is
   begin
      Stop (Item);
      Item.Serial_Peak := 0;
      if Helpers = 0 then
         return;
      end if;
      Item.Control := new Dispatcher;
      for I in 1 .. Helpers loop
         Item.Tasks (I) := new Helper (Item.Control);
      end loop;
      Item.Count := Helpers;
   end Start;

   function Helpers (Item : Pool) return Natural is (Item.Count);

   procedure Execute (Item : in out Pool; Work : aliased in out Job'Class; Parts : Natural) is
      Failed     : Boolean := False;
      Occurrence : Exception_Occurrence;
   begin
      if Parts = 0 then
         return;
      end if;
      if Item.Count = 0 then
         --  The serial reference path: every part in order on the caller.
         Item.Serial_Peak := 1;
         for Part in 0 .. Parts - 1 loop
            declare
               Part_Failed : Boolean;
               Part_Error  : Exception_Occurrence;
            begin
               Run_Part (Work'Unchecked_Access, Part, Part_Failed, Part_Error);
               if Part_Failed and then not Failed then
                  Failed := True;
                  Save_Occurrence (Occurrence, Part_Error);
               end if;
            end;
         end loop;
      else
         --  Work'Unchecked_Access: the helpers drop the job before Await returns, so the access never outlives
         --  this call.
         Item.Control.Offer (Work'Unchecked_Access, Parts);
         loop
            declare
               Taken      : Job_Access;
               Part       : Natural;
               Found      : Boolean;
               Part_Error : Exception_Occurrence;
            begin
               Item.Control.Try_Take (Taken, Part, Found);
               exit when not Found;
               Run_Part (Taken, Part, Failed, Part_Error);
               Item.Control.Finish (Part, Failed, Part_Error);
            end;
         end loop;
         Item.Control.Await;
         Item.Control.Failure (Failed, Occurrence);
      end if;
      if Failed then
         Reraise_Occurrence (Occurrence);
      end if;
   end Execute;

   procedure Open_Stream (Item : in out Pool; Work : aliased in out Job'Class) is
   begin
      --  Work'Unchecked_Access: the helpers drop the job before Close_Stream returns, which the caller calls
      --  while the job still exists.
      Item.Control.Offer (Work'Unchecked_Access, 0);
   end Open_Stream;

   procedure Add_Part (Item : in out Pool) is
   begin
      Item.Control.Extend;
   end Add_Part;

   procedure Run_Next_Part (Item : in out Pool) is
      Work       : Job_Access;
      Part       : Natural;
      Found      : Boolean;
      Failed     : Boolean;
      Occurrence : Exception_Occurrence;
   begin
      Item.Control.Try_Take (Work, Part, Found);
      if Found then
         Run_Part (Work, Part, Failed, Occurrence);
         Item.Control.Finish (Part, Failed, Occurrence);
      end if;
   end Run_Next_Part;

   procedure Close_Stream (Item : in out Pool) is
      Failed     : Boolean;
      Occurrence : Exception_Occurrence;
   begin
      Item.Control.Truncate;
      Item.Control.Await;
      Item.Control.Failure (Failed, Occurrence);
      if Failed then
         Reraise_Occurrence (Occurrence);
      end if;
   end Close_Stream;

   procedure Stop (Item : in out Pool) is
   begin
      if Item.Control = null then
         return;
      end if;
      Item.Control.Shut_Down;
      for I in 1 .. Item.Count loop
         while not Item.Tasks (I)'Terminated loop
            delay 0.000_1;
         end loop;
         Free (Item.Tasks (I));
      end loop;
      Item.Count := 0;
      Free (Item.Control);
   end Stop;

   function Peak_Concurrency (Item : Pool) return Natural is
     (if Item.Control = null then Item.Serial_Peak else Item.Control.Peak);

   overriding procedure Finalize (Item : in out Pool) is
   begin
      Stop (Item);
   end Finalize;

   protected body Progress_Board is
      procedure Clear is
      begin
         Positions := [others => 0];
      end Clear;

      procedure Set (Part : Natural; Position : Natural) is
      begin
         Positions (Part) := Natural'Max (Positions (Part), Position);
         if Queue (Current)'Count > 0 then
            Open (Current) := True;
            Current := 1 - Current;
         end if;
      end Set;

      entry Wait_For (Part : Natural; Position : Natural; Reached : out Natural) when True is
      begin
         Reached := Positions (Part);
         if Positions (Part) < Position then
            requeue Queue (Current);
         end if;
      end Wait_For;

      entry Queue (for Q in Queue_Index) (Part : Natural; Position : Natural; Reached : out Natural) when Open (Q) is
      begin
         if Queue (Q)'Count = 0 then
            Open (Q) := False;
         end if;
         Reached := Positions (Part);
         if Positions (Part) < Position then
            requeue Queue (1 - Q);
         end if;
      end Queue;
   end Progress_Board;

   procedure Reset (Item : in out Progress) is
   begin
      Item.Board.Clear;
   end Reset;

   procedure Publish (Item : in out Progress; Part : Natural; Position : Natural) is
   begin
      Item.Board.Set (Part, Position);
   end Publish;

   procedure Wait (Item : in out Progress; Part : Natural; Position : Natural; Reached : out Natural) is
   begin
      Item.Board.Wait_For (Part, Position, Reached);
   end Wait;
end Videolib.Internal.Worker_Pools;
