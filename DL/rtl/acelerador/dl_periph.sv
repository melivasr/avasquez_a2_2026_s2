// ============================================================
// dl_periph.sv - periferico completo para Platform Designer: dl_avalon + rom_dataset.
// Unico acceso desde fuera: clk, rst y el esclavo Avalon-MM (mapa de registros en dl_avalon.sv).
// rst es SINCRONO y ACTIVO EN ALTO (declararlo asi en el editor de componentes).
// SIMULACION: nada de esto esta sintetizado [VERIFICAR].
// ============================================================
module dl_periph #(
    parameter USE_SDRAM = 0,
    parameter L        = 32,           // sintetizar solo con L potencia de 2 (32 o 64)
    parameter INIT_LANES = 0,       // Precarga W, b y LFSR desde archivos por lane.
    parameter FW       = 20,
    parameter LUT_FILE = "lut.hex",
    parameter NIMG     = 100,
    parameter IMG_FILE = "ds_img.hex",
    parameter LBL_FILE = "ds_lbl.hex"
) (
    input  logic        clk,
    input  logic        rst,
    input  logic [4:0]  avs_address,
    input  logic        avs_read,
    input  logic        avs_write,
    input  logic [31:0] avs_writedata,
    output logic [31:0] avs_readdata,
    output logic        avs_waitrequest,
    output wire         avs_param_error,
    output wire [191:0] ciclos_fases,
    output wire px_req, lb_req,
    output wire [25:0] px_addr,
    output wire [15:0] lb_addr,
    input wire [7:0] ext_px_data, ext_lb_data,
    input wire dataset_dato_valido,
    output wire motor_ocupado
);
    wire [7:0] px_data;
    wire [7:0] lb_data;

    dl_avalon #(.VARIABLE_DATASET(USE_SDRAM), .L(L), .INIT_LANES(INIT_LANES), .FW(FW), .LUT_FILE(LUT_FILE)) u_avs (
        .clk(clk), .rst(rst),
        .avs_address(avs_address), .avs_read(avs_read), .avs_write(avs_write),
        .avs_writedata(avs_writedata), .avs_readdata(avs_readdata), .avs_waitrequest(avs_waitrequest), .avs_param_error(avs_param_error), .ciclos_fases(ciclos_fases), .motor_ocupado(motor_ocupado),
        .dataset_dato_valido(dataset_dato_valido), .px_req(px_req), .lb_req(lb_req),
        .px_addr(px_addr), .px_data(px_data), .lb_addr(lb_addr), .lb_data(lb_data)
    );

    generate
    if (USE_SDRAM) begin : externa
        assign px_data = ext_px_data;
        assign lb_data = ext_lb_data;
    end else begin : interna
    rom_dataset #(.NIMG(NIMG), .IMG_FILE(IMG_FILE), .LBL_FILE(LBL_FILE)) u_rom (
        .clk(clk), .px_addr(px_addr), .px_data(px_data), .lb_addr(lb_addr), .lb_data(lb_data)
    );
    end
    endgenerate
endmodule
