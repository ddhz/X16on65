// What x16_machine needs around it to have 2 MB in simulation: the 80 MHz clock, the controller's reset, the SDRAM chip
// (sdram_chip.sv) and the delay of pins and board.  Simulation only.  GNU GPL v3 or later.
//
//   sdram_board board (.cpu_clk(cpu_clk), .on(on), .mem_clk(mem_clk), .sdram_rst(sdram_rst), .dq_i(dq_i), <pins from x16_machine>);
//
// on = 0: no clock, controller in reset: costs no simulation time.  Set it before the first cpu_clk edge and leave it.
// The X16 must stay in reset until sdram_init_done, about 210 us with `on`.
// Contents: board.get(n), board.put(n, byte); n = byte address = RAM bank x 8192 + offset.  Random at the start, as in the chip.
`timescale 1ns/1ps
module sdram_board (
    input  wire        cpu_clk,
    input  wire        on,
    output reg         mem_clk,
    output reg         sdram_rst,
    input  wire        sd_clk, sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n,
    input  wire  [1:0] ba, dqm,
    input  wire [12:0] a,
    input  wire [15:0] dq_o, dq_oe_n,
    output reg  [15:0] dq_i
);
    initial begin mem_clk = 0; sdram_rst = 1; dq_i = 0; end

    // Five mem_clk cycles in each half of cpu_clk (62.5 ns): edges at the same moment, no drift
    always @(cpu_clk) if (on) begin
        repeat (4) begin mem_clk = 1; #6.25 mem_clk = 0; #6.25; end
        mem_clk = 1; #6.25 mem_clk = 0;
    end

    reg power = 0;                                              // no clock edge at time 0
    initial begin
        wait (on);
        #1000 @(posedge mem_clk) #1 power = 1;
        #1000 @(negedge cpu_clk) sdram_rst = 0;
    end

    wire [15:0] chip_q;
    wire  [1:0] chip_oe;
    sdram_chip chip (.clk(sd_clk & power), .cke(sd_cke), .cs_n(sd_cs_n), .ras_n(sd_ras_n), .cas_n(sd_cas_n), .we_n(sd_we_n),
                     .ba(ba), .a(a), .dqm(dqm), .dq_i(dq_o), .dq_oe_i(~dq_oe_n[0]), .dq_o(chip_q), .dq_oe_o(chip_oe));

    // Clock out + board + data in.  A byte not driven is wrong: other bits than the model's own wrong data (tb_sdram.sv)
    real delay = 3.0;
    wire [15:0] bus = {chip_oe[1] ? chip_q[15:8] : chip_q[15:8] ^ 8'h55, chip_oe[0] ? chip_q[7:0] : chip_q[7:0] ^ 8'h55};
    always @(bus) dq_i <= #(delay) bus;

    // Via `word`: xsim 2022.2 gives X for a part of an element
    function automatic [7:0] get(input integer n);
        reg [15:0] word;
        begin word = chip.mem[n >> 1]; get = n[0] ? word[15:8] : word[7:0]; end
    endfunction
    task automatic put(input integer n, input [7:0] value);
        reg [15:0] word;
        begin
            word = chip.mem[n >> 1];
            if (n[0]) word[15:8] = value; else word[7:0] = value;
            chip.mem[n >> 1] = word;
        end
    endtask
endmodule
