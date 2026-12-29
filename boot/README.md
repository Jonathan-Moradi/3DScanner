# How it boots

The board loads the design from its own flash at power-up, with no PC.

1. The Zynq's boot ROM reads the boot jumper and loads the FSBL (AMD's First Stage Boot Loader) from flash.
2. The FSBL runs on the ARM and loads the bitstream into the FPGA.
3. The DONE LED (D1) turns solid and the heartbeat LED (D5) blinks.

## Building the boot file

1. `make_boot_platform.tcl` (Vivado) creates a small separate project with the ARM settings for the Z7-Lite and exports `scanner_boot.xsa`.
2. In Vitis Embedded, create a platform from `scanner_boot.xsa`: `standalone`, `ps7_cortexa9_0`, boot artifacts on.
3. In the platform's `zynq_fsbl/main.c`, add this line above `#include "fsbl.h"`, then build:

   ```c
   #define NON_PS_INSTANTIATED_BITSTREAM
   ```

4. **Create Boot Image > Zynq:** `fsbl.elf` as `bootloader`, then `board_top.bit` as `datafile`.
5. Write the image to the flash (`w25q128fv-qspi-x4-single`) with the jumper on JTAG, then move the jumper to QSPI.

## Why the flag is needed

The design doesn't use the ARM. By default the FSBL enables the FPGA-to-ARM signals after loading the bitstream. Nothing drives them here, so the ARM took a false interrupt, and the FSBL's error handler restarted the board, which erased the FPGA. The flag leaves those signals off.
