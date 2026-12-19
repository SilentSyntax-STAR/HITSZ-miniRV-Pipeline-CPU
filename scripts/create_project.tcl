# Run from the repository root:
# vivado -mode batch -source scripts/create_project.tcl
# Add -tclargs <output-directory> to use a different build directory.
set root [file normalize [file join [file dirname [info script]] ..]]
set out [file join $root build vivado]
if {$argc == 1} {
    set out [file normalize [lindex $argv 0]]
} elseif {$argc != 0} {
    error "Usage: create_project.tcl ?output-directory?"
}

set part xc7a35tcsg324-1
if {[llength [get_parts -quiet $part]] == 0} {
    error "Install the Artix-7 device support for $part in Vivado."
}
create_project miniRV $out -part $part
set rtl [file join $root src rtl]
add_files -norecurse [glob -directory $rtl *.v *.vh]
set_property include_dirs [list $rtl] [get_filesets sources_1]
set_property top miniRV_SoC [get_filesets sources_1]
add_files -fileset constrs_1 -norecurse [glob -directory [file join $root src xdc] *.xdc]
add_files -fileset sim_1 -norecurse [file join $root src sim soc_simple_tb.v]
set_property include_dirs [list $rtl] [get_filesets sim_1]
set_property top soc_simple_tb [get_filesets sim_1]

# Keep the original path from each XCI to its COE file, and keep Vivado's
# generated output products and any upgraded IP configurations in the build.
file mkdir [file join $out src coe]
foreach coe [glob -directory [file join $root src coe] *.coe] {
    file copy -force $coe [file join $out src coe]
}
foreach name {clk_wiz_0 DRAM IROM} {
    set ipdir [file join $out src rtl ip $name]
    file mkdir $ipdir
    set config [file join $ipdir $name.xci]
    file copy -force [file join $rtl ip $name $name.xci] $config
    read_ip $config
    if {[get_property IS_LOCKED [get_ips $name]]} {
        upgrade_ip [get_ips $name]
    }
}
generate_target all [get_ips]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
puts "Project: [file join $out miniRV.xpr]"
