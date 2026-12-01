// Conecta el IP de Intel con el resto de la lógica JTAG, como en la guía.
module vJtag (
    input  wire tdo,
    output wire tck, tdi,
    output wire [1:0] ir_in,
    output wire virtual_state_cdr, virtual_state_sdr, virtual_state_udr
);
    // Tcl busca la instancia virtual 0 y usa un IR de dos bits.
    // El IP da el reloj TCK y avisa cuándo capturar, desplazar o aplicar la trama.
    sld_virtual_jtag #(
        .sld_auto_instance_index("NO"),
        .sld_instance_index(0),
        .sld_ir_width(2)
    ) ip (
        .tck(tck), .tdi(tdi), .tdo(tdo),
        .ir_in(ir_in), .ir_out(2'b00),
        .virtual_state_cdr(virtual_state_cdr), .virtual_state_sdr(virtual_state_sdr),
        .virtual_state_udr(virtual_state_udr)
    );
endmodule
