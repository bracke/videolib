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

- Date: 2026-12-26 19:13:03 UTC
- Machine: AMD Ryzen 7 7840U w/ Radeon  780M Graphics, 16 logical CPUs, 32045224 kB memory
- Operating system: TUXEDO OS, kernel 7.0.0-113043-tuxedo
- Power: mains unknown, platform profile unknown, governor powersave, energy preference balance_performance
- Load average: 6.38 6.17 5.72 3/1910 1696429 before, 6.07 6.41 5.39 4/1926 1769465 after
- Compiler: 15.2.0
- Build: release (library switches: -O2 -gnatA -gnat2022 -gnatyM120 -gnata -gnato -gnatVa -gnatwa -gnatwe -gnaty3 -gnatya -gnatyb -gnatyc -gnatye -gnatyf -gnatyh -gnatyi -gnatyk -gnatyl -gnatyn -gnatyp -gnatyr -gnatyt -gnatyx -g -gnatn -mtune=generic -march=x86-64)
- Runs per measurement: 5 (warm-up 1)
- Worker counts: 1,2,8
- Limits: defaults with Max_Workers 8 and Max_Session_Memory 1024.0 MiB

## Results

| Dataset | Workers | Demux ms | Decode fps | Render ms/frame | End-to-end fps | First frame ms | Seek ms | Dropped 1x | Late 1x ms | Dropped 2x | Late 2x ms | Queue peak | Memory peak MiB | Parallel parts |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| raw_synthetic_480p.y4m | 1 | 2.8 | 19286.4 | 1.0 | 872.0 | 1.2 | 1.1 | 0 | 0.1 | - | - | 3 | 3.0 | 0 |
| mjpeg_synthetic_480p.avi | 1 | 0.3 | 188.9 | 1.1 | 177.9 | 7.5 | 11.9 | 0 | 0.1 | - | - | 2 | 12.8 | 0 |
| mjpeg_synthetic_480p.avi | 2 | 0.3 | 335.1 | 1.2 | 319.3 | 7.0 | 7.2 | 0 | 0.1 | - | - | 3 | 32.1 | 2 |
| mjpeg_synthetic_480p.avi | 8 | 0.7 | 1525.5 | 1.6 | 426.7 | 13.7 | 12.8 | 0 | 0.1 | - | - | 3 | 122.9 | 8 |
| mjpeg_noisy_480p.avi | 1 | 1.2 | 69.8 | 1.1 | 68.3 | 15.8 | 29.8 | 0 | 0.1 | - | - | 2 | 12.6 | 0 |
| mjpeg_noisy_480p.avi | 2 | 1.2 | 124.9 | 1.3 | 117.0 | 16.9 | 16.8 | 0 | 0.1 | - | - | 3 | 32.9 | 2 |
| mjpeg_noisy_480p.avi | 8 | 1.3 | 377.7 | 1.3 | 260.4 | 18.8 | 26.8 | 0 | 0.1 | - | - | 4 | 126.4 | 8 |
| vp8_synthetic_480p.webm | 1 | 0.2 | 195.7 | 1.2 | 195.0 | 3.9 | 101.1 | 0 | 0.4 | - | - | 2 | 3.9 | 0 |
| vp8_synthetic_480p.webm | 2 | 0.2 | 200.5 | 1.2 | 206.1 | 4.4 | 93.9 | 0 | 0.4 | - | - | 2 | 3.9 | 2 |
| vp8_synthetic_480p.webm | 8 | 0.2 | 239.7 | 1.1 | 243.2 | 4.3 | 78.4 | 0 | 0.5 | - | - | 2 | 3.9 | 8 |
| vp8_noisy_480p.webm | 1 | 0.3 | 160.6 | 1.2 | 154.1 | 44.8 | 138.4 | 0 | 0.5 | - | - | 2 | 4.2 | 0 |
| vp8_noisy_480p.webm | 2 | 0.2 | 186.8 | 1.1 | 183.7 | 41.9 | 123.7 | 0 | 0.4 | - | - | 2 | 4.2 | 2 |
| vp8_noisy_480p.webm | 8 | 0.3 | 208.7 | 1.1 | 202.7 | 41.3 | 112.5 | 0 | 0.4 | - | - | 2 | 4.2 | 8 |
| vp9_synthetic_480p.webm | 1 | 0.2 | 144.1 | 1.1 | 141.4 | 9.8 | 144.5 | 0 | 0.4 | - | - | 2 | 4.8 | 0 |
| vp9_synthetic_480p.webm | 2 | 0.2 | 211.1 | 1.2 | 210.2 | 7.0 | 91.2 | 0 | 0.4 | - | - | 2 | 4.8 | 2 |
| vp9_synthetic_480p.webm | 8 | 0.2 | 221.9 | 1.2 | 226.3 | 6.6 | 85.5 | 0 | 0.4 | - | - | 2 | 4.8 | 7 |
| vp9_noisy_480p.webm | 1 | 0.4 | 88.6 | 1.1 | 85.8 | 50.1 | 266.9 | 0 | 6.2 | - | - | 2 | 5.3 | 0 |
| vp9_noisy_480p.webm | 2 | 0.4 | 142.9 | 1.2 | 141.0 | 30.4 | 165.5 | 0 | 0.5 | - | - | 2 | 5.3 | 2 |
| vp9_noisy_480p.webm | 8 | 0.3 | 135.3 | 1.3 | 136.7 | 29.5 | 165.9 | 0 | 0.4 | - | - | 2 | 5.3 | 7 |
| ffv1_synthetic_480p.mkv | 1 | 2.3 | 114.4 | 1.0 | 108.7 | 10.4 | 18.3 | 0 | 0.4 | - | - | 2 | 2.6 | 0 |
| ffv1_synthetic_480p.mkv | 2 | 1.8 | 111.6 | 1.1 | 100.0 | 10.6 | 17.7 | 0 | 0.4 | - | - | 2 | 2.6 | 0 |
| ffv1_synthetic_480p.mkv | 8 | 2.0 | 101.7 | 1.2 | 100.8 | 10.8 | 19.0 | 0 | 0.5 | - | - | 2 | 2.6 | 0 |
| ffv1_noisy_480p.mkv | 1 | 32.4 | 34.6 | 1.1 | 31.6 | 31.9 | 59.4 | 0 | 0.5 | - | - | 2 | 3.5 | 0 |
| ffv1_noisy_480p.mkv | 2 | 30.9 | 36.4 | 1.0 | 34.9 | 29.4 | 56.9 | 0 | 0.4 | - | - | 2 | 3.5 | 0 |
| ffv1_noisy_480p.mkv | 8 | 32.0 | 33.5 | 1.1 | 31.9 | 32.1 | 61.4 | 0 | 0.4 | - | - | 2 | 3.5 | 0 |
| raw_synthetic_720p.y4m | 1 | 4.7 | 11504.8 | 1.8 | 505.6 | 1.4 | 0.7 | 0 | 0.1 | - | - | 3 | 6.6 | 0 |
| mjpeg_synthetic_720p.avi | 1 | 0.7 | 94.4 | 1.7 | 89.5 | 14.7 | 21.7 | 0 | 0.1 | - | - | 2 | 27.5 | 0 |
| mjpeg_synthetic_720p.avi | 2 | 0.7 | 177.8 | 1.8 | 159.7 | 15.0 | 12.2 | 0 | 0.1 | - | - | 3 | 69.5 | 2 |
| mjpeg_synthetic_720p.avi | 8 | 0.5 | 770.0 | 2.3 | 263.8 | 18.2 | 19.5 | 0 | 0.1 | - | - | 4 | 266.1 | 8 |
| mjpeg_noisy_720p.avi | 1 | 2.5 | 32.5 | 1.9 | 31.4 | 31.6 | 58.4 | 0 | 0.1 | - | - | 2 | 27.1 | 0 |
| mjpeg_noisy_720p.avi | 2 | 2.6 | 63.9 | 2.0 | 60.2 | 33.9 | 32.6 | 0 | 0.1 | - | - | 3 | 70.1 | 2 |
| mjpeg_noisy_720p.avi | 8 | 2.6 | 188.6 | 2.1 | 128.8 | 51.1 | 54.2 | 0 | 0.1 | - | - | 4 | 273.9 | 8 |
| vp8_synthetic_720p.webm | 1 | 0.2 | 103.2 | 1.7 | 100.6 | 9.2 | 191.9 | 0 | 0.4 | - | - | 2 | 8.5 | 0 |
| vp8_synthetic_720p.webm | 2 | 0.2 | 117.3 | 1.8 | 111.1 | 9.6 | 169.8 | 0 | 0.4 | - | - | 2 | 8.5 | 2 |
| vp8_synthetic_720p.webm | 8 | 0.2 | 123.4 | 2.0 | 120.3 | 11.4 | 155.4 | 0 | 0.4 | - | - | 2 | 8.5 | 8 |
| vp8_noisy_720p.webm | 1 | 0.4 | 77.9 | 1.9 | 78.8 | 79.2 | 269.2 | 0 | 0.4 | - | - | 2 | 9.2 | 0 |
| vp8_noisy_720p.webm | 2 | 0.4 | 97.2 | 1.8 | 95.7 | 77.9 | 236.7 | 0 | 0.4 | - | - | 2 | 9.2 | 2 |
| vp8_noisy_720p.webm | 8 | 0.3 | 109.0 | 1.9 | 103.8 | 81.5 | 212.6 | 0 | 0.4 | - | - | 2 | 9.2 | 8 |
| vp9_synthetic_720p.webm | 1 | 0.2 | 68.4 | 1.9 | 69.0 | 17.0 | 273.8 | 0 | 0.5 | - | - | 2 | 10.4 | 0 |
| vp9_synthetic_720p.webm | 2 | 0.3 | 116.2 | 1.8 | 118.6 | 11.3 | 161.8 | 0 | 0.4 | - | - | 2 | 10.4 | 2 |
| vp9_synthetic_720p.webm | 8 | 0.2 | 158.9 | 2.0 | 157.6 | 7.6 | 118.1 | 0 | 0.5 | - | - | 2 | 10.4 | 8 |
| vp9_noisy_720p.webm | 1 | 0.3 | 37.9 | 1.9 | 38.3 | 112.1 | 612.1 | 0 | 54.8 | - | - | 2 | 11.4 | 0 |
| vp9_noisy_720p.webm | 2 | 0.4 | 75.0 | 1.8 | 71.1 | 55.8 | 324.0 | 0 | 11.8 | - | - | 2 | 11.4 | 2 |
| vp9_noisy_720p.webm | 8 | 0.4 | 108.4 | 1.9 | 101.8 | 33.1 | 209.0 | 0 | 0.4 | - | - | 2 | 11.5 | 8 |
| ffv1_synthetic_720p.mkv | 1 | 4.9 | 43.4 | 2.1 | 42.7 | 24.5 | 43.4 | 0 | 12.5 | - | - | 2 | 5.6 | 0 |
| ffv1_synthetic_720p.mkv | 2 | 3.9 | 82.6 | 1.8 | 80.0 | 12.6 | 24.2 | 0 | 0.4 | - | - | 2 | 5.6 | 2 |
| ffv1_synthetic_720p.mkv | 8 | 5.2 | 126.3 | 1.7 | 115.3 | 9.5 | 15.5 | 0 | 0.4 | - | - | 2 | 5.6 | 4 |
| ffv1_noisy_720p.mkv | 1 | 70.3 | 16.4 | 1.7 | 15.6 | 67.2 | 126.0 | 0 | 921.7 | - | - | 2 | 7.6 | 0 |
| ffv1_noisy_720p.mkv | 2 | 70.1 | 30.0 | 1.7 | 27.8 | 38.0 | 74.0 | 0 | 62.7 | - | - | 2 | 7.6 | 2 |
| ffv1_noisy_720p.mkv | 8 | 69.5 | 43.2 | 2.0 | 39.7 | 25.5 | 50.0 | 0 | 0.4 | - | - | 2 | 7.6 | 4 |
| raw_synthetic_1080p.y4m | 1 | 11.5 | 4382.0 | 3.9 | 237.3 | 3.7 | 1.7 | 0 | 0.1 | 0 | 0.1 | 3 | 14.8 | 0 |
| mjpeg_synthetic_1080p.avi | 1 | 0.8 | 41.6 | 3.9 | 41.7 | 24.2 | 47.5 | 0 | 0.1 | 0 | 208.5 | 2 | 57.6 | 0 |
| mjpeg_synthetic_1080p.avi | 2 | 0.8 | 82.1 | 3.9 | 77.1 | 26.1 | 25.7 | 0 | 0.1 | 0 | 0.1 | 3 | 153.8 | 2 |
| mjpeg_synthetic_1080p.avi | 8 | 0.8 | 481.5 | 4.5 | 141.3 | 35.2 | 33.5 | 0 | 0.1 | 0 | 0.0 | 3 | 588.6 | 8 |
| mjpeg_noisy_1080p.avi | 1 | 5.0 | 15.8 | 3.9 | 15.6 | 72.0 | 126.3 | 0 | 873.7 | 0 | 1352.1 | 2 | 59.8 | 0 |
| mjpeg_noisy_1080p.avi | 2 | 5.0 | 29.0 | 4.1 | 29.8 | 74.8 | 71.1 | 0 | 89.8 | 0 | 547.3 | 3 | 155.3 | 2 |
| mjpeg_noisy_1080p.avi | 8 | 5.7 | 86.2 | 4.6 | 60.0 | 103.6 | 90.1 | 0 | 0.1 | 0 | 27.3 | 4 | 606.2 | 8 |
| vp8_synthetic_1080p.webm | 1 | 0.4 | 47.6 | 3.8 | 46.7 | 13.7 | 401.0 | 0 | 0.4 | 0 | 137.8 | 2 | 19.3 | 0 |
| vp8_synthetic_1080p.webm | 2 | 0.2 | 56.5 | 4.0 | 54.6 | 15.1 | 347.1 | 0 | 0.5 | 0 | 72.6 | 2 | 19.3 | 2 |
| vp8_synthetic_1080p.webm | 8 | 0.3 | 61.6 | 4.7 | 57.8 | 17.4 | 305.5 | 0 | 0.4 | 0 | 32.7 | 2 | 19.3 | 8 |
| vp8_noisy_1080p.webm | 1 | 0.6 | 30.0 | 4.9 | 29.8 | 210.5 | 741.0 | 0 | 0.4 | 0 | 374.5 | 2 | 20.9 | 0 |
| vp8_noisy_1080p.webm | 2 | 0.6 | 34.6 | 5.1 | 33.6 | 216.2 | 654.5 | 0 | 0.4 | 0 | 159.1 | 2 | 20.9 | 2 |
| vp8_noisy_1080p.webm | 8 | 0.6 | 48.1 | 4.6 | 45.9 | 201.4 | 488.2 | 0 | 0.4 | 0 | 0.3 | 2 | 20.9 | 8 |
| vp9_synthetic_1080p.webm | 1 | 0.3 | 28.9 | 4.3 | 30.2 | 40.9 | 652.8 | 0 | 0.5 | 0 | 543.3 | 2 | 22.4 | 0 |
| vp9_synthetic_1080p.webm | 2 | 0.3 | 48.8 | 4.5 | 45.9 | 24.5 | 428.7 | 0 | 0.4 | 0 | 123.6 | 2 | 22.4 | 2 |
| vp9_synthetic_1080p.webm | 8 | 0.2 | 79.8 | 4.8 | 74.5 | 16.5 | 249.9 | 0 | 0.4 | 0 | 0.3 | 2 | 22.4 | 8 |
| vp9_noisy_1080p.webm | 1 | 0.8 | 17.8 | 4.1 | 18.1 | 233.3 | 1305.2 | 0 | 459.4 | 0 | 951.6 | 2 | 24.7 | 0 |
| vp9_noisy_1080p.webm | 2 | 0.8 | 31.1 | 4.2 | 30.1 | 134.0 | 771.6 | 0 | 70.2 | 0 | 368.0 | 2 | 24.7 | 2 |
| vp9_noisy_1080p.webm | 8 | 0.9 | 50.3 | 4.7 | 47.1 | 78.5 | 481.1 | 0 | 31.4 | 0 | 83.5 | 2 | 24.8 | 8 |
| vp9_synthetic_1080p.mp4 | 1 | 0.3 | 31.5 | 4.0 | 31.1 | 37.4 | 641.1 | 0 | 0.1 | 0 | 425.3 | 2 | 22.4 | 0 |
| vp9_synthetic_1080p.mp4 | 2 | 0.3 | 51.6 | 4.2 | 50.0 | 23.3 | 388.3 | 0 | 0.1 | 0 | 88.9 | 2 | 22.4 | 2 |
| vp9_synthetic_1080p.mp4 | 8 | 0.3 | 68.0 | 5.6 | 62.4 | 22.8 | 312.4 | 0 | 0.0 | 0 | 0.1 | 2 | 22.4 | 8 |
| ffv1_synthetic_1080p.mkv | 1 | 10.6 | 16.1 | 5.5 | 15.9 | 60.6 | 110.9 | 0 | 720.7 | 0 | 1178.9 | 2 | 12.3 | 0 |
| ffv1_synthetic_1080p.mkv | 2 | 10.1 | 23.5 | 5.6 | 24.9 | 34.1 | 75.3 | 0 | 309.1 | 0 | 772.4 | 2 | 12.3 | 2 |
| ffv1_synthetic_1080p.mkv | 8 | 9.5 | 44.6 | 5.0 | 43.7 | 24.6 | 45.6 | 0 | 0.5 | 0 | 256.9 | 2 | 12.3 | 4 |
| ffv1_noisy_1080p.mkv | 1 | 175.3 | 6.5 | 4.5 | 5.3 | 167.6 | 368.8 | 0 | 4431.8 | 0 | 4555.0 | 2 | 16.9 | 0 |
| ffv1_noisy_1080p.mkv | 2 | 184.0 | 11.3 | 4.7 | 10.5 | 95.3 | 192.1 | 0 | 1849.7 | 0 | 2230.7 | 2 | 16.9 | 2 |
| ffv1_noisy_1080p.mkv | 8 | 166.8 | 19.6 | 4.6 | 17.0 | 57.1 | 118.6 | 0 | 757.0 | 0 | 1250.3 | 2 | 16.9 | 4 |

