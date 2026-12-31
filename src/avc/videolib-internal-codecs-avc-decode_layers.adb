--  Clause F.8.1. The layers of a picture that its highest one needs are parsed one after the other, from the lowest one
--  on, into the store of the decoder of their dependency_id; samples are made only of intra macroblocks that others
--  refer to, and at the end of the highest layer.
separate (Videolib.Internal.Codecs.AVC)
procedure Decode_Layers
  (Codec  : in out AVC_Decoder;
   Env    : in out Environment;
   Data   : Byte_Array;
   Info   : Videolib.Packets.Packet_Info;
   Sink   : in out Frame_Sink'Class;
   Status : out Status_Code)
is
   Group  : Layer_Group renames Codec.Layering.all;
   Wanted : Videolib.Layers.Layer_Choice renames Env.Layers;

   --  The units of a layer representation in the picture in work: Count of them from First.
   type Representation is record
      First : Positive := 1;
      Count : Natural := 0;
   end record;
   type Representation_List is array (Layer_Id) of Representation;
   Present : Representation_List;

   --  The representations needed, from the highest one down.
   type Chain_List is array (Positive range 1 .. 128) of Layer_Id;
   Chain  : Chain_List := [others => 0];
   Length : Natural := 0;

   --  The weights of the last layer that had its own.
   Weights_Of : Slice_Header;

   function Decoder_Of (Id : Layer_Id) return View_Access is (Group.Decoders (Id / 16));

   procedure Lose (Detail : String) is
   begin
      if not Group.Warned then
         Add (Env.Diagnostics, Codec_Missing_Reference, Videolib.Diagnostics.Warning, "AVC: " & Detail);
      end if;
      Group.Warned := True;
   end Lose;

   --  Read the header of a slice; Source is left at its data.
   procedure Open_Slice (Unit : Layer_Unit; Source : out Bit_Source; Header : out Slice_Header; Result : out Outcome) is
   begin
      Result := (others => <>);
      Header := (others => <>);
      Extract_RBSP (Codec, Data (Unit.First + (if Unit.Extended then 4 else 1) .. Unit.Last), 0, Source, Status);
      if Status /= Ok then
         return;
      elsif Unit.Extended then
         Parse_Layer_Slice_Header
           (Source, Unit.Head, Unit.Idc, Group.Sets.all, Group.Extensions, Codec.Picture_Sets.all, Header, Result);
      else
         Parse_Slice_Header
           (Source, Unit.IDR, Unit.Idc, Codec.Sequences.all, Codec.Picture_Sets.all, Header, Result);
         Header.Layer.Head := Unit.Head;
         Header.Layer.Head.Independent := True;
         Header.Layer.Base := Unit.Marking;
      end if;
   end Open_Slice;

   --  Make sure that there is a decoder for a dependency_id.
   procedure Need_Decoder (Dependency : Dependency_Id) is
      Item : View_Access;
   begin
      if Group.Decoders (Dependency) /= null then
         return;
      end if;
      Memory_Budget.Reserve (Codec.Account, View_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      Item := new AVC_Decoder;
      Item.Track := Codec.Track;
      Item.Account := Codec.Account;
      Item.Workers := Codec.Workers;
      Item.Sequences := (if Dependency = 0 then Codec.Sequences else Group.Sets);
      Item.Picture_Sets := Codec.Picture_Sets;
      Item.Card_Given_Up := True;
      Item.Layer := new Layer_Store;
      Group.Decoders (Dependency) := Item;
   exception
      when Storage_Error =>
         Memory_Budget.Release (Codec.Account, View_Bytes);
         Status := Out_Of_Memory;
   end Need_Decoder;

   --  Make sure that the store of a decoder fits its pictures.
   procedure Prepare_Store (Decoder : in out AVC_Decoder) is
      Store : Layer_Store renames Decoder.Layer.all;
      MBs   : constant Positive := Decoder.Active.Width_MBs * Decoder.Active.Height_MBs;
      Bytes : constant Byte_Count :=
        Byte_Count (MBs) * Byte_Count (Layer_Macroblock'Max_Size_In_Storage_Elements
                                       + Motion'Max_Size_In_Storage_Elements + 768);
   begin
      if Store.Macroblocks /= null and then Store.Macroblocks'Length = MBs then
         return;
      end if;
      Release_Store (Decoder);
      Decoder.Layer := new Layer_Store;
      Memory_Budget.Reserve (Decoder.Account, Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      Decoder.Layer.Bytes := Bytes;
      Decoder.Layer.Macroblocks := new Layer_Macroblocks (0 .. MBs - 1);
      for P in Plane_Index loop
         Decoder.Layer.Residuals (P) := new Residual_Array'(0 .. MBs * (if P = 0 then 256 else 64) - 1 => 0);
      end loop;
      Decoder.Layer.Lowest := new Motion_Array (0 .. MBs - 1);
   exception
      when Storage_Error =>
         Release_Store (Decoder);
         Decoder.Layer := new Layer_Store;
         Status := Out_Of_Memory;
   end Prepare_Store;

   --  Whether the macroblocks at Row belong to the picture in progress, which may be a field.
   function Has_Row (Decoder : AVC_Decoder; Row : Natural) return Boolean is
     (not Decoder.Header.Field or else Row mod 2 = (if Decoder.Header.Bottom then 1 else 0));

   --  Forget what the store has of the picture in progress.
   procedure Clear_Store (Decoder : in out AVC_Decoder) is
      Width : constant Positive := Decoder.Active.Width_MBs;
   begin
      for Row in 0 .. Decoder.Active.Height_MBs - 1 loop
         if Has_Row (Decoder, Row) then
            for MB of Decoder.Layer.Macroblocks (Row * Width .. Row * Width + Width - 1) loop
               MB := (others => <>);
            end loop;
            Decoder.Pool (Decoder.Current).Motions (0) (Row * Width .. Row * Width + Width - 1) :=
              [others => (others => <>)];
         end if;
      end loop;
   end Clear_Store;

   --  The place of a macroblock by its address in the picture in progress.
   function Place_Of (Decoder : AVC_Decoder; Serial : Natural) return Natural is
      Width : constant Positive := Decoder.Active.Width_MBs;
   begin
      if Decoder.Header.Adaptive then
         return 2 * ((Serial / 2) / Width) * Width + (Serial / 2) mod Width + (Serial mod 2) * Width;
      elsif Decoder.Header.Field then
         return (2 * (Serial / Width) + (if Decoder.Header.Bottom then 1 else 0)) * Width + Serial mod Width;
      else
         return Serial;
      end if;
   end Place_Of;

   function Picture_Size (Decoder : AVC_Decoder) return Positive is
     (Decoder.Active.Width_MBs * Decoder.Active.Height_MBs / (if Decoder.Header.Field then 2 else 1));

   --  Rebuild the macroblocks of the picture in progress from the store: all, or only the coded intra ones. Those of
   --  slices before Settled have their intra prediction already.
   procedure Rebuild (Decoder : in out AVC_Decoder; Only_Intra : Boolean; Settled : Natural) is
      Store  : Layer_Store renames Decoder.Layer.all;
      Size   : constant Positive := Picture_Size (Decoder);
      Width  : constant Positive := Decoder.Active.Width_MBs;
      First  : Natural := 0;
      Last   : Natural;
      Slice  : Natural;
      Result : Outcome;
      Unused : Bit_Source;
   begin
      for Row in 0 .. Decoder.Active.Height_MBs - 1 loop
         if Has_Row (Decoder, Row) then
            for MB of Decoder.Grids (0).Macroblocks (Row * Width .. Row * Width + Width - 1) loop
               MB.Slice := 0;
            end loop;
         end if;
      end loop;
      Store.Only_Intra := Only_Intra;
      while First < Size loop
         Slice := Store.Macroblocks (Place_Of (Decoder, First)).Slice;
         if Slice = 0 then
            Fail (Env, Status, Codec_Bad_Bitstream, "layer without all of its macroblocks");
            return;
         end if;
         Last := First;
         while Last + 1 < Size and then Store.Macroblocks (Place_Of (Decoder, Last + 1)).Slice = Slice loop
            Last := Last + 1;
         end loop;
         Prepare_Groups (Decoder, Store.Slices (Slice).Header, Result);
         if Result.Kind = Fine then
            Store.First := First;
            Store.Last := Last;
            Store.Any_Intra := Slice >= Settled;
            Decoder.Slices := Slice;
            Rebuild_Slice (Decoder, Unused, Store.Slices (Slice).Header, Store.Slices (Slice).Lists,
                           Decoder.Partitions, Result);
         end if;
         if Result.Kind /= Fine then
            Fail (Env, Status, Result);
            return;
         end if;
         First := Last + 1;
      end loop;
      Decoder.Slices := Natural (Store.Slices.Length);
   end Rebuild;

   --  Clause F.8.7.3: macroblocks without levels take the quantiser of the one before them for the deblocking filter.
   procedure Prepare_Quantisers (Decoder : in out AVC_Decoder);

   --  Clause F.8.7: the edges between slices come after all others in modes 3 and 6.
   procedure Deblock (Decoder : AVC_Decoder);

   --  What the representation done last leaves to the next one.
   Before          : Integer range -1 .. 127 := -1;
   Before_Levels   : Boolean := False;
   Before_First    : Natural := 0;
   --  And the one in work: MaxTCoeffLevelPredFlag and its first slice in the store.
   Predicts_Levels : Boolean := False;
   First_Slice     : Natural := 0;

   --  Finish what a layer of another size, with Header, refers to (F.8.1.3.2): intra samples and residuals.
   procedure Settle (Decoder : in out AVC_Decoder; Header : Slice_Header) is
   begin
      Decoder.Layer.Settling := True;
      Rebuild (Decoder, False, 0);
      Decoder.Layer.Settling := False;
      if Status /= Ok or else Header.Layer.Below_Deblocking = 1 then
         return;
      end if;
      for MB of Decoder.Grids (0).Macroblocks.all loop
         MB.Filter := Header.Layer.Below_Deblocking;
         MB.Alpha_Offset := Header.Layer.Below_Alpha;
         MB.Beta_Offset := Header.Layer.Below_Beta;
      end loop;
      if Before_Levels then
         Prepare_Quantisers (Decoder);
      end if;
      Decoder.Layer.Between := True;
      Deblock (Decoder);
      Decoder.Layer.Between := False;
   end Settle;

   --  Copy what the layer below has to one of the same size of another decoder (F.8.1.2.2).
   procedure Copy_Store (Low : AVC_Decoder; Decoder : in out AVC_Decoder) is
      Map       : Layer_Map renames Decoder.Layer.Map;
      Columns   : constant Integer := Map.Left / 16;
      Rows      : constant Integer := Map.Top / 16;
      Width     : constant Positive := Decoder.Active.Width_MBs;
      Low_Width : constant Positive := Low.Active.Width_MBs;
      From, To  : Natural;
      Lines     : Positive;
      Last      : Natural;
      First     : Integer;
   begin
      for Row in Integer'Max (0, -Rows)
        .. Integer'Min (Low.Active.Height_MBs, Decoder.Active.Height_MBs - Rows) - 1
      loop
         if Has_Row (Low, Row) then
            for Column in Integer'Max (0, -Columns) .. Integer'Min (Low_Width, Width - Columns) - 1 loop
               From := Row * Low_Width + Column;
               To := (Row + Rows) * Width + Column + Columns;
               Decoder.Layer.Macroblocks (To) := Low.Layer.Macroblocks (From);
               Decoder.Layer.Macroblocks (To).Slice := 0;
               Decoder.Layer.Macroblocks (To).First_Slice := 0;
               Decoder.Pool (Decoder.Current).Motions (0) (To) := Low.Pool (Low.Current).Motions (0) (From);
            end loop;
         end if;
      end loop;
      for P in Plane_Index loop
         Lines := (if P = 0 then 16 else 8);
         declare
            Source : Plane renames Low.Pool (Low.Current).Planes (P);
            Target : Plane renames Decoder.Pool (Decoder.Current).Planes (P);
         begin
            First := Integer'Max (0, -Columns) * Lines;
            Last := Integer'Min (Low_Width, Width - Columns) * Lines - 1;
            for Line in Integer'Max (0, -Rows) * Lines
              .. Integer'Min (Low.Active.Height_MBs, Decoder.Active.Height_MBs - Rows) * Lines - 1
            loop
               if Has_Row (Low, Line) and then First <= Last then
                  From := Line * Source.Stride;
                  To := (Line + Rows * Lines) * Target.Stride + Columns * Lines + First;
                  Target.Data (To .. To + Last - First) := Source.Data (From + First .. From + Last);
                  Decoder.Layer.Residuals (P) (To .. To + Last - First) :=
                    Low.Layer.Residuals (P) (From + First .. From + Last);
               end if;
            end loop;
         end;
      end loop;
   end Copy_Store;

   --  Let the representation Id, whose first slice with prediction from below has Header, begin with what Before left.
   procedure Take_Over (Id : Layer_Id; Header : Slice_Header) is
      Decoder : AVC_Decoder renames Decoder_Of (Id).all;
   begin
      Decoder.Layer.Resized := False;
      if Id mod 16 = 0 or else Header.Layer.Head.Independent then
         Clear_Store (Decoder);
         Decoder.Pool (Decoder.Current).Placement := Header.Layer.Placement;
      end if;
      if Header.Layer.Head.Independent then
         return;
      end if;
      if Before / 16 /= Id / 16 then
         Decoder.Layer.Map :=
           Resampling.Map_Of
             (Decoder, Decoder_Of (Before), Header.Layer.Placement,
              Cropped => Group.Extensions (Codec.Picture_Sets (Header.Picture_Set).Sequence).Placing = 2);
         if not Decoder.Layer.Map.Valid then
            Fail (Env, Status, Codec_Bad_Bitstream, "a layer has a smaller picture than the one below it");
            return;
         elsif not Decoder.Layer.Map.Same then
            if Predicts_Levels then
               Fail (Env, Status, Codec_Bad_Bitstream, "a layer adds levels to those of another size");
               return;
            end if;
            Decoder.Layer.Resized := True;
            Settle (Decoder_Of (Before).all, Header);
            return;
         end if;
      end if;
      if not Predicts_Levels then
         Rebuild (Decoder_Of (Before).all, True, (if Before_Levels then 0 else Before_First));
         if Status /= Ok then
            return;
         end if;
      end if;
      if Before / 16 /= Id / 16 then
         Copy_Store (Decoder_Of (Before).all, Decoder);
      end if;
   end Take_Over;

   --  Give a slice of a higher quality what it takes over from that of the lowest one that has its first macroblock.
   procedure Inherit (Decoder : AVC_Decoder; Header : in out Slice_Header) is
      First : constant Natural := Header.First_MB * (if Header.Adaptive then 2 else 1);
      Slice : Natural;
   begin
      if First >= Picture_Size (Decoder) then
         Fail (Env, Status, Codec_Bad_Bitstream, "a slice begins behind the picture");
         return;
      end if;
      Slice := Decoder.Layer.Macroblocks (Place_Of (Decoder, First)).First_Slice;
      if Slice = 0 then
         Fail (Env, Status, Codec_Bad_Bitstream, "a quality layer has no slice below it");
         return;
      end if;
      declare
         Lowest : Slice_Header renames Decoder.Layer.Slices (Slice).Header;
      begin
         if Header.Kind /= Lowest.Kind then
            Fail (Env, Status, Codec_Bad_Bitstream, "a quality layer has slices of another type");
            return;
         end if;
         Header.Spatial_Direct := Lowest.Spatial_Direct;
         Header.Active := Lowest.Active;
         Header.Changes := Lowest.Changes;
         Header.Luma_Denominator := Lowest.Luma_Denominator;
         Header.Chroma_Denominator := Lowest.Chroma_Denominator;
         Header.Weights := Lowest.Weights;
      end;
   end Inherit;

   --  The picture of a decoder refers to one that was lost. It goes on with its next key picture.
   procedure Give_Up (Decoder : in out AVC_Decoder; Detail : String) is
   begin
      Lose (Detail);
      if Decoder.Pending /= Decoder.Current then
         Release_Pending (Decoder, Env, Sink, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      Output_All (Decoder, Env, Sink, Status);
      Clear_State (Decoder);
   end Give_Up;

   --  Parse the slices of the representation Id.
   procedure Run (Id : Layer_Id; Skipped : out Boolean) is
      Units    : Representation renames Present (Id);
      Quality  : constant Natural := Id mod 16;
      Decoder  : View_Access;
      Source   : Bit_Source;
      Header   : Slice_Header;
      Leading  : Slice_Header;
      Result   : Outcome;
      Begun    : Boolean := False;
      Sequence : Sequence_Parameters;
      Lists    : Reference_Lists;

      --  Begin with the first slice.
      procedure Start is
      begin
         if Quality = 0 then
            if not Decoder.Started and then not Header.IDR then
               Skipped := True;
               return;
            end if;
            Start_Picture (Decoder.all, Env, Header, Info, Sink, Status);
            if Status /= Ok then
               return;
            elsif Decoder.Current = No_Picture then
               Skipped := True;
               return;
            elsif Is_Deep (Decoder.Active) or else Decoder.Active.Chroma_Format /= 1 then
               Fail (Env, Status, Codec_Unsupported_Tool, "scalable video with other samples than 8-bit 4:2:0",
                     Unsupported_Feature);
               return;
            end if;
            Prepare_Store (Decoder.all);
            if Status /= Ok then
               return;
            end if;
            Forget_Slices (Decoder.Layer.all);
            Decoder.Layer.Has_Lowest := False;
         else
            Work_Budget.Charge
              (Env.Work,
               Natural_64 (Decoder.Active.Width_MBs) * Natural_64 (Decoder.Active.Height_MBs)
               * (if Header.Field then 384 else 768),
               Status);
            if Status /= Ok then
               return;
            elsif Id = 1 then
               --  Direct prediction refers to the motion of the lowest layer.
               Decoder.Layer.Lowest.all := Decoder.Pool (Decoder.Current).Motions (0).all;
               Decoder.Layer.Has_Lowest := True;
            end if;
         end if;
         First_Slice := Natural (Decoder.Layer.Slices.Length) + 1;
      end Start;
   begin
      Skipped := False;
      Need_Decoder (Id / 16);
      if Status /= Ok then
         return;
      end if;
      Decoder := Decoder_Of (Id);
      Decoder.Silent := Id / 16 /= Group.Target;

      --  What holds for the whole representation, from the headers of all slices.
      Predicts_Levels := False;
      for U in Units.First .. Units.First + Units.Count - 1 loop
         Open_Slice (Group.Units (U), Source, Header, Result);
         if Status = Ok then
            Fail (Env, Status, Result);
         end if;
         if Status /= Ok then
            return;
         end if;
         if not Header.Redundant then
            Predicts_Levels := Predicts_Levels or else Header.Layer.Level_Prediction;
            if not Begun or else (Leading.Layer.Head.Independent and then not Header.Layer.Head.Independent) then
               Leading := Header;
            end if;
            if not Begun then
               Start;
               if Status /= Ok or else Skipped then
                  return;
               end if;
            end if;
            Begun := True;
         end if;
      end loop;
      if not Begun then
         Skipped := True;
         return;
      end if;
      Take_Over (Id, Leading);
      if Status /= Ok then
         return;
      end if;

      Sequence := Decoder.Active;
      Decoder.Layer.First := First_Slice - 1;
      for U in Units.First .. Units.First + Units.Count - 1 loop
         Work_Budget.Check (Env.Work, Status);
         exit when Status /= Ok;
         Open_Slice (Group.Units (U), Source, Header, Result);
         exit when Status /= Ok;
         if not Header.Redundant then
            if Quality > 0 then
               Decoder.Active := Group.Sets (Codec.Picture_Sets (Header.Picture_Set).Sequence);
               if Decoder.Active.Width_MBs /= Sequence.Width_MBs
                 or else Decoder.Active.Height_MBs /= Sequence.Height_MBs
                 or else Decoder.Active.Frames_Only /= Sequence.Frames_Only
                 or else Decoder.Active.Chroma_Format /= 1 or else Is_Deep (Decoder.Active)
                 or else Header.Field /= Decoder.Header.Field or else Header.Bottom /= Decoder.Header.Bottom
                 or else Header.Adaptive /= Decoder.Header.Adaptive
               then
                  Fail (Env, Status, Codec_Bad_Bitstream, "a quality layer has pictures of another kind");
                  exit;
               end if;
               Inherit (Decoder.all, Header);
               exit when Status /= Ok;
            elsif Header.Layer.Weights_Below then
               Header.Luma_Denominator := Weights_Of.Luma_Denominator;
               Header.Chroma_Denominator := Weights_Of.Chroma_Denominator;
               Header.Weights := Weights_Of.Weights;
            else
               Weights_Of := Header;
            end if;
            Build_Lists (Decoder.all, Header, Lists, Result);
            if Result.Kind = Fine then
               Prepare_Groups (Decoder.all, Header, Result);
            end if;
            if Result.Kind = Fine then
               Decoder.Layer.Slices.Append (new Layer_Slice'(Header, Lists));
               Decoder.Slices := Natural (Decoder.Layer.Slices.Length);
               Decoder.Layer.Baseline :=
                 Group.Sets (Codec.Picture_Sets (Header.Picture_Set).Sequence).Profile = 83 and then Id > 0;
               Parse_Layer_Slice (Decoder.all, Source, Header, Lists, Decoder.Partitions, Result);
            end if;
            if Result.Kind = Missing_Reference and then Group.Warned and then Id >= 16 then
               Skipped := True;
               Decoder.Active := Sequence;
               Give_Up (Decoder.all, Text (Result));
               return;
            elsif Result.Kind /= Fine then
               Fail (Env, Status, Result);
               exit;
            end if;
         end if;
      end loop;
      if Quality > 0 then
         Decoder.Active := Sequence;
      end if;
      if Status = Ok then
         for Serial in 0 .. Picture_Size (Decoder.all) - 1 loop
            declare
               MB : Layer_Macroblock renames Decoder.Layer.Macroblocks (Place_Of (Decoder.all, Serial));
            begin
               if Quality = 0 then
                  if MB.Slice < First_Slice then
                     Fail (Env, Status, Codec_Bad_Bitstream, "layer without all of its macroblocks");
                     return;
                  end if;
                  MB.First_Slice := MB.Slice;
               end if;
            end;
         end loop;
      end if;
      Before := Id;
      Before_Levels := Predicts_Levels;
      Before_First := First_Slice;
   end Run;

   procedure Prepare_Quantisers (Decoder : in out AVC_Decoder) is
      Grouped : constant Boolean := Decoder.Picture_Sets (Decoder.Header.Picture_Set).Groups.Count > 1;
      type QP_List is array (Natural range 0 .. 7) of Integer;
      Last    : QP_List := [others => Integer'First];
      Place   : Natural;
      Group   : Natural;
   begin
      for Serial in 0 .. Picture_Size (Decoder) - 1 loop
         Place := Place_Of (Decoder, Serial);
         Group := (if Grouped then Natural (Decoder.Groups (Serial)) else 0);
         declare
            Own  : Layer_Macroblock renames Decoder.Layer.Macroblocks (Place);
            Here : Macroblock renames Decoder.Grids (0).Macroblocks (Place);
         begin
            if Own.Kind = Intra_16x16 or else Last (Group) = Integer'First
              or else (for some Level of Own.Levels => Level /= 0)
            then
               Last (Group) := Own.QP (0);
            elsif Own.Kind /= Intra_PCM then
               Here.QP := Last (Group);
            end if;
         end;
      end loop;
   end Prepare_Quantisers;

   procedure Deblock (Decoder : AVC_Decoder) is
   begin
      Deblock_Picture (Decoder, 0);
      if (for some MB of Decoder.Grids (0).Macroblocks.all => MB.Filter in 3 | 6) then
         Decoder.Layer.Slice_Edges := True;
         Deblock_Picture (Decoder, 0);
         Decoder.Layer.Slice_Edges := False;
      end if;
   end Deblock;

   --  Make the picture of the highest representation, which Run did last.
   procedure Build_Target (Decoder : in out AVC_Decoder) is
   begin
      Rebuild (Decoder, False, (if Before_Levels then 0 else Before_First));
      if Status = Ok then
         if Before_Levels then
            Prepare_Quantisers (Decoder);
         end if;
         Deblock (Decoder);
      end if;
   end Build_Target;

   --  Make the reference base picture of the one in progress from its layer of the lowest quality (F.8.1), before the
   --  others change what the store has.
   procedure Build_Twin (Decoder : in out AVC_Decoder) is
      Own : constant Picture_Index := Decoder.Current;
   begin
      Take_Twin (Decoder, Env, Status);
      if Status /= Ok then
         return;
      end if;
      for P in Plane_Index loop
         Decoder.Pool (Decoder.Twin).Planes (P).Data.all := Decoder.Pool (Own).Planes (P).Data.all;
      end loop;
      Decoder.Pool (Decoder.Twin).Motions (0).all := Decoder.Pool (Own).Motions (0).all;
      if Decoder.Silent then
         return;
      end if;
      Decoder.Current := Decoder.Twin;
      Build_Target (Decoder);
      Decoder.Current := Own;
   end Build_Twin;

   --  Output what the decoder that was the target still holds, and go on with another one.
   procedure Switch_To (Next : Dependency_Id) is
      Old : constant View_Access := (if Group.Target < 0 then null else Group.Decoders (Group.Target));
   begin
      if Old = null then
         Release_Pending (Codec, Env, Sink, Status);
         if Status = Ok then
            Output_All (Codec, Env, Sink, Status);
         end if;
         Clear_State (Codec);
      else
         Release_Pending (Old.all, Env, Sink, Status);
         if Status = Ok then
            Output_All (Old.all, Env, Sink, Status);
         end if;
      end if;
      Group.Target := Next;
      Group.Warned := False;
   end Switch_To;

   --  Decode the base layer as other video.
   procedure Decode_Base (First, Last : Positive) is
      Source : Bit_Source;
   begin
      for U in First .. Last loop
         declare
            Unit : Layer_Unit renames Group.Units (U);
         begin
            if not Unit.Extended and then Unit.Head.Temporal <= Wanted.Max_Temporal then
               Extract_RBSP (Codec, Data (Unit.First + 1 .. Unit.Last), 0, Source, Status);
               if Status = Ok then
                  Decode_Slice_Unit
                    (Codec, Env, Source, (if Unit.IDR then 5 else 1), Unit.Idc, Data (Unit.First .. Unit.Last), Info,
                     Sink, Status);
               end if;
               exit when Status /= Ok;
            end if;
         end;
      end loop;
   end Decode_Base;

   --  Decode one picture, a frame or a field, whose units are First .. Last.
   procedure Decode_Picture (First, Last : Positive) is
      Highest : Integer range -1 .. 7 := -1;
      Id      : Layer_Id;
      Source  : Bit_Source;
      Header  : Slice_Header;
      Result  : Outcome;
      Below   : Integer;
      Skipped : Boolean;

      function Starts (Dependency : Natural) return Boolean is
        (Present (16 * Dependency).Count > 0 and then Group.Units (Present (16 * Dependency).First).IDR);
   begin
      Present := [others => <>];
      for U in First .. Last loop
         declare
            Unit : Layer_Unit renames Group.Units (U);
         begin
            if Unit.Head.Dependency <= Wanted.Max_Dependency and then Unit.Head.Temporal <= Wanted.Max_Temporal then
               Id := Id_Of (Unit.Head);
               if Present (Id).Count = 0 then
                  Present (Id).First := U;
               end if;
               Present (Id).Count := U - Present (Id).First + 1;
               if Unit.Head.Quality = 0 then
                  Highest := Integer'Max (Highest, Unit.Head.Dependency);
               end if;
            end if;
         end;
      end loop;
      if Highest < 0 then
         return;
      end if;

      if Group.Target < 0 then
         if (Highest = 0 and then (Present (1).Count = 0 or else Wanted.Max_Quality = 0))
           or else (for some D in 0 .. Highest => Present (16 * D).Count > 0 and then not Starts (D))
         then
            Decode_Base (First, Last);
            return;
         end if;
         Switch_To (Highest);
      elsif Highest /= Group.Target and then Starts (Highest) then
         Switch_To (Highest);
      elsif Group.Decoders (Group.Target) /= null and then not Group.Decoders (Group.Target).Started
        and then not Starts (Highest)
      then
         --  The target was given up: a lower layer that begins anew is better than nothing.
         for D in reverse 0 .. Highest - 1 loop
            if Starts (D) then
               Switch_To (D);
               exit;
            end if;
         end loop;
      end if;
      if Status /= Ok then
         return;
      end if;
      Highest := Integer'Min (Highest, Group.Target);
      if Highest < Group.Target then
         Lose ("pictures of the highest layer are missing");
      end if;

      --  Clause F.8.1.1.
      Id := 16 * Highest;
      if Present (Id).Count = 0 then
         return;
      end if;
      while Id mod 16 < Wanted.Max_Quality and then Present (Id + 1).Count > 0 loop
         Id := Id + 1;
      end loop;
      Length := 0;
      Weights_Of := (others => <>);
      loop
         Length := Length + 1;
         Chain (Length) := Id;
         if Id mod 16 > 0 then
            Id := Id - 1;
         else
            Below := -1;
            for U in Present (Id).First .. Present (Id).First + Present (Id).Count - 1 loop
               Open_Slice (Group.Units (U), Source, Header, Result);
               if Status = Ok then
                  Fail (Env, Status, Result);
               end if;
               if Status /= Ok then
                  return;
               end if;
               if not Header.Layer.Head.Independent then
                  Below := Integer'Max (Below, Header.Layer.Below);
               end if;
            end loop;
            exit when Below < 0;
            if Below >= Id then
               Fail (Env, Status, Codec_Bad_Bitstream, "a layer refers to one that is not below it");
               return;
            elsif Present (Below).Count = 0 then
               Lose ("a layer is missing that the highest one needs");
               return;
            end if;
            Id := Below;
         end if;
      end loop;

      Before := -1;
      for K in reverse 1 .. Length loop
         Run (Chain (K), Skipped);
         exit when Status /= Ok or else Skipped;
         if Chain (K) mod 16 = 0 and then Decoder_Of (Chain (K)).Header.Layer.Base.Stored
           and then Decoder_Of (Chain (K)).Header.Reference_Idc /= 0
         then
            Build_Twin (Decoder_Of (Chain (K)).all);
            exit when Status /= Ok;
         end if;
      end loop;
      if Status = Ok and then not Skipped and then Chain (1) / 16 = Group.Target
        and then not Decoder_Of (Chain (1)).Dropping
      then
         Build_Target (Decoder_Of (Chain (1)).all);
      end if;
      for D of Group.Decoders loop
         if D /= null and then D.Current /= No_Picture then
            if D.Layer.Has_Lowest then
               D.Pool (D.Current).Motions (0).all := D.Layer.Lowest.all;
               D.Layer.Has_Lowest := False;
            end if;
            if Status = Ok then
               Finish_Picture (D.all, Env, Sink, Status);
            end if;
         end if;
      end loop;
   end Decode_Picture;

   Start : Positive := 1;
begin
   Status := Ok;
   if Group.Target >= 0 and then Group.Decoders (Group.Target) /= null then
      Group.Decoders (Group.Target).Coming := Codec.Coming;
      Codec.Coming := (others => <>);
   end if;
   --  The units of the next picture, such as a second field, begin with a lower layer again.
   for U in 1 .. Group.Units.Last_Index loop
      if U = Group.Units.Last_Index or else Id_Of (Group.Units (U + 1).Head) < Id_Of (Group.Units (U).Head) then
         Decode_Picture (Start, U);
         exit when Status /= Ok;
         Start := U + 1;
      end if;
   end loop;
end Decode_Layers;
