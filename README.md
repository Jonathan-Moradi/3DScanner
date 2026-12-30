# 3DScanner

An FPGA hardware accelerator that builds 3D models of real objects by **space carving**: photos taken around an object become silhouettes, and the FPGA carves a 64×64×64 voxel block down to the object's shape, one voxel per clock at 100 MHz.

It works on real hardware today: **take 4 photos with a phone, and a web app on the Raspberry Pi returns a 3D model** carved by the FPGA, ready to download.

<p align="center"><img src="docs/img/carving.gif" alt="A voxel block on a turntable is carved into the shape of a mug, one camera view at a time" width="520"></p>

---

## How it works

1. **Capture.** Four photos around the object, from a phone or from the Raspberry Pi's own camera. A turntable that takes 18 photos by itself is planned.
2. **Outline.** The Pi finds the object in each photo with a ready-made AI model, works out how the camera was held, and sends the FPGA a 128×128 picture with five projection coefficients per photo.
3. **Silhouette.** The FPGA turns each pixel into one bit: object or background.
4. **Carve.** For every voxel in a 64³ block, the FPGA computes where it lands in the photo. If that pixel is background, the voxel cannot be part of the object and is removed.
5. **Result.** After all photos, the voxels that remain form the object's shape (its visual hull). The Pi reads the block back, shows it and saves it as a 3D file.

![Data flow](docs/img/dataflow.svg)

| | |
|---|---|
| **FPGA board** | MicroPhase Z7-Lite, AMD Zynq-7020 (`xc7z020clg400-2`) |
| **Camera and host** | IMX219 camera on a Raspberry Pi 5, linked to the FPGA over SPI |
| **Language and tools** | Verilog-2001, AMD Vivado (synthesis, xsim), Icarus Verilog |
| **Clocks** | 100 MHz core, SPI in its own clock domain |

<p align="center"><img src="docs/img/setup.jpg" alt="The Raspberry Pi 5 with its camera, wired to the Z7-Lite FPGA board, with the scanned box behind them" width="640"></p>
<p align="center"><em>The prototype: Raspberry Pi 5 and camera (left), Z7-Lite FPGA board (right), and the first scanned object behind them.</em></p>

## The scanner app

A web app that runs on the Pi and opens in the browser of a phone or a PC ([`pi/app`](pi/app)). It starts with the Pi, and the FPGA loads its design from its own flash, so a scan needs no PC tools.

![Checking the outlines of four photos, and the finished model with its report](docs/img/app_pc.png)

- **Guided photos:** a view from above shows where to stand, and the live camera view gives placement advice.
- **Nothing is carved before it is checked:** all outlines are shown first. A wrong one can be traced with a pen, and the line snaps to the real edge.
- **Rough sizes are enough:** the app corrects the typed size and the camera angle until the four outlines agree with each other.
- **Every build is checked:** the FPGA's result is compared voxel by voxel with the same carving in software.
- **Export** as STL, 3MF, OBJ, PLY or GLB. Past scans can be reopened and changed.
- **Self-test:** the FPGA builds a simulated mug, and all 262,144 voxels must match.

![On a phone: scanner ready, the photo guide, and tracing an outline](docs/img/app_phone.png)

