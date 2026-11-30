# 3DScanner

An FPGA hardware accelerator that builds 3D models of real objects by **space carving**: a camera photographs an object on a turntable, each photo becomes a silhouette, and the FPGA carves a 64×64×64 voxel block down to the object's shape, one voxel per clock at 100 MHz.

**[Interactive project page](https://jonathan-moradi.github.io/3DScanner/)**: the idea, with animations.

> **Status: work in progress.** Phase 1 (FPGA design in simulation and synthesis): 4 of 10 modules verified and synthesized. See the [roadmap](#roadmap).

---

## How it works

1. **Capture.** A Raspberry Pi 5 photographs the object at 18 turntable angles (every 20°), crops the center of the image and scales it to 128×128.
2. **Silhouette.** The FPGA turns each pixel into one bit: object or background.
3. **Carve.** For every voxel in a 64³ block, the FPGA computes where it lands in the photo. If that pixel is background, the voxel cannot be part of the object and is removed.
4. **Result.** After all angles, the voxels that remain form the object's shape (its visual hull). The Pi reads the block back and displays it.

![Data flow](docs/img/dataflow.svg)

| | |
|---|---|
| **FPGA board** | MicroPhase Z7-Lite, AMD Zynq-7020 (`xc7z020clg400-2`) |
| **Camera and host** | IMX219 camera on a Raspberry Pi 5, linked to the FPGA over SPI |
| **Language and tools** | Verilog-2001, AMD Vivado (synthesis, xsim), Icarus Verilog |
| **Clocks** | 100 MHz core, SPI in its own clock domain |

## Modules

| # | Module | What it does | Status |
|---|---|---|---|
| 1 | [`silhouette_extractor`](rtl/silhouette_extractor.v) | RGB888 pixel to mask bit: shift-add luma and threshold, 2-stage pipeline | ✅ Verified, synthesized |
| 2 | [`mask_buffer`](rtl/mask_buffer.v) | Two 128×128 frames in one block RAM (ping-pong), so a new frame never overwrites the one being carved | ✅ Verified, synthesized |
| 3 | [`projection_datapath`](rtl/projection_datapath.v) | Voxel (i, j, k) to pixel (u, v): fixed-point projection with camera tilt, 4-stage pipeline | ✅ Verified, synthesized |
| 4 | [`voxel_grid`](rtl/voxel_grid.v) | 64³ voxel block in 8 BRAM banks: 1-voxel writes on the core clock, 8-voxel reads on the SPI clock | ✅ Verified, synthesized |
| 5 | `voxel_sweeper` | Walks all voxels, aligns the pipeline, decides carve or keep | 🔄 In progress |
| 6 | `async_fifo` | Gray-code FIFO from the SPI clock into the core clock | Planned |
| 7 | `spi_slave` | SPI mode 0 slave, byte in and byte out | Planned |
| 8 | `cmd_parser` | Commands, configuration and per-frame coefficients | Planned |
| 9 | `scanner_top` | Integration of modules 1–8 | Planned |
| 10 | `board_top` | Clock generation, reset synchronizer, pins, implementation | Planned |

## Results

Synthesis on `xc7z020clg400-2`, out-of-context, 100 MHz clock constraint. All numbers are from Vivado reports.

| Module | LUT | FF | BRAM | DSP48E1 | WNS at 100 MHz |
|---|---:|---:|---:|---:|---:|
| `silhouette_extractor` | 21 | 13 | 0 | 0 | +7.433 ns |
| `mask_buffer` | 55 | 19 | 1 | 0 | +7.035 ns |
| `projection_datapath` | 25 | 37 | 0 | 7 | +5.300 ns |
| `voxel_grid` | 44 | 16 | 8 | 0 | +7.502 ns |
| **Total so far** | **145** | **85** | **9** | **7** | |
| *Available on the device* | *53,200* | *106,400* | *140* | *220* | |

**What the numbers show**

- **No multipliers for color.** Luma is `R/4 + G/2 + G/8 + B/8`, built from shifts and adders, which keeps the DSP blocks free for the projection.
- **The read register lives inside the BRAM.** In `mask_buffer` and `voxel_grid`, the registered read output is absorbed into the block RAM's own output register, so it costs no flip-flops.
- **The projection runs inside the DSP blocks.** The code describes 301 register bits. Vivado placed 210 of them inside the DSP48E1 slices (input, multiplier and output registers) and packed the voxel-index delay line into LUT shift registers, leaving 37 flip-flops. The 7 DSPs are 5 multipliers plus 2 adders, chained through the dedicated cascade path (`PCIN`).
- **One BRAM per 32K bits.** Both mask frames fit in one RAMB36. The 262,144-bit voxel grid uses exactly 8.

**Speed**

| | Time | Basis |
|---|---|---|
| Carving one view (262,144 voxels) | 2.6 ms | 1 voxel per clock at 100 MHz |
| Sending one frame over SPI | ~40 ms | Estimate, 49 KB at 10 MHz |
| Turning, settling and capturing per view | ~0.7 s | Estimate, stepper motor |
| Full scan, 18 views | ~13–15 s | Estimate. The motor sets the pace; the FPGA is busy about 0.5% of the time |

## Verification

Every module has a self-checking Verilog testbench that computes the expected result for every input and compares it with the hardware, cycle by cycle. Each testbench is itself checked by **fault injection**: bugs are planted in the RTL one at a time, and the testbench must catch every one.

| Module | What the testbench checks | Faults caught |
|---|---|---|
| `silhouette_extractor` | 13,252 pixels: 5 thresholds, invert, gaps in the valid signal, threshold edges, reset mid-stream | 6 of 6 |
| `mask_buffer` | 6 full frames read back pixel by pixel: ping-pong, both banks full, dropped frame, partial frame, clear | 9 of 9 |
| `projection_datapath` | 301,677 projections, including every voxel of one view: rounding, image edges, extreme coefficients | 7 of 7 |
| `voxel_grid` | The full grid read back 7 times: clear, single-voxel mapping, a carved sphere, a 37 MHz read clock, reset mid-clear | 7 of 7 |

Examples of planted faults: u and v swapped on a memory read (49,152 errors caught), rounding replaced by truncation (142,394), a pipeline one clock short (1,329), a clear that misses its last address (6).

## Roadmap

**Phase 1: FPGA design (simulation and synthesis)**

- [x] Architecture, interfaces and clocking
- [x] Silhouette extractor
- [x] Mask buffer
- [x] Projection datapath
- [x] Voxel grid
- [ ] Voxel sweeper *(in progress)*
- [ ] **Milestone A:** the 3D core end to end in simulation, carved model exported as a 3D file
- [ ] SPI slave, async FIFO and command parser
- [ ] **Milestone B:** the full design, with the testbench acting as the Raspberry Pi
- [ ] Top level, pin constraints, implementation and timing closure

**Phase 2: Hardware**

- [ ] Board bring-up on the Z7-Lite
- [ ] Raspberry Pi camera bridge and SPI link
- [ ] Turntable with a stepper motor
- [ ] First live scan

**Later**

- [ ] Adders-only (incremental) projection, comparing DSP usage before and after

## Repository layout

```
rtl/          synthesizable Verilog
tb/           self-checking testbenches
constraints/  timing constraints
docs/         architecture specification, diagrams and the project page
```

## Simulate a module

With Icarus Verilog:

```
iverilog -g2001 -o sim rtl/voxel_grid.v tb/voxel_grid_tb.v
vvp sim
```

In Vivado, add `rtl/<module>.v` as a design source and `tb/<module>_tb.v` as a simulation source, then run behavioral simulation to the end (`run all`). Each testbench ends with `TEST PASSED` or `TEST FAILED`.

## Design documentation

The full specification, including the SPI protocol, fixed-point formats, clock domains and the decision log, is in [`docs/architecture.md`](docs/architecture.md).
