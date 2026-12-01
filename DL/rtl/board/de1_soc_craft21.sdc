create_clock -name CLOCK_50 -period 20.000 [get_ports {CLOCK_50}]
create_generated_clock -name CORE_CLK -source [get_ports {CLOCK_50}] -divide_by 8 [get_registers {core_div[2]}]
# TCK de la cadena interna del Cyclone V. El host debe usar hasta 24 MHz.
create_clock -name TCK -period 41.666 [get_pins -hierarchical {altera_internal_jtag|tck}]

# SW[0] se afirma de forma asíncrona en el sincronizador del núcleo.
set_false_path -from [get_ports {SW[0]}]
# SW[1] entra al primer registro del sincronizador del interruptor.
set_false_path -from [get_ports {SW[1]}] -to [get_registers {*interruptor_inicio*|muestra_meta}]
set_false_path -to [get_ports {LEDR[*]}]

set dr [get_registers {*resultados*|*conexion*|dr*}]
# Reset se afirma en forma asíncrona y se libera en el dominio TCK.
set_false_path -from [get_clocks CORE_CLK] -to [get_registers {*resultados*|*conexion*|reset_tck*}]

# Buzón IR 11. Dirección y dato se mantienen hasta que el otro dominio
# observa el indicador sincronizado y el host solicita otra palabra.
set_false_path -from [get_clocks TCK] -to [get_registers {*resultados*|sincronizar_solicitud*|q1*}]
set_false_path -from [get_clocks CORE_CLK] -to [get_registers {*resultados*|*conexion*|sincronizar_respuesta*|q1*}]
set origen_solicitud [get_registers {*resultados*|*conexion*|direccion* *resultados*|*conexion*|operacion* *resultados*|*conexion*|valor*}]
set destino_solicitud [get_registers {*resultados*|dir_core* *resultados*|op_core* *resultados*|valor_core*}]
set_max_delay -from $origen_solicitud -to $destino_solicitud 100.000
set_false_path -hold -from $origen_solicitud -to $destino_solicitud
set origen_respuesta [get_registers {*resultados*|dato_individual* *resultados*|fallo_individual*}]
set_max_delay -from $origen_respuesta -to $dr 40.000
set_false_path -hold -from $origen_respuesta -to $dr

# Metadatos del bloque en el mismo buzón. Los datos pasan por RAM de dos puertos.
set origen_bloque [get_registers {*resultados*|*conexion*|bloque *resultados*|*conexion*|*bloques*|bloque_leer* *resultados*|*conexion*|*bloques*|cantidad*}]
set destino_bloque [get_registers {*resultados*|dir_core* *resultados*|op_core* *resultados*|bloque_core* *resultados*|cantidad_core* *resultados*|estado.*}]
set_max_delay -from $origen_bloque -to $destino_bloque 100.000
set_false_path -hold -from $origen_bloque -to $destino_bloque
set origen_respuesta_bloque [get_registers {*resultados*|fallo_bloque*}]
set captura_bloque [get_registers {*resultados*|*bloques*|cabecera_out* *resultados*|*bloques*|enviar_datos*}]
set_max_delay -from $origen_respuesta_bloque -to $captura_bloque 40.000
set_false_path -hold -from $origen_respuesta_bloque -to $captura_bloque

derive_clock_uncertainty

# El reloj de la SDRAM sale invertido respecto de CORE_CLK.
create_generated_clock -name SDRAM_CLK -source [get_registers {core_div[2]}] -divide_by 1 -invert [get_ports DRAM_CLK]
set sdram_salidas [get_ports {DRAM_ADDR[*] DRAM_BA[*] DRAM_DQ[*] DRAM_CKE DRAM_CS_N DRAM_CAS_N DRAM_RAS_N DRAM_WE_N DRAM_LDQM DRAM_UDQM}]
set_output_delay -clock SDRAM_CLK -max 4.000 $sdram_salidas
set_output_delay -clock SDRAM_CLK -min -3.000 $sdram_salidas
set_input_delay -clock SDRAM_CLK -max 10.000 [get_ports {DRAM_DQ[*]}]
set_input_delay -clock SDRAM_CLK -min 0.000 [get_ports {DRAM_DQ[*]}]
