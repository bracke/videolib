package body Videolib_Fixtures.FFV1 is

   use Interfaces;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;

   --  Every case, allocated once.
   All_Cases : constant Case_List :=
     [(new String'("ffv1_yuv420_rice_32x24.mkv"), YUV420, 32, 24, 3, Rice, False, 1, False, 1, 3, False,
       new String'("240fd3c0a1a87c398f9230c76c64730455f579d452c30d6496be57d699f7d476"), Matroska),
      (new String'("ffv1_yuv420_range_crc_slices4_gop2_33x17.mkv"), YUV420, 33, 17, 4, Range_Default, True, 4, True,
       2, 3, False,
       new String'("063edf2df54649a7d15c62cf48a85ddc633833d76030e0dde9e6475fa87f4d13"), Matroska),
      (new String'("ffv1_yuv422_custom_crc_slices6_gop3_40x30.mkv"), YUV422, 40, 30, 5, Range_Custom, False, 6, True,
       3, 3, False,
       new String'("8b6930ee3d96d41e6e70dd86056603958c10a5061cf03da6e390f0dbe5b08df4"), Matroska),
      (new String'("ffv1_yuv444_rice_large_slices9_24x18.mkv"), YUV444, 24, 18, 3, Rice, True, 9, False, 1, 3, False,
       new String'("8e5713df90b3c9d473e5467fad92a47d012196023866d289ddf15a578198c7c0"), Matroska),
      (new String'("ffv1_gray_custom_large_31x19.mkv"), Gray, 31, 19, 3, Range_Custom, True, 1, False, 1, 3, False,
       new String'("9afab9563e8f7a4242b153ee542a9eabe81c16b9f2be2c19bbdf02f2a636fd67"), Matroska),
      (new String'("ffv1_rgb_rice_crc_slices4_gop2_20x12.mkv"), RGB, 20, 12, 4, Rice, False, 4, True, 2, 3, False,
       new String'("7a03f61b0913dbeffb364a8835c383ab3174d6332e1f1e457abf4c4be3a3fde1"), Matroska),
      (new String'("ffv1_rgb_custom_large_slices6_36x20.mkv"), RGB, 36, 20, 3, Range_Custom, True, 6, False, 1, 3,
       False,
       new String'("359040e715e17ce9b7b1ef2e1969379253c61a191e8d9e619deb91414b892010"), Matroska),
      (new String'("ffv1_rgb_range_crc_16x16.mkv"), RGB, 16, 16, 2, Range_Default, False, 1, True, 1, 3, False,
       new String'("8d04fbb7312de54f412677be1a7862c59110699fdf882d134bf9c353318aeea9"), Matroska),
      (new String'("ffv1_yuv420_rice_crc_slices4_gop4_48x32.mkv"), YUV420, 48, 32, 8, Rice, False, 4, True, 4, 3,
       False,
       new String'("4380b402bc51b10b6b01e96915cfb153abdd87497338df43c87de2d5ec2aa00b"), Matroska),
      (new String'("ffv1_yuv420_custom_large_twopass_gop2_40x24.mkv"), YUV420, 40, 24, 4, Range_Custom, True, 1,
       True, 2, 3, True,
       new String'("7d7272f7cde264e729a538ef4e36d666216ecb42ee9d222154c55345c97ff06a"), Matroska),
      (new String'("ffv1_rgb_range_twopass_slices4_24x16.mkv"), RGB, 24, 16, 3, Range_Default, False, 4, False, 1, 3,
       True,
       new String'("beb1f93a63822528832c057644acb14b097ba4a23b89b61279a1c90d9eab585a"), Matroska),
      (new String'("ffv1_yuv411_range_32x16.mkv"), YUV411, 32, 16, 1, Range_Default, False, 1, False, 1, 3, False,
       new String'("38ac942ad9433f8122173b70fd68a10ec133c4d37e4b21f3b221a2c7c99255ec"), Matroska),
      (new String'("ffv1_yuv420p10_range_16x16.mkv"), YUV420_10, 16, 16, 1, Range_Default, False, 1, False, 1, 3,
       False,
       new String'("df9c23ffa7893e22b4fcca5b23934e2c169c0e03a74761234b9ea13a1fa574ed"), Matroska),
      (new String'("ffv1_yuva420_range_16x16.mkv"), YUVA420, 16, 16, 1, Range_Default, False, 1, False, 1, 3, False,
       new String'("36bcbf9eb958942a5d491dac908530fff4862ac008a78102f29db526928fdffa"), Matroska),
      (new String'("ffv1_v1_yuv420_range_16x16.mkv"), YUV420, 16, 16, 1, Range_Default, False, 1, False, 1, 1, False,
       new String'("d5737eb541a05e994175ec89bf2c6d29c361bd69ae89e2cd86c630b2bc069f94"), Matroska),
      (new String'("ffv1_v1_yuv420p_custom_22x14.mkv"), YUV420, 22, 14, 3, Range_Custom, False, 1, False, 1, 1, False,
       new String'("cec2e7f2c4de780a5e005c471867bb50311647be5e96871d96fba22df064fd64"), Matroska),
      (new String'("ffv1_v0_yuv420p_rice_gop3_22x14.mkv"), YUV420, 22, 14, 3, Rice, False, 1, False, 3, 0, False,
       new String'("233e1aee9762298b40372a094967bf26f36f7229e3a33dec5c39c1f329a63cda"), Matroska),
      (new String'("ffv1_v1_yuv422p_rice_gop2_19x13.mkv"), YUV422, 19, 13, 3, Rice, False, 1, False, 2, 1, False,
       new String'("c2bbf1057466210b664ff1011f74655948203bce03bc20c8c3cb3c0c16f9e329"), Matroska),
      (new String'("ffv1_v0_yuv422p_range_19x13.mkv"), YUV422, 19, 13, 3, Range_Default, False, 1, False, 1, 0, False,
       new String'("d5b80f996c3dc8462a9870dadf4f5a603ba54bfcd0ee9aab3378bc71f6a71bd4"), Matroska),
      (new String'("ffv1_v1_yuv444p_custom_large_26x10.mkv"), YUV444, 26, 10, 3, Range_Custom, True, 1, False, 1, 1,
       False,
       new String'("4ca5a01569462b10a762abda49a188b022099b847d77cab39af3b9e014aee4b4"), Matroska),
      (new String'("ffv1_v0_yuv444p_custom_gop3_26x10.mkv"), YUV444, 26, 10, 3, Range_Custom, False, 1, False, 3, 0,
       False,
       new String'("da40c7769ef2b60813a796b46c8891195fae8ce39146d60333cc063bc278c389"), Matroska),
      (new String'("ffv1_v1_gray_range_gop2_17x18.mkv"), Gray, 17, 18, 3, Range_Default, False, 1, False, 2, 1, False,
       new String'("020f61717647d6e585246b0051a8dad4e57896b2718d6d0a66e158c4e96f1546"), Matroska),
      (new String'("ffv1_v0_gray_rice_17x18.mkv"), Gray, 17, 18, 3, Rice, False, 1, False, 1, 0, False,
       new String'("044700ba94c1b5374587a438d5fa0c4b4eba218d9bf238b981501de31607dbfe"), Matroska),
      (new String'("ffv1_v1_bgr0_rice_22x14.mkv"), RGB, 22, 14, 3, Rice, False, 1, False, 1, 1, False,
       new String'("a56902a22624c0e8af729098e9f42b240463999f4ab655e8f0cc6ef361541e37"), Matroska),
      (new String'("ffv1_v0_bgr0_range_gop3_22x14.mkv"), RGB, 22, 14, 3, Range_Default, False, 1, False, 3, 0, False,
       new String'("b8247ffa4c0c3f0bfbaaff832aa19af51e7adc696c240abdeca87c4526231eb6"), Matroska),
      (new String'("ffv1_yuv411p_custom_large_crc_slices4_19x13.mkv"), YUV411, 19, 13, 3, Range_Custom, True, 4,
       True, 1, 3, False,
       new String'("a28eb74f42ef61c4ba4156c63d33ec5698f2eba4cb4cf8c94c82c44807cc6698"), Matroska),
      (new String'("ffv1_v1_yuv411p_range_gop2_19x13.mkv"), YUV411, 19, 13, 3, Range_Default, False, 1, False, 2, 1,
       False,
       new String'("c5c0b61442b30c87e513cb0213862c68344a7e5676f992c4686eec90f8f720b1"), Matroska),
      (new String'("ffv1_v0_yuv411p_custom_19x13.mkv"), YUV411, 19, 13, 3, Range_Custom, False, 1, False, 1, 0, False,
       new String'("08f73bcc0f4ff10376218578160c561402d21af27f848f51a7103d5db1854f52"), Matroska),
      (new String'("ffv1_yuv420p10_range_gop3_26x10.mkv"), YUV420_10, 26, 10, 3, Range_Default, False, 1, False, 3,
       3, False,
       new String'("64f7e4dab202841bcdbc45cc0d890475f751e29508b7516658e44f4e1428b8f5"), Matroska),
      (new String'("ffv1_v1_yuv420p10_custom_large_26x10.mkv"), YUV420_10, 26, 10, 3, Range_Custom, True, 1, False,
       1, 1, False,
       new String'("91e17c7fb60f9a302a669891b0754b3bd8160b689b86653932ea96c4f26f9cb2"), Matroska),
      (new String'("ffv1_yuva420p_custom_crc_slices4_17x18.mkv"), YUVA420, 17, 18, 3, Range_Custom, False, 4, True,
       1, 3, False,
       new String'("398f7fe6df94ba0e24a1c4215f6bf397d2c8d571d27959bcd1b220a8bde4101e"), Matroska),
      (new String'("ffv1_v1_yuva420p_rice_gop2_17x18.mkv"), YUVA420, 17, 18, 3, Rice, False, 1, False, 2, 1, False,
       new String'("9f481fdcc2eccd7bba246e715d820a6c03591152de0673fd33380a47ea714c0d"), Matroska),
      (new String'("ffv1_v0_yuva420p_range_17x18.mkv"), YUVA420, 17, 18, 3, Range_Default, False, 1, False, 1, 0,
       False,
       new String'("f897d15ec2c4ca598270607c28dfedb6f4627ec35f01963771ca0c6ecbfcc5ce"), Matroska),
      (new String'("ffv1_yuv410p_range_22x14.mkv"), YUV410, 22, 14, 3, Range_Default, False, 1, False, 1, 3, False,
       new String'("96d9299f95177c401ebe5a0976b94500f4742baf1da9e170eecd18ea92c31aae"), Matroska),
      (new String'("ffv1_v1_yuv410p_custom_22x14.mkv"), YUV410, 22, 14, 3, Range_Custom, False, 1, False, 1, 1, False,
       new String'("2ddbaac81679c1885b916e6c58c0e51c14bb14fd12358fe3ce9a2ef3a3c58075"), Matroska),
      (new String'("ffv1_v0_yuv410p_custom_gop3_22x14.mkv"), YUV410, 22, 14, 3, Range_Custom, False, 1, False, 3, 0,
       False,
       new String'("88c7af46867fea169f67342ae8ce7d36a28541d5c746d5f0e0525f8bf9624461"), Matroska),
      (new String'("ffv1_yuv440p_rice_large_crc_slices4_gop3_19x13.mkv"), YUV440, 19, 13, 3, Rice, True, 4, True, 3,
       3, False,
       new String'("4e283ef756d152a0c7fcdc2272f20ccec0626ef4a33b1b87cb470895388c6e6f"), Matroska),
      (new String'("ffv1_v1_yuv440p_range_gop2_19x13.mkv"), YUV440, 19, 13, 3, Range_Default, False, 1, False, 2, 1,
       False,
       new String'("742a2d1762a4b7bb262cad1f69d81158599f78fee0773c6e59b39471c238a18a"), Matroska),
      (new String'("ffv1_v0_yuv440p_rice_19x13.mkv"), YUV440, 19, 13, 3, Rice, False, 1, False, 1, 0, False,
       new String'("75c38852752d5b330ec6df70124af714403856c2b30160b4bb686971caf403ef"), Matroska),
      (new String'("ffv1_yuv420p9_range_26x10.mkv"), YUV420_9, 26, 10, 3, Range_Default, False, 1, False, 1, 3, False,
       new String'("390478874f3e45e18a2d1d42f9fbedfc67e1e2b8858e1faf5cb5196333699063"), Matroska),
      (new String'("ffv1_v1_yuv420p9_custom_large_26x10.mkv"), YUV420_9, 26, 10, 3, Range_Custom, True, 1, False, 1,
       1, False,
       new String'("6d7acf9f3addfc3132a0780ef1bb6a9270ae14bae2a2d22da3d4c7a2e87fe0a4"), Matroska),
      (new String'("ffv1_yuv422p10_custom_crc_slices4_17x18.mkv"), YUV422_10, 17, 18, 3, Range_Custom, False, 4,
       True, 1, 3, False,
       new String'("c76fad1c4c554328729d579546f1ef68728467032ecb1ab5ba6356a2b096f972"), Matroska),
      (new String'("ffv1_v1_yuv422p10_range_gop2_17x18.mkv"), YUV422_10, 17, 18, 3, Range_Default, False, 1, False,
       2, 1, False,
       new String'("4fe39ca19dfe9bd1bd57c11267fe23a5db141f083c7ea24a60664c05787bd0d7"), Matroska),
      (new String'("ffv1_yuv440p10_range_gop3_22x14.mkv"), YUV440_10, 22, 14, 3, Range_Default, False, 1, False, 3,
       3, False,
       new String'("0da31cbf7fe479ae601599215af15588ab507b0f19bde69cb586b060ab35b92f"), Matroska),
      (new String'("ffv1_v1_yuv440p10_custom_22x14.mkv"), YUV440_10, 22, 14, 3, Range_Custom, False, 1, False, 1, 1,
       False,
       new String'("9cf7ac94330f48b5852632585667573d35001cb861f89262f5bb7d6c302753f8"), Matroska),
      (new String'("ffv1_yuv444p12_custom_large_crc_slices4_19x13.mkv"), YUV444_12, 19, 13, 3, Range_Custom, True, 4,
       True, 1, 3, False,
       new String'("fe1bb293d20418fa18be0961bcd92c662a918a27d1dd076d8a26f039e2b0c475"), Matroska),
      (new String'("ffv1_v1_yuv444p12_range_gop2_19x13.mkv"), YUV444_12, 19, 13, 3, Range_Default, False, 1, False,
       2, 1, False,
       new String'("80997b818c9aa19fd466f053300b37cf91a7dba36b8f6d3d3b3b1021ac6e7251"), Matroska),
      (new String'("ffv1_yuv422p14_range_26x10.mkv"), YUV422_14, 26, 10, 3, Range_Default, False, 1, False, 1, 3,
       False,
       new String'("5151d5897fedb3494c82c238f726492fa5e3f0e0e782bfd3f1050e8c41650803"), Matroska),
      (new String'("ffv1_v1_yuv422p14_custom_large_26x10.mkv"), YUV422_14, 26, 10, 3, Range_Custom, True, 1, False,
       1, 1, False,
       new String'("6234e41ebd902e5cc157667694fb2362d616effe889bcdc0c8d238378e8d374d"), Matroska),
      (new String'("ffv1_yuv420p16_custom_crc_slices4_gop3_17x18.mkv"), YUV420_16, 17, 18, 3, Range_Custom, False, 4,
       True, 3, 3, False,
       new String'("2ebc3caef78e6468a9bd96e09bf18b323c16b8cf7f29c1b325f83bac2405afc0"), Matroska),
      (new String'("ffv1_v1_yuv420p16_range_gop2_17x18.mkv"), YUV420_16, 17, 18, 3, Range_Default, False, 1, False,
       2, 1, False,
       new String'("2a8dafef7d64d4e2154ed832a908d774fe3496f53e4d0008144c08851d11a3a4"), Matroska),
      (new String'("ffv1_yuv444p16_range_22x14.mkv"), YUV444_16, 22, 14, 3, Range_Default, False, 1, False, 1, 3,
       False,
       new String'("7eebc95bd39f999a227bfacb67f9e666c5ad97873abd82f6f326ee78790a86b9"), Matroska),
      (new String'("ffv1_v1_yuv444p16_custom_22x14.mkv"), YUV444_16, 22, 14, 3, Range_Custom, False, 1, False, 1, 1,
       False,
       new String'("f618c2b4f1f5ebaf9aac3c4e1f027eabfd72542101d25c54de2a5f12d2f852e6"), Matroska),
      (new String'("ffv1_gray9_custom_large_crc_slices4_19x13.mkv"), Gray_9, 19, 13, 3, Range_Custom, True, 4, True,
       1, 3, False,
       new String'("09d6b974fca29dc794a667e4ae18886a1ceac3eb294bc70194403014bbf0d1b6"), Matroska),
      (new String'("ffv1_v1_gray9_range_gop2_19x13.mkv"), Gray_9, 19, 13, 3, Range_Default, False, 1, False, 2, 1,
       False,
       new String'("4e21f61b0b44706d961122ab036545e447db2ee62d1d1fcc83b7e97709964bab"), Matroska),
      (new String'("ffv1_gray12_range_gop3_26x10.mkv"), Gray_12, 26, 10, 3, Range_Default, False, 1, False, 3, 3,
       False,
       new String'("4f6f11863d00d565690ce1c67289d50c8b87ed38f0111437882f0710823c3159"), Matroska),
      (new String'("ffv1_v1_gray12_custom_large_26x10.mkv"), Gray_12, 26, 10, 3, Range_Custom, True, 1, False, 1, 1,
       False,
       new String'("10bc29384d18bab445768213174c4b359570acbbd67dfebd2eb044ba5f1e2408"), Matroska),
      (new String'("ffv1_gray14_custom_crc_slices4_17x18.mkv"), Gray_14, 17, 18, 3, Range_Custom, False, 4, True, 1,
       3, False,
       new String'("4f2b76e25b330118c267f25a7bbb07ee5f20170c374f77088fc537e62c4bff00"), Matroska),
      (new String'("ffv1_v1_gray14_range_gop2_17x18.mkv"), Gray_14, 17, 18, 3, Range_Default, False, 1, False, 2, 1,
       False,
       new String'("d9f24f367db2a52519d0cfa91d133bdf748f39e25ee25224cdfa909eb546f027"), Matroska),
      (new String'("ffv1_gray16_range_22x14.mkv"), Gray_16, 22, 14, 3, Range_Default, False, 1, False, 1, 3, False,
       new String'("55e8baf5d370697b479f9a4b9dab26c9607082146c4bbc58ef820e5657ce189b"), Matroska),
      (new String'("ffv1_v1_gray16_custom_22x14.mkv"), Gray_16, 22, 14, 3, Range_Custom, False, 1, False, 1, 1, False,
       new String'("138a5a6954c884ee48e7648b22ba3a4da4480da1c810f8f77a59ed5936d51a3a"), Matroska),
      (new String'("ffv1_ya8_rice_large_crc_slices4_gop3_19x13.mkv"), Gray_Alpha, 19, 13, 3, Rice, True, 4, True, 3,
       3, False,
       new String'("2c6e93baa9861dd394dd2830c54030a44cb030858d1c2ef14455b660ddd9061b"), Matroska),
      (new String'("ffv1_v1_ya8_range_gop2_19x13.mkv"), Gray_Alpha, 19, 13, 3, Range_Default, False, 1, False, 2, 1,
       False,
       new String'("0bcd09e50fa1c55da04f8738963284f0b2404d13136f8535466e485f7e21e33c"), Matroska),
      (new String'("ffv1_v0_ya8_rice_19x13.mkv"), Gray_Alpha, 19, 13, 3, Rice, False, 1, False, 1, 0, False,
       new String'("ae4d2b7cd0e3aaf68dfc6da5cd79f9fe220d27cbc466a43f312c50b7036a3d7a"), Matroska),
      (new String'("ffv1_yuva422p_range_26x10.mkv"), YUVA422, 26, 10, 3, Range_Default, False, 1, False, 1, 3, False,
       new String'("15f88a88fdea028074444c2f84bff4aaa2596ca49eb14454fec9ddb9710931ce"), Matroska),
      (new String'("ffv1_v1_yuva422p_rice_large_26x10.mkv"), YUVA422, 26, 10, 3, Rice, True, 1, False, 1, 1, False,
       new String'("d201b52b50d63897d21e4c065f57f37e0b611d8d60ba0e02e06319cd7c1702bd"), Matroska),
      (new String'("ffv1_v0_yuva422p_range_gop3_26x10.mkv"), YUVA422, 26, 10, 3, Range_Default, False, 1, False, 3,
       0, False,
       new String'("1b1702a71d3e84cddc3549b79c7658f0b73e558b19465ab51652f1ad70ec5b74"), Matroska),
      (new String'("ffv1_yuva444p_custom_crc_slices4_17x18.mkv"), YUVA444, 17, 18, 3, Range_Custom, False, 4, True,
       1, 3, False,
       new String'("144c4e7153c20b682b77feed7994ef59852cc8ab1885cbd89c785476ca38ae2d"), Matroska),
      (new String'("ffv1_v1_yuva444p_range_gop2_17x18.mkv"), YUVA444, 17, 18, 3, Range_Default, False, 1, False, 2,
       1, False,
       new String'("9bae4ae49038d304e6c4506cf1e9402239561c58a292bfe4bf366f3698d177c8"), Matroska),
      (new String'("ffv1_v0_yuva444p_custom_17x18.mkv"), YUVA444, 17, 18, 3, Range_Custom, False, 1, False, 1, 0,
       False,
       new String'("25f3fcdc06840a061bda2e2fbe6f9b66d849304f396892295691d41c106040aa"), Matroska),
      (new String'("ffv1_yuva420p9_range_gop3_22x14.mkv"), YUVA420_9, 22, 14, 3, Range_Default, False, 1, False, 3,
       3, False,
       new String'("df218b97f28ea11eb411df605ac0e76669f7cfab82c7d46b6853b599a267566e"), Matroska),
      (new String'("ffv1_v1_yuva420p9_custom_22x14.mkv"), YUVA420_9, 22, 14, 3, Range_Custom, False, 1, False, 1, 1,
       False,
       new String'("210606a3b675caa9a931fa9dde472928c71cfbae5aaa75f38994fa469daedaaf"), Matroska),
      (new String'("ffv1_yuva422p10_custom_large_crc_slices4_19x13.mkv"), YUVA422_10, 19, 13, 3, Range_Custom, True,
       4, True, 1, 3, False,
       new String'("45b0a3e4c443120160b9bfeac65a5f1ed60bfc844c2dcee545bb163d83976c18"), Matroska),
      (new String'("ffv1_v1_yuva422p10_range_gop2_19x13.mkv"), YUVA422_10, 19, 13, 3, Range_Default, False, 1, False,
       2, 1, False,
       new String'("80ff064a56c0686b21adbb9a768e3ad0233c28d1fa11e6a569b3b3c199b6d972"), Matroska),
      (new String'("ffv1_yuva444p12_range_26x10.mkv"), YUVA444_12, 26, 10, 3, Range_Default, False, 1, False, 1, 3,
       False,
       new String'("be886a2c69a6f9ee5d7131dec2cf9fe5473bd506c8326ec06838fc8f76d6365c"), Matroska),
      (new String'("ffv1_v1_yuva444p12_custom_large_26x10.mkv"), YUVA444_12, 26, 10, 3, Range_Custom, True, 1, False,
       1, 1, False,
       new String'("7ee5ec07ca585a9ae5ca8a6dc9035e30f9c2b1ef1fac0b389623fb738da3a8f0"), Matroska),
      (new String'("ffv1_yuva420p16_custom_crc_slices4_gop3_17x18.mkv"), YUVA420_16, 17, 18, 3, Range_Custom, False,
       4, True, 3, 3, False,
       new String'("c7f184e4928fedbfe0534417c97e7211332f5c05cff55bc6a4e30159095f73be"), Matroska),
      (new String'("ffv1_v1_yuva420p16_range_gop2_17x18.mkv"), YUVA420_16, 17, 18, 3, Range_Default, False, 1, False,
       2, 1, False,
       new String'("40a83551575f87f1b2d9994b5f513a5a67332bcfbdff13c301eb9d8f808a3908"), Matroska),
      (new String'("ffv1_gbrp9_range_22x14.mkv"), RGB_9, 22, 14, 3, Range_Default, False, 1, False, 1, 3, False,
       new String'("8c6f730e48b017d2a908fc1a4da41be470838ae7d629b142dcde749db0be9432"), Matroska),
      (new String'("ffv1_v1_gbrp9_custom_22x14.mkv"), RGB_9, 22, 14, 3, Range_Custom, False, 1, False, 1, 1, False,
       new String'("ec164f27191f82718f654b18b69ed2563418c70360da336562dbbfc09c560ec3"), Matroska),
      (new String'("ffv1_gbrp10_custom_large_crc_slices4_19x13.mkv"), RGB_10, 19, 13, 3, Range_Custom, True, 4, True,
       1, 3, False,
       new String'("322d8afaed8edf78a1099f52c9785bb2e77659709296c64564ccdd6d29bbc918"), Matroska),
      (new String'("ffv1_v1_gbrp10_range_gop2_19x13.mkv"), RGB_10, 19, 13, 3, Range_Default, False, 1, False, 2, 1,
       False,
       new String'("cc44ed8999a4a31068e9b4d5e61a3b7ace819bbd07fa43691b8b79c3edc986f0"), Matroska),
      (new String'("ffv1_gbrp12_range_gop3_26x10.mkv"), RGB_12, 26, 10, 3, Range_Default, False, 1, False, 3, 3,
       False,
       new String'("1934c3b25ac124159f7b90ef9f166986b49c570d30a3e63ed53c264c8e9a89ae"), Matroska),
      (new String'("ffv1_v1_gbrp12_custom_large_26x10.mkv"), RGB_12, 26, 10, 3, Range_Custom, True, 1, False, 1, 1,
       False,
       new String'("c5c78f1cd7b19e64ceecf4fbd011abff86fa97e7e867ae277008c8efc5f51562"), Matroska),
      (new String'("ffv1_gbrp14_custom_crc_slices4_17x18.mkv"), RGB_14, 17, 18, 3, Range_Custom, False, 4, True, 1,
       3, False,
       new String'("1fbaab6591edc138029c819aed83bb19f3d9fa4ade2ce3b4b599369671815246"), Matroska),
      (new String'("ffv1_v1_gbrp14_range_gop2_17x18.mkv"), RGB_14, 17, 18, 3, Range_Default, False, 1, False, 2, 1,
       False,
       new String'("7ee731bb362146967510a4d7f9f27e5639f0ec3ecea1c49caf90c956a81f5288"), Matroska),
      (new String'("ffv1_gbrp16_range_22x14.mkv"), RGB_16, 22, 14, 3, Range_Default, False, 1, False, 1, 3, False,
       new String'("f36db09ffc119affa754e26b0ea6c06f25d03f1454f17bb33b417393c4040855"), Matroska),
      (new String'("ffv1_v1_gbrp16_custom_22x14.mkv"), RGB_16, 22, 14, 3, Range_Custom, False, 1, False, 1, 1, False,
       new String'("7be0ae91d184e58a3d2268c2787a9c9c920aeb3e4d410a9d28ec24963692c571"), Matroska),
      (new String'("ffv1_bgra_rice_large_crc_slices4_gop3_19x13.mkv"), RGBA, 19, 13, 3, Rice, True, 4, True, 3, 3,
       False,
       new String'("9a8a161d9f0dbc8faa1115810df48fb32d495be35afa6467b58238e3efe22a47"), Matroska),
      (new String'("ffv1_v1_bgra_range_gop2_19x13.mkv"), RGBA, 19, 13, 3, Range_Default, False, 1, False, 2, 1, False,
       new String'("4ce2bd1cf92959ecd2485639a0d69e0209457a2b42a4e19efcba21b597b02dd2"), Matroska),
      (new String'("ffv1_v0_bgra_rice_19x13.mkv"), RGBA, 19, 13, 3, Rice, False, 1, False, 1, 0, False,
       new String'("5ff3540e1ff1e78596c5bdc3950036cdd65edeebe6fea97091ddfc852db8ba11"), Matroska),
      (new String'("ffv1_gbrap10_range_26x10.mkv"), RGBA_10, 26, 10, 3, Range_Default, False, 1, False, 1, 3, False,
       new String'("f51d491ccce3a399c841eafa00dc11da6393c84d000e6263d685bb1bb0c6a189"), Matroska),
      (new String'("ffv1_v1_gbrap10_custom_large_26x10.mkv"), RGBA_10, 26, 10, 3, Range_Custom, True, 1, False, 1, 1,
       False,
       new String'("aa41346376299ab5d883715653db473f83b59111319c7673c9ffd5db47186727"), Matroska),
      (new String'("ffv1_gbrap12_custom_crc_slices4_17x18.mkv"), RGBA_12, 17, 18, 3, Range_Custom, False, 4, True, 1,
       3, False,
       new String'("9bcf7685f6e6a69fe4146afa7306ade8308c2ac5818c66b1ed58061b779e06be"), Matroska),
      (new String'("ffv1_v1_gbrap12_range_gop2_17x18.mkv"), RGBA_12, 17, 18, 3, Range_Default, False, 1, False, 2, 1,
       False,
       new String'("0da8d5e190d5f0e0a190f5b2ac33f39d9189cad6d4cb073195ed23e82c197f39"), Matroska),
      (new String'("ffv1_gbrap14_range_gop3_22x14.mkv"), RGBA_14, 22, 14, 3, Range_Default, False, 1, False, 3, 3,
       False,
       new String'("3027cb018eb7bebb0a7d931d28a75c11992a70ee63f8d21edb4731a4d5460e9d"), Matroska),
      (new String'("ffv1_v1_gbrap14_custom_22x14.mkv"), RGBA_14, 22, 14, 3, Range_Custom, False, 1, False, 1, 1,
       False,
       new String'("1e5f2f35e4e3dcb75ae276a3bd7834197c3a038042168154cb7929cdd8fb0757"), Matroska),
      (new String'("ffv1_gbrap16_custom_large_crc_slices4_19x13.mkv"), RGBA_16, 19, 13, 3, Range_Custom, True, 4,
       True, 1, 3, False,
       new String'("0cd7e313ea30b6105de9c53dc38740b6f77bd23ed4c03e5c7d1ff3aa9a88cbf1"), Matroska),
      (new String'("ffv1_v1_gbrap16_range_gop2_19x13.mkv"), RGBA_16, 19, 13, 3, Range_Default, False, 1, False, 2, 1,
       False,
       new String'("32902d2d002786d4aefc4871918660870321c91b933fc82d3b9181080a760796"), Matroska),
      (new String'("ffv1_yuv422p10_custom_crc_slices4_gop3_24x18.avi"), YUV422_10, 24, 18, 6, Range_Custom, False, 4,
       True, 3, 3, False,
       new String'("243934d70c81112b6c00a22d0af13ec038b13b9838c48fe822957c2355079444"), AVI),
      (new String'("ffv1_v1_yuv420p_rice_gop3_24x18.avi"), YUV420, 24, 18, 6, Rice, False, 1, False, 3, 1, False,
       new String'("5a9a67e2eff137e3d5bd758d6b0baf5d24c6c30cab3c05e019f9ac0c600ee5d3"), AVI),
      (new String'("ffv1_yuv422p10_custom_crc_slices4_gop3_24x18.mov"), YUV422_10, 24, 18, 6, Range_Custom, False, 4,
       True, 3, 3, False,
       new String'("949da1ce9868997c216ed00e6b0bc4cc519e4438aebe345db6e49d880f59b711"), QuickTime),
      (new String'("ffv1_v1_yuv420p_rice_gop3_24x18.mov"), YUV420, 24, 18, 6, Rice, False, 1, False, 3, 1, False,
       new String'("502d63b449ec853e79f71a031b768b0db30981586b0bbdf8a08136b94eef0511"), QuickTime),
      (new String'("ffv1_yuv422p10_custom_crc_slices4_gop3_24x18.mp4"), YUV422_10, 24, 18, 6, Range_Custom, False, 4,
       True, 3, 3, False,
       new String'("234ba046f30e4df286ad4bf1e514d8b895355c79c9be18aeca824ded6d8e0da9"), MP4),
      (new String'("ffv1_v1_yuv420p_rice_gop3_24x18.mp4"), YUV420, 24, 18, 6, Rice, False, 1, False, 3, 1, False,
       new String'("60863dcad2b69d42f195c86d0c18d3fda709b0475b01432fd8d191ec697c3c7f"), MP4)];

   function Cases return Case_List is (All_Cases);

   function Shape_Of (Kind : Layout) return Shape is
     (case Kind is
         when YUV420 => (YCbCr, 8, 1, 1, False),
         when YUV422 => (YCbCr, 8, 1, 0, False),
         when YUV444 => (YCbCr, 8, 0, 0, False),
         when Gray => (Luma_Only, 8, 0, 0, False),
         when RGB => (RCT, 8, 0, 0, False),
         when YUV411 => (YCbCr, 8, 2, 0, False),
         when YUV420_10 => (YCbCr, 10, 1, 1, False),
         when YUVA420 => (YCbCr, 8, 1, 1, True),
         when YUV410 => (YCbCr, 8, 2, 2, False),
         when YUV440 => (YCbCr, 8, 0, 1, False),
         when YUV420_9 => (YCbCr, 9, 1, 1, False),
         when YUV422_10 => (YCbCr, 10, 1, 0, False),
         when YUV440_10 => (YCbCr, 10, 0, 1, False),
         when YUV444_12 => (YCbCr, 12, 0, 0, False),
         when YUV422_14 => (YCbCr, 14, 1, 0, False),
         when YUV420_16 => (YCbCr, 16, 1, 1, False),
         when YUV444_16 => (YCbCr, 16, 0, 0, False),
         when Gray_9 => (Luma_Only, 9, 0, 0, False),
         when Gray_12 => (Luma_Only, 12, 0, 0, False),
         when Gray_14 => (Luma_Only, 14, 0, 0, False),
         when Gray_16 => (Luma_Only, 16, 0, 0, False),
         when Gray_Alpha => (Luma_Only, 8, 0, 0, True),
         when YUVA422 => (YCbCr, 8, 1, 0, True),
         when YUVA444 => (YCbCr, 8, 0, 0, True),
         when YUVA420_9 => (YCbCr, 9, 1, 1, True),
         when YUVA422_10 => (YCbCr, 10, 1, 0, True),
         when YUVA444_12 => (YCbCr, 12, 0, 0, True),
         when YUVA420_16 => (YCbCr, 16, 1, 1, True),
         when RGB_9 => (RCT, 9, 0, 0, False),
         when RGB_10 => (RCT, 10, 0, 0, False),
         when RGB_12 => (RCT, 12, 0, 0, False),
         when RGB_14 => (RCT, 14, 0, 0, False),
         when RGB_16 => (RCT, 16, 0, 0, False),
         when RGBA => (RCT, 8, 0, 0, True),
         when RGBA_10 => (RCT, 10, 0, 0, True),
         when RGBA_12 => (RCT, 12, 0, 0, True),
         when RGBA_14 => (RCT, 14, 0, 0, True),
         when RGBA_16 => (RCT, 16, 0, 0, True));

   function Plane_Count (Kind : Shape) return Positive is
     ((if Kind.Model = Luma_Only then 1 else 3) + (if Kind.Alpha then 1 else 0));

   function Is_Chroma (Kind : Shape; Plane : Positive) return Boolean is (Kind.Model = YCbCr and then Plane in 2 .. 3);

   function Divided (Size : Positive; Shift : Natural) return Positive is ((Size + 2 ** Shift - 1) / 2 ** Shift);

   function Plane_Width (Kind : Shape; Plane : Positive; Width : Positive) return Positive is
     (if Is_Chroma (Kind, Plane) then Divided (Width, Kind.Log2_H) else Width);

   function Plane_Height (Kind : Shape; Plane : Positive; Height : Positive) return Positive is
     (if Is_Chroma (Kind, Plane) then Divided (Height, Kind.Log2_V) else Height);

   function Pixel (Kind : Shape; Plane : Positive; X, Y : Natural; Frame : Natural) return Natural is
      Hash  : constant Unsigned_32 :=
        (Unsigned_32 (X) * 7_919 + Unsigned_32 (Y) * 104_729 + Unsigned_32 (Frame) * 1_000_003
         + Unsigned_32 (Plane) * 65_537) * 2_654_435_761;
      Value : Natural;
   begin
      if (X / 8 + Y / 4 + Frame) mod 3 = 0 then
         --  Flat blocks: long runs of equal samples.
         Value := (40 + 60 * Plane + 10 * Frame) mod 256;
      elsif ((X + Y) / 5) mod 2 = 0 then
         --  Smooth gradients: small residuals.
         Value := (X * 9 + Y * 5 + Frame * 3 + Plane * 50) mod 256;
      else
         --  Noise: large residuals and escape codes.
         Value := Natural (Shift_Right (Hash, 24));
      end if;
      return Value * 2 ** (Kind.Bits - 8) + Natural (Shift_Right (Hash, 8) and (2 ** (Kind.Bits - 8) - 1));
   end Pixel;

   function Raw_Frames (Item : Case_Info) return Byte_Array is
      B    : Builder;
      Kind : constant Shape := Shape_Of (Item.Kind);

      procedure Put (Plane, X, Y, Frame : Natural) is
         Value : constant Natural := Pixel (Kind, Plane, X, Y, Frame);
      begin
         if Kind.Bits > 8 then
            U16_LE (B, Value);
         else
            U8 (B, Value);
         end if;
      end Put;
   begin
      for F in 0 .. Item.Frames - 1 loop
         if Item.Kind in RGB | RGBA | Gray_Alpha then
            --  bgr0 and bgra: B, G, R and a zero byte or alpha per pixel; planes 1 to 3 are G, B, R. ya8: Y and alpha.
            for Y in 0 .. Item.Height - 1 loop
               for X in 0 .. Item.Width - 1 loop
                  if Item.Kind /= Gray_Alpha then
                     Put (2, X, Y, F);
                  end if;
                  Put (1, X, Y, F);
                  if Item.Kind /= Gray_Alpha then
                     Put (3, X, Y, F);
                  end if;
                  if Kind.Alpha then
                     Put (Plane_Count (Kind), X, Y, F);
                  else
                     U8 (B, 0);
                  end if;
               end loop;
            end loop;
         else
            for P in 1 .. Plane_Count (Kind) loop
               for Y in 0 .. Plane_Height (Kind, P, Item.Height) - 1 loop
                  for X in 0 .. Plane_Width (Kind, P, Item.Width) - 1 loop
                     Put (P, X, Y, F);
                  end loop;
               end loop;
            end loop;
         end if;
      end loop;
      return To_Array (B);
   end Raw_Frames;

   function Image (N : Natural) return String is
      S : constant String := N'Image;
   begin
      return S (S'First + 1 .. S'Last);
   end Image;

   function Manifest_Row (Item : Case_Info; Size : Natural) return String is
     ("| " & Item.Name.all & " | " & Image (Size) & " | " & Item.Digest.all & " | FFV1 version " & Image (Item.Level)
      & ", " & Pixel_Format_Name (Item.Kind) & ", "
      & (case Item.Entropy is
            when Rice => "Golomb-Rice", when Range_Default => "range coder", when Range_Custom => "custom table")
      & (if Item.Large_Context then ", large contexts" else "") & ", " & Image (Item.Slices) & " slice"
      & (if Item.Slices > 1 then "s" else "") & (if Item.Slice_CRC then " with CRCs" else "")
      & (if Item.GOP > 1 then ", key every" & Item.GOP'Image else "") & (if Item.Two_Pass then ", two-pass" else "")
      & ", " & Image (Item.Frames) & " frames"
      & (case Item.Inside is
            when Matroska => "", when AVI => ", AVI", when QuickTime => ", QuickTime", when MP4 => ", MP4")
      & " | MIT (videolib_fixtures frames; encoded offline by FFmpeg 6.1.1) |");

   function Pixel_Format_Name (Kind : Layout) return String is
     (case Kind is
         when YUV420 => "yuv420p",
         when YUV422 => "yuv422p",
         when YUV444 => "yuv444p",
         when Gray => "gray",
         when RGB => "bgr0",
         when YUV411 => "yuv411p",
         when YUV420_10 => "yuv420p10le",
         when YUVA420 => "yuva420p",
         when YUV410 => "yuv410p",
         when YUV440 => "yuv440p",
         when YUV420_9 => "yuv420p9le",
         when YUV422_10 => "yuv422p10le",
         when YUV440_10 => "yuv440p10le",
         when YUV444_12 => "yuv444p12le",
         when YUV422_14 => "yuv422p14le",
         when YUV420_16 => "yuv420p16le",
         when YUV444_16 => "yuv444p16le",
         when Gray_9 => "gray9le",
         when Gray_12 => "gray12le",
         when Gray_14 => "gray14le",
         when Gray_16 => "gray16le",
         when Gray_Alpha => "ya8",
         when YUVA422 => "yuva422p",
         when YUVA444 => "yuva444p",
         when YUVA420_9 => "yuva420p9le",
         when YUVA422_10 => "yuva422p10le",
         when YUVA444_12 => "yuva444p12le",
         when YUVA420_16 => "yuva420p16le",
         when RGB_9 => "gbrp9le",
         when RGB_10 => "gbrp10le",
         when RGB_12 => "gbrp12le",
         when RGB_14 => "gbrp14le",
         when RGB_16 => "gbrp16le",
         when RGBA => "bgra",
         when RGBA_10 => "gbrap10le",
         when RGBA_12 => "gbrap12le",
         when RGBA_14 => "gbrap14le",
         when RGBA_16 => "gbrap16le");

   ----------------------------------------------------------------------------------------------------------
   --  A range encoder: the inverse of the decoder of RFC 9043 section 3.8.1.

   type Transition is array (0 .. 255) of Natural;

   --  RFC 9043 section 3.8.1.5.
   Default_Transition : constant Transition := [
        0,   0,   0,   0,   0,   0,   0,   0,  20,  21,  22,  23,  24,  25,  26,  27,
       28,  29,  30,  31,  32,  33,  34,  35,  36,  37,  37,  38,  39,  40,  41,  42,
       43,  44,  45,  46,  47,  48,  49,  50,  51,  52,  53,  54,  55,  56,  56,  57,
       58,  59,  60,  61,  62,  63,  64,  65,  66,  67,  68,  69,  70,  71,  72,  73,
       74,  75,  75,  76,  77,  78,  79,  80,  81,  82,  83,  84,  85,  86,  87,  88,
       89,  90,  91,  92,  93,  94,  94,  95,  96,  97,  98,  99, 100, 101, 102, 103,
      104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 114, 115, 116, 117, 118,
      119, 120, 121, 122, 123, 124, 125, 126, 127, 128, 129, 130, 131, 132, 133, 133,
      134, 135, 136, 137, 138, 139, 140, 141, 142, 143, 144, 145, 146, 147, 148, 149,
      150, 151, 152, 152, 153, 154, 155, 156, 157, 158, 159, 160, 161, 162, 163, 164,
      165, 166, 167, 168, 169, 170, 171, 171, 172, 173, 174, 175, 176, 177, 178, 179,
      180, 181, 182, 183, 184, 185, 186, 187, 188, 189, 190, 190, 191, 192, 194, 194,
      195, 196, 197, 198, 199, 200, 201, 202, 202, 204, 205, 206, 207, 208, 209, 209,
      210, 211, 212, 213, 215, 215, 216, 217, 218, 219, 220, 220, 222, 223, 224, 225,
      226, 227, 227, 229, 229, 230, 231, 232, 234, 234, 235, 236, 237, 238, 239, 240,
      241, 242, 243, 244, 245, 246, 247, 248, 248,   0,   0,   0,   0,   0,   0,   0];

   type State_Array is array (Natural range <>) of Natural;

   Max_Record : constant := 65_536;

   type Encoder is record
      Data  : Byte_Array (1 .. Max_Record) := [others => 0];
      Count : Natural := 0;
      Low   : Natural := 0;
      Span  : Natural := 16#FF00#;
      One   : Transition := Default_Transition;
      Zero  : Transition := [others => 0];
   end record;

   procedure Set_Transitions (E : in out Encoder; One : Transition) is
   begin
      E.One := One;
      E.Zero := [others => 0];
      for I in 1 .. 255 loop
         E.Zero (I) := (256 - One (256 - I)) mod 256;
      end loop;
   end Set_Transitions;

   procedure Put_Rac (E : in out Encoder; State : in out Natural; Bit : Boolean) is
      Off : constant Natural := E.Span * State / 256;
   begin
      if Bit then
         E.Low := E.Low + (E.Span - Off);
         E.Span := Off;
         State := E.One (State);
      else
         E.Span := E.Span - Off;
         State := E.Zero (State);
      end if;
      if E.Low >= 16#1_0000# then
         --  The carry runs into the bytes already written.
         E.Low := E.Low - 16#1_0000#;
         declare
            I : Natural := E.Count;
         begin
            loop
               if E.Data (Ada.Streams.Stream_Element_Offset (I)) = 255 then
                  E.Data (Ada.Streams.Stream_Element_Offset (I)) := 0;
                  I := I - 1;
               else
                  E.Data (Ada.Streams.Stream_Element_Offset (I)) := E.Data (Ada.Streams.Stream_Element_Offset (I)) + 1;
                  exit;
               end if;
            end loop;
         end;
      end if;
      while E.Span < 256 loop
         E.Span := E.Span * 256;
         E.Count := E.Count + 1;
         E.Data (Ada.Streams.Stream_Element_Offset (E.Count)) := Ada.Streams.Stream_Element (E.Low / 256);
         E.Low := (E.Low mod 256) * 256;
      end loop;
   end Put_Rac;

   --  The inverse of Figure 21.
   procedure Put_Symbol (E : in out Encoder; States : in out State_Array; Value : Integer; Signed : Boolean) is
      A   : constant Natural := abs Value;
      Exp : Natural := 0;
   begin
      Put_Rac (E, States (States'First), Value = 0);
      if Value = 0 then
         return;
      end if;
      while 2 ** (Exp + 1) <= A loop
         Exp := Exp + 1;
      end loop;
      for I in 0 .. Exp - 1 loop
         Put_Rac (E, States (States'First + 1 + Natural'Min (I, 9)), True);
      end loop;
      Put_Rac (E, States (States'First + 1 + Natural'Min (Exp, 9)), False);
      for I in reverse 0 .. Exp - 1 loop
         Put_Rac (E, States (States'First + 22 + Natural'Min (I, 9)), (A / 2 ** I) mod 2 = 1);
      end loop;
      if Signed then
         Put_Rac (E, States (States'First + 11 + Natural'Min (Exp, 10)), Value < 0);
      end if;
   end Put_Symbol;

   --  The value of the coded number, so that a decoder reading zeros beyond it finds every symbol.
   procedure Finish (E : in out Encoder) is
   begin
      E.Count := E.Count + 1;
      E.Data (Ada.Streams.Stream_Element_Offset (E.Count)) := Ada.Streams.Stream_Element (E.Low / 256);
      E.Count := E.Count + 1;
      E.Data (Ada.Streams.Stream_Element_Offset (E.Count)) := Ada.Streams.Stream_Element (E.Low mod 256);
   end Finish;

   --  MSB-first CRC-32 with polynomial 16#04C1_1DB7# and initial value 0 (RFC 9043 section 4.9.3).
   function CRC (Data : Byte_Array) return Unsigned_32 is
      R : Unsigned_32 := 0;
   begin
      for B of Data loop
         R := R xor Shift_Left (Unsigned_32 (B), 24);
         for Bit in 1 .. 8 loop
            R := (if (R and 16#8000_0000#) /= 0 then Shift_Left (R, 1) xor 16#04C1_1DB7# else Shift_Left (R, 1));
         end loop;
      end loop;
      return R;
   end CRC;

   --  Parameters (section 4.2).
   procedure Put_Parameters (E : in out Encoder; Item : Parameters) is
      States : State_Array (0 .. 31) := [others => 128];

      procedure U (Value : Natural) is
      begin
         Put_Symbol (E, States, Value, False);
      end U;

      procedure B (Value : Boolean) is
      begin
         Put_Rac (E, States (0), Value);
      end B;

      --  One QuantizationTable as runs of len - 1 (section 4.1), with its own states.
      procedure Table (Runs : State_Array) is
         Table_States : State_Array (0 .. 31) := [others => 128];
      begin
         for R of Runs loop
            Put_Symbol (E, Table_States, R - 1, False);
         end loop;
      end Table;

      Custom : Transition := Default_Transition;
   begin
      U (Item.Version);
      if Item.Version >= 3 then
         U (Item.Micro_Version);
      end if;
      U (Item.Coder_Type);
      if Item.Coder_Type = 2 then
         for I in 1 .. 255 loop
            if Default_Transition (I) < 200 then
               Custom (I) := Default_Transition (I) + 1;
            end if;
            Put_Symbol (E, States, Custom (I) - Default_Transition (I), True);
         end loop;
      end if;
      U (Item.Colorspace);
      if Item.Version >= 1 then
         U (Item.Bits);
      end if;
      B (Item.Chroma_Planes);
      U (Item.Log2_H);
      U (Item.Log2_V);
      B (Item.Extra_Plane);
      if Item.Version >= 2 then
         U (Item.Num_H - 1);
         U (Item.Num_V - 1);
         U (Item.Set_Count);
      end if;
      for I in 1 .. Item.Set_Count loop
         if Item.Overlong_Run then
            Table ([100, 100]);
         elsif Item.Many_Contexts then
            Table ([1 .. 128 => 1]);
         else
            Table ([1, 1, 1, 1, 1, 123]);
         end if;
         if Item.Many_Contexts then
            Table ([1 .. 128 => 1]);
         else
            Table ([1, 1, 126]);
         end if;
         if Item.Many_Contexts then
            --  255 x 255 x 255 / 2 contexts.
            Table ([1 .. 128 => 1]);
         else
            Table ([1 => 128]);
         end if;
         for J in 4 .. 5 loop
            Table ([1 => 128]);
         end loop;
      end loop;
      if Item.Version < 2 then
         return;
      end if;
      for I in 1 .. Item.Set_Count loop
         B (False);
      end loop;
      U (Item.EC);
      U (Item.Intra);
   end Put_Parameters;

   function Configuration_Record (Item : Parameters) return Byte_Array is
      E : Encoder;
   begin
      Set_Transitions (E, Default_Transition);
      Put_Parameters (E, Item);
      Finish (E);
      declare
         Body_Bytes : constant Byte_Array := E.Data (1 .. Ada.Streams.Stream_Element_Offset (E.Count));
         Check      : constant Unsigned_32 := CRC (Body_Bytes) xor (if Item.Bad_CRC then 1 else 0);
      begin
         return Body_Bytes & [Ada.Streams.Stream_Element (Shift_Right (Check, 24)),
                              Ada.Streams.Stream_Element (Shift_Right (Check, 16) and 255),
                              Ada.Streams.Stream_Element (Shift_Right (Check, 8) and 255),
                              Ada.Streams.Stream_Element (Check and 255)];
      end;
   end Configuration_Record;

   ----------------------------------------------------------------------------------------------------------
   --  Frames.

   --  The levels of the tables Put_Parameters writes, for a difference taken modulo 256.
   function Level (Difference : Integer; Highest : Natural) return Integer is
      D : constant Natural := Difference mod 256;
   begin
      return (if D < 128 then Natural'Min (D, Highest) else -Natural'Min (256 - D, Highest));
   end Level;

   function Median (A, B, C : Integer) return Integer is
     (Integer'Max (Integer'Min (A, B), Integer'Min (Integer'Max (A, B), C)));

   function Encoded_Frame
     (Kind : Shape; Width, Height : Positive; Frame : Natural; Version : Natural) return Byte_Array
   is
      Contexts : constant := 28;
      Item     : constant Parameters := (Parameters_Of (Kind) with delta Version => Version);
      --  Bits of a coded sample.
      Bits     : constant Positive := (if Kind.Model = RCT then Kind.Bits + 1 else Kind.Bits);
      E        : Encoder;

      type State_List is array (0 .. 2, 0 .. Contexts - 1) of State_Array (0 .. 31);
      States : State_List := [others => [others => [others => 128]]];
      Key    : Natural := 128;
      Header : State_Array (0 .. 31) := [others => 128];

      --  The sample of coded plane P (0 Y, 1 Cb, 2 Cr, 3 alpha) with the border of section 3.1.
      function Coded (P : Natural; X, Y : Integer) return Integer is
         Plane : constant Positive := (if P = 3 then Plane_Count (Kind) else P + 1);
         W     : constant Positive := Plane_Width (Kind, Plane, Width);
      begin
         if Y < 0 or else X = -2 then
            return 0;
         elsif X = -1 then
            return Coded (P, 0, Y - 1);
         elsif X >= W then
            return Coded (P, W - 1, Y);
         elsif Kind.Model /= RCT or else P = 3 then
            return Pixel (Kind, Plane, X, Y, Frame);
         end if;
         declare
            --  Section 3.7.2.1: with 9 to 15 bits and no alpha green and blue change places.
            Changed : constant Boolean := Kind.Bits in 9 .. 15 and then not Kind.Alpha;
            G       : constant Integer := Pixel (Kind, (if Changed then 2 else 1), X, Y, Frame);
            B       : constant Integer := Pixel (Kind, (if Changed then 1 else 2), X, Y, Frame);
            R       : constant Integer := Pixel (Kind, 3, X, Y, Frame);
            Sum     : constant Integer := (B - G) + (R - G);
         begin
            return (case P is
                       when 0 => G + (Sum - Sum mod 4) / 4,
                       when 1 => B - G + 2 ** Kind.Bits,
                       when others => R - G + 2 ** Kind.Bits);
         end;
      end Coded;

      procedure Put_Line (P : Natural; Y : Natural) is
         Table : constant Natural := (case P is when 0 => 0, when 1 | 2 => 1, when others => 2);
         Turns : constant Boolean := Kind.Bits = 16 and then Kind.Model /= RCT;
         function Signed (V : Integer) return Integer is (if Turns and then V >= 32_768 then V - 65_536 else V);
         Plane : constant Positive := (if P = 3 then Plane_Count (Kind) else P + 1);
      begin
         for X in 0 .. Plane_Width (Kind, Plane, Width) - 1 loop
            declare
               L       : constant Integer := Coded (P, X - 1, Y);
               T       : constant Integer := Coded (P, X, Y - 1);
               TL      : constant Integer := Coded (P, X - 1, Y - 1);
               Context : constant Integer := Level (L - TL, 5) + 11 * Level (TL - T, 2);
               Diff    : Integer :=
                 Coded (P, X, Y) - Median (Signed (L), Signed (T), Signed (L) + Signed (T) - Signed (TL));
            begin
               if Context < 0 then
                  Diff := -Diff;
               end if;
               Diff := (Diff + 2 ** (Bits - 1)) mod 2 ** Bits - 2 ** (Bits - 1);
               Put_Symbol (E, States (Table, abs Context), Diff, True);
            end;
         end loop;
      end Put_Line;

      --  The planes in coded order.
      Planes : constant State_Array :=
        (case Kind.Model is
            when Luma_Only => (if Kind.Alpha then [0, 3] else [0 => 0]),
            when others => (if Kind.Alpha then [0, 1, 2, 3] else [0, 1, 2]));
   begin
      Set_Transitions (E, Default_Transition);
      Put_Rac (E, Key, True);
      if Version < 3 then
         Put_Parameters (E, Item);
      else
         --  The slice's place and size, its table sets, and an unknown picture structure and aspect.
         for I in 1 .. 4 + (if Kind.Alpha then 3 else 2) + 3 loop
            Put_Symbol (E, Header, 0, False);
         end loop;
      end if;
      if Kind.Model = RCT then
         for Y in 0 .. Height - 1 loop
            for P of Planes loop
               Put_Line (P, Y);
            end loop;
         end loop;
      else
         for P of Planes loop
            for Y in 0 .. Plane_Height (Kind, (if P = 3 then Plane_Count (Kind) else P + 1), Height) - 1 loop
               Put_Line (P, Y);
            end loop;
         end loop;
      end if;
      Finish (E);
      declare
         Slice : constant Byte_Array := E.Data (1 .. Ada.Streams.Stream_Element_Offset (E.Count));
      begin
         if Version < 3 then
            return Slice;
         end if;
         declare
            Whole : constant Byte_Array :=
              Slice & [Ada.Streams.Stream_Element (E.Count / 65_536),
                       Ada.Streams.Stream_Element (E.Count / 256 mod 256),
                       Ada.Streams.Stream_Element (E.Count mod 256), 0];
            Check : constant Unsigned_32 := CRC (Whole);
         begin
            return Whole & [Ada.Streams.Stream_Element (Shift_Right (Check, 24)),
                            Ada.Streams.Stream_Element (Shift_Right (Check, 16) and 255),
                            Ada.Streams.Stream_Element (Shift_Right (Check, 8) and 255),
                            Ada.Streams.Stream_Element (Check and 255)];
         end;
      end;
   end Encoded_Frame;

end Videolib_Fixtures.FFV1;
