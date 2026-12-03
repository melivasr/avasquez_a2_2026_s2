module top #(
    parameter ENABLE_MMIO = 0,
    parameter TRAIN_CONFIG = 0,
    parameter RAM_ADDR_WIDTH = 16
)(
    input logic clk,
    input logic reset,
    output logic [4:0] av_address,
    output logic av_read, av_write,
    output logic [31:0] av_writedata,
    input logic [31:0] av_readdata,
    input logic av_waitrequest,
    input logic historial_leer,
    input logic [31:0] historial_addr,
    output wire [31:0] historial_data
);

// ==========================================================
//   DECLARACIONES — TODAS ARRIBA, ANTES DE CUALQUIER INSTANCIA
// ==========================================================

// IF
logic [31:0] pcF, pc4F, instrF;

// IF/ID → ID
logic [31:0] instrDE, pcDE, pc4DE;

logic [31:0] pc4DEOUT, pcDEOUT;

// ID → ID/EX
logic        jumpDE, bltDE, bgeDE, bneDE, beqDE;
logic [1:0] result_srcDE;
logic alu_srcDE;
logic        we_memDE;
logic [4:0]  alu_controlDE, instrDDE;
logic        we_regDE;
logic [31:0] rd1DE, rd2DE, immDE;

// ID/EX → EX
logic        jumpEX, bltEX, bgeEX, bneEX, beqEX;
logic [1:0] result_srcEX;
logic alu_srcEX;
logic        we_memEX;
logic [4:0]  alu_controlEX, instrDEX;
logic        we_regEX;
logic [31:0] rd1EX, rd2EX, immEX, pc_actEX, pcplus4EX;
logic        pc_srcEX;

// EX → EX/MEM
logic [31:0] alu_resultEX, pc_targetEX;
logic [1:0]  result_srcEX_out;
logic        we_memEX_out;
logic        we_regEX_out;
logic [31:0] rd2EX_out, pcplus4EX_out;
logic [4:0]  instrDEX_out;

// EX/MEM → MEM
logic [1:0]  result_srcMEM;
logic        we_memMEM;
logic        we_regMEM;
logic [31:0] alu_resultMEM, rd2MEM, pcPlus4MEM;
logic [4:0]  instrDMEM;

// MEM → MEM/WB
logic [31:0] rMemDataMEM;
logic [31:0] alu_resultMEM_out, pcPlus4MEM_out;
logic [4:0]  instrDMEM_out;

// MEM/WB → WB
logic [1:0]  result_srcWB;
logic        we_regWB;
logic [31:0] rMemDataWB, alu_resultWB, pc_plus4WB;
logic [4:0]  instrDWB;

// WB → feedback
logic [31:0] newpc, wdWB;
logic        we_regWB_fb;
logic [4:0]  instrDWB_fb;

// Hazard Unit Salidas
logic stallIF;
logic stallD, flushD, flushE;
logic stallE, stallM, stallW;

logic [4:0] rs1DEX, rs2DEX;// intermedio

logic [1:0] forwardA, forwardB;


// forward de ex y mem
logic [31:0] ex_mem_hz; // entrada execute, salida mem y wb
// wdWB = mem_wb;

//entradas de Hazard
//pc_srcEX ya existe
logic [4:0] rs1DE, rs2DE; // entrada de ID_EX y de Hazard
logic [4:0] rs1EX, rs2EX, rdEX;
logic [4:0] rdMEM;
logic we_reg_mem;
logic result_src_0;

logic [4:0] rdWB;
logic we_reg_wb;
logic stall_mem;
logic redirectEX, control_pending;
logic local_store;
logic wb_retired, wb_commit;

// Mientras MEM espera, EX conserva la rama y WB mantiene disponible
// su resultado para los operandos de EX que lo necesiten.
assign redirectEX = pc_srcEX && !stall_mem;
assign control_pending = jumpDE || beqDE || bneDE || bltDE || bgeDE ||
                         jumpEX || beqEX || bneEX || bltEX || bgeEX;
assign wb_commit = we_regWB && !wb_retired && !reset;

always_ff @(posedge clk or posedge reset) begin
    if (reset)
        wb_retired <= 1'b0;
    else if (!stallW)
        wb_retired <= 1'b0;
    else if (wb_commit)
        wb_retired <= 1'b1;
end

// ==========================================================
//                       ISSUE
// ==========================================================

issue Issue(
    .clk(clk),
    .reset(reset),
    .stallIF(stallIF),
    .redirect(redirectEX),
    .control_pending(control_pending),
    .new_addr(newpc),
    .addr(pcF),
    .pc_plus4F(pc4F),
    .instr(instrF)
);

