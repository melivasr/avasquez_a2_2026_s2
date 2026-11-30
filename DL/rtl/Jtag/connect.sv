// Basado en el ejemplo de Virtual JTAG de Abner Arroyo (GuiaJtag).
// El módulo connect del ejemplo parte del trabajo de xharrym (2014).
// IR 11 intercambia transacciones. Los demás códigos usan bypass.
module connect (
    input  logic         tck, tdi,
    input  logic [1:0]   ir,
    input  logic         capturar, desplazar, actualizar,
    input  logic         reset,
    output logic         tdo,
    output logic [21:0]  direccion,
    output logic         solicitud,
    output logic [1:0]   operacion,
    output logic [31:0]  valor,
    input  logic         respuesta, fallo,
    input  logic [31:0]  dato
);
    wire transaccion = ir == 2'b11;
    logic [1:0] reset_tck = 2'b11;
    always_ff @(posedge tck or posedge reset) begin
        if (reset)
            reset_tck <= 2'b11;
        else
            reset_tck <= {reset_tck[0], 1'b0};
    end

    logic [63:0] dr;
    logic bypass;
    (* preserve, altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *) logic respuesta_meta, respuesta_tck;
    logic [1:0] etiqueta;
    logic solicitada;
    always_ff @(posedge tck or posedge reset_tck[1]) begin
        if (reset_tck[1]) begin
            respuesta_meta <= 0;
            respuesta_tck <= 0;
            direccion <= 0;
            solicitud <= 0;
            solicitada <= 0;
            etiqueta <= 0;
            operacion <= 0;
            valor <= 0;
        end else begin
            respuesta_meta <= respuesta;
            respuesta_tck <= respuesta_meta;
            // Un sondeo introduce ceros. Solo el bit 63 solicita otro dato.
            if (transaccion && actualizar && dr[63] &&
                solicitud == respuesta_tck) begin
                direccion <= dr[21:0];
                etiqueta <= dr[60:59];
                operacion <= dr[62:61];
                valor <= dr[53:22];
                solicitud <= !solicitud;
                solicitada <= 1;
            end
        end
    end

    always_ff @(posedge tck or posedge reset_tck[1]) begin
        if (reset_tck[1]) begin
            dr <= '0;
            bypass <= 1'b0;
        end else if (transaccion) begin
            if (capturar)
                // 0: libre, 1: pendiente, 2: correcta, 3: rechazada.
                dr <= {6'h2b, !solicitada ? 2'd0 :
                       solicitud != respuesta_tck ? 2'd1 : fallo ? 2'd3 : 2'd2,
                       etiqueta, direccion,
                       solicitada && solicitud == respuesta_tck ? dato : 32'hc42102a5};
            else if (desplazar)
                dr <= {tdi, dr[63:1]};
        end else begin
            if (capturar)
                bypass <= 1'b0;
            else if (desplazar)
                bypass <= tdi;
        end
    end

    // Suprime el resto del scan si se pulsa reset mientras se desplaza.
    assign tdo = reset_tck[1] ? 1'b0 : (transaccion ? dr[0] : bypass);
endmodule
