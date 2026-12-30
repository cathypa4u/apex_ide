set CLK_PERIOD 1.00
create_clock -name core_clk -period $CLK_PERIOD [get_ports clk_i]
set_clock_uncertainty 0.06 [get_clocks core_clk]
set_false_path -from [get_ports rst_ni]
set IO_DLY [expr {$CLK_PERIOD * 0.35}]
set_input_delay  $IO_DLY -clock core_clk [remove_from_collection [all_inputs] [get_ports {clk_i rst_ni}]]
set_output_delay $IO_DLY -clock core_clk [all_outputs]
set_max_fanout 32 [current_design]
