package Videolib.Layers is

   --  @summary
   --  What to decode of video that holds more than one version of its pictures.
   --  @description
   --  H.264 can hold several views of a scene, as 3D films do (Multiview High and Stereo High). Every such video has a
   --  base view that decodes alone, which is all that decoders give unless they are asked for more.
   --
   --  Scalable H.264 (the profiles Scalable Baseline and Scalable High) holds a small or coarse version of the
   --  pictures, the base layer, and layers that make them larger or better, or that add pictures between them. Decoders
   --  give one frame for each time, of the highest layer that there is and that Layer_Choice allows.

   --  Which views to decode.
   --  @enum Base_View Only the base view: one frame for each time.
   --  @enum All_Views All views. The frames of one time follow each other, the base view first, and share their time
   --  stamps; Videolib.Frames.Frame_Info tells which view a frame shows.
   type View_Choice is (Base_View, All_Views);

   --  What a decoder is to decode.
   --  @field Views Which views.
   --  @field Max_Dependency The highest dependency_id of scalable video: 0 is the lowest size.
   --  @field Max_Quality The highest quality_id in the highest dependency_id.
   --  @field Max_Temporal The highest temporal_id: pictures above it are left out.
   type Layer_Choice is record
      Views          : View_Choice := Base_View;
      Max_Dependency : Natural range 0 .. 7 := 7;
      Max_Quality    : Natural range 0 .. 15 := 15;
      Max_Temporal   : Natural range 0 .. 7 := 7;
   end record;

end Videolib.Layers;
