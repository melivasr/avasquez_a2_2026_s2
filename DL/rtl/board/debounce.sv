module switch_debounced #(
    parameter int CLK_HZ = 6_250_000,
    parameter int DEBOUNCE_MS = 20
) (
    input logic clk, rst, sw_in,
    output logic posedge_pulse
);
    localparam int CYCLES = (CLK_HZ / 1000) * DEBOUNCE_MS;
    localparam int WIDTH = CYCLES > 1 ? $clog2(CYCLES) : 1;
    localparam logic [WIDTH-1:0] LAST = CYCLES > 1 ? WIDTH'(CYCLES-1) : '0;
    logic muestra_meta, muestra, nivel;
    logic [WIDTH-1:0] cuenta;

    always_ff @(posedge clk) begin
        if (rst) begin
            // SW1 debe bajar de forma estable antes del primer flanco ascendente.
            muestra_meta <= 1;
            muestra <= 1;
            nivel <= 1;
            cuenta <= 0;
            posedge_pulse <= 0;
        end else begin
            muestra_meta <= sw_in;
            muestra <= muestra_meta;
            posedge_pulse <= 0;
            if (muestra == nivel)
                cuenta <= 0;
            else if (cuenta == LAST) begin
                nivel <= muestra;
                posedge_pulse <= muestra;
                cuenta <= 0;
            end else
                cuenta <= cuenta + 1'b1;
        end
    end
endmodule
