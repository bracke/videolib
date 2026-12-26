private with Ada.Exceptions;
private with Ada.Finalization;

--  @summary
--  A fixed set of helper tasks that run the independent parts of one decoding step.
--  @description
--  A pool is started once, with the number of helper tasks a decoder may use, and stopped when the decoder
--  closes: no task is created per frame, slice, tile or block. Execute runs every part 0 .. Parts - 1 of a job
--  exactly once, on the helpers and on the calling task, and returns when all parts have finished. Parts are
--  taken in increasing order, each by whichever task is free, so a job must make its parts independent of one
--  another (disjoint outputs, read-only shared inputs) or order them itself (Progress). A pool without helpers
--  runs the parts in order on the caller: the serial reference path.
--
--  An exception raised by a part does not stop the others; once all have finished, Execute re-raises the
--  occurrence of the lowest-numbered part that raised. A pool is used by one task at a time.
--
--  A stream is a job whose parts are added one by one while earlier ones run (Open_Stream, Add_Part,
--  Close_Stream): the caller goes on in the meantime, and learns through a Progress when a part is done.
package Videolib.Internal.Worker_Pools is

   --  The most helper tasks a pool may run (Videolib.Limits.Hard_Maxima.Max_Workers).
   Max_Helpers : constant := 8;

   --  Work split into numbered parts.
   type Job is limited interface;

   --  Carry out one part.
   --  @param Item The job.
   --  @param Part The part, in 0 .. Parts - 1 of the Execute call.
   procedure Run (Item : in out Job; Part : Natural) is abstract;

   --  A pool of helper tasks.
   type Pool is limited private;

   --  A pool owned elsewhere (the decoder), used by a codec.
   type Pool_Access is access all Pool;

   --  Start Helpers helper tasks (none for the serial path). A started pool is stopped first.
   --  @param Item The pool.
   --  @param Helpers The helper task count.
   procedure Start (Item : in out Pool; Helpers : Natural)
   with Pre => Helpers <= Max_Helpers;

   --  The helper tasks running.
   --  @param Item The pool.
   --  @return Their count; 0 when stopped or never started.
   function Helpers (Item : Pool) return Natural;

   --  Run every part of Work and wait for all of them.
   --  @param Item The pool.
   --  @param Work The job; it must stay unchanged by the caller until Execute returns.
   --  @param Parts The part count.
   procedure Execute (Item : in out Pool; Work : aliased in out Job'Class; Parts : Natural);

   --  Begin a job without parts yet. Until Close_Stream the pool runs nothing else.
   --  @param Item The pool; it has helpers and no open stream.
   --  @param Work The job; it must outlive the stream, and its parts must not raise.
   procedure Open_Stream (Item : in out Pool; Work : aliased in out Job'Class)
   with Pre => Helpers (Item) > 0;

   --  Add the stream's next part (0, 1, ...); a free helper takes it.
   --  @param Item The pool; a stream is open.
   procedure Add_Part (Item : in out Pool);

   --  Run the lowest part no task has taken yet, if there is one, on the calling task.
   --  @param Item The pool; a stream is open.
   procedure Run_Next_Part (Item : in out Pool);

   --  End the stream: parts no task has taken are dropped, and the running ones are waited for.
   --  @param Item The pool; a stream is open.
   procedure Close_Stream (Item : in out Pool);

   --  Stop and join the helper tasks. Idempotent.
   --  @param Item The pool.
   procedure Stop (Item : in out Pool);

   --  The highest number of parts one Execute call or stream ran at the same time, since Start.
   --  @param Item The pool.
   --  @return The count (1 on the serial path once a part ran).
   function Peak_Concurrency (Item : Pool) return Natural;

   --  Ordering between the parts of one job: a part may wait until another part has published a position.
   --  Waiting is on a protected entry, never a spin. A part may wait only for parts with lower numbers, which
   --  Execute hands out first, so every waited-for part is running or done; a part publishes its final position
   --  before it returns.
   --  @field Last_Part The highest part number of the job.
   type Progress (Last_Part : Natural) is limited private;

   --  Clear every part's position to 0.
   --  @param Item The progress record.
   procedure Reset (Item : in out Progress);

   --  Publish that Part has reached Position (positions only increase).
   --  @param Item The progress record.
   --  @param Part The publishing part.
   --  @param Position Its new position.
   procedure Publish (Item : in out Progress; Part : Natural; Position : Natural);

   --  Wait until Part has published at least Position.
   --  @param Item The progress record.
   --  @param Part The part waited for.
   --  @param Position The position needed.
   --  @param Reached The position Part had published when the wait ended (at least Position), so that a caller
   --  needs to wait again only for a position beyond it.
   procedure Wait (Item : in out Progress; Part : Natural; Position : Natural; Reached : out Natural);

private
   type Helper;
   type Helper_Access is access Helper;
   type Helper_Array is array (1 .. Max_Helpers) of Helper_Access;

   type Job_Access is access all Job'Class;

   --  The current job, its next free part and its completion, shared by the caller and the helpers.
   protected type Dispatcher is
      --  Offer a job of Parts parts.
      procedure Offer (Work : Job_Access; Parts : Natural);
      --  Add one part to the current job.
      procedure Extend;
      --  Drop the parts of the current job that no task has taken.
      procedure Truncate;
      --  Take the next part of the current job, or learn that the pool stops.
      entry Take (Work : out Job_Access; Part : out Natural; Stopping : out Boolean);
      --  Take the next part without waiting; Found is False when none is left.
      procedure Try_Take (Work : out Job_Access; Part : out Natural; Found : out Boolean);
      --  Report a finished part, with the exception it raised, if any.
      procedure Finish (Part : Natural; Failed : Boolean; Occurrence : Ada.Exceptions.Exception_Occurrence);
      --  Wait until every part of the current job has finished.
      entry Await;
      --  Copy out the exception of the lowest failing part; Failed is False when none failed.
      procedure Failure (Failed : out Boolean; Occurrence : out Ada.Exceptions.Exception_Occurrence);
      --  Make Take return Stopping.
      procedure Shut_Down;
      --  The most parts that ran at once.
      function Peak return Natural;
   private
      Current    : Job_Access := null;
      Total      : Natural := 0;
      Next       : Natural := 0;
      Done       : Natural := 0;
      Running    : Natural := 0;
      Most       : Natural := 0;
      Stopped    : Boolean := False;
      Has_Error  : Boolean := False;
      Error_Part : Natural := Natural'Last;
      Error      : Ada.Exceptions.Exception_Occurrence;
   end Dispatcher;

   type Dispatcher_Access is access Dispatcher;

   type Pool is new Ada.Finalization.Limited_Controlled with record
      Control : Dispatcher_Access := null;
      Tasks   : Helper_Array := [others => null];
      Count   : Natural := 0;
      --  Peak_Concurrency on the serial path.
      Serial_Peak : Natural := 0;
   end record;

   --  Stops the helpers.
   --  @param Item The pool being finalized.
   overriding procedure Finalize (Item : in out Pool);

   type Position_Array is array (Natural range <>) of Natural;

   --  Published positions. A waiter whose position is not there yet waits on the closed queue; Set opens it,
   --  and every waiter there checks again, waiting on the other queue if still not satisfied.
   type Queue_Index is range 0 .. 1;
   type Queue_Flags is array (Queue_Index) of Boolean;

   protected type Progress_Board (Last_Part : Natural) is
      procedure Clear;
      procedure Set (Part : Natural; Position : Natural);
      entry Wait_For (Part : Natural; Position : Natural; Reached : out Natural);
   private
      entry Queue (Queue_Index) (Part : Natural; Position : Natural; Reached : out Natural);
      Positions : Position_Array (0 .. Last_Part) := [others => 0];
      Open      : Queue_Flags := [others => False];
      Current   : Queue_Index := 0;
   end Progress_Board;

   type Progress (Last_Part : Natural) is limited record
      Board : Progress_Board (Last_Part);
   end record;
end Videolib.Internal.Worker_Pools;
