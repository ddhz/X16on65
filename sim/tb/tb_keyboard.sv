// MEGA65 keys -> keyboard.vhd -> upstream's bridge and SMC: the right key codes, with the right modifiers, and nothing stuck.
//
// Run: scripts/sim.sh tb keyboard [--xsim] [+FIRST]             +FIRST: stop at the first error
//
// M2M's scan is modelled as key_num 0 .. 79, `slot` clocks each; key_pressed_n says if that key is in `keys` (`menu` = 1: M2M reports
// every key as released). Key codes are taken where they enter the SMC's queue, and a model of the ROM's ps2kbd.s follows Shift, Alt,
// Ctrl and CAPS. The queue is emptied at one code per `frame` clocks, by forcing the SMC's kbd_pop (no I2C here).
// Times are those of the real machine divided by 8 (scan, frame, repeat), so ratios are right; T1 is faster still, T8 has the real times.
//
// Checked all the time: at most one event per scan, none while the queue holds more than 12 codes, no release lost, no reset from the SMC,
// and the character set switched only by a test that expects it.
//   T1  every key: alone; with left Shift, right Shift and MEGA, held before or pressed and released in the same instant, at
//       each side of both keys' place in the scan; with ALT and ALT + Shift (AltGr reaches the ROM), and with CTRL, CTRL + Shift, CTRL + MEGA and Shift + MEGA (no translation)
//   T2  overlapping keys, some translated; two MEGA65 keys that are one US key; many keys in the same scan
//   T3  repeat of translated keys, also when Shift is released or MEGA pressed meanwhile
//   T4  queue not emptied for 2 s: NMI requests still immediate, then the text arrives in order and no key is stuck
//   T5  RESTORE and reset combinations: one pulse per press
//   T6  reset with keys held, ended at several places of the scan: no event, no second reset request; CAPS LOCK on at reset
//   T7  menu opened with keys held: all released
//   T10 the characters of ISO mode with MEGA, F13; MEGA or ALT + Shift + 7 in every order of release: nothing stuck, Shift back when it
//       may be, the character set switched once by MEGA + Shift and not again, except by a later key that needs Shift with MEGA held
//   T11 "ALT: extra X16 keys": every key with ALT again; MEGA and CTRL in the layer; codes kept when ALT goes first; NMI and reset requests,
//       also with a full queue
//   T8  delays with the real scan and frame times
//
// sim-deps: CORE/vhdl/keyboard.vhd CORE/x16_mister/rtl/ps2_to_smc_bridge.sv CORE/x16_mister/rtl/smc_x16.sv
`timescale 1ns/1ps
module tb_keyboard;
    localparam integer SCAN_SLOT = 14, FRAME = 16_807;          // real: 112 and 134,454 clocks

    reg clk = 0;    always #62.5 clk = ~clk;
    reg reset_n = 0;

    // ---------------- M2M's scan ----------------
    reg  [79:0] keys = 0;
    reg         menu = 0;
    reg         alt_opt = 0;                                    // menu line "ALT: extra X16 keys"
    integer     slot = SCAN_SLOT, slot_cnt = 0;
    reg   [6:0] key_num = 0;
    int         key_num_int;                                    // xsim wants an integer for a VHDL integer port
    assign      key_num_int = {25'd0, key_num};
    wire        key_pressed_n = menu | ~keys[key_num];
    always @(posedge clk)
        if (slot_cnt >= slot - 1) begin
            slot_cnt <= 0;
            key_num  <= (key_num == 79) ? 7'd0 : key_num + 7'd1;
        end else slot_cnt <= slot_cnt + 1;

    // ---------------- device under test, bridge, SMC ----------------
    wire [10:0] ps2_key;
    wire        nmi_req, reset_req, smc_nmi, smc_reset;
    wire  [4:0] queue_count;
    wire  [7:0] uart_byte;
    wire        uart_valid;

    keyboard dut (
        .clk_main_i(clk), .reset_n_i(reset_n), .key_num_i(key_num_int), .key_pressed_n_i(key_pressed_n),
        .alt_layer_i(alt_opt), .queue_count_i(queue_count), .ps2_key_o(ps2_key), .nmi_req_o(nmi_req), .reset_req_o(reset_req)
    );
    ps2_to_smc_bridge #(.TPM_DELAY(500_000), .TPM_RATE(92_000)) u_bridge (
        .clk(clk), .reset_n(reset_n), .ps2_key(ps2_key), .ps2_mouse(25'd0), .ps2_mouse_wheel(8'd0),
        .uart_byte(uart_byte), .uart_byte_valid(uart_valid)
    );
    smc_x16 u_smc (
        .clk(clk), .reset_n(reset_n), .sda_bus(1'b1), .scl_bus(1'b1), .sda_drive_low(),
        .uart_byte(uart_byte), .uart_byte_valid(uart_valid),
        .power_off_req(), .reset_req(smc_reset), .nmi_req(smc_nmi), .act_led_r(), .dbg_kbd_count(queue_count),
        .dbg_saw_start(), .dbg_saw_addr_match(), .dbg_saw_byte(), .dbg_saw_repeat(), .dbg_saw_stop(), .dbg_saw_tx(),
        .dbg_last_cmd(), .dbg_last_addr_byte(), .dbg_kbd_pop(), .dbg_tx_byte()
    );

    // ---------------- the KERNAL empties the queue ----------------
    integer frame = FRAME, frame_cnt = 0;
    reg     drain = 1;
    initial force u_smc.kbd_pop = 1'b0;
    always @(negedge clk)
        if (frame_cnt >= frame - 1) begin
            frame_cnt = 0;
            if (drain) force u_smc.kbd_pop = 1'b1;
        end else begin
            frame_cnt = frame_cnt + 1;
            force u_smc.kbd_pop = 1'b0;
        end

    // ---------------- model of ps2kbd.s, at the SMC's queue ----------------
    localparam [7:0] SHIFT = 1, ALT = 2, CTRL = 4, WIN = 8, CAPS = 16;
    integer     errors = 0;
    integer     now = 0;                                        // clocks
    reg   [7:0] shflag = 0;
    reg [127:0] down = 0;                                       // key codes down
    reg   [6:0] log_code [0:1023];                              // presses of keys other than modifiers, repeats included
    reg   [7:0] log_flag [0:1023];
    integer     log_time [0:1023];
    integer     n_log = 0, n_caps = 0, n_charset = 0, n_events = 0, n_lost = 0;
    integer     n_nmi = 0, n_reset = 0, n_smc_nmi = 0, nmi_time = 0;
    integer     scan_events = 0;
    reg         toggle_was = 0;

    task fail(input string why);
        begin
            errors = errors + 1;
            if (errors <= 25) $display("  ERROR at clock %0d: %s", now, why);
            if ($test$plusargs("FIRST")) $fatal(1, "tb_keyboard: stopped at the first error");
        end
    endtask

    function [7:0] mod_flag(input [6:0] c);
        case (c)
            7'd44, 7'd57: mod_flag = SHIFT;
            7'd60:        mod_flag = ALT;
            7'd62:        mod_flag = ALT | CTRL;
            7'd58, 7'd64: mod_flag = CTRL;
            7'd59:        mod_flag = WIN;
            default:      mod_flag = 0;
        endcase
    endfunction

    wire       push = u_smc.push_key;
    wire       rel  = u_smc.is_release;
    wire [6:0] code = u_smc.xlated[6:0];

    always @(posedge clk) begin
        now <= now + 1;
        if (!reset_n) begin
            shflag = 0; down = 0; toggle_was = 0; scan_events = 0;
        end else begin
            if (key_num == 0 && slot_cnt == 0) scan_events = 0;
            if (ps2_key[10] !== toggle_was) begin
                toggle_was = ps2_key[10];
                n_events = n_events + 1;
                scan_events = scan_events + 1;
                if (scan_events > 1) fail("two events in one scan");
                // one clock after the decision: the queue can have grown by one code in between
                if (queue_count > 13) fail("event sent while the queue is nearly full");
            end
            if (nmi_req)   begin n_nmi = n_nmi + 1; nmi_time = now; end
            if (reset_req) n_reset = n_reset + 1;
            if (smc_nmi)   n_smc_nmi = n_smc_nmi + 1;
            if (smc_reset) fail("reset requested by the SMC");
            if (push && queue_count == 16) begin
                n_lost = n_lost + 1;
                if (rel) fail($sformatf("release of key code %0d lost, queue full", code));
            end else if (push) begin
                down[code] = !rel;
                if (mod_flag(code) != 0) begin
                    if (rel) shflag = shflag & ~mod_flag(code);
                    else begin
                        shflag = shflag | mod_flag(code);
                        if ((shflag & 8'hCF) == (SHIFT | ALT)) n_charset = n_charset + 1;
                    end
                end else if (code == 30) begin
                    if (!rel) begin shflag = shflag ^ CAPS; n_caps = n_caps + 1; end
                end else if (!rel) begin
                    log_code[n_log % 1024] = code;
                    log_flag[n_log % 1024] = shflag & 8'hCF;
                    log_time[n_log % 1024] = now;
                    n_log = n_log + 1;
                end
            end
        end
    end

    // ---------------- helpers ----------------
    task scans(input integer n);                                // whole scans
        repeat (n * 80 * slot) @(negedge clk);
    endtask
    task at_key(input integer k);                               // just before M2M looks at key k
        begin
            @(negedge clk);
            while (!(key_num == (k + 79) % 80 && slot_cnt == slot - 1)) @(negedge clk);
        end
    endtask
    task quiet(input string what);                              // nothing down, nothing held on the X16
        begin
            if (down != 0) fail({what, ": a key is stuck"});
            if ((shflag & 8'hCF) != 0) fail({what, ": a modifier is stuck"});
        end
    endtask
    task empty_queue;
        begin
            while (queue_count != 0) @(negedge clk);
            scans(10);
            while (queue_count != 0) @(negedge clk);
        end
    endtask

    // key code of a PS/2 code (upstream's table)
    function [6:0] ibm(input [8:0] c);
        reg [7:0] r;
        begin
            r = c[8] ? u_smc.ps2ext_to_ibm(c[7:0]) : u_smc.ps2_to_ibm(c[7:0]);
            ibm = r[6:0];
        end
    endfunction

    integer expected;                                           // next entry of the log to compare
    task expect_key(input string what, input [8:0] c, input [7:0] flag);
        begin
            if (expected >= n_log) fail($sformatf("%s: key %03x is missing", what, c));
            else if (log_code[expected % 1024] != ibm(c) || log_flag[expected % 1024] != flag)
                fail($sformatf("%s: expected key code %0d, modifiers %0d; got %0d, %0d", what, ibm(c), flag,
                               log_code[expected % 1024], log_flag[expected % 1024]));
            expected = expected + 1;
        end
    endtask
    task expect_end(input string what);
        begin
            if (expected != n_log) fail($sformatf("%s: %0d key presses too many", what, n_log - expected));
            expected = n_log;
        end
    endtask

    // ---------------- the key table, written apart from keyboard.vhd's ----------------
    // modifiers: R = the real ones, 0 = none, S = Shift, A = Alt, X = no key at all
    typedef struct { integer key; string name; reg [8:0] c0; string m0; reg [8:0] c1; string m1; reg [8:0] c2; string m2; } row_t;
    row_t rows [0:127];
    integer n_rows = 0;
    task row(input integer key, input string name, input [8:0] c0, input string m0, input [8:0] c1, input string m1,
             input [8:0] c2, input string m2);
        begin
            rows[n_rows].key = key; rows[n_rows].name = name;
            rows[n_rows].c0 = c0; rows[n_rows].m0 = m0;
            rows[n_rows].c1 = c1; rows[n_rows].m1 = m1;
            rows[n_rows].c2 = c2; rows[n_rows].m2 = m2;
            n_rows = n_rows + 1;
        end
    endtask
    task same(input integer key, input string name, input [8:0] c);
        row(key, name, c, "R", c, "R", c, "R");
    endtask

    localparam integer K_LSHIFT = 15, K_RSHIFT = 52, K_CTRL = 58, K_MEGA = 61, K_ALT = 66, K_CAPS = 72, K_RESTORE = 75;
    localparam integer K_A = 10, K_B = 28, K_C = 20, K_2 = 59, K_8 = 27, K_1 = 56, K_PLUS = 40, K_EQUAL = 53, K_COLON = 45,
                       K_7 = 24, K_AT = 46, K_DEL = 0, K_STOP = 63, K_F1 = 4, K_SPACE = 60;

    task fill_table;
        begin
            same(10, "A", 'h1C); same(28, "B", 'h32); same(20, "C", 'h21); same(18, "D", 'h23); same(14, "E", 'h24);
            same(21, "F", 'h2B); same(26, "G", 'h34); same(29, "H", 'h33); same(33, "I", 'h43); same(34, "J", 'h3B);
            same(37, "K", 'h42); same(42, "L", 'h4B); same(36, "M", 'h3A); same(39, "N", 'h31); same(38, "O", 'h44);
            same(41, "P", 'h4D); same(62, "Q", 'h15); same(17, "R", 'h2D); same(13, "S", 'h1B); same(22, "T", 'h2C);
            same(30, "U", 'h3C); same(31, "V", 'h2A); same( 9, "W", 'h1D); same(23, "X", 'h22); same(25, "Y", 'h35);
            same(12, "Z", 'h1A);
            same(56, "1", 'h16); same(8, "3", 'h26); same(11, "4", 'h25); same(16, "5", 'h2E);
            row(59, "2",      'h1E, "R", 'h52, "S", 'h1E, "R");
            row(19, "6",      'h36, "R", 'h3D, "S", 'h36, "R");
            row(24, "7",      'h3D, "R", 'h52, "0", 'h3D, "R");
            row(27, "8",      'h3E, "R", 'h46, "S", 'h3E, "R");
            row(32, "9",      'h46, "R", 'h45, "S", 'h46, "R");
            row(35, "0",      'h45, "R", 'h00, "X", 'h45, "R");
            row(40, "+",      'h55, "S", 'h0E, "A", 'h55, "A");
            row(43, "-",      'h4E, "0", 'h4E, "S", 'h4E, "A");
            row(48, "pound",  'h5D, "0", 'h5D, "S", 'h5D, "A");
            row(46, "@",      'h1E, "S", 'h54, "S", 'h54, "A");
            row(49, "*",      'h3E, "S", 'h5B, "S", 'h5B, "A");
            row(54, "up arrow",   'h36, "S", 'h0E, "S", 'h0E, "S");
            row(57, "left arrow", 'h0E, "0", 'h0E, "0", 'h0E, "A");
            row(45, ":",      'h4C, "S", 'h54, "0", 'h54, "S");
            row(50, ";",      'h4C, "0", 'h5B, "0", 'h5B, "S");
            row(53, "=",      'h55, "0", 'h4E, "S", 'h4E, "S");
            row(47, ",",      'h41, "0", 'h41, "S", 'h0E, "S");
            row(44, ".",      'h49, "0", 'h49, "S", 'h5D, "S");
            row(55, "/",      'h4A, "0", 'h4A, "S", 'h5D, "0");
            same(60, "space", 'h29); same(1, "RETURN", 'h5A); same(71, "ESC", 'h76); same(65, "TAB", 'h0D);
            same(64, "NO SCROLL", 'h7E); same(63, "RUN/STOP", 'h177);
            same( 2, "cursor right", 'h174); same(74, "cursor left", 'h16B);
            row(73, "cursor up",   'h175, "R", 'h175, "R", 'h17D, "R");
            row( 7, "cursor down", 'h172, "R", 'h172, "R", 'h17A, "R");
            row(51, "CLR/HOME",    'h16C, "R", 'h16C, "R", 'h169, "0");
            row( 0, "INST/DEL",    'h066, "R", 'h066, "R", 'h171, "R");
            row( 4, "F1",     'h05, "R", 'h06, "R", 'h05, "R");
            row( 5, "F3",     'h04, "R", 'h0C, "R", 'h04, "R");
            row( 6, "F5",     'h03, "R", 'h0B, "R", 'h03, "R");
            row( 3, "F7",     'h83, "R", 'h0A, "R", 'h83, "R");
            row(68, "F9",     'h01, "R", 'h09, "R", 'h01, "R");
            row(69, "F11",    'h78, "R", 'h07, "R", 'h78, "R");
            row(70, "F13",    'h169, "R", 'h169, "R", 'h12F, "R");
            row(67, "HELP",   0, "X", 0, "X", 0, "X");
            row(75, "RESTORE", 0, "X", 0, "X", 0, "X");
        end
    endtask

    function [7:0] flags_of(input string m, input [7:0] real_flags);
        if (m == "R") flags_of = real_flags;
        else if (m == "S") flags_of = SHIFT;
        else if (m == "A") flags_of = ALT;
        else if (m == "G") flags_of = ALT | CTRL;
        else flags_of = 0;
    endfunction

    // The ALT layer's own keys, 0 = not in it
    function [8:0] extra(input integer key);
        case (key)
            35: extra = 'h70;  56: extra = 'h69;  59: extra = 'h72;   8: extra = 'h7A;  11: extra = 'h6B;
            16: extra = 'h73;  19: extra = 'h74;  24: extra = 'h6C;  27: extra = 'h75;  32: extra = 'h7D;
            44: extra = 'h71;  40: extra = 'h79;  43: extra = 'h7B;  49: extra = 'h7C;  55: extra = 'h14A;  1: extra = 'h15A;
             0: extra = 'h170; 70: extra = 'h17C; 64: extra = 'h77;
            default: extra = 0;
        endcase
    endfunction

    // One row with the MEGA65 modifiers `mods`. phase < 0: modifiers held first; else everything changes just before key `phase`
    // is scanned.
    integer n_cases = 0;
    task one_case(input integer r, input [79:0] mods, input integer phase);
        reg [8:0] c; string m; reg sh, mg, ct, al, fkey, layer; reg [7:0] rf; integer charset0, nmi0, smc0, rst0; string what;
        begin
            sh = mods[K_LSHIFT] | mods[K_RSHIFT]; mg = mods[K_MEGA]; ct = mods[K_CTRL]; al = mods[K_ALT];
            rf = (sh ? SHIFT : 8'd0) | (mg ? ALT : 8'd0) | (ct ? CTRL : 8'd0) | (al ? (ALT | CTRL) : 8'd0);
            fkey = rows[r].key inside {3, 4, 5, 6, 68, 69};
            layer = alt_opt && al;
            if (layer) rf = (sh ? SHIFT : 8'd0) | (mg ? WIN : 8'd0) | (ct ? CTRL : 8'd0);
            if (layer && extra(rows[r].key) != 0) begin c = extra(rows[r].key); m = "R"; end
            else if (layer && !fkey && !mg && !ct) begin                // as without ALT
                c = sh ? rows[r].c1 : rows[r].c0; m = sh ? rows[r].m1 : rows[r].m0;
            end
            else if (fkey)                 begin c = sh ? rows[r].c1 : rows[r].c0; m = "R"; end
            else if (ct || (sh && mg) || (al && !mg) || layer) begin              // the key alone, but for two keys
                c = rows[r].c0; m = (rows[r].m0 == "X") ? "X" : "R";
                if (!ct && sh && (mg ^ al)) begin
                    if (rows[r].key == 24) begin c = 'h52; m = mg ? "A" : "G"; end     // 7: ae, Shift hidden
                    if (rows[r].key == 45) c = 'h52;                                    // :: AE
                end
            end
            else if (sh)              begin c = rows[r].c1; m = rows[r].m1; end
            else if (mg)              begin c = rows[r].c2; m = rows[r].m2; end
            else                      begin c = rows[r].c0; m = rows[r].m0; end
            what = $sformatf("T%0d %s, shift %b mega %b ctrl %b alt %b, phase %0d", alt_opt ? 11 : 1, rows[r].name, sh, mg, ct, al, phase);

            charset0 = n_charset; nmi0 = n_nmi; smc0 = n_smc_nmi; rst0 = n_reset;
            if (phase < 0) begin keys = mods; scans(6); at_key(40); end
            else at_key(phase);
            keys = mods; keys[rows[r].key] = 1;
            scans(10);
            if (m != "X") expect_key(what, c, flags_of(m, rf));
            expect_end(what);
            if (phase < 0) begin keys = mods; scans(8); end else at_key(phase);
            keys = 0;
            scans(10);
            expect_end(what);
            quiet(what);
            if ((n_charset != charset0) != (sh && mg && !ct && !al))
                fail({what, ": character set switched, or not switched when it should"});
            if (n_nmi - nmi0 != ((rows[r].key == K_RESTORE && ct && mg) ? 1 : 0)) fail({what, ": NMI requests"});
            if (n_reset - rst0 != ((rows[r].key == K_DEL && ct && mg) ? 1 : 0)) fail({what, ": reset requests"});
            if ((n_smc_nmi != smc0) != (rows[r].key == K_STOP && ct && (mg | al) && !layer)) fail({what, ": NMI from the SMC"});
            n_cases = n_cases + 1;
        end
    endtask

    function [79:0] k(input integer n);
        k = 80'd1 << n;
    endfunction

    task tap(input [79:0] what);                                // about 60 ms, real time
        begin
            keys = keys | what;  scans(7);
            keys = keys & ~what; scans(7);
        end
    endtask

    task one(input string what, input [79:0] what_keys, input [8:0] c, input [7:0] flag);      // all down in the same instant
        begin
            keys = what_keys; scans(10); keys = 0; scans(10);
            expect_key({"T10 ", what}, c, flag); expect_end({"T10 ", what}); empty_queue; quiet({"T10 ", what});
        end
    endtask
    // order `r` of releasing three things: the n-th one, 0 to 2
    function integer orders(input integer r, input integer n);
        integer first, second;
        begin
            first = r / 2; second = (first + 1 + r % 2) % 3;
            orders = n == 0 ? first : n == 1 ? second : 3 - first - second;
        end
    endfunction
    string t10;
    integer r, i, j, t0, n0, n1, lo, hi, worst;
    integer mod_keys [0:2];
    task all_cases;                                             // T1, T11
        begin
            slot = 2; frame = 60;                               // 160 clocks per scan
            scans(3);
            for (r = 0; r < n_rows; r = r + 1) begin
                one_case(r, 0, -1);
                for (i = 0; i < 3; i = i + 1) begin
                    one_case(r, k(mod_keys[i]), -1);
                    lo = rows[r].key < mod_keys[i] ? rows[r].key : mod_keys[i];
                    hi = rows[r].key < mod_keys[i] ? mod_keys[i] : rows[r].key;
                    one_case(r, k(mod_keys[i]), lo);            // both seen in this scan
                    one_case(r, k(mod_keys[i]), lo + 1);        // the second one in this scan, the first in the next
                    one_case(r, k(mod_keys[i]), (hi + 1) % 80); // both in the next
                end
                one_case(r, k(K_ALT), -1);
                one_case(r, k(K_ALT) | k(K_LSHIFT), -1);
                one_case(r, k(K_ALT) | k(K_RSHIFT), -1);
                one_case(r, k(K_ALT), (K_ALT + 1) % 80);
                one_case(r, k(K_ALT) | k(K_LSHIFT), 40);        // all within one instant
                if (alt_opt) begin
                    one_case(r, k(K_ALT) | k(K_MEGA), -1);
                    one_case(r, k(K_ALT) | k(K_CTRL), -1);
                    one_case(r, k(K_ALT) | k(K_CTRL) | k(K_MEGA), -1);
                    one_case(r, k(K_ALT) | k(K_MEGA) | k(K_LSHIFT), -1);
                    one_case(r, k(K_ALT) | k(K_MEGA), 40);
                end
                one_case(r, k(K_CTRL), -1);
                one_case(r, k(K_CTRL) | k(K_LSHIFT), -1);
                one_case(r, k(K_CTRL) | k(K_MEGA), -1);
                one_case(r, k(K_LSHIFT) | k(K_MEGA), -1);
            end
            slot = SCAN_SLOT; frame = FRAME;
            scans(3);
        end
    endtask


    // T8: longest time from the key going down to its code entering the queue
    task delay(input string what, input [79:0] first, input [79:0] then_keys);
        integer ph;
        begin
            worst = 0;
            for (ph = 0; ph < 80; ph = ph + 13) begin
                keys = first; scans(8);
                at_key(ph);
                keys = first | then_keys; t0 = now; n0 = n_log;
                while (n_log == n0 && now - t0 < 200_000) @(negedge clk);
                if (n_log == n0) fail({"T8 ", what, ": no key"});
                if (log_time[(n_log - 1) % 1024] - t0 > worst) worst = log_time[(n_log - 1) % 1024] - t0;
                keys = 0; scans(8);
                while (queue_count != 0) @(negedge clk);
            end
            $display("  %s: at most %0d us", what, worst / 8);
        end
    endtask

    initial begin
        fill_table;
        mod_keys[0] = K_LSHIFT; mod_keys[1] = K_RSHIFT; mod_keys[2] = K_MEGA;
        repeat (100) @(negedge clk);
        reset_n = 1;
        scans(4);
        if (n_events != 0) fail("event without any key");
        expected = 0;

        // ---- T1
        all_cases;
        $display("T1 done: %0d keys, %0d cases, %0d errors so far", n_rows, n_cases, errors);

        // ---- T2
        n1 = n_charset;
        keys = k(K_PLUS); scans(8); keys = k(K_PLUS) | k(K_A); scans(8); keys = k(K_A); scans(8); keys = 0; scans(8);
        expect_key("T2a +", 'h55, SHIFT); expect_key("T2a A", 'h1C, 0); expect_end("T2a"); empty_queue; quiet("T2a");

        keys = k(K_LSHIFT); scans(5); keys[K_COLON] = 1; scans(8); keys[K_A] = 1; scans(8);
        keys[K_COLON] = 0; scans(8); keys[K_A] = 0; scans(8); keys = 0; scans(8);
        expect_key("T2b [", 'h54, 0); expect_key("T2b shift A", 'h1C, SHIFT); expect_end("T2b"); empty_queue; quiet("T2b");

        keys = k(K_A); scans(8); keys[K_PLUS] = 1; scans(8); keys[K_A] = 0; scans(8);
        if (shflag != SHIFT) fail("T2c: Shift of + gone while + is held");
        keys = 0; scans(8);
        expect_key("T2c A", 'h1C, 0); expect_key("T2c +", 'h55, SHIFT); expect_end("T2c"); empty_queue; quiet("T2c");

        keys = k(K_PLUS); scans(8); keys[K_EQUAL] = 1; scans(8); keys[K_PLUS] = 0; scans(8);
        if (!down[ibm('h55)]) fail("T2d: = released together with +");
        keys = 0; scans(8);
        expect_key("T2d +", 'h55, SHIFT); expect_key("T2d =", 'h55, 0); expect_end("T2d"); empty_queue; quiet("T2d");

        // MEGA comes and goes while Shift + : is held: hidden
        keys = k(K_LSHIFT) | k(K_COLON); scans(8); keys[K_MEGA] = 1; scans(8); keys[K_MEGA] = 0; scans(8); keys = 0; scans(8);
        expect_key("T2e [", 'h54, 0); expect_end("T2e"); empty_queue; quiet("T2e");
        // MEGA held, + and @ (added Shift) in turn
        keys = k(K_AT); scans(8); keys = k(K_AT) | k(K_MEGA); scans(8); keys = k(K_MEGA) | k(K_COLON); scans(10); keys = 0; scans(8);
        expect_key("T2f @", 'h1E, SHIFT); expect_key("T2f mega :", 'h54, SHIFT); expect_end("T2f"); empty_queue; quiet("T2f");
        if (n_charset != n1) fail("T2: character set switched");

        // eight keys in the same instant: in the order of the scan, each with its own modifiers
        at_key(0);
        keys = k(K_A) | k(K_C) | k(K_8) | k(K_PLUS) | k(K_COLON) | k(K_AT) | k(K_EQUAL) | k(K_1);
        scans(3); keys = 0; scans(8); empty_queue; scans(8); empty_queue;
        expect_key("T2g A", 'h1C, 0); expect_key("T2g C", 'h21, 0); expect_key("T2g 8", 'h3E, 0); expect_key("T2g +", 'h55, SHIFT);
        expect_key("T2g :", 'h4C, SHIFT); expect_key("T2g @", 'h1E, SHIFT); expect_key("T2g =", 'h55, 0); expect_key("T2g 1", 'h16, 0);
        expect_end("T2g"); quiet("T2g");
        $display("T2 done: %0d errors so far", errors);

        // ---- T3: 1 s of real time, so 1 press, 1 repeat at 500 ms and 5 more
        for (j = 0; j < 4; j = j + 1) begin
            n0 = n_log; n1 = n_charset;
            case (j)
                0: keys = k(K_PLUS);
                1, 2: keys = k(K_LSHIFT) | k(j == 1 ? K_2 : K_COLON);
                3: keys = k(K_COLON);
            endcase
            scans(60);
            if (j == 1 || j == 2) keys[K_LSHIFT] = 0;           // Shift released: the meaning stays
            if (j == 3) keys[K_MEGA] = 1;
            repeat (1_000_000 - 60 * 80 * SCAN_SLOT) @(negedge clk);
            keys = 0; scans(8); empty_queue;
            if (n_log - n0 != 7) fail($sformatf("T3 case %0d: %0d key codes instead of 7", j, n_log - n0));
            while (expected < n_log)
                case (j)
                    0: expect_key("T3 +", 'h55, SHIFT);
                    1: expect_key("T3 shift 2", 'h52, SHIFT);
                    2: expect_key("T3 shift :", 'h54, 0);
                    3: expect_key("T3 :", 'h4C, SHIFT);
                endcase
            if (n_charset != n1) fail("T3: character set switched");
            quiet("T3");
        end
        $display("T3 done: %0d errors so far", errors);

        // ---- T4: the program hangs with interrupts off
        drain = 0;
        tap(k(K_A)); tap(k(K_PLUS)); tap(k(K_LSHIFT) | k(K_2)); tap(k(K_B)); tap(k(K_COLON)); tap(k(K_LSHIFT) | k(K_A));
        tap(k(K_1)); tap(k(K_AT)); tap(k(K_C));
        if (queue_count < 13) fail("T4: the queue is not full, the test proves nothing");
        n0 = n_nmi;
        keys = k(K_STOP); scans(4); at_key(K_RESTORE + 1); keys[K_RESTORE] = 1; t0 = now; scans(3);
        if (n_nmi != n0 + 1) fail("T4: no NMI by RUN/STOP + RESTORE with a full queue");
        else $display("  NMI %0d scans/100 after RESTORE", (nmi_time - t0) * 100 / (80 * slot));
        keys = 0; scans(4);
        keys = k(K_CTRL) | k(K_MEGA); scans(4); keys[K_RESTORE] = 1; scans(3);
        if (n_nmi != n0 + 2) fail("T4: no NMI by CTRL + MEGA + RESTORE with a full queue");
        keys = 0; scans(4);
        n1 = n_lost;
        keys = k(K_SPACE);                                      // held for the rest of the 2 s, released before the queue moves
        repeat (2_000_000 - 170 * 80 * SCAN_SLOT) @(negedge clk);
        keys = 0; scans(4);
        drain = 1;
        empty_queue; scans(20); empty_queue; scans(20); empty_queue;
        expect_key("T4 A", 'h1C, 0); expect_key("T4 +", 'h55, SHIFT); expect_key("T4 shift 2", 'h52, SHIFT); expect_key("T4 B", 'h32, 0);
        expect_key("T4 :", 'h4C, SHIFT); expect_key("T4 shift A", 'h1C, SHIFT); expect_key("T4 1", 'h16, 0); expect_key("T4 @", 'h1E, SHIFT);
        expect_key("T4 C", 'h21, 0);
        expected = n_log;                                       // then STOP and spaces, as many as fitted
        quiet("T4");
        // a key that repeats into a full queue: the repeats are lost, the release is not
        drain = 0;
        keys = k(K_LSHIFT) | k(K_COLON);
        repeat (2_000_000) @(negedge clk);
        if (n_lost == n1) fail("T4: the repeat never filled the queue, the test proves nothing");
        keys = 0; scans(4); drain = 1;
        empty_queue; scans(20); empty_queue;
        while (expected < n_log) expect_key("T4 shift : repeating", 'h54, 0);
        quiet("T4 repeat");
        $display("T4 done: %0d errors so far", errors);

        // ---- T5
        n0 = n_nmi; n1 = n_reset;
        keys = k(K_RESTORE); scans(5); keys[K_CTRL] = 1; scans(5); keys = k(K_RESTORE) | k(K_MEGA); scans(5); keys = 0; scans(5);
        if (n_nmi != n0) fail("T5: NMI by RESTORE without its partners");
        keys = k(K_RESTORE); scans(5); keys[K_STOP] = 1; scans(200); keys[K_STOP] = 0; scans(5); keys = 0; scans(5);
        if (n_nmi != n0 + 1) fail("T5: not one NMI by a long RESTORE + RUN/STOP");
        keys = k(K_CTRL) | k(K_DEL); scans(5); keys[K_MEGA] = 1; scans(200);
        if (n_reset != n1 + 1) fail("T5: not one reset request by a long CTRL + MEGA + INST/DEL");
        keys[K_DEL] = 0; scans(5); keys[K_DEL] = 1; scans(5); keys = 0; scans(5);
        if (n_reset != n1 + 2) fail("T5: no second reset request by a second press");
        // CTRL added while Forward Delete repeats: our request only, the SMC must not see Ctrl + Alt + Del as well
        keys = k(K_MEGA) | k(K_DEL); scans(8); keys[K_CTRL] = 1; repeat (700_000) @(negedge clk); keys = 0; scans(8);
        if (n_reset != n1 + 3) fail("T5: not one reset request when CTRL comes last");
        empty_queue; quiet("T5"); expected = n_log;
        $display("T5 done: %0d errors so far", errors);

        // ---- T6: the reset ends at 8 places of the scan. An odd number of events has been sent, so the toggle is 1
        for (j = 0; j < 8; j = j + 1) begin
            keys = k(K_A); scans(4); keys = 0; scans(4);
            keys = k(K_CTRL) | k(K_MEGA) | k(K_DEL) | k(K_LSHIFT) | k(K_PLUS);
            scans(2);
            while (!ps2_key[10]) @(negedge clk);
            reset_n = 0; scans(j == 0 ? 2 : 1); at_key(j * 11);
            reset_n = 1;
            n0 = n_events; n1 = n_reset; expected = n_log;
            scans(12);
            expect_end("T6 keys held at reset");
            if (n_events != n0) fail("T6: event from keys held at reset");
            if (down != 0) fail("T6: key pressed by the end of the reset");
            keys = k(K_CTRL) | k(K_MEGA); scans(4); keys = 0; scans(4);
            if (n_events != n0) fail("T6: event from the release of keys held at reset");
            if (n_reset != n1) fail("T6: second reset request");
            keys = k(K_LSHIFT) | k(K_PLUS); scans(8); keys = 0; scans(8);
            expect_key("T6 shift +", 'h0E, ALT); expect_end("T6"); empty_queue; quiet("T6");
        end
        // CAPS LOCK
        n0 = n_caps;
        tap(0); keys = k(K_CAPS); scans(10);
        if (n_caps != n0 + 1 || !(shflag & CAPS)) fail("T6: CAPS LOCK on is not one press");
        reset_n = 0; scans(2); n0 = n_caps; reset_n = 1; scans(10);
        if (n_caps != n0 + 1 || !(shflag & CAPS)) fail("T6: CAPS LOCK on at reset is not one press");
        if (down[30]) fail("T6: CAPS LOCK stays pressed");
        keys = 0; scans(200);
        if (n_caps != n0 + 2 || (shflag & CAPS)) fail("T6: CAPS LOCK off is not one press");
        empty_queue; quiet("T6 CAPS"); expect_end("T6 CAPS");
        $display("T6 done: %0d errors so far", errors);

        // ---- T7
        keys = k(K_CAPS) | k(K_A) | k(K_LSHIFT); scans(12); keys[K_COLON] = 1; scans(12);
        if (down == 0) fail("T7: no key down before the menu");
        menu = 1; scans(20); empty_queue; quiet("T7");
        if (shflag != 0) fail("T7: CAPS LOCK on in the menu");
        keys = k(K_CAPS); scans(4); menu = 0; scans(12); empty_queue;
        if (shflag != CAPS) fail("T7: CAPS LOCK not back after the menu");
        keys = 0; scans(12); empty_queue; quiet("T7 end");
        $display("T7 done: %0d errors so far", errors);

        // ---- T10: what the ROM makes of these codes is checked by scripts/keymap-check.py and tb_type
        n1 = n_charset; expected = n_log;
        one("MEGA + <-", k(K_MEGA) | k(57), 'h0E, ALT); one("e", k(14), 'h24, 0); one("space", k(K_SPACE), 'h29, 0);
        one("<-", k(57), 'h0E, 0); one("Shift + <-", k(K_LSHIFT) | k(57), 'h0E, 0);
        one("MEGA + 7", k(K_MEGA) | k(K_7), 'h3D, ALT); one("ALT + 7", k(K_ALT) | k(K_7), 'h3D, ALT | CTRL);
        one("MEGA + E", k(K_MEGA) | k(14), 'h24, ALT); one("s", k(13), 'h1B, 0);
        one("ALT + <-", k(K_ALT) | k(57), 'h0E, ALT | CTRL);
        one("ALT + ;", k(K_ALT) | k(50), 'h4C, ALT | CTRL); one("ALT + :", k(K_ALT) | k(K_COLON), 'h4C, ALT | CTRL);
        one("F13", k(70), 'h169, 0); one("Shift + F13", k(K_LSHIFT) | k(70), 'h169, SHIFT); one("MEGA + F13", k(K_MEGA) | k(70), 'h12F, ALT);
        one("CTRL + F13", k(K_CTRL) | k(70), 'h169, CTRL); one("ALT + F13", k(K_ALT) | k(70), 'h169, ALT | CTRL);
        one("MEGA + CLR/HOME", k(K_MEGA) | k(51), 'h169, 0);
        one("ALT + Shift + 7", k(K_ALT) | k(K_LSHIFT) | k(K_7), 'h52, ALT | CTRL);
        one("ALT + Shift + :", k(K_ALT) | k(K_LSHIFT) | k(K_COLON), 'h52, SHIFT | ALT | CTRL);
        one("ALT + Shift + ;", k(K_ALT) | k(K_LSHIFT) | k(50), 'h4C, SHIFT | ALT | CTRL);
        one("CTRL + MEGA + Shift + 7", k(K_CTRL) | k(K_MEGA) | k(K_LSHIFT) | k(K_7), 'h3D, SHIFT | ALT | CTRL);
        one("MEGA + ALT + Shift + 7", k(K_ALT) | k(K_MEGA) | k(K_LSHIFT) | k(K_7), 'h3D, SHIFT | ALT | CTRL);
        if (n_charset != n1) fail("T10: character set switched");
        one("MEGA + Shift + :", k(K_MEGA) | k(K_LSHIFT) | k(K_COLON), 'h52, SHIFT | ALT);
        one("MEGA + Shift + ;", k(K_MEGA) | k(K_LSHIFT) | k(50), 'h4C, SHIFT | ALT); one("=", k(K_EQUAL), 'h55, 0);
        if (n_charset != n1 + 2) fail("T10: MEGA + Shift does not switch the character set once");
        // j: MEGA first, Shift first, all in the same instant; r: six orders of release, or together; i: with MEGA or ALT, left or right Shift
        for (i = 0; i < 4; i = i + 1) for (j = 0; j < 3; j = j + 1) for (r = 0; r < 7; r = r + 1) begin
            lo = i < 2 ? K_MEGA : K_ALT; hi = i % 2 == 0 ? K_LSHIFT : K_RSHIFT;
            t10 = $sformatf("T10 %s + shift %0d + 7, pressed %0d, released %0d", i < 2 ? "MEGA" : "ALT", hi, j, r);
            n0 = n_charset;
            if (j == 0) begin keys = k(lo); scans(5); end
            if (j == 1) begin keys = k(hi); scans(5); end
            if (j != 2) begin keys = k(lo) | k(hi); scans(5); end else at_key(13 * r);
            keys = k(lo) | k(hi) | k(K_7); scans(10);
            expect_key(t10, 'h52, i < 2 ? ALT : ALT | CTRL);
            for (n1 = 0; n1 < 3; n1 = n1 + 1) begin
                keys[r == 6 ? K_7 : orders(r, n1) == 0 ? K_7 : orders(r, n1) == 1 ? lo : hi] = 0;
                if (r == 6) keys = 0;
                scans(8);
                if (!keys[K_7]) begin                            // what the X16 sees now: the real keys, but for the hidden Shift
                    if ((shflag & 8'hCF) != (keys[lo] && i < 2 ? ALT : (keys[lo] ? ALT | CTRL : 8'd0) | (keys[hi] ? SHIFT : 8'd0)))
                        fail({t10, ": wrong modifiers after the release of 7"});
                end
            end
            expect_end(t10); empty_queue; quiet(t10);
            if (i < 2 && j < 2 ? n_charset != n0 + 1 : i < 2 ? n_charset > n0 + 1 : n_charset != n0) fail({t10, ": character set switches"});
        end
        // twice 7 with MEGA and Shift held: one switch. Then A, which needs Shift: a second one, accepted. MEGA released first: none
        n0 = n_charset;
        keys = k(K_MEGA); scans(5); keys[K_LSHIFT] = 1; scans(5);
        for (j = 0; j < 2; j = j + 1) begin keys[K_7] = 1; scans(8); keys[K_7] = 0; scans(8); expect_key("T10 7 twice", 'h52, ALT); end
        if (n_charset != n0 + 1) fail("T10: 7 twice: character set switches");
        keys[K_A] = 1; scans(8); keys[K_A] = 0; scans(8); expect_key("T10 then A", 'h1C, SHIFT | ALT);
        if (n_charset != n0 + 2) fail("T10: A after 7: character set switches");
        keys[K_7] = 1; scans(8); keys[K_7] = 0; scans(8); expect_key("T10 7 again", 'h52, ALT);
        keys[K_MEGA] = 0; scans(8); keys[K_A] = 1; scans(8); keys = 0; scans(8); expect_key("T10 Shift + A", 'h1C, SHIFT);
        if (n_charset != n0 + 2) fail("T10: MEGA released: character set switches");
        empty_queue;
        // CTRL while Shift is hidden
        keys = k(K_MEGA); scans(5); keys[K_LSHIFT] = 1; scans(5); keys[K_7] = 1; scans(8); keys[K_7] = 0; scans(8); expect_key("T10 7", 'h52, ALT);
        keys[K_CTRL] = 1; scans(8); keys[K_CTRL] = 0; scans(8); keys = 0; scans(8);
        if (n_charset != n0 + 3) fail("T10: CTRL while Shift is hidden: character set switches");
        expect_end("T10"); empty_queue; quiet("T10");
        // repeat: æ stays æ when Shift is released
        n0 = n_log;
        keys = k(K_MEGA) | k(K_LSHIFT) | k(K_7); scans(60); keys[K_LSHIFT] = 0; repeat (1_000_000 - 60 * 80 * SCAN_SLOT) @(negedge clk);
        keys = 0; scans(8); empty_queue;
        if (n_log - n0 != 7) fail($sformatf("T10 repeat: %0d key codes instead of 7", n_log - n0));
        while (expected < n_log) expect_key("T10 repeat", 'h52, ALT);
        quiet("T10 repeat");
        $display("T10 done: %0d errors so far", errors);

        // ---- T11
        alt_opt = 1; expected = n_log; n_cases = 0;
        n0 = 0;
        all_cases;
        n1 = n_charset;
        one("ALT + :", k(K_ALT) | k(K_COLON), 'h4C, SHIFT); one("ALT + @", k(K_ALT) | k(K_AT), 'h1E, SHIFT);
        one("ALT + up arrow", k(K_ALT) | k(54), 'h36, SHIFT); one("ALT + Shift + :", k(K_ALT) | k(K_LSHIFT) | k(K_COLON), 'h54, 0);
        one("ALT + +", k(K_ALT) | k(K_PLUS), 'h79, 0); one("ALT + *", k(K_ALT) | k(49), 'h7C, 0);
        one("ALT + Shift + +", k(K_ALT) | k(K_RSHIFT) | k(K_PLUS), 'h79, SHIFT);
        one("ALT + MEGA + :", k(K_ALT) | k(K_MEGA) | k(K_COLON), 'h4C, WIN); one("ALT + CTRL + :", k(K_ALT) | k(K_CTRL) | k(K_COLON), 'h4C, CTRL);
        one("ALT + F13", k(K_ALT) | k(70), 'h17C, 0);
        if (n_charset != n1) fail("T11: character set switched");
        // ALT alone: nothing. MEGA and CTRL in the layer: held until released, also when ALT goes first; pressed before ALT: what they were
        n0 = n_events; keys = k(K_ALT); scans(10); keys = 0; scans(10);
        if (n_events != n0) fail("T11: ALT is sent");
        keys = k(K_ALT); scans(5); keys[K_MEGA] = 1; scans(8);
        if (!down[59] || down[60]) fail("T11: ALT + MEGA is not left Windows");
        keys[K_ALT] = 0; scans(8);
        if (!down[59] || down[60]) fail("T11: left Windows lost with ALT");
        keys[K_COLON] = 1; scans(8); keys[K_COLON] = 0; scans(8); expect_key("T11 Windows + :", 'h4C, WIN);
        keys = 0; scans(8); expect_end("T11 Windows"); quiet("T11 Windows");
        keys = k(K_ALT); scans(5); keys[K_CTRL] = 1; scans(8);
        if (!down[64] || down[58]) fail("T11: ALT + CTRL is not right Ctrl");
        keys[K_ALT] = 0; scans(8);
        if (!down[64] || down[58]) fail("T11: right Ctrl lost with ALT");
        keys = 0; scans(8); quiet("T11 right Ctrl");
        keys = k(K_MEGA) | k(K_CTRL); scans(5); keys[K_ALT] = 1; scans(8);
        if (!down[60] || !down[58] || down[59] || down[64]) fail("T11: MEGA and CTRL pressed before ALT have changed");
        // the X16's Ctrl + Alt + Print Screen: an NMI from the SMC
        n0 = n_smc_nmi; i = n_nmi; keys[70] = 1; scans(8); keys = 0; scans(8);
        expect_key("T11 Ctrl + Alt + Print Screen", 'h17C, CTRL | ALT); expect_end("T11 Print Screen"); quiet("T11 Print Screen");
        if (n_smc_nmi != n0 + 1 || n_nmi != i) fail("T11: Ctrl + Alt + Print Screen is not the SMC's NMI");
        // MEGA + : with MEGA before ALT: as without ALT
        keys = k(K_MEGA); scans(5); keys[K_ALT] = 1; scans(5); keys[K_COLON] = 1; scans(8); keys = 0; scans(8);
        expect_key("T11 MEGA first, :", 'h54, SHIFT); expect_end("T11 MEGA first"); quiet("T11 MEGA first");
        // the same instant, but M2M's scan sees MEGA or CTRL one scan before ALT: still the layer, and never left Alt or Ctrl
        for (j = 0; j < 2; j = j + 1) begin
            n0 = n_events;
            at_key(50); keys = k(j == 0 ? K_MEGA : K_CTRL); at_key(67); keys[K_ALT] = 1; scans(8);
            if (!down[j == 0 ? 59 : 64] || n_events != n0 + 1) fail("T11: MEGA or CTRL a little before ALT");
            keys = 0; scans(8); quiet("T11 a little before");
        end
        // a key of the layer keeps its code when ALT goes first; then the same key without ALT
        keys = k(K_ALT) | k(K_1); scans(8); keys = k(K_1); scans(8);
        if (!down[ibm('h69)]) fail("T11: keypad 1 lost with ALT");
        keys = 0; scans(8); quiet("T11 keypad 1"); tap(k(K_1)); scans(8);
        expect_key("T11 keypad 1", 'h69, 0); expect_key("T11 1", 'h16, 0); expect_end("T11 keypad 1");
        empty_queue; quiet("T11 keys");
        // requests, in any order with ALT, the queue empty or full: one each
        for (j = 0; j < 8; j = j + 1) begin
            if (j == 4) begin
                drain = 0;
                for (i = 0; i < 8; i = i + 1) tap(k(K_A));
                if (queue_count < 13) fail("T11: the queue is not full, the test proves nothing");
            end
            n0 = n_nmi; n1 = n_reset;
            if (j % 2 == 1) begin keys = k(K_ALT); scans(4); end
            keys = keys | k(K_CTRL) | k(K_MEGA); scans(4);
            keys[j % 4 < 2 ? K_DEL : K_RESTORE] = 1; scans(3);
            if (n_reset != n1 + (j % 4 < 2 ? 1 : 0) || n_nmi != n0 + (j % 4 < 2 ? 0 : 1)) fail($sformatf("T11 request %0d", j));
            keys = 0; scans(8);
            if (j >= 4) scans(4);
        end
        drain = 1; empty_queue; scans(20); empty_queue; scans(20); empty_queue;
        quiet("T11 requests"); expected = n_log;
        n0 = n_nmi; keys = k(K_ALT) | k(K_STOP); scans(4); keys[K_RESTORE] = 1; scans(4); keys = 0; scans(8); empty_queue;
        if (n_nmi != n0 + 1) fail("T11: no NMI by RUN/STOP + RESTORE with ALT");
        quiet("T11 RUN/STOP"); expected = n_log;
        alt_opt = 0;
        $display("T11 done: %0d cases, %0d errors so far", n_cases, errors);

        // ---- T8
        slot = 112; frame = 134_454;
        scans(3);
        $display("T8 delay from the key to the SMC's queue, real scan of 1120 us:");
        delay("letter", 0, k(K_A));
        delay("Shift + letter, same instant", 0, k(K_LSHIFT) | k(K_A));
        delay("+ (Shift added)", 0, k(K_PLUS));
        delay("Shift + : with Shift held (Shift removed)", k(K_LSHIFT), k(K_COLON));
        delay("Shift + +, same instant (Shift swapped for Alt)", 0, k(K_LSHIFT) | k(K_PLUS));
        quiet("T8");

        if (errors != 0) $fatal(1, "tb_keyboard: %0d errors", errors);
        $display("tb_keyboard: PASSED, %0d key presses, %0d clocks", n_log, now);
        $finish;
    end
endmodule
