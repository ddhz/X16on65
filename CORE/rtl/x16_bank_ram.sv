//============================================================================
// x16_bank_ram.sv  -  512 KB of banked RAM ($A000-$BFFF, banks 0-63) in block RAM.
//
// Adapted from x16_mister rtl/ext_ram_bram.sv@3a22474 (branch g_fast).  What changed:
//   - 64 banks instead of 2;
//   - the STALL_TEST branch is gone;
//   - Xilinx `ram_style` instead of Intel `ramstyle`.
//
// Timing, unchanged: a read takes the full clock cycle and holds the CPU for one
// cycle (`ready` low); a write never stalls.  Do not move the read to the falling
// edge as in lowram_bram.sv: upstream did, and it read stale bytes on silicon while
// the simulation was clean (the story is in the header of g_fast).
//
// The parent selects this module (`cs`) for banks 0-63 only.
// No reset: contents survive an X16 reset.  Zero at power-on (FPGA configuration).
//============================================================================
module x16_bank_ram (
    input  logic        clk,
    input  logic        cs,
    input  logic        we,
    input  logic  [5:0] bank,
    input  logic [12:0] addr,        // offset within $A000-$BFFF
    input  logic  [7:0] wr_data,
    output logic  [7:0] rd_data,
    output logic        ready
);

    (* ram_style = "block" *) logic [7:0] mem [0:524287];
    wire [18:0] a = {bank, addr};

    logic [7:0] rd_q;
    logic       rd_done = 1'b0;

    always_ff @(posedge clk) begin
        if (cs & we) mem[a] <= wr_data;
        rd_q <= mem[a];
    end

    always_ff @(posedge clk)
        rd_done <= cs & ~we & ~rd_done;      // data valid the cycle after

    assign rd_data = rd_q;
    assign ready   = ~cs | we | rd_done;

endmodule
