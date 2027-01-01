// Typing on the MEGA65's keyboard, with the real X16 ROM: M2M's scan -> keyboard.vhd -> x16_machine -> text on the screen.
//
// Run: scripts/sim.sh tb type [+PART=n] [+SHOW]        +SHOW: print the screen at each check
//
// Every part boots the ROM. The KERNAL takes one key code per frame, so typing is slow: hence many short parts.
//   Parts 1-3   a third of the PETSCII symbols each, in a BASIC line that is typed, listed and run
//   Parts 4-6   the same in ISO mode (CTRL + O), with \ { } | ~ _ ` ^; CTRL + MEGA + RESTORE returns to PETSCII, program kept
//   Part  7     a program that calculates and loops: LIST, RUN; RUN/STOP breaks it; RUN/STOP + RESTORE clears the screen and
//               LIST still shows the program
//   Part  8     a machine code loop with interrupts off, the SMC's queue full: RUN/STOP + RESTORE still recovers, program kept
//   Part  11    RESTORE does nothing, nor does MEGA + F13 in BASIC (the Menu key, code 6); INST/DEL deletes, Shift + INST/DEL inserts
//   Parts 12-13 ISO mode, ALT: every dead key and every character of the ROM's Alt tables that needs our key table
//   Part  14    ISO mode, the same characters with MEGA instead of ALT
//   Part  15    PETSCII mode: the codes of F13 and CLR/HOME, the cursor at the end of a line; MEGA + Shift + 7 switches the character set once
//   Part  16    "ALT: extra X16 keys": keypad digits and signs, Insert, and the printed symbol with every other key
//   Parts 9-10  NMI at several moments of the KERNAL's I2C transfer with the SMC: the keyboard still works afterwards
//
// Expected characters come from the table below, not from the DUT. Text is compared as screen codes, whole lines.
// The reset request and main.vhd's wiring are checked by tb_main.
//
// sim-rom: rom.bin
// sim-parts: 16
// sim-deps: @x16 CORE/vhdl/keyboard.vhd
`timescale 1ns/1ps
module tb_type;
    reg cpu_clk = 0;    always #62.5 cpu_clk = ~cpu_clk;
    reg pix_clk = 0;    always #20   pix_clk = ~pix_clk;
    reg cpu_reset_n = 0;
    reg pix_reset_n = 0;

    // ---------------- M2M's scan: 80 keys, 112 clocks each ----------------
    reg  [79:0] keys = 0;
    reg         alt_opt = 0;                                    // menu line "ALT: extra X16 keys"
    reg         freeze = 0;                                     // stop at the end of key 79
    integer     slot_cnt = 0;
    reg   [6:0] key_num = 0;
    int         key_num_int;
    assign      key_num_int = {25'd0, key_num};
    wire        frozen = freeze && key_num == 79 && slot_cnt >= 111;
    always @(posedge cpu_clk)
        if (slot_cnt < 111) slot_cnt <= slot_cnt + 1;
        else if (!frozen) begin
            slot_cnt <= 0;
            key_num  <= (key_num == 79) ? 7'd0 : key_num + 7'd1;
        end

    wire [10:0] ps2_key;
    wire  [4:0] queue_count;
    wire        nmi_req, reset_req, smc_reset_req, smc_power_off_req, vs_n;

    keyboard u_keyboard (
        .clk_main_i(cpu_clk), .reset_n_i(cpu_reset_n), .key_num_i(key_num_int), .key_pressed_n_i(~keys[key_num]),
        .alt_layer_i(alt_opt),
        .queue_count_i(queue_count), .ps2_key_o(ps2_key), .nmi_req_o(nmi_req), .reset_req_o(reset_req)
    );

    reg c02;            // +C02: the 65C02 instead of the 65C816
    initial c02 = $test$plusargs("C02");
    x16_machine #(.SDRAM_ODDR(0)) dut (
        .cpu_65c02(c02),
        .cart_tab_we(1'b0), .cart_tab_bank(8'd0), .cart_tab_data(2'd0), .cart_ld_req(1'b0), .cart_ld_addr(23'd0), .cart_ld_data(8'd0), .cart_ld_ack(),
        .cpu_clk(cpu_clk), .cpu_reset_n(cpu_reset_n),
        .pix_clk(pix_clk), .pix_reset_n(pix_reset_n),
        .ram_2mb(1'b0), .mem_clk(1'b0), .sdram_rst(1'b1), .sdram_dq_i(16'd0),      // 512 KB, no SDRAM
        .sd_miso(1'b1), .rom_wr_clk(1'b0), .rom_wr_en(1'b0), .rom_wr_addr(18'd0), .rom_wr_data(8'd0),
        .smc_reset_req(smc_reset_req), .smc_power_off_req(smc_power_off_req), .smc_act_led(),
        .ps2_key(ps2_key), .kbd_queue_count(queue_count), .nmi_req(nmi_req),
        .ps2_mouse(25'd0), .ps2_mouse_wheel(8'd0), .joy1(12'd0), .joy2(12'd0), .rtc(65'd0),
        .vga_r(), .vga_g(), .vga_b(), .vga_hs_n(), .vga_vs_n(vs_n), .vga_de(), .audio_l(), .audio_r()
    );

    integer cycles = 0, n_nmi = 0, max_queue = 0;
    always @(posedge cpu_clk) if (cpu_reset_n) begin
        cycles <= cycles + 1;
        if (nmi_req) n_nmi = n_nmi + 1;
        if (queue_count > max_queue) max_queue = queue_count;
        if (smc_reset_req || smc_power_off_req || reset_req) $fatal(1, "cycle %0d: unexpected reset request", cycles);
    end

    // ---------------- Text screen in VERA's memory (as tb_boot) ----------------
    function [7:0] screen_code(input integer row, input integer col);
        reg [13:0] a;
        begin
            a = 14'h2C00 + row * 64 + col / 2;
            screen_code = col % 2 == 0 ? {dut.u_vera.vram_if.main_ram.blk32_n1[a], dut.u_vera.vram_if.main_ram.blk32_n0[a]}
                                       : {dut.u_vera.vram_if.main_ram.blk32_n5[a], dut.u_vera.vram_if.main_ram.blk32_n4[a]};
        end
    endfunction

    reg iso = 0;                                                // what the screen should be in
    reg [7:0] want [0:79];                                      // the line expected, in screen codes
    integer   n_want;

    function blank(input [7:0] c);
        blank = c == 8'h20 || c == 8'hA0 || (iso && c == 8'h9F);  // space or cursor
    endfunction

    function integer used_rows();
        integer row, col;
        reg     used;
        begin
            used_rows = 0;
            for (row = 0; row < 60; row = row + 1) begin
                used = 0;
                for (col = 0; col < 80; col = col + 1) if (!blank(screen_code(row, col))) used = 1;
                if (used) used_rows = used_rows + 1;
            end
        end
    endfunction

    function integer rows_like_want();
        integer row, col;
        reg     same;
        begin
            rows_like_want = 0;
            for (row = 0; row < 60; row = row + 1) begin
                same = 1;
                for (col = 0; col < 80; col = col + 1)
                    if (col < n_want ? screen_code(row, col) !== want[col] : !blank(screen_code(row, col))) same = 0;
                if (same) rows_like_want = rows_like_want + 1;
            end
        end
    endfunction

    task show;
        integer row, col;
        reg [7:0] c;
        for (row = 0; row < 60; row = row + 1) begin
            c = 0;
            for (col = 0; col < 80; col = col + 1) if (!blank(screen_code(row, col))) c = 1;
            if (c != 0) begin
                $write("|");
                for (col = 0; col < 80; col = col + 1) begin
                    c = screen_code(row, col);
                    if (!iso) c = c < 32 ? c + 8'd64 : c < 64 ? c : 8'h7E;       // ~ = graphics
                    $write("%c", c >= 32 && c < 127 ? c : 8'h7E);
                end
                $write("|\n");
            end
        end
    endtask

    // ---------------- Symbols: key, modifier, PETSCII, ISO (0 = the table gives none) ----------------
    localparam [1:0] ALONE = 0, SHIFT = 1, MEGA = 2;
    localparam integer LSHIFT_KEY = 15, CTRL_KEY = 58, MEGA_KEY = 61, STOP_KEY = 63, RESTORE_KEY = 75, RETURN_KEY = 1;
    integer   n_sym = 0;
    reg [6:0] sym_key [0:63];
    reg [1:0] sym_mod [0:63];
    reg [7:0] sym_pet [0:63];
    reg [7:0] sym_iso [0:63];
    task sym(input [6:0] k, input [1:0] m, input [7:0] pet, input [7:0] iso_code);
        begin
            sym_key[n_sym] = k; sym_mod[n_sym] = m; sym_pet[n_sym] = pet; sym_iso[n_sym] = iso_code;
            n_sym = n_sym + 1;
        end
    endtask
    initial begin
        sym(59, SHIFT, "\"", "\"");                             // first: the only one that cannot be in a string
        sym(56, SHIFT, "!", "!");  sym( 8, SHIFT, "#", "#");  sym(11, SHIFT, "$", "$");  sym(16, SHIFT, "%", "%");
        sym(19, SHIFT, "&", "&");  sym(24, SHIFT, "'", "'");  sym(27, SHIFT, "(", "(");  sym(32, SHIFT, ")", ")");
        sym(40, ALONE, "+", "+");  sym(40, SHIFT, 8'hDB, 0);  sym(40, MEGA, 8'hA6, 0);
        sym(43, ALONE, "-", "-");  sym(43, SHIFT, 8'hDD, "_"); sym(43, MEGA, 8'hDC, 0);
        sym(48, ALONE, 8'h5C, 8'h5C); sym(48, SHIFT, 8'hA9, "|"); sym(48, MEGA, 8'hA8, 8'hAB);
        sym(46, ALONE, "@", "@");  sym(46, SHIFT, 8'hBA, "{"); sym(46, MEGA, 8'hA4, 0);
        sym(49, ALONE, "*", "*");  sym(49, SHIFT, 8'hC0, "}"); sym(49, MEGA, 8'hDF, 0);
        sym(54, ALONE, "^", "^");  sym(54, SHIFT, 8'hDE, "~"); sym(54, MEGA, 8'hDE, "~");
        sym(57, ALONE, "_", "`");  sym(57, SHIFT, "_", "`");  sym(57, MEGA, 8'hDB, 0);
        sym(45, ALONE, ":", ":");  sym(45, SHIFT, "[", "[");  sym(45, MEGA, 8'hBA, "{");
        sym(50, ALONE, ";", ";");  sym(50, SHIFT, "]", "]");  sym(50, MEGA, 8'hC0, "}");
        sym(53, ALONE, "=", "=");  sym(53, SHIFT, 8'hDD, "_"); sym(53, MEGA, 8'hDD, "_");
        sym(47, ALONE, ",", ",");  sym(47, SHIFT, "<", "<");  sym(47, MEGA, 8'hDE, "~");
        sym(44, ALONE, ".", ".");  sym(44, SHIFT, ">", ">");  sym(44, MEGA, 8'hA9, "|");
        sym(55, ALONE, "/", "/");  sym(55, SHIFT, "?", "?");  sym(55, MEGA, 8'h5C, 8'h5C);
    end

    function [7:0] to_screen(input [7:0] pet);                  // the KERNAL's rule, PETSCII to screen code
        to_screen = pet < 8'h40 ? pet : pet < 8'h60 ? pet - 8'h40 : pet < 8'hC0 ? pet - 8'h40 : pet - 8'h80;
    endfunction

    task want_text(input string s);                             // append ASCII
        integer k;
        for (k = 0; k < s.len(); k = k + 1) begin
            want[n_want] = iso ? s[k] : to_screen(s[k]);
            n_want = n_want + 1;
        end
    endtask
    integer sym_first, sym_last;                                // the symbols of this part
    task want_symbols;
        integer k;
        for (k = sym_first; k <= sym_last; k = k + 1) if (!iso || sym_iso[k] != 0) begin
            want[n_want] = iso ? sym_iso[k] : to_screen(sym_pet[k]);
            n_want = n_want + 1;
        end
    endtask

    // ---------------- Fingers ----------------
    task scans(input integer n);
        repeat (n * 8960) @(negedge cpu_clk);
    endtask
    task frames(input integer n);
        repeat (n) @(negedge vs_n);
    endtask

    // Key and modifier go down in the same instant. The next key waits until the ROM has nearly caught up
    task press(input [6:0] k, input [6:0] modifier);            // modifier 127: none
        begin
            @(negedge cpu_clk);
            keys[k] = 1;
            if (modifier != 127) keys[modifier] = 1;
            scans(3);
            keys = 0;
            scans(2);
            while (queue_count > 3) @(negedge cpu_clk);
        end
    endtask
    task press_symbol(input integer n);
        press(sym_key[n], sym_mod[n] == SHIFT ? 7'(LSHIFT_KEY) : sym_mod[n] == MEGA ? 7'(MEGA_KEY) : 7'd127);
    endtask

    localparam [26*7-1:0] LETTERS = {7'd10, 7'd28, 7'd20, 7'd18, 7'd14, 7'd21, 7'd26, 7'd29, 7'd33, 7'd34, 7'd37, 7'd42, 7'd36,
                                     7'd39, 7'd38, 7'd41, 7'd62, 7'd17, 7'd13, 7'd22, 7'd30, 7'd31, 7'd9, 7'd23, 7'd25, 7'd12};
    localparam [10*7-1:0] DIGITS  = {7'd35, 7'd56, 7'd59, 7'd8, 7'd11, 7'd16, 7'd19, 7'd24, 7'd27, 7'd32};
    task type_text(input string s);
        integer   k, n;
        reg [7:0] c;
        for (k = 0; k < s.len(); k = k + 1) begin
            c = s[k];
            if (c >= "A" && c <= "Z")      press(LETTERS[7 * (25 - (c - "A")) +: 7], iso ? 7'(LSHIFT_KEY) : 7'd127);  // ISO: Shift = capital
            else if (c >= "0" && c <= "9") press(DIGITS[7 * (9 - (c - "0")) +: 7], 127);
            else if (c == " ")             press(60, 127);
            else begin
                n = 0;
                while (n < n_sym && sym_pet[n] != c) n = n + 1;
                if (n == n_sym) $fatal(1, "no key for character %02x", c);
                press_symbol(n);
            end
        end
    endtask
    // ALT, or ALT + Shift, with a key. Part 14: MEGA instead of ALT
    reg [6:0] alt_key = 66;
    task alt(input [6:0] k, input shift);
        begin
            if (shift) keys[LSHIFT_KEY] = 1;
            press(k, alt_key);
        end
    endtask
    // A dead key and then the letters of `s`, each expected as the ISO-8859-15 code of `codes`
    task dead(input [6:0] k, input shift, input string s, input [79:0] codes);
        integer n;
        for (n = 0; n < s.len(); n = n + 1) begin
            alt(k, shift);
            if (s[n] >= "a" && s[n] <= "z") press(LETTERS[7 * (25 - (s[n] - "a")) +: 7], 127);
            else type_text(s.substr(n, n));
            want[n_want] = codes[8 * (s.len() - 1 - n) +: 8]; n_want = n_want + 1;
        end
    endtask
    // ALT (or MEGA) + key gives a character at once
    task direct(input [6:0] k, input shift, input [7:0] iso_code);
        begin alt(k, shift); want[n_want] = iso_code; n_want = n_want + 1; end
    endtask

    task type_symbols;
        integer k;
        for (k = sym_first; k <= sym_last; k = k + 1) if (!iso || sym_iso[k] != 0) press_symbol(k);
    endtask
    task enter;                                                 // RETURN, and time for BASIC
        begin
            press(RETURN_KEY, 127);
            while (queue_count != 0) @(negedge cpu_clk);
            frames(4);
        end
    endtask

    // ---------------- Checks ----------------
    // `want` must be on the screen n times, within 100 frames
    task expect_rows(input integer n, input string what);
        integer k;
        begin
            k = 0;
            while (rows_like_want() != n && k < 100) begin frames(1); k = k + 1; end
            if (rows_like_want() != n || $test$plusargs("SHOW")) show;
            if (rows_like_want() != n) $fatal(1, "cycle %0d: %s: line found %0d times, expected %0d", cycles, what, rows_like_want(), n);
            $display("cycle %0d: %s", cycles, what);
        end
    endtask
    task expect_text(input string s, input integer n, input string what);
        begin n_want = 0; want_text(s); expect_rows(n, what); end
    endtask

    // Wait for the empty screen of a warm start
    task expect_warm_start(input string what);
        integer k;
        begin
            iso = 0;
            k = 0;
            n_want = 0; want_text("READY.");
            while (!(used_rows() == 1 && rows_like_want() == 1) && k < 100) begin frames(1); k = k + 1; end
            if (used_rows() != 1 || rows_like_want() != 1) begin
                show;
                $fatal(1, "cycle %0d: %s: no warm start; pc=%04x ROM bank %02x", cycles, what, dut.cpu_pc, dut.rom_bank_r);
            end
            $display("cycle %0d: %s: warm start, %0d frames", cycles, what, k);
        end
    endtask
    task nmi_keys(input c64);                                   // RUN/STOP + RESTORE or CTRL + MEGA + RESTORE
        begin
            @(negedge cpu_clk);
            if (c64) keys[STOP_KEY] = 1; else begin keys[CTRL_KEY] = 1; keys[MEGA_KEY] = 1; end
            scans(3);
            keys[RESTORE_KEY] = 1;
            scans(3);
            keys = 0;
            scans(2);
        end
    endtask

    task symbol_line;                                           // typed with ?, which LIST shows as PRINT
        begin
            type_text("1 ?\""); type_symbols; type_text("\""); enter;
            n_want = 0; want_text("1 ?\""); want_symbols; want_text("\"");
            expect_rows(1, "symbols typed");
            type_text("LIST"); enter;
            n_want = 0; want_text("1 PRINT\""); want_symbols; want_text("\"");
            expect_rows(1, "symbols listed");
        end
    endtask

    // ---------------- Sequence ----------------
    integer   i, rom, got, part;
    reg [7:0] was;
    reg [7:0] image [0:262143];
    initial begin
        if (!$value$plusargs("PART=%d", part)) $fatal(1, "+PART=1 to 16");
        i = (part - 1) % 3;                                     // symbols 1 to n_sym - 1 in three groups
        sym_first = 1 + i * (n_sym - 1) / 3;
        sym_last  = (i + 1) * (n_sym - 1) / 3;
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
        repeat (100) @(posedge cpu_clk);
        @(negedge pix_clk) pix_reset_n = 1;
        repeat (16) @(posedge cpu_clk);
        @(negedge cpu_clk) cpu_reset_n = 1;

        n_want = 0; want_text("READY.");
        while (rows_like_want() != 1) begin
            @(negedge vs_n);
            if (cycles > 12_000_000) $fatal(1, "no READY. on the screen");
        end
        $display("cycle %0d: READY.", cycles);
        frames(3);

        case (part)
            1, 2, 3: begin
                symbol_line;
                type_text("RUN"); enter;
                n_want = 0; want_symbols;
                expect_rows(1, "RUN prints the symbols");
            end
            4, 5, 6: begin
                press(38, CTRL_KEY);                            // CTRL + O
                iso = 1;
                frames(10);
                symbol_line;
                nmi_keys(0);
                expect_warm_start("CTRL + MEGA + RESTORE");
                type_text("?1"); enter;
                expect_text("?1", 1, "PETSCII again");
                if (n_nmi != 1) $fatal(1, "%0d NMI requests, expected 1", n_nmi);
            end
            7: begin
                type_text("1 ?2^3*4+1/2-5"); enter;
                type_text("2 GOTO 2"); enter;
                type_text("RUN"); enter;
                expect_text(" 27.5", 1, "RUN calculates");
                frames(5);
                expect_text("BREAK IN 2", 0, "still running");
                press(STOP_KEY, 127);
                expect_text("BREAK IN 2", 1, "RUN/STOP breaks it");
                nmi_keys(1);
                expect_warm_start("RUN/STOP + RESTORE");
                type_text("LIST"); enter;
                expect_text("1 PRINT2^3*4+1/2-5", 1, "LIST after the NMI, line 1");
                expect_text("2 GOTO 2", 1, "LIST after the NMI, line 2");
                if (n_nmi != 1) $fatal(1, "%0d NMI requests, expected 1", n_nmi);
            end
            8: begin
                type_text("1 REM KEPT"); enter;
                dut.u_lowram.mem[16'h0400] = 8'h78;             // SEI
                dut.u_lowram.mem[16'h0401] = 8'h4C;             // JMP $0401
                dut.u_lowram.mem[16'h0402] = 8'h01;
                dut.u_lowram.mem[16'h0403] = 8'h04;
                type_text("SYS1024");
                press(RETURN_KEY, 127);                         // its release may stay in the queue for ever
                frames(8);
                if (dut.cpu_pc < 16'h0400 || dut.cpu_pc > 16'h0404) $fatal(1, "the endless loop does not run, pc=%04x", dut.cpu_pc);
                for (i = 0; i < 12; i = i + 1) begin            // A to L: more than the queue takes
                    keys[LETTERS[7 * (25 - i) +: 7]] = 1; scans(3); keys = 0; scans(3);
                end
                if (queue_count <= 12) $fatal(1, "the queue is not full: %0d", queue_count);
                if (dut.cpu_pc < 16'h0400 || dut.cpu_pc > 16'h0404) $fatal(1, "the endless loop has ended, pc=%04x", dut.cpu_pc);
                $display("cycle %0d: program hung, %0d codes in the queue", cycles, queue_count);
                nmi_keys(1);
                expect_text("ABCDEFGHIJKL", 1, "recovered; the waiting keys arrive in order");
                expect_text("READY.", 1, "screen was cleared");
                enter;                                          // a syntax error
                type_text("LIST"); enter;
                expect_text("1 REM KEPT", 1, "LIST after the hang");
                if (n_nmi != 1) $fatal(1, "%0d NMI requests, expected 1", n_nmi);
            end
            9, 10: for (i = 0; i < 3; i = i + 1) begin          // part 9: 50, 810, 1570 cycles; part 10: 430, 1190, 1950
                keys[STOP_KEY] = 1; keys[RESTORE_KEY] = 1;      // seen in the scan that ends frozen
                while (key_num != 0) @(negedge cpu_clk);
                freeze = 1;
                while (!frozen) @(negedge cpu_clk);
                while (dut.bus_scl)  @(negedge cpu_clk);        // the next transfer starts ...
                repeat (20_000) @(negedge cpu_clk);             // ... or this one is over
                while (!dut.bus_scl) @(negedge cpu_clk);
                while (dut.bus_scl)  @(negedge cpu_clk);
                repeat (50 + 380 * (2 * i + part - 9)) @(negedge cpu_clk);
                freeze = 0;
                while (n_nmi != i + 1) @(negedge cpu_clk);
                $display("cycle %0d: NMI %0d cycles into the transfer, pc=%04x, scl=%b sda=%b", cycles, 50 + 380 * (2 * i + part - 9), dut.cpu_pc,
                         dut.bus_scl, dut.bus_sda);
                scans(2);
                keys = 0;
                expect_warm_start("NMI during I2C");
                type_text("?7"); enter;
                expect_text(" 7", 1, "keyboard works after it");
            end
            11: begin
                type_text("1 REM ABD"); press(RESTORE_KEY, 127); type_text("E"); enter;
                expect_text("1 REM ABDE", 1, "RESTORE alone does nothing");
                type_text("2 REM AB"); press(70, 7'(MEGA_KEY)); type_text("C"); enter;
                expect_text("2 REM ABC", 1, "BASIC ignores the Menu key");
                type_text("3 REM ACX"); press(0, 127); press(74, 127); press(0, 7'(LSHIFT_KEY)); type_text("B"); enter;
                expect_text("3 REM ABC", 1, "Shift + INST/DEL inserts, INST/DEL deletes");
                nmi_keys(1);
                expect_warm_start("RUN/STOP + RESTORE");
                if (n_nmi != 1) $fatal(1, "%0d NMI requests, expected 1", n_nmi);
            end
            12, 13, 14: begin
                press(38, CTRL_KEY);                            // CTRL + O
                iso = 1;
                frames(10);
                type_text("1 ?\""); n_want = 0; want_text("1 ?\"");
                if (part == 14) begin
                    alt_key = 7'(MEGA_KEY);
                    dead(57, 0, "aeiouAEIOU", 80'hE0E8ECF2F9_C0C8CCD2D9);
                    dead(57, 0, " ", 80'h60);
                    direct(24, 0, 8'hB6); direct(24, 1, 8'hE6); direct(45, 1, 8'hC6);
                    dead(50, 1, "=", 80'hD7);
                    dead(14, 0, "se", 80'hF7E9);                              // MEGA + E then S: division sign
                    direct(59, 1, 8'hA4); direct(27, 1, 8'hB0); direct(48, 0, 8'hAB);
                end else if (part == 12) begin
                    dead(57, 0, "aeiouAEIOU", 80'hE0E8ECF2F9_C0C8CCD2D9);     // ALT + <-: `
                    dead(57, 0, " ", 80'h60);
                    dead(54, 0, "e", 80'hEA);                                 // ALT + ^: circumflex
                    dead(19, 0, "aeiouAEIOU", 80'hE2EAEEF4FB_C2CACED4DB);     // ALT + 6: circumflex
                    dead(14, 0, "aeiouy", 80'hE1E9EDF3FAFD);                  // ALT + E: acute
                end else begin
                    dead(30, 0, "aeiouy", 80'hE4EBEFF6FCFF);                  // ALT + U: diaeresis
                    dead(39, 0, "aon", 80'hE3F5F1);                           // ALT + N: tilde
                    dead(20, 0, "cC", 80'hE7C7);                              // ALT + C: cedilla
                    dead(31, 0, "sz", 80'hA8B8);                              // ALT + V: caron
                    dead(37, 0, "aA", 80'hE5C5);                              // ALT + K: ring
                    dead(50, 1, "=", 80'hD7);                                 // ALT + Shift + ; then =: multiplication sign
                    direct(24, 0, 8'hB6); direct(24, 1, 8'hE6); direct(45, 1, 8'hC6);   // 7: pilcrow, ae; :: AE
                    direct(55, 0, 8'hF7); direct(55, 1, 8'hBF);               // /: division sign, inverted ?
                    direct(48, 0, 8'hAB); direct(48, 1, 8'hBB);               // pound: << >>
                    direct(59, 1, 8'hA4); direct(27, 1, 8'hB0); direct(32, 1, 8'hB7);   // 2, 8, 9: euro, degree, dot
                    direct(53, 1, 8'hB1); direct(47, 1, 8'hA5);               // =: plus-minus; ,: yen
                    direct(56, 0, 8'hA1); direct(8, 0, 8'hA3); direct(11, 0, 8'hA2); direct(16, 0, 8'hA7);
                    direct(32, 0, 8'hAA); direct(35, 0, 8'hBA); direct(13, 0, 8'hDF); direct(62, 0, 8'hBD); direct(38, 0, 8'hF8);
                    alt(50, 0); alt(45, 0);                                   // ;, :: nothing
                end
                type_text("\""); want_text("\"");
                enter;
                expect_rows(1, "accents typed");
            end
            15: begin
                type_text("1 GETA$:IFA$=\"\"GOTO1"); enter;
                type_text("2 ?ASC(A$);:GOTO1"); enter;
                type_text("3 REM AB"); press(74, 127); press(74, 127); press(70, 127); type_text("C"); enter;          // F13
                expect_text("3 REM ABC", 1, "F13: end of the line");
                type_text("4 REM AB"); press(74, 127); press(74, 127); press(51, 7'(MEGA_KEY)); type_text("C"); enter; // MEGA + CLR/HOME
                expect_text("4 REM ABC", 1, "MEGA + CLR/HOME: end of the line");
                type_text("RUN"); enter;
                press(70, 127); press(70, 7'(LSHIFT_KEY)); press(70, 7'(MEGA_KEY)); press(51, 127); press(51, 7'(MEGA_KEY));
                press(57, 127); press(57, 7'(MEGA_KEY)); press(40, 7'(LSHIFT_KEY));
                press(70, 7'(CTRL_KEY)); press(70, 66); press(50, 66); press(45, 66); press(56, 127);     // nothing, but for the 1
                expect_text(" 4  132  6  19  4  95  219  219  49", 1, "GET: F13, CLR/HOME, arrow left");
                // ROM variable `mode`, bit 0: the character set
                was = dut.u_lowram.mem[16'h0372];
                for (i = 0; i < 3; i = i + 1) begin             // released first: 7, MEGA, Shift
                    keys[MEGA_KEY] = 1; scans(3); keys[LSHIFT_KEY] = 1; scans(3); keys[24] = 1; scans(3); frames(6);
                    keys[i == 0 ? 24 : i == 1 ? MEGA_KEY : LSHIFT_KEY] = 0; scans(3); frames(6);
                    keys = 0; scans(4); frames(6);
                    was = was ^ 8'h01;
                    if (dut.u_lowram.mem[16'h0372] !== was)
                        $fatal(1, "MEGA + Shift + 7, %0d: mode %02x, expected %02x", i, dut.u_lowram.mem[16'h0372], was);
                end
                $display("cycle %0d: MEGA + Shift + 7 switches the character set once", cycles);
            end
            16: begin
                alt_opt = 1;
                type_text("1 REM ");
                for (i = 0; i < 10; i = i + 1) press(DIGITS[7 * (9 - i) +: 7], 66);              // keypad 0 to 9
                press(44, 66); press(40, 66); press(43, 66); press(49, 66); press(55, 66);      // . + - * /
                press(45, 66); press(46, 66); press(54, 66); alt(45, 1); alt(50, 1); press(10, 66);   // : @ ^ [ ] A
                press(RETURN_KEY, 66); frames(5);                                               // keypad ENTER
                type_text("2 REM AC"); press(74, 127); press(0, 66); type_text("B"); enter;     // cursor left, Insert
                type_text("LIST"); enter;
                expect_text("1 REM 0123456789.+-*/:@^[]A", 2, "ALT: keypad, other keys as printed");
                expect_text("2 REM ABC", 2, "ALT + INST/DEL is Insert");
            end
            default: $fatal(1, "+PART=1 to 16");
        endcase
        $display("tb_type part %0d: passed, %0d cycles, at most %0d codes in the queue", part, cycles, max_queue);
        $finish;
    end

    initial begin
        #20_000_000_000;                                        // 20 s
        $fatal(1, "timeout");
    end
endmodule
