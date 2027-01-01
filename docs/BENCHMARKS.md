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

- Date: 2027-01-01 13:17:54 UTC
- Machine: AMD Ryzen 7 7840U w/ Radeon  780M Graphics, 16 logical CPUs, 32045224 kB memory
- Operating system: TUXEDO OS, kernel 7.0.0-113043-tuxedo
- Power: mains unknown, platform profile unknown, governor powersave, energy preference balance_performance
- Load average: 12.93 11.18 8.65 2/2161 16197 before, 2.71 2.19 2.71 1/2130 115444 after
- Compiler: 15.2.0
- Build: release (library switches: -O2 -gnatA -gnat2022 -gnatyM120 -gnata -gnato -gnatVa -gnatwa -gnatwe -gnaty3 -gnatya -gnatyb -gnatyc -gnatye -gnatyf -gnatyh -gnatyi -gnatyk -gnatyl -gnatyn -gnatyp -gnatyr -gnatyt -gnatyx -g -gnatn -mtune=generic -march=x86-64)
- Runs per measurement: 5 (warm-up 1)
- Other programs: every run was watched in steps of 5 s; those in which they used more than 2.5 processors were repeated (3); at most 2.5 in the runs that count
- Worker counts: 1,2,8
- Limits: defaults with Max_Workers 8 and Max_Session_Memory 1024.0 MiB

## Results

