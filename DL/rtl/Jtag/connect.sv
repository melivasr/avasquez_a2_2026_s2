// Basado en el ejemplo de Virtual JTAG de Abner Arroyo (GuiaJtag).
// El módulo connect del ejemplo parte del trabajo de xharrym (2014).
// IR 01 lee el resultado de Craft21. Los demás valores usan bypass.
module connect (
    input  logic         tck, tdi,
    input  logic [1:0]   ir,
    input  logic         capturar, desplazar,
    input  logic         reset, publicado,
    input  logic [159:0] paquete,
    output logic         tdo
);
    localparam [1:0] IR_RESULTADO = 2'b01;
    localparam [159:0] PENDIENTE = {128'b0, 32'hc4210100};

    // El núcleo publica un ciclo después de fijar el paquete. Solo se
    // sincroniza el indicador. Los datos permanecen fijos hasta reset.
    logic [1:0] reset_tck = 2'b11;
    always_ff @(posedge tck or posedge reset) begin
        if (reset)
            reset_tck <= 2'b11;
        else
            reset_tck <= {reset_tck[0], 1'b0};
    end

    (* preserve *) logic publicado_meta, publicado_tck;
    always_ff @(posedge tck or posedge reset_tck[1]) begin
        if (reset_tck[1]) begin
            publicado_meta <= 1'b0;
            publicado_tck <= 1'b0;
        end else begin
            publicado_meta <= publicado;
            publicado_tck <= publicado_meta;
        end
    end

    logic [159:0] dr;
    logic bypass;
    always_ff @(posedge tck or posedge reset_tck[1]) begin
        if (reset_tck[1]) begin
            dr <= '0;
            bypass <= 1'b0;
        end else if (ir == IR_RESULTADO) begin
            if (capturar)
                dr <= publicado_tck ? paquete : PENDIENTE;
            else if (desplazar)
                dr <= {1'b0, dr[159:1]};
        end else begin
            if (capturar)
                bypass <= 1'b0;
            else if (desplazar)
                bypass <= tdi;
        end
    end

    // Suprime el resto del scan si se pulsa reset mientras se desplaza.
    assign tdo = reset_tck[1] ? 1'b0 : (ir == IR_RESULTADO ? dr[0] : bypass);
endmodule
