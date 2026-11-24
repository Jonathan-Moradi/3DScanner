# 3DScanner — Architecture (Phase 1)

Status: **Approved — Phase 1 baseline**

## 1. What it does
A turntable rotates an object in front of a fixed, slightly tilted camera. For each view angle the
FPGA receives one camera frame, turns it into a black/white silhouette, and "carves" a 64×64×64 voxel
grid: every voxel that projects outside the silhouette is removed. After all views, the voxels that
remain approximate the object's shape (visual hull / space carving).

Phase 1 = all RTL, verified in simulation and synthesized for the target. Phase 2 = Raspberry Pi
software, motor, turntable, wiring, live scanning.

## 2. Target
| Item | Value |
|---|---|
| Board | MicroPhase Z7-Lite 7020 |
| FPGA | `XC7Z020CLG400-2` (53,200 LUT, 106,400 FF, 140 BRAM36, 220 DSP48E1) |
| Board clock (PL) | 50 MHz oscillator |
| I/O | 2× 40-pin headers, 72 GPIO, 3.3 V (`LVCMOS33`) |
| Language | Verilog-2001, RTL and testbenches |
| Tools | AMD Vivado 2026.1, xsim |

## 3. System
```
 Raspberry Pi 5 (Phase 2)                         Z7-Lite FPGA (Phase 1)
 ┌──────────────────────┐     SPI      ┌───────────────────────────────────────────────────────┐
 │ IMX219 camera        │  sclk,mosi,  │ sclk domain │ CDC │            core domain 100 MHz     │
 │ crop center, 128x128 │──cs_n──────► │ spi_rx ───► async_fifo ─► cmd_parser ─► silhouette ─► │
 │ stepper motor        │              │                          │  (config,    _extractor   │
 │ 3D viewer            │ ◄──miso───── │ spi_tx ◄── voxel_grid    │   coeffs)        │         │
 └──────────────────────┘              │   (port B, sclk)  ▲      ▼                  ▼         │
                                       │                   │  voxel_sweeper ◄─ mask_buffer     │
                                       │                   │      │            (ping-pong)    │
                                       │                   │      ▼                 ▲          │
                                       │                   └── projection_datapath ─┘          │
                                       └───────────────────────────────────────────────────────┘
```

### Fixed parameters (all Verilog `parameter`s, so they can change later)
| Parameter | Value | Notes |
|---|---|---|
| Image | 128 × 128, RGB888 | Pi crops the 130° lens center, then downscales |
| Voxel grid | 64³ dense, 1 bit/voxel | 262,144 bits = 32 KB, ~8 BRAM36 |
| Views per scan | 18 (default), 1..36 allowed | 12/18/36 compared in simulation |
| Projection | Orthographic, camera tilted | Coefficients sent per view (see 5.3) |
| Throughput | 1 voxel / core clock | |

## 4. Clocks and resets
| Domain | Source | Frequency | Contents |
|---|---|---|---|
| `clk_core` | MMCM from the 50 MHz oscillator | 100 MHz | Everything except the SPI shift registers |
| `sclk` | SPI clock driven by the Pi | ≤ 20 MHz (v1 target 10 MHz) | SPI shift-in/out, FIFO write side, grid port B |

- **The only crossings:** (1) bytes from SPI into the core through an asynchronous FIFO with
  Gray-coded pointers; (2) grid readback through the second port of a dual-clock BRAM (read only while
  the core is idle, which the protocol guarantees); (3) status bits through 2-FF synchronizers.
- **Resets:** the board button resets the core through a reset synchronizer (async assert, sync
  release). The SPI side is reset by `cs_n` going high, so every transaction starts clean.
- **Constraint:** the two clocks are declared asynchronous (`set_clock_groups -asynchronous`).

## 5. Data path

### 5.1 SPI protocol (Pi is master, SPI mode 0, MSB first)
Every transaction: `cs_n` low → 1 command byte → payload → `cs_n` high.

| Cmd | Name | Payload (Pi → FPGA) | Response (FPGA → Pi) |
|---|---|---|---|
| `0x01` | CONFIG | threshold, invert, number of views | — |
| `0x02` | CLEAR | — | — (sets every voxel to 1, starts a scan) |
| `0x03` | FRAME | view index, 5 coefficients + 2 offsets, 49,152 RGB bytes | — |
| `0x04` | STATUS | — | 1 status byte: busy, buffer free, views done, overflow |
| `0x05` | READ_GRID | — | 32,768 bytes (bit = voxel) |

Exact byte layout is defined in the `cmd_parser` module spec.

### 5.2 Silhouette and frame buffer
- Luma: `Y = (R>>2) + (G>>1) + (G>>3) + (B>>3)` (shifts and adds, no multipliers, max value 252).
- Mask bit = `Y >= threshold`, inverted if `invert = 1` (dark object on light background).
- **Ping-pong buffer:** two 128×128×1 banks. One frame is being carved from bank A while the next
  frame is written into bank B. A new frame never overwrites the frame being carved.

### 5.3 Projection
Voxel `(i, j, k)`, each 0..63, is turned into centered coordinates in half-voxel units:
`X = 2i − 63`, `Y = 2j − 63`, `Z = 2k − 63` (signed, −63..+63; no fractions needed).

