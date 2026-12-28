with Ada.Strings.Fixed;

package body Videolib_Fixtures.Audio_Interop is

   use type Ada.Streams.Stream_Element_Offset;

   --  Allocated once, for the case table below.
   function S (Value : String) return Text is (new String'(Value));

   None : constant Text := S ("");

   Table : constant Case_List :=
     [(S ("webm_vp8_opus_stereo.webm"), WebM_File, Opus_Codec, 48_000, 2, S ("A_OPUS"), Decoder_Output,
       S ("4f000c1d780ef0984565b73c8eea76a77cc29a1efc920a25bce5c6156b5acec5"),
       S ("8d447da3ed91db0bbba5c8ec8979bbcb0bfce58ac4fddf0c6f6501f5ee747ad5"), 0),
      (S ("webm_vp8_vorbis_stereo.webm"), WebM_File, Vorbis_Codec, 44_100, 2, S ("A_VORBIS"), Decoder_Output,
       S ("197b20957048731667ed6e42a256f90aabb5aee4b69b9c355c5881d8679962e6"),
       S ("938ef6edaccabc097c6513c272efd06d7cdee8ec0802facf5d63049c18e80504"), 3_000),
      (S ("mkv_raw_opus_51.mkv"), Matroska_File, Opus_Codec, 48_000, 6, S ("A_OPUS"), Decoder_Output,
       S ("f598539e7d1f89603eca7b008312e27a51ee63ea2251f157f39ccc1914872063"),
       S ("008ba5552bbcb61baede429a7b6163065f6ccd92df483fb3293d1eda80c2299d"), 0),
      (S ("mkv_raw_flac_stereo.mkv"), Matroska_File, FLAC_Codec, 44_100, 2, S ("A_FLAC"), Exact,
       S ("26b8a3d73e0b4a6658f92059f6c78fb2f5cabb30c077d2d55ff1a30ef3e379ed"),
       None, 0),
      (S ("mkv_raw_pcm_s16le.mkv"), Matroska_File, PCM_S16LE, 48_000, 2, S ("A_PCM/INT/LIT"), Exact,
       S ("12249f633c791f7bd4b98180b13c96b6139cd2f0eb72c47bb60db0e42ab73894"),
       None, 0),
      (S ("mkv_raw_pcm_s24be.mkv"), Matroska_File, PCM_S24BE, 48_000, 2, S ("A_PCM/INT/BIG"), Exact,
       S ("8050678aa8c7d26db0abcb3c4c085c041c669ec948c774bd64da54ea6029e489"),
       None, 0),
      (S ("mkv_raw_pcm_f32le.mkv"), Matroska_File, PCM_F32LE, 48_000, 1, S ("A_PCM/FLOAT/IEEE"), Exact,
       S ("09c11f8908c7528469e2631a8bf0357bb3191bd23e500040741c0ab64cf0bacf"),
       None, 0),
      (S ("avi_raw_pcm_s16le.avi"), AVI_File, PCM_S16LE, 44_100, 2, S ("A_MS/ACM"), Exact,
       S ("dbb64f4e9b583063602165fa4b411bbe4c0bc25836282ca342b65ce1437e0172"),
       None, 0),
      (S ("avi_raw_pcm_f32le.avi"), AVI_File, PCM_F32LE, 48_000, 2, S ("A_MS/ACM"), Exact,
       S ("847534d8dca1c76a88a3ebc790764e889461825b360da714cbe4667ac6b14688"),
       None, 0),
      (S ("mp4_mjpeg_flac_stereo.mp4"), MP4_File, FLAC_Codec, 48_000, 2, S ("fLaC"), Exact,
       S ("b5ffcccb0041dff0ec6134e127254b40cf35374ff1e3ef9b241b38f2e9aceefb"),
       None, 0),
      (S ("mp4_mjpeg_pcm_s16le.mp4"), MP4_File, PCM_S16LE, 48_000, 2, S ("ipcm"), Exact,
       S ("2d4e6c40b2fc524e5e826942a2dab1967f7f1c34150e9452bcfdeedc3a89ff0d"),
       None, 0),
      (S ("mov_raw_pcm_s16le.mov"), MOV_File, PCM_S16LE, 48_000, 2, S ("sowt"), Exact,
       S ("72d9db92dab70200c157bbe619c9ff6313bf44d1c6c4fbc4074f6baa1bab9f3d"),
       None, 0),
      (S ("mov_raw_pcm_s16be.mov"), MOV_File, PCM_S16BE, 44_100, 1, S ("twos"), Exact,
       S ("9f2b66e27b76929fc2abf824687f32dc6bb094dc17bd6b5b93727fd41bbca7f3"),
       None, 0),
      (S ("mov_raw_pcm_s24be.mov"), MOV_File, PCM_S24BE, 48_000, 2, S ("in24"), Exact,
       S ("a825939d3946db6ede1677548157f962513996f6c7399a3ebfe9e9a9096de290"),
       None, 0),
      (S ("mov_raw_pcm_f32le.mov"), MOV_File, PCM_F32LE, 48_000, 2, S ("fl32"), Exact,
       S ("b43092e4b762b784670ec699b14f659a4e57c33fd785a7bd6e3b3fd007a3f943"),
       None, 0),
      (S ("mov_raw_pcm_s16le_51.mov"), MOV_File, PCM_S16LE, 48_000, 6, S ("sowt"), Exact,
       S ("5f0f8b21189b24cf50b3d16ecd1eb77074315807b748c4de78a76ac18dbd1b7a"),
       None, 0),
      (S ("mov_raw_pcm_u8.mov"), MOV_File, PCM_U8, 22_050, 2, S ("raw "), Exact,
       S ("233ccc0744fd4755461fb7a9e05a71f11594bd01312d2ff0b7c76c8539b9f7b9"),
       None, 0),
      (S ("mov_raw_pcm_s32be.mov"), MOV_File, PCM_S32BE, 48_000, 2, S ("in32"), Exact,
       S ("e9bb2752014df432d349b8ff8478cb8e30e1a659e779f48d52d0e3ee2f2343c8"),
       None, 0),
      (S ("mov_raw_pcm_f64be.mov"), MOV_File, PCM_F64BE, 48_000, 2, S ("fl64"), Exact,
       S ("98beebc55b4fdca39dce0004223e953821fd3b54f5370520e210e644cc2bef88"),
       None, 0),
      (S ("mp4_mjpeg_pcm_f32le.mp4"), MP4_File, PCM_F32LE, 48_000, 2, S ("fpcm"), Exact,
       S ("77a855842ceee4eeecee6abe9380cf755afaca599177c1f225f5ce2cb06fdae4"),
       None, 0),
      (S ("avi_raw_pcm_s24le_51.avi"), AVI_File, PCM_S24LE, 48_000, 6, S ("A_MS/ACM"), Exact,
       S ("fe9b4bb2294554e91bacf2aaccfa940eb4c12923dba8f5bda97e2d67154675b4"),
       None, 0),
      (S ("avi_raw_pcm_u8.avi"), AVI_File, PCM_U8, 22_050, 1, S ("A_MS/ACM"), Exact,
       S ("33bca799f9ffa84f6a24826c481fe19e27b2096f10e849738e79a8b77185b3e0"),
       None, 0),
      (S ("mp4_mjpeg_aac_stereo.mp4"), MP4_File, AAC_Codec, 44_100, 2, S ("mp4a"), Decoder_Output,
       S ("29d259e7f6a8ea12033b3f3ca5271fd3551daf7a6443b2eb96ac3b0774fbbf48"),
       S ("6ce2479ccf42869a064d55912c83575437edaaab2a8aae04d84b9083cf092639"), 0),
      (S ("mov_raw_aac_mono.mov"), MOV_File, AAC_Codec, 22_050, 1, S ("mp4a"), Decoder_Output,
       S ("25a56557528c149d177f9511d044a2f99d8a57759dbc649ab9817e00ac74067b"),
       S ("8a0f44d1e2edcb4b3b7aa54628e4ae78f7dcd5af1e3e625a2c0d305b666a2a30"), 0),
      (S ("mkv_raw_aac_51.mkv"), Matroska_File, AAC_Codec, 48_000, 6, S ("A_AAC"), Decoder_Output,
       S ("0537a10337415fd2a608c6eb2663bc016682cc31cada9d7a9117e219b2f351d7"),
       S ("0da420665c0d52303ead4b51934cb7503fc51702bd863aab4b87e36ec0276963"), 0),
      (S ("mp4_mjpeg_aac_96k_stereo.mp4"), MP4_File, AAC_Codec, 96_000, 2, S ("mp4a"), Decoder_Output,
       S ("6adfc669d352967d534e613ed6d6fbe35360ec97f28c068f8f10a55e8489190d"),
       S ("ca696e595c6df772dfb94998a1b0f18bd09cb6ccdd9d6d1467c9b02c4ea08f30"), 0),
      (S ("mp4_mjpeg_aac_main_stereo.mp4"), MP4_File, AAC_Main_Codec, 44_100, 2, S ("mp4a"), Decoder_Output,
       S ("31346662f4db081d1de1bfe637ae96c73ce85726a5da1ae60c52e229a8f66b98"),
       S ("79931e41877a03a7792bbd9599a237b8b371f766a19a7f827dfa72daf79aa8b6"), 0),
      (S ("mkv_raw_aac_ltp_stereo.mkv"), Matroska_File, AAC_LTP_Codec, 48_000, 2, S ("A_AAC"), Decoder_Output,
       S ("922675a5431974e9db2f7e65e746be2e00925742f5785b76f1cff2aa2096b813"),
       S ("00d9aca54faf63f24c4b2561b9b581f6593cc2895fad51101c34a397408f893c"), 0),
      (S ("avi_raw_aac_main_mono.avi"), AVI_File, AAC_Main_Codec, 32_000, 1, S ("A_MS/ACM"), Decoder_Output,
       S ("5dc92c236787c5d5cdf7c1b2b60706be23c01e45139b0c506260d9326429b128"),
       S ("9286a8ee887a6b50e968d29bcbe4088eb62aa40c60e622264089fe63932e0bde"), 0),
      (S ("mp4_mjpeg_ac3_51.mp4"), MP4_File, AC3_Codec, 48_000, 6, S ("ac-3"), Decoder_Output,
       S ("1cce3750b4aca853d2f749fb3fc356dbf8ef4a47ccb17eb4e3979a5e495e89d6"),
       S ("41a11e17a98a20b416813756d4689515df0e488086dfd589081c14d2538911be"), 0),
      (S ("mov_raw_ac3_stereo.mov"), MOV_File, AC3_Codec, 44_100, 2, S ("ac-3"), Decoder_Output,
       S ("187c79b61fb14f5f18af07e7cf759ff24022edbb96bc33635775baa4ccd37152"),
       S ("4dd52e1e844dbd88380e57668e74bbb85705b5124b56ad6af03f819e14b54dbd"), 0),
      (S ("mkv_raw_ac3_stereo.mkv"), Matroska_File, AC3_Codec, 48_000, 2, S ("A_AC3"), Decoder_Output,
       S ("aff44aac5492e03d7e02354600523237fbf3685739242dba8439883d1f8c8039"),
       S ("78ef09e99f0c358ddbbe6449304d9bb6dc3cfcc2d4875fc5a5015a1ad36bc79e"), 0),
      (S ("mp4_mjpeg_eac3_stereo.mp4"), MP4_File, EAC3_Codec, 48_000, 2, S ("ec-3"), Decoder_Output,
       S ("71e2dcdf35e24e8667ba9fef9d19d0c3d300022dd51a7a05d4ed386320e269ae"),
       S ("dbdfc2031e15113582b908b4a3dc515107edc1953093d51c2e55b8c945475e35"), 0),
      (S ("mov_raw_eac3_mono.mov"), MOV_File, EAC3_Codec, 48_000, 1, S ("ec-3"), Decoder_Output,
       S ("d5c7ee2be675dd15ae68322401367afde64689759b2fb6df1d2fe5c6bd21e46a"),
       S ("5a59c27b916ea0840f3caf6f8aca3a77749faa4d3174fc19f08c38825e419bf9"), 0),
      (S ("mkv_raw_eac3_51.mkv"), Matroska_File, EAC3_Codec, 44_100, 6, S ("A_EAC3"), Decoder_Output,
       S ("b92004ea4c6833ed9df651ceb5a6c7c7ca9971df56877cb083e0c0f745422226"),
       S ("2f540fed1983c5daef606286a03b2bb400e91ff4a5f9872dad90c0c4f5981d71"), 0),
      (S ("mp4_mjpeg_dts_51.mp4"), MP4_File, DTS_Codec, 48_000, 6, S ("mp4a"), Decoder_Output,
       S ("d8b74adb46e4d4cbc74096bf361f109f57f5f985b664e4f4f2719701d581a6ba"),
       S ("ffce9ea99e1daa16279694fc4e8dce89de69c7fa6118a5623798b09f63a4bb25"), 0),
      (S ("mov_raw_dts_stereo.mov"), MOV_File, DTS_Codec, 44_100, 2, S ("dtsc"), Decoder_Output,
       S ("64b1f9caec58645266a8ee899ce5ad6b24db4fe2f00226126ee6ce8af32a23fc"),
       S ("9198486ff12d9d2e28cb97f061f9c84cb9274abc03d967e45569290a75359862"), 0),
      (S ("mkv_raw_dts_51.mkv"), Matroska_File, DTS_Codec, 48_000, 6, S ("A_DTS"), Decoder_Output,
       S ("e0aab62ac03a37b927681a3e70a46cc637ee8666ce5ffcb94736f3e3b0819e57"),
       S ("ffce9ea99e1daa16279694fc4e8dce89de69c7fa6118a5623798b09f63a4bb25"), 0),
      (S ("avi_raw_dts_stereo.avi"), AVI_File, DTS_Codec, 48_000, 2, S ("A_MS/ACM"), Decoder_Output,
       S ("8eb0d05ffd0b87a54983a80f50f485f9588b40c6810512ce53a3a0096180d1ee"),
       S ("74503de2413aa7111cb2e69bd44375fe45512dcd3e56ecd3b2d94eebe8dd6341"), 0),
      (S ("mp4_mjpeg_opus_stereo.mp4"), MP4_File, Opus_Codec, 48_000, 2, S ("Opus"), Decoder_Output,
       S ("6db53f64c2133ff875836d9e4258da42be164b33d7cf7c8b32960c1a09ca607c"),
       S ("351636aa430ffd3c112e7437de65a9eec2b6d552f05f7a5bf989eaa7b9cf0547"), 0),
      (S ("mp4_mjpeg_alac_stereo.mp4"), MP4_File, ALAC_Codec, 44_100, 2, S ("alac"), Exact,
       S ("d61aba107bd39c66900b944f606a4396684eaf5bbe23e452052e0f7d50838c89"),
       None, 0),
      (S ("mov_raw_alac_51.mov"), MOV_File, ALAC_Codec, 48_000, 6, S ("alac"), Exact,
       S ("8396b8ef15ece0dfd92a6861d8d1f213c53fb970cbf57ab752873629dc522957"),
       None, 0),
      (S ("mkv_raw_alac_mono.mkv"), Matroska_File, ALAC_Codec, 48_000, 1, S ("A_ALAC"), Exact,
       S ("864e89b15a718286189da3367b85cca3d5ee97c890511949f5d2c71d25cdc20a"),
       None, 0),
      (S ("mkv_raw_tta_stereo.mkv"), Matroska_File, TTA_Codec, 44_100, 2, S ("A_TTA1"), Exact,
       S ("0fd92a8b9f88f90ffb90ca70244a7880ce423761753658215d24ef596f7ae8e9"),
       None, 0),
      (S ("mkv_raw_wavpack_stereo.mkv"), Matroska_File, WavPack_Codec, 48_000, 2, S ("A_WAVPACK4"), Exact,
       S ("4c50276690fadd693bb7611c7c223a2d2fb1856fe71e1a587d936c15d8c2fb95"),
       None, 0),
      (S ("mkv_raw_wavpack_51.mkv"), Matroska_File, WavPack_Codec, 48_000, 6, S ("A_WAVPACK4"), Exact,
       S ("6f80b7620abea49e736a1a1edf56509c575d0ddeebcb00387dcab168b8381445"),
       None, 0),
      (S ("mkv_raw_speex_mono.mkv"), Matroska_File, Speex_Codec, 16_000, 1, S ("A_MS/ACM"), Decoder_Output,
       S ("082a173c443fa88c8d9c6969711980c6ead01d16901feb8880f1c238d36e9bed"),
       S ("a27f946947a6125bb49e3c11128d4d7602f649c0bb1585a863baf301308f059b"), 0),
      (S ("avi_raw_speex_stereo.avi"), AVI_File, Speex_Codec, 32_000, 2, S ("A_MS/ACM"), Decoder_Output,
       S ("e24b50c69ac41c25de34adf8e0a142bb1c0a5f9bb3b28b2b06e2463b64218715"),
       S ("c642dfeee5b45ee2a5fe8167fa777812619227fe943d64cdc0a67cbb3427b7ff"), 0),
      (S ("mp4_mjpeg_mp3_stereo.mp4"), MP4_File, MP3_Codec, 44_100, 2, S ("mp4a"), Decoder_Output,
       S ("ac053e889770705a5424eb75a0aa9a4af5bbdeabe29bffbcf5cec6d1c7d04cbc"),
       S ("5946a6f2cd601dcdc4d852d5d3f4c84b762a19de4d88ddfffaa48c82799b4c9a"), 0),
      (S ("mov_raw_mp3_mono.mov"), MOV_File, MP3_Codec, 22_050, 1, S (".mp3"), Decoder_Output,
       S ("775a24233961979ae94182775c29cdc86e25710710e8485bbdbe51f3dbe8f9cf"),
       S ("4d72dc633ca377fcbc0c7675aa1611d25c692104f5b660fafe8c339596614192"), 0),
      (S ("mkv_raw_mp3_stereo.mkv"), Matroska_File, MP3_Codec, 48_000, 2, S ("A_MPEG/L3"), Decoder_Output,
       S ("ff43a23f3a21b5bf71e20ca2c4c565357d1d751b2d7cb2c90f9429facb6b1bba"),
       S ("d596a5b10ed8fc77cbaf698a18341632cca9f0e87e6162afb45bdf7b7d19f359"), 0),
      (S ("mov_raw_mp2_stereo.mov"), MOV_File, MP2_Codec, 48_000, 2, S (".mp2"), Decoder_Output,
       S ("ab0a84d1b27475ea3e151ae12d275bd13e35291f6992e6e4400ddf77f8d8ad28"),
       S ("5567834656cc1ace42582ffe0263b81b58372b4f6b7d7b82a6a6800d269d407e"), 0),
      (S ("avi_raw_mp3_stereo.avi"), AVI_File, MP3_Codec, 44_100, 2, S ("A_MS/ACM"), Decoder_Output,
       S ("97735001b1b00ec226ff731d682edd6ae2d8f9cb01bbad6661789980da2cbacc"),
       S ("bb95de61cb7f85a6980f66ff0aa0755e8e83d7385411668027ab258781f361e6"), 0),
      (S ("avi_raw_mp3_mono.avi"), AVI_File, MP3_Codec, 22_050, 1, S ("A_MS/ACM"), Decoder_Output,
       S ("c7b33bc794a9dd5caf4ccec986199fc15b0d86ff5960dd8800b598ad279e52fc"),
       S ("2521a326d8ce591b0cf29ccfd31020c0bd290318dc147c8896e670badf646ef8"), 0),
      (S ("avi_raw_mp2_stereo.avi"), AVI_File, MP2_Codec, 48_000, 2, S ("A_MS/ACM"), Decoder_Output,
       S ("401eb6e12a637101869335a63327e987759f4c3a3199cf5a834274761572fef5"),
       S ("0c4d812070b6765fd785ba86044b7e6a9ba413abef2ced59ed88bac9060d070d"), 0),
      (S ("avi_raw_ac3_stereo.avi"), AVI_File, AC3_Codec, 48_000, 2, S ("A_MS/ACM"), Decoder_Output,
       S ("576206bdc9f9fccca3558639cade19d879a0c349a9960a690ef3f0ffa7163bda"),
       S ("06277c63ea207944d9a19d74484e455f091f7072d92fef9d5a144ebcfc690408"), 0),
      (S ("avi_raw_aac_stereo.avi"), AVI_File, AAC_Codec, 44_100, 2, S ("A_MS/ACM"), Decoder_Output,
       S ("3f38b1d9a171ab49a94d8480ed1822042c86259be1c5b91b44e99b17e321d8bd"),
       S ("5ab26bdddc3972a4f2350cfc5f988a4b382f524925475a984b6b231f2ada2e15"), 0),
      (S ("mkv_raw_mp2_mono.mkv"), Matroska_File, MP2_Codec, 44_100, 1, S ("A_MPEG/L2"), Decoder_Output,
       S ("f64717c25e209d234f9da0df8538eb4682b81bd018ab3dfbccddd678a1a84ff7"),
       S ("44e207435156ca059b1794ae9f5c3b8214cb1590e9e012d4ec6b516e15d83bfd"), 0),
      (S ("avi_raw_pcm_alaw.avi"), AVI_File, PCM_A_Law, 8_000, 1, S ("A_MS/ACM"), Decoder_Output,
       S ("fbd5a1a853a5382cd0af6ae5de1a7917662ef3f542bddb8f5d767f0cc3caa651"),
       S ("a0df39e895e1b16ddd8b1f9716f108ef30c4b50dfc9b513e93240d6c96e18952"), 0),
      (S ("avi_raw_pcm_mulaw_stereo.avi"), AVI_File, PCM_Mu_Law, 44_100, 2, S ("A_MS/ACM"), Decoder_Output,
       S ("66237bcf8babb6a39fd59a6ececbeb0ac5cbb931e2a4d413b3ccab228fb036b5"),
       S ("57799500c0b8f81a9c121966ac12ddaa2f74e2ff7986e4571d2bc062759a7b59"), 0),
      (S ("mov_raw_pcm_alaw_stereo.mov"), MOV_File, PCM_A_Law, 48_000, 2, S ("alaw"), Decoder_Output,
       S ("908640c7eb5b7175ac535beaa80bac7254b1f89d7b4a03cd4eb42afc38e44cab"),
       S ("ab8a4e0756b1b075671ee5dc8a221fa5522458cc8aef8b3f9528a06ce37632ff"), 0),
      (S ("mov_raw_pcm_mulaw.mov"), MOV_File, PCM_Mu_Law, 8_000, 1, S ("ulaw"), Decoder_Output,
       S ("7ad070d8621c9dcd0365c23f04bc873ab6a4cd8cc716108622ef5fcb656a600f"),
       S ("1b71ac14784bd3b45894d51c49ccbe8ce645772167b563fd334977c461c1a949"), 0),
      (S ("mkv_raw_pcm_alaw.mkv"), Matroska_File, PCM_A_Law, 16_000, 1, S ("A_MS/ACM"), Decoder_Output,
       S ("88917143c03262e2b41ef70ae934ae5cf2f3d482add8f2dd3e7ff2616f88457d"),
       S ("e9884a1ddf433350495b70e68bf29683eb0b12dae7b2ac3250e323694627c576"), 0),
      (S ("mkv_raw_pcm_mulaw_stereo.mkv"), Matroska_File, PCM_Mu_Law, 48_000, 2, S ("A_MS/ACM"), Decoder_Output,
       S ("154f72d54b6156aaea155f2b8e9ea66f4bf5576cd6efb4fc0eb4e71e3e1efd31"),
       S ("23273672e0b9fdcd6f353e8edf36929b5b86eeda278bb9b059a452e4a781f7d5"), 0),
      (S ("avi_raw_adpcm_ms_stereo.avi"), AVI_File, ADPCM_MS, 44_100, 2, S ("A_MS/ACM"), Decoder_Output,
       S ("760c49d2538e7af05b9bab46b475af79ff3dfe8503f1d091147b609b01d034a1"),
       S ("a3606e835a91952b3363cd1a4296f90582689d39461cd18070a681833545723f"), 0),
      (S ("avi_raw_adpcm_ima.avi"), AVI_File, ADPCM_DVI, 22_050, 1, S ("A_MS/ACM"), Decoder_Output,
       S ("2e535439a35678ded25089986f62ff6052b0924e6bf1cf6ae6476411d76adccc"),
       S ("3c7b454e140a5785fed8183c26424b6b5e58dd24ddb0a5fa5f9f28c8df7b6a1b"), 0),
      (S ("mkv_raw_adpcm_ms.mkv"), Matroska_File, ADPCM_MS, 22_050, 1, S ("A_MS/ACM"), Decoder_Output,
       S ("a00bba594c881791dd4f9b8a45fcfddc30239c6ce746a47603ebf67b4b510474"),
       S ("92311115ce33a8363e1d85bfc60d8216d68612d24156401496751e9a791f60db"), 0),
      (S ("mkv_raw_adpcm_ima_stereo.mkv"), Matroska_File, ADPCM_DVI, 48_000, 2, S ("A_MS/ACM"), Decoder_Output,
       S ("92c8d88ebec6fdcacb32342b3b46e4fd1f9648ca7e7d8e94e9c46f68f783f020"),
       S ("2ef93a81754117c489572a22e776c87ff0055feb3ec28e411f69e1536f7ea12d"), 0),
      (S ("mov_raw_adpcm_ms_stereo.mov"), MOV_File, ADPCM_MS, 48_000, 2,
       S ("A_MS/ACM"), Decoder_Output,
       S ("f7a45a6414aaec4850c624b4cf82cc053bddce1c9c777754ceb360196aa574f0"),
       S ("0b201d555d12318ff1bdd35cdb8ceb99d294c61e18bc1dcfcea5ea73a349596c"), 0),
      (S ("mov_raw_adpcm_ima.mov"), MOV_File, ADPCM_DVI, 44_100, 1,
       S ("A_MS/ACM"), Decoder_Output,
       S ("f1f91035c6a91bfdff80808cf24842cbf57502690271857b5c94b4cdb6d0d1d2"),
       S ("e9778a92f46b54d1c321b5c8796c1ec21cd60247071473847d2761d4bd9343b7"), 0),
      (S ("mov_raw_ima4_stereo.mov"), MOV_File, ADPCM_QT, 48_000, 2, S ("ima4"), Decoder_Output,
       S ("3cfb0ae9eaada25d746b27356bd07e45e32dced05a7050fe269d448709a28213"),
       S ("82903b39f3b1815570e75098d356776f51d5bbfbe0d6694677f482e1eec7dd53"), 0),
      (S ("mov_raw_ima4.mov"), MOV_File, ADPCM_QT, 32_000, 1, S ("ima4"), Decoder_Output,
       S ("349455ea0d0b5afc62dbc03a576067bad1843cc9883279f50412205eb08489b8"),
       S ("c4402b35d156f535c9fb4fe5b668bd50f139531938d39c776a1ace088bba9535"), 0),
      (S ("ts_mpeg2_aac.ts"), TS_File, AAC_Codec, 44_100, 2, S ("A_AAC"), Decoder_Output,
       S ("527ba550c0690ce97822b754431687ca526b1a1f67befe43c893b04bf0116b40"),
       S ("5ab26bdddc3972a4f2350cfc5f988a4b382f524925475a984b6b231f2ada2e15"), 0),
      (S ("ts_mpeg2_aac_latm.ts"), LATM_File, AAC_Codec, 48_000, 2, S ("A_AAC"), Decoder_Output,
       S ("c23b4c5446703032ce77aae6ca6df30a0ba57d8469c562f814fcdf73eaa6ccf5"),
       S ("02d804bf5ea53267dd2777c0e09c4067ebe295b3947c53fb49f24a1d74866d1e"), 0),
      (S ("mp4_mjpeg_heaac_stereo.mp4"), MP4_File, HE_AAC_Codec, 48_000, 2, S ("mp4a"), Decoder_Output,
       S ("d0a22e2156e6a2aad72820a6a6ca1ff4f1e25f6360b9083be51a1006c5817faf"),
       S ("cbd8d8904fc7c33ff3d93a30f7f3c2838ac5a57ae45a10a473e3ec4585eb2acd"), 0),
      (S ("mov_raw_heaac_mono.mov"), MOV_File, HE_AAC_Codec, 44_100, 1, S ("mp4a"), Decoder_Output,
       S ("83837310f37c9ecd1f0bda35893d80a732943222ca462c68e54a6b03a380b6b9"),
       S ("218f48ea1efa0d0f8b1a23fd2c700ce14ad9134193e6a710c65448fac004c5cf"), 0),
      (S ("mp4_mjpeg_heaac_v2.mp4"), MP4_File, HE_AAC_V2_Codec, 44_100, 2, S ("mp4a"), Decoder_Output,
       S ("41b9e0818804376dc2d0b475049dc5b2c645c346b02517a9c4595f8093eebb4b"),
       S ("ab5b44e6600bdab387f4d9cd277e0baede30d92a7b8c173d6a4653de36bbfe2c"), 0),
      (S ("mkv_raw_heaac_51.mkv"), Matroska_File, HE_AAC_Codec, 48_000, 6, S ("A_AAC"), Decoder_Output,
       S ("3bfe30adc46bc508b802af31f45461ce08c957091066bb3a17ecb4c98cdc6f3c"),
       S ("fb2b1096ddd58f2d86f0d510895342bc2db3ef793fb8c08b15f018a385cac98a"), 0),
      (S ("mkv_raw_heaac_v2.mkv"), Matroska_File, HE_AAC_V2_Codec, 48_000, 2, S ("A_AAC"), Decoder_Output,
       S ("cbfa8733951820979608427a2d6dd332ff1c33b96262b9922c73cd0a2494fe6b"),
       S ("75b257274e14ad3013f5de3e2c3a0ee9d077f9432f2e1c4350e37e5c724cfcf2"), 0),
      (S ("avi_raw_heaac_stereo.avi"), AVI_File, HE_AAC_Codec, 44_100, 2, S ("A_MS/ACM"), Decoder_Output,
       S ("116b6979c08522e7a706f546d19f72d259404dd4ab2b1c058c4b07b82fc614ec"),
       S ("0b9f99187eb7bf27469106463b5f5152592b3eb7306d027260972a116950bc05"), 0),
      (S ("ts_mpeg2_heaac.ts"), TS_File, HE_AAC_Codec, 48_000, 2, S ("A_AAC"), Decoder_Output,
       S ("11f27e0ff29a215f0664e8f8ab4fe67ee54ab7eb79886e72fc5f06112ff71e97"),
       S ("958611238cf9de216a805f346eb54422d83eac10507aae87b0d57abf86e4919f"), 0),
      (S ("ts_mpeg2_heaac_v2_latm.ts"), LATM_File, HE_AAC_V2_Codec, 48_000, 2, S ("A_AAC"), Decoder_Output,
       S ("ec6194fe8344b4ecfa98044d0bdc81e2d14d1bea41761d6c19cc2341c5c86e96"),
       S ("fd9a70debca0b1c21d2eb858a04fd587658cd4442087b2972535d7573d16b20f"), 0),
      (S ("ts_mpeg2_mp2.ts"), TS_File, MP2_Codec, 48_000, 2, S ("A_MPEG/L2"), Decoder_Output,
       S ("8e7592ee06e16ddbc9a7fded47944b10cef998843d27dd19afdb8ca64e9bcb1c"),
       S ("0c4d812070b6765fd785ba86044b7e6a9ba413abef2ced59ed88bac9060d070d"), 0),
      (S ("ts_mpeg2_mp3.ts"), TS_File, MP3_Codec, 44_100, 2, S ("A_MPEG/L3"), Decoder_Output,
       S ("a6312bc7b431192aedda84822b50c9984824e88bccaeaaa0ec33fec47f17b214"),
       S ("bb95de61cb7f85a6980f66ff0aa0755e8e83d7385411668027ab258781f361e6"), 0),
      (S ("ts_mpeg2_ac3_51.ts"), TS_File, AC3_Codec, 48_000, 6, S ("A_AC3"), Decoder_Output,
       S ("1b952711758f5a3c27bf6a7cf3c8c06759d18b955e0433e23576a96b9e25d533"),
       S ("f2090f80b3a4a64971aee7b9cef2d534f90b6bf99acaede47834f50a8670f8fa"), 0),
      (S ("ts_mpeg2_eac3.ts"), TS_File, EAC3_Codec, 48_000, 2, S ("A_EAC3"), Decoder_Output,
       S ("4e62225414b05046bb5b2e02e79aeca35373f29cb132012617707bcf5391b2e3"),
       S ("22d435e815188f933188971e8dd5c7b854e4a481e331d2e9a3bb414a4fdc881a"), 0),
      (S ("ts_mpeg2_dts.ts"), TS_File, DTS_Codec, 48_000, 2, S ("A_DTS"), Decoder_Output,
       S ("ec02bbe4616bb5b9a794d62bf95796f8f925dcb4c613b5090b0c4944db5aed8b"),
       S ("74503de2413aa7111cb2e69bd44375fe45512dcd3e56ecd3b2d94eebe8dd6341"), 0),
      (S ("m2ts_mpeg2_lpcm.m2ts"), M2TS_File, PCM_BD, 48_000, 2, S ("A_PCM/INT/BIG"), Exact,
       S ("5d1a74e6338c5723c5ff4b089f6699766aebcde8cf81103fc850c17425c5e701"),
       S (""), 0),
      (S ("ps_mpeg2_mp2.vob"), VOB_File, MP2_Codec, 48_000, 2, S ("A_MPEG/L2"), Decoder_Output,
       S ("59104e4f602d32f45194252272049748567ba5ee6daeca5cd86b3e00bbf8ac58"),
       S ("0c4d812070b6765fd785ba86044b7e6a9ba413abef2ced59ed88bac9060d070d"), 0),
      (S ("ps_mpeg2_ac3.vob"), VOB_File, AC3_Codec, 48_000, 2, S ("A_AC3"), Decoder_Output,
       S ("5a35eb91ff5f87e0ba95012358743e38f4850a1d8edc039076df1b0a06a92bbd"),
       S ("06277c63ea207944d9a19d74484e455f091f7072d92fef9d5a144ebcfc690408"), 0),
      (S ("ps_mpeg2_dts.vob"), VOB_File, DTS_Codec, 48_000, 2, S ("A_DTS"), Decoder_Output,
       S ("1383a9fedfc714bcab61f362988371e761c8ba0b0b77b06bba10087319976cc6"),
       S ("74503de2413aa7111cb2e69bd44375fe45512dcd3e56ecd3b2d94eebe8dd6341"), 0),
      (S ("ps_mpeg2_lpcm.vob"), VOB_File, PCM_DVD, 48_000, 2, S ("A_PCM/INT/BIG"), Exact,
       S ("2aff1fb4cff3da35dac489088141a6598e9644dd5214da79a0024342329ead95"),
       S (""), 0),
      (S ("ps_mpeg2_mp3.vob"), VOB_File, MP3_Codec, 48_000, 2, S ("A_MPEG/L3"), Decoder_Output,
       S ("6d9717dc25be796511b9526b25f479a006c999254eb97db7dd6bb1f08c7ddbaa"),
       S ("6f413439a716098dbe66b6e990d6194cfc2ea76719af45fb5b8707725ae241c9"), 0)];

   function Cases return Case_List is (Table);

   function Frame_Count (Item : Case_Info) return Positive is (Item.Rate * Duration_Ms / 1000);

   function Signal (C : Positive; N : Natural) return Integer is
      Amplitude : constant := 12_000;
      Period    : constant Positive := 60 + 17 * C;
      K         : constant Natural := N mod Period;
   begin
      --  Rising over the first half period, falling over the second.
      if 2 * K < Period then
         return -Amplitude + (4 * Amplitude * K) / Period;
      else
         return 3 * Amplitude - (4 * Amplitude * K) / Period;
      end if;
   end Signal;

   function Stored (Audio : Encoding; C : Positive; N : Natural) return Long_Float is
     (if Audio = PCM_U8
      then Long_Float (Integer (Long_Float'Floor (Long_Float (Signal (C, N)) / 256.0))) / 128.0
      else Long_Float (Signal (C, N)) / 32_768.0);

   function Raw_Audio (Item : Case_Info) return Byte_Array is
      Result : Byte_Array (1 .. Ada.Streams.Stream_Element_Offset (2 * Item.Channels * Frame_Count (Item)));
      P      : Ada.Streams.Stream_Element_Offset := Result'First;
   begin
      for N in 0 .. Frame_Count (Item) - 1 loop
         for C in 1 .. Item.Channels loop
            declare
               V : constant Natural := (Signal (C, N) + 65_536) mod 65_536;
            begin
               Result (P) := Byte (V mod 256);
               Result (P + 1) := Byte (V / 256);
               P := P + 2;
            end;
         end loop;
      end loop;
      return Result;
   end Raw_Audio;

   function Oracle_Name (Item : Case_Info) return String is
      Dot : constant Natural := Ada.Strings.Fixed.Index (Item.Name.all, ".", Ada.Strings.Backward);
   begin
      return Item.Name (Item.Name'First .. Dot - 1) & ".f32";
   end Oracle_Name;

   function Encoder_Name (Audio : Encoding) return String is
     (case Audio is
         when PCM_U8 => "pcm_u8",
         when PCM_S16LE => "pcm_s16le",
         when PCM_S16BE => "pcm_s16be",
         when PCM_BD => "pcm_bluray",
         when PCM_DVD => "pcm_dvd",
         when PCM_S24LE => "pcm_s24le",
         when PCM_S24BE => "pcm_s24be",
         when PCM_S32BE => "pcm_s32be",
         when PCM_F32LE => "pcm_f32le",
         when PCM_F64BE => "pcm_f64be",
         when PCM_A_Law => "pcm_alaw",
         when PCM_Mu_Law => "pcm_mulaw",
         when FLAC_Codec => "flac",
         when Opus_Codec => "libopus",
         when Vorbis_Codec => "libvorbis",
         when AAC_Codec .. AAC_LTP_Codec => "aac",
         when HE_AAC_Encoding => "libfdk_aac",
         when AC3_Codec => "ac3",
         when EAC3_Codec => "eac3",
         when DTS_Codec => "dca",
         when ALAC_Codec => "alac",
         when TTA_Codec => "tta",
         when WavPack_Codec => "wavpack",
         when Speex_Codec => "libspeex",
         when MP3_Codec => "libmp3lame",
         when MP2_Codec => "mp2",
         when ADPCM_MS => "adpcm_ms",
         when ADPCM_DVI => "adpcm_ima_wav",
         when ADPCM_QT => "adpcm_ima_qt");

   function Image (N : Natural) return String is (Ada.Strings.Fixed.Trim (N'Image, Ada.Strings.Left));

   function Manifest_Row (Item : Case_Info; Size : Natural) return String is
     ("| " & Item.Name.all & " | " & Image (Size) & " | " & Item.Digest.all & " | "
      & (case Item.Audio is
            when PCM_U8 => "unsigned 8-bit PCM",
            when PCM_S16LE => "16-bit little-endian PCM",
            when PCM_S16BE => "16-bit big-endian PCM",
            when PCM_BD => "16-bit Blu-ray PCM",
            when PCM_DVD => "16-bit DVD PCM",
            when PCM_S24LE => "24-bit little-endian PCM",
            when PCM_S24BE => "24-bit big-endian PCM",
            when PCM_S32BE => "32-bit big-endian PCM",
            when PCM_F32LE => "32-bit float PCM",
            when PCM_F64BE => "64-bit float big-endian PCM",
            when PCM_A_Law => "A-law PCM",
            when PCM_Mu_Law => "mu-law PCM",
            when FLAC_Codec => "FLAC",
            when Opus_Codec => "Opus",
            when Vorbis_Codec => "Vorbis",
            when AAC_Codec => "AAC-LC",
            when AAC_Main_Codec => "AAC Main",
            when AAC_LTP_Codec => "AAC LTP",
            when HE_AAC_Codec => "HE-AAC",
            when HE_AAC_V2_Codec => "HE-AAC v2",
            when AC3_Codec => "AC-3",
            when EAC3_Codec => "Enhanced AC-3",
            when DTS_Codec => "DTS",
            when ALAC_Codec => "ALAC",
            when TTA_Codec => "TTA",
            when WavPack_Codec => "WavPack",
            when Speex_Codec => "Speex",
            when MP3_Codec => "MP3",
            when MP2_Codec => "MP2",
            when ADPCM_MS => "Microsoft ADPCM",
            when ADPCM_DVI => "IMA ADPCM",
            when ADPCM_QT => "QuickTime IMA ADPCM")
      & ", " & Image (Item.Channels) & " ch, " & Image (Item.Rate) & " Hz, in "
      & (case Item.Box is
            when Matroska_File => "Matroska",
            when WebM_File => "WebM",
            when AVI_File => "AVI",
            when MP4_File => "MP4",
            when MOV_File => "QuickTime",
            when TS_File => "an MPEG transport stream",
            when LATM_File => "an MPEG transport stream, multiplexed by LATM",
            when M2TS_File => "a Blu-ray transport stream",
            when VOB_File => "a DVD program stream")
      & ", " & Image (Duration_Ms) & " ms, oracle: "
      & (case Item.Oracle is
            when Exact => "exact",
            when Decoder_Output => "decoder output " & Oracle_Name (Item))
      & " | MIT (videolib_fixtures signal and frames; encoded offline by "
      & (if Item.Audio in HE_AAC_Encoding then "FFmpeg 9.1 with libfdk-aac 2.0.2" else "FFmpeg 6.1.1") & ") |");

   function Oracle_Manifest_Row (Item : Case_Info; Size : Natural) return String is
     ("| " & Oracle_Name (Item) & " | " & Image (Size) & " | " & Item.Oracle_Digest.all & " | "
      & (case Item.Audio is
            when Opus_Codec => "libopus 1.4",
            when Companded | ADPCM_Encoding => Encoder_Name (Item.Audio),
            when AAC_Encoding => "aac",
            when AC3_Codec => "ac3",
            when EAC3_Codec => "eac3",
            when DTS_Codec => "dca",
            when Speex_Codec => "libspeex",
            when MP3_Codec => "mp3float",
            when MP2_Codec => "mp2float",
            when others => "libvorbis 1.3.7")
      & " decoder output of " & Item.Name.all & " through FFmpeg "
      & (if Item.Audio in HE_AAC_Encoding then "9.1" else "6.1.1") & ", 32-bit float interleaved"
      & (if Item.Audio in Companded | ADPCM_Encoding then ""
         elsif Item.Audio in AAC_Codec .. DTS_Codec | Speex_Codec | MP3_Codec | MP2_Codec then ", codec delay removed"
         else ", codec delay and end padding removed")
      & " | MIT (decoded offline from the videolib_fixtures signal) |");

end Videolib_Fixtures.Audio_Interop;
