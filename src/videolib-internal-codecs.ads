with Videolib.Cards;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Layers;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Tracks;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Work_Budget;
with Videolib.Internal.Worker_Pools;

--  @summary
--  The interface every codec implementation provides to Videolib.Decoders.
--  @description
--  A codec decodes packets in decode order and emits complete frames in presentation order through
--  Emit. Videolib.Decoders owns the output queue, the state machine and generation stamping; a codec
--  only reconstructs pictures. Decode either consumes the whole packet (Ok) or fails; a failure leaves
--  the codec unusable until Reset. Flush emits every delayed visible frame. Reset clears all prediction,
--  entropy and reference state.
package Videolib.Internal.Codecs is

   --  What a codec may use.
   type Environment is record
      Account     : Memory_Budget.Account;
      Bounds      : Videolib.Limits.Limit_Set;
      Work        : Work_Budget.Budget;
      Diagnostics : Videolib.Diagnostics.Diagnostic_List;
      Container   : Container_Kind := Unknown_Container;
      --  The decoder's helper tasks, or null for the serial reference path.
      Pool        : Worker_Pools.Pool_Access := null;
      --  Whether to decode on the graphics card, and whether that is what happens.
      Card        : Videolib.Cards.Card_Use := Videolib.Cards.Off;
      On_Card     : Boolean := False;
      --  What to decode of video with several views or layers.
      Layers      : Videolib.Layers.Layer_Choice;
   end record;

   --  Receives decoded frames in presentation order.
   type Frame_Sink is limited interface;
   procedure Emit (Sink : in out Frame_Sink; Item : Videolib.Frames.Frame) is abstract;

   type Codec_Decoder is abstract tagged limited null record;
   type Codec_Access is access all Codec_Decoder'Class;

   --  Validate the track configuration and prepare. Ok, or an Unsupported_* / Malformed status.
   procedure Configure
     (Codec  : in out Codec_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code) is abstract;

   --  Decode one packet completely.
   procedure Decode
     (Codec  : in out Codec_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is abstract;

   --  Emit all delayed frames (end of stream).
   procedure Flush
     (Codec  : in out Codec_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is abstract;

   --  Emit the frames of all packets decoded ahead by helper tasks; the stream goes on. A codec that finishes every
   --  packet in Decode has none. Frames held back for reordering stay.
   procedure Catch_Up
     (Codec  : in out Codec_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   --  Drop all state; the configuration stays.
   procedure Reset (Codec : in out Codec_Decoder; Env : in out Environment) is abstract;

   --  Release everything.
   procedure Close (Codec : in out Codec_Decoder) is abstract;

   --  Whether the codec splits a picture into parts it can decode in parallel (Env.Pool).
   function Uses_Workers (Codec : Codec_Decoder) return Boolean is (False);

   --  Whether the codec can use the graphics card (Env.Card).
   function Uses_Card (Codec : Codec_Decoder) return Boolean is (False);

   --  The most frames one packet may emit (bounds the output queue overshoot).
   function Max_Outputs_Per_Packet (Codec : Codec_Decoder) return Positive is (1);

   procedure Free (Codec : in out Codec_Access);

   --  A codec factory for tests: when set, it is used for tracks whose codec is Other_Video.
   type Factory_Function is access function return Codec_Access;
   Test_Factory : Factory_Function := null;

end Videolib.Internal.Codecs;
