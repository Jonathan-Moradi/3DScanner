# Clocks for module-level (out-of-context) synthesis of scanner_top.
# 25 MHz SCLK: the fastest the testbench uses, with margin over the planned ~10 MHz.
create_clock -period 10.000 -name clk  [get_ports clk]
create_clock -period 40.000 -name sclk [get_ports sclk]

# Two-flop synchronizers: keep each pair together and report them as synchronizers
set_property ASYNC_REG TRUE [get_cells -hierarchical -filter {NAME =~ *_gray_sync*}]
set_property ASYNC_REG TRUE [get_cells -hierarchical -filter {NAME =~ *st_sync*}]
set_property ASYNC_REG TRUE [get_cells -hierarchical -filter {NAME =~ *cs_sync*}]
set_property ASYNC_REG TRUE [get_cells -hierarchical -filter {NAME =~ *rb_sync1_reg* || NAME =~ *rb_sync2_reg*}]

# Signals crossing between the clocks: limit the wire delay to the first synchronizer
# stage and ignore clock skew.
# FIFO pointers (as in async_fifo.xdc)
set_max_delay -datapath_only -from [get_clocks sclk] -to [get_cells -hierarchical -filter {NAME =~ *wr_gray_sync1_reg*}] 10.000
set_max_delay -datapath_only -from [get_clocks clk]  -to [get_cells -hierarchical -filter {NAME =~ *rd_gray_sync1_reg*}] 10.000
# Status bits, core clock to SPI clock
set_max_delay -datapath_only -from [get_clocks clk]  -to [get_cells -hierarchical -filter {NAME =~ *st_sync1_reg*}] 10.000
# Grid readback finished, SPI clock to core clock
set_max_delay -datapath_only -from [get_clocks sclk] -to [get_cells -hierarchical -filter {NAME =~ *rb_sync1_reg*}] 10.000
# FIFO memory outputs, written on the SPI clock and read by the decoder on the core clock.
# Safe because rd_empty only drops at least two core clocks after the byte was written.
set_max_delay -datapath_only -from [get_pins -hierarchical -filter {NAME =~ *u_fifo/mem_reg*/CLK}] -to [get_clocks clk] 10.000
