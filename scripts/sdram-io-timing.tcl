# Margins of the SDRAM pins on the routed design against CORE/CORE.xdc, and whether each pin's register sits in its I/O block.
#
# scripts/build.tcl runs it at the end of each build. Alone, from CORE/ after a build:
#   vivado -mode batch -nojournal -log vivado-sdram.log -source ../scripts/sdram-io-timing.tcl -tclargs CORE-R6.runs/impl_1    (or CORE-R5)
# Output: <run folder>/sdram_io_timing.txt, and lines starting with "sdram-io:". A missing constraint or a register elsewhere is an error.
if {![info exists out]} { set out [lindex $argv 0] }
if {[current_design -quiet] eq ""} { open_checkpoint [lindex [glob $out/*routed.dcp] 0] }
set sdram_file $out/sdram_io_timing.txt
set sdram_out  [get_ports {sdram_cs_n_o sdram_ras_n_o sdram_cas_n_o sdram_we_n_o sdram_ba_o[*] sdram_a_o[*] sdram_dqml_o sdram_dqmh_o sdram_dq_io[*]}]
set sdram_in   [get_ports {sdram_dq_io[*]}]
set sdram_rd   [get_cells {CORE/i_main/i_machine/u_sdram/rd_data_reg[*]}]
report_timing -to   $sdram_out -max_paths 60 -nworst 1 -delay_type min_max -file $sdram_file
report_timing -from $sdram_in  -max_paths 20 -nworst 1 -delay_type min_max -file $sdram_file -append
report_timing -from $sdram_rd  -max_paths 5  -nworst 1 -delay_type min_max -file $sdram_file -append
foreach {name args} [list "pins to the chip" [list -to $sdram_out] "data from the chip" [list -from $sdram_in] "read data to the CPU" [list -from $sdram_rd]] {
   foreach {type text} {max setup min hold} {
      set path [lindex [get_timing_paths {*}$args -max_paths 1 -delay_type $type] 0]
      if {$path eq "" || [get_property SLACK $path] eq ""} { error "sdram-io: $name, $text: no constrained path" }
      puts [format "sdram-io: %-21s %-5s %6.2f ns left of %6.2f  %s" $name $text [get_property SLACK $path] [get_property REQUIREMENT $path] \
         [expr {$type eq "max" ? [get_property STARTPOINT_PIN $path] : ""}]]
   }
}
# Registers with the attribute IOB in x16_sdram.sv: 4 command, 2 bank, 11 address (12 and 11 are always 0), 2 masks, 3 x 16 data
set sdram_far {}
set sdram_near 0
foreach c [get_cells -hierarchical -filter {IS_SEQUENTIAL && NAME =~ CORE/i_main/i_machine/u_sdram/* && IOB == TRUE}] {
   if {[regexp {^[IO]LOGIC} [get_property LOC $c]]} { incr sdram_near } else { lappend sdram_far $c }
}
puts "sdram-io: $sdram_near registers in I/O blocks, [llength $sdram_far] elsewhere $sdram_far"
if {[llength $sdram_far] > 0} { error "sdram-io: registers outside the I/O blocks" }
