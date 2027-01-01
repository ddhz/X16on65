# Vivado batch build: synthesis, implementation, bitstream, reports.
# Called by scripts/build.sh from the CORE/ directory (M2M expects Vivado to run there).
set rev  [lindex $argv 0]
set rev_lc [string tolower $rev]
set strategy [lindex $argv 1]
open_project CORE-$rev.xpr
if {$strategy ne ""} {
   # Optional implementation strategy (e.g. Performance_ExplorePostRoutePhysOpt). Vivado saves it
   # into CORE-$rev.xpr: commit it only if it is to stay.
   set_property STRATEGY $strategy [get_runs impl_1]
}
puts "build: impl_1 strategy [get_property STRATEGY [get_runs impl_1]]"
reset_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs [exec nproc]
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
   error "impl_1 did not complete, see CORE-$rev.runs/impl_1/runme.log"
}
# Critical warnings of both runs; Synth 8-5550 is accepted (scripts/elaborate.tcl). Elaboration alone misses some, e.g. Synth 8-6859.
# Vivado appends to runme.log: only the text after the last banner is this build's.
set unexpected 0
foreach run {synth_1 impl_1} {
   set f [open CORE-$rev.runs/$run/runme.log]
   set log [read $f]
   set log [string range $log [string last "****** Vivado" $log] end]
   foreach line [split $log "\n"] {
      if {[string match "CRITICAL WARNING:*" $line] && ![string match "*Synth 8-5550*" $line]} {
         puts "build: unexpected in $run: $line"
         incr unexpected
      }
   }
   close $f
}
puts "build: $unexpected unexpected critical warnings"
open_run impl_1
set out CORE-$rev.runs/impl_1
report_timing_summary -max_paths 10 -file $out/timing_summary.txt
report_clock_interaction             -file $out/clock_interaction.txt
report_utilization                   -file $out/utilization.txt
report_utilization -hierarchical -hierarchical_depth 4 -file $out/utilization_hier.txt
report_clocks                        -file $out/clocks.txt
report_bus_skew                      -file $out/bus_skew.txt
source [file join [file dirname [info script]] sd-io-timing.tcl]
source [file join [file dirname [info script]] sdram-io-timing.tcl]
puts "Bitstream: [pwd]/$out/mega65_$rev_lc.bit"
