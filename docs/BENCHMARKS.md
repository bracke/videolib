# Benchmarks

Milestone M18 (docs/IMPLEMENTATION_PLAN.md) measures the library on reproducible datasets. This file is
written by `tools/bin/benchmark_video --write`; `benchmark_video --check-record` (check_all lane M18-03)
verifies it: at least five runs, every dataset present with its pinned SHA-256, and every target verdict
consistent with the medians.

## Datasets

`tools/bin/make_benchmark_samples` writes the datasets to `tests/fixtures/benchmark/` (not committed:
349 MiB). Its pictures are computed by `Videolib_Benchmark_Cases` (smooth moving gradients and a moving
block; the noisy content adds pseudo-random noise of amplitude 32 to every sample). The raw files are
written in Ada; the coded files are encoded offline by FFmpeg 6.1.1 with single-threaded bit-exact
settings (the offline oracle of owner decision 2026-12-25, docs/TESTING.md). Regenerating them with the
same FFmpeg and libvpx reproduces every digest; `make_benchmark_samples --require` checks them. Every
dataset has 30 frames at 30 frames per second.

| Dataset | Coding | Content | Size | Bytes | SHA-256 |
|---|---|---|---|---|---|
| `raw_synthetic_480p.y4m` | raw (Y4M) | synthetic | 854x480 | 18446623 | `36988b702c98842bc9869e0032ab5dc7456e0aaebb444f04c7f091139493f4d4` |
| `mjpeg_synthetic_480p.avi` | MJPEG (AVI) | synthetic | 854x480 | 720524 | `bf05f061ff55c168983ea762a75ac5bad3f5bad4ee682cbaa570bf5d02e7f344` |
| `mjpeg_noisy_480p.avi` | MJPEG (AVI) | noisy | 854x480 | 7558266 | `d756519ed493cd1ae7dd9906cb72e9939d78df97329e4886e9c8d8ebe30ff10b` |
| `vp8_synthetic_480p.webm` | VP8 (WebM) | synthetic | 854x480 | 160155 | `026897db6bd2bfdb276e6ffe4301a16444732d0576363709d42a75e705f9d6c1` |
| `vp8_noisy_480p.webm` | VP8 (WebM) | noisy | 854x480 | 411564 | `18dc5b4cf1f0efc7804950ede2f3c38cc3cdc6ee181b061a56cb991a578052b3` |
| `vp9_synthetic_480p.webm` | VP9 (WebM) | synthetic | 854x480 | 91330 | `8542086ed468aac6252103323e8a3603affecaf2f8fe36b0571137dd16064bde` |
| `vp9_noisy_480p.webm` | VP9 (WebM) | noisy | 854x480 | 859365 | `7534305836bbf072e1e9d6d68ad1a0365a6020dadd3a89b432e916f9943e4755` |
| `ffv1_synthetic_480p.mkv` | FFV1 (Matroska) | synthetic | 854x480 | 770625 | `96e980424021c21880cddf065f92f5d20d1b96a1015adcbfb806060b7a0c5800` |
| `ffv1_noisy_480p.mkv` | FFV1 (Matroska) | noisy | 854x480 | 15360723 | `ae668532bf52b1efd552bb7245cf0d8df6e8ba86dc1fdef69ae9dd72dbddd328` |
| `raw_synthetic_720p.y4m` | raw (Y4M) | synthetic | 1280x720 | 41472224 | `83768ce130b766d92ed13c5af855000ca4778af02ba71dbccc95831cb419a833` |
| `mjpeg_synthetic_720p.avi` | MJPEG (AVI) | synthetic | 1280x720 | 1569218 | `8ddda13507d9fadcd6f877059c07ad33bd098842ef2a763306ca83a4ee96a530` |
| `mjpeg_noisy_720p.avi` | MJPEG (AVI) | noisy | 1280x720 | 16835566 | `167eb365cccd2aebecd25d0bc99afc4db165e33bb47f245b1c137f6035c18db6` |
| `vp8_synthetic_720p.webm` | VP8 (WebM) | synthetic | 1280x720 | 315311 | `b5e22f3bc1ecd521a38862bdc994f9f6be91d4da245044ef6508946a430cec97` |
| `vp8_noisy_720p.webm` | VP8 (WebM) | noisy | 1280x720 | 906932 | `5bced27cc8f37a84c1a23fd2bf9ba35f6bc17beb7ae8bb29b325d47655a9f82c` |
| `vp9_synthetic_720p.webm` | VP9 (WebM) | synthetic | 1280x720 | 184378 | `26bf24a5b4965b270fd8ea69261ed48ef40096455b06aa1ec6d1c40bf532ee58` |
| `vp9_noisy_720p.webm` | VP9 (WebM) | noisy | 1280x720 | 1901835 | `1b52169fb4adb73acbf97fd2cb550911f57a7298af948ca4f7d27460607256de` |
| `ffv1_synthetic_720p.mkv` | FFV1 (Matroska) | synthetic | 1280x720 | 1699548 | `12bec94d103b68452c03a52fdf9114a8d283d9f06f57ad69a90230f863221924` |
| `ffv1_noisy_720p.mkv` | FFV1 (Matroska) | noisy | 1280x720 | 34056996 | `a04ae8a1a7a405f7c70e784d5daa1a824a23ec75477b57ca45673bdd45613585` |
| `raw_synthetic_1080p.y4m` | raw (Y4M) | synthetic | 1920x1080 | 93312225 | `f4b7fc2f106d039b2bb8401d21649aee708cabf6f0b69649a5c31599c0d99359` |
| `mjpeg_synthetic_1080p.avi` | MJPEG (AVI) | synthetic | 1920x1080 | 3530446 | `ae06cd1a34a3e584545a244523d312e921c02141a0b82d1f68507d7f70c47784` |
| `mjpeg_noisy_1080p.avi` | MJPEG (AVI) | noisy | 1920x1080 | 38036236 | `61b7f7ae9ea7b480d292374e65ed3e87340639a6829b4164de9dd18254a3036c` |
| `vp8_synthetic_1080p.webm` | VP8 (WebM) | synthetic | 1920x1080 | 627181 | `b570c1911a6fb229916261b8a46e136821a836038c5780656ddb77eccc712e89` |
| `vp8_noisy_1080p.webm` | VP8 (WebM) | noisy | 1920x1080 | 2046254 | `a1319449dcc70a12bcd130d943c798599a42d9e9f992255f07641dc10108ad28` |
| `vp9_synthetic_1080p.webm` | VP9 (WebM) | synthetic | 1920x1080 | 382126 | `b3e7154aade263ec9965d884e9797e10ae4e56d40dee62cb1a4814dd26ee0190` |
| `vp9_noisy_1080p.webm` | VP9 (WebM) | noisy | 1920x1080 | 4191519 | `974b9cc540d5e2db5a1fef1f69cb288536a9a466ad8f3f767f9e94d4b9ae9954` |
| `vp9_synthetic_1080p.mp4` | VP9 (MP4) | synthetic | 1920x1080 | 382377 | `58ec7e3eee30b9d58a11356e12abf98631e4f453fb071c4aeddd96c61d3c6dcc` |
| `ffv1_synthetic_1080p.mkv` | FFV1 (Matroska) | synthetic | 1920x1080 | 3712735 | `05754407ac569cd29c91638db7103c69b7b878f6b075f523575ffc8a45c719ec` |
| `ffv1_noisy_1080p.mkv` | FFV1 (Matroska) | noisy | 1920x1080 | 76066572 | `5240e56e916b077c0148acbcabe2f37bacd031f4d37980ea744f6a9803af6f1e` |

