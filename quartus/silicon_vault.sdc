create_clock -name CLOCK_50 -period 20.000 [get_ports {CLOCK_50}]
derive_clock_uncertainty
set_false_path -from [get_ports {KEY[*] SW[*]}]
set_false_path -to   [get_ports {LED[*]}]
# Cut timing across free-running Ring Oscillator combinational loops
set_false_path -from [get_cells -hierarchical *u_ro*]
set_false_path -to   [get_cells -hierarchical *ro_fast_cnt*]
