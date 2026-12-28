package body Videolib_Fixtures.Coded is

   type Text is not null access constant String;

   --  Allocated once, for the case table below.
   function S (Value : String) return Text is (new String'(Value));

   Table : constant Case_List :=
     [(S ("mpeg4_simple.avi"), MPEG4, FFmpeg, 128, 96, False, 12, 2,
       S ("-c:v mpeg4 -bf 0 -g 6 -flags +mv4+aic -q:v 4"),
       S ("MPEG-4 Part 2, four vectors, predicted coefficients"),
       S ("114c097eadb0dd938ef88060dd4d732b9cfad53de345d39fa62423e5cd497474"),
       S ("8ce1e7e7d3a5c9ddc72b408eced9933d")),
      (S ("mpeg4_weighted.mp4"), MPEG4, FFmpeg, 128, 96, False, 12, 2,
       S ("-c:v mpeg4 -bf 2 -g 6 -mpeg_quant 1 -q:v 3"),
       S ("MPEG-4 Part 2, B pictures, weighted quantization"),
       S ("212b690c5e6601262726325df4990819e47267d088fdaa8cdb22de6e101f9baa"),
       S ("fec1d8b78f98596e064a3d09f470db2a")),
      (S ("mpeg4_quarter.mkv"), MPEG4, FFmpeg, 128, 96, False, 12, 2,
       S ("-c:v mpeg4 -bf 2 -g 6 -flags +qpel+mv4 -mbd rd -q:v 3"),
       S ("MPEG-4 Part 2, B pictures, quarter-sample motion"),
       S ("d094f4dc51f06f6a2fa0f9bbc2178188094568e024c6d8136272280fc20d0982"),
       S ("061ab1b75bcd6133af5c65d09c8caeb0")),
      (S ("mpeg4_fields.avi"), MPEG4, FFmpeg, 128, 96, True, 12, 2,
       S ("-c:v mpeg4 -bf 2 -g 6 -flags +ildct+ilme -alternate_scan 1 -q:v 4"),
       S ("MPEG-4 Part 2, interlaced, alternate scan"),
       S ("b5d1284de4ebf503ca10d0cb629cdd8b05b9a9b575447bfaa01587c69b5c67b1"),
       S ("3e00d7eeb7a647e3c5751bdb937e14f0")),
      (S ("mpeg4_fields_quarter.mov"), MPEG4, FFmpeg, 128, 96, True, 12, 2,
       S ("-c:v mpeg4 -bf 1 -g 6 -flags +ildct+ilme+qpel -q:v 4"),
       S ("MPEG-4 Part 2, interlaced, quarter-sample motion"),
       S ("ab4e3d924129db7c1ade2d4538f7ea5e0805da96bbb4f99c0d377b651f4b733b"),
       S ("46733f1974c3b883a6a6c5681edf763c")),
      (S ("mpeg4_packets.mov"), MPEG4, FFmpeg, 128, 96, False, 12, 2,
       S ("-c:v mpeg4 -bf 2 -g 6 -ps 200 -q:v 6"),
       S ("MPEG-4 Part 2, video packets"),
       S ("ee10c932388988791c42145d0daa8ec2da57fe95f2ef33249fb887d6751679af"),
       S ("022ecf5ec4639acb0f2f2f0110779b08")),
      (S ("mpeg4_partitions.avi"), MPEG4, FFmpeg, 128, 96, False, 12, 2,
       S ("-c:v mpeg4 -bf 0 -g 6 -flags +mv4 -data_partitioning 1 -ps 300 -q:v 5"),
       S ("MPEG-4 Part 2, data partitions"),
       S ("b649ff0992bbcf33632b86aadbf1e91e39d599db908b445dba46c4d0202da75c"),
       S ("94cefe1fcf1895c14b4d69b8c976fce5")),
      (S ("mpeg4_reversible.avi"), MPEG4, FFmpeg_Reversible, 128, 96, False, 12, 2,
       S ("-c:v mpeg4 -bf 0 -g 6 -flags +mv4 -data_partitioning 1 -ps 300 -q:v 8"),
       S ("MPEG-4 Part 2, data partitions, reversible codes"),
       S ("226813bc8de73e58cbbf46540d073bec01529f8daa46c786d983ae91a7bacf90"),
       S ("27356d789c0537504e726ac734dd188b")),
      (S ("mpeg4_odd.avi"), MPEG4, FFmpeg, 102, 74, False, 12, 2,
       S ("-c:v mpeg4 -bf 1 -g 6 -q:v 5"),
       S ("MPEG-4 Part 2, size not a multiple of 16"),
       S ("387c9aa06e1938a876c022d491c4326f21c1f24586eb3c627b28492adf1f3615"),
       S ("15c4476b94ff696bebe6c252e3689443")),
      (S ("xvid_packed.avi"), MPEG4, FFmpeg, 128, 96, False, 13, 2,
       S ("-c:v libxvid -bf 2 -g 13 -q:v 4"),
       S ("MPEG-4 Part 2 by Xvid, B pictures packed into the packets of their references"),
       S ("a4a719f86c03fb47627897d30ec0583d52d62c8d20725f6dafceaf78486807f4"),
       S ("296a9231fb856f8c682dfd3cd91185be")),
      (S ("xvid_global.avi"), MPEG4, FFmpeg, 128, 96, False, 13, 2,
       S ("-c:v libxvid -bf 2 -g 13 -gmc 1 -flags +qpel -q:v 4"),
       S ("MPEG-4 Part 2 by Xvid, global and quarter-sample motion, packed"),
       S ("4a8af61cc7786b4d23b0690257d6ca4629bcdd685f190937e34cd820dd7ecb99"),
       S ("2cf642d5b269e121250e8e308491d044")),
      (S ("xvid_fields.avi"), MPEG4, FFmpeg, 128, 96, True, 12, 2,
       S ("-c:v libxvid -bf 2 -g 12 -flags +ildct+ilme -q:v 4"),
       S ("MPEG-4 Part 2 by Xvid, interlaced, packed"),
       S ("a49e067939031f0e5e99be42c1f907129e010b5e329c0eac9361f6e701519923"),
       S ("a32d3b84ceb1283906482ab6bd77c41a")),
      (S ("h263_baseline.3gp"), H263, FFmpeg, 128, 96, False, 12, 2,
       S ("-c:v h263 -g 6 -q:v 4"),
       S ("H.263 baseline"),
       S ("08b39d146ec8e5f84d546352fd08f818da71d96539befbeaba22c25614493bac"),
       S ("1f489ed20a99c0a9e3ed608ba1ae9341")),
      (S ("h263_groups.mov"), H263, FFmpeg, 128, 96, False, 12, 2,
       S ("-c:v h263 -g 6 -ps 200 -q:v 4"),
       S ("H.263 with headers of groups of blocks"),
       S ("5a834b8981e3f2037cf2e09cf0866b17406ed1d7a1800eef03de4c2179484b62"),
       S ("1f489ed20a99c0a9e3ed608ba1ae9341")),
      (S ("h263_overlapped.avi"), H263, Source_Closer, 128, 96, False, 12, 0,
       S ("-c:v h263 -g 12 -flags +mv4 -obmc 1 -q:v 5"),
       S ("H.263, four vectors, overlapped prediction"),
       S ("722e8675092843e5826b7b2e40624ea54d7be9edd06d8727d21b554e9fff20f7"),
       S ("9ed65721b9c8b8ab46778ea9d232901c")),
      (S ("h263_long_vectors.avi"), H263, FFmpeg, 132, 100, False, 12, 2,
       S ("-c:v h263p -g 6 -umv 1 -q:v 5"),
       S ("H.263 with extended header, long vectors"),
       S ("f6abefb7921f7872abae9f8ee44f3928a7f40eef183fc556b697b83624f42dc6"),
       S ("957a403ed3830670eff6074ca83f3efe")),
      (S ("h263_advanced_intra.mkv"), H263, FFmpeg, 128, 96, False, 12, 2,
       S ("-c:v h263p -g 4 -flags +aic -q:v 4"),
       S ("H.263, advanced intra coding"),
       S ("5bb4ed6d1b1d96582f5b3cb728959d5e20cba11fe121b7f31165fb2a87804177"),
       S ("91c4ccb4c2921748777503269f1b04f6")),
      (S ("h263_second_codes.avi"), H263, FFmpeg, 128, 96, False, 12, 2,
       S ("-c:v h263p -g 6 -aiv 1 -q:v 3"),
       S ("H.263, alternative inter codes"),
       S ("98ec1dc0584f8bfbc79a90705921247d9570544c6fa956c46cdcb43e370c6585"),
       S ("0f360f09000362980c04cace7b72b425")),
      (S ("h263_deblocked.avi"), H263, FFmpeg, 128, 96, False, 12, 1,
       S ("-c:v h263p -g 6 -flags +loop -q:v 9"),
       S ("H.263, deblocking filter"),
       S ("6343de7d6f8ccce13b428b85ccc6f8e11721abda1cb38236a5c7d5313f4b5d2e"),
       S ("9feddf1b6e3fd0f09c9344057b7cb3b1")),
      (S ("h263_slices.avi"), H263, FFmpeg, 128, 96, False, 12, 2,
       S ("-c:v h263p -g 6 -structured_slices 1 -ps 300 -q:v 5"),
       S ("H.263, slices"),
       S ("a5e74460f0c548055c939597f056c67366db84ed998e2b90de875f8998483a5b"),
       S ("d522a65140bf3aa16b1670a14245178d")),
      (S ("sorenson_h263.avi"), H263, FFmpeg, 128, 96, False, 12, 2,
       S ("-c:v flv1 -g 6 -q:v 3"),
       S ("Sorenson H.263"),
       S ("b3ed2e678b3030423deac8df0f1a467705754fcbd9b80feaeb773b4b570ba576"),
       S ("c9d0e69dd426d0ea1c3ff32833b6858c")),
      (S ("microsoft_v2.avi"), Microsoft, FFmpeg, 128, 96, False, 12, 1,
       S ("-c:v msmpeg4v2 -g 6 -q:v 4"),
       S ("Microsoft MPEG-4 version 2"),
       S ("6d437ffcc26ff548804096fb7da7c4a9f8a081c2c989e07298e48494bed28ffd"),
       S ("39101afd5c67d04fbb7647c1d5d0bfef")),
      (S ("microsoft_v3.avi"), Microsoft, FFmpeg, 128, 96, False, 12, 2,
       S ("-c:v msmpeg4 -vtag DIV3 -g 6 -q:v 4"),
       S ("Microsoft MPEG-4 version 3 (DivX 3)"),
       S ("238de1c821889f5f67d80f10556f619ff8227108a58e5c75fe3719bad7cbf472"),
       S ("cceb5b1e5f51a31ed34546039e579432")),
      (S ("microsoft_v3_fine.mkv"), Microsoft, FFmpeg, 102, 74, False, 12, 2,
       S ("-c:v msmpeg4 -g 6 -q:v 2"),
       S ("Microsoft MPEG-4 version 3, fine quantization"),
       S ("b85f6b2542cbf7367858fd9238d830e458761a40ac9c9219d7e5caf999a5f468"),
       S ("1f0f175194d0a9e4d6a035bacf9ac783")),
      (S ("microsoft_v3_coarse.avi"), Microsoft, FFmpeg, 128, 96, False, 12, 1,
       S ("-c:v msmpeg4 -vtag MP43 -g 6 -q:v 27"),
       S ("Microsoft MPEG-4 version 3, coarse quantization"),
       S ("af242876af29ec1f3436ac3e27c044dacf15e2f97fbfddd2f1ffd45c0fac74d6"),
       S ("b54a028a9992eef42f1a75dc706cebb2")),
      (S ("sorenson_h263.mkv"), H263, FFmpeg, 102, 74, False, 12, 2,
       S ("-c:v flv1 -g 6 -q:v 5"),
       S ("Sorenson H.263 in Matroska"),
       S ("073bee8d543675b91ca815a5a402054ac4b30b90f26efec34c6022001b5ad0fc"),
       S ("bce85860b40d12a997518c5011ad64f7")),
      (S ("sorenson_h263.mov"), H263, FFmpeg, 128, 96, False, 12, 1,
       S ("-c:v flv1 -g 6 -q:v 8"),
       S ("Sorenson H.263 in QuickTime"),
       S ("a61ed3ad04b04797b14a29cf3ffbf00f84ca339c1947c4f46e9c860e0018963a"),
       S ("d2110987b19fed36eae462be207bd599")),
      (S ("microsoft_v2.mkv"), Microsoft, FFmpeg, 102, 74, False, 12, 2,
       S ("-c:v msmpeg4v2 -g 6 -q:v 3"),
       S ("Microsoft MPEG-4 version 2 in Matroska"),
       S ("cebdb546a0933af4e1146149f8fa8fad79ca0a7a555418f30b9ff7c368c6c51c"),
       S ("ea30f4f3bc28e49f880bfc89984ef379")),
      (S ("microsoft_v2.mov"), Microsoft, FFmpeg, 128, 96, False, 12, 1,
       S ("-c:v msmpeg4v2 -g 6 -q:v 8"),
       S ("Microsoft MPEG-4 version 2 in QuickTime"),
       S ("fd608c49a759bd787ff324024bd66d4bf8044dc76cf37e6fc76a51c4359ddbe4"),
       S ("d2110987b19fed36eae462be207bd599")),
      (S ("microsoft_v3.mov"), Microsoft, FFmpeg, 128, 96, False, 12, 2,
       S ("-c:v msmpeg4 -g 6 -q:v 5"),
       S ("Microsoft MPEG-4 version 3 in QuickTime"),
       S ("b00a2db8ae926a16aeb69df1b592c6af8fd0a4b5f41b6baa0d3d3f17a50383d3"),
       S ("38256647a776376f08388c6faa93893a"))];

   function Cases return Case_List is (Table);

   --  Sample (X, Y) of a plane at full size: a slope with texture that moves left, and a square that moves the
   --  other way.
   function Value (Plane, X, Y, F : Natural) return Natural is
      Column    : constant Natural := X + 3 * F;
      Texture   : constant Natural :=
        ((Column * (5 + 2 * Plane) + Y * 11) mod 64 + (Column * Y / 8) mod 32) / (1 + Y / 24);
      Slope     : constant Natural := 40 + 30 * Plane + Column / 2 + Y / 2;
      In_Square : constant Boolean := X in 4 * F + 8 .. 4 * F + 39 and then Y in 2 * F + 12 .. 2 * F + 43;
   begin
      return Natural'Min (235, (if In_Square then 210 - 40 * Plane + (X + Y) mod 5 else Slope + Texture));
   end Value;

   function Raw_Frames (Item : Case_Info) return Byte_Array is
      B : Builder;
   begin
      for F in 0 .. Item.Frames - 1 loop
         for Plane in 0 .. 2 loop
            declare
               Scale : constant Positive := (if Plane = 0 then 1 else 2);
            begin
               for Y in 0 .. Item.Height / Scale - 1 loop
                  for X in 0 .. Item.Width / Scale - 1 loop
                     B.U8 (Value (Plane, X * Scale, Y * Scale, (if Item.Woven then 2 * F + Y mod 2 else F)));
                  end loop;
               end loop;
            end;
         end loop;
      end loop;
      return B.To_Array;
   end Raw_Frames;

   function Image (N : Natural) return String is
      Text : constant String := N'Image;
   begin
      return Text (Text'First + 1 .. Text'Last);
   end Image;

   function Manifest_Row (Item : Case_Info; Size : Natural) return String is
     ("| " & Item.Name.all & " | " & Image (Size) & " | " & Item.Digest.all & " | " & Item.Content.all & ", "
      & Image (Item.Width) & "x" & Image (Item.Height) & ", " & Image (Item.Frames) & " frames, oracle: "
      & (if Item.By = Source_Closer then "the source, no farther than FFmpeg's decoder"
         elsif Item.Allowed = 0 then "FFmpeg decoder, exact"
         else "FFmpeg decoder, samples within " & Image (Item.Allowed))
      & " | MIT (videolib_fixtures frames; encoded offline by FFmpeg 6.1.1"
      & (if Item.By = FFmpeg_Reversible then ", changed to write reversible codes" else "") & ") |");

end Videolib_Fixtures.Coded;
