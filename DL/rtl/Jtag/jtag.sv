// Basado en el ejemplo de Virtual JTAG de Abner Arroyo (GuiaJtag).
module jtag (
    input logic reset, core_clk,
    output wire ocupado,
    output logic [21:0] av_address,
    output logic av_read, av_write,
    output logic [31:0] av_writedata,
    input logic [31:0] av_readdata,
    input logic av_waitrequest, av_param_error, av_ocupado
);
    wire tck, tdi, tdo, capturar, desplazar, actualizar;
    wire [1:0] ir;
    wire [21:0] direccion;
    wire solicitud;
    wire [1:0] operacion;
    wire [31:0] valor;
    (* preserve, altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *) logic solicitud_meta, solicitud_core;
    (* preserve *) logic respuesta;
    logic [31:0] dato;
    logic fallo;
    // Índice fijo dentro de la cadena virtual del dispositivo.
    sld_virtual_jtag #(
        .sld_auto_instance_index("NO"),
        .sld_instance_index(0),
        .sld_ir_width(2)
    ) ip (
        .tck(tck), .tdi(tdi), .tdo(tdo),
        .ir_in(ir), .ir_out(2'b00),
        .virtual_state_cdr(capturar), .virtual_state_sdr(desplazar),
        .virtual_state_udr(actualizar)
    );

    connect conexion (
        .tck(tck), .tdi(tdi), .ir(ir), .tdo(tdo),
        .capturar(capturar), .desplazar(desplazar), .actualizar(actualizar),
        .reset(reset),
        .direccion(direccion), .solicitud(solicitud), .respuesta(respuesta), .fallo(fallo), .dato(dato),
        .operacion(operacion), .valor(valor)
    );

    typedef enum logic [1:0] {ESPERAR, ACCESO, CAPTURAR} estado_t;
    estado_t estado;
    logic [21:0] dir_core;
    logic [1:0] op_core;
    logic [31:0] valor_core;
    assign ocupado = solicitud_core != respuesta;
    assign av_address = dir_core;
    assign av_writedata = valor_core;
    assign av_read = !reset && estado == ACCESO && op_core == 1;
    assign av_write = !reset && estado == ACCESO && op_core == 2;

    always_ff @(posedge core_clk) begin
        if (reset) begin
            solicitud_meta <= 0;
            solicitud_core <= 0;
            respuesta <= 0;
            dato <= 0;
            fallo <= 0;
            estado <= ESPERAR;
        end else begin
            solicitud_meta <= solicitud;
            solicitud_core <= solicitud_meta;
            case (estado)
                ESPERAR: if (ocupado) begin
                    dir_core <= direccion;
                    op_core <= operacion;
                    valor_core <= valor;
                    estado <= ACCESO;
                end
                ACCESO: begin
                    // El eco asimétrico identifica el orden de bits sin tocar Avalon.
                    if (op_core == 0) begin
                        fallo <= 0;
                        dato <= valor_core ^ 32'hc42102a5;
                        respuesta <= solicitud_core;
                        estado <= ESPERAR;
                    end else if (av_ocupado || op_core == 3 ||
                        (!av_waitrequest && (av_param_error || op_core == 2))) begin
                        fallo <= av_ocupado || av_param_error || op_core != 2;
                        dato <= {31'b0, av_ocupado};
                        respuesta <= solicitud_core;
                        estado <= ESPERAR;
                    end else if (!av_waitrequest) begin
                        fallo <= 0;
                        estado <= CAPTURAR;
                    end
                end
                CAPTURAR: begin
                    dato <= av_readdata;
                    respuesta <= solicitud_core;
                    estado <= ESPERAR;
                end
                default: estado <= ESPERAR;
            endcase
        end
    end
endmodule
