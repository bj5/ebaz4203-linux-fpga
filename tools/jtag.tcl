# Vivado hardware-manager script for JTAG (native Digilent/Xilinx cable by default, or XVC via EBAZ_XVC_URL).
# See tools/jtag.sh (Linux) or tools/jtag.ps1 (Windows), which starts hw_server.
#   vivado -mode batch -source tools/jtag.tcl -tclargs scan
#   vivado -mode batch -source tools/jtag.tcl -tclargs program <file.bit> [<file.ltx>]
set cmd  [lindex $argv 0]
set bit  [lindex $argv 1]
set ltx  [lindex $argv 2]

open_hw_manager
connect_hw_server -url localhost:3121 -allow_non_jtag
if {[info exists ::env(EBAZ_XVC_URL)] && $::env(EBAZ_XVC_URL) ne ""} {
    set open_cmd [list open_hw_target -xvc_url $::env(EBAZ_XVC_URL)]
} elseif {[info exists ::env(EBAZ_JTAG_TARGET)] && $::env(EBAZ_JTAG_TARGET) ne ""} {
    set open_cmd [list open_hw_target $::env(EBAZ_JTAG_TARGET)]
} else {
    set open_cmd [list open_hw_target]
}
if {[catch {{*}$open_cmd} err]} {
    puts "JTAG no devices on the chain (wiring, cable driver, or board power): $err"
    exit 2
}
set zynq ""
foreach d [get_hw_devices] {
    puts "JTAG device [get_property NAME $d] part [get_property PART $d] idcode [get_property IDCODE_HEX $d]"
    if {[string match "xc7z*" [get_property PART $d]]} { set zynq $d }
}
if {$zynq eq ""} { puts "JTAG no Zynq PL device found"; exit 3 }
refresh_hw_device -quiet $zynq
puts "JTAG DONE pin: [get_property REGISTER.CONFIG_STATUS.BIT14_DONE_PIN $zynq]"

if {$cmd eq "program"} {
    if {![file exists $bit]} { puts "JTAG missing bitstream $bit"; exit 4 }
    set_property PROGRAM.FILE $bit $zynq
    if {$ltx ne "" && [file exists $ltx]} { set_property PROBES.FILE $ltx $zynq }
    set t0 [clock milliseconds]
    program_hw_devices $zynq
    refresh_hw_device $zynq
    puts "JTAG programmed in [expr {([clock milliseconds] - $t0) / 1000.0}] s, DONE pin: [get_property REGISTER.CONFIG_STATUS.BIT14_DONE_PIN $zynq]"
}
close_hw_target
puts "JTAG ok"
