# NativeLink puede iniciar Questa desde un subdirectorio del proyecto.
if {![file exists de1_soc_craft21.qpf]} {
    set proyecto [file dirname [file normalize [info script]]]
    if {![file exists [file join $proyecto de1_soc_craft21.qpf]]} {
        set proyecto [file normalize ../..]
    }
    cd $proyecto
}
if {![file exists programs/data_words.hex]} {error "Faltan las imágenes del proyecto de placa"}
onerror {quit -code 1}
# NativeLink ya compila y carga el banco antes de llamar este script.
if {[catch {examine sim:/tb_de1_soc_craft21/clk}]} {
    if {![file isdirectory work]} {vlib work}
    set qsf [open de1_soc_craft21.qsf]
    set fuentes {}
    foreach linea [split [read $qsf] "\n"] {
        if {[regexp {^set_global_assignment -name SYSTEMVERILOG_FILE (\S+)} $linea -> fuente]} {
            lappend fuentes $fuente
        }
    }
    close $qsf
    vlog -sv +define+SYNTHESIS=1 {*}$fuentes ../cpu/tb/tb_de1_soc_craft21.sv
    vsim -onfinish stop -voptargs=+acc work.tb_de1_soc_craft21
}
# Observa el control de la corrida sin volcar todas las memorias de las lanes.
set placa sim:/tb_de1_soc_craft21/dut
set sistema $placa/system_dut
set esclavo $sistema/accelerator/u_avs
foreach {grupo ruta senales} [list \
    Relojes $placa {CLOCK_50 core_clk reset DRAM_CLK} \
    SDRAM $placa {DRAM_CKE DRAM_ADDR DRAM_BA DRAM_DQ DRAM_RAS_N DRAM_CAS_N DRAM_WE_N mem_req mem_ready mem_done} \
    Inicio $sistema {iniciar iniciado reset_cpu config_valida n_epochs n_images} \
    CPU $sistema/cpu {pcF instrF stall_mem stallIF flushD flushE we_memMEM wb_commit wdWB} \
    Avalon $sistema {address read write waitrequest writedata readdata aceptado elegir_jtag destino_lectura} \
    Registros $esclavo {arg_reg cmd_valid_r cmd_op_r busy_eff done_eff err cyc_busy ciclos_fases ep_e2 ep_hits} \
    Motor $esclavo/u_motor {st lay img px_addr lb_addr} \
    Resultados $sistema {terminado error_code ciclos_cpu transacciones ciclos_espera} \
    JTAG $placa/resultados {tck tdi tdo ir capturar desplazar actualizar solicitud_core respuesta estado dir_core op_core fallo ocupado}] {
    foreach senal $senales {
        add wave -group $grupo $ruta/$senal
    }
}
run -all
