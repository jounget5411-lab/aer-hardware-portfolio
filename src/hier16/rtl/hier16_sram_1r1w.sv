`timescale 1ns/1ps

// Technology-neutral 1-read/1-write SRAM boundary.
//
// The default body is an event-simulation and generic synthesis model. For an
// ASIC implementation, define HIER16_USE_SRAM_MACROS and provide
// hier16_sram_1r1w_macro with this same parameter/port contract. That adapter
// is the only PDK-specific layer and selects compiled SRAM cells by WORDS.
//
// Legal traffic never reads and writes the same address in one cycle. This
// keeps behavior independent of a foundry macro's read-during-write policy.
module hier16_sram_1r1w #(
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
    hier16_sram_1r1w_macro #(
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
        if (rd_en)
            rd_data <= mem[rd_addr];
        if (wr_en)
            mem[wr_addr] <= wr_data;
    end
`endif

    // synthesis translate_off
    initial begin
        if ((WIDTH < 1) || (WORDS < 1))
            $fatal(1, "hier16_sram_1r1w: WIDTH and WORDS must be positive");
    end

    always_ff @(posedge clk) begin
        if (rd_en && wr_en && (rd_addr == wr_addr))
            $error("hier16_sram_1r1w: same-address read/write is outside the macro contract");
    end
    // synthesis translate_on

endmodule
