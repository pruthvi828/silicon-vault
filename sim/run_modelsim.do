# ModelSim-Altera Waveform Simulation Script for SiliconVault AES-128
# Run with GUI:      vsim -do run_modelsim.do
# Run headless CLI:  vsim -c -do run_modelsim.do
if {[file exists work]} { vdel -lib work -all }
vlib work
vlog ../rtl/aes128_core.v tb_aes128.v
vsim -voptargs=+acc work.tb_aes128
add wave -divider "Clock & Control"
add wave /tb_aes128/clk
add wave /tb_aes128/rst_n
add wave /tb_aes128/start
add wave /tb_aes128/busy
add wave /tb_aes128/done
add wave -divider "AES-128 Rounds & Data"
add wave -radix unsigned /tb_aes128/dut/round
add wave -radix hex /tb_aes128/key
add wave -radix hex /tb_aes128/pt
add wave -radix hex /tb_aes128/dut/state_reg
add wave -radix hex /tb_aes128/ct
run -all
wave zoom full
