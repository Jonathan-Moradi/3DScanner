# Clocks for module-level (out-of-context) synthesis of async_fifo
create_clock -period 10.000  -name rd_clk [get_ports rd_clk]
create_clock -period 100.000 -name wr_clk [get_ports wr_clk]

# Two-flop synchronizers: keep each pair together and report them as synchronizers
set_property ASYNC_REG TRUE [get_cells -hierarchical -filter {NAME =~ *_gray_sync*}]

# Gray pointers crossing between the clocks: limit the wire delay, ignore clock skew.
# The targets are the first synchronizer stage, so every bit is covered even when
# synthesis merges a pointer bit into another register.
set_max_delay -datapath_only -from [get_clocks wr_clk] -to [get_cells -hierarchical -filter {NAME =~ *wr_gray_sync1_reg*}] 10.000
set_max_delay -datapath_only -from [get_clocks rd_clk] -to [get_cells -hierarchical -filter {NAME =~ *rd_gray_sync1_reg*}] 10.000
