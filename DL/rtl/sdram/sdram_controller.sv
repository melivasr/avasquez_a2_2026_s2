// Los comandos salen en el flanco de núcleo y la memoria los toma medio ciclo después.
module sdram_controller #(
    parameter INIT_CYCLES = 1250,
    parameter REF_CYCLES = 40
)(
    input logic clk,
    input logic request, write,
    input logic [24:0] address,
    input logic [15:0] writedata,
    input logic [1:0] byte_enable,
    output wire ready, initialized,
    output logic done = 0,
    output logic [15:0] readdata,
    output wire DRAM_CLK, DRAM_CKE, DRAM_CS_N,
    output logic DRAM_RAS_N, DRAM_CAS_N, DRAM_WE_N,
    output logic [12:0] DRAM_ADDR,
    output logic [1:0] DRAM_BA,
    output wire DRAM_LDQM, DRAM_UDQM,
    inout wire [15:0] DRAM_DQ
);
    typedef enum logic [3:0] {ENCENDIDO, CKE_NOP, PRE, REF1, REF2, MODO, LIBRE,
        REFRESCAR, ACT, COLUMNA, RD1, RD2, RECUPERAR, FIN} estado_t;
    estado_t estado = ENCENDIDO;
    logic [$clog2(INIT_CYCLES+1)-1:0] encendido = 0;
    logic [$clog2(REF_CYCLES+1)-1:0] REFRESCAR = 0;
    logic [24:0] addr;
    logic [15:0] datos;
    logic [1:0] mascara;
    logic escritura;
    logic [1:0] dqm;
    assign DRAM_CLK = ~clk;
    assign DRAM_CKE = estado != ENCENDIDO;
    assign DRAM_CS_N = 0;
    assign {DRAM_UDQM, DRAM_LDQM} = dqm;
    assign DRAM_DQ = estado == COLUMNA && escritura ? datos : 16'bz;
    assign initialized = estado >= LIBRE;
    assign ready = estado == LIBRE && REFRESCAR < REF_CYCLES;

    always_comb begin
        {DRAM_RAS_N, DRAM_CAS_N, DRAM_WE_N} = 3'b111;
        DRAM_ADDR = 0;
        DRAM_BA = 0;
        dqm = 0;
        case (estado)
            PRE: begin
                {DRAM_RAS_N, DRAM_CAS_N, DRAM_WE_N} = 3'b010;
                DRAM_ADDR[10] = 1;
            end
            REF1, REF2, REFRESCAR: {DRAM_RAS_N, DRAM_CAS_N, DRAM_WE_N} = 3'b001;
            MODO: begin
                {DRAM_RAS_N, DRAM_CAS_N, DRAM_WE_N} = 3'b000;
                DRAM_ADDR = 13'h020; // CL=2, ráfaga de una palabra
            end
            ACT: begin
                {DRAM_RAS_N, DRAM_CAS_N, DRAM_WE_N} = 3'b011;
                DRAM_BA = addr[24:23];
                DRAM_ADDR = addr[22:10];
            end
            COLUMNA: begin
                {DRAM_RAS_N, DRAM_CAS_N, DRAM_WE_N} = {1'b1, 1'b0, !escritura};
                DRAM_BA = addr[24:23];
                DRAM_ADDR = {2'b0, 1'b1, addr[9:0]};
                dqm = escritura ? ~mascara : 2'b00;
            end
            default: ;
        endcase
    end

    // SW0 no corta el reloj, el refresh ni un acceso físico ya emitido.
    always_ff @(posedge clk) begin
        done <= 0;
        if (estado == REFRESCAR || estado == REF2) REFRESCAR <= 0;
        else if (initialized && REFRESCAR < REF_CYCLES) REFRESCAR <= REFRESCAR + 1'b1;
        case (estado)
            ENCENDIDO: if (encendido == INIT_CYCLES-1) estado <= CKE_NOP;
                       else encendido <= encendido + 1'b1;
            CKE_NOP: estado <= PRE;
            PRE: estado <= REF1;
            REF1: estado <= REF2;
            REF2: estado <= MODO;
            MODO: estado <= LIBRE;
            LIBRE: if (!ready) estado <= REFRESCAR;
                   else if (request) begin
                       addr <= address;
                       escritura <= write;
                       datos <= writedata;
                       mascara <= byte_enable;
                       estado <= ACT;
                   end
            REFRESCAR: estado <= LIBRE;
            ACT: estado <= COLUMNA;
            COLUMNA: if (escritura) estado <= RECUPERAR; else estado <= RD1;
            RD1: estado <= RD2;
            RD2: begin readdata <= DRAM_DQ; estado <= RECUPERAR; end
            RECUPERAR: estado <= FIN;
            FIN: begin done <= 1; estado <= LIBRE; end
            default: estado <= ENCENDIDO;
        endcase
    end
endmodule
