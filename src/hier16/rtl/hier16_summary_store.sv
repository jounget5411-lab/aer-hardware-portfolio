`timescale 1ns/1ps

// Shared internal-summary scratch store for the radix-16 hierarchy.
//
// Levels 0 .. DEPTH-2 each have their own logical memory.  The builder may
// write one word to every level in the same cycle.  The sender has one elastic
// synchronous read port: an accepted request produces registered data one
// cycle later, and the response is held while valid and not ready.
//
// Memory contents are deliberately not reset.  The sparse builder rewrites
// every nonzero node reachable from the new root before exposing the frame.
// Older words outside that advertised tree can remain stale but are never read.
module hier16_summary_store #(
    parameter integer DEPTH = 3
) (
    input  logic clk,
    input  logic rst_n,

    // Per-level builder writes.  Index is index-within-level, uniformly
    // widened to the maximum hierarchy index width.
    input  logic [DEPTH-2:0]                         summary_wr_valid,
    input  logic [DEPTH-2:0][4*(DEPTH-1)-1:0]       summary_wr_index,
    input  logic [DEPTH-2:0][15:0]                  summary_wr_data,

    // One sender read request/response.  Only one response can be buffered;
    // rd_req_ready deasserts while an older response is stalled.
    input  logic                                      rd_req_valid,
    output logic                                      rd_req_ready,
    input  logic [((DEPTH > 1) ? $clog2(DEPTH) : 1)-1:0]
                                                     rd_req_level,
    input  logic [4*(DEPTH-1)-1:0]                   rd_req_index,

    output logic                                      rd_rsp_valid,
    input  logic                                      rd_rsp_ready,
    output logic [15:0]                              rd_rsp_data
);

    localparam integer LEVEL_W = (DEPTH > 1) ? $clog2(DEPTH) : 1;
    localparam integer INDEX_W = 4 * (DEPTH - 1);

    logic [15:0] level_rd_data [0:DEPTH-2];
    logic [LEVEL_W-1:0] rsp_level_q;
    logic               rsp_index_valid_q;
    logic               rd_rsp_valid_q;

    logic req_fire;
    logic rsp_fire;
    logic req_index_in_range;

    assign rd_req_ready = !rd_rsp_valid_q || rd_rsp_ready;
    assign req_fire     = rd_req_valid && rd_req_ready;

    assign rd_rsp_valid = rd_rsp_valid_q;
    assign rsp_fire     = rd_rsp_valid && rd_rsp_ready;

    // Check the request against the level-specific memory bound.  Invalid
    // requests are still consumed, return zero, and are diagnosed in
    // simulation so that the ready/valid interface cannot deadlock.
    always_comb begin
        req_index_in_range = 1'b0;
        for (integer level = 0; level <= DEPTH-2; level = level + 1) begin
            if ((rd_req_level == LEVEL_W'(level)) &&
                (rd_req_index < (1 << (4*level))))
                req_index_in_range = 1'b1;
        end
    end

    // The selected level's read-data register is the response register.  Gate
    // the mux with valid/range so reset and invalid requests produce a clean
    // zero rather than exposing uninitialized scratch contents.
    always_comb begin
        rd_rsp_data = 16'h0000;
        if (rd_rsp_valid_q && rsp_index_valid_q) begin
            for (integer level = 0; level <= DEPTH-2; level = level + 1) begin
                if (rsp_level_q == LEVEL_W'(level))
                    rd_rsp_data = level_rd_data[level];
            end
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_rsp_valid_q   <= 1'b0;
            rsp_level_q      <= '0;
            rsp_index_valid_q <= 1'b0;
        end
        else begin
            if (req_fire) begin
                rd_rsp_valid_q    <= 1'b1;
                rsp_level_q       <= rd_req_level;
                rsp_index_valid_q <= req_index_in_range;
            end
            else if (rsp_fire) begin
                rd_rsp_valid_q <= 1'b0;
            end
        end
    end

    // A distinct 1RW storage boundary is created for every hierarchy level.
    // In an ASIC build the larger variants bind to compiled SRAM while tiny
    // levels may remain standard-cell register files. Contents are not reset.
    generate
        for (genvar g_level = 0; g_level <= DEPTH-2; g_level = g_level + 1) begin : gen_level_mem
            localparam integer LEVEL_WORDS = 1 << (4*g_level);
            localparam integer LEVEL_ADDR_W =
                (LEVEL_WORDS > 1) ? $clog2(LEVEL_WORDS) : 1;

            hier16_sram_1rw #(
                .WIDTH  (16),
                .WORDS  (LEVEL_WORDS),
                .ADDR_W (LEVEL_ADDR_W)
            ) u_level_mem (
                .clk     (clk),
                .rd_en   (req_fire &&
                          (rd_req_level == LEVEL_W'(g_level)) &&
                          (rd_req_index < LEVEL_WORDS)),
                .rd_addr (rd_req_index[LEVEL_ADDR_W-1:0]),
                .rd_data (level_rd_data[g_level]),
                .wr_en   (summary_wr_valid[g_level] &&
                          (summary_wr_index[g_level] < LEVEL_WORDS)),
                .wr_addr (summary_wr_index[g_level][LEVEL_ADDR_W-1:0]),
                .wr_data (summary_wr_data[g_level])
            );

            // synthesis translate_off
            always_ff @(posedge clk) begin
                if (rst_n) begin
                    if (summary_wr_valid[g_level] &&
                        (summary_wr_index[g_level] >= LEVEL_WORDS))
                        $error("hier16_summary_store: level %0d write index out of range", g_level);

                    if (req_fire &&
                        (rd_req_level == LEVEL_W'(g_level)) &&
                        (rd_req_index >= LEVEL_WORDS))
                        $error("hier16_summary_store: level %0d read index out of range", g_level);

                    if (summary_wr_valid[g_level] && req_fire &&
                        (rd_req_level == LEVEL_W'(g_level)) &&
                        (summary_wr_index[g_level] == rd_req_index))
                        $error("hier16_summary_store: simultaneous read/write collision at level %0d", g_level);
                end
            end
            // synthesis translate_on
        end
    endgenerate

    // synthesis translate_off
    logic        stalled_rsp_q;
    logic [15:0] stalled_data_q;

    initial begin
        if ((DEPTH < 3) || (DEPTH > 5))
            $fatal(1, "hier16_summary_store: DEPTH must be 3, 4, or 5");
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            stalled_rsp_q  <= 1'b0;
            stalled_data_q <= 16'h0000;
        end
        else begin
            if (stalled_rsp_q) begin
                if (!rd_rsp_valid || (rd_rsp_data !== stalled_data_q))
                    $error("hier16_summary_store: response changed while stalled");
            end

            stalled_rsp_q <= rd_rsp_valid && !rd_rsp_ready;
            if (rd_rsp_valid && !rd_rsp_ready)
                stalled_data_q <= rd_rsp_data;

            if (req_fire &&
                ((rd_req_level > LEVEL_W'(DEPTH-2)) ||
                 !req_index_in_range))
                $error("hier16_summary_store: invalid sender read request");
        end
    end
    // synthesis translate_on

endmodule
