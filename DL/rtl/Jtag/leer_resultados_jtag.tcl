
# quartus_stp -t leer_resultados_jtag.tcl ?opciones?
# Algunas instalaciones de quartus_stp abren el script con otra codificación.
if {[encoding system] ne "utf-8"} {
    encoding system utf-8
    source -encoding utf-8 [info script]
    return
}

set frecuencia_nucleo_hz 10000000

# Lee una palabra de 32 bits en el orden en que sale por TDO.
proc leer_palabra {bits indice} {
    set inicio [expr {32 * $indice}]
    # El primer bit recibido en el scan es el bit 0.
    scan [string reverse [string range $bits $inicio [expr {$inicio + 31}]]] %b valor
    return $valor
}

# Cada índice corresponde a una palabra de la ventana MMIO.
proc leer_registro {instancia registro limite} {
    transaccion_jtag $instancia [expr {0x10000 + 4*$registro}] $limite 1
}

proc leer_resultado {instancia limite estado} {
    if {($estado >> 8) != 0xc42102 || !($estado & 1)} {
        error "Estado terminal o versión inválidos"
    }
    set terminado [expr {($estado >> 1) & 1}]
    set fallo [expr {($estado >> 2) & 1}]
    set codigo [expr {($estado >> 4) & 7}]
    if {$terminado == $fallo || $fallo != ($codigo != 0)} {error "Estado terminal incoherente"}
    set e2 0
    set aciertos 0
    if {$terminado} {
        set bajo [leer_registro $instancia 0x0a $limite]
        set alto [leer_registro $instancia 0x0b $limite]
        set e2 [expr {($alto << 32) | $bajo}]
        set aciertos [leer_registro $instancia 0x0c $limite]
    }
    return [dict create valido 1 terminado $terminado error $fallo codigo $codigo \
        e2 $e2 aciertos $aciertos ciclos [leer_registro $instancia 0x17 $limite]]
}

# Muestra el resultado y convierte ciclos a tiempo de placa.
proc mostrar_resultado {resultado} {
    global frecuencia_nucleo_hz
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
        puts [format "Tiempo del núcleo a %g MHz: %.5f ms" \
            [expr {$frecuencia_nucleo_hz / 1e6}] [expr {1000.0*$ciclos / $frecuencia_nucleo_hz}]]
    }
}

proc leer_perfil {instancia limite} {
    set perfil [dict create]
    foreach campo {cfg imagenes busy loadx forward delta backward update espera transacciones} \
        indice {0x0d 0x15 0x04 0x05 0x06 0x07 0x08 0x09 0x1a 0x19} {
        dict set perfil $campo [leer_registro $instancia $indice $limite]
    }
    return $perfil
}

proc exportar_historial {ruta instancia limite resultado perfil estado} {
    global frecuencia_nucleo_hz
    set inicio [clock microseconds]
    device_virtual_ir_shift -instance_index $instancia -ir_value 3 -no_captured_ir_value
    set epocas [leer_registro $instancia 20 $limite]
    set imagenes [leer_registro $instancia 21 $limite]
    if {$epocas == 0 || $imagenes == 0} {
        error "No hay historial de un experimento dinámico"
    }
    set registros {}
    set hz $frecuencia_nucleo_hz
    set ocupado 0
    for {set epoca 0} {$epoca < $epocas} {incr epoca} {
        set palabras {}
        for {set i 0} {$i < 10} {incr i} {
            lappend palabras [transaccion_jtag $instancia [expr {0x20000 + 40*$epoca + 4*$i}] $limite 1]
        }
        lassign $palabras lo hi hits busy loadx forward delta backward update ciclos
        set e2 [expr {($hi << 32) | $lo}]
        set tiempo [expr {double($ciclos) / $hz}]
        incr ocupado $busy
        lappend registros [list [expr {$epoca+1}] $imagenes $epocas $e2 $hits $busy $loadx \
            $forward $delta $backward $update $ciclos $tiempo [expr {$tiempo/$imagenes}] \
            [expr {$imagenes/$tiempo}] [expr {double($busy)/$ciclos}] \
            [expr {$e2/4294967296.0/10/$imagenes}] [expr {double($hits)/$imagenes}]]
    }
    if {[leer_registro $instancia 0x18 $limite] != $estado} {
        error "La captura cambió durante la lectura de épocas"
    }
    puts [format "Historial JTAG: %d bytes, %.6f s" \
        [expr {40*$epocas}] [expr {([clock microseconds]-$inicio)/1e6}]]
    set total [dict get $resultado ciclos]
    puts "Configuración ejecutada: $epocas época(s), $imagenes imagen(es) por época"
    set archivo [open $ruta w]
    try {
        puts $archivo "epoca,imagenes,epocas,e2_q32,aciertos,busy,loadx,forward,delta,backward,update,ciclos_epoca,segundos_epoca,segundos_imagen,imagenes_por_segundo,utilizacion,mse,accuracy,cfg,hz,ciclos_cpu_total,ciclos_espera_avalon,transacciones_avalon,segundos_total,utilizacion_total,throughput_total"
        foreach fila $registros {
            lassign $fila epoca _ _ e2 hits _ _ _ _ _ _ ciclos tiempo _ _ utilizacion mse accuracy
            puts [format "Época %d | e²=%s | aciertos=%d | ciclos=%d | %.6g s | MSE=%.6g | accuracy=%.2f%% | utilización=%.2f%%" \
                $epoca $e2 $hits $ciclos $tiempo $mse [expr {100*$accuracy}] [expr {100*$utilizacion}]]
            puts $archivo [join [list {*}$fila [dict get $perfil cfg] $hz $total \
                [dict get $perfil espera] [dict get $perfil transacciones] \
                [expr {double($total)/$hz}] [expr {double($ocupado)/$total}] \
                [expr {double($epocas*$imagenes)*$hz/$total}]] ,]
        }
    } finally {
        close $archivo
    }
}