Built with ready-made parts: [NiceGUI](https://nicegui.io) for the screens, [ISNet](https://github.com/xuebinqin/DIS) and [U²-Net](https://github.com/xuebinqin/U-2-Net) for the outlines, [MobileSAM](https://github.com/ChaoningZhang/MobileSAM) for snapping to edges, and [trimesh](https://trimesh.org) for the file types.

## Modules

| # | Module | What it does | Status |
|---|---|---|---|
| 1 | [`silhouette_extractor`](rtl/silhouette_extractor.v) | RGB888 pixel to mask bit: shift-add luma and threshold, 2-stage pipeline | ✅ Verified, synthesized |
| 2 | [`mask_buffer`](rtl/mask_buffer.v) | Two 128×128 frames in one block RAM (ping-pong), so a new frame never overwrites the one being carved | ✅ Verified, synthesized |
| 3 | [`projection_datapath`](rtl/projection_datapath.v) | Voxel (i, j, k) to pixel (u, v): fixed-point projection with camera tilt, 4-stage pipeline | ✅ Verified, synthesized |
| 4 | [`voxel_grid`](rtl/voxel_grid.v) | 64³ voxel block in 8 BRAM banks: 1-voxel writes on the core clock, 8-voxel reads on the SPI clock | ✅ Verified, synthesized |
| 5 | [`voxel_sweeper`](rtl/voxel_sweeper.v) | Walks all voxels, aligns the pipeline, decides carve or keep | ✅ Verified, synthesized |
| – | [`scanner_core`](rtl/scanner_core.v) | Modules 1–5 wired together: the full 3D core | ✅ Verified, synthesized |
| 6 | [`async_fifo`](rtl/async_fifo.v) | 16-byte FIFO from the SPI clock into the core clock: Gray-code pointers, 2-flop synchronizers, show-ahead reads | ✅ Verified, synthesized |
| 7 | [`spi_slave`](rtl/spi_slave.v) | SPI mode 0 slave on the Pi's clock: receives commands and frames, answers status and grid reads, synchronizes the core's status bits | ✅ Verified, synthesized |
| 8 | [`cmd_decoder`](rtl/cmd_decoder.v) | Turns the Pi's packets into pixels, per-view coefficients (double-buffered) and scan commands; packets framed by chip select, errors flagged for a rescan | ✅ Verified, synthesized |
| 9 | [`scanner_top`](rtl/scanner_top.v) | The full design: SPI link, clock crossing, command decoder and 3D core wired together, plus status and running / finished / error indicators | ✅ Verified, synthesized |
| 10 | [`board_top`](rtl/board_top.v) | The board level: 100 MHz clock from the 50 MHz oscillator (MMCM), reset, SPI pins, status and heartbeat LEDs | ✅ Verified, implemented, running on the board |

## Results

Synthesis on `xc7z020clg400-2`, out-of-context, 100 MHz clock constraint. `board_top` is the exception: its numbers are after place and route, with the real pins. All numbers are from Vivado reports.

| Module | LUT | FF | BRAM | DSP48E1 | WNS at 100 MHz |
|---|---:|---:|---:|---:|---:|
| `silhouette_extractor` | 21 | 13 | 0 | 0 | +7.433 ns |
| `mask_buffer` | 55 | 19 | 1 | 0 | +7.035 ns |
| `projection_datapath` | 25 | 37 | 0 | 7 | +5.300 ns |
| `voxel_grid` | 44 | 16 | 8 | 0 | +7.502 ns |
| `voxel_sweeper` | 22 | 84 | 0 | 0 | +6.928 ns |
| **`scanner_core`** (modules 1–5 together) | **160** | **133** | **9** | **7** | **+5.300 ns** |
| `async_fifo` | 28 | 40 | 0 | 0 | +7.525 ns |
| `spi_slave` | 21 | 44 | 0 | 0 | +18.195 ns (at 25 MHz SCLK) |
| `cmd_decoder` | 218 | 543 | 0 | 0 | +6.929 ns |
| **`scanner_top`** (the full design) | **432** | **762** | **9** | **7** | **+4.884 ns** |
| **`board_top`** (after place and route) | **329** | **794** | **9** | **7** | **+2.687 ns** |
| *Available on the device* | *53,200* | *106,400* | *140* | *220* | |

**Speed**

| | Time | Basis |
|---|---|---|
| Carving one view (262,144 voxels) | 2.6 ms | 1 voxel per clock at 100 MHz |
| Sending one frame over SPI | 41 ms | Measured on the board, 49 KB at 10 MHz |
| Reading the finished model | 27 ms | Measured on the board, 32 KB at 10 MHz |
| Turning, settling and capturing per view | ~0.7 s | Estimate, stepper motor |
| Full scan, 18 views | ~13–15 s | Estimate. The motor sets the pace; the FPGA is busy about 0.5% of the time |

**First scan on real hardware**

A Raspberry Pi 5 sent the 18 synthetic mug photos from the `scanner_top` testbench to the board over SPI and read the model back ([`pi/scan_test.py`](pi/scan_test.py)).

| SPI clock | Send and carve 18 views | Read the model | Voxels left | Different from simulation |
|---|---:|---:|---:|---:|
| 5 MHz | 1.44 s | 53 ms | 37,910 | 0 of 262,144 |
| 10 MHz | 0.74 s | 27 ms | 37,910 | 0 of 262,144 |

The wiring was first checked with 120 photo-sized packets of random data at 1 to 10 MHz, with no errors ([`pi/link_test.py`](pi/link_test.py)). On jumper wires the Pi's default pin drive disturbed the chip select line, so both programs set the gentlest drive strength, and the wires are kept apart.

**First scan of a real object**

A 5 × 5 × 3 cm plastic box, photographed by the Pi camera from its four sides and turned by hand, then carved by the FPGA ([`pi/box_scan.py`](pi/box_scan.py)).

![Photo of the box, its outline, and the 3D model carved by the FPGA](docs/img/box_scan.png)

**[Open the scanned model in 3D](docs/box_scan.stl)** (GitHub shows it in an interactive viewer)

| | |
|---|---|
| Photos | 4, one per side |
| Send and carve | 0.16 s at 10 MHz |
| Read the model | 27 ms |
| Voxels in the model | 70,137 |
| Different from the same carving in software | 0 of 262,144 |
| Model size, scaled to the box's 5 cm width | 5.2 × 5.2 × 3.4 cm |

The box has a clear lid and stood in front of a light wall, so brightness alone could not separate it from the background. For this scan the Pi found the outlines with OpenCV and the FPGA did the carving. The camera was also close enough to see the top of the lid, which makes the model slightly too tall and slopes the lid's edges.

**Scan from four phone photos**

The same box, photographed by hand with a phone: front, right corner, right side and back corner. The Pi found the outlines by itself, and one general program ([`pi/app/scan.py`](pi/app/scan.py)) handled the rest.

**[Open the scanned model in 3D](docs/phone_scan.stl)**

| | |
|---|---|
| Photos | 4, hand-held ([`pi/photos`](pi/photos)) |
| Finding the outlines | 39.4 s, on the Pi |
| Send and carve | 0.24 s at 10 MHz |
| Read the model | 27 ms |
| Voxels in the model | 62,333 |
| Different from the same carving in software | 0 of 262,144 |
| Model size | 5.3 × 5.2 × 2.8 cm (the box is about 5 × 5 × 3 cm) |

What the photos taught:

- **Which angles matter more than how many.** With a level camera, the front and the back show the same outline, only mirrored. Spreading four photos over half a turn instead of a full turn cut the extra volume on a simulated mug from 51% to 27%.
- **Camera tilt must be modelled.** Photos taken from about 30° above first came out as a pyramid. The Pi now estimates the tilt from the outlines, and the FPGA needed no change, because its projection already takes tilt coefficients for each photo.
- **Distance matters.** The projection has no perspective, so photos taken from very close lose real material: 6% at 20 cm against 1% at 1 m on a simulated box.

**Known limits:** outlines cannot show hollows or holes, so the inside of a mug stays filled. A voxel is almost 1 mm on this box, so slanted surfaces look stepped.

## Verification

Each module has a self-checking Verilog testbench, run in the Vivado simulator (xsim). The testbench drives the module, works out the expected output itself, compares every result automatically and ends with `TEST PASSED` or `TEST FAILED`.

| Module | What the testbench covers | Result |
|---|---|---|
| `silhouette_extractor` | Random pixels at several thresholds, inverted mode, gaps between pixels, threshold edge values, reset during a stream | Passed, 13,252 pixels |
| `mask_buffer` | Full frames written and read back, one frame written while the other is read, both banks full, a dropped frame, a new frame starting mid-frame, clear | Passed |
| `projection_datapath` | Hand-checkable cases, every voxel of one view, samples from all 18 views, rounding at the image edges, extreme coefficients | Passed, 301,677 voxels |
| `voxel_grid` | Clear, single-voxel addressing, a carved sphere read back in full, reading on a separate slower clock, reset during a clear | Passed |
| `voxel_sweeper` | Wired to the real modules 2–4: one view and two back-to-back views checked voxel by voxel, start held off during a grid clear, reset mid-sweep | Passed |
| `scanner_core` | Full 18-view scans of three synthetic objects (a mug, an upright ring, an off-center sphere): the carved grid is compared voxel by voxel with a reference model, no real voxel may be lost, and the result is exported as a `.ply` 3D file | Passed |
| `async_fifo` | Three clock ratios (slow writer, slow reader, nearly equal clocks): random traffic with every byte checked in order on every read clock, filling to full, draining to empty, reset during traffic; written so the result is identical in every simulator. Clock-crossing report (Vivado `report_cdc`): all 10 crossings safe | Passed |
| `spi_slave` | The testbench acts as the Raspberry Pi at 10 and 25 MHz: forwarded commands checked byte by byte, all 16 status values, a full 32,768-byte grid read, chip select released mid-byte, back-to-back transactions, reset during a transfer, and MISO only changing on the falling edge | Passed |
| `cmd_decoder` | Every command and every output: full frames pixel by pixel, both coefficient sets including minimum and maximum values, START_SCAN waiting for the core to be idle, frames cut short, packets too long, unknown commands, empty packets, a reset mid-frame; written so the result is identical in every simulator | Passed |
| `scanner_top` | A complete scan with the testbench acting as the Raspberry Pi, bit by bit over SPI: 18 photos sent, the model carved, read back and compared voxel by voxel with the reference model (0 differences), then exported as a `.ply` 3D file. Also a bad command, a grid read cut off at the last byte, a forced overflow and a second scan start. Clock crossings (Vivado `report_cdc`): every path between the two clocks reviewed and constrained | Passed |
| `board_top` | Simulated with the Xilinx clock model: 100 MHz clock, reset held until the clock is stable, reset button, all LED patterns, status byte through the pins, MISO released when chip select is high. **On the board:** programmed over JTAG; heartbeat LED at the expected rate (15 blinks in 10 s), reset button and idle state correct; boots from its own flash; full 18-view scans over SPI match the simulation voxel for voxel | Passed |

## Roadmap

**Phase 1: FPGA design (simulation and synthesis)**

- [x] Architecture, interfaces and clocking
- [x] Silhouette extractor
- [x] Mask buffer
- [x] Projection datapath
- [x] Voxel grid
- [x] Voxel sweeper
- [x] **Milestone A:** the 3D core end to end in simulation, carved model exported as a 3D file
- [x] Async FIFO (clock-domain crossing)
- [x] SPI slave
- [x] Command decoder
- [x] **Milestone B:** the full design, with the testbench acting as the Raspberry Pi
- [x] Board top level: clock generation, pin constraints, implementation and timing closure

**Phase 2: Hardware**

- [x] First bitstream running on the Z7-Lite (clock, reset, LEDs)
- [x] Starts from the on-board flash at power-up, no PC needed ([how it boots](boot/README.md))
- [x] Raspberry Pi SPI link: full scan on the board, identical to the simulation
- [x] First scan of a real object: 4 camera photos, turned by hand
- [x] Outlines found automatically, without a special background
- [x] Scan from four hand-held phone photos
- [x] Web app on the Pi: guided photos, outline check, 3D view, file export
- [ ] Use the app away from home *(next)*
- [ ] Turntable with a stepper motor: 18 photos with one press

## Repository layout

```
rtl/          synthesizable Verilog
tb/           self-checking testbenches
constraints/  timing constraints
pi/           Raspberry Pi link tests and first scan (Python)
pi/app/       the scanner app
boot/         starting from the on-board flash
docs/         images and the scanned models
```

## Install the app

On a Raspberry Pi 5 with SPI enabled, wired to the FPGA board:

```
sudo apt install python3-opencv python3-skimage python3-spidev
python3 -m venv --system-site-packages ~/tools
~/tools/bin/python -m pip install onnxruntime
git clone https://github.com/Jonathan-Moradi/3DScanner.git
bash 3DScanner/pi/app/install.sh
```

The installer downloads the two outline models (183 MB). The edge-snapping model is made on a PC with [`export_mobile_sam.py`](pi/app/export_mobile_sam.py); without it, a traced line stays as drawn. The app has no password, so keep it on a private network.

## Simulate a module

With Icarus Verilog:

```
iverilog -g2001 -o sim rtl/voxel_grid.v tb/voxel_grid_tb.v
vvp sim
```

In Vivado, add `rtl/<module>.v` as a design source and `tb/<module>_tb.v` as a simulation source, then run behavioral simulation to the end (`run all`). Each testbench ends with `TEST PASSED` or `TEST FAILED`.
