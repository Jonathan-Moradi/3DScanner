# Creates the ARM processor setup used only to boot the MicroPhase Z7-Lite from flash.
# The scanner design is not touched: this is a separate small project.
# Run in Vivado with no project open: Tools > Run Tcl Script

set out_dir [file join [file dirname [file normalize [info script]]] scanner_boot]
create_project scanner_boot $out_dir -part xc7z020clg400-2 -force

create_bd_design ps_boot
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7 ps7]

set_property -dict [list \
    CONFIG.PCW_PRESET_BANK0_VOLTAGE {LVCMOS 3.3V} \
    CONFIG.PCW_PRESET_BANK1_VOLTAGE {LVCMOS 3.3V} \
    CONFIG.PCW_CRYSTAL_PERIPHERAL_FREQMHZ {33.333333} \
    CONFIG.PCW_UIPARAM_DDR_PARTNO {MT41K256M16 RE-125} \
    CONFIG.PCW_UIPARAM_DDR_BUS_WIDTH {16 Bit} \
    CONFIG.PCW_QSPI_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_QSPI_GRP_SINGLE_SS_ENABLE {1} \
    CONFIG.PCW_QSPI_GRP_FBCLK_ENABLE {0} \
    CONFIG.PCW_UART1_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_UART1_UART1_IO {MIO 14 .. 15} \
    CONFIG.PCW_SD0_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_SD0_SD0_IO {MIO 40 .. 45} \
    CONFIG.PCW_USE_M_AXI_GP0 {0} \
    CONFIG.PCW_EN_CLK0_PORT {0} \
    CONFIG.PCW_EN_RST0_PORT {0} \
] $ps

apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR" Master "Disable" Slave "Disable"} $ps

validate_bd_design
save_bd_design

set bd [get_files ps_boot.bd]
generate_target all $bd
add_files -norecurse [make_wrapper -files $bd -top]
set_property top ps_boot_wrapper [current_fileset]
update_compile_order -fileset sources_1

write_hw_platform -fixed -force [file join $out_dir scanner_boot.xsa]
puts "DONE: [file join $out_dir scanner_boot.xsa]"
