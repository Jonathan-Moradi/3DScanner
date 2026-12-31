# 3DScanner

An FPGA hardware accelerator that builds 3D models of real objects by **space carving**: photos taken around an object become silhouettes, and the FPGA carves a 64×64×64 voxel block down to the object's shape, one voxel per clock at 100 MHz.

It works on real hardware today: **take 4 photos with a phone, and a [web app](pi/app) on the Raspberry Pi returns a 3D model** carved by the FPGA, ready to download.

<p align="center"><img src="docs/img/carving.gif" alt="A voxel block on a turntable is carved into the shape of a mug, one camera view at a time" width="520"></p>

---

## How it works

1. **Capture.** Four photos around the object, from a phone or from the Raspberry Pi's own camera. A turntable that takes 18 photos by itself is planned.
2. **Outline.** The Pi finds the object in each photo with a ready-made AI model, works out how the camera was held, and sends the FPGA a 128×128 picture with five projection coefficients per photo.
3. **Silhouette.** The FPGA turns each pixel into one bit: object or background.
4. **Carve.** For every voxel in a 64³ block, the FPGA computes where it lands in the photo. If that pixel is background, the voxel cannot be part of the object and is removed.
5. **Result.** After all photos, the voxels that remain form the object's shape (its visual hull). The Pi reads the block back, shows it and saves it as a 3D file.

### The hardware

The Raspberry Pi takes the photos and sends them over SPI to the FPGA board, which carves the 3D model.

![Hardware schematic: camera, Raspberry Pi 5, SPI wiring and the Z7-Lite FPGA board](docs/img/hardware.svg)

### Inside the FPGA

The path of a photo from the SPI link to the finished voxel model. Colors show which clock each module runs on.

![Data flow](docs/img/dataflow.svg)

## Modules

| Module | What it does | LUT&nbsp;/&nbsp;FF | BRAM | DSP | Slack&nbsp;(ns) |
|---|---|---:|---:|---:|---:|
| [`silhouette_extractor`](rtl/silhouette_extractor.v) | Turns each RGB pixel into one bit, object or background. Brightness is computed with shifts and adds, so it needs no multiplier. | 21&nbsp;/&nbsp;13 | 0 | 0 | 7.4 |
| [`mask_buffer`](rtl/mask_buffer.v) | Stores two 128×128 outlines in one block RAM (ping-pong), so a new photo never overwrites the one being carved. | 55&nbsp;/&nbsp;19 | 1 | 0 | 7.0 |
| [`projection_datapath`](rtl/projection_datapath.v) | Finds the pixel where a voxel lands, including camera tilt. Fixed-point math in a 4-stage pipeline. | 25&nbsp;/&nbsp;37 | 0 | 7 | 5.3 |
| [`voxel_grid`](rtl/voxel_grid.v) | Holds the 64³ voxel block in 8 BRAM banks. The core carves one voxel per clock, and the SPI side reads 8 at a time on its own clock. | 44&nbsp;/&nbsp;16 | 8 | 0 | 7.5 |
| [`voxel_sweeper`](rtl/voxel_sweeper.v) | Walks through all 262,144 voxels, keeps each one lined up with its pixel, and decides carve or keep. | 22&nbsp;/&nbsp;84 | 0 | 0 | 6.9 |
| [`scanner_core`](rtl/scanner_core.v) | The five modules above wired together: the full 3D core. | 160&nbsp;/&nbsp;133 | 9 | 7 | 5.3 |
| [`async_fifo`](rtl/async_fifo.v) | Carries bytes safely from the SPI clock to the core clock, using Gray-code pointers and 2-flop synchronizers. | 28&nbsp;/&nbsp;40 | 0 | 0 | 7.5 |
| [`spi_slave`](rtl/spi_slave.v) | The link to the Pi: receives commands and photos, sends back status and the finished model. | 21&nbsp;/&nbsp;44 | 0 | 0 | 18.2* |
| [`cmd_decoder`](rtl/cmd_decoder.v) | Turns the Pi's packets into pixels, camera coefficients and scan commands. Broken packets are flagged as errors. | 218&nbsp;/&nbsp;543 | 0 | 0 | 6.9 |
| [`scanner_top`](rtl/scanner_top.v) | The full design: SPI link, clock crossing, decoder and 3D core, plus the status signals. | 432&nbsp;/&nbsp;762 | 9 | 7 | 4.9 |
| [`board_top`](rtl/board_top.v) | The design on the real board: 100 MHz clock from the 50 MHz oscillator, reset, SPI pins and status LEDs. | **329&nbsp;/&nbsp;794** | **9** | **7** | **2.7** |

Every module passed its own testbench in simulation. The full design was also tested with the testbench acting as the Raspberry Pi, and then on the real board.

<sub>Vivado, `xc7z020clg400-2`, 100 MHz clock. `board_top` is after place and route, the others are synthesized on their own. *At a 25 MHz SPI clock.</sub>

## Results

| Scan on the board | Send and carve | Read the model | Wrong voxels |
|---|---:|---:|---:|
| Simulated mug, 18 views | 0.74 s | 27 ms | 0 of 262,144 |
| Plastic box, 4 photos from the Pi camera | 0.16 s | 27 ms | 0 of 262,144 |
| Plastic box, 4 phone photos | 0.24 s | 27 ms | 0 of 262,144 |

![Photo of the box, its outline, and the 3D model carved by the FPGA](docs/img/box_scan.png)

**Open the scanned models in 3D:** [from the Pi camera](docs/box_scan.stl), [from phone photos](docs/phone_scan.stl)

- **Speed:** carving one photo takes 2.6 ms, one voxel per clock. Sending it over SPI takes 41 ms.
- **Size:** the box is about 5 × 5 × 3 cm, and its model from phone photos came out at 5.3 × 5.2 × 2.8 cm.
- **Limits:** outlines cannot show hollows, so the inside of a mug stays filled. Finding the outlines on the Pi took 39 s for the 4 phone photos.
