// The SDRAM chip model sim/models/sdram_chip.sv by itself, with a scripted master: data, byte masks, moments at which read data is
// right, then every violation once. GNU GPL v3 or later.
//
//   +FAULT=n  only fault n, with the model in strict mode: must end with $fatal and "violation". Without it all faults run with
//             strict = 0, and each must give the expected violation first.
//   +LONG     also the real refresh limit, 8192 in 64 ms, at 80 MHz (Verilator; slow in xsim).
//
// sim-deps: sim/models/sdram_chip.sv
`timescale 1ns/1ps
module tb_sdram_chip;
    // The master changes its pins at the falling edge of the chip's clock, as an FPGA with an inverted clock at the pin does
    real half = 6.25;
    reg  clk = 0;
    always #(half) clk = ~clk;

    reg         cke = 1, cs_n = 1, ras_n = 1, cas_n = 1, we_n = 1, oe = 0;
    reg   [1:0] ba = 0, dqm = 2'b11;
    reg  [12:0] a = 0;
    reg  [15:0] dq = 0;
    wire [15:0] q;
    wire  [1:0] q_oe;

    sdram_chip chip (.clk(clk), .cke(cke), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n), .ba(ba), .a(a), .dqm(dqm),
                     .dq_i(dq), .dq_oe_i(oe), .dq_o(q), .dq_oe_o(q_oe));

    localparam [2:0] ACT = 3'b011, RD = 3'b101, WR = 3'b100, PRE = 3'b010, REF = 3'b001, MRS = 3'b000, BST = 3'b110;
    localparam [12:0] AP = 13'h400, ALL = 13'h400, CL2 = 13'h020, CL3 = 13'h030;

    integer errors = 0;
    integer cl = 2;
    real    late = 0;                                   // ns after the falling edge at which the master changes its pins

    task fail(input string what);
        begin errors = errors + 1; if (errors <= 20) $display("ERROR %0t ps: %s", $realtime, what); end
    endtask

    // One command, then deselect. Returns at the falling edge after the chip took it, so commands in a row are one clock apart.
    task cmd(input [2:0] c, input [1:0] bank, input [12:0] addr);
        begin
            if (late > 0) #(late);
            {ras_n, cas_n, we_n} = c; cs_n = 0; ba = bank; a = addr;
            @(negedge clk);
            if (late > 0) #(late);
            cs_n = 1; {ras_n, cas_n, we_n} = 3'b111;
        end
    endtask
    task nop(input integer n); begin repeat (n) @(negedge clk); end endtask

    // A write command with its data
    task wr(input [1:0] bank, input [12:0] addr, input [15:0] data, input [1:0] mask);
        begin
            dq = data; oe = 1; dqm = mask;
            cmd(WR, bank, addr);
            oe = 0; dqm = 2'b11;
        end
    endtask
    // A read command; the data is taken at the clock edge at which the datasheet promises it
    task rd(input [1:0] bank, input [12:0] addr, output [15:0] data, output [1:0] driven);
        begin
            dqm = 2'b00;
            cmd(RD, bank, addr);
            if (cl == 3) @(negedge clk);
            dqm = 2'b11;
            repeat (2) @(posedge clk);
            data = q; driven = q_oe;
            @(negedge clk);
        end
    endtask

    task set_clock(input real h);
        begin @(negedge clk); half = h; @(negedge clk); end
    endtask

    task start(input integer latency);
        begin
            cs_n = 1; oe = 0; cke = 1; dqm = 2'b11; late = 0;
            nop(3);                                     // whatever the last test left on the bus is gone
            chip.power_on;
            cl = latency;
            #(chip.t_init + 1.0) @(negedge clk);
            nop(2);
            cmd(PRE, 0, ALL); nop(3);
            cmd(REF, 0, 0);   nop(10);
            cmd(REF, 0, 0);   nop(10);
            cmd(MRS, 0, latency == 2 ? CL2 : CL3); nop(3);
        end
    endtask

    // ---------------- Data ----------------
    reg  [15:0] ref_mem [0:4095];                       // 4 banks x 16 rows x 64 columns
    integer     seed = 1;
    integer     n_ops = 0;

    // Rows spread over all row bits held, columns over all column bits
    function [12:0] row_of(input [3:0] r);  row_of = {3'b000, r[3:2], 6'b0, r[1:0]};   endfunction
    function [12:0] col_of(input [5:0] c);  col_of = {3'b000, c[5:3], 4'b0, c[2:0]};   endfunction

    // Index in the model's memory: row, bank, column
    function [21:0] word_of(input [11:0] n);
        reg [12:0] r, c;
        begin r = row_of(n[9:6]); c = col_of(n[5:0]); word_of = {r[9:0], n[11:10], c[9:0]}; end
    endfunction

    task open_close(input reg write, input reg auto_pre, input [11:0] n, input [15:0] data, input [1:0] mask);
        reg [15:0] got;
        reg  [1:0] driven, b;
        begin
            b = n[11:10];
            cmd(ACT, b, row_of(n[9:6]));
            nop((half < 6.0 ? 2 : 1) + $urandom_range(3, 1));   // tRCD, and tRAS with auto precharge
            if (half < 6.0) nop(1);
            if (write) begin
                wr(b, col_of(n[5:0]) | (auto_pre ? AP : 13'h0), data, mask);
                if (!mask[0]) ref_mem[n][7:0]  = data[7:0];
                if (!mask[1]) ref_mem[n][15:8] = data[15:8];
                nop(3);
            end else begin
                rd(b, col_of(n[5:0]) | (auto_pre ? AP : 13'h0), got, driven);
                if (got !== ref_mem[n] || driven !== 2'b11)
                    fail($sformatf("CL %0d, word %03h: %04h, expected %04h, driven %b", cl, n, got, ref_mem[n], driven));
            end
            if (!auto_pre) begin nop(1); cmd(PRE, b, 0); end
            nop(2);
            n_ops = n_ops + 1;
        end
    endtask

    task data_test(input integer latency);
        integer    i;
        begin
            start(latency);
            for (i = 0; i < 4096; i = i + 1) ref_mem[i] = chip.mem[word_of(i[11:0])];
            for (i = 0; i < 6000; i = i + 1) begin
                if (i % 32 == 0) begin cmd(REF, 0, 0); nop(6); end
                open_close($urandom_range(1), $urandom_range(1), $urandom_range(4095), $urandom, $urandom_range(3));
            end
            for (i = 0; i < 4096; i = i + 1) begin
                if (i % 32 == 0) begin cmd(REF, 0, 0); nop(6); end
                open_close(0, 1, i[11:0], 0, 0);
            end
        end
    endtask

    // All four banks open at once, reads at every clock, a masked byte, the window in which data is right
    task pipeline_test;
        integer    i;
        reg [15:0] got;
        realtime   edge0;
        begin
            start(2);
            for (i = 0; i < 4; i = i + 1) begin cmd(ACT, i[1:0], 5 + i); nop(1); end
            for (i = 0; i < 4; i = i + 1) wr(i[1:0], 13'h155, 16'h1234 + 16'h1111 * i, 2'b00);
            wr(2'd1, 13'h155, 16'hFFFF, 2'b01);         // upper byte only
            nop(1);
            dqm = 0;
            fork
                for (i = 0; i < 4; i = i + 1) cmd(RD, i[1:0], 13'h155);
                begin : take
                    integer k;
                    repeat (2) @(posedge clk);
                    for (k = 0; k < 4; k = k + 1) begin
                        @(posedge clk);
                        if (q !== (k == 1 ? 16'hFF45 : 16'h1234 + 16'h1111 * k)) fail($sformatf("read %0d in a row: %04h", k, q));
                    end
                end
            join
            nop(3);
            for (i = 0; i < 4; i = i + 1) begin         // one byte masked
                dqm = i[1:0];
                cmd(RD, 0, 13'h155);
                dqm = 2'b11;
                repeat (2) @(posedge clk);
                if (q_oe !== ~i[1:0]) fail($sformatf("dqm %b: driven %b", i[1:0], q_oe));
                if ((q[7:0] === 8'h34) !== ~i[0] || (q[15:8] === 8'h12) !== ~i[1]) fail($sformatf("dqm %b: %04h", i[1:0], q));
                nop(3);
            end
            dqm = 0;                                    // the window: tAC 6 ns after edge 1, tOH 2.5 ns after edge 2
            fork
                cmd(RD, 0, 13'h155);
                begin @(posedge clk); edge0 = $realtime; end
            join
            #(edge0 + 12.5 + 0.1 - $realtime);      if (q_oe !== 2'b11)     fail("bus not driven from tLZ on");
            #(edge0 + 12.5 + 5.9 - $realtime);      if (q === 16'h1234)     fail("data right before tAC");
            #(edge0 + 12.5 + 6.1 - $realtime);      if (q !== 16'h1234)     fail("data wrong after tAC");
            #(edge0 + 25.0 + 2.4 - $realtime);      if (q !== 16'h1234)     fail("data wrong before tOH");
            #(edge0 + 25.0 + 2.6 - $realtime);      if (q === 16'h1234)     fail("data right after tOH");
            #(edge0 + 25.0 + 5.9 - $realtime);      if (q_oe !== 2'b11)     fail("bus released before tHZ");
            #(edge0 + 25.0 + 6.1 - $realtime);      if (q_oe !== 2'b00)     fail("bus still driven after tHZ");
            @(negedge clk);
            nop(1);
            cmd(PRE, 0, ALL); nop(3);
        end
    endtask

    task random_contents;
        integer    i, zeros, same;
        begin
            zeros = 0; same = 0;
            for (i = 0; i < 4096; i = i + 1) begin
                if (chip.mem[i * 1021] === 16'h0000) zeros = zeros + 1;
                if (chip.mem[i * 1021] === chip.mem[i * 1021 + 1]) same = same + 1;
            end
            if (zeros > 5 || same > 5) fail($sformatf("contents not random: %0d zeros, %0d equal neighbours of 4096", zeros, same));
        end
    endtask

    // ---------------- Faults ----------------
    localparam N_FAULTS = 38;
    integer    expected;                                // number of the violation
    string     name;

    task act_wait; begin cmd(ACT, 0, 1); nop(5); end endtask

    task fault(input integer n);
        integer    i;
        reg [15:0] d;
        reg  [1:0] o;
        begin
            chip.t_init = 1000.0; chip.t_ref = 64.0e6; chip.ref_n = 8192; chip.t_ref_gap = 70312.5;
            // 80 MHz satisfies tRRD, tDPL and tMRD (12 ns) with one clock: these need 100 MHz
            set_clock((n == 6 || n == 7 || n == 9) ? 5.0 : 6.25);
            if (n < 21 || n > 26) start((n == 6 || n == 7 || n == 9) ? 3 : 2);
            else begin nop(3); chip.power_on; cl = 2; end
            case (n)
                1:  begin name = "tRCD";                  expected = chip.V_RCD;    cmd(ACT, 0, 1); cmd(RD, 0, 0); end
                2:  begin name = "tRP";                   expected = chip.V_RP;     act_wait; cmd(PRE, 0, 0); cmd(ACT, 0, 1); end
                3:  begin name = "tRC, REFRESH to ACTIVE"; expected = chip.V_RC;    cmd(REF, 0, 0); nop(3); cmd(ACT, 0, 1); end
                4:  begin name = "tRAS";                  expected = chip.V_RAS;    cmd(ACT, 0, 1); nop(2); cmd(PRE, 0, 0); end
                5:  begin name = "row open over 100 us";  expected = chip.V_RASMAX; chip.t_ref_gap = 1.0e9; cmd(ACT, 0, 1); nop(8010); cmd(PRE, 0, 0); end
                6:  begin name = "tRRD";                  expected = chip.V_RRD;    cmd(ACT, 0, 1); cmd(ACT, 1, 1); end
                7:  begin name = "tDPL";                  expected = chip.V_DPL;    act_wait; wr(0, 0, 1, 0); cmd(PRE, 0, 0); end
                8:  begin name = "tDAL";                  expected = chip.V_DAL;    act_wait; wr(0, AP, 1, 0); nop(1); cmd(ACT, 0, 1); end
                9:  begin name = "tMRD";                  expected = chip.V_MRD;    nop(5); cmd(MRS, 0, CL3); cmd(ACT, 0, 1); end
                10: begin name = "command setup";         expected = chip.V_SETUP;  late = 5.0; cmd(ACT, 0, 1); end
                11: begin name = "command hold";          expected = chip.V_HOLD;   @(posedge clk); #0.5 a = ~a; end
                12: begin name = "data setup";            expected = chip.V_DSETUP; act_wait;
                          fork wr(0, 0, 16'h1234, 0); #5.0 dq = 16'h4321; join end
                13: begin name = "data hold";             expected = chip.V_DHOLD;  act_wait;
                          fork wr(0, 0, 16'h1234, 0); #6.75 dq = 16'h4321; join end
                14: begin name = "clock too fast for CL 2"; expected = chip.V_CLOCK; set_clock(4.5); nop(2); end
                15: begin name = "READ, no row open";     expected = chip.V_CLOSED; cmd(RD, 0, 0); end
                16: begin name = "WRITE after auto precharge"; expected = chip.V_CLOSED; act_wait; wr(0, AP, 1, 0); wr(0, 1, 1, 0); end
                17: begin name = "ACTIVE, row open";      expected = chip.V_OPEN;   act_wait; cmd(ACT, 0, 2); end
                18: begin name = "REFRESH, row open";     expected = chip.V_IDLE;   act_wait; cmd(REF, 0, 0); end
                19: begin name = "too few refreshes";     expected = chip.V_REFWIN; chip.ref_n = 16; chip.t_ref = 125000.0; start(2);
                          for (i = 0; i < 20; i = i + 1) begin cmd(REF, 0, 0); nop(639); end end      // 8.0 us, needed 7.8125
                20: begin name = "no refresh";            expected = chip.V_REFGAP; nop(5700); end
                21: begin name = "start too short";       expected = chip.V_INIT;   chip.t_init = 100000.0; #99900; @(negedge clk); cmd(PRE, 0, ALL); end
                22: begin name = "start skipped";         expected = chip.V_INIT;   #1100; @(negedge clk); cmd(ACT, 0, 1); end
                23: begin name = "start with one refresh"; expected = chip.V_INIT;  #1100; @(negedge clk); cmd(PRE, 0, ALL); nop(3); cmd(REF, 0, 0); nop(6);
                          cmd(MRS, 0, CL2); nop(3); cmd(ACT, 0, 1); end
                24: begin name = "start without mode";    expected = chip.V_INIT;   #1100; @(negedge clk); cmd(PRE, 0, ALL); nop(3); cmd(REF, 0, 0); nop(6);
                          cmd(REF, 0, 0); nop(6); cmd(ACT, 0, 1); end
                25: begin name = "start, one bank precharged"; expected = chip.V_INIT; #1100; @(negedge clk); cmd(PRE, 0, 0); end
                26: begin name = "dqm low during the start"; expected = chip.V_INIT; #600; @(negedge clk); dqm = 0; nop(1); dqm = 2'b11; #600; @(negedge clk);
                          cmd(PRE, 0, ALL); end
                27: begin name = "both sides drive";      expected = chip.V_BUS;    act_wait; dqm = 0; cmd(RD, 0, 0); nop(1); oe = 1; nop(1); oe = 0; end
                28: begin name = "WRITE without data";    expected = chip.V_NODATA; act_wait; cmd(WR, 0, 0); end
                29: begin name = "burst length 2";        expected = chip.V_MODE;   cmd(MRS, 0, CL2 | 1); end
                30: begin name = "row not held";          expected = chip.V_RANGE;  cmd(ACT, 0, 1024); end
                31: begin name = "clock enable low";      expected = chip.V_UNSUP;  cke = 0; nop(1); cke = 1; end
                32: begin name = "burst stop";            expected = chip.V_UNSUP;  cmd(BST, 0, 0); end
                33: begin name = "tRAS, auto precharge";  expected = chip.V_RAS;    // ACTIVE 1, READ 3
                          cmd(ACT, 0, 1); nop(1); rd(0, AP, d, o); end
                34: begin name = "tRP before REFRESH";    expected = chip.V_RP;     act_wait; cmd(PRE, 0, 0); cmd(REF, 0, 0); end
                35: begin name = "LOAD MODE, row open";   expected = chip.V_IDLE;   act_wait; cmd(MRS, 0, CL2); end
                36: begin name = "tRC, REFRESH to REFRESH"; expected = chip.V_RC;   cmd(REF, 0, 0); nop(3); cmd(REF, 0, 0); end
                37: begin name = "clock high too short";  expected = chip.V_CLOCK;  @(posedge clk); #2.0 force clk = 0; #2.0 release clk; end
                38: begin name = "PRECHARGE during auto precharge"; expected = chip.V_IDLE; set_clock(5.0); start(3); act_wait; wr(0, AP, 1, 0); cmd(PRE, 0, 0); end
                default: begin name = "?"; expected = -1; end
            endcase
            nop(2);
            late = 0;
        end
    endtask

    // The schedule meant for the controller, without auto precharge: ACTIVE, READ or WRITE 2 clocks later, PRECHARGE 2 clocks later
    task schedule_test;
        integer    i;
        begin
            start(2);
            for (i = 0; i < 50; i = i + 1) begin
                cmd(ACT, 2, 7); nop(1); wr(2, i, 16'h5A00 + i, 0); nop(1); cmd(PRE, 2, 0); nop(5);
                cmd(ACT, 2, 7); nop(1); dqm = 0; cmd(RD, 2, i); dqm = 3;
                fork
                    begin repeat (2) @(posedge clk); if (q !== 16'h5A00 + i) fail($sformatf("schedule: %04h", q)); end
                    begin nop(1); cmd(PRE, 2, 0); end
                join
                @(negedge clk); nop(4);
                cmd(REF, 0, 0); nop(9);
            end
        end
    endtask

    integer n, only;
    initial begin
        #1;
        @(negedge clk);
        if ($value$plusargs("FAULT=%d", only)) begin
            if (only < 1 || only > N_FAULTS) $fatal(1, "+FAULT=1 to %0d", N_FAULTS);
            fault(only);
            $display("fault %0d (%s): NOT NOTICED", only, name);        // the caller expects a non-zero exit status
            $finish;
        end else begin
            random_contents;
            data_test(2);                               // with the real 100 us at the start
            chip.t_init = 1000.0;
            set_clock(5.0);
            data_test(3);
            set_clock(6.25);
            pipeline_test;
            schedule_test;
            $display("data: %0d accesses, %0d reads, %0d writes, %0d refreshes, %0d errors", n_ops, chip.n_read, chip.n_write, chip.n_refresh, errors);
            if ($test$plusargs("LONG")) begin
                start(2);
                for (n = 0; n < 9000; n = n + 1) begin cmd(REF, 0, 0); nop(623); end        // 7.8 us
                $display("long: 9000 refreshes, 7.8 us apart, accepted");
                chip.strict = 0;
                for (n = 0; n < 9000 && chip.violations == 0; n = n + 1) begin cmd(REF, 0, 0); nop(639); end   // 8.0 us
                $display("long: 8.0 us apart, violation %0d after %0d refreshes", chip.first, n);
                if (chip.first != chip.V_REFWIN) fail("refresh limit of 64 ms not noticed");
            end
            chip.strict = 0;
            for (n = 1; n <= N_FAULTS; n = n + 1) begin
                fault(n);
                if (chip.first != expected) fail($sformatf("fault %0d (%s): violation %0d, expected %0d", n, name, chip.first, expected));
            end
            if (errors != 0) $fatal(1, "tb_sdram_chip: %0d errors", errors);
            $display("tb_sdram_chip: PASS, %0d faults noticed", N_FAULTS);
            $finish;
        end
    end
endmodule
