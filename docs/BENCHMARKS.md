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

- Date: 2026-12-25 21:47:43 UTC
- Machine: AMD Ryzen 7 7840U w/ Radeon  780M Graphics, 16 logical CPUs, 32045224 kB memory
- Operating system: TUXEDO OS, kernel 7.0.0-113043-tuxedo
- Power: mains unknown, platform profile unknown, governor powersave, energy preference balance_performance
- Load average: 2.74 4.39 5.53 4/1826 160052 before, 6.25 5.22 4.71 4/1857 193022 after
- Compiler: 15.2.0
- Build: release (library switches: -O2 -gnatA -gnat2022 -gnatyM120 -gnata -gnato -gnatVa -gnatwa -gnatwe -gnaty3 -gnatya -gnatyb -gnatyc -gnatye -gnatyf -gnatyh -gnatyi -gnatyk -gnatyl -gnatyn -gnatyp -gnatyr -gnatyt -gnatyx -g -gnatn -mtune=generic -march=x86-64)
- Runs per measurement: 5 (warm-up 1)
- Worker counts: 1,2,8
- Limits: defaults with Max_Workers 8 and Max_Session_Memory 1024.0 MiB

## Results

| Dataset | Workers | Demux ms | Decode fps | Render ms/frame | End-to-end fps | First frame ms | Seek ms | Dropped 1x | Late 1x ms | Dropped 2x | Late 2x ms | Queue peak | Memory peak MiB | Parallel parts |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| raw_synthetic_480p.y4m | 1 | 3.0 | 16495.7 | 3.0 | 322.2 | 1.4 | 1.2 | 0 | 0.0 | - | - | 3 | 3.0 | 0 |
| mjpeg_synthetic_480p.avi | 1 | 0.3 | 104.5 | 3.2 | 102.4 | 11.1 | 19.7 | 0 | 0.1 | - | - | 2 | 12.8 | 0 |
| mjpeg_noisy_480p.avi | 1 | 1.4 | 39.7 | 3.6 | 39.4 | 27.8 | 50.9 | 0 | 0.1 | - | - | 2 | 12.6 | 0 |
| vp8_synthetic_480p.webm | 1 | 0.1 | 78.9 | 3.1 | 78.2 | 6.6 | 219.3 | 0 | 0.4 | - | - | 2 | 3.9 | 0 |
| vp8_synthetic_480p.webm | 2 | 0.2 | 85.8 | 3.1 | 84.6 | 6.3 | 200.2 | 0 | 0.4 | - | - | 2 | 3.9 | 2 |
| vp8_synthetic_480p.webm | 8 | 0.2 | 92.1 | 3.2 | 89.5 | 5.8 | 177.2 | 0 | 0.5 | - | - | 2 | 4.4 | 8 |
| vp8_noisy_480p.webm | 1 | 0.3 | 117.9 | 3.1 | 113.6 | 40.2 | 187.5 | 0 | 0.4 | - | - | 2 | 4.2 | 0 |
| vp8_noisy_480p.webm | 2 | 0.3 | 139.5 | 3.0 | 137.5 | 40.1 | 160.2 | 0 | 0.4 | - | - | 2 | 4.2 | 2 |
| vp8_noisy_480p.webm | 8 | 0.2 | 163.6 | 3.0 | 150.1 | 40.0 | 143.6 | 0 | 0.5 | - | - | 2 | 4.2 | 8 |
| vp9_synthetic_480p.webm | 1 | 0.2 | 68.9 | 3.2 | 68.3 | 11.7 | 291.4 | 0 | 0.4 | - | - | 2 | 4.8 | 0 |
| vp9_synthetic_480p.webm | 2 | 0.2 | 110.6 | 3.1 | 115.2 | 7.4 | 167.5 | 0 | 0.4 | - | - | 2 | 4.8 | 2 |
| vp9_synthetic_480p.webm | 8 | 0.2 | 106.4 | 3.3 | 107.8 | 8.0 | 177.5 | 0 | 0.4 | - | - | 2 | 4.8 | 7 |
| vp9_noisy_480p.webm | 1 | 0.4 | 57.9 | 3.3 | 56.3 | 49.7 | 392.1 | 0 | 7.3 | - | - | 2 | 5.3 | 0 |
| vp9_noisy_480p.webm | 2 | 0.4 | 95.7 | 3.4 | 98.8 | 27.8 | 224.5 | 0 | 0.4 | - | - | 2 | 5.3 | 2 |
| vp9_noisy_480p.webm | 8 | 0.4 | 90.3 | 3.4 | 90.0 | 30.7 | 242.7 | 0 | 0.4 | - | - | 2 | 5.3 | 7 |
| ffv1_synthetic_480p.mkv | 1 | 2.1 | 87.3 | 3.2 | 85.0 | 12.1 | 22.6 | 0 | 0.4 | - | - | 2 | 2.6 | 0 |
| ffv1_synthetic_480p.mkv | 2 | 2.0 | 86.2 | 3.2 | 84.9 | 12.1 | 22.7 | 0 | 0.4 | - | - | 2 | 2.6 | 0 |
| ffv1_synthetic_480p.mkv | 8 | 2.3 | 88.8 | 3.2 | 84.0 | 12.5 | 22.6 | 0 | 0.4 | - | - | 2 | 2.6 | 0 |
| ffv1_noisy_480p.mkv | 1 | 32.1 | 23.6 | 3.6 | 22.8 | 46.0 | 88.3 | 0 | 315.1 | - | - | 2 | 3.5 | 0 |
| ffv1_noisy_480p.mkv | 2 | 33.7 | 24.1 | 3.5 | 23.1 | 45.5 | 91.5 | 0 | 298.5 | - | - | 2 | 3.5 | 0 |
| ffv1_noisy_480p.mkv | 8 | 32.4 | 23.6 | 3.6 | 22.6 | 43.6 | 82.5 | 0 | 228.1 | - | - | 2 | 3.5 | 0 |
| raw_synthetic_720p.y4m | 1 | 5.3 | 9599.9 | 6.4 | 151.4 | 1.6 | 0.8 | 0 | 0.1 | - | - | 3 | 6.6 | 0 |
| mjpeg_synthetic_720p.avi | 1 | 0.4 | 51.7 | 6.6 | 50.2 | 23.2 | 38.3 | 0 | 0.1 | - | - | 2 | 27.5 | 0 |
| mjpeg_noisy_720p.avi | 1 | 2.5 | 19.5 | 7.4 | 19.2 | 52.6 | 107.0 | 0 | 542.6 | - | - | 2 | 27.1 | 0 |
| vp8_synthetic_720p.webm | 1 | 0.3 | 39.2 | 6.6 | 38.7 | 9.4 | 444.6 | 0 | 0.4 | - | - | 2 | 8.5 | 0 |
| vp8_synthetic_720p.webm | 2 | 0.2 | 42.5 | 6.7 | 41.8 | 10.0 | 399.5 | 0 | 0.4 | - | - | 2 | 8.5 | 2 |
| vp8_synthetic_720p.webm | 8 | 0.2 | 47.0 | 6.9 | 45.1 | 10.8 | 358.6 | 0 | 0.4 | - | - | 2 | 9.9 | 8 |
| vp8_noisy_720p.webm | 1 | 0.4 | 52.8 | 7.1 | 55.9 | 78.8 | 391.9 | 0 | 0.4 | - | - | 2 | 9.2 | 0 |
| vp8_noisy_720p.webm | 2 | 0.4 | 66.0 | 6.8 | 64.3 | 80.3 | 347.6 | 0 | 0.4 | - | - | 2 | 9.2 | 2 |
| vp8_noisy_720p.webm | 8 | 0.3 | 79.9 | 6.9 | 74.9 | 83.1 | 286.2 | 0 | 0.4 | - | - | 2 | 9.2 | 8 |
| vp9_synthetic_720p.webm | 1 | 0.2 | 34.3 | 6.7 | 33.8 | 23.4 | 581.0 | 0 | 0.5 | - | - | 2 | 10.4 | 0 |
| vp9_synthetic_720p.webm | 2 | 0.2 | 55.1 | 7.2 | 55.2 | 14.8 | 357.3 | 0 | 0.4 | - | - | 2 | 10.4 | 2 |
| vp9_synthetic_720p.webm | 8 | 0.2 | 83.6 | 7.1 | 76.8 | 10.2 | 236.7 | 0 | 0.5 | - | - | 2 | 10.4 | 8 |
| vp9_noisy_720p.webm | 1 | 0.4 | 25.5 | 7.4 | 25.1 | 106.6 | 909.9 | 0 | 155.8 | - | - | 2 | 11.4 | 0 |
| vp9_noisy_720p.webm | 2 | 0.4 | 47.6 | 7.4 | 45.5 | 60.9 | 488.7 | 0 | 16.4 | - | - | 2 | 11.4 | 2 |
| vp9_noisy_720p.webm | 8 | 0.5 | 63.7 | 8.2 | 63.1 | 32.7 | 340.7 | 0 | 0.4 | - | - | 2 | 11.5 | 8 |
| ffv1_synthetic_720p.mkv | 1 | 4.3 | 38.3 | 7.4 | 38.5 | 26.4 | 51.1 | 0 | 0.5 | - | - | 2 | 5.6 | 0 |
| ffv1_synthetic_720p.mkv | 2 | 4.3 | 67.3 | 7.4 | 65.0 | 16.0 | 30.3 | 0 | 0.4 | - | - | 2 | 5.6 | 2 |
| ffv1_synthetic_720p.mkv | 8 | 4.0 | 109.5 | 6.9 | 95.7 | 10.1 | 20.3 | 0 | 0.4 | - | - | 2 | 5.6 | 4 |
| ffv1_noisy_720p.mkv | 1 | 70.5 | 10.3 | 8.4 | 9.9 | 101.0 | 200.4 | 0 | 1920.6 | - | - | 2 | 7.6 | 0 |
| ffv1_noisy_720p.mkv | 2 | 70.0 | 19.1 | 8.3 | 17.6 | 56.1 | 112.2 | 0 | 653.1 | - | - | 2 | 7.6 | 2 |
| ffv1_noisy_720p.mkv | 8 | 74.1 | 30.5 | 9.3 | 27.6 | 35.4 | 71.0 | 0 | 70.3 | - | - | 2 | 7.6 | 4 |
| raw_synthetic_1080p.y4m | 1 | 9.3 | 3094.8 | 16.6 | 59.4 | 4.1 | 1.4 | 0 | 0.0 | 0 | 5.3 | 3 | 14.8 | 0 |
| mjpeg_synthetic_1080p.avi | 1 | 0.6 | 20.3 | 16.6 | 19.9 | 48.8 | 97.8 | 0 | 477.6 | 0 | 936.6 | 2 | 57.6 | 0 |
| mjpeg_noisy_1080p.avi | 1 | 4.3 | 7.7 | 18.4 | 7.7 | 138.6 | 260.3 | 0 | 2812.1 | 0 | 3334.1 | 2 | 59.8 | 0 |
| vp8_synthetic_1080p.webm | 1 | 0.2 | 17.7 | 16.9 | 17.7 | 20.9 | 867.8 | 0 | 701.5 | 0 | 1237.1 | 2 | 19.3 | 0 |
| vp8_synthetic_1080p.webm | 2 | 0.2 | 20.9 | 16.7 | 21.7 | 19.8 | 661.2 | 0 | 471.8 | 0 | 888.3 | 2 | 19.3 | 2 |
| vp8_synthetic_1080p.webm | 8 | 0.2 | 23.8 | 16.6 | 22.7 | 28.0 | 622.7 | 0 | 447.0 | 1 | 824.1 | 3 | 25.2 | 8 |
| vp8_noisy_1080p.webm | 1 | 0.4 | 22.8 | 16.1 | 22.3 | 191.8 | 960.7 | 0 | 155.4 | 0 | 657.3 | 2 | 20.9 | 0 |
| vp8_noisy_1080p.webm | 2 | 0.4 | 28.9 | 16.2 | 27.9 | 184.8 | 798.8 | 0 | 5.7 | 0 | 373.7 | 2 | 20.9 | 2 |
| vp8_noisy_1080p.webm | 8 | 0.4 | 33.2 | 17.7 | 30.2 | 208.1 | 687.1 | 0 | 0.4 | 0 | 244.3 | 2 | 20.9 | 8 |
| vp9_synthetic_1080p.webm | 1 | 0.2 | 15.2 | 15.0 | 15.0 | 51.6 | 1316.1 | 0 | 978.2 | 0 | 1465.9 | 2 | 22.4 | 0 |
| vp9_synthetic_1080p.webm | 2 | 0.2 | 24.9 | 15.9 | 23.5 | 32.3 | 786.8 | 0 | 220.3 | 0 | 695.6 | 2 | 22.4 | 2 |
| vp9_synthetic_1080p.webm | 8 | 0.2 | 39.7 | 16.9 | 35.6 | 20.8 | 495.3 | 0 | 0.5 | 0 | 294.5 | 2 | 22.4 | 8 |
| vp9_noisy_1080p.webm | 1 | 0.6 | 11.9 | 16.5 | 11.7 | 244.4 | 1902.6 | 0 | 1335.8 | 0 | 1816.3 | 2 | 24.7 | 0 |
| vp9_noisy_1080p.webm | 2 | 0.6 | 21.3 | 16.4 | 19.8 | 138.9 | 1106.9 | 0 | 367.7 | 0 | 843.7 | 2 | 24.7 | 2 |
| vp9_noisy_1080p.webm | 8 | 0.7 | 33.2 | 17.7 | 31.8 | 76.8 | 649.9 | 0 | 34.8 | 0 | 381.0 | 2 | 24.8 | 8 |
| vp9_synthetic_1080p.mp4 | 1 | 0.2 | 15.2 | 15.0 | 15.0 | 53.8 | 1302.2 | 0 | 970.1 | 0 | 1502.7 | 2 | 22.4 | 0 |
| vp9_synthetic_1080p.mp4 | 2 | 0.2 | 24.2 | 16.5 | 23.7 | 32.7 | 799.7 | 0 | 217.4 | 0 | 745.1 | 2 | 22.4 | 2 |
| vp9_synthetic_1080p.mp4 | 8 | 0.2 | 32.9 | 18.4 | 30.0 | 26.0 | 569.3 | 0 | 0.1 | 0 | 470.7 | 2 | 22.4 | 8 |
| ffv1_synthetic_1080p.mkv | 1 | 8.2 | 16.7 | 16.8 | 16.8 | 60.5 | 116.9 | 0 | 771.4 | 0 | 1255.0 | 2 | 12.3 | 0 |
| ffv1_synthetic_1080p.mkv | 2 | 8.0 | 30.4 | 16.8 | 28.8 | 35.4 | 66.0 | 0 | 23.5 | 0 | 502.9 | 2 | 12.3 | 2 |
| ffv1_synthetic_1080p.mkv | 8 | 8.3 | 47.0 | 17.4 | 40.9 | 21.6 | 41.0 | 0 | 0.4 | 0 | 199.5 | 2 | 12.3 | 4 |
| ffv1_noisy_1080p.mkv | 1 | 164.3 | 4.6 | 19.0 | 4.4 | 228.1 | 445.2 | 0 | 5579.9 | 0 | 5993.0 | 2 | 16.9 | 0 |
| ffv1_noisy_1080p.mkv | 2 | 170.0 | 8.3 | 19.7 | 7.7 | 128.0 | 252.0 | 0 | 2788.7 | 0 | 3251.9 | 2 | 16.9 | 2 |
| ffv1_noisy_1080p.mkv | 8 | 168.0 | 14.1 | 20.9 | 12.2 | 79.1 | 156.7 | 0 | 1402.1 | 0 | 1877.7 | 2 | 16.9 | 4 |

