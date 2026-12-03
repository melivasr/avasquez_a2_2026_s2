// Basado en el ejemplo de Virtual JTAG de Abner Arroyo (GuiaJtag).
// connect recibe solicitudes con TCK. Este módulo las ejecuta por Avalon-MM
// con core_clk, tanto para una palabra como para un bloque de SDRAM.
module jtag (
    input logic reset, core_clk,
    output wire ocupado,
    output logic [21:0] av_address,
    output logic av_read, av_write,
    output logic [31:0] av_writedata,
    input logic [31:0] av_readdata,
    input logic av_waitrequest, av_param_error, av_ocupado,
    input logic [31:0] run_state,
    input logic run_ready,
    output logic run_reset, run_start
);
    wire tck, tdi, tdo, capturar, desplazar, actualizar;
    wire [1:0] ir;
    wire [21:0] direccion;
    wire solicitud;
    wire [1:0] operacion;
    wire [31:0] valor;
    // Al núcleo le basta con recibir el aviso de un bit. Cuando llega,
    // los campos de la solicitud ya están listos en connect.
    wire solicitud_core;
    synchronizer #(.WIDTH(0)) sincronizar_solicitud (
        .clk(core_clk), .reset(reset), .d_in(solicitud), .d_out(solicitud_core)
    );
    logic respuesta;
    logic [31:0] dato_individual;
    logic fallo_individual, fallo_bloque;
    vJtag vjtag_inst (
        .tck(tck), .tdi(tdi), .tdo(tdo), .ir_in(ir),
        .virtual_state_cdr(capturar), .virtual_state_sdr(desplazar),
        .virtual_state_udr(actualizar)
    );

    wire bloque, bloque_leer;
    wire [6:0] bloque_cantidad;
    wire [5:0] buffer_addr;
    wire buffer_we, buffer_re;
    wire [31:0] buffer_wdata;
    logic [31:0] lectura_tck, lectura_core;

    connect conexion (
        .tck(tck), .tdi(tdi), .ir(ir), .tdo(tdo),
        .capturar(capturar), .desplazar(desplazar), .actualizar(actualizar),
        .reset(reset),
        .direccion(direccion), .solicitud(solicitud), .respuesta(respuesta), .fallo_individual(fallo_individual), .dato_individual(dato_individual),
        .fallo_bloque(fallo_bloque),
        .operacion(operacion), .valor(valor), .bloque(bloque), .bloque_leer(bloque_leer), .bloque_cantidad(bloque_cantidad),
        .buffer_addr(buffer_addr), .buffer_we(buffer_we), .buffer_re(buffer_re),
        .buffer_wdata(buffer_wdata), .buffer_rdata(lectura_tck)
    );

    typedef enum logic [1:0] {ESPERAR, PRECARGAR, ACCESO, CAPTURAR} estado_t;
    estado_t estado;
    logic [21:0] dir_core;
    logic [1:0] op_core;
    logic [31:0] valor_core;
    logic bloque_core;
    logic [6:0] cantidad_core;
    logic [5:0] indice_core;
    wire ultima = {1'b0, indice_core} + 7'd1 == cantidad_core;
    wire control = !bloque_core && dir_core == 22'h01006c;

    // En una escritura, el lado JTAG llena el buffer y el núcleo lo lee.
    // En una lectura, el núcleo lo llena y JTAG devuelve los datos a Tcl.
    // La solicitud y la confirmación indican cuándo le toca a cada lado.
    (* ramstyle = "no_rw_check" *) logic [31:0] buffer [0:63];
    always @(posedge tck) begin
        if (buffer_we) buffer[buffer_addr] <= buffer_wdata;
        else if (buffer_re) lectura_tck <= buffer[buffer_addr];
    end
    always @(posedge core_clk) begin
        if (!reset && bloque_core && estado == CAPTURAR)
            buffer[indice_core] <= av_readdata;
        else if (!reset && estado == PRECARGAR)
            lectura_core <= buffer[indice_core];
    end

    // Al terminar la última palabra, o si hubo un error, se guarda el estado
    // del bloque y se avisa al lado JTAG.
    task automatic confirmar(input logic fallo, input logic [31:0] dato);
        if (bloque_core) begin
            fallo_bloque <= fallo;
        end else begin
            fallo_individual <= fallo;
            dato_individual <= dato;
        end
        respuesta <= solicitud_core;
        estado <= ESPERAR;
    endtask

    // ocupado se mantiene activo durante todo el bloque. Mientras esté activo,
    // el módulo superior no permite que SW1 arranque Craft21.
    assign ocupado = solicitud_core != respuesta;
    assign av_address = dir_core;
    assign av_writedata = bloque_core ? lectura_core : valor_core;
    assign av_read = !reset && !control && estado == ACCESO && op_core == 1;
    assign av_write = !reset && !control && estado == ACCESO && op_core == 2;

    always_ff @(posedge core_clk) begin
        run_reset <= 0;
        run_start <= 0;
        if (reset) begin
            bloque_core <= 0;
            respuesta <= 0;
            dato_individual <= 0;
            fallo_individual <= 0;
            fallo_bloque <= 0;
            estado <= ESPERAR;
        end else begin
            case (estado)
                ESPERAR: if (ocupado) begin
                    // Cada palabra del bloque pasa por SDRAM_DATA (0x1008C).
                    // La interfaz SDRAM avanza su cursor al completar el acceso.
                    dir_core <= bloque ? 22'h01008c : direccion;
                    op_core <= bloque ? (bloque_leer ? 2'd1 : 2'd2) : operacion;
                    bloque_core <= bloque;
                    cantidad_core <= bloque_cantidad;
                    indice_core <= 0;
                    valor_core <= valor;
                    if (bloque && !bloque_leer)
                        estado <= PRECARGAR;
                    else
                        estado <= ACCESO;
                end
                // Se lee el buffer antes de presentar el dato a Avalon. La dirección
                // y el dato se mantienen mientras waitrequest esté activo.
                PRECARGAR: estado <= ACCESO;
                ACCESO: if (op_core == 0)
                    confirmar(0, valor_core ^ 32'hc42102a5);
                else if (control) begin
                    if (op_core == 1) confirmar(0, run_state);
                    else if (op_core == 2 && valor_core == 1 && !av_ocupado) begin
                        run_reset <= 1;
                        confirmar(0, 0);
                    end else if (op_core == 2 && valor_core == 2 && run_ready) begin
                        run_start <= 1;
                        confirmar(0, 0);
                    end else confirmar(1, 0);
                end
                else if (av_ocupado || op_core == 3)
                    confirmar(1, {31'b0, av_ocupado});
                else if (!av_waitrequest) begin
                    if (av_param_error)
                        confirmar(1, 0);
                    else if (op_core == 1)
                        estado <= CAPTURAR;
                    else if (bloque_core && !ultima) begin
                        indice_core <= indice_core + 1'b1;
                        estado <= PRECARGAR;
                    end else confirmar(0, 0);
                end
                // Avalon entrega el dato registrado después del acceso de lectura.
                // Aquí se guarda en el buffer o se publica como respuesta individual.
                CAPTURAR: if (bloque_core && !ultima) begin
                    indice_core <= indice_core + 1'b1;
                    estado <= ACCESO;
                end else confirmar(0, av_readdata);
                default: estado <= ESPERAR;
            endcase
        end
    end
endmodule
