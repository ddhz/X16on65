//============================================================================
// x16_sdram.sv  -  SDRAM controller: one byte per CPU cycle, low 8 MB of the MEGA65's IS42S16320F (R4 to R6).
//
// Commander X16 for MEGA65.  GNU GPL v3 or later.  Our own; upstream's ext_ram_sdram.sv is not used.
//
// Two halves:
//   clk     (8 MHz)   decides at each edge what the next CPU cycle does: start sequence, CPU access, refresh or loader byte.
//   mem_clk (80 MHz)  carries that one operation out.  Ten mem_clk cycles per clk cycle, edges aligned, same MMCM.
//
// The two clocks need no synchroniser: `op*` changes at clk's edge (mem_clk edge 0) and is used at mem_clk edges 1 to 6;
// `rd_data` changes at mem_clk edge 6 and is used at clk's next edge (10).  `phase` = number of the coming mem_clk edge.
// It is set again in every clk cycle, from a toggle taken at mem_clk's falling edge, so it cannot stay wrong.
//
// Pins change at mem_clk's rising edge, the chip's clock is mem_clk inverted: the chip sees each command half a cycle later.
//   edge      0        1         2          3           5               5.5              6
//   read    request  ACTIVE               READ      PRECHARGE   data into the pin's  rd_data
//   write   request  ACTIVE  data driven  WRITE     PRECHARGE,  register
//                                                   data off
//   refresh          REFRESH
// PRECHARGE is a command of its own: auto precharge would close the row before tRAS is over.
//
// CPU side, as x16_bank_ram.sv: a read holds the CPU for exactly one cycle, a write for none, except (below) before a late refresh.
// A read may be given up (X16 reset), but the next access must then come at least one cycle later, or it gets the old byte.  The
// X16's reset lasts 17 cycles or more; x16_bank_ram.sv has the same rule.
// `ready` depends on registers, `cs` and `we` only, never on address bits (combinational loop: see ext_ram_sdram.sv).
//
// Refresh: every REF_CYCLES one is due and takes the first cycle without a CPU request.  Every read leaves one.  Only a row
// of FORCE_CYCLES writes without a pause can use up the time: then one write waits one cycle.
//
// Loader port (synchronous to clk): hold ld_req, ld_addr, ld_data until ld_ack, which lasts one cycle.  Lowest priority.
//
// rst = "MMCM not locked" and nothing else.  An X16 reset must not come here: refresh would stop.  The X16 must
// stay in reset until init_done; if it does not, accesses wait.
//============================================================================
module x16_sdram #(
    parameter int INIT_CYCLES  = 1600,  // clk cycles before the first command: 200 us, the chip needs 100
    parameter int REF_CYCLES   = 62,    // 7.75 us; the chip needs 8192 refreshes in 64 ms = one per 7.81 us
    parameter int FORCE_CYCLES = 8,     // clk cycles a refresh waits for a free cycle
    parameter bit USE_ODDR     = 1      // 0: chip clock from plain logic, for simulators without Xilinx's library
) (
    input  logic        clk,
    input  logic        mem_clk,
    input  logic        rst,            // active high, released in step with clk
    output logic        init_done,

    // CPU
    input  logic        cs,
    input  logic        we,
    input  logic [22:0] addr,           // byte address
    input  logic  [7:0] wr_data,
    output logic  [7:0] rd_data,
    output logic        ready,

    // Loader
    input  logic        ld_req,
    input  logic [22:0] ld_addr,
    input  logic  [7:0] ld_data,
    output logic        ld_ack,

    // Chip.  The tristate buffers are in the board's top file: pin = sd_dq_oe_n ? Z : sd_dq_o, one enable per pin
    output logic        sd_clk,
    output logic        sd_cke,
    output logic        sd_cs_n,
    output logic        sd_ras_n,
    output logic        sd_cas_n,
    output logic        sd_we_n,
    output logic  [1:0] sd_ba,
    output logic [12:0] sd_a,
    output logic  [1:0] sd_dqm,
    output logic [15:0] sd_dq_o,
    output logic [15:0] sd_dq_oe_n,
    input  logic [15:0] sd_dq_i
);

    // ========================================================================
    // clk: one operation per cycle
    // ========================================================================
    typedef enum logic [2:0] {OP_NONE, OP_READ, OP_WRITE, OP_REFRESH, OP_PRECHARGE_ALL, OP_LOAD_MODE} op_t;

    op_t         op = OP_NONE;
    logic [22:0] op_addr;
    logic  [7:0] op_data;
    logic        toggle = 1'b0;             // flips in every cycle

    // Start sequence: wait, PRECHARGE of all banks, 8 REFRESH (the chip needs 2), LOAD MODE
    localparam int INIT_LAST = INIT_CYCLES + 9;
    logic [$clog2(INIT_LAST + 1)-1:0] init_cnt = '0;
    logic        running = 1'b0;

    logic [$clog2(REF_CYCLES)-1:0]   ref_cnt  = '0;
    logic [$clog2(FORCE_CYCLES)-1:0] wait_cnt = '0;
    logic        ref_due   = 1'b0;
    logic        writes_ok = 1'b0;          // low: no write is taken (start sequence, or a refresh waited too long)
    logic        rd_done   = 1'b0;          // the read asked for in the last cycle is being carried out

    wire take_read  = cs & ~we & ~rd_done & running;
    wire take_write = cs &  we & writes_ok;
    wire take_ref   = running & ref_due & ~take_read & ~take_write;
    wire take_load  = running & ld_req & ~ld_ack & ~ref_due & ~take_read & ~take_write;

    assign ready     = ~cs | (we ? writes_ok : rd_done);
    assign init_done = running;

    always_ff @(posedge clk) toggle <= ~toggle;

    always_ff @(posedge clk) begin
        if (take_read | take_write) begin
            op_addr <= addr;
            op_data <= wr_data;
        end else if (take_load) begin
            op_addr <= ld_addr;
            op_data <= ld_data;
        end
    end

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            op        <= OP_NONE;
            init_cnt  <= '0;
            running   <= 1'b0;
            ref_cnt   <= '0;
            wait_cnt  <= '0;
            ref_due   <= 1'b0;
            writes_ok <= 1'b0;
            rd_done   <= 1'b0;
            ld_ack    <= 1'b0;
        end else begin
            rd_done <= take_read;
            ld_ack  <= take_load;

            if (!running) begin
                init_cnt <= init_cnt + 1'b1;
                if      (init_cnt <  INIT_CYCLES) op <= OP_NONE;
                else if (init_cnt == INIT_CYCLES) op <= OP_PRECHARGE_ALL;
                else if (init_cnt <  INIT_LAST)   op <= OP_REFRESH;
                else begin
                    op        <= OP_LOAD_MODE;
                    running   <= 1'b1;
                    writes_ok <= 1'b1;
                end
            end else begin
                op <= take_read              ? OP_READ    :
                      take_write | take_load ? OP_WRITE   :
                      take_ref               ? OP_REFRESH : OP_NONE;

                // The period runs on while a refresh waits, so waiting does not lower the average
                if (ref_cnt == REF_CYCLES - 1) ref_cnt <= '0;
                else                           ref_cnt <= ref_cnt + 1'b1;

                if (take_ref) begin
                    wait_cnt  <= '0;
                    writes_ok <= 1'b1;
                end else if (ref_due) begin
                    if (wait_cnt == FORCE_CYCLES - 1) writes_ok <= 1'b0;
                    else                              wait_cnt  <= wait_cnt + 1'b1;
                end
                if (ref_cnt == REF_CYCLES - 1) ref_due <= 1'b1;
                else if (take_ref)             ref_due <= 1'b0;
            end
        end
    end

    // ========================================================================
    // mem_clk: the operation, command by command
    // ========================================================================
    logic       toggle_n = 1'b0, toggle_q = 1'b0;
    logic [3:0] phase = 4'd0;

    always_ff @(negedge mem_clk) toggle_n <= toggle;    // edge 0.5: far from clk's edges

    always_ff @(posedge mem_clk) begin
        toggle_q <= toggle_n;
        if (toggle_n != toggle_q) phase <= 4'd2;        // this is edge 1
        else                      phase <= (phase == 4'd9) ? 4'd0 : phase + 4'd1;
    end

    // Address map: row above bank above column, two bytes per word.  Rows 0 to 1023 of 8192.
    wire        lane = op_addr[0];
    wire  [9:0] col  = op_addr[10:1];
    wire  [1:0] bank = op_addr[12:11];
    wire  [9:0] row  = op_addr[22:13];

    localparam logic [3:0] CMD_NONE      = 4'b1111;     // {cs_n, ras_n, cas_n, we_n}
    localparam logic [3:0] CMD_ACTIVE    = 4'b0011;
    localparam logic [3:0] CMD_READ      = 4'b0101;
    localparam logic [3:0] CMD_WRITE     = 4'b0100;
    localparam logic [3:0] CMD_PRECHARGE = 4'b0010;
    localparam logic [3:0] CMD_REFRESH   = 4'b0001;
    localparam logic [3:0] CMD_LOAD_MODE = 4'b0000;
    localparam logic [12:0] ALL_BANKS    = 13'h0400;
    localparam logic [12:0] MODE         = 13'h0020;    // CAS latency 2, burst length 1

    // Registers in the I/O blocks: nothing in here may read them.  One enable per pin, or they do not fit there.
    (* IOB = "TRUE" *) logic  [3:0] cmd_r  = CMD_NONE;
    (* IOB = "TRUE" *) logic  [1:0] ba_r   = '0;
    (* IOB = "TRUE" *) logic [12:0] a_r    = '0;
    (* IOB = "TRUE" *) logic  [1:0] dqm_r  = 2'b11;
    // KEEP: both bytes are the same, and synthesis would merge them; one register cannot sit in two I/O blocks (E5's first build)
    (* IOB = "TRUE", KEEP = "TRUE" *) logic [15:0] dq_r = '0;
    (* IOB = "TRUE", KEEP = "TRUE" *) logic [15:0] oe_n_r = '1;
    (* IOB = "TRUE" *) logic [15:0] dq_in;

    always_ff @(negedge mem_clk) dq_in <= sd_dq_i;      // edge 5.5 is the one that counts

    wire access = (op == OP_READ) | (op == OP_WRITE);

    always_ff @(posedge mem_clk) begin
        cmd_r  <= CMD_NONE;
        dqm_r  <= 2'b11;
        oe_n_r <= '1;
        dq_r   <= {op_data, op_data};   // always: op_data changes at edge 0 only. With a condition Vivado feeds Q back to D, and a
                                        // register in an I/O block has no way back (E5's second build)
        case (phase)
            4'd1: case (op)
                OP_READ, OP_WRITE: begin
                    cmd_r <= CMD_ACTIVE;
                    ba_r  <= bank;
                    a_r   <= {3'b000, row};
                end
                OP_REFRESH:       cmd_r <= CMD_REFRESH;
                OP_PRECHARGE_ALL: begin cmd_r <= CMD_PRECHARGE; a_r <= ALL_BANKS; end
                OP_LOAD_MODE:     begin cmd_r <= CMD_LOAD_MODE; a_r <= MODE; ba_r <= 2'b00; end
                default: ;
            endcase
            4'd2, 4'd4: if (op == OP_WRITE) oe_n_r <= '0;   // data on the pins from one cycle before to one after WRITE
            4'd3: if (access) begin
                a_r <= {3'b000, col};                   // A10 = 0: no auto precharge
                if (op == OP_WRITE) begin
                    cmd_r  <= CMD_WRITE;
                    dqm_r  <= {~lane, lane};
                    oe_n_r <= '0;
                end else begin
                    cmd_r  <= CMD_READ;
                    dqm_r  <= 2'b00;
                end
            end
            4'd5: if (access) begin
                cmd_r <= CMD_PRECHARGE;                 // A10 is still 0: this bank only
            end
            4'd6: if (op == OP_READ) rd_data <= lane ? dq_in[15:8] : dq_in[7:0];
            default: ;
        endcase
    end

    assign sd_cke     = 1'b1;
    assign {sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n} = cmd_r;
    assign sd_ba      = ba_r;
    assign sd_a       = a_r;
    assign sd_dqm     = dqm_r;
    assign sd_dq_o    = dq_r;
    assign sd_dq_oe_n = oe_n_r;

    // Chip clock = mem_clk inverted, through the pin's own register, so that it leaves as late as the other pins
    generate
        if (USE_ODDR) begin : g_oddr
            ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) i_oddr
                (.Q(sd_clk), .C(mem_clk), .CE(1'b1), .D1(1'b0), .D2(1'b1), .R(1'b0), .S(1'b0));
        end else begin : g_plain
            assign sd_clk = ~mem_clk;
        end
    endgenerate

endmodule
