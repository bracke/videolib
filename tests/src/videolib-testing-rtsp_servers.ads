with Ada.Containers.Indefinite_Vectors;
with Ada.Finalization;
with Ada.Strings.Unbounded;
with GNAT.Sockets;

--  @summary
--  An RTSP server on this computer for the tests. It sends packets that FFmpeg made, and misbehaves when it is told to.
package Videolib.Testing.RTSP_Servers is

   use Ada.Strings.Unbounded;

   --  Kind of password asked for.
   type Lock_Kind is (Open_To_All, Digest_Lock, Basic_Lock);

   --  What a server does.
   --  @field Pictures The name of the samples of the pictures in tests/fixtures/net/rtp; empty for none.
   --  @field Sound The same for the sound.
   --  @field Live Go on from the beginning again and again, and tell no length.
   --  @field Rounds How often, when live.
   --  @field Speed How much faster than time the packets are sent.
   --  @field Takes_TCP Whether packets may come over the connection of the requests.
   --  @field Takes_UDP Whether they may come over UDP.
   --  @field With_Info Tell where the media start, as RTP-Info.
   --  @field With_Reports Send sender reports, once a second of the media.
   --  @field With_Bye Say so at the end.
   --  @field Sound_Later Nanoseconds that the clock of the sound is behind in the reports.
   --  @field Lose_Every Leave out every packet whose number is a multiple of this; 0 for none.
   --  @field Swap_Every Exchange every such packet with the next one; 0 for none.
   --  @field Repeat_Every Send every such packet twice; 0 for none.
   --  @field Spoil_Every Change a byte in every such packet; 0 for none.
   --  @field Silent_After Send no more packets after so many; 0 for never.
   --  @field Leave_After Close the connection after so many packets; 0 for never.
   --  @field Lock The password asked for: user "eva", password "secret word".
   --  @field Code The status for DESCRIBE when not 200.
   --  @field Location Where a redirection leads.
   --  @field Asks Ask the client something now and then.
   --  @field Mute Take requests and never answer.
   --  @field Text Answer DESCRIBE with this in place of the true description.
   type Behaviour is record
      Pictures     : Unbounded_String := To_Unbounded_String ("h264");
      Sound        : Unbounded_String := To_Unbounded_String ("aac");
      Live         : Boolean := False;
      Rounds       : Positive := Positive'Last;
      Speed        : Positive := 20;
      Takes_TCP    : Boolean := True;
      Takes_UDP    : Boolean := True;
      With_Info    : Boolean := True;
      With_Reports : Boolean := True;
      With_Bye     : Boolean := True;
      Sound_Later  : Tick := 0;
      Lose_Every   : Natural := 0;
      Swap_Every   : Natural := 0;
      Repeat_Every : Natural := 0;
      Spoil_Every  : Natural := 0;
      Silent_After : Natural := 0;
      Leave_After  : Natural := 0;
      Lock         : Lock_Kind := Open_To_All;
      Code         : Positive := 200;
      Location     : Unbounded_String;
      Asks         : Boolean := False;
      Mute         : Boolean := False;
      Text         : Unbounded_String;
   end record;

   type Server is tagged limited private;

   --  Listen on a free port of 127.0.0.1.
   procedure Start (Item : in out Server; How : Behaviour);

   --  The address of what it offers.
   function Address (Item : Server) return String;

   --  How often a method such as "PLAY" was asked for.
   function Count (Item : Server; Method : String) return Natural;

   --  Its time stands still at this time in the media until a later one is given; without a call it never does.
   procedure Wait_At (Item : Server; Time : Tick);

   --  Receiver reports that came.
   function Reports (Item : Server) return Natural;

   procedure Stop (Item : in out Server);

private

   package Name_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, String);

   protected type Diary is
      procedure Set (What : Behaviour);
      function Get return Behaviour;
      procedure Note (Method : String);
      procedure Note_Report;
      procedure Wait_At (Time : Tick);
      function Waits_At return Tick;
      function Count (Method : String) return Natural;
      function Reports return Natural;
      procedure Close;
      function Closing return Boolean;
   private
      How     : Behaviour;
      Methods : Name_Vectors.Vector;
      Told    : Natural := 0;
      Barrier : Tick := Tick'Last;
      Ended   : Boolean := False;
   end Diary;
   type Diary_Access is access Diary;

   task type Host is
      pragma Storage_Size (4 * 1024 * 1024);
      entry Start (Socket : GNAT.Sockets.Socket_Type; Book : Diary_Access);
   end Host;
   type Host_Access is access Host;

   type Server is new Ada.Finalization.Limited_Controlled with record
      Book : Diary_Access;
      Port : Natural := 0;
      Work : Host_Access;
   end record;

   overriding procedure Finalize (Item : in out Server);

end Videolib.Testing.RTSP_Servers;
