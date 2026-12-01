// Basado en el ejemplo de Abner Arroyo y el trabajo de xharrym (2014).
module connect (
    input  logic tck, tdi, reset,
    input  logic [1:0] ir,
    input  logic capturar, desplazar, actualizar,
    output wire tdo,
    output logic [21:0] direccion,
    output logic solicitud,
    output logic [1:0] operacion,
    output logic [31:0] valor,
    input  logic respuesta, fallo_individual, fallo_bloque,
    input  logic [31:0] dato_individual,
    output logic bloque,
    output wire bloque_leer,
    output wire [6:0] bloque_cantidad,
    output wire [5:0] buffer_addr,
    output wire buffer_we, buffer_re,
    output wire [31:0] buffer_wdata,
    input  logic [31:0] buffer_rdata
);
    // El IR elige qué registro se conecta a TDI y TDO durante el scan.
    localparam [1:0] BYPASS = 0, ESCRIBIR_BLOQUE = 1, LEER_BLOQUE = 2, PALABRA = 3;

    // El reset se aplica de inmediato y se libera después de dos flancos de TCK.
    logic [1:0] reset_tck = 2'b11;
    always_ff @(posedge tck or posedge reset) begin
        if (reset)
            reset_tck <= 2'b11;
        else
            reset_tck <= {reset_tck[0], 1'b0};
    end

    wire respuesta_tck;
    synchronizer #(.WIDTH(0)) sincronizar_respuesta (
        .clk(tck), .reset(reset_tck[1]), .d_in(respuesta), .d_out(respuesta_tck)
    );
    // El buzón vuelve a quedar libre cuando la confirmación alcanza a la solicitud.
    wire libre = solicitud == respuesta_tck;
    logic [63:0] dr;
    logic bypass, solicitada;
    logic [1:0] etiqueta;
    wire palabra_pendiente = !bloque && !libre;
    wire bloque_pendiente = bloque && !libre;
    wire tdo_bloque, aceptar_bloque;
    wire es_bloque = ir == ESCRIBIR_BLOQUE || ir == LEER_BLOQUE;

    connect_bloques bloques (
        .tck(tck), .tdi(tdi), .reset(reset_tck[1]), .habilitado(es_bloque),
        .leer(ir == LEER_BLOQUE), .capturar(capturar), .desplazar(desplazar),
        .actualizar(actualizar), .libre(libre), .pendiente(bloque_pendiente),
        .fallo(fallo_bloque), .tdo(tdo_bloque),
        .aceptar(aceptar_bloque), .bloque_leer(bloque_leer), .cantidad(bloque_cantidad),
        .buffer_addr(buffer_addr), .buffer_we(buffer_we), .buffer_re(buffer_re),
        .buffer_wdata(buffer_wdata), .buffer_rdata(buffer_rdata)
    );

    // Con IR 11 se copia la respuesta al registro en Capture-DR. En Shift-DR
    // sale por TDO empezando por el bit 0. Tcl puede enviar otra solicitud
    // por TDI o enviar ceros para consultar el estado.
    always_ff @(posedge tck or posedge reset_tck[1]) begin
        if (reset_tck[1]) begin
            dr <= 0;
            bypass <= 0;
        end else case (ir)
            BYPASS: if (capturar) bypass <= 0;
                    else if (desplazar) bypass <= tdi;
            PALABRA: if (capturar)
                dr <= {6'h2b, !solicitada ? 2'd0 : palabra_pendiente ? 2'd1 :
                       fallo_individual ? 2'd3 : 2'd2, etiqueta, direccion,
                       solicitada && !palabra_pendiente ? dato_individual : 32'hc42102a5};
                     else if (desplazar) dr <= {tdi, dr[63:1]};
            default: ;
        endcase
    end

    // En Update-DR, el bit 63 de IR 11 indica que llegó una solicitud.
    // Si el buzón está libre, se guardan los campos y se cambia el bit de
    // solicitud para avisar al núcleo. Los campos se conservan hasta la confirmación.
    always_ff @(posedge tck or posedge reset_tck[1]) begin
        if (reset_tck[1]) begin
            solicitud <= 0;
            bloque <= 0;
            solicitada <= 0;
            direccion <= 0;
            etiqueta <= 0;
            operacion <= 0;
            valor <= 0;
        end else begin
            if (aceptar_bloque) begin
                bloque <= 1;
                solicitud <= !solicitud;
            end else if (ir == PALABRA && actualizar && dr[63] && libre) begin
                bloque <= 0;
                solicitud <= !solicitud;
                solicitada <= 1;
                direccion <= dr[21:0];
                etiqueta <= dr[60:59];
                operacion <= dr[62:61];
                valor <= dr[53:22];
            end
        end
    end

    assign tdo = reset_tck[1] ? 1'b0 : es_bloque ? tdo_bloque :
        ir == PALABRA ? dr[0] : bypass;
endmodule
