# Clock for module-level (out-of-context) synthesis of spi_slave.
# 25 MHz: the fastest SCLK the testbench uses, giving margin over the planned ~10 MHz.
create_clock -period 40.000 -name sclk [get_ports sclk]

# Two-flop synchronizers for the status bits coming from the core clock domain
set_property ASYNC_REG TRUE [get_cells -hierarchical -filter {NAME =~ *st_sync*}]
