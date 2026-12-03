# Quartus ejecuta el hook desde la raíz del proyecto.
post_message "Craft21: generando firmware y registrando las entradas de compilación"
if {[catch {exec python3 ../../scripts/fpga/preparar_craft21_quartus.py --antes} detalle]} {
    post_message -type error $detalle
    error $detalle
}
post_message $detalle
