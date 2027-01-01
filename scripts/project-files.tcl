# Put the X16's source files into an M2M Vivado project. Can be run again: files already there stay.
#
# Usage: source scripts/env.sh; cd CORE
#        vivado -mode batch -nojournal -log vivado-files.log -source ../scripts/project-files.tcl -tclargs R6      (then the same for R5)
#
#   1. removes the M2M demo core (M2M/vhdl/democore/*);
#   2. adds the X16: the list comes from `scripts/sim.sh sources`, so simulation and synthesis use the same files
#      (the simulator patches a copy of composer.v, synthesis takes upstream's own);
#   3. adds our VHDL files that the M2M template does not have.
#   4. sets the include directory for VERA's palette file.
# All of the X16 goes into library `x16`: `alu` (CPU) and `audio` (VERA) exist in M2M too, in the default library.
# Except the 65C02 without its wrapper: library `mj65c02`, since it has an `alu` as well.
# The .v files are read as SystemVerilog, as in the simulators.
# Not here: board_r5.vhd and board_r6.vhd, each in its own board's project only.
# Vivado writes the absolute path of this folder into line 6 of CORE-<rev>.xpr: put M2M's back before committing.

set rev  [lindex $argv 0]
set root [file normalize [file join [file dirname [info script]] ..]]
open_project [file join $root CORE CORE-$rev.xpr]

set demo [get_files -quiet -of_objects [get_filesets sources_1] */M2M/vhdl/democore/*]
if {[llength $demo] > 0} {
   puts "project-files: removing [llength $demo] demo core files"
   remove_files -fileset sources_1 $demo
}

proc add_sources {type lib paths} {
   set new {}
   foreach p $paths {
      if {![file exists $p]} { error "project-files: missing $p" }
      if {[llength [get_files -quiet -of_objects [get_filesets sources_1] $p]] == 0} { lappend new $p }
   }
   if {[llength $new] > 0} { add_files -norecurse -fileset sources_1 $new }
   set objs [get_files -of_objects [get_filesets sources_1] $paths]
   set_property FILE_TYPE $type $objs
   set_property LIBRARY   $lib  $objs
   puts "project-files: [llength $paths] files as $type, library $lib ([llength $new] added)"
}

set cpu {}
set c02 {}
set verilog {}
foreach f [split [exec [file join $root scripts sim.sh] sources] "\n"] {
   if {[string match "*/cpu/mj65c02/*" $f] && ![string match "*_wrap.vhd" $f]} { lappend c02 [file join $root $f]
   } elseif {[file extension $f] eq ".vhd"} { lappend cpu [file join $root $f] } else { lappend verilog [file join $root $f] }
}
add_sources {VHDL 2008}   mj65c02 $c02
add_sources {VHDL 2008}   x16 $cpu
add_sources SystemVerilog x16 $verilog

# palette_ram.v reads vera_source_original/... by a relative path. Vivado looks for it in the include directories
# (adding the .mem file to the project does not help: tried in 2022.2).
set_property include_dirs [file join $root CORE x16_mister] [get_filesets sources_1]

set ours {}
foreach f {x16_reset x16_video joypad mouse cart_loader nvram} { lappend ours [file join $root CORE vhdl $f.vhd] }
# M2M's register block for file loading: part of the framework, but not in its template project
lappend ours [file join $root M2M vhdl qnice_csr.vhd]
add_sources {VHDL 2008} xil_defaultlib $ours

close_project
