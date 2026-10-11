`timescale 1ns/1ps

// Sparse bottom-up radix-16 summary-tree builder.
//
// A frozen leaf frame is striped over 16 spatial banks.  One common row read
// returns 16 leaf words and their nonempty reductions form one bottom summary
// mask.  start_dirty_groups is a coarse directory with one bit per 16 leaf
// rows.  Only marked groups are scanned; rows inside a marked group remain
// continuous and marked groups are visited in ascending order.
//
// Level numbering matches hier16_dfs_encoder:
//   level 0         : root mask
//   level DEPTH-2   : masks whose children are 4x4 leaf words
//   level DEPTH-1   : leaf words (not stored by this module)
//
// Sparse builds write only nonzero summary words.  Every advertised child is
// therefore fresh, while stale unadvertised scratch entries may remain.  The
// tagged accumulators are required because successive returned leaf rows can
// have a gap of one or more clean 16-row groups.
module hier16_tree_builder #(
    parameter integer DEPTH = 3
) (
    input  logic clk,
    input  logic rst_n,

    input  logic start_valid,
    output logic start_ready,
    input  logic start_frame,

    // One bit per 16 leaf rows.  Width is 1 / 16 / 256 for DEPTH 3 / 4 / 5.
    input  logic [(1 << (4*(DEPTH-3)))-1:0] start_dirty_groups,

    output logic busy,
    output logic done,
    output logic root_nonempty,

    // Frozen-leaf scan request.  Rows are ascending, but can jump between
    // dirty groups.  The request remains stable while valid and not ready.
    output logic                         leaf_scan_req_valid,
    input  logic                         leaf_scan_req_ready,
    output logic                         leaf_scan_req_frame,
    output logic [4*(DEPTH-2)-1:0]       leaf_scan_req_row,

    // Responses are returned in request order and echo the accepted row.
    // The builder has no response backpressure and consumes one per cycle.
    input  logic                         leaf_scan_rsp_valid,
    input  logic [4*(DEPTH-2)-1:0]       leaf_scan_rsp_row,
    input  logic [15:0][15:0]            leaf_scan_rsp_data,

    // One independent write port per stored summary level.  Index is the
    // index within that level, widened to the maximum hierarchy index width.
    output logic [DEPTH-2:0]                         summary_wr_valid,
    output logic [DEPTH-2:0][4*(DEPTH-1)-1:0]       summary_wr_index,
    output logic [DEPTH-2:0][15:0]                  summary_wr_data
);

    localparam integer BOTTOM_LEVEL = DEPTH - 2;
    localparam integer ROW_W        = 4 * (DEPTH - 2);
    localparam integer INDEX_W      = 4 * (DEPTH - 1);
    localparam integer ROW_COUNT    = 1 << ROW_W;
    localparam integer COUNT_W      = ROW_W + 1;
    localparam integer GROUP_COUNT  = ROW_COUNT / 16;
    localparam integer GROUP_W      = (GROUP_COUNT > 1) ?
                                      $clog2(GROUP_COUNT) : 1;
    localparam integer DIR_WORDS    = (GROUP_COUNT + 15) / 16;
    localparam integer DIR_BITS     = 16 * DIR_WORDS;
    localparam integer LEVEL_W      = (DEPTH > 1) ? $clog2(DEPTH) : 1;

    logic frame_q;
    logic [GROUP_COUNT-1:0] dirty_groups_q;
    logic [GROUP_COUNT-1:0] groups_after_current_c;
    logic [GROUP_W-1:0]     current_group_q;
    logic [GROUP_W-1:0]     next_group_c;
    logic                   next_group_valid_c;
    logic [3:0]             row_in_group_q;
    logic                   requests_done_q;
    logic                   flush_mode_q;

    logic [COUNT_W-1:0] req_count_q;
    logic [COUNT_W-1:0] rsp_count_q;

    // One tagged, nonzero in-progress word for each level above the bottom
    // summary level.  DEPTH=3 still has one entry: the root accumulator.
    logic [DEPTH-3:0] accum_valid_q;
    logic [DEPTH-3:0] accum_valid_d;
    logic [INDEX_W-1:0] accum_index_q [0:DEPTH-3];
    logic [INDEX_W-1:0] accum_index_d [0:DEPTH-3];
    logic [15:0]        accum_mask_q  [0:DEPTH-3];
    logic [15:0]        accum_mask_d  [0:DEPTH-3];

    logic [15:0] bottom_mask;
    logic        start_fire;
    logic        req_fire;
    logic        rsp_accept;
    logic        final_response;

    // Cascade temporaries.  cascade_index_c is the index of an active child
    // node whose corresponding bit must be inserted into its parent level.
    logic               cascade_valid_c;
    logic [INDEX_W-1:0] cascade_index_c;
    logic [INDEX_W-1:0] desired_index_c;
    logic [15:0]        inserted_bit_c;
    integer             cascade_start_level_c;

    logic               flush_found_c;
    logic [LEVEL_W-1:0] flush_level_c;
    logic               flush_complete_c;

    // Two-level priority encoder.  At DEPTH=5 the 256-bit directory is exactly
    // sixteen 16-bit words, avoiding a sequential 256-cycle clean-group scan.
    function automatic logic [GROUP_W-1:0] first_set_group(
        input logic [GROUP_COUNT-1:0] value
    );
        logic [DIR_BITS-1:0] padded_value;
        logic word_found;
        logic bit_found;
        begin
            padded_value = '0;
            padded_value[GROUP_COUNT-1:0] = value;
            first_set_group = '0;
            word_found = 1'b0;
            bit_found  = 1'b0;

            for (integer word = 0; word < DIR_WORDS; word = word + 1) begin
                if (!word_found && (|padded_value[16*word +: 16])) begin
                    bit_found = 1'b0;
                    for (integer bit_number = 0; bit_number < 16;
                         bit_number = bit_number + 1) begin
                        if (!bit_found &&
                            padded_value[16*word + bit_number]) begin
                            first_set_group =
                                GROUP_W'(16*word + bit_number);
                            bit_found = 1'b1;
                        end
                    end
                    word_found = 1'b1;
                end
            end
        end
    endfunction

    assign start_ready = !busy;
    assign start_fire  = start_valid && start_ready;

    assign leaf_scan_req_valid = busy && !flush_mode_q &&
                                 !requests_done_q;
    assign leaf_scan_req_frame = frame_q;
    assign leaf_scan_req_row   =
        (ROW_W'(current_group_q) << 4) | ROW_W'(row_in_group_q);
    assign req_fire = leaf_scan_req_valid && leaf_scan_req_ready;

    // Responses without an older accepted request are ignored and diagnosed
    // below.  The minimum supported response latency is one cycle.
    assign rsp_accept = busy && !flush_mode_q && leaf_scan_rsp_valid &&
                        (rsp_count_q < req_count_q);
    assign final_response = rsp_accept && requests_done_q &&
                            ((rsp_count_q + COUNT_W'(1)) == req_count_q);

    always_comb begin
        groups_after_current_c = dirty_groups_q;
        groups_after_current_c[current_group_q] = 1'b0;
        next_group_valid_c = |groups_after_current_c;
        next_group_c       = first_set_group(groups_after_current_c);
    end

    // Each returned spatial-bank word is one 4x4 leaf bitmap.  Its nonempty
    // reduction becomes the corresponding child bit in the bottom summary.
    always_comb begin
        bottom_mask = 16'h0000;
        for (integer child = 0; child < 16; child = child + 1)
            bottom_mask[child] = |leaf_scan_rsp_data[child];
    end

    // Response mode inserts one active bottom word.  Flush mode removes the
    // deepest live accumulator, writes it, and propagates its active bit.  A
    // tag change writes the older complete word before starting the new tag.
    // Thus each level needs at most one write in a cycle.
    always_comb begin
        summary_wr_valid = '0;
        summary_wr_index = '0;
        summary_wr_data  = '0;

        accum_valid_d = accum_valid_q;
        for (integer level = 0; level <= DEPTH-3; level = level + 1) begin
            accum_index_d[level] = accum_index_q[level];
            accum_mask_d[level]  = accum_mask_q[level];
        end

        cascade_valid_c       = 1'b0;
        cascade_index_c       = '0;
        desired_index_c       = '0;
        inserted_bit_c        = 16'h0000;
        cascade_start_level_c = 0;

        flush_found_c    = 1'b0;
        flush_level_c    = '0;
        flush_complete_c = 1'b0;

        if (rsp_accept) begin
            if (bottom_mask != 16'h0000) begin
                summary_wr_valid[BOTTOM_LEVEL] = 1'b1;
                summary_wr_index[BOTTOM_LEVEL] =
                    {{(INDEX_W-ROW_W){1'b0}}, leaf_scan_rsp_row};
                summary_wr_data[BOTTOM_LEVEL] = bottom_mask;

                cascade_valid_c       = 1'b1;
                cascade_index_c       =
                    {{(INDEX_W-ROW_W){1'b0}}, leaf_scan_rsp_row};
                cascade_start_level_c = DEPTH - 3;
            end
        end
        else if (flush_mode_q) begin
            // Select the deepest live accumulator.  The descending search and
            // found guard make this deterministic for every supported depth.
            for (integer level = DEPTH-3; level >= 0; level = level - 1) begin
                if (!flush_found_c && accum_valid_q[level]) begin
                    flush_found_c = 1'b1;
                    flush_level_c = LEVEL_W'(level);
                end
            end

            if (flush_found_c) begin
                summary_wr_valid[flush_level_c] = 1'b1;
                summary_wr_index[flush_level_c] =
                    accum_index_q[flush_level_c];
                summary_wr_data[flush_level_c] =
                    accum_mask_q[flush_level_c];
                accum_valid_d[flush_level_c] = 1'b0;

                if (flush_level_c != 0) begin
                    cascade_valid_c       = 1'b1;
                    cascade_index_c       = accum_index_q[flush_level_c];
                    cascade_start_level_c = flush_level_c - 1'b1;
                end
            end
        end

        // Insert the active node into successive parents.  A matching/new tag
        // absorbs the cascade.  A changed tag flushes the older word and keeps
        // the cascade alive using that older node's index.
        for (integer level = DEPTH-3; level >= 0; level = level - 1) begin
            if (cascade_valid_c && (level <= cascade_start_level_c)) begin
                desired_index_c = cascade_index_c >> 4;
                inserted_bit_c  = 16'h0001 << cascade_index_c[3:0];

                if (!accum_valid_d[level]) begin
                    accum_valid_d[level] = 1'b1;
                    accum_index_d[level] = desired_index_c;
                    accum_mask_d[level]  = inserted_bit_c;
                    cascade_valid_c      = 1'b0;
                end
                else if (accum_index_d[level] == desired_index_c) begin
                    accum_mask_d[level] = accum_mask_d[level] |
                                          inserted_bit_c;
                    cascade_valid_c = 1'b0;
                end
                else begin
                    summary_wr_valid[level] = 1'b1;
                    summary_wr_index[level] = accum_index_d[level];
                    summary_wr_data[level]  = accum_mask_d[level];

                    // Preserve the old tag for propagation before replacing
                    // this accumulator with the newly encountered node.
                    cascade_index_c       = accum_index_d[level];
                    accum_valid_d[level]  = 1'b1;
                    accum_index_d[level]  = desired_index_c;
                    accum_mask_d[level]   = inserted_bit_c;
                    cascade_valid_c       = 1'b1;
                end
            end
        end

        // A root flush removes the final live accumulator.  This reduction is
        // also defensive if flush mode is ever entered with no live entries.
        if (flush_mode_q && !(|accum_valid_d))
            flush_complete_c = 1'b1;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            frame_q          <= 1'b0;
            dirty_groups_q   <= '0;
            current_group_q  <= '0;
            row_in_group_q   <= 4'd0;
            requests_done_q  <= 1'b0;
            flush_mode_q     <= 1'b0;
            req_count_q      <= '0;
            rsp_count_q      <= '0;
            busy             <= 1'b0;
            done             <= 1'b0;
            root_nonempty    <= 1'b0;
            accum_valid_q    <= '0;

            for (integer level = 0; level <= DEPTH-3; level = level + 1) begin
                accum_index_q[level] <= '0;
                accum_mask_q[level]  <= 16'h0000;
            end
        end
        else begin
            done <= 1'b0;

            if (start_fire) begin
                frame_q          <= start_frame;
                dirty_groups_q   <= start_dirty_groups;
                current_group_q  <= first_set_group(start_dirty_groups);
                row_in_group_q   <= 4'd0;
                requests_done_q  <= !(|start_dirty_groups);
                flush_mode_q     <= 1'b0;
                req_count_q      <= '0;
                rsp_count_q      <= '0;
                root_nonempty    <= 1'b0;
                accum_valid_q    <= '0;

                for (integer level = 0; level <= DEPTH-3;
                     level = level + 1) begin
                    accum_index_q[level] <= '0;
                    accum_mask_q[level]  <= 16'h0000;
                end

                // A stale/coarse false-positive-free directory should never be
                // empty for a started nonempty frame, but complete safely if it
                // is presented anyway.
                if (|start_dirty_groups) begin
                    busy <= 1'b1;
                end
                else begin
                    busy <= 1'b0;
                    done <= 1'b1;
                end
            end
            else begin
                if (req_fire) begin
                    req_count_q <= req_count_q + 1'b1;

                    if (row_in_group_q == 4'hf) begin
                        dirty_groups_q <= groups_after_current_c;
                        row_in_group_q <= 4'd0;

                        if (next_group_valid_c) begin
                            current_group_q <= next_group_c;
                        end
                        else begin
                            requests_done_q <= 1'b1;
                        end
                    end
                    else begin
                        row_in_group_q <= row_in_group_q + 1'b1;
                    end
                end

                if (rsp_accept) begin
                    rsp_count_q   <= rsp_count_q + 1'b1;
                    accum_valid_q <= accum_valid_d;
                    for (integer level = 0; level <= DEPTH-3;
                         level = level + 1) begin
                        accum_index_q[level] <= accum_index_d[level];
                        accum_mask_q[level]  <= accum_mask_d[level];
                    end

                    if (final_response) begin
                        if (|accum_valid_d) begin
                            flush_mode_q <= 1'b1;
                        end
                        else begin
                            busy          <= 1'b0;
                            done          <= 1'b1;
                            root_nonempty <= 1'b0;
                        end
                    end
                end

                if (flush_mode_q) begin
                    accum_valid_q <= accum_valid_d;
                    for (integer level = 0; level <= DEPTH-3;
                         level = level + 1) begin
                        accum_index_q[level] <= accum_index_d[level];
                        accum_mask_q[level]  <= accum_mask_d[level];
                    end

                    if (flush_complete_c) begin
                        flush_mode_q  <= 1'b0;
                        busy          <= 1'b0;
                        done          <= 1'b1;
                        root_nonempty <= summary_wr_valid[0] &&
                                         (summary_wr_data[0] != 16'h0000);
                    end
                end
            end
        end
    end

    // synthesis translate_off
    logic                    stalled_req_q;
    logic                    stalled_frame_q;
    logic [ROW_W-1:0]        stalled_row_q;
    logic [GROUP_COUNT-1:0]  expected_groups_q;
    logic [GROUP_COUNT-1:0]  expected_groups_after_c;
    logic [GROUP_W-1:0]      expected_group_q;
    logic [GROUP_W-1:0]      expected_next_group_c;
    logic [3:0]              expected_row_in_group_q;
    logic [ROW_W-1:0]        expected_rsp_row_c;

    always_comb begin
        expected_groups_after_c = expected_groups_q;
        expected_groups_after_c[expected_group_q] = 1'b0;
        expected_next_group_c = first_set_group(expected_groups_after_c);
        expected_rsp_row_c = (ROW_W'(expected_group_q) << 4) |
                             ROW_W'(expected_row_in_group_q);
    end

    initial begin
        if ((DEPTH < 3) || (DEPTH > 5))
            $fatal(1, "hier16_tree_builder: DEPTH must be 3, 4, or 5");
        if (GROUP_COUNT != (1 << (4*(DEPTH-3))))
            $fatal(1, "hier16_tree_builder: unexpected dirty-group width");
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            stalled_req_q           <= 1'b0;
            stalled_frame_q         <= 1'b0;
            stalled_row_q           <= '0;
            expected_groups_q       <= '0;
            expected_group_q        <= '0;
            expected_row_in_group_q <= 4'd0;
        end
        else begin
            if (start_fire) begin
                expected_groups_q       <= start_dirty_groups;
                expected_group_q        <= first_set_group(start_dirty_groups);
                expected_row_in_group_q <= 4'd0;
            end

            if (stalled_req_q) begin
                if (!leaf_scan_req_valid ||
                    (leaf_scan_req_frame != stalled_frame_q) ||
                    (leaf_scan_req_row != stalled_row_q))
                    $error("hier16_tree_builder: scan request changed while stalled");
            end

            stalled_req_q <= leaf_scan_req_valid && !leaf_scan_req_ready;
            if (leaf_scan_req_valid && !leaf_scan_req_ready) begin
                stalled_frame_q <= leaf_scan_req_frame;
                stalled_row_q   <= leaf_scan_req_row;
            end

            if (leaf_scan_rsp_valid && !busy)
                $error("hier16_tree_builder: response arrived while idle");
            if (leaf_scan_rsp_valid && busy &&
                ((rsp_count_q >= req_count_q) || flush_mode_q))
                $error("hier16_tree_builder: response arrived without an outstanding request");

            if (rsp_accept) begin
                if (leaf_scan_rsp_row != expected_rsp_row_c)
                    $error("hier16_tree_builder: out-of-order/incorrect response row");

                if (expected_row_in_group_q == 4'hf) begin
                    expected_groups_q <= expected_groups_after_c;
                    expected_group_q  <= expected_next_group_c;
                    expected_row_in_group_q <= 4'd0;
                end
                else begin
                    expected_row_in_group_q <=
                        expected_row_in_group_q + 1'b1;
                end
            end

            for (integer level = 0; level <= BOTTOM_LEVEL;
                 level = level + 1) begin
                if (summary_wr_valid[level] &&
                    (summary_wr_data[level] == 16'h0000))
                    $error("hier16_tree_builder: sparse build wrote a zero summary word");
            end

            if (flush_complete_c && !summary_wr_valid[0])
                $error("hier16_tree_builder: final flush did not write the root");
        end
    end
    // synthesis translate_on

endmodule
