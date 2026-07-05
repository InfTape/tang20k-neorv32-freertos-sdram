create_clock -name clk_i -period 37.037 -waveform {0 18.5185} [get_ports {clk_i}]
create_clock -name clk_sys -period 18.5185 -waveform {0 9.25925} [get_nets {clk_sys}]
