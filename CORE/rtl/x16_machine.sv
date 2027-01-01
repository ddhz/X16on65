//============================================================================
// x16_machine.sv  -  the Commander X16 without any platform glue.
//
// Adapted from x16_mister x16.sv@3a22474 (lines 342-1757).  What changed:
//   - plain ports: no hps_io, no sys/, no PLL; clocks and resets are inputs (x16_reset.vhd);
//   - both CPUs as upstream, but a change of CPU waits for the next X16 reset instead of causing one, and the 65C02 has
//     two corrections: a vector pull signal of its own (upstream: every read of $FFFA-$FFFF), and a reset that also works while
//     WAI, STP or a memory holds it.  Upstream's r65c02 comparison build is left out;
//   - banked RAM: banks 0-63 in block RAM (x16_bank_ram.sv), 64-255 in the MEGA65's SDRAM through our own
//     controller (x16_sdram.sv).  With ram_2mb = 0 banks 64-255 are open bus, as on an X16 with 512 KB;
//   - cartridge, ROM banks 32-255, in the same SDRAM, filled by cart_loader.vhd (upstream: cart_backer.sv).  A table says for each
//     bank whether it is there and writable; a missing one reads $FF and ignores writes, as do ROM banks 16-31;
//   - keyboard, mouse, pads and wall clock arrive in the cpu_clk domain (M2M's main_clk), so
//     upstream's synchronisers on them are gone;
//   - new: nmi_req, and the fill level of the SMC's key queue as an output (keyboard.vhd);
//   - SD: VERA's own SPI master, not upstream's spi_sd_master100.sv; its four signals are ports;
//   - left out: VERA2 bitmap ($9F60), serial card ($9FE0), ROM file checks, saving of the RTC's
//     settings RAM (nvram_backer) and of the cartridge;
//   - VERA's data bus is split into read and write (x16_vera_top.v), no tristate.
//
// The VERA pipeline and the YM2151 handshake are upstream's, otherwise unchanged.  Crossings between
// cpu_clk and pix_clk: constraints in CORE/CORE.xdc.
//
// Upstream's comments marked (up) are kept where they explain a fix.
//============================================================================
module x16_machine #(
    parameter bit SDRAM_ODDR = 1         // 0 for simulators without Xilinx's library (x16_sdram.sv, USE_ODDR)
) (
    input  logic        cpu_clk,         // 8 MHz
    input  logic        cpu_reset_n,     // cpu_clk domain
    input  logic        pix_clk,         // 25 MHz
    input  logic        pix_reset_n,     // pix_clk domain

    // RAM size: 1 = 2 MB, 0 = 512 KB.  cpu_clk domain, taken over only while cpu_reset_n is low
    input  logic        ram_2mb,

    // CPU: 1 = 65C02, 0 = 65C816.  As ram_2mb
    input  logic        cpu_65c02,

    // SDRAM (x16_sdram.sv).  Not used: ram_2mb = 0, mem_clk = 0, sdram_rst = 1.
    // With ram_2mb = 1 keep the X16 in reset until sdram_init_done
    input  logic        mem_clk,         // 80 MHz, edges aligned with cpu_clk, same MMCM
    input  logic        sdram_rst,       // MMCM not locked, cpu_clk domain; never an X16 reset
    output logic        sdram_init_done, // cpu_clk domain
    output logic        sdram_clk,
    output logic        sdram_cke,
    output logic        sdram_cs_n,
    output logic        sdram_ras_n,
    output logic        sdram_cas_n,
    output logic        sdram_we_n,
    output logic  [1:0] sdram_ba,
    output logic [12:0] sdram_a,
    output logic  [1:0] sdram_dqm,
    output logic [15:0] sdram_dq_o,
    output logic [15:0] sdram_dq_oe_n,   // one per pin, active low
    input  logic [15:0] sdram_dq_i,

    // Cartridge (cart_loader.vhd), cpu_clk domain, used only while cpu_reset_n is low.  Not used: cart_tab_we = cart_ld_req = 0
    input  logic        cart_tab_we,
    input  logic  [7:0] cart_tab_bank,
    input  logic  [1:0] cart_tab_data,   // {writable, present}
    input  logic        cart_ld_req,     // loader port of x16_sdram.sv: hold request, address and data until cart_ld_ack
    input  logic [22:0] cart_ld_addr,
    input  logic  [7:0] cart_ld_data,
    output logic        cart_ld_ack,

    // System ROM, second port: 256 KB, written while the CPU is in reset
    input  logic        rom_wr_clk,
    input  logic        rom_wr_en,
    input  logic [17:0] rom_wr_addr,
    input  logic  [7:0] rom_wr_data,

    // Requests of the SMC, one cpu_clk cycle each, for x16_reset.vhd
    output logic        smc_reset_req,
    output logic        smc_power_off_req,
    output logic  [7:0] smc_act_led,     // activity LED level, cpu_clk domain

    // Inputs in MiSTer's formats, cpu_clk domain.  0 = nothing connected
    input  logic [10:0] ps2_key,         // {toggle, pressed, extended, PS/2 set 2 code}
    output logic  [4:0] kbd_queue_count, // key codes waiting in the SMC, 0 to 16: it drops new ones when full
    input  logic        nmi_req,         // one cpu_clk cycle: NMI (keyboard.vhd)
    input  logic [24:0] ps2_mouse,       // {toggle, dy, dx, status}
    input  logic  [7:0] ps2_mouse_wheel, // signed
    input  logic [11:0] joy1,            // Start,Select,R,L,Y,X,B,A,Up,Down,Left,Right; active high
    input  logic [11:0] joy2,
    input  logic [64:0] rtc,             // {toggle, ctrl, wday, year, month, date, hour, min, sec}, BCD

    // Settings RAM of the clock chip for nvram.vhd, cpu_clk domain (x16_rtc.sv). Testbenches may leave it open
    input  logic        nv_we,
    input  logic  [6:0] nv_addr,
    input  logic  [7:0] nv_wdata,
    output logic  [7:0] nv_rdata,
    output logic        nv_x16_we,

    // Video, pix_clk domain, one pixel per clock.  Syncs are active LOW
    output logic  [3:0] vga_r,
    output logic  [3:0] vga_g,
    output logic  [3:0] vga_b,
    output logic        vga_hs_n,
    output logic        vga_vs_n,
    output logic        vga_de,

    // SD card, SPI mode 0, pix_clk domain.  No card: sd_miso = 1
    output logic        sd_cs_n,
    output logic        sd_sck,          // 12.5 MHz, or 390.6 kHz while the ROM starts the card
    output logic        sd_mosi,
    input  logic        sd_miso,         // taken at sd_sck's rising edge

    // Audio, pix_clk domain: VERA + YM2151
    output logic signed [15:0] audio_l,
    output logic signed [15:0] audio_r
);

    // ========================================================================
    // CPU
    // ========================================================================
    wire [15:0] cpu_a;
    wire [15:0] cpu_pc;
    wire  [7:0] cpu_di;
    wire  [7:0] cpu_do;
    wire        cpu_rwn;
    wire        cpu_sync;
    wire        cpu_rdy;
    wire        cpu_vpb;         // low during a vector pull
    wire        cpu_bus_valid;   // VDA | VPA

    // IRQ: VERA | VIA 1 | VIA 2 | YM2151.  VERA's and the YM2151's come from pix_clk.
    wire vera_irq_n, via1_irq_n, via2_irq_n, ym_irq_n;
    reg [1:0] vera_irq_sync = 2'b11;
    reg [1:0] ym_irq_sync   = 2'b11;
    always @(posedge cpu_clk or negedge cpu_reset_n)
        if (!cpu_reset_n) begin
            vera_irq_sync <= 2'b11;
            ym_irq_sync   <= 2'b11;
        end else begin
            vera_irq_sync <= {vera_irq_sync[0], vera_irq_n};
            ym_irq_sync   <= {ym_irq_sync[0], ym_irq_n};
        end
    wire cpu_irq_n = vera_irq_sync[1] & via1_irq_n & via2_irq_n & ym_irq_sync[1];

    // (up) SMC NMI request (I2C command $03) -> stretched low pulse on the CPU's
    // edge-sensitive NMI input.
    // Ours: nmi_req does the same without the SMC's queue, so it works when the program hangs.
    wire      smc_nmi_req;
    reg [3:0] smc_nmi_stretch = 4'd0;
    always @(posedge cpu_clk or negedge cpu_reset_n)
        if (!cpu_reset_n)                   smc_nmi_stretch <= 4'd0;
        else if (smc_nmi_req || nmi_req)    smc_nmi_stretch <= 4'd15;
        else if (smc_nmi_stretch != 4'd0)   smc_nmi_stretch <= smc_nmi_stretch - 4'd1;
    wire cpu_nmi_n = (smc_nmi_stretch == 4'd0);

    // (up) BOTH cores are instantiated; the unselected one is held in reset and muxed out.
    // Ours: taken over in reset only, so the menu cannot change the CPU under a running program.
    reg cpu02_sel = 1'b0;
    always @(posedge cpu_clk)
        if (!cpu_reset_n) cpu02_sel <= cpu_65c02;

    // `enable` is a global clock enable: it freezes reads and writes alike.
    wire [15:0] a816, pc816;
    wire  [7:0] do816;
    wire        rwn816, sync816, vpb816, bv816;
    p65c816_wrap u_cpu816 (
        .clk      (cpu_clk),
        .enable   (cpu_rdy),
        .res_n    (cpu_reset_n & ~cpu02_sel),
        .irq_n    (cpu_irq_n),
        .nmi_n    (cpu_nmi_n),
        .rdy      (1'b1),
        .r_w_n    (rwn816),
        .sync     (sync816),
        .addr     (a816),
        .din      (cpu_di),
        .dout     (do816),
        .pc       (pc816),
        .emu_mode (),
        .i_flag   (),
        .vpb      (vpb816),
        .bus_valid(bv816)
    );

    // (up) mj65c02: Rockwell set, no WAI/STP -- wai_shim provides them.
    // do02 depends on cpu_di in the same cycle (ALU, for read-modify-write): `keep` for the constraint in CORE.xdc.
    wire [15:0] a02, pc02;
    (* keep = "true" *) wire [7:0] do02;
    wire  [7:0] di02_wai;
    wire        rwn02, sync02, bv02, rdy02_wai;
    wai_shim u_wai02 (
        .sync   (sync02),
        .din_in (cpu_di),
        .irq_n  (cpu_irq_n),
        .nmi_n  (cpu_nmi_n),
        .rdy_in (cpu_rdy),
        .din_out(di02_wai),
        .rdy_out(rdy02_wai)
    );
    mj65c02_wrap u_cpu02 (
        .clk      (cpu_clk),
        // This core takes its reset only while enabled.  Without the second term a reset during STP, a WAI without interrupt, or the
        // stall of a VERA read would be lost: the bus stays as it is, so the stall holds itself, and the X16 hangs.
        .enable   (rdy02_wai | ~cpu_reset_n),
        .res_n    (cpu_reset_n & cpu02_sel),
        .irq_n    (cpu_irq_n),
        .nmi_n    (cpu_nmi_n),
        .rdy      (1'b1),
        .r_w_n    (rwn02),
        .sync     (sync02),
        .addr     (a02),
        .din      (di02_wai),
        .dout     (do02),
        .pc       (pc02),
        .bus_valid(bv02)
    );

    // Vector pull of the 65C02.  A real one has a VPB pin and the X16's ROM needs it on both CPUs since R44; this core has none.
    // Upstream takes every read of $FFFA-$FFFF from bank 0, which is wrong for data and code of a cartridge there.
    // In the core's microcode (control/microcode_65c02.vhd) only the interrupt sequence writes three times in a row (PC, PC, status),
    // and its next two cycles read the vector; JSR writes twice.  From registers only, so it may reach `ready`.
    reg [1:0] writes02 = 2'd0;           // writes in a row
    reg       pull02_hi = 1'b0;          // second byte of the vector
    always @(posedge cpu_clk)
        if (!cpu_reset_n) begin
            writes02  <= 2'd0;
            pull02_hi <= 1'b0;
        end else if (rdy02_wai) begin
            writes02  <= rwn02 ? 2'd0 : writes02 + 2'd1;
            pull02_hi <= (writes02 == 2'd3);
        end
    wire vpb02 = ~((writes02 == 2'd3) | pull02_hi);

    assign cpu_a         = cpu02_sel ? a02    : a816;
    assign cpu_do        = cpu02_sel ? do02   : do816;
    assign cpu_rwn       = cpu02_sel ? rwn02  : rwn816;
    assign cpu_sync      = cpu02_sel ? sync02 : sync816;
    assign cpu_pc        = cpu02_sel ? pc02   : pc816;
    assign cpu_vpb       = cpu02_sel ? vpb02  : vpb816;
    assign cpu_bus_valid = cpu02_sel ? bv02   : bv816;

    // ========================================================================
    // Address decode
    // ========================================================================
    // (up) All chip selects are qualified with dec_valid: on the '816's internal cycles
    // A_OUT carries in-flight address math -- ghost addresses that must not reach IO with
    // read side effects (VERA data-port auto-increment, VIA flag clears).
    // WRITE cycles are exempt (|~cpu_rwn): WE is only asserted on true write cycles, and
    // dropping a write whose VA flag mis-synthesizes is catastrophic (the '816 STA abs,X
    // writes vanished on silicon -> the check_rom boot crash).
    wire dec_valid = cpu_bus_valid | ~cpu_rwn;
    wire kernal_cs = dec_valid & (cpu_a[15:14] == 2'b11);            // $C000-$FFFF
    wire vera_cs   = dec_valid & (cpu_a[15:5]  == 11'b10011111001);  // $9F20-$9F3F
    wire ym_cs     = dec_valid & (cpu_a[15:4]  == 12'h9F4);          // $9F40-$9F4F
    wire via1_cs   = dec_valid & (cpu_a[15:4]  == 12'h9F0);          // $9F00-$9F0F
    wire via2_cs   = dec_valid & (cpu_a[15:4]  == 12'h9F1);          // $9F10-$9F1F
    wire hi_ram_cs = dec_valid & (cpu_a[15:13] == 3'b101);           // $A000-$BFFF
    wire lowram_cs = dec_valid & ~(cpu_a[15:14] == 2'b11)
                   & ~(cpu_a[15:8] == 8'h9F) & ~(cpu_a[15:13] == 3'b101); // $0000-$9EFF

    // ========================================================================
    // Bank registers: $0000 = RAM bank, $0001 = ROM bank
    // ========================================================================
    // Reads of $0000/$0001 come from low RAM, which sees the same writes.
    //
    // (up) VPB (X16 R44+ platform requirement): an interrupt vector pull SETS the hardware
    // ROM bank latch to 0; the lowram shadow at $0001 keeps the old value for the handler
    // to save.  Without this, the c816 KERNAL RAM stub ($038B: JMP $F80A = a bank-0 ROM
    // address) executes from whatever ROM bank is live at IRQ time.
    reg [7:0] rom_bank_r = 8'h0;
    reg [7:0] ram_bank_r = 8'h0;
    always @(posedge cpu_clk or negedge cpu_reset_n) begin
        if (!cpu_reset_n) begin
            rom_bank_r <= 8'h0;
            ram_bank_r <= 8'h0;
        end else if (!cpu_vpb) begin
            rom_bank_r <= 8'h00;
        end else if (lowram_cs && ~cpu_rwn) begin
            if (cpu_a == 16'h0001) rom_bank_r <= cpu_do;
            if (cpu_a == 16'h0000) ram_bank_r <= cpu_do;
        end
    end

    // (up) VECTOR forcing to ROM bank 0 is by the VPB pin ONLY -- NOT by address.  An
    // address-based match on $FFE4-$FFEF (the native vector range) also catches PROGRAM
    // FETCHES there: that range doubles as the KERNAL API jump table (GETIN $FFE4 / CLALL
    // $FFE7 / UDTIM $FFEA / SCREEN $FFED).
    // It is required: in ROM R49 most other banks hold $AAAA at the vector addresses.
    wire [7:0] effective_rom_bank = cpu_vpb ? rom_bank_r : 8'h00;
    wire       rom_open_sel       = |effective_rom_bank[7:4];       // banks 16-255: $FF if no cartridge has them

    // ========================================================================
    // Memories
    // ========================================================================
    wire [7:0] rom_data;
    rom_banks u_rom (
        .clk     (cpu_clk),
        .bank    (effective_rom_bank[3:0]),
        .addr    (cpu_a[13:0]),
        .rd_data (rom_data),
        .wr_clk  (rom_wr_clk),
        .wr_en   (rom_wr_en),
        .wr_addr (rom_wr_addr),
        .wr_data (rom_wr_data)
    );

    wire [7:0] lowram_data;
    lowram_bram u_lowram (
        .clk     (cpu_clk),
        .addr    (cpu_a),
        .cs      (lowram_cs),
        .we      (lowram_cs & ~cpu_rwn),
        .wr_data (cpu_do),
        .rd_data (lowram_data)
    );

    wire       bankram_sel = (ram_bank_r[7:6] == 2'b00);            // banks 0-63: block RAM
    wire [7:0] bankram_data;
    wire       bankram_rdy;
    x16_bank_ram u_bankram (
        .clk     (cpu_clk),
        .cs      (hi_ram_cs & bankram_sel),
        .we      (~cpu_rwn),
        .bank    (ram_bank_r[5:0]),
        .addr    (cpu_a[12:0]),
        .wr_data (cpu_do),
        .rd_data (bankram_data),
        .ready   (bankram_rdy)
    );

    // Banks 64-255.  The size changes only in reset: the KERNAL counts the banks once, after it.
    reg ram_2mb_r = 1'b0;
    always @(posedge cpu_clk)
        if (!cpu_reset_n) ram_2mb_r <= ram_2mb;

    // Cartridge: which of the ROM banks are there, {writable, present}.  LUT RAM, all 0 after configuration.  Only the loader writes
    // it (never anything but 0 below entry 32), and only in reset, so to the running X16 it is constant.
    // An empty table is "no cartridge", whatever the SDRAM holds.
    (* ram_style = "distributed" *) reg [1:0] cart_table [0:255];
    integer cart_i;
    initial for (cart_i = 0; cart_i < 256; cart_i = cart_i + 1) cart_table[cart_i] = 2'b00;
    always @(posedge cpu_clk)
        if (cart_tab_we && !cpu_reset_n) cart_table[cart_tab_bank] <= cart_tab_data;
    wire [1:0] cart_entry = cart_table[rom_bank_r];

    // Selected by the bank register, not by the effective bank, as upstream: the vector pull must not reach `ready`.  A pull from a
    // cartridge bank then costs one stall, and the data mux takes the byte from bank 0.
    // A write to a ROM bank selects nothing, so it costs no cycle and does no harm.
    wire       cart_cs  = kernal_cs & cart_entry[0] & (cpu_rwn | cart_entry[1]);
    wire       cart_sel = cart_entry[0] & cpu_vpb;                  // for the data mux

    // From registers only, like bankram_sel: no address bit may reach `ready` (header of x16_sdram.sv)
    wire       sdram_sel = ram_2mb_r & ~bankram_sel;
    wire [7:0] sdram_data;
    wire       sdram_rdy;
    x16_sdram #(.USE_ODDR(SDRAM_ODDR)) u_sdram (
        .clk        (cpu_clk),
        .mem_clk    (mem_clk),
        .rst        (sdram_rst),
        .init_done  (sdram_init_done),
        .cs         ((hi_ram_cs & sdram_sel) | cart_cs),
        .we         (~cpu_rwn),
        // RAM: bank x 8 KB from 0 on; the first 512 KB stay unused.  Cartridge: 4 MB + bank x 16 KB
        .addr       (kernal_cs ? {1'b1, rom_bank_r, cpu_a[13:0]} : {2'b00, ram_bank_r, cpu_a[12:0]}),
        .wr_data    (cpu_do),
        .rd_data    (sdram_data),
        .ready      (sdram_rdy),
        .ld_req     (cart_ld_req),
        .ld_addr    (cart_ld_addr),
        .ld_data    (cart_ld_data),
        .ld_ack     (cart_ld_ack),
        .sd_clk     (sdram_clk),
        .sd_cke     (sdram_cke),
        .sd_cs_n    (sdram_cs_n),
        .sd_ras_n   (sdram_ras_n),
        .sd_cas_n   (sdram_cas_n),
        .sd_we_n    (sdram_we_n),
        .sd_ba      (sdram_ba),
        .sd_a       (sdram_a),
        .sd_dqm     (sdram_dqm),
        .sd_dq_o    (sdram_dq_o),
        .sd_dq_oe_n (sdram_dq_oe_n),
        .sd_dq_i    (sdram_dq_i)
    );

    // ========================================================================
    // VERA  --  CPU bus pipeline + register-bank glue
    // ========================================================================
    // Mirrors the 4-cycle write / 2-cycle read-stall pipeline in C5G_x16.sv
    // (lines 385-446).  The pipeline absorbs the cpu_clk vs pix_clk skew so
    // VERA sees stable address/data/strobe for the full transaction.

    // NOTE: vera_access must NOT be gated by cpu_rdy (gating kills vera_access
    // during the read stall), and the write/read strobes must use the LATCHED
    // q-flags, not the live cpu_rwn -- a 6502 write is 1 cycle, so cpu_rwn is
    // already back high during the delayed q1/q2 window.  Restored verbatim
    // from C5G_x16.sv lines 381-446 (the earlier MiSTer simplification here was
    // the bug that left VERA never seeing a write strobe -> no video).
    wire        vera_access      = vera_cs;
    wire        vera_write       = vera_access & ~cpu_rwn;
    wire        vera_read        = vera_access &  cpu_rwn;

    // (only the q1/q2 stages of access/read are consumed -- the q3 stage is
    //  needed just for the WRITE strobe stretch and the data-hold cpu_do_q3)
    reg         vera_access_q1, vera_access_q2;
    reg         vera_write_q1,  vera_write_q2,  vera_write_q3;
    reg         vera_read_q1,   vera_read_q2;
    reg  [7:0]  cpu_do_q1,      cpu_do_q2,      cpu_do_q3;
    reg  [4:0]  cpu_a5_q1;

    always @(posedge cpu_clk or negedge cpu_reset_n) begin
        if (!cpu_reset_n) begin
            vera_access_q1 <= 1'b0; vera_access_q2 <= 1'b0;
            vera_write_q1  <= 1'b0; vera_write_q2  <= 1'b0; vera_write_q3  <= 1'b0;
            vera_read_q1   <= 1'b0; vera_read_q2   <= 1'b0;
            cpu_do_q1      <= 8'h00; cpu_do_q2     <= 8'h00; cpu_do_q3     <= 8'h00;
            cpu_a5_q1      <= 5'h00;
        end else begin
            vera_access_q1 <= vera_access;
            vera_access_q2 <= vera_access_q1;
            vera_write_q1  <= vera_write;
            vera_write_q2  <= vera_write_q1;
            vera_write_q3  <= vera_write_q2;
            vera_read_q1   <= vera_read;
            vera_read_q2   <= vera_read_q1;
            if (vera_access) cpu_a5_q1 <= cpu_a[4:0];
            if (vera_write)  cpu_do_q1 <= cpu_do;
            cpu_do_q2      <= cpu_do_q1;
            cpu_do_q3      <= cpu_do_q2;
        end
    end

    wire vera_access_bw = vera_access_q1 | vera_access_q2;
    wire vera_write_bw  = vera_write_q1  | vera_write_q2;
    wire vera_read_bw   = vera_read_q1   | vera_read_q2;

    // Read stall -- pause CPU until VERA returns data
    reg [1:0] vera_read_stall = 2'h0;
    always @(posedge cpu_clk or negedge cpu_reset_n) begin
        if (!cpu_reset_n)         vera_read_stall <= 2'h0;
        else if (vera_read) begin
            if (vera_read_stall != 2'd3) vera_read_stall <= vera_read_stall + 2'd1;
        end else                  vera_read_stall <= 2'h0;
    end
    // Each memory's ready idles at 1 when unselected, so a plain AND combines the stalls.
    assign cpu_rdy = (~vera_read | (vera_read_stall >= 2'd2)) & bankram_rdy & sdram_rdy;

    wire [4:0] vera_a_out = vera_access ? cpu_a[4:0] : cpu_a5_q1;
    wire [7:0] vera_d_out = vera_write    ? cpu_do    :
                            vera_write_q1 ? cpu_do_q1 :
                            vera_write_q2 ? cpu_do_q2 :
                                            cpu_do_q3;

    // Upstream has a tristate bus here; ours is split (header of x16_vera_top.v)
    wire [7:0] vera_rd_data;

    // ----- VERA -----
    wire       vera_audio_lrck, vera_audio_bck, vera_audio_data;

    x16_vera_top u_vera (
        .clk25           (pix_clk),
        .x16_reset_n     (pix_reset_n),

        .extbus_cs_n     (~vera_access_bw),
        .extbus_rd_n     (~vera_read_bw),
        .extbus_wr_n     (~vera_write_bw),
        .extbus_a        (vera_a_out),
        .extbus_d_i      (vera_d_out),
        .extbus_d_o      (vera_rd_data),
        .extbus_irq_n    (vera_irq_n),

        .vga_r           (vga_r),
        .vga_g           (vga_g),
        .vga_b           (vga_b),
        .vga_hsync       (vga_hs_n),
        .vga_vsync       (vga_vs_n),
        .vga_de          (vga_de),
        .vga_opaque      (),

        .spi_sck         (sd_sck),
        .spi_mosi        (sd_mosi),
        .spi_miso        (sd_miso),
        .spi_ssel_n_sd   (sd_cs_n),

        .audio_lrck      (vera_audio_lrck),
        .audio_bck       (vera_audio_bck),
        .audio_data      (vera_audio_data),

        .dbg_wrdata_r    (),
        .dbg_wraddr_r    (),
        .dbg_do_write    (),
        .dbg_video_mode  (),
        .dbg_dcsel       (),
        .spi_busy_out    (),
        .spi_autotx_out  (),

        .composite_luma  (),
        .composite_chroma()
    );

    // ========================================================================
    // IKAOPM (YM2151)
    //
    // CLOCKING (audio-bug fix 2026-07-06): the X16's YM2151 runs phiM at
    // 3.579545 MHz.  The old wiring ran EMUCLK=12.5 MHz with the clock
    // enable permanently asserted = a 3.5x-overclocked OPM (2 octaves
    // sharp, wrong timers) whose 8 MHz-domain bus strobes were sampled
    // unsynchronized (metastable register writes -> randomly silent
    // channels).  Now: EMUCLK = pix_clk (25 MHz) with a /7 phiM clock
    // enable = 3.5714 MHz (-0.23% = ~4 cents flat, inaudible), and the CPU
    // bus is handshaked across properly:
    //   * writes: captured once per bus-write edge in the cpu domain
    //     (works for both the r65c02's 1-cycle writes and the '816's held
    //     writes), toggle-synced into pix_clk, presented to IKAOPM for a
    //     full 2+ phiM periods;
    //   * reads: IKAOPM idles in "status read" (CS+RD held) so o_D is
    //     continuously captured; the CPU reads a synced copy with the
    //     write-pending flag OR'd into BUSY (bit 7), so a busy-poll issued
    //     right after a write can never sneak past the handshake latency.
    // Bonus: o_EMU_L/R now live in pix_clk = the mixer's domain (the old
    // cross-domain sample tearing is gone).
    // ========================================================================
    wire        ym_wr     = ym_cs & ~cpu_rwn;
    wire [15:0] ym_emu_r, ym_emu_l;
    wire [7:0]  ym_od;

    // phiM clock enable: 25 MHz / 7 = 3.5714 MHz (active-low, 1-of-7)
    reg [2:0] ym_div = 3'd0;
    always @(posedge pix_clk) ym_div <= (ym_div == 3'd6) ? 3'd0 : ym_div + 3'd1;
    wire ym_pcen_n = (ym_div != 3'd0);

    // ---- cpu-domain write capture (one capture per bus-write edge) ----
    reg        ym_req_t = 1'b0;
    reg        ym_wr_d  = 1'b0;
    reg        ym_wa0   = 1'b0;
    reg  [7:0] ym_wdat  = 8'h00;
    always @(posedge cpu_clk) begin
        ym_wr_d <= ym_wr;
        if (ym_wr & ~ym_wr_d) begin
            ym_wa0   <= cpu_a[0];
            ym_wdat  <= cpu_do;
            ym_req_t <= ~ym_req_t;
        end
    end

    // ---- pix-domain bus FSM: status-read idle, timed write bursts ----
    reg  [2:0] ym_req_s = 3'b000;
    always @(posedge pix_clk) ym_req_s <= {ym_req_s[1:0], ym_req_t};
    wire ym_req_edge = ym_req_s[2] ^ ym_req_s[1];

    reg        ym_ack_t  = 1'b0;
    reg        ym_bus_wr = 1'b0;
    reg  [4:0] ym_hold   = 5'd0;
    reg        ym_a0_r   = 1'b0;
    reg  [7:0] ym_d_r    = 8'h00;
    reg  [7:0] ym_status = 8'h00;
    // post-write: for DATA writes (A0=1), hold the pending/busy shadow until
    // the OPM's own BUSY flag is seen completing (rise then fall) -- IKAOPM
    // silently drops a data write issued while the previous one is still
    // unconsumed (like the real chip), and the raw delivery-ack window left
    // a gap where a fast busy-poll could sneak the next write in too early.
    reg  [1:0] ym_post   = 2'd0;
    reg  [8:0] ym_tmo    = 9'd0;
    always @(posedge pix_clk) begin
        case (ym_post)
        2'd0: begin
            ym_status <= ym_od;              // idle = continuous status capture
            if (ym_req_edge) begin
                ym_a0_r   <= ym_wa0;         // stable: written 2+ cpu cycles ago
                ym_d_r    <= ym_wdat;
                ym_bus_wr <= 1'b1;
                ym_hold   <= 5'd15;          // 16 pix cycles = 640 ns > 2 phiM
                ym_post   <= 2'd1;
            end
        end
        2'd1: begin
            if (ym_hold != 5'd0) ym_hold <= ym_hold - 5'd1;
            else begin
                ym_bus_wr <= 1'b0;
                if (ym_a0_r) begin           // data write: track OPM busy
                    ym_post <= 2'd2;
                    ym_tmo  <= 9'd200;       // ~8 us guard for the rise
                end else begin               // address write: done
                    ym_ack_t <= ~ym_ack_t;
                    ym_post  <= 2'd0;
                end
            end
        end
        2'd2: begin                          // wait busy rise (or timeout)
            ym_tmo <= ym_tmo - 9'd1;
            if (ym_od[7]) begin
                ym_post <= 2'd3;
                ym_tmo  <= 9'd500;           // ~20 us >= real busy duration
            end
            else if (ym_tmo == 9'd0) begin
                ym_ack_t <= ~ym_ack_t;       // consumed faster than visible
                ym_post  <= 2'd0;
            end
        end
        2'd3: begin                          // wait busy fall (bounded: the
            ym_tmo <= ym_tmo - 9'd1;         // TEST reg can repurpose o_D)
            if (!ym_od[7] || ym_tmo == 9'd0) begin
                ym_ack_t <= ~ym_ack_t;
                ym_post  <= 2'd0;
            end
        end
        endcase
    end

    // ---- cpu-domain read data: synced status + pending-write busy ----
    reg [1:0] ym_ack_s = 2'b00;
    reg [7:0] ym_status_s = 8'h00, ym_status_c = 8'h00;
    always @(posedge cpu_clk) begin
        ym_ack_s    <= {ym_ack_s[0], ym_ack_t};
        ym_status_s <= ym_status;         // 2-stage sample of quasi-static byte
        ym_status_c <= ym_status_s;
    end
    wire ym_pending = ym_req_t ^ ym_ack_s[1];
    wire [7:0] ym_rd_data = {ym_status_c[7] | ym_pending, ym_status_c[6:0]};

    IKAOPM #(
        .FULLY_SYNCHRONOUS  (1),
        .FAST_RESET         (1),
        .USE_BRAM           (0)
    ) u_ym2151 (
        .i_EMUCLK           (pix_clk),
        .i_phiM_PCEN_n      (ym_pcen_n),
        .i_IC_n             (pix_reset_n),
        .i_CS_n             (1'b0),               // always selected (see FSM)
        .i_RD_n             (ym_bus_wr),          // idle: continuous status read
        .i_WR_n             (~ym_bus_wr),
        .i_A0               (ym_bus_wr ? ym_a0_r : 1'b0),
        .i_D                (ym_d_r),
        .o_D                (ym_od),
        .o_D_OE             (),
        .o_CT1              (),
        .o_CT2              (),
        .o_IRQ_n            (ym_irq_n),
        .o_SH1              (),
        .o_SH2              (),
        .o_SO               (),
        .o_EMU_R            (ym_emu_r),
        .o_EMU_L            (ym_emu_l),
        .o_EMU_R_SAMPLE     (),
        .o_EMU_L_SAMPLE     ()
    );

    // ========================================================================
    // VIA #1 (NES gamepad + internal I2C bit-bang to SMC)
    // ========================================================================
    wire [7:0] via1_data;
    wire [7:0] via1_pa_in, via1_pa_out, via1_pa_oe;
    wire [7:0] via1_pb_in, via1_pb_out, via1_pb_oe;

    // Internal I2C bus -- VIA1 PA[1] = SCL, PA[0] = SDA.  Open-drain combined
    // with the SMC's and the RTC's sda_drive_low.
    wire smc_sda_drv_low, rtc_sda_drv_low;
    wire via_sda_drv_low = via1_pa_oe[0] & ~via1_pa_out[0];
    wire via_scl_drv_low = via1_pa_oe[1] & ~via1_pa_out[1];
    wire bus_sda         = ~(via_sda_drv_low | smc_sda_drv_low
                             | rtc_sda_drv_low);
    wire bus_scl         = ~via_scl_drv_low;

    // MCP7940N RTC + NVRAM, second I2C slave (addr $6F), wall clock from outside. An X16 reset leaves the time alone.
    // Its settings RAM is not saved: it starts empty at every power-on, and the KERNAL uses defaults.
    x16_rtc u_rtc (
        .clk           (cpu_clk),
        .reset_n       (cpu_reset_n),
        .sda_bus       (bus_sda),
        .scl_bus       (bus_scl),
        .sda_drive_low (rtc_sda_drv_low),
        .m2m_rtc       (rtc),

        .nv_we         (nv_we),
        .nv_addr       (nv_addr),
        .nv_wdata      (nv_wdata),
        .nv_rdata      (nv_rdata),
        .nv_x16_we     (nv_x16_we)
    );

    // SNES controllers (r49 joystick.s pinout): PA2 = LATCH, PA3 = CLK
    // (outputs, both pads), PA7 = pad #1 DATA, PA6 = pad #2 DATA, PA5/PA4 =
    // pads #3/#4 (not populated -> read 1 = "absent", like open lines).
    wire snes_latch = via1_pa_out[2] | ~via1_pa_oe[2];   // pulled up when undriven
    wire snes_clk   = via1_pa_out[3] | ~via1_pa_oe[3];
    wire snes_data1, snes_data2;

    snes_pad u_pad1 (
        .clk(cpu_clk), .reset_n(cpu_reset_n),
        .joy(joy1), .latch(snes_latch), .jclk(snes_clk), .data(snes_data1)
    );
    snes_pad u_pad2 (
        .clk(cpu_clk), .reset_n(cpu_reset_n),
        .joy(joy2), .latch(snes_latch), .jclk(snes_clk), .data(snes_data2)
    );

    assign via1_pa_in[0]   = bus_sda;
    assign via1_pa_in[1]   = bus_scl;
    assign via1_pa_in[3:2] = via1_pa_out[3:2] | ~via1_pa_oe[3:2];
    assign via1_pa_in[4]   = 1'b1;          // pad #4 absent
    assign via1_pa_in[5]   = 1'b1;          // pad #3 absent
    assign via1_pa_in[6]   = snes_data2;    // pad #2
    assign via1_pa_in[7]   = snes_data1;    // pad #1
    assign via1_pb_in[7:6] = 2'b11;
    assign via1_pb_in[5:0] = via1_pb_out[5:0] | ~via1_pb_oe[5:0];

    via65c22 u_via1 (
        .clk     (cpu_clk),
        .reset_n (cpu_reset_n),
        .cs      (via1_cs),
        .rwn     (cpu_rwn),
        .enable  (cpu_rdy),
        .addr    (cpu_a[3:0]),
        .di      (cpu_do),
        .do_o    (via1_data),
        .pa_in   (via1_pa_in),
        .pa_out  (via1_pa_out),
        .pa_oe   (via1_pa_oe),
        .pb_in   (via1_pb_in),
        .pb_out  (via1_pb_out),
        .pb_oe   (via1_pb_oe),
        .ca1_in  (1'b0),
        .ca2_in  (1'b0),
        .cb1_in  (1'b0),
        .cb2_in  (1'b0),
        .irq_n   (via1_irq_n)
    );

    // ========================================================================
    // VIA #2 (user port)
    //
    // User-port pins float, pulled up like on the stock machine.
    // ========================================================================
    wire [7:0] via2_data;
    wire [7:0] via2_pa_in, via2_pa_out, via2_pa_oe;
    wire [7:0] via2_pb_in, via2_pb_out, via2_pb_oe;

    assign via2_pa_in = via2_pa_out | ~via2_pa_oe;
    assign via2_pb_in = via2_pb_out | ~via2_pb_oe;

    via65c22 u_via2 (
        .clk     (cpu_clk),
        .reset_n (cpu_reset_n),
        .cs      (via2_cs),
        .rwn     (cpu_rwn),
        .enable  (cpu_rdy),
        .addr    (cpu_a[3:0]),
        .di      (cpu_do),
        .do_o    (via2_data),
        .pa_in   (via2_pa_in),
        .pa_out  (via2_pa_out),
        .pa_oe   (via2_pa_oe),
        .pb_in   (via2_pb_in),
        .pb_out  (via2_pb_out),
        .pb_oe   (via2_pb_oe),
        .ca1_in  (1'b1),
        .ca2_in  (1'b0),
        .cb1_in  (1'b0),
        .cb2_in  (1'b0),
        .irq_n   (via2_irq_n)
    );

    // ========================================================================
    // PS/2 keyboard bridge:  ps2_key -> smc_x16 byte stream
    // ========================================================================
    wire [7:0] smc_uart_byte;
    wire       smc_uart_byte_valid;

    ps2_to_smc_bridge u_ps2_bridge (
        .clk             (cpu_clk),
        .reset_n         (cpu_reset_n),
        .ps2_key         (ps2_key),
        .ps2_mouse       (ps2_mouse),
        .ps2_mouse_wheel (ps2_mouse_wheel),
        .uart_byte       (smc_uart_byte),
        .uart_byte_valid (smc_uart_byte_valid)
    );

    // ========================================================================
    // SMC (I2C slave at $42 -- keyboard / mouse / system control)
    // ========================================================================
    smc_x16 u_smc (
        .clk             (cpu_clk),
        .reset_n         (cpu_reset_n),
        .sda_bus         (bus_sda),
        .scl_bus         (bus_scl),
        .sda_drive_low   (smc_sda_drv_low),
        .uart_byte       (smc_uart_byte),
        .uart_byte_valid (smc_uart_byte_valid),
        .power_off_req   (smc_power_off_req),   // treated as reset (no PSU here)
        .reset_req       (smc_reset_req),
        .nmi_req         (smc_nmi_req),
        .act_led_r       (smc_act_led),
        .dbg_kbd_count   (kbd_queue_count),
        .dbg_saw_start   (),
        .dbg_saw_addr_match(),
        .dbg_saw_byte    (),
        .dbg_saw_repeat  (),
        .dbg_saw_stop    (),
        .dbg_saw_tx      (),
        .dbg_last_cmd    (),
        .dbg_last_addr_byte (),
        .dbg_kbd_pop     (),
        .dbg_tx_byte     ()
    );

    // ========================================================================
    // Audio output  --  VERA (PSG+PCM) + YM2151 mixed
    //
    // VERA serializes its audio as I2S on (lrck, bck, data); the i2s_rx
    // module recovers 16-bit L/R samples in pix_clk.
    wire signed [15:0] vera_al, vera_ar;
    i2s_rx u_i2s_rx (
        .clk   (pix_clk),
        .lrck  (vera_audio_lrck),
        .bck   (vera_audio_bck),
        .data  (vera_audio_data),
        .left  (vera_al),
        .right (vera_ar)
    );

    // Saturating 16-bit mix of YM2151 and VERA, both in pix_clk.
    function automatic [15:0] sat16(input signed [17:0] s);
        sat16 = (s >  18'sd32767) ? 16'h7FFF :
                (s < -18'sd32768) ? 16'h8000 : s[15:0];
    endfunction

    // jyv 2026-07-07 (tester report "PSG a bit too low"): VERA's full scale
    // through the top-16 I2S tap is +/-16K (the 17-bit PSG+PCM mix sits in
    // bits [23:7], so the tap sees mix>>1) while the YM runs a full +/-32K
    // -- ALL VERA audio was 6 dB under the YM and the emulator.  Scale VERA
    // x2 in the mix: full-scale VERA == full-scale YM, like the real
    // board's analog mixer.
    always @(posedge pix_clk) begin
        audio_l <= sat16($signed({{2{ym_emu_l[15]}}, ym_emu_l})
                         + ($signed({{2{vera_al[15]}}, vera_al}) <<< 1));
        audio_r <= sat16($signed({{2{ym_emu_r[15]}}, ym_emu_r})
                         + ($signed({{2{vera_ar[15]}}, vera_ar}) <<< 1));
    end

    // ========================================================================
    // CPU data-in mux
    // ========================================================================
    // (up) Open-bus emulation: unmapped reads return the last byte seen on the CPU data
    // bus, like real hardware's floating bus.  Returning $00 made expansion-detection code
    // false-positive on "device present at $00".
    // The ROM's self-test also needs it: it writes its codes to $9FFF only if that address
    // reads $9F, the high byte of the address just fetched.
    reg [7:0] open_bus_r = 8'h00;
    always @(posedge cpu_clk)
        if (cpu_rdy) open_bus_r <= cpu_rwn ? cpu_di : cpu_do;

    assign cpu_di = kernal_cs                 ? (cart_sel     ? sdram_data :
                                                 rom_open_sel ? 8'hFF      : rom_data) :
                    (hi_ram_cs & bankram_sel) ? bankram_data :
                    (hi_ram_cs & sdram_sel)   ? sdram_data :
                    vera_cs                   ? vera_rd_data :
                    ym_cs                     ? ym_rd_data   :
                    via1_cs                   ? via1_data    :
                    via2_cs                   ? via2_data    :
                    lowram_cs                 ? lowram_data  :
                                                open_bus_r;   // $9F50-$9FFF; RAM banks 64-255 with 512 KB

endmodule
