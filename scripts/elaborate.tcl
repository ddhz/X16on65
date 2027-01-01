# Elaborate the whole design without synthesising it: finds missing files, wrong ports and libraries in minutes.
#
# Usage: source scripts/env.sh; cd CORE     (after make_rom.sh, docs/building.md)
#        vivado -mode batch -nojournal -log vivado-elab.log -source ../scripts/elaborate.tcl -tclargs R6      (or R5)
# Exit status 1 on an error or on a critical warning other than the one named below. The project file is opened read-only.

set rev [lindex $argv 0]
set root [file normalize [file join [file dirname [info script]] ..]]
open_project -read_only [file join $root CORE CORE-$rev.xpr]
synth_design -rtl -name rtl_1
set critical [get_msg_config -severity {CRITICAL WARNING} -count]
set errors   [get_msg_config -severity ERROR -count]
# Accepted, once: MCode.vhd (P65C816, upstream) fills the microcode of steps that no instruction reaches with 'X'.
# Synthesis may choose any value there.
set accepted [get_msg_config -id {Synth 8-5550} -count]
puts "elaborate: $errors errors, $critical critical warnings, of which $accepted accepted (Synth 8-5550, expected 1)"
# The rear microSD slot's pins must end at VERA's SPI flops, each at its own: no testbench has the board's top file.
set wrong 0
foreach {port flop} {sd_clk_o clk_r_reg sd_mosi_o tx_shift_r_reg sd_reset_o spi_select_r_reg sd_miso_i rx_shift_r_reg} {
   if {$port eq "sd_miso_i"} {
      set pins [all_fanout -flat -endpoints_only [get_ports $port]]
   } else {
      set pins [all_fanin -flat -startpoints_only [get_ports $port]]
   }
   set good [expr {[llength $pins] > 0}]
   foreach p $pins { if {![string match "CORE/i_main/i_machine/u_vera/*$flop*" $p]} { set good 0 } }
   puts "elaborate: $port: $pins[expr {$good ? {} : " -- WRONG, expected $flop"}]"
   if {!$good} { incr wrong }
}
# The SDRAM's pins (patches/0004): each at its own register in x16_sdram.sv, data pins at three (out, enable, in)
proc cells {pins} { return [lsort -unique [get_property PARENT_CELL [get_pins $pins]]] }
proc sdram_pin {port dir expected} {
   global wrong
   if {$dir eq "in"} {
      set found [cells [all_fanout -flat -endpoints_only [get_ports $port]]]
   } else {
      set found [cells [all_fanin -flat -startpoints_only [get_ports $port]]]
   }
   set names {}
   foreach r $expected { lappend names CORE/i_main/i_machine/u_sdram/$r }
   if {$found ne [lsort $names]} {
      puts "elaborate: $port ($dir): $found -- WRONG, expected $names"
      incr wrong
   }
}
sdram_pin sdram_clk_o out g_oddr.i_oddr
foreach {port bit} {sdram_cs_n_o 3 sdram_ras_n_o 2 sdram_cas_n_o 1 sdram_we_n_o 0} { sdram_pin $port out "cmd_r_reg\[$bit\]" }
for {set i 0} {$i < 2}  {incr i} { sdram_pin "sdram_ba_o\[$i\]" out "ba_r_reg\[$i\]" }
for {set i 0} {$i < 13} {incr i} { sdram_pin "sdram_a_o\[$i\]" out "a_r_reg\[$i\]" }
sdram_pin sdram_dqml_o out {dqm_r_reg[0]}
sdram_pin sdram_dqmh_o out {dqm_r_reg[1]}
for {set i 0} {$i < 16} {incr i} {
   sdram_pin "sdram_dq_io\[$i\]" out [list "dq_r_reg\[$i\]" "oe_n_r_reg\[$i\]"]
   sdram_pin "sdram_dq_io\[$i\]" in  "dq_in_reg\[$i\]"
}
puts "elaborate: SDRAM pins checked"
# VERA's read data ends in the CPUs, in registers named in CORE.xdc, or behind the 65C02's data output: anything else would be
# timed at 5 ns. `keep` holds the names of the nets.
set do02 [get_nets -quiet {CORE/i_main/i_machine/do02[*]}]
if {[llength $do02] != 8} { puts "elaborate: do02: [llength $do02] nets -- WRONG, expected 8"; incr wrong }
set behind [all_fanout -flat -endpoints_only [get_pins -of_objects $do02 -filter {DIRECTION == OUT}]]
foreach p [all_fanout -flat -endpoints_only [get_pins -hierarchical -filter {NAME =~ CORE/i_main/i_machine/u_vera/extbus_d_o[*]}]] {
   if {[regexp {^CORE/i_main/i_machine/(u_cpu816/|u_cpu02/|open_bus_r_reg|writes02_reg|pull02_hi_reg)} $p]} { continue }
   if {[lsearch -exact $behind $p] < 0} { puts "elaborate: VERA read data ends in $p -- WRONG, not in CORE.xdc"; incr wrong }
}
puts "elaborate: VERA read data checked, [llength $behind] endpoints behind do02"
if {$wrong > 0} { exit 1 }
if {$errors > 0 || $accepted > 1 || $critical > $accepted} { exit 1 }
