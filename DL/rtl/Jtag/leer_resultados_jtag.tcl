
# quartus_stp -t leer_resultados_jtag.tcl ?opciones?
# Algunas instalaciones de quartus_stp abren el script con otra codificación.
if {[encoding system] ne "utf-8"} {
    encoding system utf-8
    source -encoding utf-8 [info script]
    return
}

# Lee una palabra de 32 bits en el orden en que sale por TDO.
proc leer_palabra {bits indice} {
    set inicio [expr {32 * $indice}]
    # El primer bit recibido en el scan es el bit 0.
    scan [string reverse [string range $bits $inicio [expr {$inicio + 31}]]] %b valor
    return $valor
}

# Comprueba el encabezado y reúne las dos mitades de e².
proc decodificar_resultado {bits} {
    if {![regexp {^[01]{160}$} $bits]} {error "Se esperaban 160 bits binarios"}
    if {[string trim $bits 0] eq ""} {return [dict create valido 0]}
    set estado [leer_palabra $bits 0]
    # Algunos formatos muestran primero el bit más alto. Se reconoce la
    # orientación por la firma y la versión, sin cambiar el orden de TDO.
    if {($estado >> 8) != 0xc42101} {
        set invertido [string reverse $bits]
        if {([leer_palabra $invertido 0] >> 8) == 0xc42101} {
            set bits $invertido
            set estado [leer_palabra $bits 0]
        }
    }
    if {($estado >> 8) != 0xc42101} {
        error [format "Firma o versión inesperada: 0x%08x" $estado]
    }
    set valido [expr {$estado & 1}]
    if {!$valido} {return [dict create valido 0]}
    set terminado [expr {($estado >> 1) & 1}]
    set fallo [expr {($estado >> 2) & 1}]
    set codigo [expr {($estado >> 4) & 7}]
    if {($estado & 0x88) || ($fallo != ($codigo != 0)) || (!$terminado && !$fallo)} {
        error [format "Estado incoherente: 0x%08x" $estado]
    }
    set e2 [expr {([leer_palabra $bits 2] << 32) | [leer_palabra $bits 1]}]
    return [dict create valido 1 terminado $terminado error $fallo codigo $codigo \
        e2 $e2 aciertos [leer_palabra $bits 3] ciclos [leer_palabra $bits 4]]
}

# Muestra el resultado y convierte ciclos a tiempo de placa.
proc mostrar_resultado {resultado} {
    dict with resultado {
        if {$error} {
            puts "Estado: ERROR (código $codigo, FINISHED=$terminado)"
        } else {
            puts "Estado: TERMINADO"
        }
        if {$terminado} {
            puts "e²: $e2"
            puts "Aciertos: $aciertos"
        }
        puts "Ciclos de Craft21: $ciclos"
        puts [format "Tiempo del núcleo a 6.25 MHz: %.5f ms" [expr {$ciclos / 6250.0}]]
    }
}

# Pide al dispositivo una captura completa del registro de datos.
proc capturar_resultado {instancia} {
    return [device_virtual_dr_shift -instance_index $instancia -length 160]
}

# Abre la sesión, selecciona IR 01 y espera una captura válida.
proc leer_por_jtag {cable dispositivo instancia limite} {
    open_device -hardware_name $cable -device_name $dispositivo
    try {
        device_lock -timeout $limite
        try {
            device_virtual_ir_shift -instance_index $instancia -ir_value 1 -no_captured_ir_value
            set limite_ms [expr {[clock milliseconds] + $limite}]
            # Una captura interrumpida por reset puede conservar los primeros bits.
            # Se exige una segunda captura idéntica antes de publicar los datos.
            while {[clock milliseconds] < $limite_ms} {
                set primera [capturar_resultado $instancia]
                set segunda [capturar_resultado $instancia]
                if {$primera eq $segunda} {
                    set resultado [decodificar_resultado $segunda]
                    if {[dict get $resultado valido]} {return $resultado}
                }
                after 20
            }
            error "Tiempo agotado esperando un resultado válido"
        } finally {
            catch {device_virtual_ir_shift -instance_index $instancia -ir_value 0 -no_captured_ir_value}
            catch {device_unlock}
        }
    } finally {
        catch {close_device}
    }
}

# Usa el nombre indicado o la única opción disponible.
proc elegir_dispositivo {tipo candidatos pedido} {
    if {$pedido ne ""} {
        if {$pedido ni $candidatos} {error "$tipo '$pedido' no disponible. Opciones: $candidatos"}
        return $pedido
    }
    if {[llength $candidatos] != 1} {error "Indique $tipo. Opciones detectadas: $candidatos"}
    return [lindex $candidatos 0]
}

# Prueba la decodificación sin conectar la placa.
proc probar_orden_bits {} {
    # Estado C4210103, e² 01234567:89ABCDEF, aciertos A5C36912, ciclos 10203040.
    set bits [join {
        11000000100000001000010000100011
        11110111101100111101010110010001
        11100110101000101100010010000000
        01001000100101101100001110100101
        00000010000011000000010000001000
    } ""]
    set esperado [dict create valido 1 terminado 1 error 0 codigo 0 \
        e2 81985529216486895 aciertos 2781047058 ciclos 270544960]
    if {[decodificar_resultado $bits] ne $esperado ||
        [decodificar_resultado [string reverse $bits]] ne $esperado} {
        error "Falló el patrón de orden de bits"
    }
    if {[dict get [decodificar_resultado [string repeat 0 160]] valido]} {error "Reset aceptado"}
    if {![catch {decodificar_resultado [string replace $bits 31 31 0]}]} {error "Firma inválida aceptada"}
    puts "PASS patrón asimétrico de 160 bits"
}

# Procesa las opciones y selecciona el cable y el dispositivo.
proc ejecutar_lector {args} {
    if {$args eq "--self-test"} {probar_orden_bits; return}
    if {[llength $args] == 2 && [lindex $args 0] eq "--bits"} {
        set resultado [decodificar_resultado [lindex $args 1]]
        if {![dict get $resultado valido]} {error "Captura pendiente"}
        puts "Captura simulada"
        mostrar_resultado $resultado
        return
    }
    set opciones [dict create --cable "" --dispositivo "" --instancia 0 --timeout-ms 5000]
    if {[llength $args] % 2} {error "Use pares opción valor: [dict keys $opciones]"}
    foreach {opcion valor} $args {
        if {![dict exists $opciones $opcion]} {error "Opción desconocida: $opcion"}
        dict set opciones $opcion $valor
    }
    set instancia [dict get $opciones --instancia]
    set limite [dict get $opciones --timeout-ms]
    if {![string is integer -strict $instancia] || $instancia < 0 ||
        ![string is integer -strict $limite] || $limite < 1} {error "Índice o timeout inválido"}
    set cable [elegir_dispositivo --cable [get_hardware_names] [dict get $opciones --cable]]
    set dispositivos [get_device_names -hardware_name $cable]
    if {[dict get $opciones --dispositivo] eq ""} {
        set dispositivos [lsearch -all -inline -regexp -nocase $dispositivos {5CSE}]
    }
    set dispositivo [elegir_dispositivo --dispositivo $dispositivos [dict get $opciones --dispositivo]]
    puts "Cable: $cable | FPGA: $dispositivo | instancia virtual: $instancia"
    set resultado [leer_por_jtag $cable $dispositivo $instancia $limite]
    mostrar_resultado $resultado
    if {[dict get $resultado error]} {error "Craft21 informó un error"}
}

if {[catch {ejecutar_lector {*}$argv} mensaje]} {
    puts stderr "ERROR: $mensaje"
    exit 1
}
