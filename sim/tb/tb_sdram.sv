// SDRAM controller CORE/rtl/x16_sdram.sv on the chip model sim/models/sdram_chip.sv.  GNU GPL v3 or later.
//
// A master behaves as the P65C816 on the bus: address, chip select and write data change after clk's edge and stay while `ready` is
// low; at an edge with `ready` high it takes the read byte and goes on.  Every read is compared with a reference memory.
// The stages below differ in the mix of accesses, pauses, addresses, loader traffic, and the delay of pins and board.
//
// Checks: read data; the chip's rules (the model stops the run); every read takes exactly one stall cycle; a write takes none, but one
// where a refresh was forced, which only a long row of writes can cause; two refreshes at most 10 us apart, and 128 in any
// 1 ms (the same density as 8192 in 64 ms); every loader byte is acknowledged in time; X16 resets, which end an access at any
// clk edge, change nothing else; at the end the chip's whole 8 MB against the reference.
//
// Also: the moments in the CPU cycle at which the chip takes a command and rd_data changes.
//
//   +SEED=n   other random numbers
//   +LONG     8 times more accesses
//
// sim-deps: sim/models/sdram_chip.sv CORE/rtl/x16_sdram.sv
`timescale 1ns/1ps
module tb_sdram;
    // Both clocks from one place, edges at the same moment.  clk starts later, on an edge of mem_clk that is not the 10th:
    // the controller must find the phase by itself.
    reg clk = 0, mem_clk = 0;
    integer slot = -23;
    always begin
        mem_clk <= 1;
        if (slot >= 0) clk <= (slot % 10) < 5;
        slot = slot + 1;
        #6.25 mem_clk <= 0;
        #6.25;
    end

    reg         rst = 1, cs = 0, we = 0, ld_req = 0;
    reg  [22:0] addr = 0, ld_addr = 0;
    reg   [7:0] wr_data = 0, ld_data = 0;
    wire  [7:0] rd_data;
    wire        ready, ld_ack, init_done;
    wire        sd_clk, sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n;
    wire  [1:0] sd_ba, sd_dqm;
    wire [12:0] sd_a;
    wire [15:0] sd_dq_o, sd_dq_oe_n, chip_q;
    reg  [15:0] sd_dq_i = 0;
    wire  [1:0] chip_oe;

    reg power = 0;              // no clock edge at time 0
    initial begin #1000 @(posedge mem_clk) #1 power = 1; end

    x16_sdram #(.USE_ODDR(0)) dut (.*);

    sdram_chip chip (.clk(sd_clk & power), .cke(sd_cke), .cs_n(sd_cs_n), .ras_n(sd_ras_n), .cas_n(sd_cas_n), .we_n(sd_we_n),
                     .ba(sd_ba), .a(sd_a), .dqm(sd_dqm), .dq_i(sd_dq_o), .dq_oe_i(~sd_dq_oe_n[0]), .dq_o(chip_q), .dq_oe_o(chip_oe));

    // Clock out + board + data in, all put into the way back.  A byte not driven is wrong: other bits than the model's
    // own wrong data, which is the right data inverted.
    real board = 3.0;
    wire [15:0] bus = {chip_oe[1] ? chip_q[15:8] : chip_q[15:8] ^ 8'h55, chip_oe[0] ? chip_q[7:0] : chip_q[7:0] ^ 8'h55};
    always @(bus) sd_dq_i <= #(board) bus;

    // ---------------- Reference ----------------
    reg [7:0] ref_mem [0:(1 << 23) - 1];

    integer errors = 0;
    task fail(input string what);
        begin
            errors = errors + 1;
            $display("ERROR %0t ps: %s", $realtime, what);
            if (errors >= 20) $fatal(1, "tb_sdram: too many errors");
        end
    endtask

    // Own generators, so that both simulators run the same accesses
    reg [31:0] rnd_c = 32'h1234567, rnd_l = 32'h89ABCDE;
    function automatic [31:0] step(input [31:0] x);
        step = x ^ (x << 13); step = step ^ (step >> 17); step = step ^ (step << 5);
    endfunction

    // ---------------- Settings of a stage ----------------
    integer p_write = 50;       // per cent of the accesses
    integer p_pause = 0;        // per cent of the accesses with a pause of 1 to 6 cycles behind
    integer p_reset = 0;        // per mille of the cycles that begin an X16 reset
    integer max_row = 1000000;  // writes without anything between: the CPU's longest row is 4 (interrupt)
    integer few = 0;            // 1: 16 addresses only, so that reads follow writes to the same byte
    integer p_load = 0;         // per cent of the free cycles in which the loader asks
    reg     half = 0;           // the CPU's half of the memory; the loader has the other one
    reg     cpu_on = 0;
    reg     started = 0;        // the master and the loader are quiet before

    integer n_read = 0, n_write = 0, n_wstall = 0, n_cut_r = 0, n_cut_rq = 0, n_cut_w = 0, n_load = 0, n_reset = 0;
    integer stalls = 0, gap = 0, row = 0, load_wait = 0, worst_load = 0, accesses = 0;

    task next_access;
        reg w;
        begin
            rnd_c = step(rnd_c);
            w = (rnd_c[15:0] % 100) < p_write;
            if (row >= max_row) w = 0;
            row = w ? row + 1 : 0;
            cs <= 1; we <= w;
            rnd_c = step(rnd_c);
            addr <= few ? {half, 18'h2A5F3, rnd_c[11:8]} : {half, rnd_c[29:8]};
            rnd_c = step(rnd_c);
            wr_data <= rnd_c[15:8];
            stalls = 0;
        end
    endtask

    task no_access;             // the bus shows other addresses, not selected
        begin
            rnd_c = step(rnd_c);
            cs <= 0; we <= rnd_c[3]; addr <= rnd_c[30:8]; wr_data <= rnd_c[11:4];
            stalls = 0;
        end
    endtask

    always @(posedge clk) if (started) begin : master
        reg cut;
        rnd_c = step(rnd_c);
        cut = (rnd_c[19:4] % 1000) < p_reset;
        if (cs && ready) begin                          // the edge that ends the access, with or without a reset
            accesses = accesses + 1;
            if (we) begin
                ref_mem[addr] = wr_data;
                n_write = n_write + 1;
                if (stalls > 1) fail($sformatf("write with %0d stalls", stalls));
                n_wstall = n_wstall + stalls;
            end else begin
                n_read = n_read + 1;
                if (stalls != 1) fail($sformatf("read with %0d stalls", stalls));
                if (rd_data !== ref_mem[addr]) fail($sformatf("read %06h: %02h, expected %02h", addr, rd_data, ref_mem[addr]));
            end
        end
        if (cut) begin
            // Reset: the CPU's registers change at this edge.  A read may have been asked for and never be collected;
            // a write may have been taken at this very edge.
            n_reset = n_reset + 1;
            if (cs && !ready && !we) n_cut_rq = n_cut_rq + 1;
            if (cs && ready && !we)  n_cut_r = n_cut_r + 1;
            if (cs && we)            n_cut_w = n_cut_w + 1;
            // The X16's reset lasts at least 17 cycles; 1 is enough for the controller (0 is not, see its header).
            gap = rnd_c[23:20];
            row = 0;
            no_access;
        end else if (cs && !ready) begin
            stalls = stalls + 1;
            if (stalls > 5) begin fail("stalled for ever"); no_access; end
        end else if (gap > 0) begin
            gap = gap - 1;
            no_access;
        end else if (!cpu_on) no_access;
        else begin
            next_access;
            if ((rnd_c[7:0] % 100) < p_pause) gap = 1 + rnd_c[26:24] % 6;
        end
    end

    // ---------------- Loader ----------------
    task load_next;
        begin
            rnd_l = step(rnd_l);
            ld_req <= (rnd_l[15:0] % 100) < p_load;
            rnd_l = step(rnd_l);
            ld_addr <= {~half, rnd_l[29:8]};
            rnd_l = step(rnd_l);
            ld_data <= rnd_l[15:8];
            load_wait = 0;
        end
    endtask
    always @(posedge clk) if (started) begin
        if (ld_ack && !ld_req) fail("ld_ack without a request");
        if (ld_req && ld_ack) begin
            ref_mem[ld_addr] = ld_data;
            n_load = n_load + 1;
            load_next;
        end else if (ld_req) begin
            load_wait = load_wait + 1;
            if (load_wait > worst_load) worst_load = load_wait;
        end else load_next;
    end

    // ---------------- The chip as seen from outside ----------------
    integer last_refresh = 0;
    realtime t_refresh = 0, worst_refresh = 0;
    always @(posedge mem_clk) if (chip.n_refresh != last_refresh) begin
        if (init_done && last_refresh > 8 && $realtime - t_refresh > worst_refresh) worst_refresh = $realtime - t_refresh;
        last_refresh = chip.n_refresh;
        t_refresh = $realtime;
    end
    // Moments in the CPU cycle.  The timing constraints rely on them, and a shifted schedule could still give right data.
    realtime t_clk = 0;
    always @(posedge clk) t_clk = $realtime;
    always @(posedge sd_clk) if (init_done && !sd_cs_n && !(sd_ras_n && !sd_cas_n) && !(!sd_ras_n && sd_cas_n && !sd_we_n))
        if ($realtime - t_clk != 18.75) fail($sformatf("ACTIVE or REFRESH at the chip %0.2f ns after clk's edge, not 18.75", $realtime - t_clk));
    always @(rd_data) if (started && $realtime - t_clk != 75.0)
        fail($sformatf("rd_data changes %0.2f ns after clk's edge, not 75", $realtime - t_clk));
    // All 16 enables together, or one of the top file's buffers would do something else than the others
    always @(sd_dq_oe_n) if (sd_dq_oe_n != 16'h0000 && sd_dq_oe_n != 16'hFFFF) fail("output enables differ");

    // ---------------- Stages ----------------
    integer scale = 1;
    task stage(input string name, input integer n, input integer w, input integer pause, input integer longest, input integer load,
               input integer resets, input real delay);
        integer r0, w0, s0, l0, f0, x0, target;
        begin
            r0 = n_read; w0 = n_write; s0 = n_wstall; l0 = n_load; f0 = chip.n_refresh; x0 = n_reset;
            p_write = w; p_pause = pause; max_row = longest; p_load = load; p_reset = resets; board = delay;
            worst_load = 0;
            target = accesses + n * scale;
            cpu_on = 1;
            wait (accesses >= target);
            cpu_on = 0; p_load = 0; p_reset = 0;
            repeat (40) @(posedge clk);                 // the loader's last byte, a reset's pause
            if (cs || ld_req) fail("an access is still waiting");
            $display("  %-34s %6d reads, %6d writes (%0d waited), %6d loader bytes (longest wait %0d), %4d refreshes, %4d resets, delay %0.1f ns",
                     name, n_read - r0, n_write - w0, n_wstall - s0, n_load - l0, worst_load, chip.n_refresh - f0, n_reset - x0, delay);
            // A forced refresh belongs to a long row of writes and to nothing else
            if (longest <= 4 && n_wstall != s0) fail("a write waited, though no long row of writes");
            if (w == 100 && pause == 0 && resets == 0) begin
                if (n_wstall == s0) fail("no forced refresh in a row of writes");
                if (n_wstall - s0 > chip.n_refresh - f0) fail("more waiting writes than refreshes");
            end
            if (n_load == l0 && load > 0) fail("the loader got nothing");
            if (pause > 0 && worst_load > 60) fail("the loader waited too long");
            half = ~half;                               // the CPU reads what the loader wrote, and the other way round
        end
    endtask

    // Address map: row, bank, column, byte.  Via `word`: xsim 2022.2 gives X for chip.mem[...][15:8] in the upper half
    function automatic [7:0] in_chip(input integer n);
        reg [15:0] word;
        begin word = chip.mem[n >> 1]; in_chip = n[0] ? word[15:8] : word[7:0]; end
    endfunction

    integer i, bad;
    initial begin
        if ($value$plusargs("SEED=%d", i)) begin rnd_c = rnd_c + i * 32'h9E3779B1; rnd_l = rnd_l ^ (i * 32'h7F4A7C15); end
        if ($test$plusargs("LONG")) scale = 8;
        #1;
        chip.t_ref = 1.0e6; chip.ref_n = 128; chip.t_ref_gap = 10000.0;
        for (i = 0; i < (1 << 23); i = i + 1) ref_mem[i] = in_chip(i);

        // Start sequence: an access and a loader byte that come too early wait
        #3000 @(posedge clk) rst <= 0;
        repeat (20) @(posedge clk);
        if (init_done) fail("init_done too early");
        #50000;
        force cs = 1; force we = 1; force ld_req = 1;
        #1 if (ready) fail("write taken during the start sequence");
        force we = 0;
        #1 if (ready) fail("read taken during the start sequence");
        repeat (20) begin @(posedge clk); #1 if (ready || ld_ack) fail("access answered during the start sequence"); end
        release cs; release we; release ld_req;
        cs = 0; we = 0; ld_req = 0; started = 1;
        wait (init_done);
        $display("  start sequence done after %0.1f us, %0d refreshes", $realtime / 1000.0, chip.n_refresh);
        repeat (3) @(posedge clk);
        if (!chip.ready) fail("the chip's start sequence is not complete");

        //     name                                    n    w  pause row  load reset  delay
        stage("random, back to back",              20000,  50,   0,  4,    0,   0,   3.0);
        stage("random with pauses",                20000,  40,  50,  4,    0,   0,   3.0);
        stage("reads without a gap",                5000,   0,   0,  4,    0,   0,   3.0);
        stage("writes without a gap",              10000, 100,   0,  1000000, 0, 0,  3.0);
        stage("reads without a gap, loader",       10000,   0,   0,  4,  100,   0,   3.0);
        stage("random with pauses, loader",        20000,  40,  50,  4,   60,   0,   3.0);
        stage("mostly writes, loader",             20000,  85,   5,  1000000, 100, 0, 3.0);
        few = 1;
        stage("16 addresses",                      20000,  50,  20,  4,   50,   0,   3.0);
        few = 0;
        stage("X16 resets, loader",                20000,  50,  20,  4,   50,  50,   3.0);
        stage("X16 resets, back to back",          20000,  50,   0,  4,    0,  50,   3.0);
        stage("shortest delay of pins and board",   5000,  50,  10,  4,   50,   0,   0.0);
        stage("longest delay of pins and board",    5000,  50,  10,  4,   50,   0,   6.4);
        p_load = 0;
        #100000;                                        // nothing but refreshes

        bad = 0;
        for (i = 0; i < (1 << 23); i = i + 1)
            if (ref_mem[i] !== in_chip(i)) bad = bad + 1;
        if (bad != 0) fail($sformatf("%0d of 8388608 bytes in the chip are wrong", bad));

        if (n_cut_r == 0 || n_cut_rq == 0 || n_cut_w == 0) fail("no reset in one of the three moments");
        $display("  resets: %0d at a read's request, %0d at its end, %0d at a write", n_cut_rq, n_cut_r, n_cut_w);
        $display("  longest time between two refreshes: %0.0f ns", worst_refresh);
        $display("  chip: %0d ACTIVE, %0d READ, %0d WRITE, %0d REFRESH", chip.n_act, chip.n_read, chip.n_write, chip.n_refresh);
        if (chip.n_write != n_write + n_load) fail("number of WRITE commands");
        if (chip.n_read != n_read + n_cut_rq) fail("number of READ commands");
        if (errors != 0) $fatal(1, "tb_sdram: FAILED, %0d errors", errors);
        $display("tb_sdram: PASSED, %0.1f ms simulated", $realtime / 1.0e6);
        $finish;
    end

    initial begin #(600.0e6); $fatal(1, "tb_sdram: not finished"); end
endmodule