## Method

For each dataset and worker count (1 for decoders without a parallel path), after the warm-up runs, each
run measures:

- **demux**: open the file and read every packet;
- **decode**: decode every packet already read (rendering excluded), in frames per second;
- **render**: render every decoded frame to straight RGBA at its display size, per frame;
- **end-to-end**: an asynchronous playback session on a manual clock that moves on whenever nothing is
  due, rendering every frame presented, from opening the file to the end (frames per second), with the
  latency to the first frame, the deepest frame queue and the session's memory peak;
- **seek**: an exact seek to frame 20 in a fresh session;
- **dropped** and **late**: real-time playback on the system clock at the stream's rate (and, for 1080p,
  at twice it for the 1080p60 target), dropping late frames: the frames dropped, and how much longer
  than the stream's duration presenting took from the first frame to the last (a session that cannot
  keep up buffers, holding its media time, rather than dropping).

The tables report the median of the runs. A target is met when decoding and end-to-end playback both
reach its rate and real-time playback at that rate drops no frame and ends at most one frame period
late, at the best worker count. Missed
targets are marked **MISSED**; they are reviewed by the owner and are never met by disabling checks
(plan M18 task 5). Every build keeps assertions, range, validity and overflow checks on.

## Record

- Date: 2026-12-26 16:46:15 UTC
- Machine: AMD Ryzen 7 7840U w/ Radeon  780M Graphics, 16 logical CPUs, 32045224 kB memory
- Operating system: TUXEDO OS, kernel 7.0.0-113043-tuxedo
- Power: mains unknown, platform profile unknown, governor powersave, energy preference balance_performance
- Load average: 4.67 6.16 6.83 7/1906 1438003 before, 5.11 4.22 4.78 4/1920 1463457 after
- Compiler: 15.2.0
- Build: release (library switches: -O2 -gnatA -gnat2022 -gnatyM120 -gnata -gnato -gnatVa -gnatwa -gnatwe -gnaty3 -gnatya -gnatyb -gnatyc -gnatye -gnatyf -gnatyh -gnatyi -gnatyk -gnatyl -gnatyn -gnatyp -gnatyr -gnatyt -gnatyx -g -gnatn -mtune=generic -march=x86-64)
- Runs per measurement: 5 (warm-up 1)
- Worker counts: 1,2,8
- Limits: defaults with Max_Workers 8 and Max_Session_Memory 1024.0 MiB

