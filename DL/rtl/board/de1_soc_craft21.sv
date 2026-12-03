// LEDR[0..3]: espera, ejecución, FINISHED y error. LEDR[6:4]: código. LEDR[7]: ocupado.
module de1_soc_craft21 #(
    parameter USE_SDRAM = 1,
    parameter RAM_ADDR_WIDTH = 11,
    parameter SW_CLK_HZ = 10_000_000,
    parameter SW_DEBOUNCE_MS = 20
)(
    input logic CLOCK_50,
    input logic [1:0] SW,
    output logic [9:0] LEDR,
    output wire DRAM_CLK, DRAM_CKE, DRAM_CS_N, DRAM_RAS_N, DRAM_CAS_N, DRAM_WE_N,
    output wire [12:0] DRAM_ADDR,
    output wire [1:0] DRAM_BA,
    output wire DRAM_LDQM, DRAM_UDQM,
    inout wire [15:0] DRAM_DQ
);
    // CLOCK_50 / 5. El reloj registrado tiene 40 ns alto y 60 ns bajo.
    logic [2:0] core_div = 0;
    logic core_clk = 0;
    always @(posedge CLOCK_50) begin
        if (core_div == 4) core_div <= 0;
        else core_div <= core_div + 1'b1;
        if (core_div == 0) core_clk <= 1;
        if (core_div == 2) core_clk <= 0;
    end

    logic [1:0] reset_sync = 2'b11;
    wire reset = reset_sync[1];
    always @(posedge core_clk or posedge SW[0]) begin
        if (SW[0])
            reset_sync <= 2'b11;
        else
            reset_sync <= {reset_sync[0], 1'b0};
    end

    wire iniciar;
    switch_debounced #(
        .CLK_HZ(SW_CLK_HZ), .DEBOUNCE_MS(SW_DEBOUNCE_MS)
    ) interruptor_inicio (
        .clk(core_clk), .rst(reset), .sw_in(SW[1]), .posedge_pulse(iniciar)
    );

    wire iniciado, terminado, motor_ocupado;
    wire [2:0] error_code;
    wire [21:0] jtag_addr;
    wire jtag_lee, jtag_escribe, jtag_espera, jtag_pendiente, jtag_error, jtag_ocupado;
    wire [31:0] jtag_wdata, jtag_rdata;
    wire run_reset, run_start, run_ready;
    wire [31:0] run_state = {24'hc42103, 1'b0, error_code,
                            jtag_ocupado, error_code != 0, terminado,
                            terminado || error_code != 0};
    jtag resultados (
        .reset(reset), .core_clk(core_clk), .ocupado(jtag_pendiente),
        .av_address(jtag_addr), .av_read(jtag_lee), .av_write(jtag_escribe),
        .av_writedata(jtag_wdata), .av_readdata(jtag_rdata),
        .av_waitrequest(jtag_espera), .av_param_error(jtag_error), .av_ocupado(jtag_ocupado),
        .run_state(run_state), .run_ready(run_ready), .run_reset(run_reset), .run_start(run_start)
    );

    wire mem_ready, mem_done, mem_initialized, mem_req, mem_write;
    wire [24:0] mem_addr;
    wire [15:0] mem_wdata, mem_rdata;
    wire [127:0] mem_burst;
    generate
    if (USE_SDRAM) begin : memoria
        sdram_controller sdram (
            .clk(core_clk), .request(mem_req), .write(mem_write), .address(mem_addr),
            .writedata(mem_wdata), .byte_enable(2'b11), .ready(mem_ready),
            .initialized(mem_initialized), .done(mem_done), .readdata(mem_rdata), .readburst(mem_burst),
            .DRAM_CLK(DRAM_CLK), .DRAM_CKE(DRAM_CKE), .DRAM_CS_N(DRAM_CS_N),
            .DRAM_RAS_N(DRAM_RAS_N), .DRAM_CAS_N(DRAM_CAS_N), .DRAM_WE_N(DRAM_WE_N),
            .DRAM_ADDR(DRAM_ADDR), .DRAM_BA(DRAM_BA), .DRAM_LDQM(DRAM_LDQM),
            .DRAM_UDQM(DRAM_UDQM), .DRAM_DQ(DRAM_DQ)
        );
    end else begin : sin_memoria
        assign {mem_ready, mem_done, mem_initialized, mem_rdata, mem_burst} = '0;
        assign {DRAM_CLK, DRAM_CKE, DRAM_ADDR, DRAM_BA} = '0;
        assign {DRAM_CS_N, DRAM_RAS_N, DRAM_CAS_N, DRAM_WE_N, DRAM_LDQM, DRAM_UDQM} = '1;
        assign DRAM_DQ = 'z;
    end

    endgenerate

    craft21_dl_top #(
        .RAM_ADDR_WIDTH(RAM_ADDR_WIDTH), .L(32), .FW(20), .TRAIN_CONFIG(1), .INIT_LANES(1),
        .USE_SDRAM(USE_SDRAM), .NIMG(USE_SDRAM ? 60000 : 2),
        .IMG_FILE("m2_hist_img.hex"), .LBL_FILE("m2_hist_lbl.hex"), .LUT_FILE("m2_hist_lut.hex")
    ) system_dut (
        .clk(core_clk), .reset(reset || run_reset), .iniciar(iniciar || run_start),
        .run_ready(run_ready),
        .iniciado(iniciado), .terminado(terminado), .error_code(error_code),
        .command_accepted(), .ciclos_fases(),
        .motor_ocupado(motor_ocupado), .jtag_pendiente(jtag_pendiente),
        .jtag_address(jtag_addr), .jtag_read(jtag_lee), .jtag_write(jtag_escribe),
        .jtag_writedata(jtag_wdata), .jtag_readdata(jtag_rdata), .jtag_waitrequest(jtag_espera),
        .jtag_param_error(jtag_error), .jtag_ocupado(jtag_ocupado),
        .mem_ready(mem_ready), .mem_done(mem_done), .mem_initialized(mem_initialized),
        .mem_rdata(mem_rdata), .mem_burst(mem_burst), .mem_req(mem_req), .mem_write(mem_write),
        .mem_addr(mem_addr), .mem_wdata(mem_wdata)
    );

    wire error = error_code != 0;
    assign LEDR = reset ? 10'b0000000001 :
                  {2'b00, motor_ocupado, error_code,
                   error, terminado, iniciado && !terminado && !error, !iniciado};
endmodule