| Dataset | Workers | Demux ms | Decode fps | Render ms/frame | End-to-end fps | First frame ms | Seek ms | Dropped 1x | Late 1x ms | Dropped 2x | Late 2x ms | Queue peak | Memory peak MiB | Parallel parts |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| raw_synthetic_480p.y4m | 1 | 2.2 | 21318.9 | 1.1 | 974.8 | 0.6 | 0.6 | 0 | 0.0 | - | - | 3 | 3.6 | 0 |
| mjpeg_synthetic_480p.avi | 1 | 0.3 | 205.9 | 1.0 | 196.8 | 5.8 | 10.5 | 0 | 0.1 | - | - | 2 | 12.8 | 0 |
| mjpeg_synthetic_480p.avi | 2 | 0.3 | 385.4 | 1.0 | 356.2 | 6.6 | 4.9 | 0 | 0.1 | - | - | 3 | 32.1 | 2 |
| mjpeg_synthetic_480p.avi | 8 | 0.3 | 1545.9 | 1.2 | 586.0 | 8.4 | 9.7 | 0 | 0.1 | - | - | 4 | 122.9 | 8 |
| mjpeg_noisy_480p.avi | 1 | 0.9 | 78.9 | 1.0 | 76.2 | 12.8 | 25.2 | 0 | 0.1 | - | - | 2 | 12.6 | 0 |
| mjpeg_noisy_480p.avi | 2 | 0.9 | 154.1 | 1.0 | 144.0 | 13.6 | 13.0 | 0 | 0.1 | - | - | 3 | 32.9 | 2 |
| mjpeg_noisy_480p.avi | 8 | 1.1 | 444.9 | 1.1 | 296.6 | 18.1 | 23.1 | 0 | 0.1 | - | - | 3 | 126.4 | 8 |
| vp8_synthetic_480p.webm | 1 | 0.2 | 222.6 | 1.0 | 220.9 | 3.1 | 87.7 | 0 | 0.4 | - | - | 2 | 3.9 | 0 |
| vp8_synthetic_480p.webm | 2 | 0.3 | 335.2 | 1.1 | 342.4 | 2.9 | 55.1 | 0 | 0.4 | - | - | 2 | 4.0 | 2 |
| vp8_synthetic_480p.webm | 8 | 0.3 | 487.2 | 1.1 | 557.1 | 3.3 | 33.8 | 0 | 0.4 | - | - | 2 | 4.5 | 8 |
| vp8_noisy_480p.webm | 1 | 0.3 | 188.5 | 1.0 | 183.3 | 34.0 | 120.2 | 0 | 0.4 | - | - | 2 | 4.2 | 0 |
| vp8_noisy_480p.webm | 2 | 0.3 | 257.8 | 1.0 | 274.4 | 32.5 | 79.8 | 0 | 0.4 | - | - | 2 | 4.3 | 2 |
| vp8_noisy_480p.webm | 8 | 0.3 | 290.3 | 1.0 | 308.7 | 50.3 | 82.4 | 0 | 0.4 | - | - | 2 | 4.8 | 8 |
| vp9_synthetic_480p.webm | 1 | 0.2 | 154.4 | 1.0 | 152.6 | 7.1 | 133.3 | 0 | 0.4 | - | - | 2 | 4.8 | 0 |
| vp9_synthetic_480p.webm | 2 | 0.2 | 267.1 | 1.0 | 271.0 | 4.7 | 75.7 | 0 | 0.5 | - | - | 2 | 4.8 | 2 |
| vp9_synthetic_480p.webm | 8 | 0.2 | 288.5 | 1.0 | 332.8 | 4.5 | 59.3 | 0 | 0.4 | - | - | 2 | 4.8 | 8 |
| vp9_noisy_480p.webm | 1 | 0.4 | 94.1 | 1.0 | 90.3 | 44.8 | 256.8 | 0 | 4.6 | - | - | 2 | 5.3 | 0 |
| vp9_noisy_480p.webm | 2 | 0.5 | 170.3 | 1.0 | 174.3 | 25.8 | 137.1 | 0 | 0.4 | - | - | 2 | 5.3 | 2 |
| vp9_noisy_480p.webm | 8 | 0.3 | 164.3 | 1.1 | 180.0 | 27.1 | 135.9 | 0 | 0.4 | - | - | 2 | 5.3 | 8 |
| ffv1_synthetic_480p.mkv | 1 | 2.2 | 127.8 | 1.0 | 126.5 | 8.1 | 15.1 | 0 | 0.4 | - | - | 2 | 2.6 | 0 |
| ffv1_synthetic_480p.mkv | 2 | 2.4 | 128.8 | 1.0 | 120.8 | 8.1 | 15.6 | 0 | 0.5 | - | - | 2 | 2.6 | 0 |
| ffv1_synthetic_480p.mkv | 8 | 2.4 | 127.9 | 1.0 | 126.4 | 8.6 | 15.1 | 0 | 0.4 | - | - | 2 | 2.6 | 0 |
| ffv1_noisy_480p.mkv | 1 | 31.1 | 38.3 | 1.0 | 36.8 | 27.6 | 53.8 | 0 | 0.4 | - | - | 2 | 3.5 | 0 |
| ffv1_noisy_480p.mkv | 2 | 31.2 | 39.2 | 1.0 | 37.3 | 26.7 | 55.0 | 0 | 0.4 | - | - | 2 | 3.5 | 0 |
| ffv1_noisy_480p.mkv | 8 | 31.1 | 38.9 | 1.0 | 37.4 | 28.8 | 55.7 | 0 | 0.4 | - | - | 2 | 3.5 | 0 |
| raw_synthetic_720p.y4m | 1 | 3.2 | 12094.6 | 1.7 | 582.2 | 0.4 | 0.5 | 0 | 0.1 | - | - | 3 | 6.6 | 0 |
| mjpeg_synthetic_720p.avi | 1 | 0.5 | 98.1 | 1.6 | 93.3 | 10.1 | 20.2 | 0 | 0.0 | - | - | 2 | 27.5 | 0 |
| mjpeg_synthetic_720p.avi | 2 | 0.4 | 184.2 | 1.7 | 181.8 | 12.0 | 11.1 | 0 | 0.1 | - | - | 3 | 69.5 | 2 |
| mjpeg_synthetic_720p.avi | 8 | 0.5 | 715.4 | 1.9 | 294.6 | 14.9 | 18.8 | 0 | 0.1 | - | - | 3 | 266.1 | 8 |
| mjpeg_noisy_720p.avi | 1 | 1.6 | 35.8 | 1.7 | 34.8 | 28.4 | 58.4 | 0 | 0.1 | - | - | 2 | 27.1 | 0 |
| mjpeg_noisy_720p.avi | 2 | 1.3 | 65.1 | 1.8 | 62.5 | 31.0 | 31.7 | 0 | 0.2 | - | - | 3 | 71.4 | 2 |
| mjpeg_noisy_720p.avi | 8 | 1.5 | 197.3 | 2.0 | 131.7 | 40.9 | 62.4 | 0 | 0.1 | - | - | 3 | 273.9 | 8 |
| vp8_synthetic_720p.webm | 1 | 0.3 | 102.9 | 1.7 | 102.3 | 6.2 | 189.5 | 0 | 0.4 | - | - | 2 | 8.5 | 0 |
| vp8_synthetic_720p.webm | 2 | 0.3 | 161.2 | 1.8 | 162.8 | 5.0 | 116.0 | 0 | 0.4 | - | - | 2 | 8.8 | 2 |
| vp8_synthetic_720p.webm | 8 | 0.2 | 245.6 | 1.9 | 260.0 | 5.4 | 74.3 | 0 | 0.4 | - | - | 2 | 10.8 | 8 |
| vp8_noisy_720p.webm | 1 | 0.3 | 84.4 | 1.7 | 83.8 | 74.5 | 264.4 | 0 | 0.4 | - | - | 2 | 9.2 | 0 |
| vp8_noisy_720p.webm | 2 | 0.3 | 107.4 | 1.9 | 111.0 | 100.7 | 213.6 | 0 | 0.4 | - | - | 2 | 9.5 | 2 |
| vp8_noisy_720p.webm | 8 | 0.3 | 141.9 | 1.9 | 150.5 | 96.5 | 164.6 | 0 | 0.4 | - | - | 2 | 10.2 | 8 |
| vp9_synthetic_720p.webm | 1 | 0.2 | 73.9 | 1.7 | 71.7 | 16.7 | 268.8 | 0 | 0.5 | - | - | 2 | 10.4 | 0 |
| vp9_synthetic_720p.webm | 2 | 0.2 | 129.0 | 1.8 | 123.9 | 9.1 | 151.3 | 0 | 0.4 | - | - | 2 | 10.4 | 2 |
| vp9_synthetic_720p.webm | 8 | 0.2 | 224.5 | 2.0 | 228.6 | 5.8 | 79.4 | 0 | 0.4 | - | - | 2 | 10.4 | 8 |
| vp9_noisy_720p.webm | 1 | 0.3 | 41.7 | 1.7 | 41.3 | 102.7 | 576.9 | 0 | 51.7 | - | - | 2 | 11.4 | 0 |
| vp9_noisy_720p.webm | 2 | 0.3 | 75.4 | 1.9 | 72.8 | 56.4 | 321.0 | 0 | 13.2 | - | - | 2 | 11.4 | 2 |
| vp9_noisy_720p.webm | 8 | 0.3 | 134.3 | 2.0 | 129.3 | 30.7 | 184.5 | 0 | 0.4 | - | - | 2 | 11.5 | 8 |
| ffv1_synthetic_720p.mkv | 1 | 3.7 | 56.1 | 1.8 | 55.2 | 18.2 | 36.1 | 0 | 0.4 | - | - | 2 | 5.6 | 0 |
| ffv1_synthetic_720p.mkv | 2 | 3.8 | 88.1 | 1.9 | 85.5 | 11.8 | 23.2 | 0 | 0.4 | - | - | 2 | 5.6 | 2 |
| ffv1_synthetic_720p.mkv | 8 | 3.5 | 130.5 | 1.8 | 114.2 | 8.3 | 16.3 | 0 | 0.4 | - | - | 2 | 5.6 | 4 |
| ffv1_noisy_720p.mkv | 1 | 66.6 | 16.8 | 1.7 | 16.1 | 61.4 | 121.9 | 0 | 837.8 | - | - | 2 | 7.6 | 0 |
| ffv1_noisy_720p.mkv | 2 | 65.3 | 28.3 | 1.9 | 26.4 | 37.8 | 78.7 | 0 | 128.5 | - | - | 2 | 7.6 | 2 |
| ffv1_noisy_720p.mkv | 8 | 66.5 | 45.7 | 1.9 | 40.8 | 25.0 | 49.0 | 0 | 0.4 | - | - | 2 | 7.6 | 4 |
| raw_synthetic_1080p.y4m | 1 | 6.6 | 4381.1 | 3.9 | 258.4 | 0.7 | 0.9 | 0 | 0.0 | 0 | 0.1 | 3 | 14.8 | 0 |
| mjpeg_synthetic_1080p.avi | 1 | 0.6 | 41.6 | 3.9 | 40.5 | 23.8 | 47.9 | 0 | 0.1 | 0 | 238.5 | 2 | 57.6 | 0 |
| mjpeg_synthetic_1080p.avi | 2 | 0.6 | 74.4 | 4.0 | 69.5 | 28.3 | 26.4 | 0 | 0.1 | 0 | 0.2 | 3 | 153.8 | 2 |
| mjpeg_synthetic_1080p.avi | 8 | 0.6 | 288.4 | 4.8 | 117.7 | 36.8 | 41.4 | 0 | 0.0 | 0 | 0.1 | 3 | 588.6 | 8 |
| mjpeg_noisy_1080p.avi | 1 | 2.8 | 15.4 | 3.9 | 15.0 | 64.7 | 131.0 | 0 | 968.1 | 0 | 1444.1 | 2 | 59.8 | 0 |
| mjpeg_noisy_1080p.avi | 2 | 2.5 | 27.7 | 3.9 | 27.0 | 71.9 | 74.0 | 0 | 90.9 | 0 | 569.6 | 3 | 155.3 | 2 |
| mjpeg_noisy_1080p.avi | 8 | 3.0 | 86.3 | 4.7 | 61.9 | 98.2 | 111.5 | 0 | 0.1 | 0 | 28.5 | 3 | 606.2 | 8 |
| vp8_synthetic_1080p.webm | 1 | 0.3 | 48.7 | 3.7 | 47.8 | 13.8 | 387.6 | 0 | 0.4 | 0 | 126.3 | 2 | 19.3 | 0 |
| vp8_synthetic_1080p.webm | 2 | 0.3 | 84.5 | 3.7 | 85.1 | 9.1 | 213.6 | 0 | 0.4 | 0 | 0.3 | 2 | 19.7 | 2 |
| vp8_synthetic_1080p.webm | 8 | 0.3 | 129.3 | 4.1 | 134.3 | 9.2 | 133.0 | 0 | 0.4 | 0 | 0.2 | 2 | 20.8 | 8 |
| vp8_noisy_1080p.webm | 1 | 0.5 | 38.6 | 3.7 | 38.0 | 160.9 | 581.2 | 0 | 0.4 | 0 | 137.0 | 2 | 20.9 | 0 |
| vp8_noisy_1080p.webm | 2 | 0.5 | 52.2 | 3.8 | 52.2 | 206.9 | 442.7 | 0 | 0.4 | 0 | 0.2 | 2 | 21.2 | 2 |
| vp8_noisy_1080p.webm | 8 | 0.4 | 70.5 | 4.4 | 69.4 | 207.5 | 347.2 | 0 | 0.4 | 0 | 0.3 | 2 | 22.3 | 8 |
| vp9_synthetic_1080p.webm | 1 | 0.3 | 31.2 | 3.9 | 30.9 | 38.4 | 635.1 | 0 | 0.4 | 0 | 438.2 | 2 | 22.4 | 0 |
| vp9_synthetic_1080p.webm | 2 | 0.3 | 57.0 | 4.0 | 54.9 | 20.7 | 348.7 | 0 | 0.4 | 0 | 39.3 | 2 | 22.4 | 2 |
| vp9_synthetic_1080p.webm | 8 | 0.3 | 114.8 | 4.5 | 107.5 | 10.8 | 175.2 | 0 | 0.4 | 0 | 0.3 | 2 | 22.4 | 8 |
| vp9_noisy_1080p.webm | 1 | 0.8 | 18.4 | 3.8 | 18.4 | 228.1 | 1294.6 | 0 | 443.3 | 0 | 920.2 | 2 | 24.7 | 0 |
| vp9_noisy_1080p.webm | 2 | 0.8 | 34.7 | 3.9 | 34.1 | 123.1 | 693.0 | 0 | 67.1 | 0 | 269.2 | 2 | 24.7 | 2 |
| vp9_noisy_1080p.webm | 8 | 0.6 | 61.3 | 4.4 | 59.5 | 74.4 | 398.1 | 0 | 26.5 | 0 | 47.4 | 2 | 24.8 | 8 |
| vp9_synthetic_1080p.mp4 | 1 | 0.3 | 30.5 | 3.9 | 30.2 | 39.5 | 643.7 | 0 | 35.1 | 0 | 474.7 | 2 | 22.4 | 0 |
| vp9_synthetic_1080p.mp4 | 2 | 0.3 | 61.5 | 3.8 | 60.8 | 20.0 | 324.6 | 0 | 0.1 | 0 | 0.1 | 2 | 22.4 | 2 |
| vp9_synthetic_1080p.mp4 | 8 | 0.3 | 122.7 | 4.1 | 120.3 | 9.7 | 158.7 | 0 | 0.1 | 0 | 0.1 | 2 | 22.4 | 8 |
| ffv1_synthetic_1080p.mkv | 1 | 9.4 | 26.4 | 3.7 | 25.3 | 38.3 | 76.4 | 0 | 162.4 | 0 | 646.6 | 2 | 12.3 | 0 |
| ffv1_synthetic_1080p.mkv | 2 | 10.2 | 44.7 | 3.8 | 43.0 | 24.1 | 45.9 | 0 | 0.4 | 0 | 177.0 | 2 | 12.3 | 2 |
| ffv1_synthetic_1080p.mkv | 8 | 10.3 | 65.4 | 3.8 | 59.8 | 16.5 | 32.7 | 0 | 0.4 | 0 | 0.4 | 2 | 12.3 | 4 |
| ffv1_noisy_1080p.mkv | 1 | 139.4 | 7.8 | 3.7 | 7.5 | 134.0 | 263.8 | 0 | 2905.8 | 0 | 3384.2 | 2 | 16.9 | 0 |
| ffv1_noisy_1080p.mkv | 2 | 138.3 | 14.2 | 3.8 | 13.1 | 77.0 | 151.5 | 0 | 1226.8 | 0 | 1717.4 | 2 | 16.9 | 2 |
| ffv1_noisy_1080p.mkv | 8 | 142.7 | 22.4 | 3.8 | 20.0 | 49.2 | 99.2 | 0 | 496.4 | 0 | 969.4 | 2 | 16.9 | 4 |

