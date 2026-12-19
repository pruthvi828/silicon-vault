# Persistent JTAG Stream Server for SiliconVault (Localhost TCP)
# Usage: quartus_stp -t jtag_stream_sv.tcl <tcp_port>
package require ::quartus::jtag
package require ::quartus::insystem_source_probe

set port [lindex $argv 0]
if {$port eq ""} {
    set port 47893
}

set hw_names [get_hardware_names]
if {[llength $hw_names] == 0} {
    puts "ERR NO_HW"
    exit 1
}
set hw_name [lindex $hw_names 0]
set dev_names [get_device_names -hardware_name $hw_name]
if {[llength $dev_names] == 0} {
    puts "ERR NO_DEV"
    exit 1
}
set dev_name [lindex $dev_names 0]

set isp_list [get_insystem_source_probe_instance_info -hardware_name $hw_name -device_name $dev_name]
set ctl_idx 0
foreach inst $isp_list {
    if {[lindex $inst 3] eq "CTL0"} {
        set ctl_idx [lindex $inst 0]
    }
}

start_insystem_source_probe -device_name $dev_name -hardware_name $hw_name
set done_flag 0

proc handle_client {sock addr cport} {
    global ctl_idx hw_name dev_name done_flag
    fconfigure $sock -buffering line -blocking 1 -translation auto
    puts $sock "READY $hw_name | $dev_name | CTL_IDX=$ctl_idx"
    while {[gets $sock line] >= 0} {
        set cmd [string trim $line]
        if {$cmd eq "Q"} {
            puts $sock "BYE"
            set done_flag 1
            break
        }
        if {[string range $cmd 0 1] eq "S "} {
            set src_hex [string trim [string range $cmd 2 end]]
            write_source_data -instance_index $ctl_idx -value $src_hex -value_in_hex
            set probe_hex [read_probe_data -instance_index $ctl_idx -value_in_hex]
            puts $sock "P $probe_hex"
        }
    }
    close $sock
    set done_flag 1
}

set srv [socket -server handle_client -myaddr 127.0.0.1 $port]
puts "LISTENING 127.0.0.1:$port"
flush stdout
vwait done_flag
close $srv
end_insystem_source_probe
puts "BYE"