# El mismo IR consulta el estado y lee todos los destinos.
proc leer_por_jtag {cable dispositivo instancia limite csv checksum binario lfsr automatizado} {
    unset -nocomplain ::jtag_etiqueta ::jtag_reversa
    open_device -hardware_name $cable -device_name $dispositivo
    try {
        device_lock -timeout $limite
        try {
            device_virtual_ir_shift -instance_index $instancia -ir_value 3 -no_captured_ir_value
            set plazo [expr {[clock milliseconds] + $limite}]
            while {[clock milliseconds] < $plazo} {
                try {
                    if {$automatizado} {
                        set control [leer_registro $instancia 0x1b $limite]
                        if {($control >> 8) != 0xc42103} {error "RUN_CONTROL incompatible"}
                        set estado [expr {0xc4210200 | ($control & 255)}]
                    } else {
                        set estado [leer_registro $instancia 0x18 $limite]
                    }
                } trap {CRAFT21 OCUPADO} {} {
                    after 20
                    continue
                }
                if {($estado >> 8) != 0xc42102} {error "Versión de RUN_STATE incompatible"}
                if {!($estado & 1)} {
                    after [expr {$automatizado ? 100 : 20}]
                    continue
                }
                set resultado [leer_resultado $instancia $limite $estado]
                if {$csv ne "" && [dict get $resultado terminado]} {
                    set perfil [leer_perfil $instancia $limite]
                    exportar_historial $csv $instancia $limite $resultado $perfil $estado
                }
                if {[leer_registro $instancia 0x18 $limite] != $estado} {
                    error "Cambió la corrida durante la lectura"
                }
                if {$lfsr ne "" && [dict get $resultado terminado]} {
                    exportar_lfsr $lfsr $instancia $limite $estado
                }
                return [agregar_checksum $resultado $instancia $limite $checksum $binario $estado]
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

# El hardware devuelve el parámetro con signo extendido a 32 bits.
proc fnv_palabra {hash palabra} {
    for {set bit 0} {$bit < 32} {incr bit 8} {
        set hash [expr {(($hash ^ (($palabra >> $bit) & 255)) * 1099511628211) & 0xffffffffffffffff}]
    }
    return $hash
}

# Captura de 64 bits. El firmware devuelve una firma, estado y etiqueta.
proc sondear_ir11 {instancia} {
    set bits [device_virtual_dr_shift -instance_index $instancia -length 64 -dr_value [string repeat 0 64]]
    if {![regexp {^[01]{64}$} $bits]} {error "Respuesta IR 11 inválida"}
    set respuestas {}
    set anterior 0
    foreach reversa {0 1} orientacion [list $bits [string reverse $bits]] {
        if {[info exists ::jtag_reversa] && $reversa != $::jtag_reversa} {continue}
        set cabecera [leer_palabra $orientacion 1]
        if {($cabecera >> 26) == 0x2b} {
            lappend respuestas [list [expr {($cabecera >> 24) & 3}] \
                [expr {($cabecera >> 22) & 3}] [expr {$cabecera & 0x3fffff}] [leer_palabra $orientacion 0] $reversa]
        } elseif {($cabecera >> 22) == 0x2d1} {
            set anterior 1
        }
    }
    if {![llength $respuestas] && $anterior} {error "Protocolo IR 11 anterior. Cargue el SOF de esta revisión."}
    return $respuestas
}

proc enviar_ir11 {instancia operacion etiqueta direccion valor} {
    set solicitud [format %016llx [expr {0x8000000000000000 | ($operacion << 61) |
                                         ($etiqueta << 59) |
                                         (($valor & 0xffffffff) << 22) | $direccion}]]
    device_virtual_dr_shift -instance_index $instancia -length 64 -value_in_hex \
        -dr_value $solicitud -no_captured_dr_value
}

proc identificar_ir11 {instancia plazo} {
    global jtag_etiqueta jtag_reversa
    set etiqueta 0
    while {[clock milliseconds] < $plazo} {
        set etiqueta [expr {($etiqueta + 1) & 3}]
        set valor [expr {[clock microseconds] & 0xffffffff}]
        enviar_ir11 $instancia 0 $etiqueta 0 $valor
        for {set intento 0} {$intento < 8 && [clock milliseconds] < $plazo} {incr intento} {
            foreach respuesta [sondear_ir11 $instancia] {
                lassign $respuesta estado eco dir dato reversa
                if {$estado == 2 && $eco == $etiqueta && $dir == 0 &&
                    $dato == ($valor ^ 0xc42102a5)} {
                    set jtag_etiqueta $etiqueta
                    set jtag_reversa $reversa
                    return
                }
            }
        }
    }
    error "No se pudo identificar IR 11. Revise la revisión del SOF y SW0."
}

proc transaccion_jtag {instancia direccion limite operacion {valor 0}} {
    global jtag_etiqueta
    set plazo [expr {[clock milliseconds] + $limite}]
    if {![info exists jtag_etiqueta]} {identificar_ir11 $instancia $plazo}
    set jtag_etiqueta [expr {($jtag_etiqueta + 1) & 3}]
    enviar_ir11 $instancia $operacion $jtag_etiqueta $direccion $valor
    while {[clock milliseconds] < $plazo} {
        foreach respuesta [sondear_ir11 $instancia] {
            lassign $respuesta estado etiqueta eco dato
            if {$estado == 0} {
                unset -nocomplain jtag_etiqueta ::jtag_reversa
                error "La sesión JTAG se reinició durante la transacción"
            }
            if {$etiqueta != $jtag_etiqueta || $eco != $direccion} {continue}
            if {$estado == 2} {return $dato}
            if {$estado == 3 && $dato == 1} {
                return -code error -errorcode {CRAFT21 OCUPADO} "Avalon reservado a Craft21"
            }
            if {$estado == 3} {
                return -code error -errorcode {CRAFT21 RECHAZADO} \
                    [format "Acceso JTAG rechazado (op=%d, dirección=0x%06x)" $operacion $direccion]
            }
        }
    }
    unset -nocomplain jtag_etiqueta
    error [format "Tiempo agotado en IR 11, dirección 0x%06x. Compruebe SW0." $direccion]
}

proc escribir_registro {instancia registro valor limite} {
    transaccion_jtag $instancia [expr {0x10000 + 4*$registro}] $limite 2 $valor
}

proc restaurar_parametros {instancia prefijo limite} {
    foreach capa {1 2 3} filas {128 64 10} columnas {784 128 64} {
        foreach tipo {W b lf} clase {0 1 2} ancho {6 6 8} {
            set archivo [open "${prefijo}_${tipo}${capa}_pre.hex"]
            try {set palabras [regexp -all -inline {\S+} [read $archivo]]} finally {close $archivo}
            set cantidad [expr {$tipo eq "W" ? $filas * $columnas : $filas}]
            if {[llength $palabras] != $cantidad} {error "Dimensión incorrecta de $tipo$capa"}
            escribir_registro $instancia 0x10 [expr {($clase << 20) | ($capa << 18)}] $limite
            foreach palabra $palabras {
                if {![regexp [format {^[0-9a-fA-F]{%d}$} $ancho] $palabra]} {
                    error "Formato inválido en $tipo$capa"
                }
                scan $palabra %x valor
                escribir_registro $instancia 0x11 $valor $limite
            }
            puts "Cargado $tipo$capa ($cantidad palabras)"
        }
    }
}

proc comprobar_sdram {instancia limite} {
    if {([leer_registro $instancia 0x20 $limite] & 1) == 0} {
        error "SDRAM en inicialización. Libere SW0 y vuelva a consultar."
    }
}

# Prueba de direcciones representativas en el modo sin dataset declarado.
proc probar_sdram {instancia limite} {
    comprobar_sdram $instancia $limite
    if {[leer_registro $instancia 0x21 $limite] != 0} {
        error "Pruebe la SDRAM antes de cargar un dataset, tras programar el SOF"
    }
    set inicio [clock microseconds]
    set patrones {0x0 0x0000ffff 0x7fc 0xffff0000 0x800 0xaaaa5555
                  0x1000000 0x55aa33cc 0x2000000 0x0891cb32 0x3fffffc 0x3210abcd}
    foreach {dir valor} $patrones {
        escribir_registro $instancia 0x22 $dir $limite
        escribir_registro $instancia 0x23 $valor $limite
    }
    foreach etapa {inmediata retención} {
        if {$etapa eq "retención"} {after 200}
        set errores {}
        foreach {dir valor} $patrones {
            escribir_registro $instancia 0x22 $dir $limite
            set obtenido [leer_registro $instancia 0x23 $limite]
            if {$obtenido != $valor} {
                lappend errores [format "0x%08x: esperado 0x%08x, leído 0x%08x" $dir $valor $obtenido]
            }
        }
        if {[llength $errores]} {
            error "Patrón SDRAM incorrecto en lectura $etapa:\n[join $errores \n]"
        }
    }
    puts [format "PASS SDRAM. Patrones, direccionamiento y retención: %.3f s" \
        [expr {([clock microseconds]-$inicio)/1e6}]]
}

# Usa el orden de captura detectado por el eco de IR 11.
proc capturar_bloque {instancia largo} {
    set bits [device_virtual_dr_shift -instance_index $instancia -length $largo \
        -dr_value [string repeat 0 $largo]]
    if {[string length $bits] != $largo} {error "Scan VJTAG incompleto"}
    if {$::jtag_reversa} {set bits [string reverse $bits]}
    if {([leer_palabra $bits 0] & 63) != 0x2b} {
        error "SOF sin protocolo de bloques. Use --jtag-mode palabra."
    }
    return $bits
}

proc transferir_bloque {instancia palabras leer limite} {
    set n [llength $palabras]
    set largo [expr {32 + 32*$n}]
    set id [expr {($::jtag_bloque_id + 1) & 65535}]
    set control [expr {($leer << 31) | ($n << 24) | ($id << 8)}]
    set trama ""
    if {!$leer} {
        foreach palabra [lreverse $palabras] {append trama [format %08x $palabra]}
    }
    append trama [format %08x [expr {$control | 0xa5}]]
    # Si se pierde la confirmación se repite el mismo ID, nunca uno nuevo.
    for {set intento 0} {$intento < 2} {incr intento} {
        device_virtual_dr_shift -instance_index $instancia -length [expr {$leer ? 32 : $largo}] \
            -dr_value $trama -value_in_hex -no_captured_dr_value
        set plazo [expr {[clock milliseconds] + $limite}]
        while {[clock milliseconds] < $plazo} {
            set respuesta [leer_palabra [capturar_bloque $instancia 32] 0]
            set estado [expr {($respuesta >> 6) & 3}]
            if {$estado == 0 && $::jtag_bloque_visto} {error "Se reinició la sesión de bloques"}
            if {$estado < 2 || (($respuesta >> 8) & 65535) != $id} {continue}
            if {$estado != 2 || ($respuesta & 0xffffff00) != $control} {
                error "Bloque rechazado o inválido. Reinicie la carga del dataset."
            }
            if {$leer} {
                set bits [capturar_bloque $instancia $largo]
                if {[leer_palabra $bits 0] != $respuesta} {error "Cambió la respuesta del bloque"}
                for {set i 0} {$i < $n} {incr i} {
                    if {[leer_palabra $bits [expr {$i+1}]] != [lindex $palabras $i]} {
                        error "La lectura SDRAM difiere del IDX. El dataset sigue inválido."
                    }
                }
            }
            set ::jtag_bloque_id $id
            set ::jtag_bloque_visto 1
            return
        }
    }
    error "Timeout en bloque $id. Reinicie la carga del dataset."
}

# MNIST IDX: primer bloque de imágenes seguido por el bloque de etiquetas.
proc transferir_idx {instancia limite ruta cabecera cantidad leer} {
    set archivo [open $ruta rb]
    try {
        seek $archivo $cabecera
        set offset 0
        while {$offset < $cantidad} {
            set bloque [expr {min(16384,$cantidad-$offset)}]
            set bytes [read $archivo $bloque]
            if {[string length $bytes] != $bloque} {error "IDX truncado: $ruta"}
            incr offset [string length $bytes]
            # El único fragmento no múltiplo de cuatro está al final de las etiquetas.
            append bytes [string repeat \x00 [expr {(-[string length $bytes]) & 3}]]
            binary scan $bytes iu* palabras
            if {$::jtag_modo eq "bloque"} {
                for {set i 0} {$i < [llength $palabras]} {incr i 64} {
                    transferir_bloque $instancia [lrange $palabras $i [expr {$i+63}]] $leer $limite
                }
                continue
            }
            foreach palabra $palabras {
                if {$leer} {
                    if {[leer_registro $instancia 0x23 $limite] != $palabra} {
                        error "SDRAM distinta de $ruta. El dataset sigue inválido."
                    }
                } else {
                    escribir_registro $instancia 0x23 $palabra $limite
                }
            }
        }
    } finally {
        close $archivo
    }
}

proc cargar_dataset_sdram {instancia limite directorio cantidad {verificar 0}} {
    comprobar_sdram $instancia $limite
    set pixeles [file join $directorio train-images-idx3-ubyte]
    set etiquetas [file join $directorio train-labels-idx1-ubyte]
    foreach archivo [list $pixeles $etiquetas] largo {16 8} {
        set f [open $archivo rb]
        try {set encabezado [read $f $largo]} finally {close $f}
        if {[binary scan $encabezado I* campos] != 1} {error "Cabecera IDX incompleta: $archivo"}
        lassign $campos magic muestras filas cols
        if {$muestras eq "" || $cantidad > $muestras ||
            ($largo == 16 && ($magic != 2051 || $filas ne "28" || $cols ne "28")) ||
            ($largo == 8 && $magic != 2049)} {error "Formato IDX inválido: $archivo"}
        if {[file size $archivo] < $largo + $cantidad * ($largo == 16 ? 784 : 1)} {
            error "IDX truncado: $archivo"
        }
    }
    set f [open $etiquetas rb]
    try {
        seek $f 8
        binary scan [read $f $cantidad] cu* clases
    } finally {close $f}
    foreach clase $clases {
        if {$clase > 9} {error "Etiqueta MNIST fuera de rango: $clase"}
    }
    if {$verificar} {
        if {([leer_registro $instancia 0x20 $limite] & 3) != 3 ||
            [leer_registro $instancia 0x21 $limite] != $cantidad} {
            error "SDRAM no tiene un dataset confirmado de $cantidad imágenes"
        }
        set operaciones {verificación}
        set modos {1}
    } else {
        escribir_registro $instancia 0x21 $cantidad $limite
        set operaciones {carga verificación}
        set modos {0 1}
    }
    set total [expr {785*$cantidad}]
    foreach operacion $operaciones leer $modos {
        escribir_registro $instancia 0x22 0 $limite
        set inicio [clock microseconds]
        if {$::jtag_modo eq "bloque"} {
            device_virtual_ir_shift -instance_index $instancia -ir_value [expr {$leer ? 2 : 1}] -no_captured_ir_value
            set previo [leer_palabra [capturar_bloque $instancia 32] 0]
            set ::jtag_bloque_id [expr {($previo >> 8) & 65535}]
            set ::jtag_bloque_visto [expr {($previo >> 6) & 3}]
        }
        transferir_idx $instancia $limite $pixeles 16 [expr {784*$cantidad}] $leer
        transferir_idx $instancia $limite $etiquetas 8 $cantidad $leer
        if {$::jtag_modo eq "bloque"} {
            device_virtual_ir_shift -instance_index $instancia -ir_value 3 -no_captured_ir_value
        }
        set segundos [expr {max(1,[clock microseconds]-$inicio)/1e6}]
        puts [format "SDRAM %s: %d bytes, %.3f s, %.1f bytes/s" \
            $operacion $total $segundos [expr {$total/$segundos}]]
    }
    if {!$verificar} {escribir_registro $instancia 0x24 1 $limite}
    if {([leer_registro $instancia 0x20 $limite] & 3) != 3} {error "SDRAM no confirmó el dataset"}
}

proc configurar_experimento {cable dispositivo instancia limite epocas imagenes restaurar dataset cantidad prueba solo_carga reset iniciar verificar} {
    unset -nocomplain ::jtag_etiqueta ::jtag_reversa
    open_device -hardware_name $cable -device_name $dispositivo
    try {
        device_lock -timeout $limite
        try {
            set consulta [expr {$epocas eq "" && $imagenes eq "" && $restaurar eq "" && !$prueba && $dataset eq ""}]
            device_virtual_ir_shift -instance_index $instancia -ir_value 3 -no_captured_ir_value
            if {$reset || $iniciar} {
                set control [leer_registro $instancia 0x1b $limite]
                if {($control >> 8) != 0xc42103} {error "RUN_CONTROL incompatible. Programe el SOF actualizado."}
                if {$reset} {escribir_registro $instancia 0x1b 1 $limite}
            }
            try {
                set id [leer_registro $instancia 0 $limite]
            } trap {CRAFT21 OCUPADO} {mensaje opciones} {
                if {!$consulta} {return -options $opciones $mensaje}
                puts "Estado: EJECUCIÓN (Avalon reservado a Craft21)"
                return
            }
            set cfg [leer_registro $instancia 13 $limite]
            set capacidad [leer_registro $instancia 22 $limite]
            if {$id != 0x444c0100 || $capacidad == 0} {error "Diseño dinámico inaccesible. Libere SW0 con SW1 en 0."}
            set max_epocas [expr {$capacidad >> 16}]
            set max_imagenes [expr {$capacidad & 65535}]
            if {$prueba} {
                probar_sdram $instancia $limite
                return
            }
            set actuales [leer_registro $instancia 20 $limite]
            set imagenes_actuales [leer_registro $instancia 21 $limite]
            puts [format "ID=%08x CFG=%08x | máximo épocas=%d imágenes=%d | configuración=%d x %d" \
                $id $cfg $max_epocas $max_imagenes $actuales $imagenes_actuales]
            if {$consulta} {
                if {$max_imagenes > 2} {
                    set sdram [leer_registro $instancia 0x20 $limite]
                    set muestras [leer_registro $instancia 0x21 $limite]
                    puts [format "SDRAM_STATUS=0x%08X | lista=%d dataset válido=%d ocupada=%d | DATASET_SIZE=0x%08X | imágenes cargadas=%d" \
                        $sdram [expr {$sdram & 1}] [expr {($sdram >> 1) & 1}] \
                        [expr {($sdram >> 2) & 1}] $muestras $muestras]
                }
                set estado [leer_registro $instancia 0x18 $limite]
                puts [format "Estado del sistema: 0x%08X" $estado]
                if {$estado & 1} {mostrar_resultado [leer_resultado $instancia $limite $estado]} else {puts "Estado: ESPERA"}
                return
            }
            if {$solo_carga} {
                if {$max_imagenes <= 2} {error "La revisión FPGA no tiene dataset SDRAM"}
                if {$actuales != 0 || ([leer_registro $instancia 0x18 $limite] & 1)} {
                    error "Para reemplazar el dataset, baje SW1 y aplique y libere SW0."
                }
                if {![string is integer -strict $cantidad] || $cantidad < 1 || $cantidad > $max_imagenes} {
                    error "Indique --dataset-count 1..$max_imagenes"
                }
                cargar_dataset_sdram $instancia $limite $dataset $cantidad $verificar
                puts "Dataset confirmado en SDRAM ($cantidad imágenes)."
                return
            }
            if {![string is integer -strict $epocas] || $epocas < 1 || $epocas > $max_epocas ||
                ![string is integer -strict $imagenes] || $imagenes < 1 || $imagenes > $max_imagenes} {
                error "Indique --epochs 1..$max_epocas y --images 1..$max_imagenes"
            }
            if {[leer_registro $instancia 0x18 $limite] & 1} {
                error "La corrida anterior ya terminó. Baje SW1, active y libere SW0 y vuelva a configurar. El RTL actual conserva el dataset confirmado en SDRAM."
            }
            escribir_registro $instancia 0x14 0 $limite
            if {$max_imagenes > 2} {
                if {$epocas*$imagenes > 300000} {error "Límite de 300000 muestras totales por corrida"}
                if {$dataset ne ""} {
                    if {$cantidad eq ""} {set cantidad $imagenes}
                    if {![string is integer -strict $cantidad] || $cantidad < $imagenes || $cantidad > $max_imagenes} {
                        error "Cantidad del dataset fuera de rango"
                    }
                    cargar_dataset_sdram $instancia $limite $dataset $cantidad
                }
                set sdram [leer_registro $instancia 0x20 $limite]
                set muestras [leer_registro $instancia 0x21 $limite]
                set diagnostico [format "SDRAM_STATUS=0x%08X DATASET_SIZE=0x%08X" $sdram $muestras]
                if {($sdram & 1) == 0} {error "SDRAM sin inicializar. $diagnostico"}
                if {($sdram & 2) == 0} {error "Dataset SDRAM sin confirmar. $diagnostico"}
                if {$imagenes > $muestras} {
                    error "Se solicitaron $imagenes imágenes y hay $muestras residentes. $diagnostico"
                }
            } elseif {$dataset ne ""} {error "La revisión FPGA no tiene dataset SDRAM"}
            if {$restaurar ne ""} {
                set inicio [clock microseconds]
                restaurar_parametros $instancia $restaurar $limite
                puts [format "Restauración JTAG: %.6f s (109588 palabras)" \
                    [expr {([clock microseconds]-$inicio)/1e6}]]
            }
            escribir_registro $instancia 0x15 $imagenes $limite
            escribir_registro $instancia 0x03 4 $limite
            escribir_registro $instancia 0x14 $epocas $limite
            if {[leer_registro $instancia 20 $limite] != $epocas ||
                [leer_registro $instancia 21 $limite] != $imagenes} {
                error "La FPGA no confirmó la configuración"
            }
            if {$iniciar} {
                escribir_registro $instancia 0x1b 2 $limite
                if {([leer_registro $instancia 0x1b $limite] & 9) == 0} {error "La FPGA no inició"}
                puts "Configuración verificada. Corrida iniciada por JTAG."
            } else {
                puts "Configuración verificada. Active SW1 para iniciar."
            }
        } finally {
            catch {device_virtual_ir_shift -instance_index $instancia -ir_value 0 -no_captured_ir_value}
            catch {device_unlock}
        }
    } finally {
        catch {close_device}
    }
}

proc exportar_lfsr {ruta instancia limite estado} {
    set datos ""
    foreach capa {1 2 3} filas {128 64 10} {
        escribir_registro $instancia 0x12 [expr {(2 << 20) | ($capa << 18)}] $limite
        for {set fila 0} {$fila < $filas} {incr fila} {
            append datos [binary format i [leer_registro $instancia 0x13 $limite]]
        }
    }
    if {[leer_registro $instancia 0x18 $limite] != $estado} {
        error "Cambió la corrida mientras se leían las semillas"
    }
    set archivo [open $ruta wb]
    try {puts -nonewline $archivo $datos} finally {close $archivo}
    puts "Estados LFSR exportados: 202 palabras"
}

proc agregar_checksum {resultado instancia limite habilitado binario estado} {
    if {(!$habilitado && $binario eq "") || ![dict get $resultado terminado]} {return $resultado}
    device_virtual_ir_shift -instance_index $instancia -ir_value 3 -no_captured_ir_value
    set inicio [clock microseconds]
    set hash 1469598103934665603
    set archivo ""
    if {$binario ne ""} {
        set archivo [file tempfile temporal "${binario}.XXXXXX"]
        fconfigure $archivo -translation binary
    }
    try {
        foreach capa {1 2 3} filas {128 64 10} columnas {784 128 64} {
            foreach tipo {W b} clase {0 1} cantidad [list [expr {$filas * $columnas}] $filas] {
                puts "Leyendo $tipo$capa desde la FPGA"
                escribir_registro $instancia 0x12 [expr {($clase << 20) | ($capa << 18)}] $limite
                for {set i 0} {$i < $cantidad} {incr i} {
                    set palabra [leer_registro $instancia 0x13 $limite]
                    set hash [fnv_palabra $hash $palabra]
                    if {$archivo ne ""} {puts -nonewline $archivo [binary format i $palabra]}
                }
            }
        }
        if {[leer_registro $instancia 0x18 $limite] != $estado} {
            error "La captura cambió durante la extracción"
        }
        if {$archivo ne ""} {
            close $archivo
            set archivo ""
            file rename -force -- $temporal $binario
        }
    } finally {
        if {$archivo ne ""} {catch {close $archivo}}
        if {[info exists temporal]} {file delete -- $temporal}
    }
    puts [format "Recuperación JTAG: %.3f s (109386 palabras)" \
        [expr {([clock microseconds]-$inicio)/1e6}]]
    dict set resultado checksum [format %016llx $hash]
    return $resultado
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
    set bits [string reverse [format %064b 0xada1000089abcdef]]
    if {[leer_palabra $bits 0] != 0x89abcdef || [leer_palabra $bits 1] != 0xada10000} {
        error "Falló el patrón asimétrico de IR 11"
    }
    puts "PASS patrón asimétrico de 64 bits"
}

proc ejecutar_lector {args} {
    if {$args eq "--self-test"} {probar_orden_bits; return}
    set opciones [dict create --csv "" --cable "" --dispositivo "" --instancia 0 --timeout-ms 5000 \
                              --checksum 0 --epochs "" --images "" --restore "" --info 0 --expected "" --params-bin "" --lfsr-bin "" --dataset-dir "" --dataset-count "" --load-dataset 0 --sdram-test 0 --jtag-mode bloque --reset-run 0 --start 0 --automated 0 --verify-dataset 0]
    if {[llength $args] % 2} {error "Use pares opción valor: [dict keys $opciones]"}
    foreach {opcion valor} $args {
        if {![dict exists $opciones $opcion]} {error "Opción desconocida: $opcion"}
        dict set opciones $opcion $valor
    }
    set ::jtag_modo [dict get $opciones --jtag-mode]
    if {$::jtag_modo ni {bloque palabra}} {error "Use --jtag-mode bloque o palabra"}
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
    set epocas [dict get $opciones --epochs]
    set imagenes [dict get $opciones --images]
    set restaurar [dict get $opciones --restore]
    set dataset [dict get $opciones --dataset-dir]
    set cantidad [dict get $opciones --dataset-count]
    set prueba [dict get $opciones --sdram-test]
    set solo_carga [dict get $opciones --load-dataset]
    set reset [dict get $opciones --reset-run]
    set iniciar [dict get $opciones --start]
    set automatizado [dict get $opciones --automated]
    set verificar [dict get $opciones --verify-dataset]
    foreach valor [list $reset $iniciar $automatizado $verificar] {
        if {$valor ni {0 1}} {error "Los controles JTAG requieren 0 o 1"}
    }
    if {$verificar && !$solo_carga} {error "--verify-dataset requiere --load-dataset 1"}
    if {$iniciar && ($epocas eq "" || $restaurar eq "")} {error "--start requiere configuración y --restore"}
    if {$solo_carga ni {0 1}} {error "Use --load-dataset 0 o 1"}
    if {$solo_carga && ($dataset eq "" || $cantidad eq "" || $epocas ne "" ||
        $imagenes ne "" || $restaurar ne "" || $prueba || [dict get $opciones --info])} {
        error "--load-dataset 1 requiere --dataset-dir y --dataset-count sin opciones de entrenamiento o consulta"
    }
    if {$prueba ni {0 1} || ($cantidad ne "" && $dataset eq "")} {
        error "Opciones SDRAM inválidas"
    }
    if {[dict get $opciones --info] || $epocas ne "" || $imagenes ne "" || $restaurar ne "" || $dataset ne "" || $prueba || $reset} {
        set comienzo [clock milliseconds]
        configurar_experimento $cable $dispositivo $instancia $limite $epocas $imagenes $restaurar $dataset $cantidad $prueba $solo_carga $reset $iniciar $verificar
        if {$epocas ne ""} {puts "Configuración y carga JTAG: [expr {([clock milliseconds]-$comienzo)/1000.0}] s"}
        return
    }
    set checksum [dict get $opciones --checksum]
    if {$checksum ni {0 1}} {error "Use --checksum 0 o 1"}
    if {$checksum} {
        set referencia [dict get $opciones --expected]
        if {$referencia eq ""} {error "Use --expected con el archivo *_hash.hex del experimento"}
        set archivo [open $referencia]
        try {set esperado [string tolower [string trim [read $archivo]]]} finally {close $archivo}
        if {![regexp {^[0-9a-f]{16}$} $esperado]} {error "Checksum de referencia inválido"}
    }
    set comienzo [clock milliseconds]
    set resultado [leer_por_jtag $cable $dispositivo $instancia $limite [dict get $opciones --csv] $checksum [dict get $opciones --params-bin] [dict get $opciones --lfsr-bin] $automatizado]
    mostrar_resultado $resultado
    puts "Espera y recuperación en el host: [expr {([clock milliseconds]-$comienzo)/1000.0}] s"
    if {[dict exists $resultado checksum]} {
        set obtenido [dict get $resultado checksum]
        puts "Checksum FPGA: $obtenido"
        if {$checksum} {
            puts "Checksum esperado: $esperado"
            if {$obtenido ne $esperado} {error "FAIL checksum"}
            puts "PASS checksum"
        }
    }
    if {[dict get $resultado error]} {error "Craft21 informó un error"}
}

if {[catch {ejecutar_lector {*}$argv} mensaje]} {
    puts stderr "ERROR: $mensaje"
    exit 1
}
