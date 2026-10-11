`timescale 1ns/1ps

// Technology-neutral single-port read-or-write SRAM boundary for summary
// levels. Legal operation performs at most one command per cycle.
//
// Define HIER16_USE_SRAM_MACROS and provide hier16_sram_1rw_macro to bind
// compiled PDK memories. Small WORDS variants may deliberately be implemented
// as standard-cell register files in that adapter.
module hier16_sram_1rw #(
    parameter integer WIDTH  = 16,
    parameter integer WORDS  = 16,
    parameter integer ADDR_W = (WORDS > 1) ? $clog2(WORDS) : 1
) (
    input  logic                 clk,
    input  logic                 rd_en,
    input  logic [ADDR_W-1:0]    rd_addr,
    output logic [WIDTH-1:0]     rd_data,
    input  logic                 wr_en,
    input  logic [ADDR_W-1:0]    wr_addr,
    input  logic [WIDTH-1:0]     wr_data
);

`ifdef HIER16_USE_SRAM_MACROS
    hier16_sram_1rw_macro #(
        .WIDTH  (WIDTH),
        .WORDS  (WORDS),
        .ADDR_W (ADDR_W)
    ) u_macro (
        .clk     (clk),
        .rd_en   (rd_en),
        .rd_addr (rd_addr),
        .rd_data (rd_data),
        .wr_en   (wr_en),
        .wr_addr (wr_addr),
        .wr_data (wr_data)
    );
`else
    logic [WIDTH-1:0] mem [0:WORDS-1];

    always_ff @(posedge clk) begin
        if (wr_en)
            mem[wr_addr] <= wr_data;
        else if (rd_en)
            rd_data <= mem[rd_addr];
    end
`endif

    // synthesis translate_off
    initial begin
        if ((WIDTH < 1) || (WORDS < 1))
            $fatal(1, "hier16_sram_1rw: WIDTH and WORDS must be positive");
    end

    always_ff @(posedge clk) begin
        if (rd_en && wr_en)
            $error("hier16_sram_1rw: simultaneous read/write is outside the macro contract");
    end
    // synthesis translate_on

endmodule
