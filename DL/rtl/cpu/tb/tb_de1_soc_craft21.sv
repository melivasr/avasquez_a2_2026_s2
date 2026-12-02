`timescale 1ns/1ps
module tb_de1_soc_craft21 #(parameter RAM_ADDR_WIDTH = 11, MAX_DATASET = 10, EXTERNA = 0);
    logic clk = 0;
    logic [1:0] sw = 2'b10;
    wire [9:0] led;
    always #10 clk = ~clk;
    wire dclk, cke, cs, ras, cas, we;
    wire [1:0] ba, dqm;
    wire [12:0] direccion_sdram;
    wire [15:0] dq;
    // Umbral corto para probar rebotes sin simular 20 ms.
    de1_soc_craft21 #(
        .USE_SDRAM(EXTERNA), .RAM_ADDR_WIDTH(RAM_ADDR_WIDTH), .SW_CLK_HZ(1000),
        .SW_DEBOUNCE_MS(3)
    ) dut (.CLOCK_50(clk), .SW(sw), .LEDR(led), .DRAM_CLK(dclk), .DRAM_CKE(cke),
        .DRAM_CS_N(cs), .DRAM_RAS_N(ras), .DRAM_CAS_N(cas), .DRAM_WE_N(we),
        .DRAM_ADDR(direccion_sdram), .DRAM_BA(ba), .DRAM_LDQM(dqm[0]), .DRAM_UDQM(dqm[1]), .DRAM_DQ(dq));

    // Modelo de pines para ACT, READ, WRITE y refresco. El controlador SDRAM
    // y las conexiones de SW0 son los del top de placa.
    if (EXTERNA) begin : modelo_sdram
        logic [12:0] fila [0:3];
        logic [15:0] memoria [0:392*MAX_DATASET+MAX_DATASET+1];
        int unsigned bloque_leido;
        int unsigned latencia = 0;
        int unsigned direccion;
        wire [24:0] palabra_leida = 25'(bloque_leido + (9 - latencia));
        assign dq = (latencia >= 2 && latencia <= 9) ?
            memoria[palabra_leida >= 25'h1fffffe ? 393*MAX_DATASET + int'(palabra_leida[0]) :
                    int'(palabra_leida)] : 16'bz;
        always @(posedge dclk) begin
            if (latencia != 0) latencia <= latencia - 1'b1;
            if (cke && !cs) begin
                direccion = {7'd0, ba, fila[ba], direccion_sdram[9:0]};
                if (direccion >= 32'h01fffffe)
                    direccion = 393*MAX_DATASET + int'(direccion[0]);
                case ({ras, cas, we})
                    3'b000: if (direccion_sdram !== 13'h223)
                        $fatal(1, "Modo SDRAM distinto de CAS 2, ráfaga 8 y escritura individual");
                    3'b011: fila[ba] <= direccion_sdram;
                    3'b100: begin
                        if (dut.system_dut.dataset_valido)
                            $fatal(1, "Escritura física después de confirmar MNIST");
                        memoria[direccion] = dq;
                    end
                    3'b101: begin
                        if (direccion_sdram[2:0] != 0) $fatal(1, "Ráfaga desalineada");
                        bloque_leido <= {7'd0, ba, fila[ba], direccion_sdram[9:0]};
                        latencia <= 10;
                    end
                    default: ;
                endcase
            end
        end
    end

    `define MOTOR dut.system_dut.accelerator.u_avs.u_motor
    integer esperas = 0, transacciones = 0;
    bit seen_running, seen_busy, loadx_aceptado;

    // El scan prueba direcciones reales. El hash de todos los parámetros
    // se contrasta aparte para evitar simular 109386 scans completos.
    localparam W2 = 128*784, W3 = W2+64*128;
    logic [23:0] pesos [0:W3+10*64-1], sesgos [0:201];
    logic [31:0] semillas_finales [0:201], ref_semillas [0:201];
    logic capturar_final = 0;
    logic [1:0] etiqueta = 0;
    for (genvar lane = 0; lane < 32; lane++) begin : captura_final
        always @(posedge capturar_final) begin
            for (int c = 0; c < 784; c++)
                for (int p = 0; p < 4; p++)
                    pesos[(32*p+lane)*784+c] = `MOTOR.lanes[lane].u_lane.wmem[p*784+c];
            for (int c = 0; c < 128; c++)
                for (int p = 0; p < 2; p++)
                    pesos[W2+(32*p+lane)*128+c] = `MOTOR.lanes[lane].u_lane.wmem[W2/32+p*128+c];
            if (lane < 10)
                for (int c = 0; c < 64; c++)
                    pesos[W3+lane*64+c] = `MOTOR.lanes[lane].u_lane.wmem[W3/32+c];
            for (int p = 0; p < 7; p++)
                if (32*p+lane < 202)
                    begin
                        sesgos[32*p+lane] = `MOTOR.lanes[lane].u_lane.bmem[p];
                        semillas_finales[32*p+lane] = `MOTOR.lanes[lane].u_lane.lfmem[p];
                    end
        end
    end

    function automatic logic [63:0] fnv(input logic [63:0] actual, input logic [23:0] valor);
        logic [31:0] palabra;
        palabra = {{8{valor[23]}}, valor};
        for (int i = 0; i < 4; i++)
            actual = (actual ^ {56'd0, palabra[8*i+:8]}) * 64'd1099511628211;
        return actual;
    endfunction

    task automatic iniciar_lectura(input logic [1:0] instruccion = 2'b11);
        @(negedge dut.resultados.tck);
        dut.resultados.vjtag_inst.ip.ir_in = instruccion;
        dut.resultados.vjtag_inst.ip.virtual_state_cdr = 1;
        @(negedge dut.resultados.tck);
        dut.resultados.vjtag_inst.ip.virtual_state_cdr = 0;
        dut.resultados.vjtag_inst.ip.virtual_state_sdr = 1;
    endtask

    task automatic probar_espera_jtag;
        logic [31:0] dato;
        force dut.system_dut.accelerator.u_avs.avs_waitrequest = 1;
        fork
            transaccion(1, 0, 0, dato);
            begin
                wait (dut.jtag_lee);
                @(negedge dut.core_clk);
                sw[1] = 1;
                repeat (25) begin
                    @(negedge dut.core_clk);
                    if (!dut.jtag_lee || dut.jtag_escribe || dut.jtag_addr !== 22'h10000 ||
                        !dut.system_dut.elegir_jtag || dut.iniciado)
                        $fatal(1, "Cambió Avalon o arrancó SW1 durante waitrequest");
                end
                release dut.system_dut.accelerator.u_avs.avs_waitrequest;
            end
        join
        if (dato !== 32'h444c0100 || dut.iniciado)
            $fatal(1, "Lectura retenida sin respuesta válida");
        sw[1] = 0;
        repeat (12) @(negedge dut.core_clk);
        $display("PASS Avalon JTAG: control estable con espera y cambio de permiso");
    endtask

    task automatic probar_reset_jtag;
        logic [63:0] recibido;
        logic [31:0] dato;
        force dut.system_dut.accelerator.u_avs.avs_waitrequest = 1;
        etiqueta++;
        scan_parametro({1'b1, 2'd2, etiqueta, 5'd0, 32'h40000, 22'h10040}, recibido);
        wait (dut.jtag_escribe);
        repeat (5) begin
            @(negedge dut.core_clk);
            if (!dut.jtag_escribe || dut.jtag_lee || dut.jtag_addr !== 22'h10040 ||
                dut.jtag_wdata !== 32'h40000 || dut.system_dut.accelerator.u_avs.ld_addr !== 0)
                $fatal(1, "Escritura aceptada o alterada durante waitrequest");
        end
        @(negedge dut.core_clk);
        sw[0] = 1;
        repeat (4) @(negedge dut.core_clk);
        if (dut.jtag_escribe || dut.jtag_lee || dut.system_dut.config_valida)
            $fatal(1, "SW0 dejó una transacción o configuración activa");
        release dut.system_dut.accelerator.u_avs.avs_waitrequest;
        sw[0] = 0;
        wait (!dut.reset);
        repeat (4) @(negedge dut.resultados.tck);
        scan_parametro(0, recibido);
        if (recibido !== {6'h2b, 26'd0, 32'hc42102a5}) $fatal(1, "Respuesta vieja después de SW0");
        etiqueta = 0;
        transaccion(1, 'h10, 0, dato);
        if (dato !== 0) $fatal(1, "Escritura interrumpida por SW0 se aplicó");
        $display("PASS reset durante transferencia JTAG");
    endtask

    task automatic scan_parametro(input logic [63:0] envio, output logic [63:0] recibido);
        iniciar_lectura(2'b11);
        for (int bit_idx = 0; bit_idx < 64; bit_idx++) begin
            dut.resultados.vjtag_inst.ip.tdi = envio[bit_idx];
            recibido[bit_idx] = dut.resultados.tdo;
            @(negedge dut.resultados.tck);
        end
        dut.resultados.vjtag_inst.ip.virtual_state_sdr = 0;
        dut.resultados.vjtag_inst.ip.virtual_state_udr = 1;
        @(negedge dut.resultados.tck);
        dut.resultados.vjtag_inst.ip.virtual_state_udr = 0;
    endtask

    task automatic transaccion_mmio(input logic [1:0] op, input logic [21:0] dir,
                               input logic [31:0] valor, output logic [31:0] dato,
                               input bit rechazada = 0);
        logic [63:0] recibido;
        logic [31:0] cabecera;
        etiqueta++;
        cabecera = {6'h2b, rechazada ? 2'd3 : 2'd2, etiqueta, dir};
        scan_parametro({1'b1, op, etiqueta, 5'b0, valor, dir}, recibido);
        for (int intento = 0; intento < 8; intento++) begin
            scan_parametro(0, recibido);
            if (recibido[63:32] === cabecera) intento = 8;
        end
        if (recibido[63:32] !== cabecera)
            $fatal(1, "Sin respuesta JTAG a %h (%h), FSM=%0d req=%b ack=%b espera=%b", dir, recibido, dut.resultados.estado, dut.resultados.solicitud_core, dut.resultados.respuesta, dut.jtag_espera);
        dato = recibido[31:0];
    endtask

    task automatic transaccion(input logic [1:0] op, input logic [21:0] indice,
                               input logic [31:0] valor, output logic [31:0] dato,
                               input bit rechazada = 0);
        transaccion_mmio(op, 22'h10000 + 4*indice, valor, dato, rechazada);
    endtask

    logic [7:0] referencia_px [0:784*MAX_DATASET-1], referencia_lb [0:MAX_DATASET-1];
    logic [63:0] referencia_hash [0:0];
    logic [63:0] referencia_epoca [0:1];
    string prefijo;
    int px_entregados, lb_entregadas;

    // Mismo orden, archivos y puertos LD_ADDR/LD_DATA que --restore.
    task automatic restaurar_parametros;
        logic [31:0] dato, palabra;
        string tipo;
        int archivo, filas, columnas, cantidad;
        for (int capa = 1; capa <= 3; capa++) begin
            filas = capa == 1 ? 128 : capa == 2 ? 64 : 10;
            columnas = capa == 1 ? 784 : capa == 2 ? 128 : 64;
            for (int clase = 0; clase <= 2; clase++) begin
                tipo = clase == 0 ? "W" : clase == 1 ? "b" : "lf";
                cantidad = clase == 0 ? filas*columnas : filas;
                archivo = $fopen($sformatf("%s_%s%0d_pre.hex", prefijo, tipo, capa), "r");
                if (!archivo) $fatal(1, "Falta precarga de %s%0d", tipo, capa);
                transaccion(2, 'h10, (clase << 20) | (capa << 18), dato);
                repeat (cantidad) begin
                    if ($fscanf(archivo, "%h", palabra) != 1)
                        $fatal(1, "Precarga incompleta de %s%0d", tipo, capa);
                    transaccion(2, 'h11, palabra, dato);
                end
                $fclose(archivo);
            end
        end
    endtask

    task automatic cargar_dataset(input int n);
        logic [31:0] dato, esperado;
        $readmemh({prefijo,"_img.hex"},referencia_px,0,n*784-1);
        $readmemh({prefijo,"_lbl.hex"},referencia_lb,0,n-1);
        wait(dut.mem_initialized);
        transaccion(2,'h22,32'h03fffffc,dato);
        transaccion(2,'h23,32'h12345678,dato);
        transaccion(2,'h22,32'h03fffffc,dato);
        transaccion(1,'h23,0,dato);
        if (dato !== 32'h12345678) $fatal(1,"Falló extremo SDRAM por JTAG");
        transaccion(1,'h23,0,dato,1);
        transaccion(2,'h22,32'h04000000,dato,1);
        transaccion(2,'h21,n,dato);
        transaccion(2,'h24,1,dato,1);
        transaccion(2,'h14,1,dato);
        transaccion(2,'h15,n,dato);
        sw[1] = 0;
        repeat (12) @(negedge dut.core_clk);
        sw[1] = 1;
        repeat (12) @(negedge dut.core_clk);
        if (dut.iniciado) $fatal(1,"SW1 inició sin dataset válido");
        transaccion(2,'h14,0,dato);
        for (int i=0; i<785*n; i+=4) begin
            for (int b=0; b<4; b++)
                esperado[8*b+:8] = i+b < 784*n ? referencia_px[i+b] :
                    i+b < 785*n ? referencia_lb[i+b-784*n] : 8'd0;
            transaccion(2,'h23,esperado,dato);
        end
        transaccion(2,'h22,0,dato);
        for (int i=0; i<785*n; i+=4) begin
            for (int b=0; b<4; b++)
                esperado[8*b+:8] = i+b < 784*n ? referencia_px[i+b] :
                    i+b < 785*n ? referencia_lb[i+b-784*n] : 8'd0;
            transaccion(1,'h23,0,dato);
            if (dato !== esperado) $fatal(1,"Lectura JTAG distinta en %d: %h != %h", i, dato, esperado);
        end
        transaccion(2,'h24,1,dato);
        $display("PASS SDRAM: carga, lectura, límites y commit por JTAG");
    endtask

    if (EXTERNA) always @(posedge dut.core_clk) begin
        if (dut.system_dut.dataset_dato_valido && dut.system_dut.px_req) begin
            if (dut.system_dut.px_data !== referencia_px[dut.system_dut.px_addr])
                $fatal(1,"Píxel incorrecto %d",dut.system_dut.px_addr);
            px_entregados++;
        end
        if (dut.system_dut.dataset_dato_valido && dut.system_dut.lb_req) begin
            if (dut.system_dut.lb_data !== referencia_lb[dut.system_dut.lb_addr])
                $fatal(1,"Etiqueta incorrecta");
            lb_entregadas++;
        end
    end

    task automatic probar_configuracion;
        logic [31:0] dato, datos [0:9];
        logic [63:0] hash;
        logic [63:0] interrumpida;
        logic [31:0] resumen;
        int epocas, imagenes, expected_error;
        bit automatizado;
        automatizado = $test$plusargs("AUTO");
        if (!$value$plusargs("EXPECT_ERROR=%d", expected_error)) expected_error = 0;
        if (!$value$plusargs("EPOCAS=%d", epocas)) epocas = 1;
        if (!$value$plusargs("IMAGENES=%d", imagenes)) imagenes = 2;
        repeat (4) @(negedge dut.resultados.tck);
        transaccion(1, 'h18, 0, dato);
        if (dato !== 32'hc4210200) $fatal(1, "Falta estado de espera");
        transaccion_mmio(0, 0, 32'h89abcdef, dato);
        if (dato !== (32'h89abcdef ^ 32'hc42102a5)) $fatal(1, "Eco de orden de bits");
        begin : probar_bypass
            iniciar_lectura(2'b00);
            dut.resultados.vjtag_inst.ip.tdi = 1;
            if (dut.resultados.tdo !== 0) $fatal(1, "Bypass sin captura de cero");
            @(negedge dut.resultados.tck);
            if (dut.resultados.tdo !== 1) $fatal(1, "Bypass no desplazó TDI");
            dut.resultados.vjtag_inst.ip.virtual_state_sdr = 0;
        end
        probar_reset_jtag();
        transaccion_mmio(1, 'h30000, 0, dato, 1);
        transaccion_mmio(1, 'h10001, 0, dato, 1);
        transaccion(2, 'h34, 1, dato, 1);
        transaccion(2, 'h10, 'h60000, dato, 1);
        transaccion(2, 'h11, 32'hbad0bad0, dato, 1);
        transaccion(1, 'h16, 0, dato);
        if (dato !== {16'(((1 << RAM_ADDR_WIDTH) - 'h180) / 40), 16'(EXTERNA ? 60000 : 2)})
            $fatal(1, "Capacidad incorrecta: %h", dato);
        transaccion(2, 'h14, 65536, dato, 1);
        transaccion(2, 'h15, 60001, dato, 1);
        if (dut.system_dut.config_valida) $fatal(1, "Configuración inválida aceptada");
        transaccion(2, 'h14, (((1 << RAM_ADDR_WIDTH) - 'h180) / 40) + 1, dato, 1);
        if (dut.system_dut.n_epochs !== 0 || dut.system_dut.n_images !== 0) $fatal(1, "Límite inválido aceptado");
        sw[1] = 0;
        repeat (12) @(negedge dut.core_clk);
        sw[1] = 1;
        repeat (12) @(negedge dut.core_clk);
        if (dut.iniciado) $fatal(1, "SW1 arrancó con configuración inválida");
        transaccion(2, 'h10, 'h40000, dato);
        transaccion(2, 'h11, 'h123, dato);
        transaccion(2, 'h10, 'h40000, dato);
        transaccion(2, 'h11, 'h9f7f, dato);
        if (dato !== 0) $fatal(1, "Falló LD_DATA antes de configurar");
        transaccion(2, 'h10, 'h140000, dato);
        transaccion(2, 'h11, 'h456, dato);
        transaccion(2, 'h10, 'h140000, dato);
        transaccion(2, 'h11, 0, dato);
        transaccion(2, 'h10, 'h240000, dato);
        transaccion(2, 'h11, 1, dato);
        transaccion(2, 'h10, 'h240000, dato);
        transaccion(2, 'h11, 'h9e3779b0, dato);
        if (`MOTOR.lanes[0].u_lane.lfmem[0] !== 32'h9e3779b0 ||
            `MOTOR.lanes[0].u_lane.bmem[0] !== 0)
            $fatal(1, "No se restauró sesgo o semilla por Avalon");
        if (EXTERNA) begin
            if (!$value$plusargs("REFERENCIA=%s", prefijo))
                prefijo = "../../resultados-generados/referencia/m2_hist/m2_hist";
            cargar_dataset(epocas > 1 && imagenes == 1 ? 2 : imagenes);
            // Admite 30 × 10000 bajo los mismos controles de inicio de placa.
            // Solo se sustituye el tamaño residente. SW1 permanece bajo.
            force dut.system_dut.dataset_imagenes = 16'd60000;
            transaccion(2, 'h15, 10000, dato);
            transaccion(2, 'h14, 30, dato);
            if (!dut.run_ready) $fatal(1, "30 × 10000 fue rechazado");
            transaccion(2, 'h15, 10001, dato);
            if (dut.run_ready) $fatal(1, "Se admitieron más de 300000 muestras");
            transaccion(2, 'h14, 0, dato);
            release dut.system_dut.dataset_imagenes;
        end
        transaccion(2, 'h03, 4, dato);
        transaccion(2, 'h14, epocas, dato);
        transaccion(2, 'h15, imagenes, dato);
        transaccion(1, 'h14, 0, dato);
        if (dato !== epocas || !dut.system_dut.config_valida) $fatal(1, "Configuración no leída");
        repeat (12) @(negedge dut.core_clk);
        if (dut.iniciado || led !== 1) $fatal(1, "Configurar con SW1 alto inició la ejecución");
        sw[1] = 0;
        repeat (12) @(negedge dut.core_clk);
        sw[1] = 1;
        @(negedge dut.core_clk);
        sw[1] = 0;
        repeat (12) @(negedge dut.core_clk);
        if (dut.iniciado) $fatal(1, "El rebote inició el entrenamiento");
        probar_espera_jtag();
        if (automatizado) transaccion(2, 'h1b, 2, dato);
        else sw[1] = 1;
        wait (led[1]);
        if (automatizado) begin
            transaccion(1, 'h1b, 0, dato);
            if (dato !== 32'hc4210308) $fatal(1, "Estado JTAG durante ejecución: %h", dato);
            transaccion(2, 'h1b, 1, dato, 1);
        end
        if ($test$plusargs("COUNTER_LIMIT")) begin
            @(negedge dut.core_clk);
            force dut.system_dut.ciclos_cpu = 32'hffffffff;
            repeat (2) @(negedge dut.core_clk);
            release dut.system_dut.ciclos_cpu;
            transaccion(1, 'h1b, 0, dato);
            if (dato !== 32'hc4210345 || dut.system_dut.ciclos_cpu !== 32'hffffffff)
                $fatal(1, "No se detectó el límite de ciclos: %h", dato);
            $display("PASS límite del contador de ciclos sin desbordamiento");
            $finish;
        end
        if ($test$plusargs("RESET_DURANTE_LOADX")) begin
            wait (loadx_aceptado && led[7]);
            if (EXTERNA) begin
                wait (dut.mem_req && dut.mem_ready);
                @(posedge dut.core_clk);
            end
            @(negedge dut.core_clk);
            sw[0] = 1;
            repeat (4) @(negedge dut.core_clk);
            if (led !== 1 || dut.motor_ocupado ||
                dut.error_code !== 0 || dut.system_dut.ciclos_cpu !== 0)
                $fatal(1, "Reset durante LOADX dejó actividad o diagnóstico");
            sw[0] = 0;
            repeat (12) @(negedge dut.core_clk);
            transaccion(1, 'h18, 0, dato);
            if (dut.iniciado || dut.system_dut.config_valida || dato !== 32'hc4210200)
                $fatal(1, "Reset durante LOADX dejó actividad o captura válida");
            if (EXTERNA) begin
                transaccion(1,'h20,0,dato);
                if ((dato & 3) != 3) $fatal(1,"SW0 perdió el dataset confirmado");
                transaccion(1,'h21,0,dato);
                if (dato !== 32'(epocas > 1 && imagenes == 1 ? 2 : imagenes))
                    $fatal(1,"SW0 cambió el tamaño del dataset confirmado");
            end
            $display("PASS reset durante LOADX");
            $finish;
        end
        if (expected_error != 0) begin
            wait (led[3]);
            repeat (12) @(negedge dut.resultados.tck);
            transaccion(1, 'h18, 0, dato);
            if (led[6:4] !== 3'(expected_error) ||
                dato !== (32'hc4210205 | (32'(expected_error) << 4)))
                $fatal(1, "Diagnóstico incorrecto: LED=%h estado=%h", led, dato);
            $display("PASS diagnóstico %0d", expected_error);
            $finish;
        end
        transaccion(2, 'h15, 1, dato, 1);
        if (dato !== 1 || dut.system_dut.n_images !== 16'(imagenes))
            $fatal(1, "Una escritura JTAG cambió la ejecución");
        wait (led[2] || led[3]);
        if (led[3]) $fatal(1, "Error en el programa dinámico: %h", dut.error_code);
        repeat (12) @(negedge dut.core_clk);
        for (int e = 0; e < epocas; e++) begin
            for (int i = 0; i < 10; i++) begin
                transaccion_mmio(1, 22'('h20000 + 40*e + 4*i), 0, dato);
                datos[i] = dato;
            end
            if (datos[3] !== 32'(7574*imagenes+1) + datos[4] ||
                (EXTERNA ? (datos[4] <= 32'(787*imagenes) || datos[4] >= 32'(2000*imagenes)) :
                           datos[4] !== 32'(787*imagenes)) ||
                datos[5] !== 32'(3714*imagenes) || datos[6] !== 32'(16*imagenes) ||
                datos[7] !== 32'(340*imagenes) || datos[8] !== 32'(3494*imagenes) ||
                datos[9] < datos[3])
                $fatal(1, "Contadores incorrectos época=%0d busy=%0d CPU=%0d", e+1, datos[3], datos[9]);
            if (epocas == 1 && imagenes == 2 &&
                ({datos[1],datos[0]} !== 64'd22835811701 || datos[2] !== 0))
                $fatal(1, "Métricas distintas de m2_hist: %h %h", datos[1], datos[0]);
            if (epocas == 2 && imagenes == 1 &&
                ({datos[1],datos[0]} !== (e == 0 ? 64'd11678695622 : 64'd11152132207) || datos[2] !== 0))
                $fatal(1, "Métricas distintas del emulador para 2 épocas y 1 imagen");
            if (EXTERNA && epocas == 1) begin
                $readmemh({prefijo,"_epocas.hex"},referencia_epoca);
                if ({datos[1],datos[0]} !== referencia_epoca[0] || {32'd0,datos[2]} !== referencia_epoca[1])
                    $fatal(1,"e² o aciertos distintos de la referencia");
            end
            $display("Época %0d e2=%0d aciertos=%0d ciclos=%0d",
                     e+1, {datos[1],datos[0]}, datos[2], datos[9]);
        end
        transaccion_mmio(1, 22'('h20000 + (1 << RAM_ADDR_WIDTH)), 0, dato, 1);
        transaccion_mmio(1, 22'('h20000 + 40*epocas), 0, dato, 1);
        if (!seen_running || !seen_busy) $fatal(1, "Indicadores de ejecución incompletos");
        transaccion(1, 'h18, 0, resumen);
        if (resumen !== 32'hc4210203) $fatal(1, "Estado JTAG incorrecto");
        transaccion(1, 'h17, 0, dato);
        if (dato !== dut.system_dut.ciclos_cpu) $fatal(1, "Ciclos CPU incorrectos");
        for (int i = 0; i < 9; i++) begin
            transaccion(1, 22'(i < 3 ? 'ha+i : 4+i-3), 0, dato);
            if (dato !== datos[i]) $fatal(1, "Resumen distinto del historial, palabra %0d", i);
        end
        transaccion(1, 'h19, 0, dato);
        if (dato !== 32'(transacciones)) $fatal(1, "Transacciones incorrectas");
        transaccion(1, 'h1a, 0, dato);
        if (dato !== 32'(esperas)) $fatal(1, "Esperas incorrectas");
        if (EXTERNA && (px_entregados != 784*imagenes*epocas || lb_entregadas != imagenes*epocas))
            $fatal(1,"Cantidad de muestras SDRAM incorrecta");
        $display("Fases LOADX=%0d FORWARD=%0d DELTA=%0d BACKWARD=%0d UPDATE=%0d",
                 datos[4],datos[5],datos[6],datos[7],datos[8]);
        capturar_final = 1;
        #1;
        hash = 64'd1469598103934665603;
        for (int i = 0; i < W2; i++) hash = fnv(hash, pesos[i]);
        for (int i = 0; i < 128; i++) hash = fnv(hash, sesgos[i]);
        for (int i = W2; i < W3; i++) hash = fnv(hash, pesos[i]);
        for (int i = 128; i < 192; i++) hash = fnv(hash, sesgos[i]);
        for (int i = W3; i < W3+640; i++) hash = fnv(hash, pesos[i]);
        for (int i = 192; i < 202; i++) hash = fnv(hash, sesgos[i]);
        if ((epocas == 1 && imagenes == 2 && hash !== 64'hf052da51f1c726b8) ||
            (epocas == 2 && imagenes == 1 && hash !== 64'ha9e90f6ba8cd3876))
            $fatal(1, "Checksum distinto del emulador: %h", hash);
        if (EXTERNA && epocas == 1) begin
            $readmemh({prefijo,"_hash.hex"},referencia_hash);
            $readmemh({prefijo,"_lf1_final.hex"},ref_semillas,0,127);
            $readmemh({prefijo,"_lf2_final.hex"},ref_semillas,128,191);
            $readmemh({prefijo,"_lf3_final.hex"},ref_semillas,192,201);
            if (hash !== referencia_hash[0]) $fatal(1,"Hash distinto de la referencia: %h",hash);
            for (int i=0; i<202; i++)
                if (semillas_finales[i] !== ref_semillas[i]) $fatal(1,"LFSR distinto: %0d, RTL=%h ref=%h",i,semillas_finales[i],ref_semillas[i]);
            $display("PASS 202 LFSR finales contra el emulador");
        end
        // El incremento cruza de columna 783 a la siguiente fila.
        transaccion(2, 'h12, 'h4030f, dato);
        transaccion(1, 'h13, 0, dato);
        if (dato !== {{8{pesos[783][23]}}, pesos[783]}) $fatal(1, "Última columna incorrecta");
        transaccion(1, 'h13, 0, dato);
        if (dato !== {{8{pesos[784][23]}}, pesos[784]}) $fatal(1, "Salto de fila incorrecto");
        transaccion(2, 'h12, 'h5ff0f, dato);
        transaccion(1, 'h13, 0, dato);
        transaccion(1, 'h13, 0, dato, 1);
        transaccion(2, 'h12, 'h140000, dato);
        transaccion(1, 'h13, 0, dato);
        if (dato !== {{8{sesgos[0][23]}}, sesgos[0]})
            $fatal(1, "El parámetro JTAG no coincide con la memoria");
        $display("Checksum RTL=%h ciclos CPU=%0d", hash, dut.system_dut.ciclos_cpu);
        if (automatizado) begin
            transaccion(2, 'h1b, 1, dato);
            transaccion(1, 'h1b, 0, dato);
            if (dato !== 32'hc4210300) $fatal(1, "Estado tras reset JTAG: %h", dato);
        end else begin
            sw[1] = 0;
            repeat (12) @(negedge dut.core_clk);
            sw[1] = 1;
            repeat (12) @(negedge dut.core_clk);
            transaccion(1, 'h18, 0, dato);
            if (dato !== resumen) $fatal(1, "SW1 cambió el resultado");
            if (EXTERNA) begin
                sw[1] = 0;
                repeat (12) @(negedge dut.core_clk);
            end
            iniciar_lectura();
            for (int i = 0; i < 64; i++) begin
                if (i == 37) begin
                    sw[0] = 1;
                    #1;
                end
                interrumpida[i] = dut.resultados.tdo;
                @(negedge dut.resultados.tck);
            end
            dut.resultados.vjtag_inst.ip.virtual_state_sdr = 0;
            if (interrumpida[63:37] !== 0) $fatal(1, "Reset no invalidó el scan");
            repeat (4) @(negedge dut.core_clk);
            sw[0] = 0;
            repeat (12) @(negedge dut.core_clk);
        end
        if (dut.iniciado || dut.system_dut.config_valida || led !== 1 || dut.error_code !== 0)
            $fatal(1, "Reset dejó configuración activa, error o reinició con SW1 alto");
        transaccion(1, 'h18, 0, dato);
        if (dato !== 32'hc4210200) $fatal(1, "Reset conservó el resultado");
        if (EXTERNA) begin
            sw[1] = 0;
            transaccion(1, 'h20, 0, dato);
            if ((dato & 3) !== 3) $fatal(1, "SDRAM_STATUS tras SW0: %h", dato);
            transaccion(1, 'h21, 0, dato);
            if (dato !== 32'(epocas > 1 && imagenes == 1 ? 2 : imagenes))
                $fatal(1, "DATASET_SIZE tras SW0: %h", dato);
            transaccion(2, 'h22, 0, dato);
            transaccion(1, 'h23, 0, dato);
            if (dato !== {referencia_px[3], referencia_px[2], referencia_px[1], referencia_px[0]})
                $fatal(1, "SW0 cambió los datos físicos de MNIST");
            transaccion(2, 'h14, 0, dato);
            restaurar_parametros();
            transaccion(2, 'h15, imagenes, dato);
            transaccion(2, 'h03, 4, dato);
            transaccion(2, 'h14, 1, dato);
            px_entregados = 0;
            lb_entregadas = 0;
            if (automatizado) transaccion(2, 'h1b, 2, dato);
            else sw[1] = 1;
            wait (led[2] || led[3]);
            transaccion(1, 'h18, 0, dato);
            if (dato !== 32'hc4210203 || px_entregados != 784*imagenes || lb_entregadas != imagenes)
                $fatal(1, "Falló el segundo entrenamiento con MNIST residente");
            if (epocas == 1) begin
                transaccion(1, 'ha, 0, dato);
                if (dato !== datos[0]) $fatal(1, "e² bajo cambió tras restaurar");
                transaccion(1, 'hb, 0, dato);
                if (dato !== datos[1]) $fatal(1, "e² alto cambió tras restaurar");
            end
            $display("PASS segunda corrida tras reset (AUTO=%0d) con una sola carga de MNIST", automatizado);
        end
        $display("PASS dinámico épocas=%0d imágenes=%0d", epocas, imagenes);
        $finish;
    endtask

    always @(negedge clk) begin
        if (led[1]) seen_running = 1;
        if (led[7]) seen_busy = 1;
        if (dut.reset &&
            (dut.system_dut.accelerator.avs_read || dut.system_dut.accelerator.avs_write))
            $fatal(1, "Transacción Avalon antes de habilitar la ejecución");
        if (!dut.iniciado && dut.motor_ocupado)
            $fatal(1, "Actividad antes de habilitar la ejecución");
        if (led[9:8] !== 0) $fatal(1, "LED sin uso encendido");
    end

    always @(posedge dut.core_clk) begin
        if (dut.iniciado && !dut.system_dut.terminal && !dut.reset) begin
            if ((dut.system_dut.read || dut.system_dut.write) && !dut.system_dut.waitrequest)
                transacciones++;
            if (dut.system_dut.read || (dut.system_dut.write && dut.system_dut.waitrequest))
                esperas++;
            if (dut.system_dut.write && !dut.system_dut.waitrequest &&
                dut.system_dut.address == 1 && dut.system_dut.writedata == 32'h0200000b)
                loadx_aceptado = 1;
        end
    end

    initial begin
        @(negedge clk);
        if (led !== 1) $fatal(1, "Falta estado de espera en el encendido");
        wait (!dut.reset);
        probar_configuracion();
    end

    initial begin
        #(20_000_000 + 6_000_000 * 64'(MAX_DATASET) + (EXTERNA ? 1_000_000_000 : 0));
        $fatal(1, "Timeout del top de placa");
    end
endmodule

// Modelo del lado virtual del IP. El banco controla sus señales TAP y
// observa TDO sin modelar la cadena USB-Blaster.
module sld_virtual_jtag #(
    parameter sld_auto_instance_index = "NO",
    parameter sld_instance_index = 0,
    parameter sld_ir_width = 2
)(
    input  wire tdo,
    input  wire [sld_ir_width-1:0] ir_out,
    output logic tck = 0,
    output logic tdi = 0,
    output logic [sld_ir_width-1:0] ir_in = 0,
    output logic virtual_state_cdr = 0,
    output logic virtual_state_sdr = 0,
    output logic virtual_state_udr = 0
);
    always #17 tck = ~tck;
endmodule
