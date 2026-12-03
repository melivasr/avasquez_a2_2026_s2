post_message "Craft21: verificando las entradas y registrando el SOF"
if {[catch {exec python3 ../../scripts/fpga/preparar_craft21_quartus.py --despues} detalle]} {
    post_message -type error $detalle
    error $detalle
}
post_message $detalle
