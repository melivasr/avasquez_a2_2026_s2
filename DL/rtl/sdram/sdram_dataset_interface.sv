// Por Avalon se guarda y se relee MNIST. Cuando el acelerador ejecuta
// LOADX, pide aquí los píxeles y las etiquetas que necesita.
module sdram_dataset_interface (
    input logic clk, reset,
    input logic [2:0] registro,
    input logic leer, escribir,
    input logic [31:0] wdata,
    output logic [31:0] rdata,
    output wire espera, error,
    output logic dataset_valido = 0,
    output logic [15:0] imagenes = 0,
    input logic px_req, lb_req,
    input logic [25:0] px_addr,
    input logic [15:0] lb_addr,
    output wire [7:0] px_data, lb_data,
    output wire dataset_dato_valido,
    input logic mem_ready, mem_done, mem_initialized,
    input logic [15:0] mem_rdata,
    output wire mem_req, mem_write,
    output wire [24:0] mem_addr,
    output wire [15:0] mem_wdata
);
    localparam [2:0] ESTADO = 0, TAMANO = 1, DIRECCION = 2, DATOS = 3, COMMIT = 4;
    typedef enum logic [2:0] {LIBRE, BAJO, RESP_BAJO, ALTO, RESP_ALTO, RESP_BUS, PIXEL} estado_t;
    estado_t estado;
    // El cursor marca dónde va el próximo acceso. escritos cuenta cuántos
    // bytes se han cargado, incluso si se mueve el cursor para comprobarlos.
    logic [26:0] cursor, escritos;
    // Los píxeles ocupan los primeros N × 784 bytes. Las N etiquetas van
    // a continuación y la carga se completa hasta un múltiplo de cuatro.
    logic [25:0] etiquetas = 0;
    wire [26:0] total = ({1'b0, etiquetas} + {11'd0, imagenes} + 27'd3) & ~27'd3;
    logic [31:0] datos_bus;
    logic escritura, cache_valida;
    logic [24:0] cache_addr;
    logic [15:0] cache_dato;
    // Se guarda la última palabra leída para poder usar sus dos bytes.
    // Una dirección par pide el byte bajo. Una impar pide el alto.
    wire [25:0] byte_motor = lb_req ? etiquetas + {10'd0, lb_addr} : px_addr;
    wire hit = cache_valida && cache_addr == byte_motor[25:1];
    wire [7:0] byte_cache = byte_motor[0] ? cache_dato[15:8] : cache_dato[7:0];
    assign px_data = byte_cache;
    assign lb_data = byte_cache;
    assign dataset_dato_valido = hit && dataset_valido && (px_req || lb_req);

    wire direccion_valida =
        wdata <= 32'h03fffffc && wdata[1:0] == 2'b00;
    // Sin tamaño declarado se permiten escrituras directas para pruebas.
    // Durante la carga, cada escritura debe seguir a la anterior.
    wire datos_validos =
        cursor < 27'h4000000 &&
        mem_initialized &&
        (!escribir ||
         (!dataset_valido &&
          (imagenes == 0 || (cursor == escritos && cursor < total))));
    // Antes de pedir el commit, Tcl compara lo leído con el archivo original.
    // El RTL comprueba que se haya escrito la cantidad de bytes anunciada.
    wire commit_valido =
        mem_initialized && imagenes != 0 && escritos == total && wdata == 1;

    wire error_lectura =
        leer && (registro > DATOS || (registro == DATOS && !datos_validos));
    wire error_escritura =
        escribir &&
        ((registro == TAMANO && (wdata == 0 || wdata > 60000)) ||
         (registro == DIRECCION && !direccion_valida) ||
         (registro == DATOS && !datos_validos) ||
         (registro == COMMIT && !commit_valido) ||
         registro == ESTADO || registro > COMMIT);
    assign error = error_lectura || error_escritura;

    // Un acceso a DATOS ocupa dos transferencias de 16 bits. Avalon espera
    // hasta que ambas terminen. Los registros de control son locales.
    wire acceso_bus = (leer || escribir) && registro == DATOS && !error;
    assign espera = acceso_bus && estado != RESP_BUS;
    wire pedir_pixel = estado == LIBRE && dataset_valido && (px_req || lb_req) && !hit;
    assign mem_req =
        !reset && (estado == BAJO || estado == ALTO || pedir_pixel);
    assign mem_write = !pedir_pixel && escritura;
    assign mem_addr = pedir_pixel ? byte_motor[25:1] : {cursor[25:2], estado == ALTO};
    assign mem_wdata =
        estado == ALTO ? datos_bus[31:16] : datos_bus[15:0];

    always_ff @(posedge clk) begin
        // SW0 reinicia el acceso y la caché. El tamaño y la posición de las
        // etiquetas se conservan si la carga llegó al commit.
        if (reset) begin
            estado <= LIBRE;
            cursor <= 0;
            escritos <= 0;
            if (!dataset_valido) begin
                etiquetas <= 0;
                imagenes <= 0;
            end
            rdata <= 0;
            cache_valida <= 0;
        end else begin
            if (leer && !error && !espera) begin
                case (registro)
                    ESTADO: rdata <= {29'd0, estado != LIBRE || !mem_ready, dataset_valido, mem_initialized};
                    TAMANO: rdata <= {16'd0, imagenes};
                    DIRECCION: rdata <= {5'd0, cursor};
                    DATOS: rdata <= datos_bus;
                    default: rdata <= 0;
                endcase
            end
            if (escribir && !error && !espera) begin
                case (registro)
                    TAMANO: begin
                        imagenes <= wdata[15:0];
                        etiquetas <= (26'(wdata) << 9) + (26'(wdata) << 8) + (26'(wdata) << 4);
                        cursor <= 0;
                        escritos <= 0;
                        dataset_valido <= 0;
                        cache_valida <= 0;
                    end
                    DIRECCION: cursor <= wdata[26:0];
                    COMMIT: dataset_valido <= 1;
                    default: ;
                endcase
            end
            case (estado)
                LIBRE: if (acceso_bus) begin
                    datos_bus <= wdata;
                    escritura <= escribir;
                    estado <= BAJO;
                end else if (pedir_pixel && mem_ready) begin
                    cache_addr <= byte_motor[25:1];
                    cache_valida <= 0;
                    estado <= PIXEL;
                end
                // Se transfiere primero la mitad baja. Con mem_ready se puede
                // pedir el acceso y con mem_done se sabe que ya terminó.
                BAJO: if (mem_ready) estado <= RESP_BAJO;
                RESP_BAJO: if (mem_done) begin
                    if (!escritura) datos_bus[15:0] <= mem_rdata;
                    estado <= ALTO;
                end
                ALTO: if (mem_ready) estado <= RESP_ALTO;
                RESP_ALTO: if (mem_done) begin
                    if (!escritura) datos_bus[31:16] <= mem_rdata;
                    estado <= RESP_BUS;
                end
                // Al completar la palabra de 32 bits, el cursor avanza cuatro bytes
                // para dejar listo el siguiente acceso.
                RESP_BUS: begin
                    cursor <= cursor + 27'd4;
                    if (escritura && imagenes != 0) escritos <= escritos + 27'd4;
                    estado <= LIBRE;
                end
                PIXEL: if (mem_done) begin
                    cache_dato <= mem_rdata;
                    cache_valida <= 1;
                    estado <= LIBRE;
                end
                default: estado <= LIBRE;
            endcase
        end
    end
endmodule
