// The real X16 ROM boots on x16_machine, with the real VERA, to the READY. prompt.
//
// Checks: self-test codes at $9FFF are $20, $30, $01 (diag.s: no fault); the text screen in VERA's memory shows
// "2048K HIGH RAM" (or 512K) and "READY."; then one VSYNC interrupt per frame and the right picture;
// ?DA$,TI$ typed on the keyboard port prints date and time given to the RTC port while the X16 was in reset, as M2M does;
// the YM2151 is seen busy and ready; no runaway code, no reset request from the SMC.
// Writes the final picture to frame_<nnn>.txt (part 2: frame_512k_<nnn>.txt) in the run folder; scripts/frames2png.py makes a PNG of it.
//
// Part 1: 2 MB, RAM banks 64-255 in the SDRAM (controller and chip model). Part 2: 512 KB. Without +PART (xsim): 2 MB.
// Part 3: 512 KB and the X16's settings from a file, loaded through nvram.vhd before the reset ends: 40 x 30 characters, white on red.
// The ROM must use them and must not write them again. Parts 1 and 2 start without a file: the ROM writes its defaults, "changed" is set.
//
// Arguments: +EVERY=n    also write every n-th frame
//            +CYCLES=n   stop after n CPU cycles, without the checks at the end: for short runs in xsim
// Every million cycles (+CYCLES: every 100,000) a line gives a checksum of all CPU writes so far: equal lines in both simulators
// mean equal runs.
//
// The runaway traps come from x16_mister sim/tb_fullboot.v@3a22474; new: the check by repeated opcode.
//
// sim-rom: rom.bin
// sim-parts: 3
// sim-deps: @x16 sim/models/sdram_chip.sv sim/models/sdram_board.sv CORE/vhdl/nvram.vhd sim/models/nvram_fast.vhd
`timescale 1ns/1ps
module tb_boot;
    // The edges of the two clocks never coincide here (they do every 1 us in the FPGA), so the order in which a
    // simulator runs them cannot matter
    reg cpu_clk = 0;    always #62.5 cpu_clk = ~cpu_clk;
    reg pix_clk = 0;    always #20   pix_clk = ~pix_clk;
    reg cpu_reset_n = 0;
    reg pix_reset_n = 0;

    reg [10:0] ps2_key = 0;
    reg [64:0] rtc     = 0;
    wire       smc_reset_req, smc_power_off_req;
    wire [3:0] r, g, b;
    wire       hs_n, vs_n, de;

    // ---------------- RAM size ----------------
    reg    big_ram = 0;
    string size = "2 MB", frame_name = "frame_";
    integer part;
    initial begin
        if (!$value$plusargs("PART=%d", part)) part = 1;
        big_ram = part == 1;
        if (!big_ram) begin size = "512 KB"; frame_name = "frame_512k_"; end
        if (part == 3) frame_name = "frame_settings_";
    end
    wire        mem_clk, sdram_rst, init_done, sd_clk, sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n;
    wire  [1:0] sd_ba, sd_dqm;
    wire [12:0] sd_a;
    wire [15:0] sd_dq_o, sd_dq_oe_n, sd_dq_i;
    sdram_board board (
        .cpu_clk(cpu_clk), .on(big_ram), .mem_clk(mem_clk), .sdram_rst(sdram_rst),
        .sd_clk(sd_clk), .sd_cke(sd_cke), .sd_cs_n(sd_cs_n), .sd_ras_n(sd_ras_n), .sd_cas_n(sd_cas_n), .sd_we_n(sd_we_n),
        .ba(sd_ba), .a(sd_a), .dqm(sd_dqm), .dq_o(sd_dq_o), .dq_oe_n(sd_dq_oe_n), .dq_i(sd_dq_i)
    );

    reg qnice_clk = 0;  initial begin #3.3; forever #10 qnice_clk = ~qnice_clk; end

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

    reg c02;            // +C02: the 65C02 instead of the 65C816
    initial c02 = $test$plusargs("C02");
    x16_machine #(.SDRAM_ODDR(0)) dut (
        .cpu_65c02(c02),
        .cart_tab_we(1'b0), .cart_tab_bank(8'd0), .cart_tab_data(2'd0), .cart_ld_req(1'b0), .cart_ld_addr(23'd0), .cart_ld_data(8'd0), .cart_ld_ack(),
        .ram_2mb(big_ram), .mem_clk(mem_clk), .sdram_rst(sdram_rst), .sdram_init_done(init_done),
        .sdram_clk(sd_clk), .sdram_cke(sd_cke), .sdram_cs_n(sd_cs_n), .sdram_ras_n(sd_ras_n), .sdram_cas_n(sd_cas_n), .sdram_we_n(sd_we_n),
        .sdram_ba(sd_ba), .sdram_a(sd_a), .sdram_dqm(sd_dqm), .sdram_dq_o(sd_dq_o), .sdram_dq_oe_n(sd_dq_oe_n), .sdram_dq_i(sd_dq_i),
        .cpu_clk(cpu_clk), .cpu_reset_n(cpu_reset_n),
        .pix_clk(pix_clk), .pix_reset_n(pix_reset_n),
        .sd_miso(1'b1), .rom_wr_clk(1'b0), .rom_wr_en(1'b0), .rom_wr_addr(18'd0), .rom_wr_data(8'd0),
        .smc_reset_req(smc_reset_req), .smc_power_off_req(smc_power_off_req), .smc_act_led(),
        .ps2_key(ps2_key), .kbd_queue_count(), .nmi_req(1'b0), .ps2_mouse(25'd0), .ps2_mouse_wheel(8'd0), .joy1(12'd0), .joy2(12'd0), .rtc(rtc),
        .nv_we(nv_we), .nv_addr(nv_addr), .nv_wdata(nv_wdata), .nv_rdata(nv_rdata), .nv_x16_we(nv_x16_we),
        .vga_r(r), .vga_g(g), .vga_b(b), .vga_hs_n(hs_n), .vga_vs_n(vs_n), .vga_de(de),
        .audio_l(), .audio_r()
    );

    integer cycles = 0, max_cycles, every, heartbeat;

    // ---------------- CPU side: self-test codes, counters, traps ----------------
    reg  [7:0] codes [0:15];
    integer    n_codes = 0, n_irq = 0, n_vera = 0, n_ym = 0, n_same = 0;
    integer    n_ym_busy = 0, n_ym_ready = 0;       // reads of the YM2151's status, as the CPU sees it
    reg        irq_was = 1;
    reg [31:0] sum = 0;
    reg [23:0] trail [0:31];        // last opcode fetches: ROM bank, address
    integer    n_trail = 0;

    task stop(input [8*40-1:0] why);
        integer k;
        begin
            $display("cycle %0d: %0s; pc=%04x a=%04x ROM bank %02x RAM bank %02x. Last fetches (bank:pc):", cycles, why,
                     dut.cpu_pc, dut.cpu_a, dut.rom_bank_r, dut.ram_bank_r);
            for (k = 32; k > 0; k = k - 1)
                if (n_trail >= k) $write(" %02x:%04x", trail[(n_trail - k) & 31][23:16], trail[(n_trail - k) & 31][15:0]);
            $write("\n");
            $fatal(1, "tb_boot failed");
        end
    endtask

    always @(posedge cpu_clk) if (cpu_reset_n) begin
        cycles <= cycles + 1;
        irq_was <= dut.cpu_irq_n;
        if (irq_was && !dut.cpu_irq_n) n_irq = n_irq + 1;
        if (^{dut.cpu_a, dut.cpu_rwn, dut.cpu_rdy} === 1'bx) stop("unknown value on the CPU bus");
        if (smc_reset_req || smc_power_off_req)              stop("reset requested by the SMC");

        if (dut.cpu_rdy && !dut.cpu_rwn) begin
            sum <= {sum[30:0], sum[31]} ^ {8'd0, dut.cpu_a, dut.cpu_do};
            if (dut.vera_cs) n_vera = n_vera + 1;
            if (dut.ym_cs)   n_ym   = n_ym + 1;
            if (dut.cpu_a == 16'h9FFF) begin
                $display("cycle %0d: self-test code %02x", cycles, dut.cpu_do);
                if (n_codes < 16) codes[n_codes] = dut.cpu_do;
                n_codes = n_codes + 1;
                if (dut.cpu_do[7]) stop("the self-test reports a fault");
            end
        end

        if (dut.cpu_rdy && dut.cpu_rwn && dut.ym_cs)
            if (dut.cpu_di[7]) n_ym_busy = n_ym_busy + 1; else n_ym_ready = n_ym_ready + 1;

        if (dut.cpu_rdy && dut.cpu_sync) begin
            trail[n_trail & 31] = {dut.rom_bank_r, dut.cpu_a};
            n_trail = n_trail + 1;
            // unused ROM is filled with $AA, missing banks read $FF, cleared RAM holds $00
            if (dut.cpu_di == 8'hAA || dut.cpu_di == 8'hFF || dut.cpu_di == 8'h00) n_same = n_same + 1;
            else                                                                   n_same = 0;
            if (n_same == 8)                                    stop("runaway code: 8 filler opcodes in a row");
            if (dut.kernal_cs && dut.effective_rom_bank == 5)   stop("crash: the ROM entered its monitor");
        end

        if (cycles != 0 && cycles % heartbeat == 0)
            $display("cycle %0d: pc=%04x ROM bank %02x, %0d IRQs, writes: %0d VERA, %0d YM2151, checksum %08x",
                     cycles, dut.cpu_pc, dut.rom_bank_r, n_irq, n_vera, n_ym, sum);
    end

    // ---------------- Video side: frame files ----------------
    integer frame = 0, fd = 0, final_number = 0;
    integer n_pixels = 0, n_blue = 0, n_red = 0, n_white = 0, n_black = 0;    // in the final frame
    reg     final_frame = 0;        // write the next complete frame
    reg     final_done = 0;
    reg     final_open = 0;
    reg     vs_was = 1, de_was = 0;
    always @(posedge pix_clk) begin
        vs_was <= vs_n;
        de_was <= de;
        if (pix_reset_n && vs_was && !vs_n) begin                       // start of the vertical sync
            if (fd != 0) begin
                $fclose(fd);
                if (final_open) final_done <= 1;
            end
            fd = 0;
            frame = frame + 1;
            if ((final_frame && !final_open) || (every != 0 && frame % every == 0)) begin
                fd = $fopen($sformatf("%s%03d.txt", frame_name, frame), "w");
                if (final_frame) begin final_open <= 1; final_number = frame; end
            end
        end
        if (fd != 0) begin
            if (de) begin
                $fwrite(fd, "%h%h%h%h%h%h", r, r, g, g, b, b);
                if (final_open && !final_done) begin
                    n_pixels = n_pixels + 1;
                    if ({r, g, b} === 12'h00A) n_blue  = n_blue + 1;
                    if ({r, g, b} === 12'h800) n_red   = n_red + 1;
                    if ({r, g, b} === 12'hFFF) n_white = n_white + 1;
                    if ({r, g, b} === 12'h000) n_black = n_black + 1;
                end
            end
            else if (de_was) $fwrite(fd, "\n");
        end
    end

    // ---------------- Text screen in VERA's memory ----------------
    // $1B000: 128 columns, 2 bytes each (screen code, colour); $10000-$1FFFF is main_ram's second half
    function [7:0] screen_code(input integer row, input integer col);
        reg [13:0] a;
        begin
            a = 14'h2C00 + row * 64 + col / 2;
            screen_code = col % 2 == 0 ? {dut.u_vera.vram_if.main_ram.blk32_n1[a], dut.u_vera.vram_if.main_ram.blk32_n0[a]}
                                       : {dut.u_vera.vram_if.main_ram.blk32_n5[a], dut.u_vera.vram_if.main_ram.blk32_n4[a]};
        end
    endfunction

    function [7:0] ascii(input integer row, input integer col);
        reg [7:0] c;
        begin
            c = screen_code(row, col);
            ascii = (c >= 1 && c <= 26) ? c + 8'd64 : (c >= 32 && c < 64) ? c : 8'h7E;   // ~ = graphics
        end
    endfunction

    // Is `text` (n characters) somewhere on the screen?
    function on_screen(input [8*16-1:0] text, input integer n);
        integer row, col, k;
        reg     same;
        begin
            on_screen = 0;
            for (row = 0; row < 60; row = row + 1)
                for (col = 0; col <= 80 - n; col = col + 1) begin
                    same = 1;
                    for (k = 0; k < n && same; k = k + 1)
                        if (ascii(row, col + k) !== text[8 * (n - 1 - k) +: 8]) same = 0;
                    if (same) on_screen = 1;
                end
        end
    endfunction

    // One keyboard event, then a frame for the ROM to fetch it
    task key(input pressed, input [7:0] code);
        begin
            @(negedge cpu_clk) ps2_key = {~ps2_key[10], pressed, 1'b0, code};
            @(negedge vs_n);
        end
    endtask

    // ---------------- Sequence ----------------
    // kernal/drivers/x16/screen.s: active profile, then mode, DC_VIDEO, HSCALE, VSCALE, border, HSTART, HSTOP, VSTART, VSTOP, colour, keyboard
    reg  [7:0] settings [0:88];
    reg  [7:0] cksum;
    reg [15:0] w;
    task check_settings;
        integer n;
        begin
            repeat (5000) @(posedge cpu_clk);
            q_get(CHANGED, w);
            if (w != (part == 3 ? 0 : 1)) $fatal(1, "settings: changed reads %04h", w);
            cksum = 0;
            for (n = 0; n < 89; n = n + 1) begin
                q_get(28'(n), w);
                if (n >= 57 && n < 88) cksum = cksum + w[7:0];
                if (part == 3 && w != settings[n]) $fatal(1, "settings: byte %0d reads %02h, loaded %02h", n, w, settings[n]);
                if (part != 3 && n == 67 && w != 8'h61) $fatal(1, "settings: default colour %02h, the ROM has 61", w);
            end
            if (w[7:0] != cksum) $fatal(1, "settings: checksum %02h, expected %02h", w, cksum);
        end
    endtask

    integer   i, j, rom, got, irq_per_5;
    reg [7:0] image [0:262143];
    initial begin
        if (!$value$plusargs("CYCLES=%d", max_cycles)) max_cycles = 0;
        if (!$value$plusargs("EVERY=%d", every))       every = 0;
        heartbeat = max_cycles != 0 ? 100000 : 1000000;

        // block RAM is zero after configuration
        for (i = 0; i < 40704;  i = i + 1) dut.u_lowram.mem[i]  = 8'h00;
        for (i = 0; i < 524288; i = i + 1) dut.u_bankram.mem[i] = 8'h00;
        for (i = 0; i < 16384;  i = i + 1) begin
            dut.u_vera.vram_if.main_ram.blk10_n0[i] = 0; dut.u_vera.vram_if.main_ram.blk32_n0[i] = 0;
            dut.u_vera.vram_if.main_ram.blk10_n1[i] = 0; dut.u_vera.vram_if.main_ram.blk32_n1[i] = 0;
            dut.u_vera.vram_if.main_ram.blk10_n2[i] = 0; dut.u_vera.vram_if.main_ram.blk32_n2[i] = 0;
            dut.u_vera.vram_if.main_ram.blk10_n3[i] = 0; dut.u_vera.vram_if.main_ram.blk32_n3[i] = 0;
            dut.u_vera.vram_if.main_ram.blk10_n4[i] = 0; dut.u_vera.vram_if.main_ram.blk32_n4[i] = 0;
            dut.u_vera.vram_if.main_ram.blk10_n5[i] = 0; dut.u_vera.vram_if.main_ram.blk32_n5[i] = 0;
            dut.u_vera.vram_if.main_ram.blk10_n6[i] = 0; dut.u_vera.vram_if.main_ram.blk32_n6[i] = 0;
            dut.u_vera.vram_if.main_ram.blk10_n7[i] = 0; dut.u_vera.vram_if.main_ram.blk32_n7[i] = 0;
        end
        rom = $fopen("rom.bin", "rb");
        if (rom == 0) $fatal(1, "cannot open rom.bin");
        got = $fread(image, rom);
        $fclose(rom);
        if (got != 262144) $fatal(1, "rom.bin: %0d bytes read, 262144 expected", got);
        for (i = 0; i < 262144; i = i + 1) dut.u_rom.mem[i] = image[i];

        if (part == 3) begin
            for (i = 0; i < 89; i = i + 1) settings[i] = 0;
            {settings[58], settings[59], settings[60], settings[61], settings[62], settings[63]} = 48'h03_21_40_40_00_00;
            {settings[64], settings[65], settings[66], settings[67]} = 32'hA0_00_F0_21;
            for (i = 57; i < 88; i = i + 1) settings[88] = settings[88] + settings[i];
            for (i = 0; i < 89; i = i + 1) q_write(28'(i), {8'd0, settings[i]});
        end
        if (big_ram) begin wait (init_done); end
        // As x16_reset.vhd: pixel side first, CPU 2 us later. 100 cycles: VERA's own power-on reset (5 us) is over
        repeat (100) @(posedge cpu_clk);
        @(negedge pix_clk) pix_reset_n = 1;
        repeat (16) @(posedge cpu_clk);
        // 2026-07-05, 21:58:40, a Sunday (6 for M2M). Before the reset ends, and the toggle never changes again
        @(negedge cpu_clk) rtc = {1'b1, 8'h40, 8'h06, 8'h26, 8'h07, 8'h05, 8'h21, 8'h58, 8'h40};
        repeat (16) @(posedge cpu_clk);
        @(negedge cpu_clk) cpu_reset_n = 1;

        if (max_cycles != 0) begin
            while (cycles < max_cycles) @(posedge cpu_clk);
            $display("tb_boot: stopped after %0d cycles, boot not checked", cycles);
            $finish;
        end

        i = 0;
        while (i == 0) begin
            @(negedge vs_n);
            if (on_screen("READY.", 6)) i = 1;
            if (cycles > 12_000_000) stop("no READY. on the screen");
        end
        $display("cycle %0d, frame %0d: READY. is on the screen", cycles, frame);
        // at the prompt the ROM takes one interrupt per frame, for the keyboard and the cursor
        j = n_irq;
        repeat (5) @(negedge vs_n);
        irq_per_5 = n_irq - j;
        final_frame = 1;                                 // the prompt as the user will see it: before typing
        while (!final_done) @(posedge pix_clk);

        if (c02 || part == 3) while (cycles < (part == 3 ? 6_000_000 : 9_000_000)) @(posedge cpu_clk);         // they are quicker: 215840 would also be a clock that stands still
        // ?DA$,TI$ and Return: keyboard bridge, SMC, I2C through VIA 1, RTC
        key(1, 8'h12); key(1, 8'h4A); key(0, 8'h4A); key(0, 8'h12);      // shift + /
        key(1, 8'h23); key(0, 8'h23); key(1, 8'h1C); key(0, 8'h1C);      // D A
        key(1, 8'h12); key(1, 8'h25); key(0, 8'h25); key(0, 8'h12);      // shift + 4
        key(1, 8'h41); key(0, 8'h41);                                    // ,
        key(1, 8'h2C); key(0, 8'h2C); key(1, 8'h43); key(0, 8'h43);      // T I
        key(1, 8'h12); key(1, 8'h25); key(0, 8'h25); key(0, 8'h12);      // shift + 4
        key(1, 8'h5A); key(0, 8'h5A);
        repeat (3) @(negedge vs_n);

        for (i = 0; i < 14; i = i + 1) begin
            $write("|");
            for (j = 0; j < 80; j = j + 1) $write("%c", ascii(i, j));
            $write("|\n");
        end
        $display("%0d IRQs, writes: %0d VERA, %0d YM2151; YM2151 status reads: %0d busy, %0d ready",
                 n_irq, n_vera, n_ym, n_ym_busy, n_ym_ready);

        if (n_codes != 3 || codes[0] !== 8'h20 || codes[1] !== 8'h30 || codes[2] !== 8'h01)
            $fatal(1, "self-test codes: expected 20 30 01, got %0d codes", n_codes);
        if (big_ram ? !on_screen("2048K HIGH RAM", 14) : !on_screen("512K HIGH RAM", 13))
            $fatal(1, "the banner does not show %s", size);
        if (irq_per_5 != 5)                  $fatal(1, "%0d interrupts in 5 frames", irq_per_5);
        if (!on_screen("?DA$,TI$", 8))       $fatal(1, "the typed text is not on the screen");
        if (!on_screen("20260705", 8))       $fatal(1, "DA$ is not the date given to the RTC");
        // set at 40 seconds; the boot and the typing take 1 to 3 seconds
        if (!on_screen("215841", 6) && !on_screen("215842", 6) && !on_screen("215843", 6))
            $fatal(1, "TI$ is not the time given to the RTC plus 1 to 3 seconds");
        if (n_ym_busy == 0 || n_ym_ready == 0) $fatal(1, "YM2151 status never busy or never ready");
        check_settings;
        // the prompt: white on blue over the whole picture, nothing black (missing palette, lost pixels)
        if (n_pixels != 640 * 480 || (part == 3 ? n_red < 280000 || n_blue > 3000 : n_blue < 300000 || n_red > 3000) || n_white < 1000 || n_black != 0)
            $fatal(1, "final frame: %0d pixels, %0d blue, %0d red, %0d white, %0d black", n_pixels, n_blue, n_red, n_white, n_black);
        $display("tb_boot: passed, %s, picture in %s%03d.txt", size, frame_name, final_number);
        $finish;
    end
endmodule
