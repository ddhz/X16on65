// Joysticks as SNES pads, with the real X16 ROM: joystick, paddle lines and M2M's key scan -> joypad.vhd -> x16_machine -> JOY() in BASIC.
//
// Run: scripts/sim.sh tb pad [+PART=n]
//
//   Part  1     every direction, fire and both paddle-line buttons on both ports, ALT + RESTORE as Start: JOY(0), JOY(1), JOY(2) on the screen
//   Part  2     no BASIC: limits and times of the paddle lines, menu open, X16 reset, keys switched off, ALT + RESTORE as Start or as NMI
//   Parts 3-12  buttons on keys switched on: each of the 80 keys, 8 per part. For the keys of the ROM's own keyboard pad JOY(1) must be JOY(0);
//               RESTORE alone presses nothing
//
// Expected values: the button table in README.md. In all parts the pads' wires are also checked at every clock: no other button, not
// even for one clock. main.vhd's wiring is checked by tb_main. Not run in xsim: too slow.
//
// sim-rom: rom.bin
// sim-parts: 12
// sim-deps: @x16 CORE/vhdl/keyboard.vhd CORE/vhdl/joypad.vhd
// sim-entities: keyboard joypad
`timescale 1ns/1ps
module tb_pad;
    reg cpu_clk = 0;    always #62.5 cpu_clk = ~cpu_clk;
    reg pix_clk = 0;    always #20   pix_clk = ~pix_clk;
    reg cpu_reset_n = 0;
    reg pix_reset_n = 0;

    // ---------------- M2M's scan: 80 keys, 112 clocks each ----------------
    reg  [79:0] keys = 0;
    integer     slot_cnt = 0;
    reg   [6:0] key_num = 0;
    int         key_num_int;
    assign      key_num_int = {25'd0, key_num};
    always @(posedge cpu_clk)
        if (slot_cnt < 111) slot_cnt <= slot_cnt + 1;
        else begin
            slot_cnt <= 0;
            key_num  <= (key_num == 79) ? 7'd0 : key_num + 7'd1;
        end

    // ---------------- Joysticks ----------------
    reg  [4:0]  stick1 = 0, stick2 = 0;                         // pressed: fire, up, down, left, right
    reg  [7:0]  pot [0:3];                                      // port 1 X, port 1 Y, port 2 X, port 2 Y
    initial for (int j = 0; j < 4; j = j + 1) pot[j] = 8'h00;
    reg         menu_open = 0, keys_on = 0;
    wire [11:0] joy1, joy2;

    joypad u_joypad (
        .clk_main_i(cpu_clk), .reset_n_i(cpu_reset_n), .menu_open_i(menu_open), .keys_on_i(keys_on), .mouse_i(2'b00),
        .joy_1_n_i(~stick1), .joy_2_n_i(~stick2), .pot1_x_i(pot[0]), .pot1_y_i(pot[1]), .pot2_x_i(pot[2]), .pot2_y_i(pot[3]),
        .key_num_i(key_num_int), .key_pressed_n_i(~keys[key_num]), .joy1_o(joy1), .joy2_o(joy2)
    );

    wire        nmi_req;                                        // counted only: the X16 does not get it here
    wire [10:0] ps2_key;
    wire  [4:0] queue_count;
    wire        vs_n;
    keyboard u_keyboard (
        .clk_main_i(cpu_clk), .reset_n_i(cpu_reset_n), .key_num_i(key_num_int), .key_pressed_n_i(~keys[key_num]),
        .alt_layer_i(1'b0),
        .queue_count_i(queue_count), .ps2_key_o(ps2_key), .nmi_req_o(nmi_req), .reset_req_o()
    );
    integer     nmis = 0;
    always @(posedge cpu_clk) if (nmi_req) nmis <= nmis + 1;

    reg c02;            // +C02: the 65C02 instead of the 65C816
    initial c02 = $test$plusargs("C02");
    x16_machine #(.SDRAM_ODDR(0)) dut (
        .cpu_65c02(c02),
        .cart_tab_we(1'b0), .cart_tab_bank(8'd0), .cart_tab_data(2'd0), .cart_ld_req(1'b0), .cart_ld_addr(23'd0), .cart_ld_data(8'd0), .cart_ld_ack(),
        .cpu_clk(cpu_clk), .cpu_reset_n(cpu_reset_n),
        .pix_clk(pix_clk), .pix_reset_n(pix_reset_n),
        .ram_2mb(1'b0), .mem_clk(1'b0), .sdram_rst(1'b1), .sdram_dq_i(16'd0),      // 512 KB, no SDRAM
        .sd_miso(1'b1), .rom_wr_clk(1'b0), .rom_wr_en(1'b0), .rom_wr_addr(18'd0), .rom_wr_data(8'd0),
        .smc_reset_req(), .smc_power_off_req(), .smc_act_led(),
        .ps2_key(ps2_key), .kbd_queue_count(queue_count), .nmi_req(1'b0),
        .ps2_mouse(25'd0), .ps2_mouse_wheel(8'd0), .joy1(joy1), .joy2(joy2), .rtc(65'd0),
        .vga_r(), .vga_g(), .vga_b(), .vga_hs_n(), .vga_vs_n(vs_n), .vga_de(), .audio_l(), .audio_r()
    );

    // ---------------- Buttons: wire and value in BASIC ----------------
    localparam [11:0] START = 12'h800, SELECT = 12'h400, R = 12'h200, L = 12'h100, Y = 12'h080, X = 12'h040, B = 12'h020, A = 12'h010,
                      UP = 12'h008, DOWN = 12'h004, LEFT = 12'h002, RIGHT = 12'h001;
    function integer basic(input [11:0] w);
        basic = (w & START ? 16 : 0) + (w & SELECT ? 32 : 0) + (w & R ? 256 : 0) + (w & L ? 512 : 0) + (w & Y ? 64 : 0) + (w & X ? 1024 : 0)
              + (w & B ? 128 : 0) + (w & A ? 2048 : 0) + (w & UP ? 8 : 0) + (w & DOWN ? 4 : 0) + (w & LEFT ? 2 : 0) + (w & RIGHT ? 1 : 0);
    endfunction

    reg [11:0] allowed1 = 0, allowed2 = 0;                      // wires that may be active now
    always @(negedge cpu_clk)
        if ((joy1 & ~allowed1) != 0 || (joy2 & ~allowed2) != 0)
            $fatal(1, "wrong button: pads %03x %03x, allowed %03x %03x; keys %020x", joy1, joy2, allowed1, allowed2, keys);
    task wires(input string what, input [11:0] w1, input [11:0] w2);
        if (joy1 !== w1 || joy2 !== w2) $fatal(1, "%s: pads %03x %03x, expected %03x %03x", what, joy1, joy2, w1, w2);
    endtask

    // ---------------- Screen and KERNAL's keyboard buffer (from tb_sound) ----------------
    function [7:0] screen_code(input integer row, input integer col);
        reg [13:0] a;
        begin
            a = 14'h2C00 + row * 64 + col / 2;
            screen_code = col % 2 == 0 ? {dut.u_vera.vram_if.main_ram.blk32_n1[a], dut.u_vera.vram_if.main_ram.blk32_n0[a]}
                                       : {dut.u_vera.vram_if.main_ram.blk32_n5[a], dut.u_vera.vram_if.main_ram.blk32_n4[a]};
        end
    endfunction
    function integer rows_with(input string s);                 // rows that begin with s (letters, digits, dot)
        integer row, col;
        reg     same;
        reg [7:0] c;
        begin
            rows_with = 0;
            for (row = 0; row < 60; row = row + 1) begin
                same = 1;
                for (col = 0; col < s.len(); col = col + 1) begin
                    c = s[col];
                    if (screen_code(row, col) !== (c >= 8'h40 ? c - 8'h40 : c)) same = 0;
                end
                if (same) rows_with = rows_with + 1;
            end
        end
    endfunction
    task show;
        integer row, col;
        reg [7:0] c;
        for (row = 0; row < 40; row = row + 1) begin
            for (col = 0; col < 80; col = col + 1) begin
                c = screen_code(row, col);
                $write("%c", c < 32 ? c + 8'd64 : c < 64 ? c : 8'h20);
            end
            $write("\n");
        end
    endtask

    localparam integer KEYD = 19'h00800, NDX = 19'h0080A;       // KERNAL R49: keyd = $A800, ndx = $A80A in RAM bank 0
    task enter(input string s);                                 // a line and RETURN; the buffer holds 10 characters
        integer k;
        for (k = 0; k <= s.len(); k = k + 1) begin
            if (k % 8 == 0) wait_buffer;
            @(negedge cpu_clk);
            dut.u_bankram.mem[KEYD + k % 8] = k == s.len() ? 8'h0D : s[k];
            if (k % 8 == 7 || k == s.len()) dut.u_bankram.mem[NDX] = k % 8 + 1;
        end
    endtask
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


    function integer rows_equal(input string s);                // rows with s and nothing else
        integer row, col;
        reg     same;
        begin
            rows_equal = 0;
            for (row = 0; row < 60; row = row + 1) begin
                same = 1;
                for (col = 0; col < 80; col = col + 1)
                    if (screen_code(row, col) !== (col < s.len() ? s[col] : 8'h20)) same = 0;      // digits, space, minus
                if (same) rows_equal = rows_equal + 1;
            end
        end
    endfunction

    // JOY(0), JOY(1) and JOY(2), as STR$ writes them, within 12 frames
    task expect_joy(input string what, input integer j0, input [11:0] w1, input [11:0] w2);
        string  s;
        integer k;
        begin
            s = $sformatf("%0d %0d %0d", j0, basic(w1), basic(w2));
            if (j0 >= 0) s = {" ", s};
            k = 0;
            while (rows_equal(s) != 1 && k < 48) begin repeat (33_000) @(negedge cpu_clk); k = k + 1; end
            if (rows_equal(s) != 1) begin show; $fatal(1, "%s: not on the screen: '%s'", what, s); end
            wires(what, w1, w2);
        end
    endtask

    task clocks(input integer n);  repeat (n) @(negedge cpu_clk);  endtask
    task scans(input integer n);   clocks(n * 8960);               endtask
    localparam integer MS = 8000;

    // One input of a joystick, pressed and released, seen by BASIC
    task try_line(input string what, input integer port, input integer line, input [11:0] w);  // line 0-4: stick, 5: POTX, 6: POTY
        reg [11:0] w1, w2;
        begin
            w1 = port == 1 ? w : 12'd0;
            w2 = port == 2 ? w : 12'd0;
            allowed1 = w1; allowed2 = w2;
            if (line > 4)       pot[2 * (port - 1) + line - 5] = 8'hFF;
            else if (port == 1) stick1[line] = 1;
            else                stick2[line] = 1;
            expect_joy($sformatf("port %0d %s", port, what), -1, w1, w2);
            stick1 = 0; stick2 = 0;
            for (int j = 0; j < 4; j = j + 1) pot[j] = 8'h00;
            clocks(4 * MS);
            allowed1 = 0; allowed2 = 0;
            expect_joy($sformatf("port %0d %s released", port, what), -1, 0, 0);
            $display("port %0d %s: %0d", port, what, basic(w));
        end
    endtask

    // ---------------- Keys ----------------
    function [11:0] key_button(input integer k);
        case (k)
            1:       key_button = START;                        // RETURN
            15:      key_button = SELECT;                       // left Shift
            10:      key_button = Y;                            // A
            12, 61:  key_button = B;                            // Z, MEGA
            13:      key_button = X;                            // S
            23, 58:  key_button = A;                            // X, CTRL
            18:      key_button = L;                            // D
            20:      key_button = R;                            // C
            default: key_button = 0;
        endcase
    endfunction
    function [11:0] rom_direction(input integer k);             // JOY(0) only
        rom_direction = k == 73 ? UP : k == 7 ? DOWN : k == 74 ? LEFT : k == 2 ? RIGHT : 12'd0;
    endfunction
    function [11:0] rom_button(input integer k);                // JOY(0)
        rom_button = key_button(k) | rom_direction(k);
    endfunction
    task try_key(input integer k, input on_screen);
        begin
            allowed1 = key_button(k);
            keys[k]  = 1;
            clocks(3 * 134_400);                                // 3 frames: the KERNAL has seen the key
            if (on_screen) expect_joy($sformatf("key %0d", k), basic(rom_button(k)), key_button(k), 0);
            wires($sformatf("key %0d", k), key_button(k), 0);
            keys[k]  = 0;
            scans(3);
            allowed1 = 0;
            clocks(2 * 134_400);
            if (on_screen) expect_joy($sformatf("key %0d released", k), 0, 0, 0);
            $display("key %0d: %0d", k, basic(key_button(k)));
        end
    endtask

    // ---------------- Part 2 ----------------
    localparam integer CTRL_KEY = 58, MEGA_KEY = 61, STOP_KEY = 63, ALT_KEY = 66, RESTORE_KEY = 75;
    localparam [79:0] START_KEYS = 80'd1 << ALT_KEY | 80'd1 << RESTORE_KEY;
    localparam [7*10-1:0] PAD_KEYS = {7'd1, 7'd15, 7'd10, 7'd12, 7'd61, 7'd13, 7'd23, 7'd58, 7'd18, 7'd20};
    task limits;
        integer j;
        begin
            // values: 224 is pressed, 223 is not (a 1351 mouse gives 64 to 191)
            pot[0] = 223; pot[1] = 191; pot[2] = 64; pot[3] = 1;
            clocks(10 * MS);
            wires("values of 223 and less", 0, 0);
            allowed1 = A | X; allowed2 = A | X;
            for (j = 0; j < 4; j = j + 1) pot[j] = 224;
            clocks(3 * MS + 10);
            wires("value 224", A | X, A | X);
            // a break of 2.9 ms, both ways, changes nothing
            for (j = 0; j < 4; j = j + 1) pot[j] = 0;
            clocks(29 * MS / 10);
            for (j = 0; j < 4; j = j + 1) pot[j] = 255;
            clocks(5 * MS);
            wires("still pressed after a break", A | X, A | X);
            for (j = 0; j < 4; j = j + 1) pot[j] = 0;
            clocks(3 * MS + 10);
            allowed1 = 0; allowed2 = 0;
            wires("released", 0, 0);
            repeat (3) begin
                for (j = 0; j < 4; j = j + 1) pot[j] = 255;
                clocks(29 * MS / 10);
                for (j = 0; j < 4; j = j + 1) pot[j] = 0;
                clocks(1);
            end
            clocks(5 * MS);
            $display("paddle lines: limits and times");
        end
    endtask
    task hold_all;                                              // everything on both ports
        begin
            allowed1 = 12'h07F; allowed2 = 12'h07F;
            stick1 = 5'h1F; stick2 = 5'h1F;
            for (int j = 0; j < 4; j = j + 1) pot[j] = 255;
            clocks(4 * MS);
            wires("everything held", 12'h07F, 12'h07F);
        end
    endtask
    task release_all;
        begin
            stick1 = 0; stick2 = 0; keys = 0;
            for (int j = 0; j < 4; j = j + 1) pot[j] = 8'h00;
            clocks(4 * MS);
            allowed1 = 0; allowed2 = 0;
            wires("everything released", 0, 0);
        end
    endtask

    // RESTORE with its partners for the NMI. `allowed1` is 0 except where Start is right, so that not even one clock of it passes.
    task nmi_combination(input string what, input [79:0] partners);
        integer n;
        begin
            // partners first, RESTORE released last
            n = nmis; allowed1 = 0;
            keys = partners; scans(3);
            keys = keys | START_KEYS; scans(4);
            if (nmis != n + 1) $fatal(1, "%s: no NMI", what);
            keys = 0; keys = keys | START_KEYS; scans(4);
            wires({what, ", RESTORE released last"}, 0, 0);
            // all in the same scan
            keys = 0; scans(3); n = nmis;
            keys = partners; keys = keys | START_KEYS; scans(4);
            if (nmis != n + 1) $fatal(1, "%s together: no NMI", what);
            keys = 0; scans(3);
            // RESTORE first: Start until the partners come, and not again when they go
            n = nmis; allowed1 = START;
            keys = keys | START_KEYS; scans(3);
            wires({what, ", RESTORE first"}, START, 0);
            keys = keys | partners; scans(2);
            allowed1 = 0;
            scans(3);
            wires({what, ", partners second"}, 0, 0);
            if (nmis != n + 1) $fatal(1, "%s, RESTORE first: no NMI", what);
            keys = 0; keys = keys | START_KEYS; scans(4);
            wires({what, ", partners released"}, 0, 0);
            keys = 0; scans(3);
        end
    endtask
    task restore_start;
        integer n;
        begin
            for (int on = 0; on < 2; on = on + 1) begin
                keys_on = on != 0;
                n = nmis;
                allowed1 = START;
                keys = keys | START_KEYS; scans(20);
                wires("RESTORE", START, 0);
                keys = 0; scans(2);
                allowed1 = 0; scans(2);
                wires("RESTORE released", 0, 0);
                if (nmis != n) $fatal(1, "RESTORE alone: NMI");
            end
            // one key alone does nothing; both, in either order, are Start until the first one goes
            for (int alt = 0; alt < 2; alt = alt + 1) begin
                keys = 0; keys[alt ? ALT_KEY : RESTORE_KEY] = 1; scans(4);
                wires("ALT or RESTORE alone", 0, 0);
                allowed1 = START; keys = START_KEYS; scans(3);
                wires("then both", START, 0);
                keys[alt ? ALT_KEY : RESTORE_KEY] = 0; scans(2);
                allowed1 = 0; scans(2);
                wires("the first one released", 0, 0);
                keys = 0; scans(3);
            end
            keys_on = 0;                                        // or CTRL and MEGA would press A and B
            nmi_combination("RUN/STOP + RESTORE", 80'd1 << STOP_KEY);
            nmi_combination("CTRL + MEGA + RESTORE", 80'd1 << CTRL_KEY | 80'd1 << MEGA_KEY);
            // CTRL or MEGA alone is no NMI
            n = nmis; allowed1 = START;
            keys[CTRL_KEY] = 1; keys = keys | START_KEYS; scans(3); wires("CTRL + RESTORE", START, 0);
            keys = 0; scans(3);
            keys[MEGA_KEY] = 1; keys = keys | START_KEYS; scans(3); wires("MEGA + RESTORE", START, 0);
            if (nmis != n) $fatal(1, "RESTORE with one of CTRL and MEGA: NMI");
            keys = 0; scans(3);
            // menu, and a reset with RESTORE held
            keys = keys | START_KEYS; scans(3);
            menu_open = 1; clocks(2); allowed1 = 0; scans(3);
            keys = 0; scans(3); menu_open = 0; scans(3);        // M2M releases the keys in the menu
            wires("after the menu", 0, 0);
            allowed1 = START; keys = keys | START_KEYS; scans(3);
            wires("before the reset", START, 0);
            @(negedge cpu_clk) begin cpu_reset_n = 0; pix_reset_n = 0; end
            clocks(2); allowed1 = 0; clocks(100);
            start; scans(8);
            wires("held since the reset", 0, 0);
            keys = 0; scans(3);
            allowed1 = START; keys = keys | START_KEYS; scans(3);
            wires("pressed again after the reset", START, 0);
            release_all;
            $display("ALT + RESTORE: Start; NMI with its partners");
        end
    endtask

    // ---------------- Sequence ----------------
    integer   i, rom, got, part;
    reg [7:0] image [0:262143];
    task start;                                                 // x16_reset.vhd's order: the CPU leaves last
        begin
            @(negedge pix_clk) pix_reset_n = 1;
            repeat (16) @(posedge cpu_clk);
            @(negedge cpu_clk) cpu_reset_n = 1;
        end
    endtask
    initial begin
        if (!$value$plusargs("PART=%d", part)) $fatal(1, "+PART=1 to 12");
        for (i = 0; i < 40704;  i = i + 1) dut.u_lowram.mem[i]  = 8'h00;
        for (i = 0; i < 524288; i = i + 1) dut.u_bankram.mem[i] = 8'h00;
        rom = $fopen("rom.bin", "rb");
        if (rom == 0) $fatal(1, "cannot open rom.bin");
        got = $fread(image, rom);
        $fclose(rom);
        if (got != 262144) $fatal(1, "rom.bin: %0d bytes read, 262144 expected", got);
        for (i = 0; i < 262144; i = i + 1) dut.u_rom.mem[i] = image[i];
        repeat (100) @(posedge cpu_clk);
        start;

        if (part == 2) begin
            scans(3);
            limits;
            // the menu releases everything at once, although it is still held; back 3 ms after the menu
            hold_all;
            menu_open = 1;
            clocks(2);
            allowed1 = 0; allowed2 = 0;
            clocks(20 * MS);
            menu_open = 0;
            allowed1 = 12'h07F; allowed2 = 12'h07F;
            clocks(2);
            wires("menu closed, paddle lines wait", 12'h02F, 12'h02F);
            clocks(4 * MS);
            wires("menu closed", 12'h07F, 12'h07F);
            release_all;
            $display("menu: releases everything");
            // the keys are off, then on
            for (i = 0; i < 10; i = i + 1) keys[PAD_KEYS[7 * i +: 7]] = 1;
            scans(4);
            keys = 0;
            scans(2);
            $display("keys off: no button");
            keys_on = 1;
            // Z and fire are the same button; one of them is enough
            allowed1 = B;
            keys[12] = 1; stick1[4] = 1;
            scans(3);
            stick1[4] = 0;
            scans(1);
            wires("Z still held after fire", B, 0);
            keys[61] = 1;
            scans(3);
            keys[12] = 0;
            scans(3);
            wires("MEGA still held after Z", B, 0);
            release_all;
            // CTRL + MEGA are still held after the reset they asked for: no buttons until they are pressed again
            allowed1 = A | B | UP;
            keys[CTRL_KEY] = 1; keys[MEGA_KEY] = 1; stick1[3] = 1;
            scans(3);
            wires("CTRL + MEGA + up", A | B | UP, 0);
            @(negedge cpu_clk) begin cpu_reset_n = 0; pix_reset_n = 0; end
            clocks(2);
            allowed1 = 0;
            clocks(100);
            allowed1 = UP;
            start;
            scans(6);
            wires("after the reset", UP, 0);
            keys[MEGA_KEY] = 0;
            scans(3);
            allowed1 = UP | B;
            keys[MEGA_KEY] = 1;
            scans(3);
            wires("MEGA pressed again", UP | B, 0);
            release_all;
            $display("reset: held keys are ignored until released");
            restore_start;
        end else begin
            i = 0;
            while (rows_with("READY.") != 1) begin
                @(negedge vs_n);
                i = i + 1;
                if (i > 120) begin show; $fatal(1, "no READY."); end
            end
            repeat (3) @(negedge vs_n);
            enter("1 LOCATE20:?STR$(JOY(0))STR$(JOY(1))STR$(JOY(2))\"          \":GOTO1");
            enter("RUN");
            expect_joy("nothing pressed", -1, 0, 0);
            if (part == 1) begin
                for (i = 1; i <= 2; i = i + 1) begin
                    try_line("up",    i, 3, UP);
                    try_line("down",  i, 2, DOWN);
                    try_line("left",  i, 1, LEFT);
                    try_line("right", i, 0, RIGHT);
                    try_line("fire",  i, 4, B);
                    try_line("POTX",  i, 5, A);
                    try_line("POTY",  i, 6, X);
                end
                // Start by ALT + RESTORE, "Pad buttons on keys" off. The X16 has seen a key, ALT, so JOY(0) is present, but without a button
                allowed1 = START; keys = keys | START_KEYS;
                expect_joy("ALT + RESTORE", 0, START, 0);
                keys = 0; scans(3); allowed1 = 0;
                expect_joy("ALT + RESTORE released", 0, 0, 0);
                // both ports at the same time
                allowed1 = UP | RIGHT | B | X; allowed2 = DOWN | LEFT | A;
                stick1 = 5'b11001; pot[1] = 255; stick2 = 5'b00110; pot[2] = 255;
                expect_joy("both ports", 0, allowed1, allowed2);
            end else begin
                keys_on = 1;
                keys[60] = 1; scans(3); keys[60] = 0;           // from the first key on, JOY(0) is present
                expect_joy("first key", 0, 0, 0);
                for (i = 8 * (part - 3); i < 8 * (part - 2); i = i + 1)
                    if (i != 63 && i != 64) try_key(i, 1);
                if (part == 11) try_key(64, 0);                  // NO SCROLL changes the screen mode
                if (part == 10) begin
                    try_key(63, 0);                             // RUN/STOP ends the program (seen here: READY. without BREAK)
                    repeat (10) @(negedge vs_n);
                    if (rows_with("READY.") != 2) begin show; $fatal(1, "RUN/STOP did not break the program"); end
                end
            end
        end
        $display("tb_pad part %0d: passed", part);
        $finish;
    end

    initial begin
        #20_000_000_000;                                        // 20 s
        $fatal(1, "timeout");
    end
endmodule