## Targets

| Dataset | Target | Rate | Workers | Decode fps | End-to-end fps | Dropped | Late ms | Verdict |
|---|---|---|---|---|---|---|---|---|
| raw_synthetic_480p.y4m | 480p30 minimum | 30 | 1 | 21318.86 | 974.83 | 0 | 0.0 | met |
| mjpeg_synthetic_480p.avi | 480p30 minimum | 30 | 8 | 1545.91 | 586.04 | 0 | 0.1 | met |
| mjpeg_noisy_480p.avi | 480p30 minimum | 30 | 8 | 444.90 | 296.58 | 0 | 0.1 | met |
| vp8_synthetic_480p.webm | 480p30 minimum | 30 | 8 | 487.21 | 557.14 | 0 | 0.4 | met |
| vp8_noisy_480p.webm | 480p30 minimum | 30 | 8 | 290.26 | 308.68 | 0 | 0.4 | met |
| vp9_synthetic_480p.webm | 480p30 minimum | 30 | 8 | 288.45 | 332.75 | 0 | 0.4 | met |
| vp9_noisy_480p.webm | 480p30 minimum | 30 | 8 | 164.33 | 180.04 | 0 | 0.4 | met |
| ffv1_synthetic_480p.mkv | 480p30 minimum | 30 | 1 | 127.83 | 126.50 | 0 | 0.4 | met |
| ffv1_noisy_480p.mkv | 480p30 minimum | 30 | 8 | 38.93 | 37.37 | 0 | 0.4 | met |
| raw_synthetic_720p.y4m | 720p30 desired | 30 | 1 | 12094.56 | 582.20 | 0 | 0.1 | met |
| mjpeg_synthetic_720p.avi | 720p30 desired | 30 | 8 | 715.39 | 294.56 | 0 | 0.1 | met |
| mjpeg_noisy_720p.avi | 720p30 desired | 30 | 8 | 197.33 | 131.74 | 0 | 0.1 | met |
| vp8_synthetic_720p.webm | 720p30 desired | 30 | 8 | 245.57 | 259.99 | 0 | 0.4 | met |
| vp8_noisy_720p.webm | 720p30 desired | 30 | 8 | 141.89 | 150.49 | 0 | 0.4 | met |
| vp9_synthetic_720p.webm | 720p30 desired | 30 | 8 | 224.46 | 228.61 | 0 | 0.4 | met |
| vp9_noisy_720p.webm | 720p30 desired | 30 | 8 | 134.26 | 129.27 | 0 | 0.4 | met |
| ffv1_synthetic_720p.mkv | 720p30 desired | 30 | 8 | 130.48 | 114.19 | 0 | 0.4 | met |
| ffv1_noisy_720p.mkv | 720p30 desired | 30 | 8 | 45.70 | 40.82 | 0 | 0.4 | met |
| raw_synthetic_1080p.y4m | 1080p30 primary | 30 | 1 | 4381.07 | 258.38 | 0 | 0.0 | met |
| raw_synthetic_1080p.y4m | 1080p60 optimized | 60 | 1 | 4381.07 | 258.38 | 0 | 0.1 | met |
| mjpeg_synthetic_1080p.avi | 1080p30 primary | 30 | 8 | 288.36 | 117.68 | 0 | 0.0 | met |
| mjpeg_synthetic_1080p.avi | 1080p60 optimized | 60 | 8 | 288.36 | 117.68 | 0 | 0.1 | met |
| mjpeg_noisy_1080p.avi | 1080p30 primary | 30 | 8 | 86.25 | 61.91 | 0 | 0.1 | met |
| mjpeg_noisy_1080p.avi | 1080p60 optimized | 60 | 8 | 86.25 | 61.91 | 0 | 28.5 | **MISSED** |
| vp8_synthetic_1080p.webm | 1080p30 primary | 30 | 8 | 129.34 | 134.32 | 0 | 0.4 | met |
| vp8_synthetic_1080p.webm | 1080p60 optimized | 60 | 8 | 129.34 | 134.32 | 0 | 0.2 | met |
| vp8_noisy_1080p.webm | 1080p30 primary | 30 | 8 | 70.48 | 69.45 | 0 | 0.4 | met |
| vp8_noisy_1080p.webm | 1080p60 optimized | 60 | 8 | 70.48 | 69.45 | 0 | 0.3 | met |
| vp9_synthetic_1080p.webm | 1080p30 primary | 30 | 8 | 114.81 | 107.51 | 0 | 0.4 | met |
| vp9_synthetic_1080p.webm | 1080p60 optimized | 60 | 8 | 114.81 | 107.51 | 0 | 0.3 | met |
| vp9_noisy_1080p.webm | 1080p30 primary | 30 | 8 | 61.34 | 59.50 | 0 | 26.5 | met |
| vp9_noisy_1080p.webm | 1080p60 optimized | 60 | 8 | 61.34 | 59.50 | 0 | 47.4 | **MISSED** |
| vp9_synthetic_1080p.mp4 | 1080p30 primary | 30 | 8 | 122.67 | 120.31 | 0 | 0.1 | met |
| vp9_synthetic_1080p.mp4 | 1080p60 optimized | 60 | 8 | 122.67 | 120.31 | 0 | 0.1 | met |
| ffv1_synthetic_1080p.mkv | 1080p30 primary | 30 | 8 | 65.39 | 59.76 | 0 | 0.4 | met |
| ffv1_synthetic_1080p.mkv | 1080p60 optimized | 60 | 8 | 65.39 | 59.76 | 0 | 0.4 | **MISSED** |
| ffv1_noisy_1080p.mkv | 1080p30 primary | 30 | 8 | 22.43 | 19.96 | 0 | 496.4 | **MISSED** |
| ffv1_noisy_1080p.mkv | 1080p60 optimized | 60 | 8 | 22.43 | 19.96 | 0 | 969.4 | **MISSED** |

