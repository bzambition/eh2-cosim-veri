# SPDX-License-Identifier: Apache-2.0
# VCS batch waveform setup.
#
# Loaded by simv via `-ucli -do vcs.tcl` when --waves is enabled.
# The Python runner exports SIM_DIR, and Makefile watch_wave expects the FSDB
# at ${SIM_DIR}/waves.fsdb before launching Verdi.

if { [info exists ::env(SIM_DIR)] } {
    set sim_dir $::env(SIM_DIR)
} else {
    set sim_dir "."
}

file mkdir $sim_dir

fsdbDumpfile "$sim_dir/waves.fsdb"
fsdbDumpvars 0 core_eh2_tb_top

run
quit
