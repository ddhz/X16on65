// A 1351 mouse as the X16's PS/2 mouse, with the real X16 ROM: paddle values, fire and up as M2M gives them -> mouse.vhd, joypad.vhd
// -> x16_machine -> MX, MY and MB in BASIC.
//
// Run: scripts/sim.sh tb mouse [+PART=n]
//
//   Part 1  MOUSE 1 in BASIC, the mouse in port 1: slow movements in four directions and across, over the wrap-around; buttons
//   Part 2  the same, fast, and up to the edge of the screen. Every step must arrive
//   Part 3  as part 1, port 2
//   Part 4  as part 2, port 2
//   Part 5  no BASIC, the packets themselves: when a mouse is there and when not, pulled out and put in, faster than a packet can
//           tell, menu open, X16 reset, two mice, a gamepad in the same port afterwards
//
// The model follows descriptions of the 1351, not a real one: the directions are as sure as those, no more.
// In all parts, at every clock: packets at least 20 ms apart, well formed, none while the mouse rests; no wrong pad button.
// main.vhd's wiring is checked by tb_main. Not run in xsim: too slow.
//
// sim-rom: rom.bin
// sim-parts: 5
// sim-deps: @x16 CORE/vhdl/keyboard.vhd CORE/vhdl/joypad.vhd CORE/vhdl/mouse.vhd
// sim-entities: keyboard joypad mouse
`timescale 1ns/1ps
module tb_mouse;
    reg cpu_clk = 0;    always #62.5 cpu_clk = ~cpu_clk;
    reg pix_clk = 0;    always #20   pix_clk = ~pix_clk;
    reg cpu_reset_n = 0;
    reg pix_reset_n = 0;
    localparam integer MS = 8000;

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


    // ---------------- Mice and joysticks. Index 0 = port 1 ----------------
    reg         plugged [0:1];
    integer     x [0:1], y [0:1];                               // position in steps, right and up positive
    integer     to_x [0:1], to_y [0:1];                         // moves there,
    integer     speed = 1, every = 1;                           // `speed` steps in every `every`-th measurement
    reg   [4:0] stick [0:1];                                    // pressed: fire, up, down, left, right
    reg   [7:0] other [0:3];                                    // paddle values of a port without a mouse
    reg   [7:0] pot [0:3];                                      // port 1 X, port 1 Y, port 2 X, port 2 Y
    initial for (int j = 0; j < 4; j = j + 1) begin
        plugged[j / 2] = 0; stick[j / 2] = 0; other[j] = 0; pot[j] = 0;
        x[j / 2] = 5 + j; y[j / 2] = 60 - j; to_x[j / 2] = 5 + j; to_y[j / 2] = 60 - j;
    end

    function integer toward(input integer from, input integer target);
        toward = target > from + speed ? from + speed : target < from - speed ? from - speed : target;
    endfunction
    function [7:0] line(input integer steps);                   // 64 to 191 as a C64 measures it, bit 0 noise; M2M inverts it
        reg [6:0] v;
        begin
            v    = {steps[5:0], 1'($urandom)};
            line = 8'd255 - (8'd64 + {1'b0, v});
        end
    endfunction

    // A measurement every 514 us. The bits of a value arrive at two clocks, any bit at either
    integer     tick = 0, n_meas = 0;
    reg   [7:0] target [0:3];
    initial for (int j = 0; j < 4; j = j + 1) target[j] = 0;
    always @(posedge cpu_clk) begin
        tick <= tick == 4111 ? 0 : tick + 1;
        if (tick == 0) begin
            n_meas <= n_meas + 1;
            for (int p = 0; p < 2; p = p + 1) begin
                if (n_meas % every == 0) begin
                    x[p] = toward(x[p], to_x[p]);
                    y[p] = toward(y[p], to_y[p]);
                end
                target[2 * p]     = plugged[p] ? line(x[p]) : other[2 * p];
                target[2 * p + 1] = plugged[p] ? line(y[p]) : other[2 * p + 1];
            end
            for (int j = 0; j < 4; j = j + 1) begin
                automatic reg [7:0] late = 8'($urandom);
                pot[j] <= (pot[j] & late) | (target[j] & ~late);
            end
        end
        if (tick == 1) for (int j = 0; j < 4; j = j + 1) pot[j] <= target[j];
    end

    reg         menu_open = 0, keys_on = 0;
    wire [11:0] joy1, joy2;
    wire  [1:0] there;                                          // 0 = port 1
    wire [24:0] ps2_mouse;

    mouse u_mouse (
        .clk_main_i(cpu_clk), .reset_n_i(cpu_reset_n), .menu_open_i(menu_open),
        .joy_1_fire_n_i(~stick[0][4]), .joy_1_up_n_i(~stick[0][3]), .joy_2_fire_n_i(~stick[1][4]), .joy_2_up_n_i(~stick[1][3]),
        .pot1_x_i(pot[0]), .pot1_y_i(pot[1]), .pot2_x_i(pot[2]), .pot2_y_i(pot[3]), .mouse_o(there), .ps2_mouse_o(ps2_mouse)
    );
    joypad u_joypad (
        .clk_main_i(cpu_clk), .reset_n_i(cpu_reset_n), .menu_open_i(menu_open), .keys_on_i(keys_on), .mouse_i(there),
        .joy_1_n_i(~stick[0]), .joy_2_n_i(~stick[1]), .pot1_x_i(pot[0]), .pot1_y_i(pot[1]), .pot2_x_i(pot[2]), .pot2_y_i(pot[3]),
        .key_num_i(key_num_int), .key_pressed_n_i(~keys[key_num]), .joy1_o(joy1), .joy2_o(joy2)
    );

    wire [10:0] ps2_key;
    wire  [4:0] queue_count;
    wire        vs_n;
    keyboard u_keyboard (
        .clk_main_i(cpu_clk), .reset_n_i(cpu_reset_n), .key_num_i(key_num_int), .key_pressed_n_i(~keys[key_num]),
        .alt_layer_i(1'b0),
        .queue_count_i(queue_count), .ps2_key_o(ps2_key), .nmi_req_o(), .reset_req_o()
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
        .smc_reset_req(), .smc_power_off_req(), .smc_act_led(),
        .ps2_key(ps2_key), .kbd_queue_count(queue_count), .nmi_req(1'b0),
        .ps2_mouse(ps2_mouse), .ps2_mouse_wheel(8'd0), .joy1(joy1), .joy2(joy2), .rtc(65'd0),
        .vga_r(), .vga_g(), .vga_b(), .vga_hs_n(), .vga_vs_n(vs_n), .vga_de(), .audio_l(), .audio_r()
    );


    // ---------------- Every packet ----------------
    localparam [11:0] X = 12'h040, B = 12'h020, A = 12'h010, UP = 12'h008;
    integer     clock = 0, last = -1_000_000, n_packets = 0, sum_x = 0, sum_y = 0, largest = 0;
    reg         toggle = 0, quiet = 0;                          // quiet: no packet may come
    reg   [2:0] btn = 0;                                        // in the last packet: middle, right, left
    integer     dx, dy;
    reg  [11:0] allowed1 = 0, allowed2 = 0;                     // pad wires that may be active now
    always @(negedge cpu_clk) begin
        clock = clock + 1;
        if (!cpu_reset_n) begin
            toggle = 0; btn = 0;
            if (ps2_mouse[24]) $fatal(1, "toggle not 0 in the reset");
        end else if (ps2_mouse[24] != toggle) begin
            toggle = ps2_mouse[24];
            dx = {{24{ps2_mouse[4]}}, ps2_mouse[15:8]};
            dy = {{24{ps2_mouse[5]}}, ps2_mouse[23:16]};
            if (quiet) $fatal(1, "packet %06x at rest", ps2_mouse[23:0]);
            if (ps2_mouse[3:2] !== 2'b10 || ps2_mouse[7:6] !== 2'b00) $fatal(1, "status %02x", ps2_mouse[7:0]);
            if (clock - last < 20 * MS) $fatal(1, "%0d clocks after the last packet", clock - last);
            if (dx == 0 && dy == 0 && ps2_mouse[2:0] == btn) $fatal(1, "packet without news");
            last = clock; n_packets = n_packets + 1;
            btn = ps2_mouse[2:0];
            sum_x = sum_x + dx; sum_y = sum_y + dy;
            if (dx > largest) largest = dx;
            if (dx < -largest) largest = -dx;
        end
        if ((joy1 & ~allowed1) != 0 || (joy2 & ~allowed2) != 0)
            $fatal(1, "wrong button: pads %03x %03x, allowed %03x %03x", joy1, joy2, allowed1, allowed2);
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


    task clocks(input integer n);  repeat (n) @(negedge cpu_clk);  endtask

    // Move by (mx, my) steps; back when the mouse rests and the last packet is out
    task move(input integer p, input integer mx, input integer my, input integer sp, input integer ev);
        begin
            quiet = 0;
            speed = sp; every = ev;
            to_x[p] = x[p] + mx; to_y[p] = y[p] + my;
            while (x[p] != to_x[p] || y[p] != to_y[p]) clocks(100);
            clocks(45 * MS);
        end
    endtask

    // ---------------- BASIC ----------------
    integer ex = 319, ey = 239;                                 // where the pointer must be: `MOUSE 1` puts it in the middle
    task expect_mouse(input string what, input integer b);      // MX, MY, MB as STR$ writes them, within 12 frames
        string  s;
        integer k;
        begin
            quiet = 1;                                          // noise alone must not make a packet
            s = $sformatf(" %0d %0d %0d", ex, ey, b);
            k = 0;
            while (rows_equal(s) != 1 && k < 48) begin repeat (33_000) @(negedge cpu_clk); k = k + 1; end
            clocks(2 * 134_400);
            if (rows_equal(s) != 1) begin show; $fatal(1, "%s: not on the screen: '%s'", what, s); end
            quiet = 0;
            $display("%s:%s", what, s);
        end
    endtask
    task go(input string what, input integer p, input integer mx, input integer my, input integer sp, input integer ev);
        begin
            move(p, mx, my, sp, ev);
            ex = ex + mx; ey = ey - my;                         // the screen's y grows downwards
            if (ex < 0) ex = 0;
            if (ex > 639) ex = 639;
            if (ey < 0) ey = 0;
            if (ey > 479) ey = 479;
            expect_mouse(what, 0);
        end
    endtask
    task press(input string what, input integer p, input [4:0] lines, input integer b);
        begin
            stick[p] = lines;
            clocks(45 * MS);
            expect_mouse(what, b);
        end
    endtask

    task basic(input integer p, input fast);
        integer n;
        begin
            plugged[p] = 1;
            n = 0;
            while (rows_with("READY.") != 1) begin
                @(negedge vs_n);
                n = n + 1;
                if (n > 120) begin show; $fatal(1, "no READY."); end
            end
            if (there !== 2'b01 << p) $fatal(1, "mouse in port %0d not seen: %b", p + 1, there);
            repeat (3) @(negedge vs_n);
            enter("MOUSE1");
            enter("1 LOCATE20:?STR$(MX)STR$(MY)STR$(MB)\"          \":GOTO1");
            enter("RUN");
            expect_mouse("MOUSE 1", 0);
            if (!fast) begin
                go("right, slow",          p,   40,    0,  1, 10);  // 5 ms per step
                go("left, slow",           p,  -30,    0,  1, 10);
                go("up, slow",             p,    0,   40,  1, 10);
                go("down, slow",           p,    0,  -50,  1, 10);
                go("one step",             p,    1,    0,  1,  1);
                go("one step back",        p,   -1,    0,  1,  1);
                go("right and up",         p,  100,   70,  1,  1);  // 39 steps per packet
                press("left button",  p, 5'b10000, 1);
                press("both buttons", p, 5'b11000, 3);
                press("right button", p, 5'b01000, 2);
                press("no button",    p, 5'b00000, 0);
            end else begin
                go("left, fast",           p, -300,    0,  5,  1);  // 195 steps per packet: more than 127
                go("right, fast",          p,  560,    0,  5,  1);
                go("up, fast",             p,    0,  150,  5,  1);
                go("down, fast",           p,    0, -380,  5,  1);
                go("left and up, faster",  p, -450,  300, 12,  1);  // 467 steps per packet: over several packets
                if (largest <= 127) $fatal(1, "no packet had more than 127 steps");
                go("over the right edge",  p,  700,    0,  5,  1);
                go("back from the edge",   p,  -39,    0,  1,  1);
            end
        end
    endtask

    // ---------------- Part 2 ----------------
    integer from_x, from_y, from_n;
    task mark;  begin from_x = sum_x; from_y = sum_y; from_n = n_packets; end  endtask
    task check(input string what, input [1:0] ports, input integer mx, input integer my, input [2:0] b);
        begin
            if (there !== ports)                               $fatal(1, "%s: mice in ports %b, expected %b", what, there, ports);
            if (sum_x - from_x != mx || sum_y - from_y != my)
                $fatal(1, "%s: moved by %0d, %0d, expected %0d, %0d", what, sum_x - from_x, sum_y - from_y, mx, my);
            if (btn !== b)                                     $fatal(1, "%s: buttons %b, expected %b", what, btn, b);
            mark;
            $display("%s: ok", what);
        end
    endtask
    task pads(input string what, input [11:0] w1, input [11:0] w2);
        if (joy1 !== w1 || joy2 !== w2) $fatal(1, "%s: pads %03x %03x, expected %03x %03x", what, joy1, joy2, w1, w2);
    endtask

    task packets;
        begin
            // No mouse: nothing connected, one line in the middle, gamepad buttons
            quiet = 1;
            other[0] = 8'd128; other[2] = 8'd128;
            clocks(70 * MS);
            check("one paddle line in the middle", 2'b00, 0, 0, 0);
            allowed1 = A | X | B | UP;
            other[0] = 8'hFF; other[1] = 8'hFF; other[2] = 0; stick[0] = 5'b11000;
            clocks(70 * MS);
            pads("gamepad", A | X | B | UP, 0);
            check("gamepad", 2'b00, 0, 0, 0);
            other[0] = 0; other[1] = 0; stick[0] = 5'b10000;
            clocks(5 * MS);
            allowed1 = B;

            // Put in, with the left button held: recognised after 50 ms
            plugged[0] = 1;
            clocks(45 * MS);
            check("not yet a mouse", 2'b00, 0, 0, 0);
            pads("not yet a mouse", B, 0);
            quiet = 0;
            clocks(10 * MS);
            allowed1 = 0;
            check("mouse put in", 2'b01, 0, 0, 3'b001);
            pads("mouse put in", 0, 0);
            keys_on = 1; allowed1 = B; keys[12] = 1;            // Z still presses joystick 1's B
            clocks(5 * MS);
            pads("key Z with a mouse", B, 0);
            keys[12] = 0;
            clocks(5 * MS);
            keys_on = 0; allowed1 = 0;
            pads("key released", 0, 0);
            stick[0] = 0;
            clocks(25 * MS);
            check("button released", 2'b01, 0, 0, 0);

            // 30 steps per measurement is the fastest that noise cannot turn into the other direction; 1200 steps in 20 ms
            move(0,  1200, -1200, 30, 1); clocks(100 * MS);
            check("very fast right and down", 2'b01, 1200, -1200, 0);
            move(0, -1200,  1200, 30, 1); clocks(100 * MS);
            check("very fast left and up", 2'b01, -1200, 1200, 0);
            if (largest != 255) $fatal(1, "largest packet: %0d", largest);
            quiet = 1;
            clocks(200 * MS);
            check("at rest, noise only", 2'b01, 0, 0, 0);
            if (n_packets != from_n) $fatal(1, "packets at rest");

            // A short break is no pulling out; the position after it counts
            plugged[0] = 0;
            clocks(5 * MS);
            plugged[0] = 1;
            clocks(30 * MS);
            check("break of 5 ms", 2'b01, 0, 0, 0);

            // Pulled out with a button held, put in at another position
            quiet = 0;
            stick[0] = 5'b01000;
            clocks(25 * MS);
            check("right button", 2'b01, 0, 0, 3'b010);
            plugged[0] = 0; stick[0] = 0;
            clocks(35 * MS);
            check("pulled out", 2'b00, 0, 0, 0);
            x[0] = x[0] + 20; to_x[0] = x[0]; y[0] = y[0] - 13; to_y[0] = y[0];
            quiet = 1;
            plugged[0] = 1;
            clocks(80 * MS);
            check("put in elsewhere", 2'b01, 0, 0, 0);

            // Menu: button released, movement forgotten; the button comes back, the movement does not
            quiet = 0;
            stick[0] = 5'b10000;
            clocks(25 * MS);
            check("button before the menu", 2'b01, 0, 0, 3'b001);
            menu_open = 1;
            clocks(25 * MS);
            check("menu open", 2'b01, 0, 0, 0);
            quiet = 1;
            speed = 3; every = 1; to_x[0] = x[0] + 200; to_y[0] = y[0] + 100;
            clocks(80 * MS);
            check("moved in the menu", 2'b01, 0, 0, 0);
            quiet = 0;
            menu_open = 0;
            clocks(45 * MS);
            check("menu closed", 2'b01, 0, 0, 3'b001);

            // X16 reset in the middle of a movement
            speed = 3; to_x[0] = x[0] - 200;
            clocks(10 * MS);
            @(negedge cpu_clk) begin cpu_reset_n = 0; pix_reset_n = 0; end
            clocks(60 * MS);
            mark;
            last = -1_000_000;
            start;
            clocks(45 * MS);
            check("after the reset", 2'b01, 0, 0, 3'b001);
            move(0, -20, 10, 1, 1);
            check("moved after the reset", 2'b01, -20, 10, 3'b001);
            stick[0] = 0;
            clocks(45 * MS);
            check("released after the reset", 2'b01, 0, 0, 0);

            // Two mice, and a joystick in port 2 before
            allowed2 = B | UP; stick[1] = 5'b11000;
            clocks(5 * MS);
            pads("joystick beside a mouse", 0, B | UP);
            stick[1] = 0;
            clocks(5 * MS);
            allowed2 = 0;
            check("joystick beside a mouse", 2'b01, 0, 0, 0);
            plugged[1] = 1;
            clocks(70 * MS);
            check("second mouse", 2'b11, 0, 0, 0);
            speed = 2; to_x[0] = x[0] + 90; to_y[0] = y[0] - 30; to_x[1] = x[1] + 50; to_y[1] = y[1] - 70;
            stick[0] = 5'b10000; stick[1] = 5'b01000;
            clocks(100 * MS);
            check("two mice", 2'b11, 140, -100, 3'b011);
            stick[0] = 0; stick[1] = 0;
            plugged[0] = 0;
            clocks(45 * MS);
            check("only port 2", 2'b10, 0, 0, 0);
            move(1, -77, 33, 4, 1);
            check("port 2 moves", 2'b10, -77, 33, 0);

            // The gamepad again in port 1
            quiet = 1;
            allowed1 = A | B; stick[0] = 5'b10000; other[0] = 8'hFF;
            clocks(10 * MS);
            pads("gamepad after the mouse", A | B, 0);
            check("gamepad after the mouse", 2'b10, 0, 0, 0);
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
        if (!$value$plusargs("PART=%d", part)) $fatal(1, "+PART=1 to 5");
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
        if (part == 5) packets;
        else           basic(part > 2 ? 1 : 0, part % 2 == 0);
        $display("tb_mouse part %0d: passed", part);
        $finish;
    end

    initial begin
        #40_000_000_000;                                        // 40 s
        $fatal(1, "timeout");
    end
endmodule
