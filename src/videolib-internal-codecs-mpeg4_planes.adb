with Videolib.Diagnostics;
with Videolib.Internal.Codecs.MPEG4_Tables;

package body Videolib.Internal.Codecs.MPEG4_Planes is

   use MPEG4_Bits;
   use MPEG4_Frames;
   use MPEG4_Headers;
   use MPEG4_Pictures;
   use MPEG4_Tables;
   use MPEG4_Texture;

   Quantizer_Steps : constant array (0 .. 3) of Integer := [-1, -2, 1, 2];

   --  Markers between partitions: after the DC values of an I picture and after the vectors of others.
   DC_Marker      : constant := 2#110_1011_0000_0000_0001#;
   Motion_Marker  : constant := 2#1_1111_0000_0000_0001#;

   function Is_Set (Pattern : Natural; Block : Block_Number) return Boolean is
     ((Pattern / 2 ** (5 - Block)) mod 2 = 1);

   procedure Decode
     (S       : in out MPEG4_Bits.Bit_Source;
      F       : in out MPEG4_Frames.Frame_State;
      Current : MPEG4_Headers.Layer;
      Errors  : MPEG4_Headers.Workarounds;
      Header  : MPEG4_Headers.Plane_Header;
      Time    : Distances;
      Parts   : Part_Access;
      Env     : in out Environment;
      Status  : out Status_Code)
   is
      Total       : constant Positive := MPEG4_Pictures.Total (F.Pool);
      Number_Bits : Positive := 1;
      Global      : constant Boolean := Header.Kind = Sprite and then Current.Global_Motion;
      Partitioned : constant Boolean := Current.Partitioned and then Header.Kind /= Bidirectional;
      MB          : Macroblock renames F.MB;
      Valid       : Boolean := True;

      --  The zeros of a resynchronisation marker, before its 1.
      Marker_Zeros : constant Positive :=
        (case Header.Kind is
            when Intra              => 16,
            when Predicted | Sprite => Header.Forward_Code + 15,
            when Bidirectional      =>
              Integer'Max (2, Integer'Max (Header.Forward_Code, Header.Backward_Code)) + 15);

      Inter_Scan : constant Scan_Table := (if Header.Alternate then Vertical_Scan else Zigzag_Scan);
      Above_Scan : constant Scan_Table := (if Header.Alternate then Vertical_Scan else Horizontal_Scan);

      --  The vectors that those of a B picture are coded against: for each direction, for each field.
      type Field_Vectors is array (Direction, Field_Number) of Vector;
      Last : Field_Vectors := [others => [others => Zero]];

      ------------------------------------------------------------------------------------------------------------
      --  Video packets.

      --  Whether a marker follows, after stuffing. Then Start is the first of its zeros.
      procedure Look_For_Marker (Found : out Boolean; Start : out Bit_Source) is
         Phase : constant Natural := Natural (S.Position mod 8);
      begin
         Found := False;
         Start := S;
         if Current.Resync and then Peek (S, 8 - Phase) = 2 ** (7 - Phase) - 1 then
            Skip (Start, 8 - Phase);
            Found := not Start.Overrun and then Peek (Start, Marker_Zeros + 1) = 1;
         end if;
      end Look_For_Marker;

      --  Read a video packet header from its marker on.
      procedure Read_Packet_Header (Number : out Natural) is
         Q : Natural;
      begin
         Skip (S, Marker_Zeros + 1);
         Number := Read (S, Number_Bits);
         Q := Read (S, 5);
         if Q > 0 then
            F.Quantizer := Q;
         end if;
         if Flag (S) then
            Skip_Extension (S, Current, Errors, Header.Kind);
         end if;
         F.Segment := F.Segment + 1;
         Last := [others => [others => Zero]];
      end Read_Packet_Header;

      --  Skip macroblocks of stuffing.
      procedure Skip_Stuffing is
      begin
         case Header.Kind is
            when Intra =>
               while Peek (S, 9) = 1 and then not S.Overrun loop
                  Skip (S, 9);
               end loop;
            when Predicted | Sprite =>
               while Peek (S, 10) = 1 and then not S.Overrun loop
                  Skip (S, 10);
               end loop;
            when Bidirectional =>
               null;
         end case;
      end Skip_Stuffing;

      ------------------------------------------------------------------------------------------------------------
      --  Blocks.

      function DC_Scale (Block : Block_Number) return Natural is
        (if Block < 4 then Luma_DC_Scale (F.Quantizer) else Chroma_DC_Scale (F.Quantizer));

      --  The quantized DC value from its coded difference to the prediction, whose value is recorded.
      procedure Settle_DC (Index : Natural; Block : Block_Number; Predicted : Natural; Value : in out Integer) is
         Scale : constant Positive := DC_Scale (Block);
         Top   : constant Positive := (if Errors.Wide_DC then 4_095 else 2_047);
      begin
         Value := Confined (Value + (Predicted + Scale / 2) / Scale);
         F.Pool.Edges (Index) (Block).DC := Integer'Max (0, Integer'Min (Top, Value * Scale));
      end Settle_DC;

      --  A DC value with a code of its own.
      procedure Read_DC (Index : Natural; Block : Block_Number; Value : out Integer; Above : out Boolean) is
         Size      : Natural;
         Bits      : Natural;
         Predicted : Natural;
      begin
         if Block < 4 then
            Read_Symbol (S, Luma_Size_Lookup, 11, Size, Valid);
         else
            Read_Symbol (S, Chroma_Size_Lookup, 12, Size, Valid);
         end if;
         Bits := Read (S, Size);
         Value := (if Size = 0 or else Bits >= 2 ** (Size - 1) then Bits else Bits - 2 ** Size + 1);
         if Size > 8 then
            Skip (S, 1);
         end if;
         Predict_DC (F, Index, Block, Predicted, Above);
         Settle_DC (Index, Block, Predicted, Value);
      end Read_DC;

      procedure Read_Intra_Block
        (Index : Natural; Block : Block_Number; Coded, Predicted, Split_DC : Boolean; Part : access constant Part_Entry)
      is
         Levels : Level_Block := [others => 0];
         Above  : Boolean;
         Value  : Integer;
         Around : Natural;
      begin
         if Split_DC then
            if Part /= null then
               Levels (0) := Part.DC (Block);
               Above := Part.Above (Block);
            else
               Read_DC (Index, Block, Value, Above);
               Levels (0) := Value;
            end if;
         else
            Predict_DC (F, Index, Block, Around, Above);
         end if;
         if Coded then
            Read_Events
              (S,
               (if Part /= null and then Current.Reversible then Reversible_Intra_Table else Intra_Table),
               (if Part /= null and then Current.Reversible then Reversible else Three_Ways),
               (if not Predicted then Inter_Scan elsif Above then Above_Scan else Vertical_Scan),
               (if Split_DC then 1 else 0), Levels, Valid);
         end if;
         if not Split_DC then
            Value := Levels (0);
            Settle_DC (Index, Block, Around, Value);
            Levels (0) := Value;
         end if;
         Predict_AC (F, Index, Block, Predicted, Above, Levels);
         if Current.MPEG_Quantization then
            Scale_MPEG (Levels, F.Quantizer, Current.Intra_Matrix, DC_Scale (Block), MB.Blocks (Block));
         else
            Scale_H263 (Levels, F.Quantizer, DC_Scale (Block), MB.Blocks (Block));
         end if;
      end Read_Intra_Block;

      procedure Read_Inter_Blocks (Pattern : Natural; Reversed : Boolean) is
      begin
         for Block in Block_Number loop
            MB.Coded (Block) := Is_Set (Pattern, Block);
            if MB.Coded (Block) and then Valid then
               declare
                  Levels : Level_Block := [others => 0];
               begin
                  Read_Events (S, (if Reversed then Reversible_Inter_Table else Inter_Table),
                               (if Reversed then Reversible else Three_Ways), Inter_Scan, 0, Levels, Valid);
                  if Current.MPEG_Quantization then
                     Scale_MPEG (Levels, F.Quantizer, Current.Inter_Matrix, 0, MB.Blocks (Block));
                  else
                     Scale_H263 (Levels, F.Quantizer, 0, MB.Blocks (Block));
                  end if;
               end;
            end if;
         end loop;
      end Read_Inter_Blocks;

      ------------------------------------------------------------------------------------------------------------
      --  Motion.

      function Global_Vector (Index : Natural) return Motion is
        (Shape   => Warped,
         Vectors => [0      => Mean_Vector (Header.Global, Index mod F.Pool.Columns, Index / F.Pool.Columns,
                                            Current.Quarter_Sample, Header.Forward_Code, Errors),
                     others => Zero],
         Bottom  => [others => False]);

      --  Set MB for a macroblock that is not coded.
      procedure Skip_Macroblock (Index : Natural) is
      begin
         MB.Intra := False;
         MB.Used := [Forward => True, Backward => False];
         MB.Coded := [others => False];
         MB.Movement (Forward) := (if Global then Global_Vector (Index) else (others => <>));
      end Skip_Macroblock;

      --  The vectors of a macroblock of a P or S picture, the fields only if In_Fields.
      procedure Read_Motion (Index : Natural; Four, In_Fields : Boolean; Item : out Motion) is
         Guess : Vector;
      begin
         Item := (others => <>);
         if Four then
            Item.Shape := Quartered;
            for K in Quarter loop
               Guess := Predicted_Vector (F, Index, K, Item.Vectors, Rules_MPEG4);
               Read_Vector (S, Guess, Header.Forward_Code, Item.Vectors (K), Valid);
            end loop;
         else
            Guess := Predicted_Vector (F, Index, 0, Item.Vectors, Rules_MPEG4);
            if In_Fields then
               Item.Shape := Fields;
               Item.Bottom (0) := Flag (S);
               Item.Bottom (1) := Flag (S);
               Guess.Y := Guess.Y / 2;
               for K in Field_Number loop
                  Read_Vector (S, Guess, Header.Forward_Code, Item.Vectors (K), Valid);
               end loop;
            else
               Read_Vector (S, Guess, Header.Forward_Code, Item.Vectors (0), Valid);
            end if;
         end if;
      end Read_Motion;

      ------------------------------------------------------------------------------------------------------------
      --  Macroblocks of I, P and S pictures.

      procedure Read_Quantizer_Step is
      begin
         Change_Quantizer (F, Quantizer_Steps (Read (S, 2)));
      end Read_Quantizer_Step;

      procedure Read_Macroblock (Index : Natural) is
         Symbol   : Natural;
         Kind     : Natural;
         Luma     : Natural;
         Split_DC : constant Boolean := F.Quantizer < Header.DC_Threshold;
         Uses_AC  : Boolean;
         Warp     : Boolean := False;
      begin
         MB.Field_DCT := False;
         loop
            if Header.Kind = Intra then
               Read_Symbol (S, Intra_Type_Lookup, 9, Symbol, Valid);
               --  Types 3 and 4, and 8 for stuffing.
               Kind := 3 + Symbol / 4;
               exit when Symbol /= 8 or else not Valid;
            else
               if Flag (S) then
                  Skip_Macroblock (Index);
                  Note_Motion (F, Index, MB.Movement (Forward), Skipped => not Global);
                  Finish_Macroblock (F, Index);
                  return;
               end if;
               Read_Symbol (S, Inter_Type_Lookup, 13, Symbol, Valid);
               --  Types in the order of the table: inter, intra, inter with step, intra with step, four vectors,
               --  and stuffing.
               Kind := (case Symbol / 4 is when 0 => 0, when 1 => 3, when 2 => 1, when 3 => 4, when 4 => 2,
                                           when others => 5);
               --  H.263 has more types.
               Valid := Valid and then Symbol <= 20;
               exit when Symbol /= 20 or else not Valid;
            end if;
            if S.Overrun then
               Valid := False;
            end if;
            exit when not Valid;
         end loop;
         if not Valid or else Kind = 5 then
            Valid := False;
            return;
         end if;

         MB.Intra := Kind in 3 | 4;
         if MB.Intra then
            Uses_AC := Flag (S);
            Read_Symbol (S, Pattern_Lookup, 6, Luma, Valid);
            if Kind = 4 then
               Read_Quantizer_Step;
            end if;
            if Current.Interlaced then
               MB.Field_DCT := Flag (S);
            end if;
            Note_Intra (F, Index);
            for Block in Block_Number loop
               exit when not Valid;
               Read_Intra_Block
                 (Index, Block, Is_Set (4 * Luma + Symbol mod 4, Block), Uses_AC, Split_DC, null);
            end loop;
         else
            if Global and then Kind /= 2 then
               Warp := Flag (S);
            end if;
            Read_Symbol (S, Pattern_Lookup, 6, Luma, Valid);
            Luma := 15 - Luma mod 16;
            if Kind = 1 then
               Read_Quantizer_Step;
            end if;
            if Current.Interlaced and then (Luma > 0 or else Symbol mod 4 > 0 or else Errors.Always_Field_Flag) then
               MB.Field_DCT := Flag (S);
            end if;
            MB.Used := [Forward => True, Backward => False];
            if Warp then
               MB.Movement (Forward) := Global_Vector (Index);
            else
               Read_Motion
                 (Index, Four => Kind = 2, In_Fields => Current.Interlaced and then Kind /= 2 and then Flag (S),
                  Item => MB.Movement (Forward));
            end if;
            Note_Motion (F, Index, MB.Movement (Forward));
            Read_Inter_Blocks (4 * Luma + Symbol mod 4, False);
         end if;
         if Valid then
            Finish_Macroblock (F, Index);
         end if;
      end Read_Macroblock;

      ------------------------------------------------------------------------------------------------------------
      --  Macroblocks of B pictures.

      Later : State_Grid renames F.Pool.Pool (F.References (Backward)).States.all;

      --  Direct mode: the motion of the next reference's macroblock, divided in proportion to time, and one coded
      --  difference.
      procedure Set_Direct (Index : Natural; Change : Vector) is
         Theirs : Macroblock_State renames Later (Index);

         procedure Divide (Whole, Own, All_Of : Integer; Change : Integer; To, Back : out Component) is
         begin
            To := Component (Integer_64 (Whole) * Integer_64 (Own) / Integer_64 (All_Of)) + Change;
            Back := (if Change /= 0 then To - Whole
                     else Component (Integer_64 (Whole) * Integer_64 (Own - All_Of) / Integer_64 (All_Of)));
         end Divide;

         procedure Divide (Whole : Vector; Own, All_Of : Integer; To, Back : out Vector) is
         begin
            Divide (Whole.X, Own, All_Of, Change.X, To.X, Back.X);
            Divide (Whole.Y, Own, All_Of, Change.Y, To.Y, Back.Y);
         end Divide;

         Ahead, Back : Motion;
      begin
         if not Theirs.Intra and then Theirs.Movement.Shape = Fields then
            Ahead.Shape := Fields;
            Back.Shape := Fields;
            for K in Field_Number loop
               declare
                  Source : constant Integer := Boolean'Pos (Theirs.Movement.Bottom (K));
                  --  How many fields closer the reference's field is.
                  Closer : constant Integer := (if Header.Top_First then K - Source else Source - K);
               begin
                  Ahead.Bottom (K) := Theirs.Movement.Bottom (K);
                  Back.Bottom (K) := K = 1;
                  Divide (Theirs.Movement.Vectors (K), Integer (Time.Field_Own) + Closer,
                          Integer'Max (1, Integer (Time.Field_References) + Closer),
                          Ahead.Vectors (K), Back.Vectors (K));
               end;
            end loop;
         else
            --  Quarter-sample video predicts the four blocks one by one even if they move together.
            Ahead.Shape :=
              (if (not Theirs.Intra and then Theirs.Movement.Shape = Quartered)
                 or else (Current.Quarter_Sample and then not Errors.Whole_Direct)
               then Quartered else Whole);
            Back.Shape := Ahead.Shape;
            for K in Quarter loop
               Divide (Theirs.Vectors (K), Integer (Time.Own), Integer (Time.References), Ahead.Vectors (K),
                       Back.Vectors (K));
            end loop;
         end if;
         MB.Movement := [Forward => Ahead, Backward => Back];
         MB.Used := [others => True];
      end Set_Direct;

      procedure Read_B_Macroblock (Index : Natural) is
         Pattern   : Natural := 0;
         Direct    : Boolean := False;
         In_Fields : Boolean := False;
         Empty     : Boolean;
         Change    : Vector;
      begin
         if Index mod F.Pool.Columns = 0 then
            Last := [others => [others => Zero]];
         end if;
         MB.Intra := False;
         MB.Field_DCT := False;
         MB.Coded := [others => False];
         F.Pool.Pool (F.Target).States (Index).Segment := F.Segment;
         if Later (Index).Skipped then
            MB.Used := [Forward => True, Backward => False];
            MB.Movement (Forward) := (others => <>);
            Finish_Macroblock (F, Index);
            return;
         elsif Flag (S) then
            Set_Direct (Index, Zero);
            Finish_Macroblock (F, Index);
            return;
         end if;
         Empty := Flag (S);
         if Flag (S) then
            Direct := True;
         elsif Flag (S) then
            MB.Used := [others => True];
         elsif Flag (S) then
            MB.Used := [Forward => False, Backward => True];
         elsif Flag (S) then
            MB.Used := [Forward => True, Backward => False];
         else
            Valid := False;
            return;
         end if;
         if not Empty then
            Pattern := Read (S, 6);
         end if;
         if not Direct and then Pattern > 0 and then Flag (S) then
            Change_Quantizer (F, (if Flag (S) then 2 else -2));
         end if;
         if Current.Interlaced then
            if Pattern > 0 then
               MB.Field_DCT := Flag (S);
            end if;
            In_Fields := not Direct and then Flag (S);
         end if;

         if Direct then
            Read_Vector (S, Zero, 1, Change, Valid);
            Set_Direct (Index, Change);
         else
            if In_Fields then
               for D in Direction loop
                  if MB.Used (D) then
                     MB.Movement (D) := (Shape => Fields, others => <>);
                     MB.Movement (D).Bottom (0) := Flag (S);
                     MB.Movement (D).Bottom (1) := Flag (S);
                  end if;
               end loop;
            end if;
            for D in Direction loop
               if MB.Used (D) then
                  declare
                     Code : constant Positive :=
                       (if D = Forward then Header.Forward_Code else Header.Backward_Code);
                     V    : Vector;
                  begin
                     if In_Fields then
                        for K in Field_Number loop
                           Read_Vector (S, (Last (D, K).X, Last (D, K).Y / 2), Code, V, Valid);
                           MB.Movement (D).Vectors (K) := V;
                           Last (D, K) := (V.X, 2 * V.Y);
                        end loop;
                     else
                        Read_Vector (S, Last (D, 0), Code, V, Valid);
                        MB.Movement (D) := (Shape => Whole, Vectors => [others => V], others => <>);
                        Last (D, 0) := V;
                        Last (D, 1) := V;
                     end if;
                  end;
               end if;
            end loop;
         end if;
         Read_Inter_Blocks (Pattern, False);
         if Valid then
            Finish_Macroblock (F, Index);
         end if;
      end Read_B_Macroblock;

      ------------------------------------------------------------------------------------------------------------
      --  Data partitions.

      procedure Read_Part_DC (Index : Natural) is
         Part  : Part_Entry renames Parts (Index);
         Value : Integer;
      begin
         if Part.Split_DC then
            for Block in Block_Number loop
               exit when not Valid;
               Read_DC (Index, Block, Value, Part.Above (Block));
               Part.DC (Block) := Value;
            end loop;
         end if;
      end Read_Part_DC;

      --  Types and vectors, or for an I picture types and DC values, up to the marker. Next is the macroblock after
      --  the last one.
      procedure Read_First_Part (From : Natural; Next : out Natural) is
         Symbol : Natural;
      begin
         Next := From;
         loop
            Skip_Stuffing;
            if Header.Kind = Intra then
               exit when Peek (S, 19) = DC_Marker;
            else
               exit when Peek (S, 17) = Motion_Marker;
            end if;
            if Next >= Total or else S.Overrun then
               Valid := False;
               return;
            end if;
            declare
               Part : Part_Entry renames Parts (Next);
            begin
               Part := (others => <>);
               if Header.Kind = Intra then
                  Read_Symbol (S, Intra_Type_Lookup, 9, Symbol, Valid);
                  if not Valid or else Symbol > 7 then
                     Valid := False;
                     return;
                  end if;
                  Part.Intra := True;
                  Part.Chroma := Symbol mod 4;
                  Part.Split_DC := F.Quantizer < Header.DC_Threshold;
                  if Symbol >= 4 then
                     Read_Quantizer_Step;
                  end if;
                  Part.Quantizer := F.Quantizer;
                  Note_Intra (F, Next);
                  Read_Part_DC (Next);
               elsif Flag (S) then
                  Part.Skipped := True;
                  Skip_Macroblock (Next);
                  Part.Movement := MB.Movement (Forward);
                  Note_Motion (F, Next, Part.Movement, Skipped => not Global);
               else
                  Read_Symbol (S, Inter_Type_Lookup, 13, Symbol, Valid);
                  if not Valid or else Symbol > 19 then
                     Valid := False;
                     return;
                  end if;
                  Part.Chroma := Symbol mod 4;
                  Part.Change := Symbol / 4 in 2 | 3;
                  Part.Intra := Symbol / 4 in 1 | 3;
                  if Part.Intra then
                     Note_Intra (F, Next);
                  else
                     if Global and then Symbol < 16 and then Flag (S) then
                        Part.Movement := Global_Vector (Next);
                     else
                        Read_Motion (Next, Four => Symbol >= 16, In_Fields => False, Item => Part.Movement);
                     end if;
                     Note_Motion (F, Next, Part.Movement);
                  end if;
               end if;
            end;
            if not Valid then
               return;
            end if;
            Next := Next + 1;
         end loop;
         Skip (S, (if Header.Kind = Intra then 19 else 17));
         Valid := Next > From;
      end Read_First_Part;

      --  Patterns, and for other than I pictures the quantizer steps and DC values.
      procedure Read_Second_Part (From, Next : Natural) is
      begin
         for Index in From .. Next - 1 loop
            declare
               Part : Part_Entry renames Parts (Index);
            begin
               if not Part.Skipped then
                  if Part.Intra then
                     Part.Predicted := Flag (S);
                  end if;
                  Read_Symbol (S, Pattern_Lookup, 6, Part.Luma, Valid);
                  exit when not Valid;
                  if not Part.Intra then
                     Part.Luma := 15 - Part.Luma;
                  end if;
                  if Header.Kind /= Intra then
                     Part.Split_DC := Part.Intra and then F.Quantizer < Header.DC_Threshold;
                     if Part.Change then
                        Read_Quantizer_Step;
                     end if;
                     if Part.Intra then
                        Read_Part_DC (Index);
                     end if;
                  end if;
               end if;
               if Header.Kind /= Intra then
                  Part.Quantizer := F.Quantizer;
               end if;
               F.Pool.Pool (F.Target).States (Index).Quantizer := Part.Quantizer;
            end;
            exit when not Valid;
         end loop;
      end Read_Second_Part;

      --  Coefficients.
      procedure Read_Third_Part (From, Next : Natural) is
      begin
         MB.Field_DCT := False;
         for Index in From .. Next - 1 loop
            declare
               Part : aliased Part_Entry := Parts (Index);
            begin
               F.Quantizer := Part.Quantizer;
               MB.Intra := Part.Intra;
               MB.Used := [Forward => True, Backward => False];
               MB.Movement (Forward) := Part.Movement;
               MB.Coded := [others => False];
               if Part.Intra then
                  for Block in Block_Number loop
                     exit when not Valid;
                     Read_Intra_Block
                       (Index, Block, Is_Set (4 * Part.Luma + Part.Chroma, Block), Part.Predicted, Part.Split_DC,
                        Part'Access);
                  end loop;
               elsif not Part.Skipped then
                  Read_Inter_Blocks (4 * Part.Luma + Part.Chroma, Current.Reversible);
               end if;
            end;
            exit when not Valid;
            Finish_Macroblock (F, Index);
         end loop;
      end Read_Third_Part;

      ------------------------------------------------------------------------------------------------------------

      Next  : Natural := 0;
      Found : Boolean;
      Start : Bit_Source;
   begin
      while 2 ** Number_Bits < Total loop
         Number_Bits := Number_Bits + 1;
      end loop;
      Status := Ok;
      F.Quantizer := Header.Quantizer;
      Start_Picture (F);
      while Next < Total and then Valid loop
         if Next mod F.Pool.Columns = 0 or else Partitioned then
            Work_Budget.Charge (Env.Work, Natural_64 (F.Pool.Columns) * 384, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
         Skip_Stuffing;
         Look_For_Marker (Found, Start);
         if Found then
            declare
               Probe  : Bit_Source := Start;
               Number : Natural;
            begin
               Skip (Probe, Marker_Zeros + 1);
               Number := Read (Probe, Number_Bits);
               if Number = Next then
                  S := Start;
                  Read_Packet_Header (Number);
               elsif Number < Next or else Header.Kind /= Bidirectional or else not Later (Next).Skipped then
                  --  Macroblocks are missing, other than ones of a B picture that need no code.
                  Valid := False;
               end if;
            end;
         end if;
         exit when not Valid;
         if Partitioned then
            declare
               First : constant Natural := Next;
               Q     : constant Positive := F.Quantizer;
            begin
               Read_First_Part (First, Next);
               if Valid then
                  if Header.Kind /= Intra then
                     F.Quantizer := Q;
                  end if;
                  Read_Second_Part (First, Next);
               end if;
               if Valid then
                  Read_Third_Part (First, Next);
               end if;
            end;
         else
            if Header.Kind = Bidirectional then
               Read_B_Macroblock (Next);
            else
               Read_Macroblock (Next);
            end if;
            Next := Next + 1;
         end if;
         Valid := Valid and then not S.Overrun;
      end loop;
      if not Valid then
         Videolib.Diagnostics.Add
           (Env.Diagnostics, Videolib.Diagnostics.Codec_Bad_Bitstream,
            Detail => "MPEG-4: damaged at macroblock" & Natural'Image (Natural'Max (Next, 1) - 1));
         Status := Malformed;
      end if;
   end Decode;

end Videolib.Internal.Codecs.MPEG4_Planes;