```
u = Cu + A1·X + A2·Z
v = Cv + B1·X + B2·Y + B3·Z
```
- `A1, A2, B1, B2, B3` contain the turntable angle, the camera tilt and the scale. `Cu, Cv` place the
  turntable axis in the image. **The Pi computes them once per view and sends them in the FRAME
  header**, so the FPGA has no sine/cosine table and the tilt can be changed without new RTL.
- Formats: coefficients signed 18-bit with 14 fraction bits (range ±8). Offsets signed 25-bit with 14
  fraction bits. Each product is 8 × 18 bits and fits one DSP48E1 (5 DSPs total).
- `u, v` are rounded to the nearest integer pixel.
- **Rule:** a voxel whose `(u, v)` falls outside 0..127 is carved (the object must be fully in view).

### 5.4 Carving
For each view, `voxel_sweeper` walks all 262,144 voxels, one per clock. If the mask bit at `(u, v)` is 0,
it writes 0 to that voxel. Carving only clears bits, so it never needs to read a voxel first, which
avoids read-modify-write hazards.

## 6. Modules (build order)
| # | Module | Domain | Purpose | Own testbench |
|---|---|---|---|---|
| 1 | `silhouette_extractor` | core | RGB → luma → mask bit, 2-stage pipeline | yes |
| 2 | `mask_buffer` | core | Ping-pong 2× 128×128×1 BRAM | yes |
| 3 | `projection_datapath` | core | 5 multiply-adds, rounding, bounds check | yes |
| 4 | `voxel_grid` | core + sclk | 64³ bits, port A clear/carve, port B readback | yes |
| 5 | `voxel_sweeper` | core | FSM, `(i,j,k)` counters, pipeline control | yes |
| — | **Milestone A: 3D core** | core | Modules 1–5 together; frames injected directly as pixels; result exported as a `.ply` 3D file | integration |
| 6 | `async_fifo` | both | Gray-pointer FIFO, sclk → core | yes |
| 7 | `spi_slave` | sclk | Shift in (MOSI) / shift out (MISO), byte strobe | yes |
| 8 | `cmd_parser` | core | Commands, config registers, coefficients, pixel assembly | yes |
| 9 | `scanner_top` | both | Integration of 1–8 | **Milestone B:** testbench acts as the Pi |
| 10 | `board_top` + `.xdc` | — | MMCM, reset synchronizer, pins; full implementation and timing | timing report |

The 3D core comes first: it is the heart of the project, and it produces a visible 3D result early.

## 7. Verification
- Every module has a self-checking Verilog testbench (PASS/FAIL count, mismatches printed with
  coordinates). Every testbench is pre-run and mutation-checked before delivery.
- The full-system check compares against known synthetic shapes visually (decision D4 = C). If results
  look slightly wrong, the fallback is a behavioral reference model in the testbench (D4 = A).
- Testbenches write the carved grid as an ASCII `.ply` point cloud with `$fwrite`, viewable in MeshLab
  or Blender. No other language is needed.

## 8. Expected results (estimates, replaced by measured numbers)
| Metric | Estimate |
|---|---|
| Carve time per view | 262,144 cycles = 2.6 ms at 100 MHz |
| Frame transfer | ~49 KB at 10–20 MHz SPI = 20–40 ms |
| Motor turn + settle + capture per view | ~0.7 s (stepper, Phase 2) |
| Full scan, 18 views | ~13–15 s, set by the motor; the FPGA is busy ~0.5% of the time |
| Resources | ~10 BRAM36, 5 DSP, a few thousand LUTs |

## 9. Conventions
- Clean, plain Verilog-2001: minimal comments, no compiler directives in RTL (testbenches keep
  `` `timescale `` only), no tricks. Readability over cleverness.
- `parameter`s for sizes that may change.
- Active-low reset `rst_n`, synchronized per domain; RAM arrays have no reset (needed for BRAM).
- One module per file, file name = module name. Testbench = `<module>_tb.v`.
- The Vivado project is not committed. `scripts/create_project.tcl` recreates it.

## 10. Repository layout
```
rtl/          synthesizable RTL
tb/           testbenches
constraints/  .xdc
scripts/      Vivado Tcl (create project, run synthesis)
docs/         this file, results
sw/           Raspberry Pi code (Phase 2)
```

## 11. Open risks
1. `sclk` should enter on a clock-capable pin (MRCC/SRCC) on the header; check the Z7-Lite pinout.
   Fallback: oversample SPI in the core clock (no second domain).
2. Jumper wires limit the SPI speed; v1 targets 10 MHz and measures upward.
3. Exact Z7-Lite pin numbers come from the MicroPhase manual (needed for module 10).

## 12. Decisions log
| ID | Decision |
|---|---|
| D1 | Dense grid |
| D2 | 1 voxel per clock |
| D3 | Multiply per voxel (DSP) in v1; adders-only after Phase 2 |
| D4 | No reference model in v1; add one if results look wrong |
| D5 | RGB888 over SPI |
| D6 | Pi crops the lens center |
| D7 | Pi drives a stepper (Phase 2) |
| D8 | 18 views default |
| D9 | Camera tilted |
| D10 | 100 MHz core from MMCM, SPI in its own clock domain |
| D11 | Voxel grid read back to the Pi; Pi draws the model |
| D12 | All modules rewritten from scratch |
| D13 | Ping-pong mask buffer; `overflow` is sticky (set on a dropped frame, cleared by CLEAR or reset) |
| D14 | Dropped frames: the Pi waits for `buf_free` before each frame and checks `overflow` once at the end of the scan; if set, it rescans. No per-frame resend |
