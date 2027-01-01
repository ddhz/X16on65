// Sound of the X16, with the real ROM: BASIC commands -> VERA and YM2151 -> x16_machine's mix -> M2M's filter (audio_out.v),
// recorded at 48 kHz without ("raw") and with the filter.
//
// Run: scripts/sim.sh tb sound [+PART=n] [+M2M_RATE]
// To listen: sim/build/sound-verilator/part<n>-raw.wav and part<n>-filter.wav
//
//   Part 1   PSG: silence before the first note; pitch, level, PSGPAN
//   Part 2   X16 reset while the PSG and the YM2151 play
//   Part 3   YM2151: as part 1, with FMNOTE and FMPAN
//   Part 4   FMPLAY: pitch and length of three notes
//   Part 5   PCM from the FIFO, 8 bits full scale, mono: level, pitch, silence when it is empty
//   Part 6   PCM stereo: left and right not swapped
//   Part 7   16 PSG voices and 8 FM voices together: the mix saturates and does not wrap round
//   Part 8   filter: a high PSG tone keeps its pitch and gets no false tones. +M2M_RATE: the filter as M2M connects it, which fails
//
// Expected pitches come from the note's name (equal temperament, A4 = 440 Hz), as in the ROM's audio/create_luts.py; levels from
// VERA's scale. Neither comes from the DUT.
// The commands go into the KERNAL's keyboard buffer: keys are slow and tb_type tests them. Not run in xsim: too slow.
//
// sim-rom: rom.bin
// sim-parts: 8
// sim-deps: @x16 M2M/vhdl/controllers/MiSTer/iir_filter.v M2M/vhdl/av_pipeline/audio_out.v
`timescale 1ns/1ps
module tb_sound;
    reg cpu_clk = 0;    always #62.5   cpu_clk = ~cpu_clk;
    reg pix_clk = 0;    always #20     pix_clk = ~pix_clk;
    reg audio_clk = 0;  always #40.690 audio_clk = ~audio_clk;  // 12.288 MHz, as M2M's clk_m2m.vhd
    reg cpu_reset_n = 0;
    reg pix_reset_n = 0;
    reg audio_reset = 1;                                        // M2M's: only at power-on

    wire vs_n;
    wire signed [15:0] audio_l, audio_r;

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
        .ps2_key(11'd0), .kbd_queue_count(), .nmi_req(1'b0),
        .ps2_mouse(25'd0), .ps2_mouse_wheel(8'd0), .joy1(12'd0), .joy2(12'd0), .rtc(65'd0),
        .vga_r(), .vga_g(), .vga_b(), .vga_hs_n(), .vga_vs_n(vs_n), .vga_de(), .audio_l(audio_l), .audio_r(audio_r)
    );

    // ---------------- The way to M2M's outputs ----------------
    // Two registers instead of the two cdc_stable (tb_main checks the first one)
    reg signed [15:0] main_l = 0, main_r = 0, raw_l = 0, raw_r = 0;
    always @(posedge cpu_clk)   begin main_l <= audio_l; main_r <= audio_r; end
    always @(posedge audio_clk) begin raw_l  <= main_l;  raw_r  <= main_r;  end

    // Ports as in av_pipeline.vhd, constants as in CORE/vhdl/globals.vhd. The module divides its clock by 512 for sample_rate 0 and
    // by 256 for 1: with M2M's 12.288 MHz, half of MiSTer's clock, 48 kHz needs a 1
    reg sample_rate = 1;
    wire signed [15:0] flt_l, flt_r;
    audio_out #(.CLK_RATE(12_288_000)) u_filter (
        .reset(audio_reset), .clk(audio_clk), .sample_rate(sample_rate),
        .flt_rate(32'd7056000), .cx(40'd4258969), .cx0(8'd3), .cx1(8'd3), .cx2(8'd1),
        .cy0(-24'sd6216759), .cy1(24'sd6143386), .cy2(-24'sd2023767),
        .att(5'd0), .mix(2'd0), .is_signed(1'b1), .core_l(raw_l), .core_r(raw_r), .alsa_l(16'd0), .alsa_r(16'd0),
        .al(flt_l), .ar(flt_r)
    );

    // ---------------- Recorder: 48 kHz, as M2M's HDMI and DAC take it ----------------
    localparam integer MAX = 48000 * 15;
    localparam [1:0] RAW_L = 0, RAW_R = 1, FLT_L = 2, FLT_R = 3;
    reg signed [15:0] rec [0:3][0:MAX-1];
    integer n = 0;                                              // samples recorded
    reg [7:0] tick = 0;
    integer flt_changes = 0;
    always @(posedge audio_clk) begin
        tick <= tick + 1;
        if (tick == 0 && !audio_reset) begin
            if (n == MAX) $fatal(1, "recording full");
            rec[RAW_L][n] = raw_l; rec[RAW_R][n] = raw_r; rec[FLT_L][n] = flt_l; rec[FLT_R][n] = flt_r;
            if (n > 0 && (flt_l != rec[FLT_L][n-1])) flt_changes = flt_changes + 1;
            n = n + 1;
        end
    end

    task wav(input string name, input integer ch, input integer from);  // header and samples: 32-bit words, little-endian
        integer fd, i;
        reg [31:0] w;
        begin
            fd = $fopen(name, "wb");
            w = "FFIR"; $fwrite(fd, "%u", w);  w = 36 + 4 * (n - from); $fwrite(fd, "%u", w);
            w = "EVAW"; $fwrite(fd, "%u", w);  w = " tmf"; $fwrite(fd, "%u", w);
            w = 16;     $fwrite(fd, "%u", w);  w = 32'h0002_0001; $fwrite(fd, "%u", w);   // PCM, 2 channels
            w = 48000;  $fwrite(fd, "%u", w);  w = 48000 * 4; $fwrite(fd, "%u", w);
            w = 32'h0010_0004; $fwrite(fd, "%u", w);                                      // 4 bytes, 16 bits
            w = "atad"; $fwrite(fd, "%u", w);  w = 4 * (n - from); $fwrite(fd, "%u", w);
            for (i = from; i < n; i = i + 1) begin w = {rec[ch + 1][i], rec[ch][i]}; $fwrite(fd, "%u", w); end
            $fclose(fd);
        end
    endtask

    // ---------------- Measuring ----------------
    localparam real PI = 3.14159265358979;
    function real note_hz(input integer octave, input integer semitone);        // semitone: 0 = C, 9 = A
        note_hz = 440.0 * 2.0 ** ((octave - 4) + (semitone - 9) / 12.0);
    endfunction
    function integer iabs(input integer v);
        iabs = v < 0 ? -v : v;
    endfunction
    function integer peak(input integer ch, input integer from, input integer len);
        integer i;
        begin
            peak = 0;
            for (i = from; i < from + len; i = i + 1) if (iabs(rec[ch][i]) > peak) peak = iabs(rec[ch][i]);
        end
    endfunction

    // Amplitude and phase of one frequency, Hann window
    real re, im;
    function real tone(input integer ch, input integer from, input integer len, input real f);
        integer i;
        real    w, sum;
        begin
            re = 0; im = 0; sum = 0;
            for (i = from; i < from + len; i = i + 1) begin
                w   = 0.5 - 0.5 * $cos(2.0 * PI * (i - from) / len);
                sum = sum + w;
                re  = re + w * rec[ch][i] * $cos(2.0 * PI * f * i / 48000.0);
                im  = im - w * rec[ch][i] * $sin(2.0 * PI * f * i / 48000.0);
            end
            tone = 2.0 * $sqrt(re * re + im * im) / sum;
        end
    endfunction

    // Frequency near f, from the phase's progress in a quarter of the window: unambiguous within +-2/len*fs.
    // A tone further away than that shows no amplitude at f.
    function real pitch(input integer ch, input integer from, input integer len, input real f);
        real a, d;
        integer win;
        begin
            win = len * 4 / 5;
            a = tone(ch, from, win, f);
            d = $atan2(im, re);
            a = tone(ch, from + len / 5, win, f);
            d = $atan2(im, re) - d;
            if (d > PI) d = d - 2.0 * PI;
            if (d < -PI) d = d + 2.0 * PI;
            pitch = f + d / (2.0 * PI) * 48000.0 / (len / 5);
        end
    endfunction

    task check_pitch(input string what, input integer ch, input integer from, input integer len, input real f);
        real got, a;
        begin
            got = pitch(ch, from, len, f);
            a   = tone(ch, from, len, f);
            $display("%s: %0.2f Hz, expected %0.2f (%0.2f %%); fundamental %0.0f, peak %0d", what, got, f, 100.0 * (got / f - 1.0), a,
                     peak(ch, from, len));
            if (a < 0.2 * peak(ch, from, len) || a < 50.0) $fatal(1, "%s: no tone at %0.2f Hz", what, f);
            if (tone(ch, from, len, f / 2.0) > 0.3 * a) $fatal(1, "%s: a tone one octave lower", what);
            if (got > 1.005 * f || got < 0.995 * f) $fatal(1, "%s: pitch wrong by more than 0.5 %%", what);
        end
    endtask
    task check_silent(input string what, input integer ch, input integer from, input integer len, input integer limit);
        begin
            $display("%s: peak %0d (limit %0d)", what, peak(ch, from, len), limit);
            if (peak(ch, from, len) > limit) $fatal(1, "%s: not silent", what);
        end
    endtask
    task check_range(input string what, input integer v, input integer lo, input integer hi);
        begin
            $display("%s: %0d", what, v);
            if (v < lo || v > hi) $fatal(1, "%s: %0d, expected %0d to %0d", what, v, lo, hi);
        end
    endtask

    task ms(input integer t);                                   // record for t milliseconds
        integer stop;
        begin
            stop = n + 48 * t;
            while (n < stop) @(negedge audio_clk);
        end
    endtask
    integer at;                                                 // first sample of the sound
    task wait_sound(input integer timeout_ms);
        integer stop;
        begin
            stop = n + 48 * timeout_ms;
            while (iabs(raw_l) < 100 && iabs(raw_r) < 100) begin
                @(negedge audio_clk);
                if (n > stop) $fatal(1, "no sound within %0d ms", timeout_ms);
            end
            at = n;
        end
    endtask

    // ---------------- The mix, at every pixel clock ----------------
    integer mix_max = 0, mix_min = 0, n_sat = 0;
    reg signed [31:0] sum_l = 0, sum_r = 0;
    function signed [15:0] clamp(input integer v);
        clamp = v > 32767 ? 16'h7FFF : v < -32768 ? 16'h8000 : v[15:0];
    endfunction
    always @(negedge pix_clk) begin                             // inputs are stable here; the output follows at the next edge
        if (audio_l !== clamp(sum_l) || audio_r !== clamp(sum_r))
            $fatal(1, "mix: %0d %0d, exact sum %0d %0d", audio_l, audio_r, sum_l, sum_r);
        sum_l = 32'(signed'(dut.ym_emu_l)) + 2 * 32'(signed'(dut.vera_al));
        sum_r = 32'(signed'(dut.ym_emu_r)) + 2 * 32'(signed'(dut.vera_ar));
        if (sum_l > mix_max) mix_max = sum_l;
        if (sum_l < mix_min) mix_min = sum_l;
        if (sum_l > 32767 || sum_l < -32768) n_sat = n_sat + 1;
    end

    // ---------------- Typing (from tb_type) ----------------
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

    // ---------------- Resets, in x16_reset.vhd's order: the CPU leaves last ----------------
    task start;
        begin
            @(negedge pix_clk) pix_reset_n = 1;
            repeat (16) @(posedge cpu_clk);
            @(negedge cpu_clk) cpu_reset_n = 1;
        end
    endtask
    task wait_ready;
        integer k;
        begin
            k = 0;
            while (rows_with("READY.") != 1) begin
                @(negedge vs_n);
                k = k + 1;
                if (k > 120) begin show; $fatal(1, "no READY."); end
            end
            repeat (3) @(negedge vs_n);
        end
    endtask
    task reset_while_playing;
        integer i, first, last;
        begin
            @(negedge cpu_clk) begin cpu_reset_n = 0; pix_reset_n = 0; end
            repeat (2000) @(posedge cpu_clk);
            if (dut.ym_emu_l != 0 || dut.ym_emu_r != 0) $fatal(1, "the reset does not silence the YM2151");
            start;
            first = n;
            repeat (20) @(negedge vs_n);                        // the old screen is still there
            wait_ready;
            last = first;
            for (i = first; i < n; i = i + 1) if (rec[RAW_L][i] != 0 || rec[RAW_R][i] != 0) last = i;
            $display("X16 reset: last sound %0.1f ms after it, peak %0d; filtered sound at the end: peak %0d", (last - first) / 48.0,
                     peak(RAW_L, first, n - first), peak(FLT_L, n - 480, 480));
            // Nothing resets the PSG's voices, as in upstream's VERA: the ROM silences them (init.s, call_audio_init)
            if (last - first > 48 * 200) $fatal(1, "the sound goes on after the X16's reset");
        end
    endtask

    // ---------------- Sequence ----------------
    integer   i, k, rom, got, part, from;
    real      f;
    reg [7:0] image [0:262143];
    localparam integer SEMITONE [0:2] = '{0, 4, 9};             // C, E, A
    initial begin
        if (!$value$plusargs("PART=%d", part)) $fatal(1, "+PART=1 to 8");
        for (i = 0; i < 40704;  i = i + 1) dut.u_lowram.mem[i]  = 8'h00;
        for (i = 0; i < 524288; i = i + 1) dut.u_bankram.mem[i] = 8'h00;
        rom = $fopen("rom.bin", "rb");
        if (rom == 0) $fatal(1, "cannot open rom.bin");
        got = $fread(image, rom);
        $fclose(rom);
        if (got != 262144) $fatal(1, "rom.bin: %0d bytes read, 262144 expected", got);
        for (i = 0; i < 262144; i = i + 1) dut.u_rom.mem[i] = image[i];
        repeat (100) @(posedge cpu_clk);
        @(negedge audio_clk) audio_reset = 0;
        start;
        wait_ready;
        ms(50);
        check_silent("before the first note, left",  RAW_L, 0, n, 0);
        check_silent("before the first note, right", RAW_R, 0, n, 0);
        check_silent("the same, filtered",           FLT_L, 0, n, 0);
        from = n;                                               // the WAV files start here

        case (part)
            1: begin
                enter("PSGNOTE0,$4A");
                wait_sound(200);
                ms(220);
                f = note_hz(4, 9);
                check_pitch("PSG A4, left",     RAW_L, at + 480, 9600, f);
                check_pitch("PSG A4, right",    RAW_R, at + 480, 9600, f);
                check_pitch("PSG A4, filtered", FLT_L, at + 480, 9600, f);
                // 1/16 of VERA's full scale: 32 x 511 / 8
                check_range("PSG voice, peak", peak(RAW_L, at + 480, 9600), 2030, 2060);
                enter("PSGPAN0,1"); ms(100);
                check_silent("PSGPAN 1 (left): right", RAW_R, n - 2400, 2400, 0);
                check_range("PSGPAN 1 (left): left", peak(RAW_L, n - 2400, 2400), 2030, 2060);
                enter("PSGPAN0,2"); ms(100);
                check_silent("PSGPAN 2 (right): left", RAW_L, n - 2400, 2400, 0);
                check_range("PSGPAN 2 (right): right", peak(RAW_R, n - 2400, 2400), 2030, 2060);
                enter("PSGPAN0,3"); ms(100);
                check_range("PSGPAN 3: left", peak(RAW_L, n - 2400, 2400), 2030, 2060);
            end
            2: begin
                enter("FMINST0,16:FMNOTE0,$4A:PSGNOTE0,$51");
                wait_sound(300);
                ms(100);
                if (peak(RAW_L, n - 2400, 2400) < 4000) $fatal(1, "PSG and FM do not both play");
                reset_while_playing;
            end
            3: begin
                enter("FMINST0,16");                            // organ: it does not fade
                enter("FMNOTE0,$4A");
                wait_sound(200);
                ms(320);
                f = note_hz(4, 9);
                check_pitch("FM A4, left",     RAW_L, at + 4800, 9600, f);
                check_pitch("FM A4, right",    RAW_R, at + 4800, 9600, f);
                check_pitch("FM A4, filtered", FLT_R, at + 4800, 9600, f);
                enter("FMPAN0,1"); ms(100);
                check_silent("FMPAN 1 (left): right", RAW_R, n - 2400, 2400, 0);
                check_range("FMPAN 1 (left): left", peak(RAW_L, n - 2400, 2400), 500, 32767);
                enter("FMPAN0,2"); ms(100);
                check_silent("FMPAN 2 (right): left", RAW_L, n - 2400, 2400, 0);
                check_range("FMPAN 2 (right): right", peak(RAW_R, n - 2400, 2400), 500, 32767);
                enter("FMPAN0,3"); ms(100);
                check_range("FMPAN 3: left", peak(RAW_L, n - 2400, 2400), 500, 32767);
            end
            4: begin                                            // T120, eighths: 15 frames of 1/59.52 s each, 7/8 of them sounding
                enter("FMPLAY0,\"T120L8O4CEA\"");
                wait_sound(300);
                ms(800);
                for (k = 0; k < 3; k = k + 1)
                    check_pitch($sformatf("FMPLAY note %0d", k + 1), RAW_L, at + 12096 * k + 1440, 7200, note_hz(4, SEMITONE[k]));
            end
            5: begin
                enter("1 FORI=0TO127:POKE$9F3D,128+((IAND4)=0):NEXT:POKE$9F3C,8");      // 127 or -128, 8 samples a period
                enter("POKE$9F3B,143:RUN");
                wait_sound(8000);
                ms(60);                                         // it lasts 42 ms: rate 8 = 3052 Hz
                f = 48828.125 * 8 / 128 / 8;
                check_pitch("PCM square, left",     RAW_L, at + 96, 1800, f);
                check_pitch("PCM square, filtered", FLT_L, at + 96, 1800, f);
                check_range("PCM full scale, peak", peak(RAW_L, at + 96, 1800), 32766, 32768);
                k = 0;                                          // the right channel follows half a VERA sample later
                for (i = at + 96; i < at + 1896; i = i + 1)
                    if (rec[RAW_R][i] != rec[RAW_L][i] && rec[RAW_R][i] != rec[RAW_L][i-1]) k = k + 1;
                if (k != 0) $fatal(1, "mono PCM: left and right differ");
                check_silent("PCM, buffer empty", RAW_L, n - 480, 480, 0);
            end
            6: begin
                f = 48828.125 * 8 / 128 / 8;
                enter("1 FORI=0TO255STEP2:POKE$9F3D,192+128*((IAND8)=0)");              // left: 64 or -64, 8 frames a period
                enter("2 POKE$9F3D,224+192*((IAND4)=0):NEXT:POKE$9F3C,8");              // right: 32 or -32, 4 frames
                enter("POKE$9F3B,159:RUN");
                wait_sound(8000);
                ms(60);
                check_pitch("PCM stereo, left",  RAW_L, at + 96, 1800, f);
                check_pitch("PCM stereo, right", RAW_R, at + 96, 1800, 2.0 * f);
                check_range("PCM stereo, left peak",  peak(RAW_L, at + 96, 1800), 16382, 16384);
                check_range("PCM stereo, right peak", peak(RAW_R, at + 96, 1800), 8190, 8192);
            end
            7: begin
                enter("FMCHORD0,\"O2CCCCCCCC\"");
                wait_sound(300);
                ms(150);
                $display("8 FM voices: peak %0d", peak(RAW_L, at, n - at));
                enter("PSGCHORD0,\"O1CCCCCCCCCCCCCCCC\"");
                enter("FMCHORD0,\"O2CCCCCCCC\"");
                ms(400);
                $display("exact sum of the mix: %0d to %0d; saturated during %0d pixel clocks", mix_min, mix_max, n_sat);
                if (mix_max < 36000 || mix_min > -36000) $fatal(1, "the test is too quiet to saturate the mix");
                check_range("loud chord, peak", peak(RAW_L, at, n - at), 32767, 32768);
                k = 0;                                          // the filter must not wrap round either
                for (i = at; i < n - 8; i = i + 1) begin
                    got = 1;
                    for (rom = 0; rom < 8; rom = rom + 1) if (rec[RAW_L][i + rom] < 30000) got = 0;
                    if (got == 1) begin
                        k = k + 1;
                        if (rec[FLT_L][i + 7] < 10000) $fatal(1, "filter wraps round: %0d at sample %0d", rec[FLT_L][i + 7], i + 7);
                    end
                end
                $display("filter followed %0d loud stretches", k);
                if (k == 0) $fatal(1, "no loud stretch found");
            end
            8: begin
                if ($test$plusargs("M2M_RATE")) sample_rate = 0;
                enter("PSGWAV0,191");                           // triangle: little besides the fundamental
                enter("PSGFREQ0,15000");
                wait_sound(200);
                ms(250);
                k = flt_changes;
                ms(100);
                $display("filter output: %0d new values in 100 ms (4800 = 48 kHz)", flt_changes - k);
                $display("15 kHz tone: raw %0.0f, filtered %0.0f; false tone at 9 kHz: raw %0.0f, filtered %0.0f",
                         tone(RAW_L, at + 2400, 9600, 15000.0), tone(FLT_L, at + 2400, 9600, 15000.0),
                         tone(RAW_L, at + 2400, 9600, 9000.0),  tone(FLT_L, at + 2400, 9600, 9000.0));
                if (tone(FLT_L, at + 2400, 9600, 9000.0) > 0.1 * tone(FLT_L, at + 2400, 9600, 15000.0))
                    $fatal(1, "the filter's output has a false tone at 9 kHz");
            end
            default: $fatal(1, "+PART=1 to 8");
        endcase
        wav($sformatf("part%0d-raw.wav", part),    RAW_L, from);
        wav($sformatf("part%0d-filter.wav", part), FLT_L, from);
        $display("tb_sound part %0d: passed, %0.1f s recorded", part, (n - from) / 48000.0);
        $finish;
    end

    initial begin
        #20_000_000_000;                                        // 20 s
        $fatal(1, "timeout");
    end
endmodule
