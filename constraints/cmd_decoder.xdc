# Clock for module-level (out-of-context) synthesis of cmd_decoder
create_clock -period 10.000 -name clk [get_ports clk]

# Two-flop synchronizer for the SPI chip select pin
set_property ASYNC_REG TRUE [get_cells -hierarchical -filter {NAME =~ *cs_sync*}]
