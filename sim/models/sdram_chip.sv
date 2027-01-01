// SDRAM chip of the MEGA65 R4 to R6, simulation only: ISSI IS42S16320F-6, 32M x 16. Never add this file to the Vivado project.
// Values: ISSI's datasheet. GNU GPL v3 or later.
//
// Behaviour: commands taken at clk's rising edge. Mode register: burst length 1 only, CAS latency (CL) 2 or 3.
//   Data bus split into the host's side (dq_i, dq_oe_i) and the chip's (dq_o, dq_oe_o, one enable per byte): no `inout`, so that
//   both drivers are visible in Verilator too. Without a chip driving, dq_o is wrong on purpose, not Z.
//   Read data: right from tAC after edge CL-1 until tOH after edge CL (counted from READ), inverted before and after.
//   A byte masked by dqm is not driven, and wrong.
//   Contents at the start: pseudo-random, the same in every run and simulator. power_on() keeps them.
// Size: rows 0 to 2**ROW_BITS-1 of every bank, 8 MB by default. Word address in `mem`: {row, bank, column}.
//
// Violations: $fatal, or with `strict` = 0 counted in `violations`, the first one's number in `first`. Stricter than the datasheet:
//   - control pins need setup and hold time at every edge, also without a command;
//   - READ followed by WRITE does not stop the read's output: driving the bus too early is a violation;
//   - auto precharge that would start before tRAS is over (the datasheet does not say that the chip waits);
//   - two refreshes at most `t_ref_gap` apart, so that a short run notices a missing refresh; the datasheet knows only 8192 in 64 ms.
// Not modelled, $fatal: clock enable low after the start, self refresh, burst stop, burst lengths over 1.
`timescale 1ns/1ps
module sdram_chip #(parameter ROW_BITS = 10) (
    input  wire        clk,
    input  wire        cke,
    input  wire        cs_n, ras_n, cas_n, we_n,
    input  wire  [1:0] ba,
    input  wire [12:0] a,
    input  wire  [1:0] dqm,
    input  wire [15:0] dq_i,
    input  wire        dq_oe_i,
    output reg  [15:0] dq_o,
    output reg   [1:0] dq_oe_o
);
    // ---------------- Settings: change them from the testbench, then call power_on ----------------
    reg     strict    = 1;
    real    t_init    = 100000.0;                       // ns of clock before the first command; shorten it for long runs
    real    t_ref     = 64.0e6;                         // ns in which ref_n refreshes are needed
    integer ref_n     = 8192;                           // at most 8192
    real    t_ref_gap = 70312.5;                        // ns between two refreshes: 9 x 7.8125 us

    // ---------------- Datasheet, grade -6, ns ----------------
    localparam real tCK2 = 10.0, tCK3 = 6.0, tCH = 2.5, tCL = 2.5, tAC2 = 6.0, tAC3 = 5.4, tOH = 2.5, tHZ2 = 6.0, tHZ3 = 5.4;
    localparam real tS = 1.5, tH = 0.8;                 // all inputs
    localparam real tRC = 60.0, tRAS = 42.0, tRAS_MAX = 100000.0, tRP = 18.0, tRCD = 18.0, tRRD = 12.0, tDPL = 12.0,
                    tDAL = 30.0, tMRD = 12.0;
    localparam real EPS = 0.001;                        // rounding of the simulator's time

    // ---------------- Violations ----------------
    localparam V_RCD = 1, V_RP = 2, V_RC = 3, V_RAS = 4, V_RASMAX = 5, V_RRD = 6, V_DPL = 7, V_DAL = 8, V_MRD = 9,
               V_SETUP = 10, V_HOLD = 11, V_DSETUP = 12, V_DHOLD = 13, V_CLOCK = 14, V_CLOSED = 15, V_OPEN = 16, V_IDLE = 17,
               V_REFWIN = 18, V_REFGAP = 19, V_INIT = 20, V_BUS = 21, V_NODATA = 22, V_MODE = 23, V_RANGE = 24, V_UNSUP = 25;
    integer violations = 0, first = 0;

    // ---------------- For the testbench to read ----------------
    integer n_act = 0, n_read = 0, n_write = 0, n_refresh = 0;
    reg     ready = 0;                                  // start sequence done

    // ---------------- State ----------------
    reg  [15:0] mem [0:(1 << (ROW_BITS + 12)) - 1];
    reg         is_open [0:3];
    reg  [12:0] row     [0:3];
    realtime    t_act [0:3], t_pre [0:3], t_wr [0:3], t_dal [0:3];    // t_pre: when the precharge starts, may be in the future
    realtime    t_any_act, t_refresh, t_mrs, t_start;
    realtime    ref_time [0:8191];
    integer     ref_pos, init_refs;
    reg         started, init_pall, init_mrs;
    integer     cl;

    realtime    last_rise = -1.0e9, last_fall = -1.0e9, last_ctl = -1.0e9, last_dq = -1.0e9, period = 0;
    reg         wrote = 0;                              // the last edge took a WRITE

    reg         rd1, rd2;                               // reads on their way, 1 and 2 edges old
    reg  [15:0] rd1_data, rd2_data;
    reg   [1:0] dqm_q, drive;                           // dqm at the last edge; bytes driven since the last edge
    reg         valid;                                  // data of a read on the bus since the last edge
    reg  [15:0] bus;

    task violation(input integer code, input string what);
        begin
            violations = violations + 1;
            if (first == 0) first = code;
            if (strict) $fatal(1, "sdram_chip, %0t ps: violation %0d: %s", $realtime, code, what);
        end
    endtask

    // Too short a time since `since`?
    function automatic bit early(input realtime since, input real need);
        early = $realtime - since < need - EPS;
    endfunction

    // Forgets everything but the contents and the settings
    task power_on;
        integer i;
        begin
            for (i = 0; i < 4; i = i + 1) begin
                is_open[i] = 0; row[i] = 0;
                t_act[i] = -1.0e9; t_pre[i] = -1.0e9; t_wr[i] = -1.0e9; t_dal[i] = -1.0e9;
            end
            t_any_act = -1.0e9; t_refresh = -1.0e9; t_mrs = -1.0e9; t_start = -1.0;
            started = 0; init_pall = 0; init_mrs = 0; init_refs = 0; ready = 0; ref_pos = 0;
            cl = 3; rd1 = 0; rd2 = 0; valid = 0; drive = 0; dqm_q = 2'b11; wrote = 0;
            violations = 0; first = 0;
            dq_oe_o <= 2'b00;
        end
    endtask

    initial begin : fill
        integer i;
        reg [31:0] x;
        x = 32'h2545F491;
        for (i = 0; i < (1 << (ROW_BITS + 12)); i = i + 1) begin
            x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5);
            mem[i] = x[23:8];
        end
        dq_o = 16'hDEAD; bus = 16'h2152;
        power_on;
    end

    // ---------------- Commands ----------------
    task need_idle(input string who);                   // all banks precharged, for REFRESH and LOAD MODE
        integer i;
        begin
            for (i = 0; i < 4; i = i + 1) begin
                if (is_open[i])                   violation(V_IDLE, $sformatf("%s with bank %0d open", who, i));
                else if (early(t_dal[i], tDAL))   violation(V_DAL, $sformatf("%s after a write with auto precharge", who));
                else if (early(t_pre[i], tRP))    violation(V_RP, $sformatf("%s after precharge of bank %0d", who, i));
                else if (early(t_act[i], tRC))    violation(V_RC, $sformatf("%s after ACTIVE of bank %0d", who, i));
            end
        end
    endtask

    task precharge(input integer b);
        begin
            if (is_open[b]) begin
                if (early(t_act[b], tRAS))                     violation(V_RAS, $sformatf("bank %0d precharged too early after ACTIVE", b));
                if (early(t_wr[b], tDPL))                      violation(V_DPL, $sformatf("bank %0d precharged too early after WRITE", b));
                if ($realtime - t_act[b] > tRAS_MAX + EPS)     violation(V_RASMAX, $sformatf("bank %0d open for too long", b));
            end else if ($realtime < t_pre[b] - EPS)           violation(V_IDLE, $sformatf("PRECHARGE during auto precharge of bank %0d", b));
            is_open[b] = 0;
            t_pre[b] = $realtime;
        end
    endtask

    task access(input reg write);
        reg [ROW_BITS+11:0] n;
        begin
            if (!is_open[ba]) violation(V_CLOSED, $sformatf("%s, bank %0d has no open row", write ? "WRITE" : "READ", ba));
            else begin
                if (early(t_act[ba], tRCD))                    violation(V_RCD, $sformatf("bank %0d", ba));
                if ($realtime - t_act[ba] > tRAS_MAX + EPS)    violation(V_RASMAX, $sformatf("bank %0d open for too long", ba));
                n = {row[ba][ROW_BITS-1:0], ba, a[9:0]};
                if (write) begin
                    if (!dq_oe_i)             violation(V_NODATA, "WRITE while the host does not drive the data bus");
                    if (early(last_dq, tS))   violation(V_DSETUP, "data");
                    if (!dqm[0]) mem[n][7:0]  = dq_i[7:0];
                    if (!dqm[1]) mem[n][15:8] = dq_i[15:8];
                    n_write = n_write + 1;
                    wrote = 1;
                    t_wr[ba] = $realtime;
                end else begin
                    rd1 = 1; rd1_data = mem[n];
                    n_read = n_read + 1;
                end
                if (a[10]) begin                        // auto precharge; burst length 1: one clock after READ, tDPL after WRITE
                    is_open[ba] = 0;
                    t_pre[ba] = $realtime + ((write && tDPL > period) ? tDPL : period);
                    if (write) t_dal[ba] = $realtime;
                    if (t_pre[ba] - t_act[ba] < tRAS - EPS)
                        violation(V_RAS, $sformatf("auto precharge of bank %0d starts too early after ACTIVE", ba));
                end
            end
        end
    endtask

    task command;
        integer i;
        begin
            if (!started) begin
                started = 1;
                if (t_start < 0 || early(t_start, t_init)) violation(V_INIT, "first command too early after power-on");
            end
            if (early(t_refresh, tRC))  violation(V_RC, "command too early after REFRESH");
            if (early(t_mrs, tMRD))     violation(V_MRD, "command too early after LOAD MODE");
            if (!init_pall && !({ras_n, cas_n, we_n} == 3'b010 && a[10]))
                violation(V_INIT, "the first command must be PRECHARGE of all banks");
            case ({ras_n, cas_n, we_n})
                3'b011: begin                                                                       // ACTIVE
                    if (!ready)                   violation(V_INIT, "ACTIVE before the start sequence is complete");
                    if (is_open[ba])              violation(V_OPEN, $sformatf("ACTIVE, bank %0d has a row open", ba));
                    else if (early(t_dal[ba], tDAL)) violation(V_DAL, "ACTIVE after a write with auto precharge");
                    else if (early(t_pre[ba], tRP))  violation(V_RP, $sformatf("ACTIVE after precharge of bank %0d", ba));
                    if (early(t_act[ba], tRC))    violation(V_RC, $sformatf("two ACTIVE of bank %0d", ba));
                    if (early(t_any_act, tRRD))   violation(V_RRD, "ACTIVE of two banks");
                    if ((a >> ROW_BITS) != 0)     violation(V_RANGE, $sformatf("row %0d is outside the size held", a));
                    is_open[ba] = 1; row[ba] = a;
                    t_act[ba] = $realtime; t_any_act = $realtime;
                    n_act = n_act + 1;
                end
                3'b101: access(0);
                3'b100: access(1);
                3'b010: begin                                                                       // PRECHARGE
                    if (a[10]) begin
                        for (i = 0; i < 4; i = i + 1) precharge(i);
                        init_pall = 1;
                    end else precharge(ba);
                end
                3'b001: begin                                                                       // AUTO REFRESH
                    need_idle("REFRESH");
                    t_refresh = $realtime;
                    n_refresh = n_refresh + 1;
                    if (ready) begin
                        ref_time[ref_pos] = $realtime;
                        ref_pos = (ref_pos + 1) % ref_n;
                    end else init_refs = init_refs + 1;
                end
                3'b000: begin                                                                       // LOAD MODE REGISTER
                    need_idle("LOAD MODE");
                    if (ba != 0 || a[12:10] != 0 || a[8:7] != 0 || a[2:0] != 0 || (a[6:4] != 2 && a[6:4] != 3))
                        violation(V_MODE, $sformatf("mode %04h: reserved, or not modelled", {1'b0, ba, a}));
                    cl = (a[6:4] == 2) ? 2 : 3;
                    t_mrs = $realtime;
                    init_mrs = 1;
                end
                default: violation(V_UNSUP, "burst stop is not modelled");
            endcase
            if (!ready && init_pall && init_mrs && init_refs >= 2) begin
                ready = 1;
                for (i = 0; i < ref_n; i = i + 1) ref_time[i] = $realtime;
            end
        end
    endtask

    // ---------------- Clock ----------------
    always @(posedge clk) begin : rise
        reg        launch;
        reg [15:0] data;
        period = $realtime - last_rise;
        if (period < ((ready && cl == 2) ? tCK2 : tCK3) - EPS || early(last_fall, tCL)) violation(V_CLOCK, "clock too fast");
        if (early(last_ctl, tS)) violation(V_SETUP, "control or address pins");
        last_rise = $realtime;
        wrote = 0;

        // Power-on: the time counts while the clock runs with cke and dqm high
        if (!started && (!cke || dqm != 2'b11 || t_start < 0 || period > 1000.0)) t_start = $realtime;
        if (started && !cke) violation(V_UNSUP, "clock enable low is not modelled");

        // Read data: the read of CL-1 edges ago starts to appear now
        launch = (cl == 2) ? rd1 : rd2;
        data   = (cl == 2) ? rd1_data : rd2_data;
        if (valid) dq_o <= #(tOH) ~bus;
        if (launch) begin
            if (!valid) dq_o <= ~data;
            dq_oe_o <= drive | ~dqm_q;                  // tLZ = 0; a byte driven before is let go at tHZ
            if ((drive & dqm_q) != 0) dq_oe_o <= #(cl == 2 ? tHZ2 : tHZ3) ~dqm_q;
            dq_o <= #(cl == 2 ? tAC2 : tAC3) {dqm_q[1] ? ~data[15:8] : data[15:8], dqm_q[0] ? ~data[7:0] : data[7:0]};
            drive = ~dqm_q;
            bus = data;
        end else if (valid) begin
            dq_oe_o <= #(cl == 2 ? tHZ2 : tHZ3) 2'b00;
            drive = 0;
        end
        valid = launch;
        rd2 = rd1; rd2_data = rd1_data; rd1 = 0;
        dqm_q = dqm;

        if (!cs_n && !(ras_n && cas_n && we_n)) command;

        if (ready) begin
            if ($realtime - ref_time[ref_pos] > t_ref + EPS)
                violation(V_REFWIN, $sformatf("fewer than %0d refreshes in %0.0f ns", ref_n, t_ref));
            if ($realtime - t_refresh > t_ref_gap + EPS) begin
                violation(V_REFGAP, "no refresh for too long");
                t_refresh = $realtime;                  // not again at every edge
            end
        end
    end

    always @(negedge clk) begin
        if (early(last_rise, tCH)) violation(V_CLOCK, "clock high for too short a time");
        last_fall = $realtime;
    end

    always @({cke, cs_n, ras_n, cas_n, we_n, ba, a, dqm}) begin
        if (early(last_rise, tH)) violation(V_HOLD, "control or address pins");
        last_ctl = $realtime;
    end

    always @({dq_i, dq_oe_i}) begin
        if (wrote && early(last_rise, tH)) violation(V_DHOLD, "data");
        last_dq = $realtime;
    end

    // Both sides driving. 10 ps of overlap are allowed: two changes at the same moment are no collision.
    always @(dq_oe_i or dq_oe_o) if (dq_oe_i && dq_oe_o != 0) begin
        #0.01;
        if (dq_oe_i && dq_oe_o != 0) violation(V_BUS, "host and chip both drive the data bus");
    end
endmodule
