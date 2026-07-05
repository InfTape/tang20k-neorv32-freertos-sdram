if {$argc < 3} {
    puts stderr "usage: gw_sh gowin-run-all.tcl <project.gprj> <timing.sdc> <hardware-source>..."
    exit 2
}

set project_file [file normalize [lindex $argv 0]]
set timing_file [file normalize [lindex $argv 1]]
puts "Opening project: $project_file"
open_project $project_file

# Release the dual-purpose MSPI pins to user logic after FPGA configuration.
# The NEORV32 bootloader uses them to read the board SPI flash.
set_option -use_mspi_as_gpio 1

set project_dir [file dirname $project_file]
set imported_timing_file [file join $project_dir src [file tail $timing_file]]
if {![file exists $imported_timing_file]} {
    puts "Importing timing constraint: $timing_file"
    import_files -file $timing_file
} else {
    puts "Refreshing timing constraint: $imported_timing_file"
    file copy -force $timing_file $imported_timing_file
}

foreach source_arg [lrange $argv 2 end] {
    set hardware_file [file normalize $source_arg]
    set imported_hardware_file [file join $project_dir src [file tail $hardware_file]]
    if {![file exists $imported_hardware_file]} {
        puts "Importing hardware source: $hardware_file"
        import_files -file $hardware_file
    } else {
        puts "Refreshing hardware source: $imported_hardware_file"
        file copy -force $hardware_file $imported_hardware_file
    }
}

run all
