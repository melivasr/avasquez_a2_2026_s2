// Lee bloques alineados de ocho palabras. Las escrituras siguen siendo individuales.
module sdram_controller #(
    parameter INIT_CYCLES = 2000,
    parameter REF_CYCLES = 60
)(
    input logic clk,
    input logic request, write,
    input logic [24:0] address,
    input logic [15:0] writedata,
    input logic [1:0] byte_enable,
    output wire ready, initialized,
    output logic done = 0,
    output logic [15:0] readdata,
    output logic [127:0] readburst,
    output wire DRAM_CLK, DRAM_CKE, DRAM_CS_N,
    output logic DRAM_RAS_N, DRAM_CAS_N, DRAM_WE_N,
    output logic [12:0] DRAM_ADDR,
    output logic [1:0] DRAM_BA,
    output wire DRAM_LDQM, DRAM_UDQM,
    inout wire [15:0] DRAM_DQ
);
    typedef enum logic [3:0] {ENCENDIDO, CKE_NOP, PRE, REF1, REF2, MODO, LIBRE,
        REFRESCAR, ACT, COLUMNA, CAPTURAR_LECTURA, RECUPERAR, FIN} estado_t;
    estado_t estado = ENCENDIDO;
    logic [$clog2(INIT_CYCLES+1)-1:0] encendido = 0;
    logic [$clog2(REF_CYCLES+1)-1:0] contador_refresh = 0;
    logic [24:0] addr;
    logic [15:0] datos;
    logic [1:0] mascara;
    logic escritura;
    logic [2:0] palabra;
    logic [1:0] dqm;
    // La SDRAM usa el flanco opuesto al del núcleo. Así los comandos y los datos
    // de escritura tienen medio ciclo para estabilizarse. En lectura, la SDRAM pone el dato en DQ.
    assign DRAM_CLK = ~clk;
    assign DRAM_CKE = estado != ENCENDIDO;
    assign DRAM_CS_N = 0;
    assign {DRAM_UDQM, DRAM_LDQM} = dqm;
    assign DRAM_DQ = estado == COLUMNA && escritura ? datos : 16'bz;
    assign initialized = estado >= LIBRE;
    // Con ready en 1 se puede enviar una petición. done avisa cuando termina.
    assign ready = estado == LIBRE && contador_refresh < REF_CYCLES;

    // Entre comandos se envía NOP. Para acceder a un dato, ACT abre la fila
    // y READ o WRITE indica la columna. A10 pide cerrar la fila al terminar.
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
                DRAM_ADDR = 13'h223; // CAS 2, lectura secuencial de 8 palabras, escritura individual
            end
            ACT: begin
                {DRAM_RAS_N, DRAM_CAS_N, DRAM_WE_N} = 3'b011;
                // La dirección por palabra se divide en banco [24:23],
                // fila [22:10] y columna [9:0].
                DRAM_BA = addr[24:23];
                DRAM_ADDR = addr[22:10];
            end
            COLUMNA: begin
                {DRAM_RAS_N, DRAM_CAS_N, DRAM_WE_N} = {1'b1, 1'b0, !escritura};
                DRAM_BA = addr[24:23];
                DRAM_ADDR = {2'b0, 1'b1, addr[9:3], escritura ? addr[2:0] : 3'b0};
                // Cada bit en 1 de DQM impide escribir el byte correspondiente.
                dqm = escritura ? ~mascara : 2'b00;
            end
            default: ;
        endcase
    end

    // Si se pulsa SW0, este controlador termina el acceso en curso y sigue refrescando.
    always_ff @(posedge clk) begin
        done <= 0;
        // Si toca refrescar mientras hay un acceso, se espera a que termine.
        // El refresco se hace antes de aceptar otra petición.
        if (estado == REFRESCAR || estado == REF2) contador_refresh <= 0;
        else if (initialized && contador_refresh < REF_CYCLES) contador_refresh <= contador_refresh + 1'b1;
        case (estado)
            // Tras la espera inicial se habilita CKE, se cierran los bancos,
            // se emiten dos refrescos y se carga el registro de modo.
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
                       palabra <= 0;
                       escritura <= write;
                       datos <= writedata;
                       mascara <= byte_enable;
                       estado <= ACT;
                   end
            REFRESCAR: estado <= LIBRE;
            ACT: estado <= COLUMNA;
            COLUMNA: if (escritura) estado <= RECUPERAR; else estado <= CAPTURAR_LECTURA;
            // El primer dato está disponible en el siguiente flanco de núcleo
            // de este estado, con el reloj SDRAM invertido.
            CAPTURAR_LECTURA: begin
                readburst[16*palabra +: 16] <= DRAM_DQ;
                if (palabra == addr[2:0]) readdata <= DRAM_DQ;
                if (palabra == 7) estado <= RECUPERAR;
                else palabra <= palabra + 1'b1;
            end
            RECUPERAR: estado <= FIN;
            FIN: begin done <= 1; estado <= LIBRE; end
            default: estado <= ENCENDIDO;
        endcase
    end
endmodule
