with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;
with Interfaces;
with System;
with Videolib.Frames;
with Videolib.Internal.Buffers;
with Videolib.Internal.Byte_Lists;
with Videolib.Internal.Encoders.AVC_Headers;
with Videolib.Internal.Encoders.Stills;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Vulkan.API;
with Videolib.Internal.Vulkan.Devices;
with Videolib.Internal.Vulkan.Stores;

--  H.264 encoded on the graphics card (VK_KHR_video_encode_h264): the pictures, references and packets on the card and
--  the order of the work. Several pictures are under way at once; they are collected in the order they were given.
package Videolib.Internal.Encoders.AVC_Card_Sessions is

   use Interfaces;
   use Ada.Strings.Unbounded;
   package Devices renames Videolib.Internal.Vulkan.Devices;
   package Stores renames Videolib.Internal.Vulkan.Stores;
   package API renames Videolib.Internal.Vulkan.API;

   --  Pictures that may be under way.
   Most_Under_Way : constant := 4;

   type Session is limited private;

   --  What a card makes of what is wanted.
   --  @field References How many earlier pictures one may be predicted from.
   --  @field Between Whether pictures may be predicted from both sides.
   type Ability is record
      References : Positive := 1;
      Between    : Boolean := False;
   end record;

   --  Open a session for pictures like Like. Reason tells why it did not work.
   procedure Open
     (Item    : in out Session;
      Want    : Plan;
      Like    : Videolib.Frames.Frame_Info;
      Account : Memory_Budget.Account;
      Result  : out Devices.Verdict;
      Reason  : out Unbounded_String);

   procedure Close (Item : in out Session);

   function Abilities (Item : Session) return Ability;
   function Shape_Of (Item : Session) return AVC_Headers.Shape;
   function Level_Of (Item : Session) return Positive;

   --  The parameter sets as the card writes them.
   procedure Read_Sets
     (Item     : in out Session;
      Sequence : in out Byte_Lists.Byte_List;
      Pictures : in out Byte_Lists.Byte_List;
      Result   : out Devices.Verdict);

   --  Whether the samples of a frame are on this card in a form that can be encoded, so that nothing has to go through
   --  the processor.
   function Is_Here (Item : Session; Frame : Videolib.Frames.Frame) return Boolean;

   --  @enum Key One that decoding can start at. @enum Forward Predicted from earlier ones, and kept for later ones.
   --  @enum Between Predicted from both sides, and not kept.
   type Role is (Key, Forward, Between);

   function Under_Way (Item : Session) return Natural;

   --  Encode a picture, which takes the place Order in the order of display, counted from the last key picture. QP is
   --  not looked at when a bit rate is kept to. With a Frame that Is_Here the samples come from there, and the caller
   --  keeps it until the picture is collected; else they are those of Picture. No more than Most_Under_Way pictures.
   procedure Encode
     (Item    : in out Session;
      Part    : Role;
      Order   : Natural;
      QP      : Natural;
      Frame   : Videolib.Frames.Frame;
      Picture : Stills.Still;
      Result  : out Devices.Verdict)
     with Pre => Under_Way (Item) < Most_Under_Way;

   --  Wait for the oldest picture and add its NAL units to Data, each after its length in four bytes.
   procedure Collect (Item : in out Session; Data : in out Byte_Lists.Byte_List; Result : out Devices.Verdict)
     with Pre => Under_Way (Item) > 0;

private

   type Bytes_Access is access Byte_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Bytes_Access);

   subtype Step_Index is Natural range 0 .. Most_Under_Way - 1;

   type Step is record
      Copies   : System.Address := System.Null_Address;   --  commands for the compute queue
      Commands : System.Address := System.Null_Address;   --  and for the queue that encodes
      Upload   : Stores.Buffer;
      Source   : Stores.Image;
      Data     : Stores.Buffer;
      Encoded  : Unsigned_64 := 0;                        --  the value of the timeline when it is done
      Storage  : Buffers.Shared_Buffer;                   --  what the samples are copied from
   end record;
   type Step_Array is array (Step_Index) of Step;

   --  A slot of the card's buffer of references.
   Most_Slots : constant := 3;
   subtype Slot_Index is Natural range 0 .. Most_Slots - 1;
   type Slot_State is record
      Held   : Boolean := False;
      Key    : Boolean := False;
      Number : Natural := 0;       --  frame_num
      Order  : Natural := 0;
      Age    : Natural_64 := 0;    --  larger for later ones
   end record;
   type Slot_Array is array (Slot_Index) of Slot_State;

   type Handle_List is array (Natural range 0 .. 31) of API.Handle;

   type Session is limited record
      Device     : Devices.Device_Access := null;
      Account    : Memory_Budget.Account;
      Want       : Plan;
      Like       : Videolib.Frames.Frame_Info;
      Shape      : AVC_Headers.Shape;
      Level      : Positive := 10;
      Can        : Ability;
      Format     : Unsigned_32 := 0;
      Video      : API.Handle := 0;
      Parameters : API.Handle := 0;
      Memories   : Handle_List := [others => 0];
      Memory_Bytes : Byte_Count := 0;
      Kept       : Stores.Image;              --  a layer for each slot
      Slots      : Slot_Array;
      Steps      : Step_Array;
      Copy_Pool, Encode_Pool : API.Handle := 0;
      Copied     : API.Handle := 0;           --  the timelines of both queues
      Done       : API.Handle := 0;
      Copy_Count, Encode_Count : Unsigned_64 := 0;
      Questions  : API.Handle := 0;
      Alignment  : Unsigned_64 := 1;
      Lowest, Highest : Natural := 0;         --  quantisers
      Fresh      : Boolean := True;           --  the session still has to be reset
      First      : Step_Index := 0;           --  the oldest under way
      Count      : Natural range 0 .. Most_Under_Way := 0;
      Number     : Natural := 0;              --  frame_num of the next picture
      Key_Number : Natural := 0;              --  idr_pic_id of the next key picture
      Age        : Natural_64 := 0;
      Families   : aliased API.Unsigned_32_2 := [others => 0];
      --  These refer to each other as long as the session is open.
      Of_Codec   : aliased API.Video_Encode_H264_Profile_Info;
      Use_Of     : aliased API.Video_Encode_Usage_Info;
      Profile    : aliased API.Video_Profile_Info;
      Profiles   : aliased API.Video_Profile_List_Info;
      Quality    : aliased API.Video_Encode_Quality_Level_Info;
      Layer_Side : aliased API.Video_Encode_H264_Rate_Control_Layer_Info;
      Layer      : aliased API.Video_Encode_Rate_Control_Layer_Info;
      Rate_Side  : aliased API.Video_Encode_H264_Rate_Control_Info;
      Rate       : aliased API.Video_Encode_Rate_Control_Info;
   end record;

   function Under_Way (Item : Session) return Natural is (Item.Count);
   function Abilities (Item : Session) return Ability is (Item.Can);
   function Shape_Of (Item : Session) return AVC_Headers.Shape is (Item.Shape);
   function Level_Of (Item : Session) return Positive is (Item.Level);

end Videolib.Internal.Encoders.AVC_Card_Sessions;
