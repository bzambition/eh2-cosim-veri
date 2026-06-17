# SPDX-License-Identifier: Apache-2.0
# NC/Incisive batch waveform setup.
#
# Loaded by irun via `-input nc_waves.tcl` when --waves is enabled.
# The Python runner exports SIM_DIR, and Makefile watch_wave opens the
# generated SHM database with SimVision after the simulation completes.

if { [info exists ::env(SIM_DIR)] } {
    set sim_dir $::env(SIM_DIR)
} else {
    set sim_dir "."
}

file mkdir $sim_dir

database -open "${sim_dir}/waves" -shm -default
probe -create -shm core_eh2_tb_top -depth all -all -memories

run
quit
