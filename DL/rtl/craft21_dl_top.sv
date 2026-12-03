// Craft21 y el acelerador comparten el reloj y el reset activo en alto.
module craft21_dl_top #(
    parameter USE_SDRAM = 0,
    parameter L = 32,
    parameter TRAIN_CONFIG = 0,
    parameter RAM_ADDR_WIDTH = 16,
    parameter INIT_LANES = 0,       // Precarga W, b y LFSR desde archivos por lane.
    parameter FW = 20,
    parameter LUT_FILE = "lut.hex",
    parameter NIMG = 100,
    parameter IMG_FILE = "ds_img.hex",
    parameter LBL_FILE = "ds_lbl.hex"
)(
    input logic clk,
    input logic reset,
    output wire command_accepted,
    output wire [191:0] ciclos_fases,
    output wire motor_ocupado,
    output wire run_ready,
    input wire iniciar, jtag_pendiente, jtag_read, jtag_write,
    input wire [21:0] jtag_address,
    input wire [31:0] jtag_writedata,
    output wire [31:0] jtag_readdata,
    output wire jtag_waitrequest, jtag_param_error, jtag_ocupado,
    output logic iniciado, terminado,
    output logic [2:0] error_code,
    input wire mem_ready, mem_done, mem_initialized,
    input wire [15:0] mem_rdata,
    input wire [127:0] mem_burst,
    output wire mem_req, mem_write,
    output wire [24:0] mem_addr,
    output wire [15:0] mem_wdata
);
    logic [4:0] address;
    logic read, write, waitrequest;
    logic [31:0] writedata, readdata;
    localparam MAX_EPOCHS = ((1 << RAM_ADDR_WIDTH) - 'h180) / 40;
    logic [15:0] n_epochs, n_images;
    logic [31:0] ciclos_cpu, transacciones, ciclos_espera;
    wire terminal = terminado || error_code != 0;
    wire dataset_valido;
    wire [15:0] dataset_imagenes;
    // Limita los ciclos totales de 32 bits manteniendo 60 000 imágenes por época.
    wire [31:0] muestras = 32'(n_epochs) * 32'(n_images);
    wire config_valida = n_epochs != 0 && n_images != 0 &&
        (!USE_SDRAM || (dataset_valido && n_images <= dataset_imagenes && muestras <= 300000));
    assign run_ready = TRAIN_CONFIG && !reset && !iniciado && config_valida;
    wire elegir_jtag = TRAIN_CONFIG && (!iniciado || terminal);
    wire reset_cpu = reset || (TRAIN_CONFIG && !iniciado);

    wire [21:0] bus_addr = elegir_jtag ? jtag_address : {6'd1, 9'd0, address, 2'b00};
    wire bus_read = !reset && (elegir_jtag ? jtag_read : (!reset_cpu && read));
    wire bus_write = !reset && (elegir_jtag ? jtag_write : (!reset_cpu && write));
    wire [31:0] bus_wdata = elegir_jtag ? jtag_writedata : writedata;
    wire [4:0] indice = bus_addr[6:2];
    wire mmio = bus_addr[21:7] == 15'h200 && bus_addr[1:0] == 0;
    wire acelerador = mmio && (indice <= 5'h0d || (indice >= 5'h10 && indice <= 5'h13));
    wire sistema = TRAIN_CONFIG && mmio && indice >= 5'h14 && indice <= 5'h1a;
    wire [21:0] offset_hist = bus_addr - 22'h020000;
    wire historial = elegir_jtag && terminado && bus_addr >= 22'h020000 &&
                     bus_addr[1:0] == 0 && offset_hist < 22'(n_epochs)*22'd40 &&
                     offset_hist < (1 << RAM_ADDR_WIDTH) - 'h180;
    wire [31:0] historial_addr = {10'd0, offset_hist} + 32'h180;
    wire [31:0] historial_data, dl_rdata;
    wire dl_espera, dl_param_error;

    // El host solo modifica configuración en preparación y RD_ADDR al exportar.
    wire dl_escritura = !elegir_jtag ||
        (!iniciado && ((indice == 5'h03 && bus_wdata == 4) ||
          (!config_valida && (indice == 5'h10 || indice == 5'h11)))) ||
        (terminado && indice == 5'h12);
    wire cfg_escritura = elegir_jtag && !iniciado &&
                          (indice == 5'h14 || indice == 5'h15);
    wire fin_escritura = !elegir_jtag && iniciado && !terminal &&
                         indice == 5'h18 && bus_wdata >= 1 && bus_wdata <= 4;
    wire sdram_sel = USE_SDRAM && elegir_jtag && bus_addr[21:5] == 17'h804 &&
                      bus_addr[1:0] == 0 && bus_addr[4:2] <= 4;
    wire sdram_espera, sdram_error;
    wire [31:0] sdram_rdata;
    wire lectura_valida = acelerador || sistema || historial || sdram_sel;
    wire escritura_valida = (acelerador && dl_escritura) ||
                            (sistema && (cfg_escritura || fin_escritura)) || (sdram_sel && !iniciado);
    wire espera_esclavo = acelerador && (bus_read || (bus_write && dl_escritura)) && dl_espera || (sdram_sel && sdram_espera);
    wire historial_leer = bus_read && historial;
    wire aceptado = !reset_cpu && !elegir_jtag && (read || write) && !waitrequest;

    logic [1:0] destino_lectura;
    logic [31:0] cfg_rdata;
    assign readdata = destino_lectura == 2'd1 ? cfg_rdata :
                      destino_lectura == 2'd2 ? historial_data :
                      destino_lectura == 2'd3 ? sdram_rdata : dl_rdata;
    assign waitrequest = elegir_jtag || espera_esclavo;
    assign jtag_waitrequest = elegir_jtag && espera_esclavo;
    assign jtag_readdata = readdata;
    assign jtag_ocupado = TRAIN_CONFIG && !elegir_jtag;
    assign jtag_param_error = elegir_jtag &&
        ((bus_read && !lectura_valida) || (bus_write && !escritura_valida) ||
         (bus_write && sistema && cfg_escritura &&
          ((indice == 5'h14 && bus_wdata > MAX_EPOCHS) ||
           (indice == 5'h15 && bus_wdata > NIMG))) ||
         (acelerador && dl_param_error) || (sdram_sel && sdram_error));
    assign command_accepted = aceptado && write && address == 5'd1;

    always_ff @(posedge clk) begin
        if (reset) begin
            iniciado <= 0;
            terminado <= 0;
            error_code <= 0;
            n_epochs <= 0;
            n_images <= 0;
            ciclos_cpu <= 0;
            transacciones <= 0;
            ciclos_espera <= 0;
            destino_lectura <= 0;
            cfg_rdata <= 0;
        end else begin
            if (TRAIN_CONFIG && !iniciado && iniciar && config_valida &&
                !jtag_pendiente && !jtag_read && !jtag_write)
                iniciado <= 1;
            if (TRAIN_CONFIG && iniciado && !terminal && !(&ciclos_cpu)) begin
                ciclos_cpu <= ciclos_cpu + 32'd1;
                transacciones <= transacciones + 32'(aceptado);
                ciclos_espera <= ciclos_espera + 32'(read || (write && waitrequest));
            end
            if (bus_write && sistema) begin
                if (cfg_escritura && indice == 5'h14)
                    n_epochs <= bus_wdata <= MAX_EPOCHS ? bus_wdata[15:0] : 16'd0;
                if (cfg_escritura && indice == 5'h15)
                    n_images <= bus_wdata <= NIMG ? bus_wdata[15:0] : 16'd0;
                if (fin_escritura) begin
                    terminado <= bus_wdata == 1;
                    error_code <= bus_wdata == 1 ? 3'd0 : bus_wdata[2:0] - 3'd1;
                end
            end
            if (TRAIN_CONFIG && iniciado && !terminal && (&ciclos_cpu)) begin
                terminado <= 0;
                error_code <= 3'd4;
            end
            if (bus_read && !espera_esclavo) begin
                destino_lectura <= sistema ? 2'd1 : historial ? 2'd2 : sdram_sel ? 2'd3 : 2'd0;
                if (sistema) begin
                    case (indice)
                        5'h14: cfg_rdata <= {16'd0, n_epochs};
                        5'h15: cfg_rdata <= {16'd0, n_images};
                        5'h16: cfg_rdata <= {16'(MAX_EPOCHS), 16'(NIMG)};
                        5'h17: cfg_rdata <= ciclos_cpu;
                        5'h18: cfg_rdata <= {24'hc42102, 1'b0, error_code,
                                            iniciado && !terminal, error_code != 0, terminado, terminal};
                        5'h19: cfg_rdata <= transacciones;
                        5'h1a: cfg_rdata <= ciclos_espera;
                        default: cfg_rdata <= 0;
                    endcase
                end
            end
        end
    end

    top #(.ENABLE_MMIO(1), .TRAIN_CONFIG(TRAIN_CONFIG), .RAM_ADDR_WIDTH(RAM_ADDR_WIDTH)) cpu (
        .clk(clk), .reset(reset_cpu),
        .av_address(address), .av_read(read), .av_write(write),
        .av_writedata(writedata), .av_readdata(readdata),
        .av_waitrequest(waitrequest),
        .historial_leer(historial_leer), .historial_addr(historial_addr), .historial_data(historial_data)
    );

    wire px_req, lb_req, dataset_dato_valido;
    wire [25:0] px_addr;
    wire [15:0] lb_addr;
    wire [7:0] px_data, lb_data;
    generate
    if (USE_SDRAM) begin : memoria_dataset
        sdram_dataset_interface dataset (
            .clk(clk), .reset(reset), .registro(bus_addr[4:2]),
            .leer(sdram_sel && bus_read), .escribir(sdram_sel && bus_write && !iniciado),
            .wdata(bus_wdata), .rdata(sdram_rdata), .espera(sdram_espera), .error(sdram_error),
            .dataset_valido(dataset_valido), .imagenes(dataset_imagenes),
            .px_req(px_req), .lb_req(lb_req), .px_addr(px_addr), .lb_addr(lb_addr),
            .px_data(px_data), .lb_data(lb_data), .dataset_dato_valido(dataset_dato_valido),
            .mem_ready(mem_ready), .mem_done(mem_done), .mem_initialized(mem_initialized),
            .mem_rdata(mem_rdata), .mem_burst(mem_burst), .mem_req(mem_req), .mem_write(mem_write),
            .mem_addr(mem_addr), .mem_wdata(mem_wdata)
        );
    end else begin : dataset_rom
        assign {sdram_espera, sdram_error, sdram_rdata} = '0;
        assign {dataset_valido, dataset_imagenes, px_data, lb_data, dataset_dato_valido} = '0;
        assign {mem_req, mem_write, mem_addr, mem_wdata} = '0;
    end

    endgenerate

    dl_periph #(
        .USE_SDRAM(USE_SDRAM),
        .L(L), .INIT_LANES(INIT_LANES), .FW(FW), .LUT_FILE(LUT_FILE), .NIMG(NIMG),
        .IMG_FILE(IMG_FILE), .LBL_FILE(LBL_FILE)
    ) accelerator (
        .clk(clk), .rst(reset),
        .avs_address(indice),
        .avs_read(bus_read && acelerador), .avs_write(bus_write && acelerador && dl_escritura),
        .avs_writedata(bus_wdata), .avs_readdata(dl_rdata),
        .avs_waitrequest(dl_espera), .avs_param_error(dl_param_error), .ciclos_fases(ciclos_fases),
        .motor_ocupado(motor_ocupado),
        .px_req(px_req), .lb_req(lb_req), .px_addr(px_addr), .lb_addr(lb_addr),
        .ext_px_data(px_data), .ext_lb_data(lb_data), .dataset_dato_valido(dataset_dato_valido)
    );
endmodule