## Results

| Dataset | Workers | Demux ms | Decode fps | Render ms/frame | End-to-end fps | First frame ms | Seek ms | Dropped 1x | Late 1x ms | Dropped 2x | Late 2x ms | Queue peak | Memory peak MiB | Parallel parts |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| raw_synthetic_480p.y4m | 1 | 2.4 | 16303.6 | 1.2 | 797.7 | 1.3 | 1.2 | 0 | 0.1 | - | - | 3 | 3.0 | 0 |
| mjpeg_synthetic_480p.avi | 1 | 0.3 | 101.6 | 1.2 | 93.5 | 12.2 | 22.9 | 0 | 0.1 | - | - | 2 | 12.8 | 0 |
| mjpeg_noisy_480p.avi | 1 | 1.1 | 38.7 | 1.1 | 36.9 | 27.8 | 50.5 | 0 | 0.1 | - | - | 2 | 12.6 | 0 |
| vp8_synthetic_480p.webm | 1 | 0.2 | 207.4 | 1.1 | 191.5 | 4.9 | 96.9 | 0 | 0.4 | - | - | 2 | 3.9 | 0 |
| vp8_synthetic_480p.webm | 2 | 0.2 | 219.0 | 1.1 | 219.0 | 5.1 | 87.4 | 0 | 0.4 | - | - | 2 | 3.9 | 2 |
| vp8_synthetic_480p.webm | 8 | 0.2 | 244.7 | 1.1 | 248.3 | 4.3 | 76.4 | 0 | 0.4 | - | - | 2 | 3.9 | 8 |
| vp8_noisy_480p.webm | 1 | 0.3 | 173.5 | 1.1 | 167.9 | 40.3 | 134.6 | 0 | 0.4 | - | - | 2 | 4.2 | 0 |
| vp8_noisy_480p.webm | 2 | 0.3 | 189.1 | 1.1 | 192.8 | 40.1 | 118.2 | 0 | 0.4 | - | - | 2 | 4.2 | 2 |
| vp8_noisy_480p.webm | 8 | 0.3 | 209.5 | 1.1 | 210.8 | 39.9 | 107.6 | 0 | 0.5 | - | - | 2 | 4.2 | 8 |
| vp9_synthetic_480p.webm | 1 | 0.2 | 141.3 | 1.1 | 135.6 | 8.3 | 141.3 | 0 | 0.4 | - | - | 2 | 4.8 | 0 |
| vp9_synthetic_480p.webm | 2 | 0.2 | 207.4 | 1.2 | 226.9 | 5.9 | 93.4 | 0 | 0.4 | - | - | 2 | 4.8 | 2 |
| vp9_synthetic_480p.webm | 8 | 0.2 | 222.4 | 1.1 | 238.7 | 6.0 | 85.5 | 0 | 0.4 | - | - | 2 | 4.8 | 7 |
| vp9_noisy_480p.webm | 1 | 0.4 | 85.7 | 1.1 | 84.4 | 50.4 | 280.9 | 0 | 7.3 | - | - | 2 | 5.3 | 0 |
| vp9_noisy_480p.webm | 2 | 0.3 | 141.4 | 1.2 | 143.3 | 27.7 | 158.2 | 0 | 0.4 | - | - | 2 | 5.3 | 2 |
| vp9_noisy_480p.webm | 8 | 0.3 | 136.0 | 1.2 | 135.7 | 28.4 | 170.6 | 0 | 0.5 | - | - | 2 | 5.3 | 7 |
| ffv1_synthetic_480p.mkv | 1 | 2.4 | 108.3 | 1.1 | 104.8 | 9.9 | 19.1 | 0 | 0.4 | - | - | 2 | 2.6 | 0 |
| ffv1_synthetic_480p.mkv | 2 | 2.2 | 104.5 | 1.1 | 103.9 | 11.1 | 18.1 | 0 | 0.4 | - | - | 2 | 2.6 | 0 |
| ffv1_synthetic_480p.mkv | 8 | 2.1 | 104.4 | 1.2 | 101.6 | 10.8 | 18.1 | 0 | 0.5 | - | - | 2 | 2.6 | 0 |
| ffv1_noisy_480p.mkv | 1 | 34.3 | 33.8 | 1.1 | 31.6 | 33.3 | 62.8 | 0 | 0.4 | - | - | 2 | 3.5 | 0 |
| ffv1_noisy_480p.mkv | 2 | 32.0 | 33.1 | 1.1 | 32.1 | 32.4 | 63.2 | 0 | 0.4 | - | - | 2 | 3.5 | 0 |
| ffv1_noisy_480p.mkv | 8 | 32.9 | 33.1 | 1.1 | 31.0 | 33.1 | 64.4 | 0 | 0.5 | - | - | 2 | 3.5 | 0 |
| raw_synthetic_720p.y4m | 1 | 4.9 | 7814.9 | 2.0 | 403.2 | 2.2 | 0.6 | 0 | 0.1 | - | - | 3 | 6.6 | 0 |
| mjpeg_synthetic_720p.avi | 1 | 0.4 | 44.2 | 2.0 | 43.9 | 25.0 | 44.4 | 0 | 0.2 | - | - | 2 | 26.2 | 0 |
| mjpeg_noisy_720p.avi | 1 | 2.4 | 17.2 | 2.0 | 17.0 | 59.8 | 116.1 | 0 | 734.6 | - | - | 2 | 27.1 | 0 |
| vp8_synthetic_720p.webm | 1 | 0.2 | 89.6 | 2.0 | 86.3 | 10.2 | 214.2 | 0 | 0.5 | - | - | 2 | 8.5 | 0 |
| vp8_synthetic_720p.webm | 2 | 0.2 | 105.9 | 1.9 | 101.7 | 11.0 | 181.9 | 0 | 0.4 | - | - | 2 | 8.5 | 2 |
| vp8_synthetic_720p.webm | 8 | 0.2 | 120.1 | 2.1 | 116.4 | 9.5 | 158.6 | 0 | 0.4 | - | - | 2 | 8.5 | 8 |
| vp8_noisy_720p.webm | 1 | 0.4 | 70.3 | 2.1 | 68.4 | 89.1 | 320.1 | 0 | 0.4 | - | - | 2 | 9.2 | 0 |
| vp8_noisy_720p.webm | 2 | 0.4 | 79.0 | 2.3 | 71.0 | 96.8 | 306.4 | 0 | 0.4 | - | - | 2 | 9.2 | 2 |
| vp8_noisy_720p.webm | 8 | 0.3 | 92.5 | 2.4 | 94.4 | 91.9 | 244.4 | 0 | 0.4 | - | - | 2 | 9.2 | 8 |
| vp9_synthetic_720p.webm | 1 | 0.2 | 65.2 | 2.0 | 60.8 | 21.1 | 301.3 | 0 | 0.4 | - | - | 2 | 10.4 | 0 |
| vp9_synthetic_720p.webm | 2 | 0.2 | 92.8 | 2.2 | 89.0 | 15.4 | 199.9 | 0 | 0.4 | - | - | 2 | 10.4 | 2 |
| vp9_synthetic_720p.webm | 8 | 0.3 | 64.4 | 3.9 | 86.9 | 15.2 | 180.4 | 0 | 0.5 | - | - | 2 | 10.4 | 8 |
| vp9_noisy_720p.webm | 1 | 0.4 | 35.8 | 2.0 | 35.4 | 118.9 | 667.2 | 0 | 62.6 | - | - | 2 | 11.4 | 0 |
| vp9_noisy_720p.webm | 2 | 0.3 | 63.3 | 2.2 | 57.3 | 62.7 | 371.9 | 0 | 18.5 | - | - | 2 | 11.4 | 2 |
| vp9_noisy_720p.webm | 8 | 0.4 | 90.6 | 2.3 | 89.1 | 38.1 | 254.5 | 0 | 0.5 | - | - | 2 | 11.5 | 8 |
| ffv1_synthetic_720p.mkv | 1 | 4.3 | 48.6 | 1.9 | 47.2 | 21.4 | 41.7 | 0 | 0.4 | - | - | 2 | 5.6 | 0 |
| ffv1_synthetic_720p.mkv | 2 | 4.0 | 80.3 | 1.9 | 79.0 | 13.1 | 24.7 | 0 | 0.4 | - | - | 2 | 5.6 | 2 |
| ffv1_synthetic_720p.mkv | 8 | 3.9 | 119.4 | 2.0 | 108.7 | 9.0 | 16.8 | 0 | 0.5 | - | - | 2 | 5.6 | 4 |
| ffv1_noisy_720p.mkv | 1 | 66.5 | 16.3 | 1.8 | 15.7 | 65.8 | 127.0 | 0 | 881.4 | - | - | 2 | 7.6 | 0 |
| ffv1_noisy_720p.mkv | 2 | 68.6 | 27.6 | 1.9 | 25.6 | 39.5 | 77.4 | 0 | 160.4 | - | - | 2 | 7.6 | 2 |
| ffv1_noisy_720p.mkv | 8 | 69.2 | 45.2 | 2.0 | 38.4 | 27.3 | 51.0 | 0 | 0.4 | - | - | 2 | 7.6 | 4 |
| raw_synthetic_1080p.y4m | 1 | 11.0 | 3262.7 | 4.2 | 220.7 | 3.7 | 1.6 | 0 | 0.1 | 0 | 0.1 | 3 | 14.8 | 0 |
| mjpeg_synthetic_1080p.avi | 1 | 0.8 | 22.5 | 4.0 | 22.3 | 44.0 | 88.0 | 0 | 332.0 | 0 | 811.1 | 2 | 57.6 | 0 |
| mjpeg_noisy_1080p.avi | 1 | 4.6 | 8.5 | 3.9 | 8.3 | 129.1 | 242.4 | 0 | 2558.3 | 0 | 2932.2 | 2 | 59.8 | 0 |
| vp8_synthetic_1080p.webm | 1 | 0.4 | 46.4 | 3.9 | 45.4 | 14.6 | 409.1 | 0 | 0.4 | 0 | 213.0 | 2 | 19.3 | 0 |
| vp8_synthetic_1080p.webm | 2 | 0.3 | 52.8 | 4.2 | 52.7 | 15.1 | 357.1 | 0 | 0.4 | 0 | 64.1 | 2 | 19.3 | 2 |
| vp8_synthetic_1080p.webm | 8 | 0.2 | 65.5 | 4.3 | 61.8 | 20.1 | 285.1 | 0 | 0.4 | 0 | 0.3 | 2 | 19.3 | 8 |
| vp8_noisy_1080p.webm | 1 | 0.5 | 36.6 | 3.9 | 36.2 | 175.2 | 614.4 | 0 | 0.4 | 0 | 161.9 | 2 | 20.9 | 0 |
| vp8_noisy_1080p.webm | 2 | 0.5 | 40.8 | 4.2 | 40.0 | 189.1 | 562.6 | 0 | 0.4 | 0 | 68.5 | 2 | 20.9 | 2 |
| vp8_noisy_1080p.webm | 8 | 0.5 | 46.3 | 4.8 | 45.4 | 203.3 | 512.5 | 0 | 0.4 | 0 | 6.1 | 2 | 20.9 | 8 |
| vp9_synthetic_1080p.webm | 1 | 0.3 | 28.7 | 4.2 | 30.0 | 41.3 | 689.9 | 0 | 6.7 | 0 | 523.9 | 2 | 22.4 | 0 |
| vp9_synthetic_1080p.webm | 2 | 0.2 | 50.0 | 4.4 | 49.2 | 27.1 | 393.4 | 0 | 0.5 | 0 | 103.1 | 2 | 22.4 | 2 |
| vp9_synthetic_1080p.webm | 8 | 0.2 | 87.8 | 4.6 | 79.0 | 16.8 | 234.6 | 0 | 0.4 | 0 | 0.3 | 2 | 22.4 | 8 |
| vp9_noisy_1080p.webm | 1 | 1.0 | 17.0 | 4.2 | 16.3 | 255.1 | 1409.0 | 0 | 554.5 | 0 | 1055.6 | 2 | 24.7 | 0 |
| vp9_noisy_1080p.webm | 2 | 0.8 | 31.3 | 4.1 | 30.3 | 135.4 | 774.0 | 0 | 74.2 | 0 | 354.2 | 2 | 24.7 | 2 |
| vp9_noisy_1080p.webm | 8 | 0.6 | 50.4 | 4.6 | 48.3 | 78.5 | 466.2 | 0 | 32.4 | 0 | 89.3 | 2 | 24.8 | 8 |
| vp9_synthetic_1080p.mp4 | 1 | 0.3 | 29.8 | 4.1 | 29.7 | 38.5 | 650.1 | 0 | 0.0 | 0 | 466.7 | 2 | 22.4 | 0 |
| vp9_synthetic_1080p.mp4 | 2 | 0.2 | 50.8 | 4.3 | 49.3 | 27.0 | 397.1 | 0 | 0.0 | 0 | 98.6 | 2 | 22.4 | 2 |
| vp9_synthetic_1080p.mp4 | 8 | 0.2 | 87.1 | 4.5 | 81.1 | 17.9 | 221.5 | 0 | 0.1 | 0 | 0.1 | 2 | 22.4 | 8 |
| ffv1_synthetic_1080p.mkv | 1 | 8.8 | 20.6 | 4.5 | 19.8 | 48.0 | 96.4 | 0 | 478.7 | 0 | 948.6 | 2 | 12.3 | 0 |
| ffv1_synthetic_1080p.mkv | 2 | 8.3 | 35.5 | 4.4 | 35.0 | 30.1 | 55.5 | 0 | 0.4 | 0 | 342.0 | 2 | 12.3 | 2 |
| ffv1_synthetic_1080p.mkv | 8 | 8.8 | 55.6 | 4.6 | 49.8 | 19.0 | 34.6 | 0 | 0.4 | 0 | 66.7 | 2 | 12.3 | 4 |
| ffv1_noisy_1080p.mkv | 1 | 167.7 | 6.6 | 4.4 | 6.4 | 151.1 | 316.6 | 0 | 3650.1 | 0 | 4057.8 | 2 | 16.9 | 0 |
| ffv1_noisy_1080p.mkv | 2 | 171.0 | 11.9 | 4.4 | 10.9 | 93.1 | 188.2 | 0 | 1617.1 | 0 | 2183.2 | 2 | 16.9 | 2 |
| ffv1_noisy_1080p.mkv | 8 | 170.3 | 17.0 | 4.8 | 16.6 | 60.0 | 112.7 | 0 | 716.8 | 0 | 1290.4 | 2 | 16.9 | 4 |

