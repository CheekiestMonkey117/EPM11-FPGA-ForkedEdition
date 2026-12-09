create_clock -name clk_27Mhz        -period 37.037  -waveform {0 18.518}    [get_ports  {pad_clk_27Mhz}]

create_clock -name clk_81Mhz        -period 12.346  -waveform {0 6.173}     [get_pins   {top_inst/clk81mhz_inst/rpll_inst/CLKOUT}]
create_clock -name clk_81Mhz_p      -period 12.346  -waveform {0 6.173}     [get_pins   {top_inst/clk81mhz_inst/rpll_inst/CLKOUTP}]

create_clock -name clk_tck          -period 400.000 -waveform {0 200.000}   [get_ports {tck_pad_i}]


# NOTE: all clocks, to/from everything else

set_false_path -from [get_clocks {clk_27Mhz}]       -to [get_clocks {clk_81Mhz}]
set_false_path -from [get_clocks {clk_81Mhz}]       -to [get_clocks {clk_27Mhz}]

set_false_path -from [get_clocks {clk_27Mhz}]       -to [get_clocks {clk_81Mhz_p}]
set_false_path -from [get_clocks {clk_81Mhz_p}]     -to [get_clocks {clk_27Mhz}]

set_false_path -from [get_clocks {clk_81Mhz}]       -to [get_clocks {clk_81Mhz_p}]
set_false_path -from [get_clocks {clk_81Mhz_p}]     -to [get_clocks {clk_81Mhz}]


set_false_path -from [get_clocks {clk_27Mhz}]       -to [get_clocks {clk_tck}]
set_false_path -from [get_clocks {clk_tck}]         -to [get_clocks {clk_27Mhz}]

set_false_path -from [get_clocks {clk_81Mhz}]       -to [get_clocks {clk_tck}]
set_false_path -from [get_clocks {clk_tck}]         -to [get_clocks {clk_81Mhz}]


# NOTE: RPI-FPGA bus pins, to the first register each one feeds

set_max_delay -from [get_ports {pad_cpu[16]}] -to [get_clocks {clk_81Mhz}] 4.000

# NOTE: Ignore time constraints for data bus and ms_io on the system clock (they are checked against m_clk below).
set_false_path -from [get_ports {pad_cpu[0] pad_cpu[1] pad_cpu[2] pad_cpu[3] pad_cpu[4] pad_cpu[5] pad_cpu[6] pad_cpu[7] pad_cpu[8] pad_cpu[9] pad_cpu[10] pad_cpu[11] pad_cpu[12] pad_cpu[13] pad_cpu[14] pad_cpu[15] pad_cpu[17]}] -to [get_clocks {clk_81Mhz}]

# NOTE: m_clk is a clock: check that the registers it drives keep up at its fastest rate.
# Fastest case: 150 MHz RP2350, 2 cycles per edge = 37.5 MHz.

create_clock -name clk_cpu          -period 26.667  -waveform {0 13.333}    [get_ports {pad_cpu[16]}]

set_false_path -from [get_clocks {clk_cpu}]         -to [get_clocks {clk_81Mhz}]
set_false_path -from [get_clocks {clk_81Mhz}]       -to [get_clocks {clk_cpu}]

set_false_path -from [get_clocks {clk_cpu}]         -to [get_clocks {clk_81Mhz_p}]
set_false_path -from [get_clocks {clk_81Mhz_p}]     -to [get_clocks {clk_cpu}]

set_false_path -from [get_clocks {clk_cpu}]         -to [get_clocks {clk_27Mhz}]
set_false_path -from [get_clocks {clk_27Mhz}]       -to [get_clocks {clk_cpu}]

set_false_path -from [get_clocks {clk_cpu}]         -to [get_clocks {clk_tck}]
set_false_path -from [get_clocks {clk_tck}]         -to [get_clocks {clk_cpu}]

# NOTE: Data bus and ms_io must reach their registers within 4 ns of m_clk (safe up to a 200 MHz RP2350). Comment out to disable.
set_max_delay -from [get_ports {pad_cpu[0] pad_cpu[1] pad_cpu[2] pad_cpu[3] pad_cpu[4] pad_cpu[5] pad_cpu[6] pad_cpu[7] pad_cpu[8] pad_cpu[9] pad_cpu[10] pad_cpu[11] pad_cpu[12] pad_cpu[13] pad_cpu[14] pad_cpu[15] pad_cpu[17]}] -to [get_clocks {clk_cpu}] 4.000
set_min_delay -from [get_ports {pad_cpu[0] pad_cpu[1] pad_cpu[2] pad_cpu[3] pad_cpu[4] pad_cpu[5] pad_cpu[6] pad_cpu[7] pad_cpu[8] pad_cpu[9] pad_cpu[10] pad_cpu[11] pad_cpu[12] pad_cpu[13] pad_cpu[14] pad_cpu[15] pad_cpu[17]}] -to [get_clocks {clk_cpu}] -4.000
