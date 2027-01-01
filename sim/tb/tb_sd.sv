// The SD card model, sim/models/sd_card.sv, and the test images of scripts/mk-sd-image.sh.
//
//   SPI master of this testbench, byte by byte -> sd_card
//
// Checks: silence without a card and before CMD0; start of the card with several answer delays and ACMD41 repeats; MBR, boot
// sector, directory, BIG.BIN against its formula, FRAG.BIN along its cluster chain, all against the image file; block CRC;
// write, busy, read back, contents written out (sd-out.img, then checked by scripts/check-sd-image.sh); a command, a read and
// a write cut short by CS; wrong CRC, illegal commands, sector beyond the end; another card put in; MISO one bit late.
// Every strict check is provoked and counted. +FAULT=1 ... +FAULT=7 provokes one with `strict` on: the run must fail.
//
// All errors are counted before it fails.
//
// sim-sd: sd.img sd2.img
// sim-xelab: -debug typical
// sim-deps: sim/models/sd_card.sv
`timescale 1ns/1ps
module tb_sd;
    reg  cs_n = 1, sck = 0, mosi = 1;
    wire miso;
    sd_card card (.cs_n(cs_n), .sck(sck), .mosi(mosi), .miso(miso));

    integer errors = 0, checks = 0;
    real    half = 1280.0;                              // ns, half an SCK period: 390.6 kHz as VERA, or 40 = 12.5 MHz
    real    t_mosi = 0.0;                               // ns, MOSI after SCK's falling edge
    localparam real SLOW = 1280.0, FAST = 40.0;

    task check(input good, input string what);
        begin
            checks = checks + 1;
            if (!good) begin errors = errors + 1; $display("ERROR at %0t ps: %s", $realtime, what); end
        end
    endtask

    // ---------------- SPI master: as VERA's, MISO taken at the rising edge ----------------
    task spi(input [7:0] out, output [7:0] in);
        integer i;
        begin
            for (i = 7; i >= 0; i = i - 1) begin
                #(t_mosi) mosi = out[i];
                #(half - t_mosi) in[i] = miso; sck = 1;
                #(half) sck = 0;
            end
        end
    endtask
    task get(output [7:0] b); spi(8'hFF, b); endtask
    task clocks(input integer n);                       // n bytes
        reg [7:0] b;
        repeat (n) get(b);
    endtask
    task deselect; begin #(half) cs_n = 1; clocks(1); end endtask
    task select_card; begin #(half) cs_n = 0; clocks(1); end endtask

    task send(input [5:0] c, input [31:0] arg, input [7:0] crc);
        reg [7:0] b;
        begin spi({2'b01, c}, b); spi(arg[31:24], b); spi(arg[23:16], b); spi(arg[15:8], b); spi(arg[7:0], b); spi(crc, b); end
    endtask
    // Selected afterwards. r1 = $FF: no answer. delay = number of $FF bytes before it
    integer delay;
    task command(input [5:0] c, input [31:0] arg, input [7:0] crc, output [7:0] r1);
        begin
            deselect; select_card;
            send(c, arg, crc);
            r1 = 8'hFF; delay = -1;
            while (r1[7] && delay < 9) begin get(r1); delay = delay + 1; end
        end
    endtask
    task expect_r1(input [5:0] c, input [31:0] arg, input [7:0] crc, input [7:0] want, input string what);
        reg [7:0] r1;
        begin
            command(c, arg, crc, r1);
            check(r1 === want, $sformatf("%s: CMD%0d answers %02h, expected %02h", what, c, r1, want));
        end
    endtask

    task wake; begin half = SLOW; cs_n = 1; clocks(10); end endtask
    task init_card(input integer not_ready);
        reg [7:0] r1, b;
        integer   n;
        begin
            wake;
            expect_r1(0, 0, 8'h95, 8'h01, "start");
            check(delay == card.ncr, "answer delay");
            expect_r1(8, 32'h1AA, 8'h87, 8'h01, "start");
            get(b); check(b === 8'h00, "R7, byte 1"); get(b); check(b === 8'h00, "R7, byte 2");
            get(b); check(b === 8'h01, "R7, voltage"); get(b); check(b === 8'hAA, "R7, pattern");
            n = 0; r1 = 8'h01;
            while (r1 !== 8'h00 && n < 20) begin
                expect_r1(55, 0, 8'h01, 8'h01, "start");
                command(41, 32'h4000_0000, 8'h01, r1);
                n = n + 1;
            end
            check(n == not_ready + 1, $sformatf("ACMD41 sent %0d times", n));
            expect_r1(58, 0, 8'h01, 8'h00, "start");
            get(b); check(b === 8'hC0, "OCR"); get(b); check(b === 8'hFF, "OCR"); get(b); check(b === 8'h80, "OCR"); get(b); check(b === 8'h00, "OCR");
            deselect;
            half = FAST;
        end
    endtask

    // ---------------- Blocks ----------------
    reg [4095:0] blk, want;
    function automatic [15:0] crc_byte(input [15:0] crc, input [7:0] d);     // CRC16-CCITT, a byte at a time
        reg [7:0] x;
        begin
            x = crc[15:8] ^ d; x = x ^ (x >> 4);
            crc_byte = {crc[7:0], 8'h00} ^ {x[3:0], 12'h000} ^ {3'b000, x, 5'b00000} ^ {8'h00, x};
        end
    endfunction
    task read_block(input [31:0] n, output good);       // result in blk
        reg  [7:0] b, hi, lo;
        reg [15:0] crc;
        integer    i;
        begin
            command(17, n, 8'h01, b);
            good = b === 8'h00;
            i = 0; b = 8'hFF;
            while (b === 8'hFF && i < 40) begin get(b); i = i + 1; end
            good = good && b === 8'hFE && i == card.nac + 1;
            crc = 0;
            for (i = 0; i < 512; i = i + 1) begin get(b); blk = {blk[4087:0], b}; crc = crc_byte(crc, b); end
            get(hi); get(lo);
            good = good && {hi, lo} === crc;
            deselect;
        end
    endtask
    task read_ok(input [31:0] n, input string what);
        reg good;
        begin read_block(n, good); check(good, $sformatf("%s: sector %0d not read, or wrong CRC", what, n)); end
    endtask

    // The same sector straight from the image file
    integer fd;
    task from_file(input integer n);
        integer got;
        begin got = $fseek(fd, n * 512, 0); got = $fread(want, fd); if (got != 512) $fatal(1, "tb_sd: image too short"); end
    endtask
    task compare(input integer n, input string what);
        begin read_ok(n, what); from_file(n); check(blk === want, $sformatf("%s: sector %0d differs from the image", what, n)); end
    endtask

    task write_begin(input [31:0] n, input [4095:0] d, input integer bytes);
        reg [7:0] b;
        integer   i;
        begin
            expect_r1(24, n, 8'h01, 8'h00, "write");
            clocks(1);
            spi(8'hFE, b);
            for (i = 0; i < bytes; i = i + 1) spi(d[4095 - 8 * i -: 8], b);
        end
    endtask

    function [7:0]  b8(input integer i);  b8  = blk[4095 - 8 * i -: 8]; endfunction
    function [31:0] b16(input integer i); b16 = {16'd0, b8(i + 1), b8(i)}; endfunction
    function [31:0] b32(input integer i); b32 = {b8(i + 3), b8(i + 2), b8(i + 1), b8(i)}; endfunction
    function [7:0]  big(input integer i); big = 8'((i % 256) * (1 + 2 * (i / 65536)) + 37 * (i / 256)); endfunction

    integer part, fat, data, root;                      // sectors: partition, first FAT, cluster 2, root directory
    integer first, size;                                // of the file found
    task find(input [87:0] name);                       // in the first sector of the root directory
        integer i;
        begin
            read_ok(root, "directory");
            first = 0; size = 0;
            for (i = 0; i < 512; i = i + 32)
                if (blk[4095 - 8 * i -: 88] === name && b8(i + 11) !== 8'h0F) begin
                    first = {b8(i + 21), b8(i + 20), b8(i + 27), b8(i + 26)}; size = b32(i + 28);
                end
            check(first != 0, $sformatf("%s not in the directory", name));
        end
    endtask
    // Follow the cluster chain and compare with BIG.BIN's formula + plus. jumps = clusters that are not neighbours
    integer jumps, frag_first;
    task read_file(input [87:0] name, input integer plus);
        integer c, n, i, bad, next;
        begin
            find(name);
            c = first; n = 0; bad = 0; jumps = 0;
            while (c < 32'h0FFF_FFF8 && c >= 2 && n < 1000) begin
                compare(data + c - 2, $sformatf("%s", name));
                for (i = 0; i < 512 && n * 512 + i < size; i = i + 1)
                    if (b8(i) !== 8'(big(n * 512 + i) + plus)) bad = bad + 1;
                read_ok(fat + c / 128, "FAT");
                next = b32(4 * (c % 128)) & 32'h0FFF_FFFF;
                if (next < 32'h0FFF_FFF8 && next != c + 1) jumps = jumps + 1;
                c = next; n = n + 1;
            end
            check(bad == 0, $sformatf("%s: %0d bytes differ from the formula", name, bad));
            check(n == (size + 511) / 512, $sformatf("%s: %0d clusters", name, n));
        end
    endtask

    // ---------------- Violations ----------------
    task expect_violation(input integer v0, input integer least, input string what);
        check(card.violations >= v0 + least, $sformatf("not noticed: %s", what));
    endtask
    task provoke(input integer n);
        reg [7:0] b;
        integer   v0;
        begin
            half = SLOW; cs_n = 1; t_mosi = 0.0;
            card.insert("sd.img");
            v0 = card.violations;
            case (n)
                1: begin clocks(7); #(SLOW) cs_n = 0; send(0, 0, 8'h95); expect_violation(v0, 1, "56 clocks before CMD0"); end
                2: begin wake; half = FAST; #(SLOW) cs_n = 0; send(0, 0, 8'h95); expect_violation(v0, 1, "fast CMD0"); end
                3: begin
                    wake; expect_r1(0, 0, 8'h95, 8'h01, "fault 3");
                    check(card.violations == v0, "violation too early");
                    half = 1200.0; clocks(1); expect_violation(v0, 1, "417 kHz before ACMD41 reports ready");
                end
                4: begin                                // MOSI changes together with SCK's rising edge
                    init_card(card.acmd41_n); select_card;
                    check(card.violations == v0, "violation too early");
                    #40 sck = 1; mosi = 0; #40 sck = 0;
                    expect_violation(v0, 1, "MOSI at the rising edge");
                end
                5: begin                                // 3 ns before it
                    init_card(card.acmd41_n); select_card;
                    #37 mosi = 0; #3 sck = 1; #40 sck = 0;
                    expect_violation(v0, 1, "MOSI 3 ns before the rising edge");
                end
                6: begin
                    init_card(card.acmd41_n); select_card;
                    check(card.violations == v0, "violation too early");
                    half = 15.0; clocks(1); expect_violation(v0, 1, "33 MHz");
                end
                7: begin                                // 3 ns after it
                    init_card(card.acmd41_n); select_card;
                    check(card.violations == v0, "violation too early");
                    #40 sck = 1; #3 mosi = 0; #37 sck = 0;
                    expect_violation(v0, 1, "MOSI 3 ns after the rising edge");
                end
                default: $fatal(1, "tb_sd: no fault %0d", n);
            endcase
            mosi = 1; sck = 0; half = SLOW; #(SLOW) cs_n = 1;
        end
    endtask

    // ---------------- Test ----------------
    integer      i, n, fault;
    reg    [7:0] b, b2;
    reg          good;
    reg [4095:0] pattern;
    realtime     t0;
    initial begin
        for (i = 0; i < 512; i = i + 1) pattern[4095 - 8 * i -: 8] = 8'(8'hA5 ^ (i * 7) ^ (i >> 8));
        fd = $fopen("sd.img", "rb");
        if (fd == 0) $fatal(1, "tb_sd: no sd.img");
        #100;

        if ($value$plusargs("FAULT=%d", fault)) begin
            provoke(fault);
            $display("tb_sd: fault %0d was not noticed", fault);
            $finish;
        end

        // No card
        wake;
        expect_r1(0, 0, 8'h95, 8'hFF, "no card");

        // Silent until a good CMD0
        card.insert("sd.img");
        wake;
        expect_r1(58, 0, 8'h01, 8'hFF, "before CMD0");
        half = FAST; expect_r1(13, 0, 8'h01, 8'hFF, "before CMD0, fast"); half = SLOW;
        expect_r1(0, 0, 8'h97, 8'hFF, "first CMD0 with a wrong CRC");
        check(card.n_ignored == 3 && card.n_cmds == 0, "ignored commands not counted");

        // Between CMD0 and ready
        expect_r1(0, 0, 8'h95, 8'h01, "CMD0");
        expect_r1(0, 0, 8'h97, 8'h09, "CMD0 with a wrong CRC");
        expect_r1(8, 32'h1AA, 8'h89, 8'h09, "CMD8 with a wrong CRC");
        expect_r1(17, 0, 8'h01, 8'h05, "read before ready");
        expect_r1(41, 32'h4000_0000, 8'h01, 8'h05, "CMD41 without CMD55");
        for (i = 0; i < 4; i = i + 1) begin             // CMD8 was refused
            expect_r1(55, 0, 8'h01, 8'h01, "ACMD41 without CMD8");
            expect_r1(41, 32'h4000_0000, 8'h01, 8'h01, "ACMD41 without CMD8");
        end
        expect_r1(8, 32'h1AA, 8'h87, 8'h01, "CMD8");
        for (i = 0; i < 4; i = i + 1) begin
            expect_r1(55, 0, 8'h01, 8'h01, "ACMD41 without HCS");
            expect_r1(41, 0, 8'h01, 8'h01, "ACMD41 without HCS");
        end

        // Start, with other delays
        card.ncr = 8; card.acmd41_n = 0; init_card(0);
        card.ncr = 3; card.acmd41_n = 5; init_card(5);
        card.ncr = 1; card.acmd41_n = 2; init_card(2);
        expect_r1(13, 0, 8'h01, 8'h00, "status"); get(b); check(b === 8'h00, "status, byte 2");

        // Contents
        compare(0, "MBR");
        check(b16(510) == 32'hAA55 && b8(450) == 8'h0C, "MBR: signature or partition type");
        part = b32(454); check(part == 2048, "partition does not start at sector 2048");
        compare(part, "boot sector");
        check(b8(13) == 1 && b8(16) == 2 && b16(510) == 32'hAA55, "boot sector");
        fat  = part + b16(14);
        data = fat + 2 * b32(36);
        root = data + b32(44) - 2;
        compare(root, "root directory");
        // One jump: over the root directory's second cluster
        read_file("BIG     BIN", 0);  check(size == 70000 && jumps == 1, $sformatf("BIG.BIN: size %0d, %0d jumps", size, jumps));
        card.nac = 20; card.t_miso = 14.0;
        read_file("FRAG    BIN", 1);  check(size == 5000 && jumps == 9, $sformatf("FRAG.BIN: size %0d, %0d jumps", size, jumps));
        frag_first = first;
        card.nac = 0;
        compare(card.sectors - 1, "last sector");
        card.nac = 2;

        // Errors after the start
        expect_r1(17, card.sectors, 8'h01, 8'h40, "read beyond the end");
        expect_r1(24, card.sectors, 8'h01, 8'h40, "write beyond the end");
        n = card.n_illegal;
        expect_r1(18, 0, 8'h01, 8'h04, "illegal command");
        expect_r1(55, 0, 8'h01, 8'h00, "illegal command"); expect_r1(23, 1, 8'h01, 8'h04, "illegal ACMD23");
        check(card.n_illegal == n + 2, "illegal commands not counted");

        // Write into a file, and into the last sector
        t0 = $realtime;
        write_begin(data + frag_first - 2, pattern, 512); clocks(2);
        get(b); check(b[4:0] === 5'b00101, $sformatf("data response %02h", b));
        t0 = $realtime;
        get(b); check(b === 8'h00, "not busy after a write");
        #(half) cs_n = 1; get(b); check(b === 8'hFF, "MISO not released while busy");
        n = card.n_ignored;
        select_card; send(13, 0, 8'h01);
        check(card.n_ignored == n + 1, "command taken while busy");
        i = 0; b = 8'h00;
        while (b !== 8'hFF && i < 1000) begin get(b); i = i + 1; end
        check($realtime - t0 > card.t_busy - 700.0 && $realtime - t0 < card.t_busy + 1400.0, "length of busy");
        read_ok(data + frag_first - 2, "read back"); check(blk === pattern, "read back: wrong data");
        write_begin(card.sectors - 1, ~pattern, 512); clocks(2);
        deselect;                                       // before the data response, as the ROM
        #(card.t_busy);
        read_ok(card.sectors - 1, "read back"); check(blk === ~pattern, "read back, CS raised early: wrong data");
        check(card.n_writes == 2, "blocks written");

        // Cut short by CS
        write_begin(data + frag_first - 2, ~pattern, 511);
        deselect;
        read_ok(data + frag_first - 2, "after a write cut short"); check(blk === pattern, "a write cut short changed the card");
        command(17, 0, 8'h01, b); clocks(100);
        deselect; get(b); check(b === 8'hFF, "data after CS");
        compare(0, "after a read cut short");
        select_card; spi(8'h51, b); spi(8'h00, b);
        deselect;
        compare(part, "after a command cut short");
        select_card; repeat (3) begin #40 sck = 1; #40 sck = 0; end
        #40 cs_n = 1;
        compare(part, "after 3 bits");

        // MISO after the next rising edge: every byte comes one bit late
        card.t_miso = 45.0;
        read_block(part, good); from_file(part);
        check(!good && blk !== want, "MISO 45 ns late not noticed");
        card.t_miso = 10.0;
        compare(part, "MISO in time again");

        card.write_image("sd-out.img");

        // The new file, as a card: the two written sectors, everything else as before
        card.insert("sd-out.img");
        init_card(2);
        check(card.sectors == 131072, "sd-out.img: size");
        read_ok(data + frag_first - 2, "sd-out.img"); check(blk === pattern, "sd-out.img: first written sector");
        read_ok(card.sectors - 1, "sd-out.img"); check(blk === ~pattern, "sd-out.img: last sector");
        read_file("BIG     BIN", 0);
        compare(0, "sd-out.img"); compare(part + 1, "sd-out.img");

        // Another card: silent until it is started. Then the first one again, without what was written
        card.insert("sd2.img");
        expect_r1(13, 0, 8'h01, 8'hFF, "another card");
        init_card(2);
        read_ok(root, "another card"); check(blk[4095 -: 88] === "X16OTHER   ", "another card: label");
        card.insert("sd.img");
        init_card(2);
        compare(data + frag_first - 2, "first card again");
        #(half) cs_n = 0; command(17, 0, 8'h01, b); clocks(20);
        card.eject;
        get(b); check(b === 8'hFF, "card taken out during a read");

        check(card.violations == 0, "violations in a good run");
        card.strict = 0;
        for (i = 1; i <= 7; i = i + 1) provoke(i);

        if (errors != 0) $fatal(1, "tb_sd failed: %0d errors in %0d checks", errors, checks);
        $display("tb_sd: passed, %0d checks, %0d violations provoked", checks, card.violations);
        $finish;
    end
endmodule
