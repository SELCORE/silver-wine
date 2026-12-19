# arm64-bench

small tools i use to compare arm64 builds. no game files or shaders in here.

- `title-series.sh` - starts the game a few times up to the title screen with different settings and samples cpu, memory and the metal hud log. run it on a **copy** of the launcher's data folder (`cp -cR`), it refuses the real one. the copy needs `metal_hud=1` for fps and `tpshell=0`. give a run 180 s, the thread table and the averages are from +60 to +180 s. Ctrl+C closes the test game
- `title-sum.py <results>` - prints one block per run
- `threadcpu <pid> <seconds> <out>` - cpu per thread name, also catches threads that come and go. no sudo
- `d3d12-draw.exe <n> [gs]` - d3d12 without a window: n pipelines, one draw each, prints the time and a checksum of all pixels. same checksum on two drivers = same picture
- `d3d12-compute.exe <n>` - same idea, only compute pipelines
- `spv-bench <driver.dylib> <folder with .spv> <threads>` - makes a compute pipeline from every file straight on the vulkan driver, no wine. bring your own .spv

build:

    M=<llvm-mingw>/bin/x86_64-w64-mingw32-clang
    $M -O2 d3d12-draw.c -o d3d12-draw.exe; $M -O2 d3d12-compute.c -o d3d12-compute.exe
    clang -O2 threadcpu.c -o threadcpu
    clang -O2 -I<mesa source>/include spv-bench.c -o spv-bench

cut down from the scripts that made the a3/a4 numbers. `title-series.sh` in this form has only run against a fake launcher so far, not the game.