// ==========================================================
//                       IF/ID
// ==========================================================

if_id_pipe if_id(
    .clk(clk),
    .reset(reset),

    .instr_in(instrF),
    .pc_in(pc4F),
    .addr_in(pcF),

    .stallD(stallD),
    .flushD(flushD),

    .instr_out(instrDE),
    .pc_out(pc4DE),
    .addr_out(pcDE)
);

// ==========================================================
//                       DECODE
// ==========================================================

decode Decode(
    .clk(clk),
    .instr(instrDE), 
    .pc_plus4(pc4DE), 
    .pc_act(pcDE),
    .we_regWB(wb_commit),
    .wd(wdWB), 
    .instrDIN(instrDWB),
    .jump(jumpDE), 
    .blt(bltDE), 
    .bge(bgeDE), 
    .bne(bneDE), 
    .beq(beqDE), 
    .result_src(result_srcDE), 
    .alu_src(alu_srcDE),
    .we_mem(we_memDE), 
    .alu_control(alu_controlDE), 
    .instrDOUT(instrDDE),
    .we_reg(we_regDE),
    .rd1(rd1DE), 
    .rd2(rd2DE), 
    .imm(immDE), 
    .pc_actOUT(pcDEOUT), 
    .pc_plus4OUT(pc4DEOUT), 

    .rs1DE(rs1DE),
    .rs2DE(rs2DE) 
);

// ==========================================================
//                       ID/EX
// ==========================================================

id_ex_pipe id_ex(
    .clk(clk),
    .reset(reset),

    .jump(jumpDE), 
    .blt(bltDE), 
    .bge(bgeDE), 
    .bne(bneDE), 
    .beq(beqDE),
    .result_src(result_srcDE), 
    .alu_src(alu_srcDE), 
    .we_mem(we_memDE), 
    .alu_control(alu_controlDE), 
    .we_reg(we_regDE),
    .instrD(instrDDE),
    .rd1(rd1DE), 
    .rd2(rd2DE), 
    .imm(immDE), 
    .pc_act(pcDEOUT), 
    .pcplus4(pc4DEOUT), 

    .rs1DIN(rs1DE),
    .rs2DIN(rs2DE),

    .flushE(flushE),
    .stallE(stallE),

    .jumpOUT(jumpEX), 
    .bltOUT(bltEX), 
    .bgeOUT(bgeEX), 
    .bneOUT(bneEX), 
    .beqOUT(beqEX), 
    .result_srcOUT(result_srcEX), 
    .alu_srcOUT(alu_srcEX),
    .we_memOUT(we_memEX), 
    .alu_controlOUT(alu_controlEX),
    .we_regOUT(we_regEX), 
    .rd1OUT(rd1EX), 
    .rd2OUT(rd2EX), 
    .immOUT(immEX), 
    .pc_actOUT(pc_actEX), 
    .pcplus4OUT(pcplus4EX), 
    .instrDOUT(instrDEX),

    .rs1DOUT(rs1DEX),
    .rs2DOUT(rs2DEX)
);

// ==========================================================
//                       EX
// ==========================================================

execute Exec(
    .jump(jumpEX),
    .blt(bltEX), 
    .bge(bgeEX),
    .bne(bneEX), 
    .beq(beqEX),
    .result_src(result_srcEX),
    .we_mem(we_memEX), 
    .alu_control(alu_controlEX),
    .alu_src(alu_srcEX),
    .we_reg(we_regEX),
    .rd1E(rd1EX), 
    .rd2E(rd2EX), 
    .immE(immEX),
    .pc_actE(pc_actEX),
    .pc_plus4E(pcplus4EX), 
    .instrD(instrDEX),

    .rs1EIN(rs1DEX),
    .rs2EIN(rs2DEX),
    .forwardA(forwardA),
    .forwardB(forwardB),
    .ex_mem(ex_mem_hz),
    .mem_wb(wdWB),
    .pc_srcEx(pc_srcEX), // Se aplica cuando MEM libera EX
    .result_srcOUT(result_srcEX_out),
    .we_memOUT(we_memEX_out), 
    .we_regOUT(we_regEX_out), 
    .alu_result(alu_resultEX), 
    .rd2OUT(rd2EX_out), 
    .pc_plus4OUT(pcplus4EX_out),
    .pc_targetOUT(pc_targetEX),
    .instrDOUT(instrDEX_out),

    .instrDOUT_hz(rdEX),
    .rs1EOUT(rs1EX),
    .rs2EOUT(rs2EX),

    .result_src_0(result_src_0)
);

// ==========================================================
//                       EX/MEM
// ==========================================================

