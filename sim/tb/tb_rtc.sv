// The X16's clock, CORE/rtl/x16_rtc.sv, behind M2M's real rtc_controller.vhd.
//
//   model of the MEGA65's clock chip (RV-3032) and I2C controller -> M2M's rtc_controller -> 65 separate
//   synchronisers, whose bits can arrive one clock apart -> x16_rtc -> I2C master of this testbench, as the KERNAL's.
//
// A "second" lasts 2 ms on both sides. All times are read through I2C, as the X16 does.
//
// Checks: M2M's single flip during the X16's reset gives the right time; a flip after it too; an X16 reset keeps time, date,
// "clock running", "clock stopped" and the settings RAM; so does a time set from the X16; a long reset (M2M's 2000-01-01, then
// the chip's time) ends with the chip's time, also after the X16 has set its own; changes whose bits arrive on different
// clocks; day of the week; ends of months and years, leap years, from a time set by the X16 and from one loaded.
//
// The settings RAM as M2M's firmware sees it, through nvram.vhd ("2 s" last 0.5 ms): a file loaded and read back by both sides, "changed"
// after the X16's last write but not after loading, through an X16 reset too, a change during a save, writes of both sides
// in the same cycle, addresses that do not exist, reads without a gap.
//
// All errors are counted before it fails, so upstream's rtc_x16.sv can be tried in its place.
//
// sim-deps: M2M/vhdl/i2c/rtc_master.vhd M2M/vhdl/i2c/rtc_controller.vhd sim/models/m2m_rtc.vhd
// sim-deps: CORE/vhdl/nvram.vhd sim/models/nvram_fast.vhd CORE/rtl/x16_rtc.sv
// sim-entities: m2m_rtc nvram_fast
`timescale 1ns/1ps
module tb_rtc;
    localparam SECOND = 16000;                          // cpu_clk cycles

    reg cpu_clk = 0;    always #62.5 cpu_clk   = ~cpu_clk;
    reg qnice_clk = 0;  initial begin #3.3; forever #10 qnice_clk = ~qnice_clk; end
    reg cpu_reset_n = 0;
    reg qnice_rst = 1;

    // ---------------- Clock chip and I2C controller, as M2M's rtc_master sees them ----------------
    // Registers 0-7: hundredths, seconds, minutes, hours, weekday, date, month, year
    reg  [63:0] chip = 0;                               // register 0 in bits 7-0
    wire        ce, we;
    wire  [7:0] addr;
    wire [15:0] wr_data;
    integer     busy = 0;                               // clocks until the transfer ends
    integer     i2c_clocks = 5000;                      // length of one transfer
    always @(posedge qnice_clk)
        if (ce && we && addr == 8'hF0) busy <= i2c_clocks;
        else if (busy != 0)            busy <= busy - 1;
    wire [15:0] rd_data = addr == 8'hF1 ? (busy == 0 ? 16'h0001 : 16'h0000)
                                        : {chip[16 * addr[1:0] +: 8], chip[16 * addr[1:0] + 8 +: 8]};

    wire [64:0] m2m;
    m2m_rtc u_m2m (.clk_i(qnice_clk), .rst_i(qnice_rst), .rtc_o(m2m),
                   .ce_o(ce), .we_o(we), .addr_o(addr), .wr_data_o(wr_data), .rd_data_i(rd_data));

    // ---------------- 65 synchronisers ----------------
    // A bit that changes near the clock edge is taken at this edge or at the next one
    integer     skew = 0;                               // 0: together, 1: random, 2: toggle first, 3: toggle last
    reg  [64:0] now_q = 0, sync1 = 0, sync2 = 0, late;
    reg  [31:0] rnd [0:2];
    integer     k;
    initial for (k = 0; k < 3; k = k + 1) rnd[k] = 32'h1234_5678 * (k + 1) + 1;
    always @(posedge cpu_clk) begin
        for (k = 0; k < 3; k = k + 1) begin             // xorshift
            rnd[k] = rnd[k] ^ (rnd[k] << 13);
            rnd[k] = rnd[k] ^ (rnd[k] >> 17);
            rnd[k] = rnd[k] ^ (rnd[k] << 5);
        end
        case (skew)
            0:       late = 65'd0;
            1:       late = {rnd[2][7], rnd[1], rnd[0]};
            2:       late = {1'b0, {64{1'b1}}};
            default: late = {1'b1, 64'd0};
        endcase
        now_q <= m2m;
        sync1 <= (now_q & late) | (m2m & ~late);
        sync2 <= sync1;
    end

    // ---------------- Device under test and I2C bus ----------------
    reg  scl = 1, sda_m = 1;
    wire drive_low;
    wire sda = sda_m & ~drive_low;

    // ---------------- Settings RAM, nvram.vhd. QNICE: signals change after the rising edge, wait is looked at just before the next one ----------------
    reg         q_ce = 0, q_we = 0;
    reg  [27:0] q_addr = 0;
    reg  [15:0] q_data = 0;
    wire [15:0] q_read;
    wire        q_wait, nv_we, nv_x16_we;
    wire  [6:0] nv_addr;
    wire  [7:0] nv_wdata, nv_rdata;
    nvram_fast u_nvram (
        .qnice_clk_i(qnice_clk), .qnice_ce_i(q_ce), .qnice_we_i(q_we), .qnice_addr_i(q_addr), .qnice_data_i(q_data),
        .qnice_data_o(q_read), .qnice_wait_o(q_wait),
        .cpu_clk_i(cpu_clk), .nv_we_o(nv_we), .nv_addr_o(nv_addr), .nv_data_o(nv_wdata), .nv_data_i(nv_rdata), .nv_x16_we_i(nv_x16_we)
    );
    localparam [27:0] CHANGED = 28'hFFFF000;
    // gap = 0: the strobe stays up for the next access
    task q_access(input we, input [27:0] addr, input [15:0] data, input gap, output [15:0] value);
        reg     stop;
        integer waits;
        begin
            @(posedge qnice_clk) #1;
            q_addr = addr; q_data = data; q_ce = 1; q_we = we;
            waits = 0; stop = 0;
            while (!stop) begin
                #18 stop = !q_wait;
                value = q_read;
                if (!stop) @(posedge qnice_clk) #1;
                waits = waits + 1;
                if (waits > 100) $fatal(1, "settings RAM: QNICE waits without end");
            end
            if (gap) begin @(posedge qnice_clk) #1 q_ce = 0; q_we = 0; q_data = 16'hDEAD; end
        end
    endtask
    reg [15:0] q_none;
    task q_write(input [27:0] addr, input [15:0] data); q_access(1'b1, addr, data, 1'b1, q_none); endtask
    task q_get(input [27:0] addr, output [15:0] data);  q_access(1'b0, addr, 16'hDEAD, 1'b1, data); endtask
    x16_rtc #(.CLK_HZ(SECOND)) dut (
        .clk(cpu_clk), .reset_n(cpu_reset_n), .sda_bus(sda), .scl_bus(scl), .sda_drive_low(drive_low),
        .m2m_rtc(sync2),
        .nv_we(nv_we), .nv_addr(nv_addr), .nv_wdata(nv_wdata), .nv_rdata(nv_rdata), .nv_x16_we(nv_x16_we)
    );

    integer errors = 0, checks = 0;
    task fail(input string what);
        begin errors = errors + 1; $display("ERROR at %0t ns: %s", $time / 1000, what); end
    endtask

    task cpu_wait(input integer n); begin repeat (n) @(negedge cpu_clk); end endtask

    task i2c_start; begin sda_m = 1; cpu_wait(4); scl = 1; cpu_wait(6); sda_m = 0; cpu_wait(6); scl = 0; cpu_wait(6); end endtask
    task i2c_stop;  begin sda_m = 0; cpu_wait(6); scl = 1; cpu_wait(6); sda_m = 1; cpu_wait(6); end endtask
    task i2c_bit(input d, output q);
        begin sda_m = d; cpu_wait(6); scl = 1; cpu_wait(5); q = sda; cpu_wait(1); scl = 0; cpu_wait(6); end
    endtask
    task i2c_send(input [7:0] d);
        integer n; reg q;
        begin
            for (n = 7; n >= 0; n = n - 1) i2c_bit(d[n], q);
            i2c_bit(1'b1, q);
            if (q) fail("no acknowledge");
        end
    endtask
    task i2c_get(input last, output [7:0] d);
        integer n; reg q;
        begin
            for (n = 7; n >= 0; n = n - 1) begin i2c_bit(1'b1, q); d[n] = q; end
            i2c_bit(last, q);
        end
    endtask
    task wr(input [7:0] r, input [7:0] d);
        begin i2c_start; i2c_send(8'hDE); i2c_send(r); i2c_send(d); i2c_stop; end
    endtask
    task rd(input [7:0] r, output [7:0] d);
        begin i2c_start; i2c_send(8'hDE); i2c_send(r); i2c_start; i2c_send(8'hDF); i2c_get(1'b1, d); i2c_stop; end
    endtask

    // Everything in one transfer, again if the seconds changed meanwhile (rtc.s does the same)
    // t = {running, weekday, year, month, date, hour, minute, second}
    task get_time(output [51:0] t);
        reg [7:0] r [0:6];
        reg [7:0] again;
        integer   n;
        begin
            again = 8'hFF; r[0] = 8'h00;
            while (again !== r[0]) begin
                i2c_start; i2c_send(8'hDE); i2c_send(8'h00); i2c_start; i2c_send(8'hDF);
                for (n = 0; n < 7; n = n + 1) i2c_get(n == 6, r[n]);
                i2c_stop;
                rd(8'h00, again);
            end
            if (r[3][5] !== r[0][7]) fail("OSCRUN differs from ST");
            t = {r[0][7], r[3][2:0], r[6], r[5], r[4], r[2], r[1], 1'b0, r[0][6:0]};
        end
    endtask

    // As rtc_set_date_time in the ROM: stop, year down to minutes, seconds with the start bit
    task set_time(input [2:0] wday, input [47:0] t);
        begin
            wr(8'h00, 8'h00);
            wr(8'h06, t[47:40]); wr(8'h05, t[39:32]); wr(8'h04, t[31:24]); wr(8'h03, {5'b00001, wday});
            wr(8'h02, t[23:16]); wr(8'h01, t[15:8]);  wr(8'h00, {1'b1, t[6:0]});
        end
    endtask

    // The clock shows t, or up to `more` seconds later (within the same ten seconds)
    task expect_time(input run, input [2:0] wday, input [47:0] t, input integer more, input string what);
        reg [51:0] got;
        begin
            get_time(got);
            checks = checks + 1;
            if (got[51:4] !== {run, wday, t[47:4]} || got[3:0] < t[3:0] || got[3:0] > t[3:0] + more)
                fail($sformatf("%s: running %b, weekday %0d, %012h; expected %b, %0d, %012h + 0 to %0d s",
                               what, got[51], got[50:48], got[47:0], run, wday, t, more));
        end
    endtask

    // Put a time into the chip. weekday as M2M documents it: 0 = Monday
    task set_chip(input [7:0] wday, input [47:0] t);
        chip = {t[47:40], t[39:32], t[31:24], wday, t[23:16], t[15:8], t[7:0], 8'h00};
    endtask

    // M2M's long reset. Returns when M2M has read the chip and the X16's clock had time to take it
    task m2m_reset;
        begin
            @(negedge qnice_clk) qnice_rst = 1;
            repeat (100) @(negedge qnice_clk);
            qnice_rst = 0;
            @(posedge m2m[64]);
            cpu_wait(8);
        end
    endtask

    task x16_reset; begin @(negedge cpu_clk) cpu_reset_n = 0; cpu_wait(300); cpu_reset_n = 1; cpu_wait(10); end endtask

    // One second before midnight, and just after it
    task midnight(input [2:0] wday, input [23:0] day, input [23:0] next);
        begin
            set_time(wday, {day, 24'h235959});
            expect_time(1, wday, {day, 24'h235959}, 0, "before midnight");
            cpu_wait(SECOND);
            expect_time(1, wday == 7 ? 3'd1 : wday + 3'd1, {next, 24'h000000}, 0, $sformatf("day after %06h", day));
        end
    endtask

    function [7:0] bcd(input integer v); bcd = {4'(v / 10), 4'(v % 10)}; endfunction

    // ---------------- Settings RAM ----------------
    integer n_both = 0;                                 // both sides write in one cycle
    always @(posedge cpu_clk) if (nv_we && nv_x16_we) n_both = n_both + 1;

    task expect_changed(input yes, input string what);
        reg [15:0] w;
        begin
            q_get(CHANGED, w);
            checks = checks + 1;
            if (w !== {15'd0, yes}) fail($sformatf("%s: changed reads %04h", what, w));
        end
    endtask

    reg [7:0] file [0:88];                              // what both sides must read
    task expect_file(input string what);
        reg [15:0] w;
        reg  [7:0] b;
        integer    n;
        begin
            for (n = 0; n < 89; n = n + 1) begin        // back to back, no gap
                q_access(1'b0, 28'(n), 16'hDEAD, n == 88, w);
                checks = checks + 1;
                if (w !== {8'd0, file[n]}) fail($sformatf("%s: QNICE reads %04h at %0d, expected %02h", what, w, n, file[n]));
            end
            for (n = 0; n < 89; n = n + 1) begin
                rd(8'(n + 7), b);
                if (b !== file[n]) fail($sformatf("%s: the X16 reads %02h at %0d, expected %02h", what, b, n, file[n]));
            end
        end
    endtask

    task settings;
        integer    n, m;
        reg [15:0] w;
        reg  [7:0] half [0:88];
        begin
            // Contents left by the test before; "changed" is there since its two writes
            cpu_wait(5000);
            expect_changed(1, "after the first writes");
            q_write(CHANGED, 0);
            expect_changed(0, "cleared");

            // A file is loaded with the X16 in reset
            @(negedge cpu_clk) cpu_reset_n = 0;
            for (n = 0; n < 89; n = n + 1) begin file[n] = 8'(n * 37 + 11); q_write(28'(n), {8'd0, file[n]}); end
            for (n = 89; n < 256; n = n + 1) q_write(28'(n), 16'h00EE);
            q_write(28'h0001005, 16'h00EE);
            q_get(28'd89, w);   if (w !== 0) fail("address 89 is not empty");
            cpu_reset_n = 1;
            cpu_wait(5000);
            expect_file("loaded");
            expect_changed(0, "loading");

            // Every write of the X16 starts the time again; an X16 reset does not stop it
            for (n = 0; n < 4; n = n + 1) begin
                file[57 + n] = 8'(8'hA0 + n); wr(8'(64 + n), file[57 + n]);
                cpu_wait(3000);
                expect_changed(0, "less than 0.5 ms after a write");
            end
            x16_reset;
            cpu_wait(1500);
            expect_changed(1, "a write, then an X16 reset");
            wr(8'h00, 8'h80);                           // time registers are not settings
            q_write(CHANGED, 0);
            cpu_wait(5000);
            expect_changed(0, "a write to the clock");

            // The firmware's save, with a write of the X16 in the middle
            wr(8'h40, 8'h11); file[57] = 8'h11;
            cpu_wait(5000);
            expect_changed(1, "before a save");
            q_write(CHANGED, 0);
            for (n = 0; n < 89; n = n + 1) begin
                if (n == 60) begin wr(8'h40, 8'h22); file[57] = 8'h22; end
                q_get(28'(n), w); half[n] = w[7:0];
            end
            if (half[57] !== 8'h11) fail("test: the write did not come after the copy");
            cpu_wait(5000);
            expect_changed(1, "a write during a save");
            q_write(CHANGED, 0);
            expect_file("second save");

            // Both sides write all the time, each its own half
            fork
                for (n = 0; n < 200; n = n + 1) begin file[45 + n % 44] = 8'(n * 5 + 3); cpu_wait(n % 7); wr(8'(52 + n % 44), 8'(n * 5 + 3)); end
                for (m = 0; m < 4500; m = m + 1) begin
                    file[m % 45] = 8'(m * 3 + 1);
                    q_write(28'(m % 45), {8'd0, 8'(m * 3 + 1)});
                    q_get(28'(m % 45), w);              // at once: the next round would hide a lost write
                    if (w !== {8'd0, 8'(m * 3 + 1)}) fail($sformatf("both sides write: %0d reads %04h, written %02h", m % 45, w, 8'(m * 3 + 1)));
                end
            join
            expect_file("both sides write");
            if (n_both == 0) fail("test: both sides never wrote in the same cycle");
        end
    endtask

    integer    i, d;
    reg  [7:0] v;
    reg [47:0] t;
    initial begin
        // Power-on: M2M reads its chip while the X16 is still in reset. Friday 25 December 2026
        set_chip(8'd4, 48'h261225_142530);
        repeat (20) @(negedge qnice_clk);
        qnice_rst = 0;
        @(posedge m2m[64]);
        cpu_wait(100);
        cpu_reset_n = 1;
        cpu_wait(10);
        expect_time(1, 6, 48'h261225_142530, 1, "flip during the X16's reset");
        cpu_wait(3 * SECOND);
        expect_time(1, 6, 48'h261225_142533, 1, "3 seconds later");

        rd(8'h5F, v); if (v !== 8'hFF) fail("$5F is not $FF at power-on");
        wr(8'h40, 8'hA7); wr(8'h5F, 8'h5C);

        x16_reset;
        expect_time(1, 6, 48'h261225_142533, 2, "X16 reset");
        rd(8'h40, v); if (v !== 8'hA7) fail("settings RAM $40 lost by the X16 reset");
        rd(8'h5F, v); if (v !== 8'h5C) fail("settings RAM $5F lost by the X16 reset");

        settings;

        // Time goes on while the reset is held
        set_time(3, 48'h310805_101010);
        cpu_reset_n = 0;
        cpu_wait(4 * SECOND);
        cpu_reset_n = 1;
        cpu_wait(10);
        expect_time(1, 3, 48'h310805_101014, 1, "time set by the X16, then a reset of 4 seconds");

        // Stopped by the X16: still stopped after a reset
        wr(8'h00, 8'h27);
        x16_reset;
        cpu_wait(2 * SECOND);
        expect_time(0, 3, 48'h310805_101027, 0, "stopped clock after a reset");

        // Long reset: 2000-01-01, then the chip's time, which also starts the clock. Sunday
        set_chip(8'd6, 48'h270228_081500);
        cpu_reset_n = 0;
        m2m_reset;
        cpu_reset_n = 1;
        cpu_wait(10);
        expect_time(1, 1, 48'h270228_081500, 1, "long reset after a time set by the X16");

        // The X16 out of reset when the flip comes; between the two flips it shows M2M's reset value (weekday 0)
        set_chip(8'd0, 48'h270301_081500);
        i2c_clocks = 50000;
        fork
            m2m_reset;
            begin cpu_wait(1000); expect_time(1, 2, 48'h000101_000000, 1, "between the two flips"); end
        join
        expect_time(1, 2, 48'h270301_081500, 1, "flip with the X16 running");
        i2c_clocks = 200;

        // Bits on different clocks. Alternating values, so that most bits change at each flip
        for (i = 0; i < 300; i = i + 1) begin
            skew = 1 + i % 3;
            d = i % 7;
            t = i % 2 ? {bcd(99 - i % 50), 8'h12, 8'h29, 8'h19, 8'h55, 8'h53} : {bcd(i % 50), 8'h01, 8'h06, 8'h20, 8'h2A - 8'h08, 8'h04};
            set_chip(8'(d), t);
            m2m_reset;
            expect_time(1, d == 6 ? 3'd1 : 3'(d + 2), t, 1, $sformatf("bits on different clocks, mode %0d", skew));
        end
        skew = 1;

        // Loaded, not set: M2M itself goes from 30 April to 31 April
        set_chip(8'd4, 48'h270430_235958);
        m2m_reset;
        cpu_wait(3 * SECOND);
        expect_time(1, 7, 48'h270501_000000, 1, "loaded 30 April, 2 seconds before midnight");

        // Weekdays of the dates are the real ones (1 = Sunday)
        midnight(7, 24'h260228, 24'h260301);
        midnight(1, 24'h270228, 24'h270301);
        midnight(2, 24'h280228, 24'h280229);
        midnight(3, 24'h280229, 24'h280301);
        midnight(7, 24'h320228, 24'h320229);
        midnight(1, 24'h320229, 24'h320301);
        midnight(5, 24'h261231, 24'h270101);
        midnight(5, 24'h991231, 24'h000101);
        midnight(2, 24'h000228, 24'h000229);
        // Last day of every month of 2027
        for (i = 1; i <= 12; i = i + 1) begin
            d = i == 2 ? 28 : (i == 4 || i == 6 || i == 9 || i == 11) ? 30 : 31;
            midnight(3'(1 + i % 7), {8'h27, bcd(i), bcd(d)}, i == 12 ? 24'h280101 : {8'h27, bcd(i + 1), 8'h01});
        end
        // 28 February of every year
        for (i = 0; i < 100; i = i + 1)
            midnight(3'(1 + i % 7), {bcd(i), 16'h0228}, {bcd(i), i % 4 == 0 ? 16'h0229 : 16'h0301});

        if (errors != 0) $fatal(1, "tb_rtc failed: %0d errors in %0d times read", errors, checks);
        $display("tb_rtc: passed, %0d times read", checks);
        $finish;
    end
endmodule
