// SDHC card in SPI mode, simulation only. Never add this file to the Vivado project.
//
// Behaviour: SD Physical Layer Simplified Specification, SPI mode; commands: those of the X16 ROM (fat32/sdcard.s).
//   CMD0 CMD8 CMD55 ACMD41 CMD58 CMD13 CMD17 CMD24; any other: R1 "illegal command" and a message.
//   Silent until a CMD0 with a good CRC. CRC checked on CMD0 and CMD8 only. ACMD41 needs CMD8 before it and HCS = 1.
//   SPI mode 0: MOSI taken at SCK's rising edge, MISO changes t_miso after the falling edge.
//   miso = 1 while the card is not selected or absent: the slot's pull-up.
//   Raising CS ends any command. A block is written once its CRC is in, so CS may rise before the data response, as the ROM does.
//   Busy after a write lasts t_busy, also across a deselection. A command sent meanwhile is ignored, with a message.
//
// The image file is only read, sector by sector when needed; written sectors stay in memory. write_image() writes all of it to a new file.
//
// Violations, as strict as a real card may be. $fatal, or counted in `violations` if `strict` = 0:
//   - SCK above 400 kHz from the first CMD0 until ACMD41 has reported ready; above 25 MHz at any time;
//   - fewer than 74 clocks at 400 kHz or less, with CS and MOSI high, between power-on and the first CMD0;
//   - MOSI changes less than 5 ns before or after SCK's rising edge while selected.
// Before the first CMD0 fast clocks are not a violation, only not counted: after a card change the ROM sends CMD13 at full speed.
//
// GNU GPL v3 or later.
`timescale 1ns/1ps
module sd_card (
    input  wire cs_n,
    input  wire sck,
    input  wire mosi,
    output reg  miso
);
    // ---------------- Settings: change them from the testbench at any time ----------------
    integer ncr       = 1;                              // $FF bytes before a response, 1 to 8
    integer nac       = 2;                              // $FF bytes before a data block
    integer acmd41_n  = 2;                              // ACMD41 answers "not ready" this many times
    real    t_miso    = 10.0;                           // ns, MISO after SCK's falling edge; a real card: at most 14
    real    t_busy    = 20000.0;                        // ns, busy after a written block
    reg     strict    = 1;
    reg     verbose   = 0;                              // one line per command

    // ---------------- For the testbench to read ----------------
    integer violations = 0;
    integer n_cmds = 0, n_reads = 0, n_writes = 0, n_illegal = 0, n_ignored = 0;
    reg     present = 0;
    reg     ready = 0;                                  // ACMD41 has reported ready

    // ---------------- Image ----------------
    integer        fd = 0;
    integer        sectors = 0;
    reg   [4095:0] written [integer];                   // sectors written since the card was put in; byte 0 in the top bits

    // ---------------- Card ----------------
    reg            spi_mode = 0, app = 0, got_cmd8 = 0;
    integer        acmd41_left = 0, wake_clocks = 0;
    realtime       busy_until = 0;

    reg     [47:0] cmd;
    integer        cmd_len = 0;                         // bytes of the command received
    reg            cmd_fast = 0;                        // a clock above 400 kHz during these bytes

    reg      [7:0] queue [0:15];                        // response bytes
    integer        q_len = 0, q_pos = 0;
    reg            rd = 0;                              // sending a block: nac x $FF, $FE, 512 bytes, 2 bytes of CRC
    integer        rd_pos = 0;
    reg   [4095:0] rd_data;
    reg     [15:0] rd_crc;

    integer        wr = 0;                              // 0: no write, 1: wait for the token, 2: data and CRC
    integer        wr_pos = 0, wr_sector = 0;
    reg   [4095:0] wr_data;

    integer        bits = 0;
    reg      [7:0] rx = 8'hFF, tx = 8'hFF;
    realtime       last_rise = -1.0e6, last_mosi = -1.0e6;

    initial miso = 1'b1;

    task violation(input string what);
        begin
            violations = violations + 1;
            if (strict) $fatal(1, "sd_card, %0t ps: %s", $realtime, what);
            else        $display("sd_card, %0t ps: violation: %s", $realtime, what);
        end
    endtask

    function automatic [6:0] crc7(input [39:0] d);
        integer i;
        begin
            crc7 = 0;
            for (i = 39; i >= 0; i = i - 1) crc7 = {crc7[5:0], 1'b0} ^ ((d[i] ^ crc7[6]) ? 7'h09 : 7'h00);
        end
    endfunction
    function automatic [15:0] crc16(input [4095:0] d);
        integer i;
        begin
            crc16 = 0;
            for (i = 4095; i >= 0; i = i - 1) crc16 = {crc16[14:0], 1'b0} ^ ((d[i] ^ crc16[15]) ? 16'h1021 : 16'h0000);
        end
    endfunction

    task end_command;
        begin q_len = 0; q_pos = 0; rd = 0; wr = 0; cmd_len = 0; bits = 0; end
    endtask

    task power_on;
        begin
            end_command;
            spi_mode = 0; ready = 0; app = 0; got_cmd8 = 0; wake_clocks = 0; busy_until = 0;
        end
    endtask

    // ---------------- Card in and out ----------------
    task eject;
        begin
            present = 0;
            miso <= 1'b1;
            power_on;
            if (fd != 0) $fclose(fd);
            fd = 0;
            written.delete();
        end
    endtask

    // Also puts another card in place of the present one
    task insert(input string image);
        integer dummy;
        begin
            eject;
            fd = $fopen(image, "rb");
            if (fd == 0) $fatal(1, "sd_card: cannot open %s (scripts/mk-sd-image.sh)", image);
            dummy   = $fseek(fd, 0, 2);
            sectors = $ftell(fd) / 512;
            present = 1;
        end
    endtask

    task get_sector(input integer n, output reg [4095:0] data);
        integer got;
        begin
            if (written.exists(n)) data = written[n];
            else begin
                got = $fseek(fd, n * 512, 0);
                got = $fread(data, fd);
                if (got != 512) $fatal(1, "sd_card: sector %0d: %0d bytes read", n, got);
            end
        end
    endtask

    task write_image(input string name);
        integer        out, n, i;
        reg   [4095:0] data;
        begin
            out = $fopen(name, "wb");
            if (out == 0) $fatal(1, "sd_card: cannot write %s", name);
            for (n = 0; n < sectors; n = n + 1) begin
                get_sector(n, data);
                for (i = 0; i < 512; i = i + 1) $fwrite(out, "%c", data[4095 - 8 * i -: 8]);   // %u is wrong in xsim
            end
            $fclose(out);
        end
    endtask

    // ---------------- Commands ----------------
    task push(input [7:0] b); begin queue[q_len] = b; q_len = q_len + 1; end endtask
    task respond(input [7:0] r1);
        integer i;
        begin
            q_len = 0; q_pos = 0;
            for (i = 0; i < ncr; i = i + 1) push(8'hFF);
            push(r1);
        end
    endtask

    task run_command;
        reg  [5:0] c;
        reg [31:0] arg;
        reg        good, acmd;
        reg  [7:0] idle;
        begin
            c = cmd[45:40]; arg = cmd[39:8];
            good = cmd[7:0] == {crc7(cmd[47:8]), 1'b1};
            acmd = app; app = 0;
            if (verbose)
                $display("sd_card, %0t ps: %0sCMD%0d %08h%s", $realtime, acmd ? "A" : "", c, arg, spi_mode ? "" : " (not in SPI mode yet)");
            if (!spi_mode && !(c == 0 && good)) n_ignored = n_ignored + 1;
            else begin
                n_cmds = n_cmds + 1;
                if (!spi_mode) begin
                    if (wake_clocks < 74) violation($sformatf("%0d clocks before the first CMD0, at least 74 needed", wake_clocks));
                    if (cmd_fast)         violation("first CMD0 sent with SCK above 400 kHz");
                    spi_mode = 1;
                end
                rd = 0; wr = 0;
                idle = ready ? 8'h00 : 8'h01;
                if ((c == 0 || c == 8) && !good) begin
                    $display("sd_card, %0t ps: CMD%0d refused, wrong CRC", $realtime, c);
                    respond(idle | 8'h08);
                end else if (c == 0) begin
                    ready = 0; got_cmd8 = 0; acmd41_left = acmd41_n;
                    respond(8'h01);
                end else if (c == 8) begin
                    got_cmd8 = 1;
                    respond(idle); push(8'h00); push(8'h00); push({4'h0, arg[11:8]}); push(arg[7:0]);
                end else if (c == 55) begin
                    app = 1;
                    respond(idle);
                end else if (c == 41 && acmd) begin
                    if (!got_cmd8 || !arg[30]) $display("sd_card, %0t ps: ACMD41 without CMD8 or HCS: never ready", $realtime);
                    else if (acmd41_left > 0)  acmd41_left = acmd41_left - 1;
                    else                       ready = 1;
                    respond(ready ? 8'h00 : 8'h01);
                end else if (c == 58) begin
                    respond(idle); push(ready ? 8'hC0 : 8'h00); push(8'hFF); push(8'h80); push(8'h00);
                end else if (ready && c == 13) begin
                    respond(8'h00); push(8'h00);
                end else if (ready && (c == 17 || c == 24)) begin
                    if (arg >= sectors) begin
                        $display("sd_card, %0t ps: CMD%0d, sector %0d is beyond the end of the card", $realtime, c, arg);
                        respond(8'h40);
                    end else begin
                        respond(8'h00);
                        if (c == 17) begin
                            get_sector(arg, rd_data);
                            rd_crc = crc16(rd_data);
                            rd = 1; rd_pos = -nac - 1;
                        end else begin
                            wr = 1; wr_sector = arg;
                        end
                    end
                end else begin
                    n_illegal = n_illegal + 1;
                    $display("sd_card, %0t ps: illegal command %0sCMD%0d %08h", $realtime, acmd ? "A" : "", c, arg);
                    respond(idle | 8'h04);
                end
            end
        end
    endtask

    // A complete byte from the host
    task receive(input [7:0] b);
        begin
            if (wr == 2) begin
                if (wr_pos < 512) wr_data = {wr_data[4087:0], b};
                wr_pos = wr_pos + 1;
                if (wr_pos == 514) begin
                    written[wr_sector] = wr_data;
                    n_writes = n_writes + 1;
                    q_len = 0; q_pos = 0; push(8'hE5);  // data accepted
                    busy_until = $realtime + t_busy;
                    wr = 0;
                end
            end else if (wr == 1 && q_pos == q_len && b == 8'hFE) begin
                wr = 2; wr_pos = 0;
            end else if (cmd_len > 0 || b[7:6] == 2'b01) begin
                cmd = {cmd[39:0], b};
                cmd_len = cmd_len + 1;
                if (cmd_len == 6) begin
                    cmd_len = 0;
                    if ($realtime < busy_until) begin
                        n_ignored = n_ignored + 1;
                        $display("sd_card, %0t ps: CMD%0d ignored, the card is busy", $realtime, cmd[45:40]);
                    end else run_command;
                    cmd_fast = 0;
                end
            end else if (wr == 1 && b != 8'hFF) begin
                $display("sd_card, %0t ps: byte %02h instead of a data token, write dropped", $realtime, b);
                wr = 0;
            end
        end
    endtask

    // The next byte to the host
    task next_byte;
        begin
            tx = 8'hFF;
            if (q_pos < q_len) begin
                tx = queue[q_pos]; q_pos = q_pos + 1;
            end else if ($realtime < busy_until) tx = 8'h00;
            else if (rd) begin
                if      (rd_pos == -1)  tx = 8'hFE;
                else if (rd_pos == 512) tx = rd_crc[15:8];
                else if (rd_pos == 513) begin tx = rd_crc[7:0]; rd = 0; n_reads = n_reads + 1; end
                else if (rd_pos >= 0)   tx = rd_data[4095 - 8 * rd_pos -: 8];
                rd_pos = rd_pos + 1;
            end
        end
    endtask

    // ---------------- Bus ----------------
    always @(mosi) begin
        if (present && !cs_n && $realtime - last_rise < 5.0) violation("MOSI changes at SCK's rising edge (hold)");
        last_mosi = $realtime;
    end

    always @(posedge sck) if (present) begin : rise
        realtime period;
        period = $realtime - last_rise;
        last_rise = $realtime;
        if (period < 39.9) violation("SCK above 25 MHz");
        if (cs_n) begin
            if (mosi && period >= 2499.0) wake_clocks = wake_clocks + 1;
        end else begin
            if ($realtime - last_mosi < 5.0) violation("MOSI changes at SCK's rising edge (setup)");
            // The period before a command's first bit is not the command's
            if (period < 2499.0 && (cmd_len > 0 || bits > 0)) cmd_fast = 1;
            if (spi_mode && !ready && period < 2499.0) violation("SCK above 400 kHz before ACMD41 reports ready");
            rx = {rx[6:0], mosi};
            bits = bits + 1;
            if (bits == 8) begin
                bits = 0;
                receive(rx);
                if (cmd_len == 0) cmd_fast = 0;
            end
        end
    end

    always @(negedge sck) if (present && !cs_n) begin
        if (bits == 0) next_byte;
        miso <= #(t_miso) tx[7 - bits];
    end

    always @(negedge cs_n) if (present) begin
        bits = 0;
        next_byte;
        miso <= #(t_miso) tx[7];
    end

    always @(posedge cs_n) if (present) begin
        end_command;
        miso <= #(t_miso) 1'b1;
    end
endmodule