## Targets

| Dataset | Target | Rate | Workers | Decode fps | End-to-end fps | Dropped | Late ms | Verdict |
|---|---|---|---|---|---|---|---|---|
| raw_synthetic_480p.y4m | 480p30 minimum | 30 | 1 | 16303.64 | 797.70 | 0 | 0.1 | met |
| mjpeg_synthetic_480p.avi | 480p30 minimum | 30 | 1 | 101.63 | 93.48 | 0 | 0.1 | met |
| mjpeg_noisy_480p.avi | 480p30 minimum | 30 | 1 | 38.69 | 36.86 | 0 | 0.1 | met |
| vp8_synthetic_480p.webm | 480p30 minimum | 30 | 8 | 244.75 | 248.29 | 0 | 0.4 | met |
| vp8_noisy_480p.webm | 480p30 minimum | 30 | 8 | 209.48 | 210.83 | 0 | 0.5 | met |
| vp9_synthetic_480p.webm | 480p30 minimum | 30 | 8 | 222.42 | 238.70 | 0 | 0.4 | met |
| vp9_noisy_480p.webm | 480p30 minimum | 30 | 2 | 141.43 | 143.34 | 0 | 0.4 | met |
| ffv1_synthetic_480p.mkv | 480p30 minimum | 30 | 1 | 108.35 | 104.81 | 0 | 0.4 | met |
| ffv1_noisy_480p.mkv | 480p30 minimum | 30 | 2 | 33.12 | 32.07 | 0 | 0.4 | met |
| raw_synthetic_720p.y4m | 720p30 desired | 30 | 1 | 7814.89 | 403.23 | 0 | 0.1 | met |
| mjpeg_synthetic_720p.avi | 720p30 desired | 30 | 1 | 44.24 | 43.91 | 0 | 0.2 | met |
| mjpeg_noisy_720p.avi | 720p30 desired | 30 | 1 | 17.24 | 17.01 | 0 | 734.6 | **MISSED** |
| vp8_synthetic_720p.webm | 720p30 desired | 30 | 8 | 120.13 | 116.37 | 0 | 0.4 | met |
| vp8_noisy_720p.webm | 720p30 desired | 30 | 8 | 92.51 | 94.37 | 0 | 0.4 | met |
| vp9_synthetic_720p.webm | 720p30 desired | 30 | 2 | 92.81 | 88.98 | 0 | 0.4 | met |
| vp9_noisy_720p.webm | 720p30 desired | 30 | 8 | 90.57 | 89.12 | 0 | 0.5 | met |
| ffv1_synthetic_720p.mkv | 720p30 desired | 30 | 8 | 119.43 | 108.68 | 0 | 0.5 | met |
| ffv1_noisy_720p.mkv | 720p30 desired | 30 | 8 | 45.16 | 38.45 | 0 | 0.4 | met |
| raw_synthetic_1080p.y4m | 1080p30 primary | 30 | 1 | 3262.67 | 220.73 | 0 | 0.1 | met |
| raw_synthetic_1080p.y4m | 1080p60 optimized | 60 | 1 | 3262.67 | 220.73 | 0 | 0.1 | met |
| mjpeg_synthetic_1080p.avi | 1080p30 primary | 30 | 1 | 22.55 | 22.30 | 0 | 332.0 | **MISSED** |
| mjpeg_synthetic_1080p.avi | 1080p60 optimized | 60 | 1 | 22.55 | 22.30 | 0 | 811.1 | **MISSED** |
| mjpeg_noisy_1080p.avi | 1080p30 primary | 30 | 1 | 8.55 | 8.28 | 0 | 2558.3 | **MISSED** |
| mjpeg_noisy_1080p.avi | 1080p60 optimized | 60 | 1 | 8.55 | 8.28 | 0 | 2932.2 | **MISSED** |
| vp8_synthetic_1080p.webm | 1080p30 primary | 30 | 8 | 65.52 | 61.84 | 0 | 0.4 | met |
| vp8_synthetic_1080p.webm | 1080p60 optimized | 60 | 8 | 65.52 | 61.84 | 0 | 0.3 | met |
| vp8_noisy_1080p.webm | 1080p30 primary | 30 | 8 | 46.31 | 45.43 | 0 | 0.4 | met |
| vp8_noisy_1080p.webm | 1080p60 optimized | 60 | 8 | 46.31 | 45.43 | 0 | 6.1 | **MISSED** |
| vp9_synthetic_1080p.webm | 1080p30 primary | 30 | 8 | 87.76 | 78.99 | 0 | 0.4 | met |
| vp9_synthetic_1080p.webm | 1080p60 optimized | 60 | 8 | 87.76 | 78.99 | 0 | 0.3 | met |
| vp9_noisy_1080p.webm | 1080p30 primary | 30 | 8 | 50.42 | 48.29 | 0 | 32.4 | met |
| vp9_noisy_1080p.webm | 1080p60 optimized | 60 | 8 | 50.42 | 48.29 | 0 | 89.3 | **MISSED** |
| vp9_synthetic_1080p.mp4 | 1080p30 primary | 30 | 8 | 87.14 | 81.08 | 0 | 0.1 | met |
| vp9_synthetic_1080p.mp4 | 1080p60 optimized | 60 | 8 | 87.14 | 81.08 | 0 | 0.1 | met |
| ffv1_synthetic_1080p.mkv | 1080p30 primary | 30 | 8 | 55.57 | 49.78 | 0 | 0.4 | met |
| ffv1_synthetic_1080p.mkv | 1080p60 optimized | 60 | 8 | 55.57 | 49.78 | 0 | 66.7 | **MISSED** |
| ffv1_noisy_1080p.mkv | 1080p30 primary | 30 | 8 | 17.03 | 16.57 | 0 | 716.8 | **MISSED** |
| ffv1_noisy_1080p.mkv | 1080p60 optimized | 60 | 8 | 17.03 | 16.57 | 0 | 1290.4 | **MISSED** |

