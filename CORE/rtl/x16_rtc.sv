//============================================================================
// x16_rtc.sv  -  MCP7940N RTC + 64-byte SRAM, I2C slave at $6F.
//
// Adapted from x16_mister rtl/rtc_x16.sv@3a22474.  What changed:
//   - an X16 reset no longer clears time, date and "clock running": the real chip has a
//     battery.  Only the I2C engine is reset;
//   - the time comes from M2M's clock (m2m_rtc) instead of hps_io, see below;
//   - leap years: 2 x tens + units of the year (upstream: tens + units, so 2026 had a
//     29 February and 2028 had none);
//   - day of the week: M2M's 0 = Monday to the X16's 1 = Sunday (upstream: 0 = Sunday).
//   - the backer port can read the SRAM, instead of mirroring every write into a second copy.
// The I2C engine is upstream's, unchanged.
//
// Time source: m2m_rtc = {toggle, $40, wday, year, month, date, hour, min, sec}, BCD
// (M2M/vhdl/i2c/rtc_controller.vhd), already in this clock domain.  M2M flips the toggle
// only when it has read the MEGA65's clock chip, that is once after power-on, often while
// the X16 is still in reset.  A long reset gives two flips: back to M2M's reset value,
// 2000-01-01, then the time read again.  Each flip loads the time, so the last one wins,
// also over a time set by the CPU.  Without a flip M2M's value is ignored: its calendar
// is wrong at the end of a month.
// Every bit has its own synchroniser, so the bits of one change can arrive one clock
// apart: a value counts only when two samples in a row agree.
// Between flips a local 1 Hz tick keeps the time (BCD calendar, valid 2000-2099).
// A CPU write (KERNAL clock_set_date_time) changes only this clock, not the MEGA65's.
//
// Register map (pointer auto-increments, wraps $5F -> $00, MCP behavior):
//   $00 RTCSEC   {ST, sec BCD}   ST=1 -> oscillator (our tick) runs
//   $01 RTCMIN   min BCD
//   $02 RTCHOUR  hour BCD (24 h)
//   $03 RTCWKDAY {OSCRUN, 0, VBATEN=1, wkday 1-7}
//   $04 RTCDATE  date BCD
//   $05 RTCMTH   month BCD
//   $06 RTCYEAR  year BCD (00-99 = 2000-2099)
//   $07-$1F      control/trim scratch (stored, no function)
//   $20-$5F      SRAM, battery-backed on real HW; here kept in a file on the
//                tray SD card (CORE/vhdl/nvram.vhd). Zeroed at power-on --
//                except $5F (the KERNAL's settings checksum) = $FF so the
//                all-zero contents can never pass the checksum and the
//                KERNAL falls back to defaults until real settings are saved.
//
// I2C engine: same synchronizer/START/STOP/ACK scheme as smc_i2c_slave.sv,
// plus data storage, read auto-increment, and proper master-NACK handling
// (release SDA so the master's STOP can complete).
//============================================================================
module x16_rtc #(
    parameter logic [6:0] SLAVE_ADDR = 7'h6F,
    parameter integer     CLK_HZ     = 8_000_000   // clk ticks per RTC second
) (
    input  logic        clk,            // cpu_clk (8 MHz)
    input  logic        reset_n,
    input  logic        sda_bus,        // bus state (post-OR of all drivers)
    input  logic        scl_bus,
    output logic        sda_drive_low,  // 1 = we pull SDA low

    input  logic [64:0] m2m_rtc,        // clk domain, but the bits of one change
                                        // may arrive one clock apart

    // NVRAM backer port, CORE/vhdl/nvram.vhd. Everything here is clk domain.
    //   nv_we/addr/wdata : writes into the store (muxed into the single
    //                      write port; the I2C FSM write wins, the backer
    //                      sees nv_x16_we and holds its write)
    //   nv_rdata         : the byte at nv_addr, one clock later
    //   nv_x16_we        : the I2C FSM writes to the store in this cycle
    // nv_addr: 0 to 88 = registers $07 to $5F.
    // TBs that don't care may leave these unconnected (inputs float ->
    // nv_we never true, port inert).
    input  logic        nv_we,
    input  logic  [6:0] nv_addr,
    input  logic  [7:0] nv_wdata,
    output logic  [7:0] nv_rdata,
    output logic        nv_x16_we
);
    // ======================================================================
    // Time registers + 1 Hz tick + load from M2M
    // ======================================================================
    // No reset, only power-on values: 2000-01-01, a Saturday.
    logic [7:0] r_sec  = 8'h00, r_min   = 8'h00, r_hour = 8'h00;   // BCD
    logic [7:0] r_date = 8'h01, r_month = 8'h01, r_year = 8'h00;
    logic [2:0] r_wkday = 3'd7;         // 1-7, 1 = Sunday
    logic       st = 1'b1;              // RTCSEC bit 7 (oscillator enable)

    // A flip stays pending until two samples agree, and until no CPU write is in the way.
    logic [64:0] rtc_q    = 65'd0;
    logic        tgl_seen = 1'b0;       // M2M's toggle at the last load; 0 = its reset value
    always_ff @(posedge clk) rtc_q <= m2m_rtc;
    wire load = (m2m_rtc == rtc_q) && (rtc_q[64] != tgl_seen);

    // BCD helpers
    function automatic logic [7:0] bcd_inc(input logic [7:0] v);
        bcd_inc = (v[3:0] == 4'd9) ? {v[7:4] + 4'd1, 4'd0} : v + 8'd1;
    endfunction
    // year % 4 == 0 (2000-2099: every %4 year is a leap year)
    // 10 % 4 = 2, so only the lowest bit of the tens counts, twice
    wire [1:0] year_mod4 = {r_year[4], 1'b0} + r_year[1:0];
    wire       leap      = year_mod4 == 2'd0;
    // days in current month, BCD
    logic [7:0] dim;
    always_comb begin
        case (r_month)
            8'h04, 8'h06, 8'h09, 8'h11: dim = 8'h30;
            8'h02:                      dim = leap ? 8'h29 : 8'h28;
            default:                    dim = 8'h31;
        endcase
    end

    logic [22:0] div1hz = 23'd0;
    wire         sec_tick = (div1hz == CLK_HZ - 1);

    // I2C write strobes into the time registers (from the engine below)
    logic       twr;            // 1-cycle: write t_wdata to time reg twaddr
    logic [2:0] twaddr;
    logic [7:0] twdata;

    always_ff @(posedge clk) begin
        div1hz <= sec_tick ? 23'd0 : div1hz + 23'd1;

        if (twr) begin
            case (twaddr)
                3'd0: begin
                    r_sec  <= {1'b0, twdata[6:0]};
                    st     <= twdata[7];
                    div1hz <= 23'd0;   // MCP-like: writing SEC restarts
                end                    // the divider chain
                3'd1: r_min   <= twdata;
                3'd2: r_hour  <= twdata & 8'h3F;
                3'd3: r_wkday <= twdata[2:0];
                3'd4: r_date  <= twdata;
                3'd5: r_month <= twdata & 8'h1F;
                default: r_year <= twdata;
            endcase
        end else if (load) begin
            tgl_seen <= rtc_q[64];
            r_sec    <= rtc_q[7:0];
            r_min    <= rtc_q[15:8];
            r_hour   <= rtc_q[23:16];
            r_date   <= rtc_q[31:24];
            r_month  <= rtc_q[39:32];
            r_year   <= rtc_q[47:40];
            r_wkday  <= (rtc_q[50:48] >= 3'd6) ? 3'd1            // Sunday
                                               : rtc_q[50:48] + 3'd2;
            st       <= 1'b1;
            div1hz   <= 23'd0;
        end else if (sec_tick && st) begin
            if (r_sec != 8'h59) r_sec <= bcd_inc(r_sec);
            else begin
                r_sec <= 8'h00;
                if (r_min != 8'h59) r_min <= bcd_inc(r_min);
                else begin
                    r_min <= 8'h00;
                    if (r_hour != 8'h23) r_hour <= bcd_inc(r_hour);
                    else begin
                        r_hour  <= 8'h00;
                        r_wkday <= (r_wkday == 3'd7) ? 3'd1 : r_wkday + 3'd1;
                        if (r_date != dim) r_date <= bcd_inc(r_date);
                        else begin
                            r_date <= 8'h01;
                            if (r_month != 8'h12) r_month <= bcd_inc(r_month);
                            else begin
                                r_month <= 8'h01;
                                r_year  <= (r_year == 8'h99) ? 8'h00
                                                             : bcd_inc(r_year);
                            end
                        end
                    end
                end
            end
        end
    end

    // ======================================================================
    // Control scratch + SRAM backing store ($07-$5F -> mem[0..88])
    //
    // TEXTBOOK sync-write/sync-read RAM in its OWN always block.  The first
    // version wrote mem[] from inside the async-reset FSM block below;
    // Quartus RAM-extracted it anyway (Critical Warning 127005 on the
    // build) -- a pattern where synthesis and RTL sim can legitimately
    // diverge.  The registered read costs one cpu_clk cycle, invisible next
    // to the multi-microsecond I2C bit times (reg_ptr is stable for at
    // least a full SCL period before any byte is served).
    // ======================================================================
    logic [7:0] mem [0:88];
    initial begin
        integer i;
        for (i = 0; i < 89; i = i + 1) mem[i] = 8'h00;
        mem[88] = 8'hFF;   // reg $5F: settings checksum -> force mismatch
    end

    logic [7:0] reg_ptr;
    logic       mem_we;          // driven combinationally by the FSM below
    logic [7:0] mem_wdata;
    logic [7:0] mem_rdata;
    wire  [6:0] mem_addr = reg_ptr[6:0] - 7'd7;

    // plain `always`, not always_ff: mem also has an `initial` preload.
    // Single write port, single clock: the I2C FSM write wins over a
    // same-cycle backer write (the backer watches nv_x16_we and holds it).
    always @(posedge clk) begin
        if (mem_we)      mem[mem_addr] <= mem_wdata;
        else if (nv_we)  mem[nv_addr]  <= nv_wdata;
        mem_rdata <= mem[mem_addr];
        nv_rdata  <= mem[nv_addr];
    end

    assign nv_x16_we = mem_we;

    // read mux for the current register pointer
    logic [7:0] rd_data;
    always_comb begin
        case (reg_ptr)
            8'h00:   rd_data = {st, r_sec[6:0]};
            8'h01:   rd_data = r_min;
            8'h02:   rd_data = r_hour;
            8'h03:   rd_data = {2'b00, st, 1'b0, 1'b1, r_wkday};  // OSCRUN,VBATEN
            8'h04:   rd_data = r_date;
            8'h05:   rd_data = r_month;
            8'h06:   rd_data = r_year;
            default: rd_data = (reg_ptr <= 8'h5F) ? mem_rdata : 8'h00;
        endcase
    end

    wire [7:0] ptr_next = (reg_ptr == 8'h5F) ? 8'h00 : reg_ptr + 8'd1;

    // ======================================================================
    // I2C slave engine (per smc_i2c_slave.sv, + storage and NACK handling)
    // ======================================================================
    logic sda_s1, sda_s2, sda_s3;
    logic scl_s1, scl_s2, scl_s3;
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            sda_s1 <= 1'b1; sda_s2 <= 1'b1; sda_s3 <= 1'b1;
            scl_s1 <= 1'b1; scl_s2 <= 1'b1; scl_s3 <= 1'b1;
        end else begin
            sda_s1 <= sda_bus; sda_s2 <= sda_s1; sda_s3 <= sda_s2;
            scl_s1 <= scl_bus; scl_s2 <= scl_s1; scl_s3 <= scl_s2;
        end
    end
    wire sda      = sda_s2;
    wire scl      = scl_s2;
    wire scl_rise = scl_s2 & ~scl_s3;
    wire scl_fall = ~scl_s2 & scl_s3;
    wire start_cond = (~sda_s2 & sda_s3) & scl;   // SDA falls, SCL high
    wire stop_cond  = (sda_s2 & ~sda_s3) & scl;   // SDA rises, SCL high

    typedef enum logic [3:0] {
        S_IDLE, S_ADDR, S_ADDR_ACK,
        S_REG_RX, S_REG_ACK,
        S_WRDATA, S_WRDATA_ACK,
        S_RDDATA, S_RDDATA_ACK
    } state_t;

    state_t     state;
    logic [7:0] shift, rd_shift;
    logic [3:0] bitcnt;
    logic       rw_bit;

    // plain `always`, not always_ff: `mem` also has an `initial` preload
    // (the $5F=$FF checksum guard), and always_ff forbids a second driver.
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= S_IDLE; shift <= 8'h00; rd_shift <= 8'h00;
            bitcnt <= 4'h0; rw_bit <= 1'b0; reg_ptr <= 8'h00;
            sda_drive_low <= 1'b0;
            twr <= 1'b0; twaddr <= 3'd0; twdata <= 8'h00;
        end else begin
            twr <= 1'b0;                    // 1-cycle strobe

            if (stop_cond) begin
                state <= S_IDLE;
                sda_drive_low <= 1'b0;
            end
            else if (start_cond) begin      // START / repeated START
                state  <= S_ADDR;
                bitcnt <= 4'h0;
                shift  <= 8'h00;
                sda_drive_low <= 1'b0;
            end
            else case (state)
                S_IDLE: ;

                S_ADDR: if (scl_rise) begin
                    shift  <= {shift[6:0], sda};
                    bitcnt <= bitcnt + 4'h1;
                    if (bitcnt == 4'h7) begin
                        if (shift[6:0] == SLAVE_ADDR) begin
                            rw_bit <= sda;
                            state  <= S_ADDR_ACK;
                        end else state <= S_IDLE;
                    end
                end

                S_ADDR_ACK: begin
                    if (scl_fall && !sda_drive_low) sda_drive_low <= 1'b1;
                    else if (scl_fall && sda_drive_low) begin
                        sda_drive_low <= 1'b0;
                        bitcnt <= 4'h0;
                        shift  <= 8'h00;
                        if (rw_bit) begin
                            // first read byte: present it now (this IS the
                            // SCL-low window before its first bit)
                            rd_shift      <= rd_data;
                            reg_ptr       <= ptr_next;
                            sda_drive_low <= ~rd_data[7];
                            bitcnt        <= 4'h1;
                            state         <= S_RDDATA;
                        end else state <= S_REG_RX;
                    end
                end

                S_REG_RX: if (scl_rise) begin
                    shift  <= {shift[6:0], sda};
                    bitcnt <= bitcnt + 4'h1;
                    if (bitcnt == 4'h7) begin
                        reg_ptr <= {shift[6:0], sda};
                        state   <= S_REG_ACK;
                    end
                end

                S_REG_ACK: begin
                    if (scl_fall && !sda_drive_low) sda_drive_low <= 1'b1;
                    else if (scl_fall && sda_drive_low) begin
                        sda_drive_low <= 1'b0;
                        bitcnt <= 4'h0;
                        shift  <= 8'h00;
                        state  <= S_WRDATA;
                    end
                end

                S_WRDATA: if (scl_rise) begin
                    shift  <= {shift[6:0], sda};
                    bitcnt <= bitcnt + 4'h1;
                    if (bitcnt == 4'h7) begin
                        // commit {shift[6:0], sda} to reg_ptr, advance ptr
                        // (mem writes go through the mem_we strobe below --
                        //  the RAM block must stay free of this async-reset
                        //  process for clean inference)
                        if (reg_ptr <= 8'h06) begin
                            twr    <= 1'b1;
                            twaddr <= reg_ptr[2:0];
                            twdata <= {shift[6:0], sda};
                        end
                        reg_ptr <= ptr_next;
                        state   <= S_WRDATA_ACK;
                    end
                end

                S_WRDATA_ACK: begin
                    if (scl_fall && !sda_drive_low) sda_drive_low <= 1'b1;
                    else if (scl_fall && sda_drive_low) begin
                        sda_drive_low <= 1'b0;
                        bitcnt <= 4'h0;
                        state  <= S_WRDATA;
                    end
                end

                // shift out rd_shift, MSB first; bits change on SCL low
                S_RDDATA: if (scl_fall) begin
                    if (bitcnt == 4'h8) begin
                        sda_drive_low <= 1'b0;   // free the master's ACK slot
                        state         <= S_RDDATA_ACK;
                    end else begin
                        sda_drive_low <= ~rd_shift[7 - bitcnt[2:0]];
                        bitcnt        <= bitcnt + 4'h1;
                    end
                end

                S_RDDATA_ACK: begin
                    if (scl_fall) sda_drive_low <= 1'b0;  // release for master
                    if (scl_rise) begin
                        if (sda) state <= S_IDLE;         // master NACK: done
                        else begin                        // ACK: next byte
                            rd_shift <= rd_data;
                            reg_ptr  <= ptr_next;
                            bitcnt   <= 4'h0;
                            state    <= S_RDDATA;
                        end
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    // SRAM write strobe: fires on the same edge the FSM commits a data byte
    // for pointers $07-$5F (time regs $00-$06 go through twr instead).
    // Every operand is a register or a synchronized bus bit, so this is a
    // clean synchronous write-enable for the RAM block above.
    assign mem_we    = (state == S_WRDATA) && scl_rise && (bitcnt == 4'h7)
                     && (reg_ptr > 8'h06) && (reg_ptr <= 8'h5F);
    assign mem_wdata = {shift[6:0], sda};

endmodule
