// SD card with the real X16 ROM: BASIC's disk commands -> KERNAL, DOS and FAT32 of the ROM -> VERA's SPI -> sim/models/sd_card.sv.
//
// Run: scripts/sim.sh tb dos [+PART=n] [+RAM2M] [+FAULT=n] [+SHOW] [+VERBOSE]      (+SHOW: the screen after each command; +VERBOSE: the card's commands)
// 512 KB of RAM; with +RAM2M, and always in parts 15 to 19, 2 MB: RAM banks 64-255 in the SDRAM (controller and chip model).
//
//   Part  1     DOS"$" lists every file; LOAD, RUN; a missing file; fast mode on and off
//   Part  2     BLOAD of 70000 bytes, compared in RAM; speed
//   Part  3     the same after DOS"U0>B3" (fast mode), and a fragmented file
//   Part  4     SAVE, LOAD, BSAVE with a card that answers late and stays busy for 2 ms; date of the saved files
//   Part  5     the same in fast mode, with the normal card
//   Part  6     no card, then a card put in, then another card, then none
//   Part  7-9   X16 reset in the middle of a sector read, of a fast sector read, of a sector write; then DOS"$" and LOAD
//   Part 10     AUTOBOOT.X16, saved by the X16, runs after a reset
//   Part 11     a subfolder; the fragmented file and the one with a long name in normal mode
//   Part 12     CHECK.PRG finds BIG.BIN good, twice; BSAVE of a whole bank
//   Part 13     the same in fast mode, once
//   Part 14     CHECK.PRG, fast mode, finds another file bad
//   Part 15     2 MB: BLOAD of 70000 bytes across banks 63 and 64 (block RAM and SDRAM); BSAVE of banks 63 and 64
//   Part 16     the same in fast mode, from bank 62 on; BSAVE of bank 66
//   Part 17     RAMTEST.PRG, banks 62 to 66 and a short pause: two passes without a wrong byte, a key stops it, BASIC goes on; +FULL: banks 1 to 255,
//               one pass (28 min)
//   Part 18     RAMTEST.PRG finds one byte changed in the SDRAM between writing and reading: bank, address and both values
//   Part 19     RAMTEST.PRG finds a stuck address pin of the SDRAM
//   Part 20     RAMTEST.PRG counts more than 9 passes
//   Part 21     VERA's FX left on by a program ($48, as BUTTERFLY.PRG does; then every bit): the X16 still starts after a reset
//
// Parts 4, 5, 10, 12, 13, 15 and 16 write the card to sd-out<part>.img, all but 10 also the files expected in it to sd-out<part>@<name>: scripts/sim.sh
// checks them. After part 9 the file system is not checked: a file was cut off.
// Always checked: no transfer is lost, no poll of $9F3F comes before the busy bit rises, no byte is read before it is complete;
// SCK is 390.6 kHz while the slow bit is set and 12.5 MHz otherwise; the card model's own rules (its header).
//
// +FAULT=n (use +PART=1) must end in $fatal: 1 slow bit stuck at 1, 2 stuck at 0, 3 chip select inverted, 4 MISO one bit late.
// Not run in xsim: too slow.
//
// sim-rom: rom.bin
// sim-sd: sd.img sd2.img
// sim-parts: 21
// sim-deps: @x16 sim/models/sd_card.sv sim/models/sdram_chip.sv sim/models/sdram_board.sv
`timescale 1ns/1ps
module tb_dos;
    reg cpu_clk = 0;    always #62.5 cpu_clk = ~cpu_clk;
    reg pix_clk = 0;    always #20   pix_clk = ~pix_clk;
    reg cpu_reset_n = 0;
    reg pix_reset_n = 0;
    reg [64:0] rtc = 0;
    wire vs_n;

    // ---------------- X16 and card ----------------
    integer fault = 0;
    wire    cs_n, sck, mosi, card_miso;
    reg     bit_held = 1, miso_late = 1;
    always @(posedge sck) bit_held = card_miso;
    always @(negedge sck) miso_late <= #10 bit_held;

    sd_card card (.cs_n(cs_n ^ (fault == 3)), .sck(sck), .mosi(mosi), .miso(card_miso));

    // ---------------- RAM size ----------------
    reg big_ram = 0;
    reg stuck = 0;                                              // address pin 0 of the chip stays 0
    wire        mem_clk, sdram_rst, init_done, sd_clk, sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n;
    wire  [1:0] sd_ba, sd_dqm;
    wire [12:0] sd_a;
    wire [15:0] sd_dq_o, sd_dq_oe_n, sd_dq_i;
    sdram_board board (
        .cpu_clk(cpu_clk), .on(big_ram), .mem_clk(mem_clk), .sdram_rst(sdram_rst),
        .sd_clk(sd_clk), .sd_cke(sd_cke), .sd_cs_n(sd_cs_n), .sd_ras_n(sd_ras_n), .sd_cas_n(sd_cas_n), .sd_we_n(sd_we_n),
        .ba(sd_ba), .a({sd_a[12:1], sd_a[0] & ~stuck}), .dqm(sd_dqm), .dq_o(sd_dq_o), .dq_oe_n(sd_dq_oe_n), .dq_i(sd_dq_i)
    );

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
        .rom_wr_clk(1'b0), .rom_wr_en(1'b0), .rom_wr_addr(18'd0), .rom_wr_data(8'd0),
        .smc_reset_req(), .smc_power_off_req(), .smc_act_led(),
        .ps2_key(11'd0), .kbd_queue_count(), .nmi_req(1'b0),
        .ps2_mouse(25'd0), .ps2_mouse_wheel(8'd0), .joy1(12'd0), .joy2(12'd0), .rtc(rtc),
        .sd_cs_n(cs_n), .sd_sck(sck), .sd_mosi(mosi), .sd_miso(fault == 4 ? miso_late : card_miso),
        .vga_r(), .vga_g(), .vga_b(), .vga_hs_n(), .vga_vs_n(vs_n), .vga_de(), .audio_l(), .audio_r()
    );

    // ---------------- SPI registers as the CPU uses them ----------------
    wire     busy   = dut.u_vera.spi_busy;
    wire     autotx = dut.u_vera.spi_autotx_r;
    wire     slow   = dut.u_vera.spi_slow_r;
    reg      pending = 0, polled = 1, last_auto = 0;
    realtime t_req = 0, t_rise = 0, t_fall = 0;
    real     rise_min = 1e9, rise_max = 0, poll_min = 1e9, auto_min = 1e9, write_min = 1e9;
    integer  n_transfers = 0, n_auto = 0;

    always @(posedge busy) begin
        t_rise = $realtime; polled = 0; n_transfers = n_transfers + 1;
        if (pending) begin
            if (t_rise - t_req < rise_min) rise_min = t_rise - t_req;
            if (t_rise - t_req > rise_max) rise_max = t_rise - t_req;
        end
        pending = 0;
    end
    always @(negedge busy) t_fall = $realtime;

    // The clock edge that ends a CPU cycle and takes the data
    always @(posedge cpu_clk) begin
        if (!cpu_reset_n) begin pending = 0; last_auto = 0; end
        else if (dut.vera_cs && dut.cpu_rdy && dut.cpu_a[4:0] == 5'h1F && dut.cpu_rwn) begin
            if (pending) $fatal(1, "$9F3F polled before the busy bit rose");
            if (!polled && $realtime - t_rise < poll_min) poll_min = $realtime - t_rise;
            polled = 1;
        end else if (dut.vera_cs && dut.cpu_rdy && dut.cpu_a[4:0] == 5'h1E) begin
            if (busy || pending) $fatal(1, "$9F3E %s during a transfer", dut.cpu_rwn ? "read" : "written");
            if (!dut.cpu_rwn && !polled && $realtime - t_fall < write_min) write_min = $realtime - t_fall;
            if (dut.cpu_rwn && autotx) begin
                if (last_auto && $realtime - t_fall < auto_min) auto_min = $realtime - t_fall;
                n_auto = n_auto + 1;
            end
            last_auto = dut.cpu_rwn && autotx;
            if (!dut.cpu_rwn || autotx) begin pending = 1; t_req = $realtime; end
        end
    end

    // SCK: rising edge to rising edge inside a byte
    realtime t_sck = 0;
    integer  n_sck [0:1];
    initial begin n_sck[0] = 0; n_sck[1] = 0; end
    always @(posedge busy) t_sck = 0;
    always @(posedge sck) begin : clock
        real period;
        period = $realtime - t_sck;
        if (t_sck != 0) begin
            n_sck[slow] = n_sck[slow] + 1;
            if (period < (slow ? 2559.0 : 79.0) || period > (slow ? 2561.0 : 81.0)) $fatal(1, "SCK period %0.1f ns, slow bit = %0d", period, slow);
        end
        t_sck = $realtime;
    end

    // ---------------- Screen and KERNAL's keyboard buffer (from tb_pad) ----------------
    function [7:0] screen_code(input integer row, input integer col);
        reg [13:0] a;
        begin
            a = 14'h2C00 + row * 64 + col / 2;
            screen_code = col % 2 == 0 ? {dut.u_vera.vram_if.main_ram.blk32_n1[a], dut.u_vera.vram_if.main_ram.blk32_n0[a]}
                                       : {dut.u_vera.vram_if.main_ram.blk32_n5[a], dut.u_vera.vram_if.main_ram.blk32_n4[a]};
        end
    endfunction
    // Reverse video counts as normal: the disk's name is shown in it
    function integer rows_with(input string s, input integer last_col);     // rows with s, starting in column 0 to last_col
        integer row, col, k;
        reg     same, found;
        reg [7:0] c;
        begin
            rows_with = 0;
            for (row = 0; row < 60; row = row + 1) begin
                found = 0;
                for (col = 0; col <= last_col && !found; col = col + 1) begin
                    same = 1;
                    for (k = 0; k < s.len() && same; k = k + 1) begin
                        c = s[k];
                        if ((screen_code(row, col + k) & 8'h7F) !== (c >= 8'h40 ? c - 8'h40 : c)) same = 0;
                    end
                    found = same;
                end
                if (found) rows_with = rows_with + 1;
            end
        end
    endfunction
    task show;
        integer row, col;
        reg [7:0] c;
        for (row = 0; row < 40; row = row + 1) begin
            for (col = 0; col < 80; col = col + 1) begin
                c = screen_code(row, col) & 8'h7F;
                $write("%c", c < 32 ? c + 8'd64 : c < 64 ? c : c < 8'h5B ? c + 8'd32 : 8'h20);     // shifted letters: small
            end
            $write("\n");
        end
    endtask
    task expect_text(input string s);
        if (rows_with(s, 80 - s.len()) == 0) begin show; $fatal(1, "not on the screen: %s", s); end
    endtask
    task expect_no(input string s);
        if (rows_with(s, 80 - s.len()) != 0) begin show; $fatal(1, "should not be on the screen: %s", s); end
    endtask

    localparam integer KEYD = 19'h00800, NDX = 19'h0080A;       // KERNAL R49: keyd = $A800, ndx = $A80A in RAM bank 0
    task wait_buffer;
        integer t;
        begin
            t = 0;
            while (dut.u_bankram.mem[NDX] != 0) begin
                repeat (100) @(negedge cpu_clk);
                t = t + 1;
                if (t > 400_000) begin show; $fatal(1, "BASIC does not read the keyboard buffer"); end   // 5 s
            end
        end
    endtask
    task enter(input string s);                                 // a line and RETURN; the buffer holds 10 characters
        integer k;
        for (k = 0; k <= s.len(); k = k + 1) begin
            if (k % 8 == 0) wait_buffer;
            @(negedge cpu_clk);
            dut.u_bankram.mem[KEYD + k % 8] = k == s.len() ? 8'h0D : s[k];
            if (k % 8 == 7 || k == s.len()) dut.u_bankram.mem[NDX] = k % 8 + 1;
        end
    endtask
    task wait_ready(input integer seconds);                     // the screen has been cleared, then READY.
        integer t;
        begin
            t = 0;
            while (rows_with("READY.", 0) != 0 || t == 0) begin
                repeat (400) @(negedge cpu_clk);
                t = t + 1;
                if (t > 40_000) begin show; $fatal(1, "the screen was not cleared"); end
            end
            t = 0;
            while (rows_with("READY.", 0) == 0) begin
                repeat (800) @(negedge cpu_clk);
                t = t + 1;
                if (t > seconds * 10_000) begin show; $fatal(1, "no READY."); end
            end
            repeat (2) @(negedge vs_n);
            if ($test$plusargs("SHOW")) show;
        end
    endtask
    task start(input string s); enter({"CLS:", s}); endtask
    task command(input string s);
        begin
            $display("%0d ms: %s", $rtoi($realtime / 1.0e6), s);
            $fflush;
            start(s);
            wait_ready(10);
        end
    endtask
    task good(input string s); begin command(s); expect_no("ERROR"); end endtask

    // ---------------- Expected files ----------------
    function [7:0] big(input integer i);  big = (i % 256) * (1 + 2 * (i / 65536)) + 37 * (i / 256); endfunction      // scripts/mk-sd-image.sh
    localparam integer BANK1 = 8192;
    task compare_ram(input string what, input integer base, input integer bytes, input integer plus);
        integer i;
        begin
            for (i = 0; i < bytes; i = i + 1)
                if (dut.u_bankram.mem[base + i] !== ((big(i) + plus) & 8'hFF))
                    $fatal(1, "%s: byte %0d is %02h, expected %02h", what, i, dut.u_bankram.mem[base + i], (big(i) + plus) & 8'hFF);
            if (dut.u_bankram.mem[base + bytes] !== 8'h00) $fatal(1, "%s: more than %0d bytes loaded", what, bytes);
            $display("%s: %0d bytes identical in RAM", what, bytes);
        end
    endtask
    // The same for BIG.BIN from any bank on, in block RAM or SDRAM
    task load_high(input integer bank);
        integer   n;
        reg [7:0] got_byte, want_byte;
        begin
            for (n = bank * 8192; n < (bank + 9) * 8192; n = n + 1)
                if (n < 524288) dut.u_bankram.mem[n] = 8'h00; else board.put(n, 8'h00);
            good($sformatf("BLOAD\"BIG.BIN\",8,%0d,$A000", bank));
            for (n = 0; n < 9 * 8192; n = n + 1) begin
                got_byte = bank * 8192 + n < 524288 ? dut.u_bankram.mem[bank * 8192 + n] : board.get(bank * 8192 + n);
                want_byte = n < 70000 ? big(n) : 8'h00;
                if (got_byte !== want_byte)
                    $fatal(1, "BIG.BIN from bank %0d: byte %0d is %02h, expected %02h", bank, n, got_byte, want_byte);
            end
            $display("BIG.BIN from bank %0d: 70000 bytes identical in RAM", bank);
        end
    endtask
    task clear_banks; integer i; for (i = BANK1; i < 12 * 8192; i = i + 1) dut.u_bankram.mem[i] = 8'h00; endtask

    // BLOAD of BIG.BIN: speed from the end of the first sector read to the end of the last, FAT and directory included
    task load_big(input string mode);
        realtime t0, t1;
        integer  n0;
        begin
            clear_banks;
            n0 = card.n_reads;
            fork : watch
                begin
                    @(card.n_reads) t0 = $realtime;
                    forever @(card.n_reads) t1 = $realtime;
                end
                good("BLOAD\"BIG.BIN\",8,1,$A000");
            join_any
            disable watch;
            compare_ram("BIG.BIN", BANK1, 70000, 0);
            $display("MEASURED %s: BIG.BIN %0.1f KB/s, %0d sectors read in %0.0f ms", mode, 70000 / 1024.0 / ((t1 - t0) / 1.0e9), card.n_reads - n0,
                     (t1 - t0) / 1.0e6);
        end
    endtask

    task load_frag;
        begin
            clear_banks;
            good("BLOAD\"FRAG.BIN\",8,2,$A000");
            compare_ram("FRAG.BIN", 2 * 8192, 5000, 1);
        end
    endtask

    // The program in BASIC's memory is saved, deleted, loaded and run. BSAVE of 6144 bytes: 12 clusters
    task save_and_load(input string image);
        integer f, i, n0;
        begin
            n0 = card.n_writes;
            enter("NEW");
            enter("10 PRINT\"SAVED ON THE X16\"");
            enter("20 PRINT 12*12");
            good("SAVE\"SAVED.PRG\"");
            if (card.n_writes == n0) $fatal(1, "SAVE wrote nothing");
            for (i = 0; i < 6144; i = i + 1) dut.u_bankram.mem[5 * 8192 + 256 + i] = big(i + 1000);
            good("BSAVE\"OUT.BIN\",8,5,$A100,$B900");
            good("NEW:LIST");
            expect_no("SAVED ON");
            good("LOAD\"SAVED.PRG\"");
            good("RUN");
            expect_text("SAVED ON THE X16");
            expect_text("144");
            check_dates;
            card.write_image({image, ".img"});
            f = $fopen({image, "@SAVED.PRG"}, "wb");            // tokenised as in scripts/mk-sd-image.sh
            put_program(f);
            f = $fopen({image, "@OUT.BIN"}, "wb");
            for (i = 0; i < 6144; i = i + 1) $fwrite(f, "%c", big(i + 1000));
            $fclose(f);
        end
    endtask
    task run_check(input string times);                         // CHECK.PRG asks how many times
        begin
            start("RUN");
            enter(times);
            wait_ready(20);
        end
    endtask
    // RAMTEST.PRG with other banks and another pause than its own; `shown` must appear within `seconds`
    task ramtest(input integer first, input integer last, input integer pause);
        begin
            good("LOAD\"RAMTEST.PRG\"");
            good($sformatf("POKE2061,%0d:POKE2062,%0d:POKE2063,%0d", first, last, pause));
            enter("RUN");
        end
    endtask
    task wait_text(input string shown, input integer seconds);
        integer t;
        begin
            t = 0;
            while (rows_with(shown, 0) == 0) begin
                repeat (800) @(negedge cpu_clk);
                t = t + 1;
                if (t > seconds * 10_000) begin show; $fatal(1, "not shown: %s", shown); end
            end
        end
    endtask
    task press_key;                                             // any key: stops RAMTEST
        begin
            @(negedge cpu_clk) dut.u_bankram.mem[KEYD] = "X";
            dut.u_bankram.mem[NDX] = 1;
            wait_text("STOPPED", 2);
            wait_text("READY.", 2);
            if ($test$plusargs("SHOW")) show;
        end
    endtask
    task put_bank(input string name, input integer bank);       // BIG.BIN's bytes of this RAM bank
        integer f, i;
        begin
            f = $fopen(name, "wb");
            for (i = 0; i < 8192; i = i + 1) $fwrite(f, "%c", big((bank - 1) * 8192 + i));
            $fclose(f);
        end
    endtask
    task put_program(input integer f);                          // the two lines above
        reg [8*50-1:0] p;
        integer        i, n;
        begin
            // $0801: next line $0819, 10, PRINT "..."; $0819: next line $0825, 20, PRINT 12*12
            n = 40;
            p = {16'h0108, 16'h1908, 16'h0A00, 8'h99, "\"SAVED ON THE X16\"", 8'h00,
                 16'h2508, 16'h1400, 8'h99, " 12", 8'hAC, "12", 8'h00, 16'h0000};
            for (i = n - 1; i >= 0; i = i - 1) $fwrite(f, "%c", p[8 * i +: 8]);
            $fclose(f);
        end
    endtask
    // The date in the directory entries on the card: 2026-12-27, 14:35 or a little later. The ROM gives every new file a short name of
    // the form 00001234~5~ (fat32.s, create_shortname); the real name is in the long name's entries
    task check_dates;
        integer         s, i;
        reg     [255:0] e;
        integer         found;
        begin
            found = 0;
            if (card.written.first(s)) do
                for (i = 0; i < 16; i = i + 1) begin
                    e = card.written[s][4095 - 256 * i -: 256];
                    if (e[191 -: 8] == "~" && e[175 -: 8] == "~") begin
                        found = found + 1;
                        // little-endian: time at byte 22, date at byte 24
                        if ({e[55:48], e[63:56]} != {7'd46, 4'd12, 5'd27}) $fatal(1, "date of the saved file: %02h%02h", e[55:48], e[63:56]);
                        if (e[71:67] != 14 || {e[66:64], e[79:77]} < 35 || {e[66:64], e[79:77]} > 36)
                            $fatal(1, "time of the saved file: %0d:%0d", e[71:67], {e[66:64], e[79:77]});
                        $display("saved file: 2026-12-27 %0d:%0d", e[71:67], {e[66:64], e[79:77]});
                    end
                end
            while (card.written.next(s));
            if (found != 2) $fatal(1, "%0d directory entries of saved files, 2 expected", found);
        end
    endtask

    // ---------------- Reset ----------------
    task leave_reset;                                           // x16_reset.vhd's order: the CPU leaves last
        begin
            @(negedge pix_clk) pix_reset_n = 1;
            repeat (16) @(posedge cpu_clk);
            @(negedge cpu_clk) cpu_reset_n = 1;
        end
    endtask
    task reset_now;
        begin
            @(negedge cpu_clk) begin cpu_reset_n = 0; pix_reset_n = 0; end
            repeat (100) @(posedge cpu_clk);
            leave_reset;
        end
    endtask
    task list_after_reset(input string what);
        begin
            $display("%0d ms: reset during %s", $rtoi($realtime / 1.0e6), what);
            if (cs_n) $fatal(1, "the card was not selected: the reset came at the wrong time");
            reset_now;
            wait_ready(5);
            good("DOS\"$\"");
            expect_text("BIG.BIN");
            good("LOAD\"HELLO.PRG\"");
            good("RUN");
            expect_text("HELLO FROM SD");
        end
    endtask

    // ---------------- Sequence ----------------
    integer   i, rom, got, part;
    reg [7:0] got_byte;
    string    line;
    reg [7:0] image [0:262143];
    localparam [8*6-1:0] image_text = "A FILE";
    initial begin
        if (!$value$plusargs("PART=%d", part)) $fatal(1, "+PART=1 to 19");
        big_ram = part >= 15 || $test$plusargs("RAM2M") != 0;
        if ($value$plusargs("FAULT=%d", fault)) $display("fault %0d", fault);
        card.verbose = $test$plusargs("VERBOSE") != 0;
        if (fault == 1) force dut.u_vera.spictrl.slow = 1'b1;
        if (fault == 2) force dut.u_vera.spictrl.slow = 1'b0;
        for (i = 0; i < 40704;  i = i + 1) dut.u_lowram.mem[i]  = 8'h00;
        for (i = 0; i < 524288; i = i + 1) dut.u_bankram.mem[i] = 8'h00;
        rom = $fopen("rom.bin", "rb");
        if (rom == 0) $fatal(1, "cannot open rom.bin");
        got = $fread(image, rom);
        $fclose(rom);
        if (got != 262144) $fatal(1, "rom.bin: %0d bytes read, 262144 expected", got);
        for (i = 0; i < 262144; i = i + 1) dut.u_rom.mem[i] = image[i];
        if (part != 6) card.insert("sd.img");
        if (big_ram) begin wait (init_done); end
        repeat (100) @(posedge cpu_clk);
        leave_reset;
        @(negedge cpu_clk) rtc = {1'b1, 8'h40, 8'h00, 8'h26, 8'h12, 8'h27, 8'h14, 8'h35, 8'h20};     // Sunday 2026-12-27 14:35:20
        wait_ready(5);

        case (part)
            1: begin
                if (!card.ready) $fatal(1, "the ROM did not start the card");
                good("DOS\"$\"");
                expect_text("X16TEST");
                expect_text("\"HELLO.PRG\""); expect_text("\"BIG.BIN\""); expect_text("\"FRAG.BIN\""); expect_text("\"SUB\"");
                expect_text("\"A LONG FILE NAME FOR THE X16.TXT\"");
                good("LOAD\"HELLO.PRG\"");
                good("RUN");
                expect_text("HELLO FROM SD"); expect_text("42");
                command("LOAD\"NOTHERE\"");
                expect_text("ERROR");
                command("DOS");
                expect_text("62,");                             // DOS error 62: file not found
                good("DOS\"U0>B3\"");
                good("DOS\"U0>B0\"");
                if (n_auto != 0) $fatal(1, "fast mode before it was asked for");
                good("LOAD\"HELLO.PRG\"");
                if (n_auto != 0) $fatal(1, "still in fast mode");
            end
            2: load_big("normal mode");
            3: begin
                good("DOS\"U0>B3\"");
                load_big("fast mode");
                if (n_auto < 70000) $fatal(1, "fast mode was not used: %0d auto-tx reads", n_auto);
                load_frag;
            end
            4: begin
                card.ncr = 8; card.nac = 200; card.acmd41_n = 20; card.t_miso = 14.0; card.t_busy = 2.0e6;
                save_and_load("sd-out4");
            end
            5: begin
                good("DOS\"U0>B3\"");
                save_and_load("sd-out5");
                if (n_auto < 512 || write_min > 1.0e6) $fatal(1, "fast mode was not used");
            end
            6: begin
                command("DOS\"$\"");
                expect_no("BIG.BIN");
                command("LOAD\"HELLO.PRG\"");
                expect_text("ERROR");
                card.insert("sd.img");
                good("DOS\"$\"");
                expect_text("BIG.BIN");
                card.insert("sd2.img");
                good("DOS\"$\"");
                expect_text("X16OTHER"); expect_text("OTHER.PRG"); expect_no("BIG.BIN");
                good("LOAD\"OTHER.PRG\"");
                good("RUN");
                expect_text("ANOTHER CARD");
                card.eject;
                command("LOAD\"OTHER.PRG\"");
                expect_text("ERROR");
            end
            7: begin
                start("BLOAD\"BIG.BIN\",8,1,$A000");
                wait (card.n_reads > 60 && card.rd && card.rd_pos == 200);
                list_after_reset("a sector read");
            end
            8: begin
                good("DOS\"U0>B3\"");
                got = card.n_reads;
                start("BLOAD\"BIG.BIN\",8,1,$A000");
                wait (card.n_reads > got + 20 && card.rd && card.rd_pos == 300);
                if (!autotx) $fatal(1, "auto-tx is off");
                list_after_reset("a fast sector read");
            end
            9: begin
                start("BSAVE\"CUT.BIN\",8,1,$A000,$B000");
                wait (card.n_writes > 3 && card.wr == 2 && card.wr_pos == 250);
                list_after_reset("a sector write");
            end
            10: begin
                enter("10 PRINT\"STARTED BY ITSELF\"");
                good("SAVE\"AUTOBOOT.X16\"");
                good("NEW");
                reset_now;
                wait_ready(5);
                expect_text("STARTED BY ITSELF");
                good("DOS\"$\"");
                expect_text("AUTOBOOT.X16");
                card.write_image("sd-out10.img");
            end
            11: begin
                good("DOS\"CD:SUB\"");
                good("DOS\"$\"");
                expect_text("INSIDE.PRG"); expect_no("BIG.BIN");
                good("LOAD\"INSIDE.PRG\"");
                good("RUN");
                expect_text("INSIDE SUB");
                good("DOS\"CD:..\"");
                good("LOAD\"SUB/INSIDE.PRG\"");
                load_frag;
                good("BLOAD\"A LONG FILE NAME FOR THE X16.TXT\",8,3,$A000");
                for (i = 0; i < 6; i = i + 1)
                    if (dut.u_bankram.mem[3 * 8192 + i] !== image_text[8 * (5 - i) +: 8]) $fatal(1, "long file name: wrong contents");
            end
            12: begin
                good("LOAD\"CHECK.PRG\"");
                run_check("2");
                expect_no("ERROR"); expect_no("WRONG"); expect_text("GOOD"); expect_text("BAD LOADS: 0");
                compare_ram("BIG.BIN by CHECK.PRG", BANK1, 70000, 0);
                good("BSAVE\"COPY1.BIN\",8,1,$A000,$C000");
                card.write_image("sd-out12.img");
                put_bank("sd-out12@COPY1.BIN", 1);
            end
            13: begin
                good("LOAD\"CHECK.PRG\"");
                good("DOS\"U0>B3\"");
                run_check("1");
                expect_no("ERROR"); expect_no("WRONG"); expect_text("GOOD"); expect_text("BAD LOADS: 0");
                if (n_auto < 70000) $fatal(1, "fast mode was not used: %0d auto-tx reads", n_auto);
                compare_ram("BIG.BIN by CHECK.PRG", BANK1, 70000, 0);
                good("BSAVE\"COPY2.BIN\",8,2,$A000,$C000");
                card.write_image("sd-out13.img");
                put_bank("sd-out13@COPY2.BIN", 2);
            end
            14: begin
                good("LOAD\"CHECK.PRG\"");
                good("DOS\"U0>B3\"");
                enter("40 BLOAD\"FRAG.BIN\",8,1,$A000");
                run_check("1");
                expect_text("BANK 1 WRONG"); expect_text("BANK 9 WRONG"); expect_text("BAD LOADS: 1");
            end
            15: begin
                expect_text("2048K HIGH RAM");
                load_high(60);
                good("BSAVE\"B63.BIN\",8,63,$A000,$C000");
                good("BSAVE\"B64.BIN\",8,64,$A000,$C000");
                card.write_image("sd-out15.img");
                put_bank("sd-out15@B63.BIN", 4);                // put_bank counts from 1 = the file's first 8 KB
                put_bank("sd-out15@B64.BIN", 5);
            end
            16: begin
                expect_text("2048K HIGH RAM");
                good("DOS\"U0>B3\"");
                load_high(62);
                if (n_auto < 70000) $fatal(1, "fast mode was not used: %0d auto-tx reads", n_auto);
                good("BSAVE\"B66.BIN\",8,66,$A000,$C000");
                card.write_image("sd-out16.img");
                put_bank("sd-out16@B66.BIN", 5);
            end
            17: begin
                ramtest(62, 66, 6);
                if ($test$plusargs("FULL")) begin
                    wait_text("COMPLETE PASSES: 0", 2);
                    press_key;
                    ramtest(1, 0, 6);
                    wait_text("RAMTEST, BANKS 1 TO 255.", 2);
                    wait_text("COMPLETE PASSES: 1", 60);
                end else begin
                    wait_text("RAMTEST, BANKS 62 TO 66.", 2);
                    wait_text("WAITING", 5);
                    wait_text("COMPLETE PASSES: 2", 5);
                end
                press_key;
                expect_text("WRONG BYTES: 0 ");
                expect_no("FIRST:");
                good("PRINT 6*7");                              // BASIC and the KERNAL's bank 0 are alive
                expect_text("42");
                good("LOAD\"RAMTEST.PRG\"");
                enter("RUN");                                   // its own settings: the size the KERNAL found
                wait_text("RAMTEST, BANKS 1 TO 255.", 2);
                press_key;
            end
            18: begin
                ramtest(62, 66, 6);
                wait_text("WAITING", 5);
                got_byte = board.get(65 * 8192 + 'h1234);
                board.put(65 * 8192 + 'h1234, got_byte ^ 8'h10);
                wait_text("COMPLETE PASSES: 2", 5);
                press_key;
                expect_text("WRONG BYTES: 1 ");
                line = $sformatf("FIRST: BANK 65 ADDRESS $B234 WRITTEN $%02h READ $%02h AGAIN $%02h", got_byte, got_byte ^ 8'h10, got_byte ^ 8'h10);
                line = line.toupper();
                expect_text(line);
                // The pattern of the header: pass 2, bank 65 = fourth tested, page $B2
                if (got_byte !== ((8'h34 ^ (2 * 'h9D + 3 * 'h6B + 'h12 * 'h1D)) & 8'hFF)) $fatal(1, "pattern: %02h", got_byte);
            end
            19: begin
                stuck = 1;
                ramtest(63, 65, 6);
                wait_text("COMPLETE PASSES: 1", 5);
                press_key;
                expect_no("WRONG BYTES: 0 ");
                expect_text("FIRST: BANK 64 ADDRESS $A000");    // not bank 63, which is block RAM
            end
            20: begin                                                   // one bank: a pass takes about 50 ms
                ramtest(64, 64, 1);
                wait_text("COMPLETE PASSES: 9", 2);
                wait_text("COMPLETE PASSES: 1", 1);             // not back to 0
                wait_text("COMPLETE PASSES: 11", 1);
                press_key;
                expect_text("WRONG BYTES: 0 ");
            end
            21: begin
                for (i = 0; i < 2; i = i + 1) begin
                    enter($sformatf("POKE$9F25,4:POKE$9F29,%0d", i == 0 ? 'h48 : 'hFF));
                    wait_buffer;
                    repeat (400_000) @(negedge cpu_clk);        // 50 ms
                    if (!dut.u_vera.fx_cache_write_enabled) $fatal(1, "FX was not switched on");
                    reset_now;
                    wait_ready(5);
                    expect_text("COMMANDER X16 BASIC");
                    good("PRINT 6*7");
                    expect_text("42");
                end
            end
            default: $fatal(1, "+PART=1 to 21");
        endcase

        if (card.violations != 0) $fatal(1, "%0d violations", card.violations);
        if (card.n_illegal != 0) $fatal(1, "%0d illegal commands", card.n_illegal);
        if (n_sck[0] == 0 || n_sck[1] == 0) $fatal(1, "SCK: only one speed used");
        $display("MEASURED busy rises %0.0f to %0.0f ns after the access; first poll at least %0.0f ns after that; %0d transfers",
                 rise_min, rise_max, poll_min, n_transfers);
        if (auto_min < 1e8)  $display("MEASURED auto-tx: a byte is complete at least %0.0f ns before the CPU takes it", auto_min);
        if (write_min < 1e8) $display("MEASURED fast write: the next byte comes at least %0.0f ns after the end of the last", write_min);
        $display("tb_dos part %0d: passed, %0d KB of RAM", part, big_ram ? 2048 : 512);
        $finish;
    end

    initial begin
        #30_000_000_000;                                        // 30 s
        $fatal(1, "timeout");
    end
endmodule
