# xsdb script: reset PS (so NAND FSBL initializes DDR3 & UART1), fix SLCR clocks for our PL
# design (FCLK0 ~123 MHz, FCLK3 = 25 MHz, GEM0 EMIO clocks, level shifters, PL reset released),
# optionally load the FPGA bitstream, download U-Boot ELF into DDR3, clear DBGVCR, and start it.
#
# Usage: xsdb tools/jtag_uboot.tcl <u-boot.elf> [<bitstream.bit>]
if {$argc < 1} {
    error "usage: xsdb tools/jtag_uboot.tcl <u-boot.elf> \[<bitstream.bit>\]"
}
set uboot [file normalize [lindex $argv 0]]
set bit   [expr {$argc > 1 ? [lindex $argv 1] : ""}]
if {![file exists $uboot]} {
    error "missing U-Boot ELF: $uboot"
}

connect
after 1000
targets -set -filter {name =~ "APU*"}
rst -system
after 2500

targets -set -filter {name =~ "*#0"}
stop
after 200

# Clean, invalidate, sync, and disable PL310 L2 cache (LiteX leaves it ON;
# mainline U-Boot assumes L2 is OFF so flush_dcache_range only flushes L1).
targets -set -filter {name =~ "APU*"}
if {[mrd -force -value 0xF8F02100] & 1} {
    mwr -force 0xF8F027FC 0x000000FF
    after 50
    mwr -force 0xF8F02730 0x00000000
    after 10
    mwr -force 0xF8F02100 0x00000000
    after 10
}
puts [format "XSDB PL310_CTRL=0x%08X" [mrd -force -value 0xF8F02100]]

# Reset only CPU0 so it starts cleanly in SVC mode with MMU=0 and L1 caches=0
# while DDR3, UART1, SLCR clocks, and PL remain initialized.
targets -set -filter {name =~ "*#0"}
rst -processor
after 100

# Configure SLCR clocks/resets without touching IO_PLL or NAND.
# Verified IO_PLL = 1600 MHz (0x00030008, ps_clk = 33.3333 MHz):
#   FPGA0_CLK_CTRL = 0x00100D00 -> IO_PLL / 13 / 1 = 123.08 MHz
#   FPGA3_CLK_CTRL = 0x00202000 -> IO_PLL / 32 / 2 =  25.00 MHz
#   GEM0_RCLK_CTRL = 0x00000011 -> EMIO RX clock enabled
#   GEM0_CLK_CTRL  = 0x00000041 -> EMIO TX clock enabled
#   APER_CLK_CTRL |= 0x00480040 -> GEM0 (bit 6), I2C1 (bit 19), GPIO (bit 22)
targets -set -filter {name =~ "APU*"}
mwr -force 0xF8000008 0xDF0D
mwr -force 0xF8000170 0x00100D00
mwr -force 0xF80001A0 0x00202000
mwr -force 0xF8000138 0x00000011
mwr -force 0xF8000140 0x00000041
set aper [mrd -force -value 0xF800012C]
mwr -force 0xF800012C [expr {$aper | 0x00480040}]
mwr -force 0xF8000900 0x0000000F
mwr -force 0xF8000240 0x00000000
mwr -force 0xF8000004 0x767B

puts [format "XSDB SLCR FPGA0=0x%08X FPGA3=0x%08X APER=0x%08X" \
    [mrd -force -value 0xF8000170] [mrd -force -value 0xF80001A0] [mrd -force -value 0xF800012C]]

if {$bit ne "" && [file exists $bit]} {
    set bit [file normalize $bit]
    fpga -file $bit
    puts "XSDB FPGA programmed: $bit"
}

targets -set -filter {name =~ "*#0"}
dow $uboot
puts "XSDB downloaded: $uboot"

# Clear ARM reset vector catch on both cores before releasing CPU0.
targets -set -filter {name =~ "APU*"}
foreach base {0xF8890000 0xF8892000} {
    mwr -force [expr {$base + 0xFB0}] 0xC5ACCE55
    mwr -force [expr {$base + 0x1C}] 0
}
puts [format "XSDB cpu0 DBGVCR = %u, cpu1 DBGVCR = %u" \
    [mrd -force -value 0xF889001C] [mrd -force -value 0xF889201C]]

targets -set -filter {name =~ "*#0"}
con
puts "XSDB u-boot started"
disconnect