ex_mem_pipe ex_mem(
    .clk(clk),
    .reset(reset),
    .stallM(stallM),
    .result_src(result_srcEX_out),
    .we_mem(we_memEX_out), 
    .we_reg(we_regEX_out), 
    .alu_result(alu_resultEX), 
    .rd2(rd2EX_out),
    .pcPlus4(pcplus4EX_out),
    .instrD(instrDEX_out), 
    .result_srcOUT(result_srcMEM), 
    .we_memOUT(we_memMEM), 
    .we_regOUT(we_regMEM), 
    .alu_resultOUT(alu_resultMEM),
    .rd2OUT(rd2MEM), 
    .pcPlus4OUT(pcPlus4MEM),
    .instrDOUT(instrDMEM)
);

// ==========================================================
//                       MEM
// ==========================================================

memory #(
    .ENABLE_MMIO(ENABLE_MMIO), .TRAIN_CONFIG(TRAIN_CONFIG), .RAM_ADDR_WIDTH(RAM_ADDR_WIDTH)
) Memory(
    .clk(clk),
    .reset(reset),
    .we_mem(we_memMEM), 
    .we_reg(we_regMEM),
    .result_src(result_srcMEM),
    .alu_result(alu_resultMEM), 
    .rd2(rd2MEM), 
    .pc_plus4(pcPlus4MEM),
    .instrD(instrDMEM),
    .rMemData(rMemDataMEM), 
    .alu_resultOUT(alu_resultMEM_out), 
    .pc_plus4OUT(pcPlus4MEM_out),
    .instrDOUT(instrDMEM_out),
    .instrMOUT_hz(rdMEM),
    .we_reg_MEM_hz(we_reg_mem),
    .ex_mem(ex_mem_hz),
    .stall_mem(stall_mem), .local_store(local_store),
    .historial_leer(historial_leer), .historial_addr(historial_addr), .historial_data(historial_data),
    .av_address(av_address), .av_read(av_read), .av_write(av_write),
    .av_writedata(av_writedata), .av_readdata(av_readdata),
    .av_waitrequest(av_waitrequest)
);

// ==========================================================
//                       MEM/WB
// ==========================================================


mem_wb_pipe mem_wb(
    .clk(clk),
    .reset(reset),
    .stallW(stallW),
    // señales de control vienen directo de ex_mem_pipe (no pasan por memory)
    .result_src(result_srcMEM), 
    .we_reg(we_regMEM), 
    // datos vienen de memory
    .rMemData(rMemDataMEM),  
    .alu_result(alu_resultMEM_out), 
    .pcPlus4(pcPlus4MEM_out),
    .instrD(instrDMEM_out), 
    .result_srcOUT(result_srcWB), 
    .we_regOUT(we_regWB), 
    .rMemDataOUT(rMemDataWB),  
    .alu_resultOUT(alu_resultWB), 
    .pcPlus4OUT(pc_plus4WB),
    .instrDOUT(instrDWB)
);

// ==========================================================
//                       WB
// ==========================================================

writeback WriteBack(
    .result_src(result_srcWB),
    .we_reg(we_regWB), 
    .rMemData(rMemDataWB),
    .alu_result(alu_resultWB), 
    .pc_plus4(pc_plus4WB), 
    .pc_srcEx(redirectEX),
    .pc_plus4F(pc4F),
    .pc_target_EX(pc_targetEX),
    .instrD(instrDWB),
    .we_regOUT(we_regWB_fb), 
    .wdOUT(wdWB), // mem_wb
    .new_addr(newpc),
    .instrDOUT(instrDWB_fb),
    .instrWbOUT_hz(rdWB),
    .we_reg_wb_hz(we_reg_wb)
);

// ==========================================================
//                       WB/IF
// ==========================================================

// ya está incluido dentro de Issue

// ==========================================================
//                       HAZARD UNIT
// ==========================================================

hazard_unit HazardUnit(
    .rs1DE(rs1DE),
    .rs1EX(rs1EX),
    .rs2DE(rs2DE), 
    .rs2EX(rs2EX),
    .rdEX(rdEX),
    .rdMEM(rdMEM), 
    .rdWB(rdWB),
    .result_src_0(result_src_0 && !stall_mem),
    .pc_src_exOUT(redirectEX),
    .we_reg_mem(we_reg_mem), 
    .we_reg_wb(we_reg_wb),
    .stall_mem(stall_mem),
    .forwardA(forwardA),
    .forwardB(forwardB),
    .stallIF(stallIF),
    .stallD(stallD),
    .flushD(flushD),
    .flushE(flushE),
    .stallE(stallE),
    .stallM(stallM),
    .stallW(stallW)
);

endmodule
