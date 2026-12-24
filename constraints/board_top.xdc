# MicroPhase Z7-Lite (xc7z020clg400-2)

# ---------------- pins ----------------
set_property -dict {PACKAGE_PIN N18 IOSTANDARD LVCMOS33}               [get_ports clk_50]
set_property -dict {PACKAGE_PIN P16 IOSTANDARD LVCMOS33 PULLTYPE PULLUP} [get_ports key_n]
set_property -dict {PACKAGE_PIN P15 IOSTANDARD LVCMOS33}               [get_ports led_status_n]
set_property -dict {PACKAGE_PIN U12 IOSTANDARD LVCMOS33}               [get_ports led_alive_n]
# Header JP2, pins 17, 19, 21, 23. The pulls keep the link quiet with no Pi connected.
set_property -dict {PACKAGE_PIN H16 IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN} [get_ports sclk]
set_property -dict {PACKAGE_PIN G19 IOSTANDARD LVCMOS33 PULLTYPE PULLUP}   [get_ports cs_n]
set_property -dict {PACKAGE_PIN J18 IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN} [get_ports mosi]
set_property -dict {PACKAGE_PIN K16 IOSTANDARD LVCMOS33}               [get_ports miso]

# ---------------- clocks ----------------
create_clock -period 20.000 -name clk_50 [get_ports clk_50]
create_generated_clock -name clk [get_pins u_mmcm/CLKOUT0]
# 25 MHz SCLK, with margin over the planned 10 MHz
create_clock -period 40.000 -name sclk [get_ports sclk]

# ---------------- SPI pins ----------------
# Mode 0: the Pi changes MOSI and CS around the falling edge and samples MISO on the
# rising edge. 5 ns covers the Pi's own timing and the wires.
set_input_delay  -clock sclk -clock_fall -max  5.000 [get_ports {mosi cs_n}]
set_input_delay  -clock sclk -clock_fall -min -5.000 [get_ports {mosi cs_n}]
set_output_delay -clock sclk -max 5.000 [get_ports miso]
set_output_delay -clock sclk -min 0.000 [get_ports miso]
# Chip select only turns the MISO driver on or off, long before the first clock edge
set_false_path -from [get_ports cs_n] -to [get_ports miso]

# ---------------- slow or asynchronous signals ----------------
set_false_path -from [get_ports key_n]
set_false_path -to   [get_ports {led_status_n led_alive_n}]
# Reset is released while chip select is high, so SCLK is not running
set_false_path -from [get_cells rst_n_reg*] -to [get_clocks sclk]

# ---------------- crossings between SCLK and the core clock ----------------
set_property ASYNC_REG TRUE [get_cells -hierarchical -filter {NAME =~ *rst_sync*}]
set_property ASYNC_REG TRUE [get_cells -hierarchical -filter {NAME =~ *_gray_sync*}]
set_property ASYNC_REG TRUE [get_cells -hierarchical -filter {NAME =~ *u_spi/st_sync*}]
set_property ASYNC_REG TRUE [get_cells -hierarchical -filter {NAME =~ *cs_sync*}]
set_property ASYNC_REG TRUE [get_cells -hierarchical -filter {NAME =~ *rb_sync1_reg* || NAME =~ *rb_sync2_reg*}]

# Chip select into the decoder's synchronizer
set_false_path -from [get_ports cs_n] -to [get_cells -hierarchical -filter {NAME =~ *cs_sync1_reg*}]
# FIFO pointers
set_max_delay -datapath_only -from [get_clocks sclk] -to [get_cells -hierarchical -filter {NAME =~ *wr_gray_sync1_reg*}] 10.000
set_max_delay -datapath_only -from [get_clocks clk]  -to [get_cells -hierarchical -filter {NAME =~ *rd_gray_sync1_reg*}] 10.000
# Status bits
set_max_delay -datapath_only -from [get_clocks clk]  -to [get_cells -hierarchical -filter {NAME =~ *u_spi/st_sync1_reg*}] 10.000
# Grid readback finished
set_max_delay -datapath_only -from [get_clocks sclk] -to [get_cells -hierarchical -filter {NAME =~ *rb_sync1_reg*}] 10.000
# FIFO memory outputs: rd_empty only drops at least two core clocks after the byte was written
set_max_delay -datapath_only -from [get_pins -hierarchical -filter {NAME =~ *u_fifo/mem_reg*/CLK}] -to [get_clocks clk] 10.000
