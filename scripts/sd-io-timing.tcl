# Delays of the rear microSD pins on the routed design, against the budget in CORE/CORE.xdc.
#
# scripts/build.tcl runs it at the end of each build. Alone, from CORE/ after a build:
#   vivado -mode batch -nojournal -log vivado-sd.log -source ../scripts/sd-io-timing.tcl -tclargs CORE-R6.runs/impl_1    (or CORE-R5)
# Output: <run folder>/sd_io_timing.txt, and one line per pin starting with "sd-io:". A missing constraint is an error.
if {![info exists out]} { set out [lindex $argv 0] }
if {[current_design -quiet] eq ""} { open_checkpoint [lindex [glob $out/*routed.dcp] 0] }
set sd_file $out/sd_io_timing.txt
report_timing -to   [get_ports {sd_clk_o sd_mosi_o sd_reset_o}] -max_paths 6 -nworst 2 -delay_type max -file $sd_file
report_timing -from [get_ports sd_miso_i] -max_paths 4 -nworst 1 -delay_type max -file $sd_file -append

# Requirement - slack = the whole path, the flop's setup time included
proc sd_delay {name port args} {
   set path [lindex [get_timing_paths {*}$args [get_ports $port] -max_paths 1 -delay_type max] 0]
   if {$path eq "" || [get_property SLACK $path] eq "" || [get_property REQUIREMENT $path] eq ""} {
      error "sd-io: $name ($port) has no constrained path"
   }
   set limit [get_property REQUIREMENT $path]
   set delay [expr {$limit - [get_property SLACK $path]}]
   puts [format "sd-io: %-11s %6.2f ns of %5.2f" $name $delay $limit]
   return $delay
}
set sd_sck  [sd_delay SCK           sd_clk_o   -to]
sd_delay              MOSI          sd_mosi_o  -to
sd_delay              "chip select" sd_reset_o -to
set sd_miso [sd_delay MISO          sd_miso_i  -from]
puts [format "sd-io: left for card and board: %.2f ns of 40 (needed: 16)" [expr {40 - $sd_sck - $sd_miso}]]
