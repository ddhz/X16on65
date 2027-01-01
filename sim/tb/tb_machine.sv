// CPU, decode, banks and memories of x16_machine, exercised by sim/programs/banktest.s (subtests: its header), several times:
// with 512 KB, then, after an X16 reset, with 2 MB: RAM banks 64-255 in the SDRAM (controller and chip model).
// Run it with +C02 too: the same with the 65C02.
// Before each reset the CPU is stopped by STP, waits in WAI, or is in the middle of a VERA read; the last two runs show that the CPU
// changes at the reset, and only there: the program finds the other one.
// The ROM goes in through its second port, as QNICE will do, while the CPU is in reset.
//
// Also checked: the RAM size switch does nothing while the X16 runs; with 512 KB the SDRAM gets refreshes only; every read of
// banks 64-255 takes one stall cycle and no write waits; banks 0-63 never go to the SDRAM.
//
// sim-program: sim/programs/banktest.s sim/programs/banktest.cfg 65816
// sim-deps: @x16 sim/models/sdram_chip.sv sim/models/sdram_board.sv
`timescale 1ns/1ps
module tb_machine;
    reg cpu_clk = 0;    always #62.5 cpu_clk    = ~cpu_clk;
    reg pix_clk = 0;    always #20   pix_clk    = ~pix_clk;
    reg rom_wr_clk = 0; always #10   rom_wr_clk = ~rom_wr_clk;
    reg reset_n = 0;
    reg ram_2mb = 0;

    reg         rom_wr_en = 0;
    reg  [17:0] rom_wr_addr = 0;
    reg   [7:0] rom_wr_data = 0;

    wire        mem_clk, sdram_rst, init_done, sd_clk, sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n;
    wire  [1:0] sd_ba, sd_dqm;
    wire [12:0] sd_a;
    wire [15:0] sd_dq_o, sd_dq_oe_n, sd_dq_i;

    reg c02;            // +C02: the 65C02 instead of the 65C816
    initial c02 = $test$plusargs("C02");
    x16_machine #(.SDRAM_ODDR(0)) dut (
        .cpu_65c02(c02),
        .cart_tab_we(1'b0), .cart_tab_bank(8'd0), .cart_tab_data(2'd0), .cart_ld_req(1'b0), .cart_ld_addr(23'd0), .cart_ld_data(8'd0), .cart_ld_ack(),
        .cpu_clk(cpu_clk), .cpu_reset_n(reset_n),
        .pix_clk(pix_clk), .pix_reset_n(reset_n),
        .ram_2mb(ram_2mb), .mem_clk(mem_clk), .sdram_rst(sdram_rst), .sdram_init_done(init_done),
        .sdram_clk(sd_clk), .sdram_cke(sd_cke), .sdram_cs_n(sd_cs_n), .sdram_ras_n(sd_ras_n), .sdram_cas_n(sd_cas_n), .sdram_we_n(sd_we_n),
        .sdram_ba(sd_ba), .sdram_a(sd_a), .sdram_dqm(sd_dqm), .sdram_dq_o(sd_dq_o), .sdram_dq_oe_n(sd_dq_oe_n), .sdram_dq_i(sd_dq_i),
        .sd_miso(1'b1), .rom_wr_clk(rom_wr_clk), .rom_wr_en(rom_wr_en),
        .rom_wr_addr(rom_wr_addr), .rom_wr_data(rom_wr_data),
        .smc_reset_req(), .smc_power_off_req(), .smc_act_led(),
        .ps2_key(11'd0), .kbd_queue_count(), .nmi_req(1'b0), .ps2_mouse(25'd0), .ps2_mouse_wheel(8'd0), .joy1(12'd0), .joy2(12'd0), .rtc(65'd0),
        .vga_r(), .vga_g(), .vga_b(), .vga_hs_n(), .vga_vs_n(), .vga_de(), .audio_l(), .audio_r()
    );

    sdram_board board (
        .cpu_clk(cpu_clk), .on(1'b1), .mem_clk(mem_clk), .sdram_rst(sdram_rst),
        .sd_clk(sd_clk), .sd_cke(sd_cke), .sd_cs_n(sd_cs_n), .sd_ras_n(sd_ras_n), .sd_cas_n(sd_cas_n), .sd_we_n(sd_we_n),
        .ba(sd_ba), .a(sd_a), .dqm(sd_dqm), .dq_o(sd_dq_o), .dq_oe_n(sd_dq_oe_n), .dq_i(sd_dq_i)
    );

    // ---------------- Stalls of the CPU's accesses to the SDRAM ----------------
    integer stalls = 0, n_read = 0, n_write = 0;
    always @(posedge cpu_clk)
        if (!reset_n || !dut.u_sdram.cs) stalls = 0;
        else if (dut.ram_bank_r < 64) $fatal(1, "RAM bank %0d goes to the SDRAM", dut.ram_bank_r);
        else if (!dut.cpu_rdy) stalls = stalls + 1;
        else begin
            if (stalls != (dut.cpu_rwn ? 1 : 0)) $fatal(1, "SDRAM %s with %0d stalls", dut.cpu_rwn ? "read" : "write", stalls);
            if (dut.cpu_rwn) n_read = n_read + 1; else n_write = n_write + 1;
            stalls = 0;
        end

    task rom_byte(input integer n, input [7:0] value);
        @(negedge rom_wr_clk) begin rom_wr_en = 1; rom_wr_addr = n[17:0]; rom_wr_data = value; end
    endtask

    integer cycles;
    task run(input reg big, input integer ending);
        integer act0;
        begin
            if (cpu_clk) @(negedge cpu_clk);
            reset_n = 0;
            ram_2mb = big;
            rom_byte(16'h3FE0, big ? 8'd255 : 8'd63);
            rom_byte(16'h3FE1, {7'd0, c02});
            rom_byte(16'h3FE2, ending[7:0]);
            @(negedge rom_wr_clk) rom_wr_en = 0;
            dut.u_lowram.mem[2] = 8'h00;
            wait (init_done);
            repeat (20) @(posedge cpu_clk);
            act0 = board.chip.n_act; n_read = 0; n_write = 0;
            @(negedge cpu_clk) reset_n = 1;   // away from the active edge: no race between simulators
            repeat (5) @(negedge cpu_clk);
            ram_2mb = ~big;                   // must wait for the next reset
            c02 = ~c02;
            cycles = 0;
            while (dut.u_lowram.mem[2] !== 8'hAA && dut.u_lowram.mem[2] !== 8'hEE && cycles < 1000000) begin
                @(posedge cpu_clk);
                cycles = cycles + 1;
            end
            $display("%0d KB: %0d CPU cycles; SDRAM: %0d reads, %0d writes, %0d refreshes since the start", big ? 2048 : 512, cycles,
                     n_read, n_write, board.chip.n_refresh);
            if (dut.u_lowram.mem[2] === 8'hEE)
                $fatal(1, "failed: code %0d, value %02x, bank %0d",
                       dut.u_lowram.mem[3], dut.u_lowram.mem[4], dut.u_lowram.mem[5]);
            if (dut.u_lowram.mem[2] !== 8'hAA)
                $fatal(1, "timeout: pc=%04x a=%04x", dut.cpu_pc, dut.cpu_a);
            if (big ? (n_read == 0 || n_write == 0) : board.chip.n_act != act0)
                $fatal(1, "SDRAM %s", big ? "not used" : "used with 512 KB");
            c02 = ~c02;
            repeat (100) @(posedge cpu_clk);
            if (dut.u_lowram.mem[2] !== 8'hAA) $fatal(1, "ending %0d: the CPU went on, code %0d", ending, dut.u_lowram.mem[3]);
            if (ending == 3) begin
                @(negedge cpu_clk);
                while (dut.cpu_rdy || !dut.vera_read) @(negedge cpu_clk);     // reset in the stall
            end
        end
    endtask

    reg [7:0] prg [0:16383];
    integer i;
    initial begin
        $readmemh("banktest.hex", prg);
        // block RAM is zero after configuration
        for (i = 0; i < 40704;  i = i + 1) dut.u_lowram.mem[i]  = 8'h00;
        for (i = 0; i < 524288; i = i + 1) dut.u_bankram.mem[i] = 8'h00;

        // bank 0 = the program; banks 1-15 = $EA, with bank ^ $C3 as first byte
        for (i = 0; i < 262144; i = i + 1)
            rom_byte(i, (i < 16384)    ? prg[i[13:0]] :
                        (i[13:0] == 0) ? ({4'd0, i[17:14]} ^ 8'hC3) : 8'hEA);
        run(0, 1);
        run(1, 2);
        run(0, 3);
        c02 = ~c02;
        run(0, 2);
        c02 = ~c02;
        run(0, 0);
        $display("tb_machine: all tests passed");
        $finish;
    end
endmodule
