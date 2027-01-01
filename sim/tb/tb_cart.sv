// Cartridges: M2M's firmware (played by the testbench on the QNICE bus) -> cart_loader.vhd -> bank table and SDRAM of x16_machine.
//
// Run: scripts/sim.sh tb cart [+PART=n]
//
// Parts 1, 7 loader alone, small files made here, the X16 runs an endless loop.  After each file: the whole table, and every byte of the banks
//            with data.  1: .crt with every bank type, a smaller cartridge after a bigger one, raw images, also ending inside a bank;
//            7: every error with its text, a C64 cartridge, files that are no cartridge, file not opened, status back to 0 ("<None>" in the browser), X16 reset, QNICE reset in the middle of a file
// Part 2     the real ROM and sim/programs/carttest.s as .crt: it starts by itself and checks its banks; a key returns to BASIC
// Part 3     the same: X16 reset while it runs, it starts again and finds its data
// Part 8     the same with Shift held during the start: BASIC, the cartridge stays in the slot
// Part 4     as part 2, raw image
// Parts 5, 6 the biggest .crt, 224 banks; a raw image one byte too long
//
// Always checked: the loader writes the table and the SDRAM only while the X16 is in reset; the firmware gets an answer; it never waits
// longer than 200 us for one byte.
//
// Not covered: M2M's firmware itself; the wiring in main.vhd and mega65.vhd (tb main); metastability.
//
// sim-program: sim/programs/carttest.s sim/programs/carttest.cfg 65C02
// sim-cart: cart.crt cart.bin
// sim-rom: rom.bin
// sim-parts: 8
// sim-deps: @x16 sim/models/sdram_chip.sv sim/models/sdram_board.sv M2M/vhdl/qnice_csr.vhd CORE/vhdl/cart_loader.vhd
`timescale 1ns/1ps
module tb_cart;
    integer part;
    initial if (!$value$plusargs("PART=%d", part)) part = 1;

    reg cpu_clk = 0;    always #62.5 cpu_clk = ~cpu_clk;
    reg qnice_clk = 0;  always #10.1 qnice_clk = ~qnice_clk;    // 49.5 MHz: drifts against cpu_clk
    reg pix_clk = 0;    // VERA is needed for the real ROM only
    initial begin #1; if ((part >= 2 && part <= 4) || part == 8) forever #20 pix_clk = ~pix_clk; end

    // ---------------- X16 ----------------
    reg         x16_reset = 0;
    wire        hold;
    reg         reset_n = 0;
    integer     delay = 0;
    reg  [10:0] ps2_key = 0;
    wire        init_done, vs_n;
    // as x16_reset.vhd
    always @(posedge cpu_clk)
        if (x16_reset || hold || !init_done) begin reset_n <= 0; delay <= 0; end
        else if (delay == 16) reset_n <= 1;
        else delay <= delay + 1;

    wire        tab_we, ld_req, ld_ack;
    wire  [7:0] tab_bank, ld_data;
    wire  [1:0] tab_data;
    wire [22:0] ld_addr;

    wire        mem_clk, sdram_rst, sd_clk, sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n;
    wire  [1:0] sd_ba, sd_dqm;
    wire [12:0] sd_a;
    wire [15:0] sd_dq_o, sd_dq_oe_n, sd_dq_i;

    reg c02;            // +C02: the 65C02 instead of the 65C816
    initial c02 = $test$plusargs("C02");
    x16_machine #(.SDRAM_ODDR(0)) dut (
        .cpu_65c02(c02),
        .cart_tab_we(tab_we), .cart_tab_bank(tab_bank), .cart_tab_data(tab_data),
        .cart_ld_req(ld_req), .cart_ld_addr(ld_addr), .cart_ld_data(ld_data), .cart_ld_ack(ld_ack),
        .cpu_clk(cpu_clk), .cpu_reset_n(reset_n), .pix_clk(pix_clk), .pix_reset_n(reset_n),
        .ram_2mb(part != 4), .mem_clk(mem_clk), .sdram_rst(sdram_rst), .sdram_init_done(init_done),    // part 4: 512 KB
        .sdram_clk(sd_clk), .sdram_cke(sd_cke), .sdram_cs_n(sd_cs_n), .sdram_ras_n(sd_ras_n), .sdram_cas_n(sd_cas_n), .sdram_we_n(sd_we_n),
        .sdram_ba(sd_ba), .sdram_a(sd_a), .sdram_dqm(sd_dqm), .sdram_dq_o(sd_dq_o), .sdram_dq_oe_n(sd_dq_oe_n), .sdram_dq_i(sd_dq_i),
        .sd_miso(1'b1), .rom_wr_clk(1'b0), .rom_wr_en(1'b0), .rom_wr_addr(18'd0), .rom_wr_data(8'd0),
        .smc_reset_req(), .smc_power_off_req(), .smc_act_led(),
        .ps2_key(ps2_key), .kbd_queue_count(), .nmi_req(1'b0), .ps2_mouse(25'd0), .ps2_mouse_wheel(8'd0), .joy1(12'd0), .joy2(12'd0), .rtc(65'd0),
        .vga_r(), .vga_g(), .vga_b(), .vga_hs_n(), .vga_vs_n(vs_n), .vga_de(), .audio_l(), .audio_r()
    );
    sdram_board board (
        .cpu_clk(cpu_clk), .on(1'b1), .mem_clk(mem_clk), .sdram_rst(sdram_rst),
        .sd_clk(sd_clk), .sd_cke(sd_cke), .sd_cs_n(sd_cs_n), .sd_ras_n(sd_ras_n), .sd_cas_n(sd_cas_n), .sd_we_n(sd_we_n),
        .ba(sd_ba), .a(sd_a), .dqm(sd_dqm), .dq_o(sd_dq_o), .dq_oe_n(sd_dq_oe_n), .dq_i(sd_dq_i)
    );

    // ---------------- Loader ----------------
    reg         q_rst = 0, q_ce = 0, q_we = 0;
    reg  [27:0] q_addr = 0;
    reg  [15:0] q_data = 0;
    wire [15:0] q_read;
    wire        q_wait;
    cart_loader u_loader (
        .qnice_clk_i(qnice_clk), .qnice_rst_i(q_rst), .qnice_ce_i(q_ce), .qnice_we_i(q_we), .qnice_addr_i(q_addr),
        .qnice_data_i(q_data), .qnice_data_o(q_read), .qnice_wait_o(q_wait),
        .cpu_clk_i(cpu_clk), .cpu_reset_n_i(reset_n), .hold_o(hold),
        .tab_we_o(tab_we), .tab_bank_o(tab_bank), .tab_data_o(tab_data),
        .ld_req_o(ld_req), .ld_addr_o(ld_addr), .ld_data_o(ld_data), .ld_ack_i(ld_ack)
    );

    integer n_resets = 0;
    always @(negedge reset_n) n_resets = n_resets + 1;
    always @(posedge cpu_clk) if (reset_n && (tab_we || ld_req)) $fatal(1, "the loader writes while the X16 runs");

    // ---------------- QNICE: signals change after the rising edge, wait is looked at just before the next one ----------------
    integer waits, max_waits = 0;
    task q_write(input [27:0] addr, input [15:0] data);
        reg stop;
        begin
            @(posedge qnice_clk) #1;
            q_addr = addr; q_data = data; q_ce = 1; q_we = 1;
            waits = 0; stop = 0;
            while (!stop) begin
                #18 stop = !q_wait;
                @(posedge qnice_clk) #1;
                waits = waits + 1;
                if (waits > 10000) $fatal(1, "QNICE waits without end");
            end
            if (waits > max_waits) max_waits = waits;
            q_ce = 0; q_we = 0; q_data = 16'hDEAD;              // one clock without a strobe follows, the least QNICE needs
        end
    endtask
    task q_get(input [27:0] addr, output [15:0] data);
        begin
            @(posedge qnice_clk) #1;
            q_addr = addr; q_ce = 1; q_we = 0;
            #18 data = q_read;
            @(posedge qnice_clk) #1 q_ce = 0;
        end
    endtask

    localparam [27:0] STATUS = 28'hFFFF000, SIZE_LO = 28'hFFFF001, SIZE_HI = 28'hFFFF002, ANSWER = 28'hFFFF010, CODE = 28'hFFFF011,
                      TEXT = 28'hFFFF100;
    localparam integer OK = 0, VERSION = 1, SHORT = 2, LONG = 3, TYPE = 4, C64 = 5, NOT_X16 = 6;

    reg [15:0] w;
    task begin_file;
        begin
            q_write(STATUS, 1);
            q_get(ANSWER, w);
            if (w != 0) $fatal(1, "old answer %0d still there after 'loading'", w);
        end
    endtask

    integer sent;
    task send(input [7:0] value);
        begin q_write(sent[27:0], {8'd0, value}); sent = sent + 1; end
    endtask

    // Size and "complete", then the answer, as HANDLE_CRTROM_M does
    task end_file(input integer expected);
        integer   tries, i;
        reg [8*21-1:0] text, want;
        begin
            q_write(SIZE_LO, sent[15:0]); q_write(SIZE_HI, sent[31:16]);
            if (sent != 0 && (!hold || reset_n)) $fatal(1, "the X16 is not in reset at the end of the file");
            q_write(STATUS, 3);
            tries = 0; w = 0;
            while (w != 2 && w != 3) begin
                q_get(ANSWER, w);
                tries = tries + 1;
                if (tries > 1000000) $fatal(1, "no answer");
            end
            if (w != (expected == OK ? 2 : 3)) begin
                q_get(CODE, w);
                $fatal(1, "%0d bytes: error code %0d, expected %0d", sent, w, expected);
            end
            q_get(STATUS, w);                                   // what the menu goes by: 3 = show the file's name
            if (w != (expected == OK ? 3 : 2)) $fatal(1, "%0d bytes: status reads %0d after the answer", sent, w);
            q_get(CODE, w);
            if (w != expected) $fatal(1, "%0d bytes: error code %0d, expected %0d", sent, w, expected);
            if (expected != OK) begin
                for (i = 0; i < 21; i = i + 1) begin q_get(TEXT + i, w); text[8 * (20 - i) +: 8] = w[7:0]; end
                q_get(TEXT + 21, w);
                case (expected)
                    VERSION: want = "Wrong .crt version   ";
                    SHORT:   want = "File is too short    ";
                    LONG:    want = "File is too long     ";
                    C64:     want = "For the C64, not X16 ";
                    NOT_X16: want = "Not an X16 cartridge ";
                    default: want = "Unknown bank type    ";
                endcase
                if (text != want || w != 0) $fatal(1, "error text '%s', expected '%s'", text, want);
            end
            repeat (30) @(posedge cpu_clk);
            if (!reset_n) $fatal(1, "the X16 does not start after the answer");
        end
    endtask

    // ---------------- Files ----------------
    reg [7:0] types [0:223];                                    // .crt: in the header; raw: what the table should show
    reg [7:0] version [0:15];
    reg [7:0] seed = 0;

    function [7:0] data_byte(input [7:0] bank, input integer offset);
        data_byte = offset[7:0] ^ (bank + 8'd3 * offset[13:8]) ^ seed;
    endfunction
    function [7:0] magic(input integer i);
        reg [8*16-1:0] text;
        begin text = {"CX16 CARTRIDGE", 8'h0D, 8'h0A}; magic = text[8 * (15 - i) +: 8]; end
    endfunction

    task new_crt;                                               // no banks, right version, other data than before
        integer i;
        begin
            for (i = 0; i < 224; i = i + 1) types[i] = 0;
            for (i = 0; i < 16; i = i + 1) version[i] = " ";
            version[0] = "0"; version[1] = "1"; version[2] = "."; version[3] = "0"; version[4] = "0";
            seed = seed + 8'h35;
        end
    endtask

    // Sends the header and all blocks, cut or lengthened to `length` bytes (0: as it should be)
    task send_crt(input integer length);
        integer i, k;
        begin
            sent = 0;
            begin_file;
            for (i = 0; i < 480 && (length == 0 || sent < length); i = i + 1)
                send(i < 16 ? magic(i) : i < 32 ? version[i - 16] : i < 256 ? i[7:0] : types[i - 256]);
            for (k = 0; k < 224; k = k + 1)
                if (types[k][0])
                    for (i = 0; i < 16384 && (length == 0 || sent < length); i = i + 1) send(data_byte(8'(k + 32), i));
            while (sent < length) send(8'h77);
        end
    endtask

    integer raw_like = 0;                                       // so many bytes as in a .crt at the start, but at least "CX16"
    function [7:0] raw_byte(input integer i);
        raw_byte = i < raw_like || i < 4 ? magic(i) : i == 15 ? 8'h0B : data_byte(8'(i / 16384 + 32), i % 16384);
    endfunction
    task send_raw(input integer length);
        integer i;
        begin
            new_crt;
            sent = 0;
            begin_file;
            for (i = 0; i < length; i = i + 1) send(raw_byte(i));
            for (i = 0; i < 224; i = i + 1) types[i] = i * 16384 < length ? 8'd1 : 8'd0;
        end
    endtask

    task send_other(input integer wrong, input integer length); // like a raw image, but this byte is wrong
        integer i;
        begin
            sent = 0;
            begin_file;
            for (i = 0; i < length; i = i + 1) send(i == wrong ? ~raw_byte(i) : raw_byte(i));
        end
    endtask

    task send_c64(input integer like, input integer length);    // the first `like` bytes as in a C64 .crt
        integer i;
        reg [8*16-1:0] text;
        begin
            text = "C64 CARTRIDGE   ";
            sent = 0;
            begin_file;
            for (i = 0; i < length; i = i + 1) send(i < like ? text[8 * (15 - i) +: 8] : 8'h11);
        end
    endtask

    // ---------------- What the X16 has after it ----------------
    task check_table(input reg empty);
        integer i;
        reg [1:0] want;
        for (i = 0; i < 256; i = i + 1) begin
            want = (empty || i < 32) ? 2'b00 : {types[i - 32] >= 2, types[i - 32] != 0};
            if (dut.cart_table[i] !== want) $fatal(1, "table: bank %0d is %b, expected %b", i, dut.cart_table[i], want);
        end
    endtask
    task check_data(input reg raw);
        integer   k, i;
        reg [7:0] want, got;
        for (k = 0; k < 224; k = k + 1)
            if (types[k][0] && types[k] < 6)
                for (i = 0; i < 16384; i = i + 1) begin
                    want = !raw ? data_byte(8'(k + 32), i) : k * 16384 + i < sent ? raw_byte(k * 16384 + i) : 8'hFF;
                    got  = board.get(4194304 + (k + 32) * 16384 + i);
                    if (got !== want) $fatal(1, "bank %0d, offset %04x: %02x, expected %02x", k + 32, i, got, want);
                end
    endtask

    task good_crt;
        begin send_crt(0); end_file(OK); check_table(0); check_data(0); end
    endtask
    task bad_crt(input integer length, input integer expected);
        begin send_crt(length); end_file(expected); check_table(1); end
    endtask
    task good_raw(input integer length);
        begin send_raw(length); end_file(OK); check_table(0); check_data(1); end
    endtask

    integer r0;
    task part_1;
        begin
            check_table(1);
            q_get(ANSWER, w);
            if (w != 0) $fatal(1, "an answer before the first file");
            r0 = n_resets;

            new_crt; types[0] = 1; types[1] = 3; types[3] = 2; types[8] = 4; types[9] = 5; types[223] = 1; good_crt;
            if (n_resets != r0 + 1) $fatal(1, "%0d X16 resets for one file", n_resets - r0);
            $display("part 1: .crt with every type");
            q_write(28'hFFFF020, 1);                            // no register there, and no byte of a file
            new_crt; types[0] = 1; good_crt;                    // no bank of the bigger one
            new_crt; types[222] = 5; good_crt;                  // nothing in bank 32
            new_crt; good_crt;                                  // header only
            $display("part 1: smaller ones after it");

            good_raw(16384 + 8192);                             // half a bank
            good_raw(16384);
            good_raw(5);
            good_raw(2 * 16384 + 1);
            raw_like = 15; good_raw(600); raw_like = 0;         // the 16th byte tells
            $display("part 1: raw images");
        end
    endtask

    task part_7;
        integer i;
        begin
            new_crt; types[0] = 1; types[5] = 1;
            bad_crt(10, SHORT);  bad_crt(16, SHORT);  bad_crt(32, SHORT);  bad_crt(479, SHORT);  bad_crt(480, SHORT);
            bad_crt(480 + 32767, SHORT);  bad_crt(480 + 32769, LONG);
            good_crt;                                           // same file, right length
            new_crt; bad_crt(481, LONG);
            sent = 0; begin_file; end_file(SHORT); check_table(1);
            $display("part 7: wrong sizes");

            new_crt; types[0] = 1; version[1] = "2";  bad_crt(0, VERSION);
            new_crt; types[0] = 1; version[15] = 0;   bad_crt(0, VERSION);
            new_crt; types[0] = 6;   bad_crt(0, TYPE);
            new_crt; types[0] = 1; types[223] = 8'h81;  bad_crt(0, TYPE);
            new_crt; types[0] = 1; version[0] = "1"; types[4] = 9;  bad_crt(0, VERSION);     // the first error counts
            $display("part 7: wrong versions and types");

            // For the Commodore 64: header of 64 bytes, then a chip block. With one byte less than its name it is any other file
            send_c64(13, 64 + 16 + 8192); end_file(C64); check_table(1);
            send_c64(13, 13);             end_file(C64); check_table(1);
            send_c64(12, 600);            end_file(NOT_X16); check_table(1);
            send_c64(12, 12);             end_file(NOT_X16); check_table(1);
            new_crt; types[0] = 1; good_crt;
            $display("part 7: C64 cartridges");

            // No "CX16" at the start: refused, whatever the length. The same file with it is good
            for (i = 0; i < 4; i = i + 1) begin
                send_other(i, 5);     end_file(NOT_X16); check_table(1);
                send_other(i, 13);    end_file(NOT_X16); check_table(1);
                send_other(i, 16384); end_file(NOT_X16); check_table(1);
            end
            send_other(0, 1);         end_file(NOT_X16); check_table(1);
            send_other(4, 16384);     end_file(OK);
            new_crt; types[0] = 1; good_crt;
            $display("part 7: files that are no cartridge");

            // File could not be opened
            new_crt; types[0] = 1; good_crt;
            q_write(STATUS, 1); q_write(STATUS, 2);
            repeat (800) @(posedge cpu_clk);
            check_table(1);
            if (!reset_n) $fatal(1, "file not opened: the X16 does not start");

            // Status 0, as after a long reset: the slot is empty and the X16 has been reset
            new_crt; types[0] = 1; types[1] = 2; good_crt;
            r0 = n_resets;
            q_write(STATUS, 0);
            repeat (800) @(posedge cpu_clk);
            check_table(1);
            q_get(ANSWER, w);
            if (n_resets != r0 + 1 || !reset_n || w != 0) $fatal(1, "status 0: %0d resets, answer %0d", n_resets - r0, w);

            // An X16 reset alone changes nothing
            new_crt; types[0] = 1; types[1] = 2; good_crt;
            x16_reset = 1; #10000 x16_reset = 0; #10000 check_table(0); check_data(0);

            // QNICE reset in the middle of a file
            sent = 0; begin_file;
            repeat (1000) send(raw_byte(sent));
            @(posedge qnice_clk) #1 q_rst = 1;
            repeat (10) @(posedge qnice_clk);
            #1 q_rst = 0;
            repeat (800) @(posedge cpu_clk);
            check_table(1);
            if (!reset_n) $fatal(1, "QNICE reset: the X16 does not start");
            new_crt; types[2] = 3; good_crt;
            $display("part 7: file not opened, status 0, resets");
        end
    endtask

    // ---------------- Real ROM ----------------
    task send_file(input string name);
        integer fd, c;
        begin
            fd = $fopen(name, "rb");
            if (fd == 0) $fatal(1, "cannot open %s", name);
            sent = 0;
            begin_file;
            c = $fgetc(fd);
            while (c >= 0) begin send(c[7:0]); c = $fgetc(fd); end
            $fclose(fd);
            end_file(OK);
            $display("part %0d: %s, %0d bytes", part, name, sent);
        end
    endtask

    // Text screen in VERA's memory, as in tb_boot.sv
    function [7:0] ascii(input integer row, input integer col);
        reg [13:0] a;
        reg  [7:0] c;
        begin
            a = 14'h2C00 + row * 64 + col / 2;
            c = col % 2 == 0 ? {dut.u_vera.vram_if.main_ram.blk32_n1[a], dut.u_vera.vram_if.main_ram.blk32_n0[a]}
                             : {dut.u_vera.vram_if.main_ram.blk32_n5[a], dut.u_vera.vram_if.main_ram.blk32_n4[a]};
            ascii = (c >= 1 && c <= 26) ? c + 8'd64 : (c >= 32 && c < 64) ? c : 8'h7E;
        end
    endfunction
    function on_screen(input string text);
        integer row, col, k;
        reg     same;
        begin
            on_screen = 0;
            for (row = 0; row < 60; row = row + 1)
                for (col = 0; col <= 80 - text.len(); col = col + 1) begin
                    same = 1;
                    for (k = 0; k < text.len() && same; k = k + 1) if (ascii(row, col + k) !== text[k]) same = 0;
                    if (same) on_screen = 1;
                end
        end
    endfunction
    task show;
        integer row, col;
        for (row = 0; row < 20; row = row + 1) begin
            $write("|");
            for (col = 0; col < 80; col = col + 1) $write("%c", ascii(row, col));
            $write("|\n");
        end
    endtask
    task wait_text(input string text, input integer frames);
        integer n;
        begin
            n = 0;
            while (!on_screen(text)) begin
                @(negedge vs_n);
                n = n + 1;
                if (n > frames) begin show; $fatal(1, "not on the screen after %0d frames: %s; pc=%04x", frames, text, dut.cpu_pc); end
            end
        end
    endtask
    task key(input pressed, input [7:0] code);
        begin @(negedge cpu_clk) ps2_key = {~ps2_key[10], pressed, 1'b0, code}; @(negedge vs_n); end
    endtask

    integer n_cart = 0;                                         // instructions fetched from cartridge banks
    integer n_vector = 0;                                       // vectors pulled while a cartridge bank was selected
    always @(posedge cpu_clk) if (reset_n && dut.cpu_rdy) begin
        if (dut.cpu_sync && dut.kernal_cs && dut.rom_bank_r >= 32) n_cart = n_cart + 1;
    end
    reg vpb_was = 1;
    always @(posedge cpu_clk) begin
        vpb_was <= dut.cpu_vpb;
        if (reset_n && vpb_was && !dut.cpu_vpb && dut.rom_bank_r >= 32) n_vector = n_vector + 1;
    end

    task run_cartridge(input string counts);
        begin
            wait_text("CARTRIDGE TEST", 200);
            wait_text("PRESS A KEY FOR BASIC", 400);
            repeat (2) @(negedge vs_n);
            if (dut.u_lowram.mem[16'h07F0] !== 8'hAA || !on_screen("ALL OK") || !on_screen(counts)) begin
                show; $fatal(1, "the cartridge found an error: marker %02x, bank %0d", dut.u_lowram.mem[16'h07F0], dut.u_lowram.mem[16'h07F1]);
            end
            if (n_vector < 15) $fatal(1, "only %0d interrupts in cartridge banks", n_vector);
        end
    endtask
    task to_basic;
        begin
            if (on_screen("READY.")) $fatal(1, "BASIC without a key");
            key(1, 8'h29); key(0, 8'h29);
            wait_text("READY.", 100);
        end
    endtask

    localparam string CRT_BANKS = "BANKS FROM 33 ON: 002 ROM, 004 RAM, 217 MISSING", RAW_BANKS = "BANKS FROM 33 ON: 002 ROM, 000 RAM, 221 MISSING";

    integer   i, fd, got;
    reg [7:0] image [0:262143];
    initial begin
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
        if ((part >= 2 && part <= 4) || part == 8) begin
            fd = $fopen("rom.bin", "rb");
            if (fd == 0) $fatal(1, "cannot open rom.bin");
            got = $fread(image, fd);
            $fclose(fd);
            if (got != 262144) $fatal(1, "rom.bin: %0d bytes read, 262144 expected", got);
        end else begin
            for (i = 0; i < 262144; i = i + 1) image[i] = 8'hEA;
            image[0] = 8'h4C; image[1] = 8'h00; image[2] = 8'hC0;       // $C000: JMP $C000
            image[16'h3FFC] = 8'h00; image[16'h3FFD] = 8'hC0;
        end
        for (i = 0; i < 262144; i = i + 1) dut.u_rom.mem[i] = image[i];

        // Parts 2 to 6 load at once: the loader must wait for the SDRAM's start
        if (part == 1 || part == 7) begin wait (init_done); repeat (40) @(posedge cpu_clk); end
        else repeat (10) @(posedge cpu_clk);

        case (part)
            1: part_1;
            7: part_7;
            2: begin send_file("cart.crt"); run_cartridge(CRT_BANKS); show; to_basic; end
            3: begin
                send_file("cart.crt");
                wait_text("CARTRIDGE TEST", 200);
                x16_reset = 1; #20000 x16_reset = 0;
                @(negedge vs_n);
                n_vector = 0;
                for (i = 0; on_screen("CARTRIDGE TEST"); i = i + 1) begin   // the KERNAL clears the screen: no old text
                    if (i > 100) $fatal(1, "the screen is not cleared after the reset");
                    @(negedge vs_n);
                end
                run_cartridge(CRT_BANKS);
            end
            8: begin
                send_file("cart.crt");
                repeat (3) @(negedge vs_n);
                key(1, 8'h12);                                          // left Shift, held
                wait_text("READY.", 250);
                if (n_cart != 0 || on_screen("CARTRIDGE TEST")) $fatal(1, "Shift held: the cartridge ran");
                check_shift_table;
            end
            4: begin send_file("cart.bin"); run_cartridge(RAW_BANKS); to_basic; end
            5: begin new_crt; for (i = 0; i < 224; i = i + 1) types[i] = 1; good_crt; end
            6: begin send_raw(224 * 16384 + 1); end_file(LONG); check_table(1); end
            default: $fatal(1, "no part %0d", part);
        endcase
        if (max_waits * 20 > 200000) $fatal(1, "QNICE waited %0d clocks for one byte", max_waits);
        $display("part %0d: passed; longest wait %0d QNICE clocks", part, max_waits);
        $finish;
    end

    task check_shift_table;                                             // the cartridge is still there
        if (dut.cart_table[32] !== 2'b01 || dut.cart_table[35] !== 2'b11) $fatal(1, "table lost");
    endtask
endmodule