## Targets

| Dataset | Target | Rate | Workers | Decode fps | End-to-end fps | Dropped | Late ms | Verdict |
|---|---|---|---|---|---|---|---|---|
| raw_synthetic_480p.y4m | 480p30 minimum | 30 | 1 | 19286.35 | 871.97 | 0 | 0.1 | met |
| mjpeg_synthetic_480p.avi | 480p30 minimum | 30 | 8 | 1525.51 | 426.69 | 0 | 0.1 | met |
| mjpeg_noisy_480p.avi | 480p30 minimum | 30 | 8 | 377.73 | 260.37 | 0 | 0.1 | met |
| vp8_synthetic_480p.webm | 480p30 minimum | 30 | 8 | 239.68 | 243.21 | 0 | 0.5 | met |
| vp8_noisy_480p.webm | 480p30 minimum | 30 | 8 | 208.67 | 202.66 | 0 | 0.4 | met |
| vp9_synthetic_480p.webm | 480p30 minimum | 30 | 8 | 221.92 | 226.27 | 0 | 0.4 | met |
| vp9_noisy_480p.webm | 480p30 minimum | 30 | 2 | 142.93 | 140.99 | 0 | 0.5 | met |
| ffv1_synthetic_480p.mkv | 480p30 minimum | 30 | 1 | 114.36 | 108.67 | 0 | 0.4 | met |
| ffv1_noisy_480p.mkv | 480p30 minimum | 30 | 2 | 36.45 | 34.93 | 0 | 0.4 | met |
| raw_synthetic_720p.y4m | 720p30 desired | 30 | 1 | 11504.83 | 505.58 | 0 | 0.1 | met |
| mjpeg_synthetic_720p.avi | 720p30 desired | 30 | 8 | 769.96 | 263.82 | 0 | 0.1 | met |
| mjpeg_noisy_720p.avi | 720p30 desired | 30 | 8 | 188.58 | 128.78 | 0 | 0.1 | met |
| vp8_synthetic_720p.webm | 720p30 desired | 30 | 8 | 123.43 | 120.28 | 0 | 0.4 | met |
| vp8_noisy_720p.webm | 720p30 desired | 30 | 8 | 108.98 | 103.85 | 0 | 0.4 | met |
| vp9_synthetic_720p.webm | 720p30 desired | 30 | 8 | 158.87 | 157.56 | 0 | 0.5 | met |
| vp9_noisy_720p.webm | 720p30 desired | 30 | 8 | 108.40 | 101.76 | 0 | 0.4 | met |
| ffv1_synthetic_720p.mkv | 720p30 desired | 30 | 8 | 126.35 | 115.30 | 0 | 0.4 | met |
| ffv1_noisy_720p.mkv | 720p30 desired | 30 | 8 | 43.16 | 39.71 | 0 | 0.4 | met |
| raw_synthetic_1080p.y4m | 1080p30 primary | 30 | 1 | 4381.99 | 237.33 | 0 | 0.1 | met |
| raw_synthetic_1080p.y4m | 1080p60 optimized | 60 | 1 | 4381.99 | 237.33 | 0 | 0.1 | met |
| mjpeg_synthetic_1080p.avi | 1080p30 primary | 30 | 8 | 481.48 | 141.29 | 0 | 0.1 | met |
| mjpeg_synthetic_1080p.avi | 1080p60 optimized | 60 | 8 | 481.48 | 141.29 | 0 | 0.0 | met |
| mjpeg_noisy_1080p.avi | 1080p30 primary | 30 | 8 | 86.20 | 60.02 | 0 | 0.1 | met |
| mjpeg_noisy_1080p.avi | 1080p60 optimized | 60 | 8 | 86.20 | 60.02 | 0 | 27.3 | **MISSED** |
| vp8_synthetic_1080p.webm | 1080p30 primary | 30 | 8 | 61.58 | 57.77 | 0 | 0.4 | met |
| vp8_synthetic_1080p.webm | 1080p60 optimized | 60 | 8 | 61.58 | 57.77 | 0 | 32.7 | **MISSED** |
| vp8_noisy_1080p.webm | 1080p30 primary | 30 | 8 | 48.14 | 45.92 | 0 | 0.4 | met |
| vp8_noisy_1080p.webm | 1080p60 optimized | 60 | 8 | 48.14 | 45.92 | 0 | 0.3 | **MISSED** |
| vp9_synthetic_1080p.webm | 1080p30 primary | 30 | 8 | 79.79 | 74.48 | 0 | 0.4 | met |
| vp9_synthetic_1080p.webm | 1080p60 optimized | 60 | 8 | 79.79 | 74.48 | 0 | 0.3 | met |
| vp9_noisy_1080p.webm | 1080p30 primary | 30 | 8 | 50.29 | 47.06 | 0 | 31.4 | met |
| vp9_noisy_1080p.webm | 1080p60 optimized | 60 | 8 | 50.29 | 47.06 | 0 | 83.5 | **MISSED** |
| vp9_synthetic_1080p.mp4 | 1080p30 primary | 30 | 8 | 68.02 | 62.41 | 0 | 0.0 | met |
| vp9_synthetic_1080p.mp4 | 1080p60 optimized | 60 | 8 | 68.02 | 62.41 | 0 | 0.1 | met |
| ffv1_synthetic_1080p.mkv | 1080p30 primary | 30 | 8 | 44.64 | 43.70 | 0 | 0.5 | met |
| ffv1_synthetic_1080p.mkv | 1080p60 optimized | 60 | 8 | 44.64 | 43.70 | 0 | 256.9 | **MISSED** |
| ffv1_noisy_1080p.mkv | 1080p30 primary | 30 | 8 | 19.57 | 16.99 | 0 | 757.0 | **MISSED** |
| ffv1_noisy_1080p.mkv | 1080p60 optimized | 60 | 8 | 19.57 | 16.99 | 0 | 1250.3 | **MISSED** |

