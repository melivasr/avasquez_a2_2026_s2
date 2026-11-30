`timescale 1ns/1ps
module tb_craft21_train;
    parameter N = 2;
    parameter PRE = "m2_hist";
    localparam W2 = 128*784, W3 = W2+64*128, WT = W3+10*64;
    localparam BT = 202;

    logic clk = 0, reset = 1;
    wire [191:0] ciclos_fases;
    always #5 clk = ~clk;

    craft21_dl_top #(
        .L(32), .FW(20), .INIT_LANES(1), .NIMG(N),
        .IMG_FILE({PRE, "_img.hex"}), .LBL_FILE({PRE, "_lbl.hex"}),
        .LUT_FILE({PRE, "_lut.hex"})
    ) dut (
        .clk(clk), .reset(reset),
        .command_accepted(), .local_store(), .local_addr(), .local_wdata(),
        .ciclos_fases(ciclos_fases)
    );

    `define MOTOR dut.accelerator.u_avs.u_motor
    `define AVS dut.accelerator.u_avs
    `define RAM dut.cpu.Memory.Ram

    logic [23:0] w [0:WT-1], b [0:BT-1];
    logic [31:0] lf [0:BT-1];
    logic [23:0] ref_w [0:WT-1], ref_b [0:BT-1];
    logic [31:0] ref_lf [0:BT-1];
    logic [63:0] epoch [0:1], expected_hash [0:0], hash;
    logic snapshot = 0;

    function automatic integer rows(input integer layer);
        case (layer) 1: return 128; 2: return 64; default: return 10; endcase
    endfunction

    function automatic integer cols(input integer layer);
        case (layer) 1: return 784; 2: return 128; default: return 64; endcase
    endfunction

    function automatic integer wbase(input integer layer);
        case (layer) 1: return 0; 2: return W2; default: return W3; endcase
    endfunction

    function automatic integer bbase(input integer layer);
        case (layer) 1: return 0; 2: return 128; default: return 192; endcase
    endfunction

    // El banco solo observa las memorias que el top inicializa por sí mismo.
    for (genvar g = 0; g < 32; g++) begin : capture
        always @(snapshot) begin
            for (integer l = 1; l <= 3; l++) begin
                for (integer r = g; r < rows(l); r += 32) begin
                    b[bbase(l)+r] = `MOTOR.lanes[g].u_lane.bmem[bbase(l)/32+r/32];
                    lf[bbase(l)+r] = `MOTOR.lanes[g].u_lane.lfmem[bbase(l)/32+r/32];
                    for (integer c = 0; c < cols(l); c++)
                        w[wbase(l)+r*cols(l)+c] = `MOTOR.lanes[g].u_lane.wmem[
                            wbase(l)/32+(r/32)*cols(l)+c];
                end
            end
        end
    end

    function automatic [63:0] fnv(input [63:0] prior, input signed [23:0] value);
        logic [31:0] extended;
        logic [63:0] h;
        extended = {{8{value[23]}}, value};
        h = prior;
        for (integer i = 0; i < 4; i++)
            h = (h ^ {56'b0, extended[i*8+:8]}) * 64'd1099511628211;
        return h;
    endfunction

    task automatic compare_state(input string suffix);
        string prefix;
        integer wi, bi;
        for (integer l = 1; l <= 3; l++) begin
            prefix = $sformatf("%s_W%0d_%s.hex", PRE, l, suffix);
            $readmemh(prefix, ref_w, wbase(l), wbase(l)+rows(l)*cols(l)-1);
            prefix = $sformatf("%s_b%0d_%s.hex", PRE, l, suffix);
            $readmemh(prefix, ref_b, bbase(l), bbase(l)+rows(l)-1);
            prefix = $sformatf("%s_lf%0d_%s.hex", PRE, l, suffix);
            $readmemh(prefix, ref_lf, bbase(l), bbase(l)+rows(l)-1);
        end
        snapshot = !snapshot;
        #1;
        // Constante histórica de checksum.h, igual al banco original.
        hash = 64'd1469598103934665603;
        for (integer l = 1; l <= 3; l++) begin
            for (integer r = 0; r < rows(l); r++) begin
                for (integer c = 0; c < cols(l); c++) begin
                    wi = wbase(l)+r*cols(l)+c;
                    if ((^ref_w[wi] === 1'bx) || w[wi] !== ref_w[wi])
                        $fatal(1, "%s W capa=%0d fila=%0d col=%0d RTL=%h ref=%h",
                               suffix, l, r, c, w[wi], ref_w[wi]);
                    hash = fnv(hash, w[wi]);
                end
                bi = bbase(l)+r;
                if ((^{ref_b[bi], ref_lf[bi]} === 1'bx) ||
                    b[bi] !== ref_b[bi] || lf[bi] !== ref_lf[bi])
                    $fatal(1, "%s b/LFSR capa=%0d fila=%0d RTL=%h/%h ref=%h/%h",
                           suffix, l, r, b[bi], lf[bi], ref_b[bi], ref_lf[bi]);
            end
            for (integer r = 0; r < rows(l); r++) hash = fnv(hash, b[bbase(l)+r]);
            $display("%s capa=%0d extremos de W y filas 0..%0d verificados; salto 31->32=%0d",
                     suffix, l, rows(l)-1, rows(l)>32);
        end
        $display("%s: W=%0d b=%0d LFSR=%0d coinciden", suffix, WT, BT, BT);
    endtask

    function automatic [31:0] command(input integer i);
        case (i)
            0: return 32'h0e00000b;
            1: return 32'h0c00000b;
        endcase
        case ((i-2)%10)
            0: return 32'h0200000b;
            1: return 32'h0400100b;
            2: return 32'h0400200b;
            3: return 32'h0400300b;
            4: return 32'h0600000b;
            5: return 32'h0800300b;
            6: return 32'h0800200b;
            7: return 32'h0a00300b;
            8: return 32'h0a00200b;
            default: return 32'h0a00100b;
        endcase
    endfunction

    function automatic [31:0] ram_word(input integer address);
        return `RAM.mem[address >> 2];
    endfunction

    integer cycles = 0, sent = 0, completed = 0, args_written = 0, metrics = 0;
    integer motor_cycles, finished_cycle = 0;
    always @(posedge clk) begin
        if (!reset) begin
            if ((dut.cpu.we_memMEM || dut.cpu.result_srcMEM == 2'b01) &&
                dut.cpu.alu_resultMEM[1:0] !== 2'b00)
                $fatal(1, "El programa de entrenamiento accedió a una dirección desalineada: %h",
                       dut.cpu.alu_resultMEM);
            cycles++;
            if (dut.cpu.we_memMEM && dut.cpu.alu_resultMEM == 32'h14c &&
                dut.cpu.rd2MEM == 32'd1) finished_cycle = cycles;
            if (!dut.waitrequest && dut.write) begin
                case (dut.address)
                    2: begin
                        if (args_written > N || sent != (args_written == 0 ? 0 : 2+10*(args_written-1)) ||
                            dut.writedata !== (args_written == 0 ? 1 : args_written-1))
                            $fatal(1, "ARG incorrecto");
                        args_written++;
                    end
                    1: begin
                        if (sent >= 2+10*N || sent != completed || dut.writedata !== command(sent))
                            $fatal(1, "CMD inesperado o prematuro: #%0d %h", sent, dut.writedata);
                        if ((sent == 0 && `AVS.arg_reg !== 16'd1) ||
                            (sent >= 2 && (sent-2)%10 == 0 &&
                             `AVS.arg_reg !== 16'((sent-2)/10)))
                            $fatal(1, "CMD aceptado con ARG incorrecto");
                        $display("CPU ciclo=%0d SW CMD #%0d=%h ARG=%h", cycles, sent,
                                 dut.writedata, `AVS.arg_reg);
                        sent++;
                    end
                    default: $fatal(1, "Escritura inesperada en Avalon");
                endcase
            end
            if (!dut.waitrequest && dut.read) begin
                if (dut.address == 3) begin
                    if (sent == completed || `AVS.err !== 1'b0)
                        $fatal(1, "STATUS inesperado, CMD=%h", command(sent-1));
                    if ({`AVS.done_eff, `AVS.busy_eff} === 2'b10)
                        completed++;
                end else begin
                    if (completed != 2+10*N || metrics >= 3 ||
                        dut.address !== 5'(10+metrics))
                        $fatal(1, "Lectura de métrica incorrecta");
                    metrics++;
                end
            end
        end
    end

    initial begin
        $readmemh({PRE, "_epocas.hex"}, epoch);
        $readmemh({PRE, "_hash.hex"}, expected_hash);
        #1;
        compare_state("pre");
        repeat (3) @(negedge clk);
        #1 reset = 0;
        do @(negedge clk); while (ram_word('h14c) !== 32'd1 && dut.cpu.Issue.pc_en !== 1'b0);
        if (ram_word('h14c) !== 32'd1) repeat (6) @(negedge clk);
        if (ram_word('h128) !== 0)
            $fatal(1, "CPU error=%0d época=%0d imagen=%0d cmd=%h status=%h",
                   ram_word('h128), ram_word('h130), ram_word('h134),
                   ram_word('h120), ram_word('h124));
        if (ram_word('h14c) !== 32'd1 || finished_cycle == 0 || sent != 2+10*N || completed != sent || metrics != 3 || args_written != N+1 ||
            {ram_word('h144), ram_word('h140)} !== epoch[0] ||
            {32'b0, ram_word('h148)} !== epoch[1])
            $fatal(1, "Secuencia o métricas incorrectas");
        if (N == 2 && (expected_hash[0] !== 64'hf052da51f1c726b8 ||
                       epoch[0] !== 64'd22835811701 || epoch[1] !== 64'd0))
            $fatal(1, "Referencia m2_hist incorrecta");
        motor_cycles = `MOTOR.cyc_ldx+`MOTOR.cyc_fwd+`MOTOR.cyc_del+
                       `MOTOR.cyc_bwd+`MOTOR.cyc_upd;
        if (motor_cycles != 8351*N) $fatal(1, "ciclos motor=%0d", motor_cycles);
        if (ciclos_fases !== {`MOTOR.cyc_upd, `MOTOR.cyc_bwd, `MOTOR.cyc_del,
                              `MOTOR.cyc_fwd, `MOTOR.cyc_ldx, `AVS.cyc_busy})
            $fatal(1, "Perfil de ciclos incorrecto: %h", ciclos_fases);
        $display("PASS perfil: ocupado=%0d LOADX=%0d forward=%0d delta=%0d backward=%0d update=%0d",
                 ciclos_fases[31:0], ciclos_fases[63:32], ciclos_fases[95:64],
                 ciclos_fases[127:96], ciclos_fases[159:128], ciclos_fases[191:160]);
        compare_state("final");
        if (hash !== expected_hash[0]) $fatal(1, "hash RTL=%h ref=%h", hash, expected_hash[0]);
        $display("PASS TRAIN N=%0d e2=%0d hits=%0d FNV=%h motor=%0d (%0d/imagen) CPU=%0d ciclos",
                 N, epoch[0], epoch[1], hash, motor_cycles, motor_cycles/N, finished_cycle);
        $finish;
    end

    initial begin
        #(100000 + 150000*N);
        $fatal(1, "Timeout global");
    end
endmodule