## Targets

| Dataset | Target | Rate | Workers | Decode fps | End-to-end fps | Dropped | Late ms | Verdict |
|---|---|---|---|---|---|---|---|---|
| raw_synthetic_480p.y4m | 480p30 minimum | 30 | 1 | 16495.68 | 322.19 | 0 | 0.0 | met |
| mjpeg_synthetic_480p.avi | 480p30 minimum | 30 | 1 | 104.45 | 102.43 | 0 | 0.1 | met |
| mjpeg_noisy_480p.avi | 480p30 minimum | 30 | 1 | 39.69 | 39.45 | 0 | 0.1 | met |
| vp8_synthetic_480p.webm | 480p30 minimum | 30 | 8 | 92.06 | 89.48 | 0 | 0.5 | met |
| vp8_noisy_480p.webm | 480p30 minimum | 30 | 8 | 163.56 | 150.13 | 0 | 0.5 | met |
| vp9_synthetic_480p.webm | 480p30 minimum | 30 | 2 | 110.63 | 115.19 | 0 | 0.4 | met |
| vp9_noisy_480p.webm | 480p30 minimum | 30 | 2 | 95.72 | 98.83 | 0 | 0.4 | met |
| ffv1_synthetic_480p.mkv | 480p30 minimum | 30 | 1 | 87.27 | 84.98 | 0 | 0.4 | met |
| ffv1_noisy_480p.mkv | 480p30 minimum | 30 | 2 | 24.10 | 23.11 | 0 | 298.5 | **MISSED** |
| raw_synthetic_720p.y4m | 720p30 desired | 30 | 1 | 9599.90 | 151.44 | 0 | 0.1 | met |
| mjpeg_synthetic_720p.avi | 720p30 desired | 30 | 1 | 51.67 | 50.18 | 0 | 0.1 | met |
| mjpeg_noisy_720p.avi | 720p30 desired | 30 | 1 | 19.50 | 19.20 | 0 | 542.6 | **MISSED** |
| vp8_synthetic_720p.webm | 720p30 desired | 30 | 8 | 46.96 | 45.09 | 0 | 0.4 | met |
| vp8_noisy_720p.webm | 720p30 desired | 30 | 8 | 79.94 | 74.86 | 0 | 0.4 | met |
| vp9_synthetic_720p.webm | 720p30 desired | 30 | 8 | 83.59 | 76.83 | 0 | 0.5 | met |
| vp9_noisy_720p.webm | 720p30 desired | 30 | 8 | 63.71 | 63.15 | 0 | 0.4 | met |
| ffv1_synthetic_720p.mkv | 720p30 desired | 30 | 8 | 109.51 | 95.70 | 0 | 0.4 | met |
| ffv1_noisy_720p.mkv | 720p30 desired | 30 | 8 | 30.55 | 27.57 | 0 | 70.3 | **MISSED** |
| raw_synthetic_1080p.y4m | 1080p30 primary | 30 | 1 | 3094.81 | 59.44 | 0 | 0.0 | met |
| raw_synthetic_1080p.y4m | 1080p60 optimized | 60 | 1 | 3094.81 | 59.44 | 0 | 5.3 | **MISSED** |
| mjpeg_synthetic_1080p.avi | 1080p30 primary | 30 | 1 | 20.31 | 19.89 | 0 | 477.6 | **MISSED** |
| mjpeg_synthetic_1080p.avi | 1080p60 optimized | 60 | 1 | 20.31 | 19.89 | 0 | 936.6 | **MISSED** |
| mjpeg_noisy_1080p.avi | 1080p30 primary | 30 | 1 | 7.75 | 7.70 | 0 | 2812.1 | **MISSED** |
| mjpeg_noisy_1080p.avi | 1080p60 optimized | 60 | 1 | 7.75 | 7.70 | 0 | 3334.1 | **MISSED** |
| vp8_synthetic_1080p.webm | 1080p30 primary | 30 | 8 | 23.76 | 22.66 | 0 | 447.0 | **MISSED** |
| vp8_synthetic_1080p.webm | 1080p60 optimized | 60 | 8 | 23.76 | 22.66 | 1 | 824.1 | **MISSED** |
| vp8_noisy_1080p.webm | 1080p30 primary | 30 | 8 | 33.16 | 30.18 | 0 | 0.4 | met |
| vp8_noisy_1080p.webm | 1080p60 optimized | 60 | 8 | 33.16 | 30.18 | 0 | 244.3 | **MISSED** |
| vp9_synthetic_1080p.webm | 1080p30 primary | 30 | 8 | 39.72 | 35.63 | 0 | 0.5 | met |
| vp9_synthetic_1080p.webm | 1080p60 optimized | 60 | 8 | 39.72 | 35.63 | 0 | 294.5 | **MISSED** |
| vp9_noisy_1080p.webm | 1080p30 primary | 30 | 8 | 33.19 | 31.85 | 0 | 34.8 | **MISSED** |
| vp9_noisy_1080p.webm | 1080p60 optimized | 60 | 8 | 33.19 | 31.85 | 0 | 381.0 | **MISSED** |
| vp9_synthetic_1080p.mp4 | 1080p30 primary | 30 | 8 | 32.90 | 29.95 | 0 | 0.1 | **MISSED** |
| vp9_synthetic_1080p.mp4 | 1080p60 optimized | 60 | 8 | 32.90 | 29.95 | 0 | 470.7 | **MISSED** |
| ffv1_synthetic_1080p.mkv | 1080p30 primary | 30 | 8 | 46.99 | 40.87 | 0 | 0.4 | met |
| ffv1_synthetic_1080p.mkv | 1080p60 optimized | 60 | 8 | 46.99 | 40.87 | 0 | 199.5 | **MISSED** |
| ffv1_noisy_1080p.mkv | 1080p30 primary | 30 | 8 | 14.09 | 12.18 | 0 | 1402.1 | **MISSED** |
| ffv1_noisy_1080p.mkv | 1080p60 optimized | 60 | 8 | 14.09 | 12.18 | 0 | 1877.7 | **MISSED** |

