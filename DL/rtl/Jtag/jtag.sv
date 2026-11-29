// Basado en el ejemplo de Virtual JTAG de Abner Arroyo (GuiaJtag).
module jtag (
    input logic reset,
    input logic publicado,
    input logic [159:0] paquete
);
    wire tck, tdi, tdo, capturar, desplazar;
    wire [1:0] ir;
    // Índice fijo dentro de la cadena virtual del dispositivo.
    sld_virtual_jtag #(
        .sld_auto_instance_index("NO"),
        .sld_instance_index(0),
        .sld_ir_width(2)
    ) ip (
        .tck(tck), .tdi(tdi), .tdo(tdo),
        .ir_in(ir), .ir_out(2'b00),
        .virtual_state_cdr(capturar), .virtual_state_sdr(desplazar)
    );

    connect conexion (
        .tck(tck), .tdi(tdi), .ir(ir), .tdo(tdo),
        .capturar(capturar), .desplazar(desplazar),
        .reset(reset), .publicado(publicado), .paquete(paquete)
    );
endmodule
