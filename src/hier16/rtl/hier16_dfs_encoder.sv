`timescale 1ns/1ps

// Radix-16 hierarchical-bitmap DFS stream controller.
//
// The snapshot/tree storage is intentionally outside this module.  A node is
// addressed by {level, index-within-level}; its 16-bit value describes a 4x4
// grid of children.  The memory interface permits one outstanding request and
// supports a response and the dependent next request in the same cycle.
//
// Child numbering (also the output bit numbering) is row-major:
//
//       0  1  2  3
//       4  5  6  7
//       8  9 10 11
//      12 13 14 15
//
// With SIDE = 4**DEPTH:
//   DEPTH=3 -> 64x64
//   DEPTH=4 -> 256x256
//   DEPTH=5 -> 1024x1024
//
// The link carries only out_data[15:0].  Level and address are implicit in the
// fixed-depth, lowest-child-first DFS order and are not transmitted.
module hier16_dfs_encoder #(
    parameter integer DEPTH = 3
) (
    input  logic clk,
    input  logic rst_n,

    // A start describes one frozen snapshot.  The source already owns the
    // root activity bit, so an empty snapshot completes without a link word.
    input  logic start_valid,
    output logic start_ready,
    input  logic start_nonempty,

    output logic busy,
    output logic done,

    // Node-memory request/response interface.  The provider must not return a
    // response in the same cycle as a previously unaccepted request.  One-cycle
    // latency memories can accept the dependent next request while the current
    // response is accepted, sustaining one node word per cycle after startup.
    output logic node_req_valid,
    input  logic node_req_ready,
    output logic [((DEPTH > 1) ? $clog2(DEPTH) : 1)-1:0] node_req_level,
    output logic [((DEPTH > 1) ? 4*(DEPTH-1) : 1)-1:0]   node_req_index,

    input  logic node_rsp_valid,
    output logic node_rsp_ready,
    input  logic [15:0] node_rsp_mask,

    // Serialized hierarchy stream.
    output logic [15:0] out_data,
    output logic        out_valid,
    input  logic        out_ready,
    output logic        out_last,

    // Sticky for the current frame.  A requested node should never be zero in
    // a consistent frozen tree, because its parent advertised it as active.
    output logic protocol_error
);

    localparam integer LEVEL_W = (DEPTH > 1) ? $clog2(DEPTH) : 1;
    localparam integer INDEX_W = (DEPTH > 1) ? 4*(DEPTH-1) : 1;

    typedef logic [LEVEL_W-1:0] level_t;
    typedef logic [INDEX_W-1:0] index_t;

    // A depth-sized DFS stack is enough.  Entry l remembers the node at level
    // l and the siblings below it that have not yet been visited.
    logic [15:0] remaining_q [0:DEPTH-1];
    index_t      parent_q    [0:DEPTH-1];

    // Request waiting for node_req_ready.
    logic   req_pending_q;
    level_t req_level_q;
    index_t req_index_q;

    // Metadata for the sole outstanding response.
    logic   outstanding_q;
    level_t rsp_level_q;
    index_t rsp_index_q;

    // Two-entry output FIFO decouples short downstream stalls from node reads.
    logic [15:0] fifo_data_q [0:1];
    logic        fifo_last_q [0:1];
    logic [1:0]  fifo_count_q;

    logic start_fire;
    logic req_fire;
    logic rsp_fire;
    logic fifo_push;
    logic fifo_pop;
    logic fifo_can_push;

    logic        descend;
    logic        pop_found;
    level_t      pop_level;
    logic [15:0] pop_mask;
    logic [15:0] selected_child_mask;
    logic [3:0]  selected_child;
    logic        next_exists;
    level_t      next_level;
    index_t      next_index;

    function automatic logic [3:0] first_set16(input logic [15:0] value);
        logic found;
        begin
            first_set16 = 4'd0;
            found = 1'b0;
            for (integer i = 0; i < 16; i = i + 1) begin
                if (value[i] && !found) begin
                    first_set16 = i[3:0];
                    found = 1'b1;
                end
            end
        end
    endfunction

    // Find the deepest ancestor that still has an unvisited child.
    always_comb begin
        pop_found = 1'b0;
        pop_level = '0;
        pop_mask  = 16'h0000;

        for (integer i = 0; i < DEPTH; i = i + 1) begin
            if (remaining_q[i] != 16'h0000) begin
                pop_found = 1'b1;
                pop_level = level_t'(i);
                pop_mask  = remaining_q[i];
            end
        end
    end

    // The next node is either the first child of this internal node, or the
    // first remaining sibling at the deepest live stack entry.
    always_comb begin
        descend     = (rsp_level_q < level_t'(DEPTH-1)) &&
                      (node_rsp_mask != 16'h0000);

        selected_child_mask = descend ? node_rsp_mask : pop_mask;
        selected_child      = first_set16(selected_child_mask);

        next_exists = 1'b0;
        next_level  = '0;
        next_index  = '0;

        if (descend) begin
            next_exists = 1'b1;
            next_level  = rsp_level_q + 1'b1;
            next_index  = (rsp_index_q << 4) | index_t'(selected_child);
        end
        else if (pop_found) begin
            next_exists = 1'b1;
            next_level  = pop_level + 1'b1;
            next_index  = (parent_q[pop_level] << 4) | index_t'(selected_child);
        end
    end

    assign start_ready = !busy && !req_pending_q && !outstanding_q &&
                         (fifo_count_q == 2'd0);
    assign start_fire  = start_valid && start_ready;

    assign out_valid = (fifo_count_q != 2'd0);
    assign out_data  = fifo_data_q[0];
    assign out_last  = fifo_last_q[0];
    assign fifo_pop  = out_valid && out_ready;

    assign fifo_can_push = (fifo_count_q < 2'd2) || fifo_pop;
    assign node_rsp_ready = outstanding_q && fifo_can_push;
    assign rsp_fire       = node_rsp_valid && node_rsp_ready;
    assign fifo_push      = rsp_fire;

    // Request priority is mutually exclusive in normal operation:
    // held request, response-dependent bypass, then a new root request.
    always_comb begin
        node_req_valid = 1'b0;
        node_req_level = '0;
        node_req_index = '0;

        if (req_pending_q) begin
            node_req_valid = 1'b1;
            node_req_level = req_level_q;
            node_req_index = req_index_q;
        end
        else if (rsp_fire && next_exists) begin
            node_req_valid = 1'b1;
            node_req_level = next_level;
            node_req_index = next_index;
        end
        else if (start_fire && start_nonempty) begin
            node_req_valid = 1'b1;
            node_req_level = '0;
            node_req_index = '0;
        end
    end

    assign req_fire = node_req_valid && node_req_ready;

    // Traversal, request, and frame bookkeeping.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy           <= 1'b0;
            done           <= 1'b0;
            protocol_error <= 1'b0;
            req_pending_q  <= 1'b0;
            req_level_q    <= '0;
            req_index_q    <= '0;
            outstanding_q  <= 1'b0;
            rsp_level_q    <= '0;
            rsp_index_q    <= '0;

            for (integer i = 0; i < DEPTH; i = i + 1) begin
                remaining_q[i] <= 16'h0000;
                parent_q[i]    <= '0;
            end
        end
        else begin
            done <= 1'b0;

            if (start_fire) begin
                protocol_error <= 1'b0;
                for (integer i = 0; i < DEPTH; i = i + 1) begin
                    remaining_q[i] <= 16'h0000;
                    parent_q[i]    <= '0;
                end

                if (start_nonempty) begin
                    busy <= 1'b1;
                    if (!req_fire) begin
                        req_pending_q <= 1'b1;
                        req_level_q   <= '0;
                        req_index_q   <= '0;
                    end
                end
                else begin
                    // Empty snapshots have zero payload words.
                    busy <= 1'b0;
                    done <= 1'b1;
                end
            end

            // The response just consumed is no longer outstanding.  A bypass
            // request accepted below overrides this assignment in the same edge.
            if (rsp_fire) begin
                outstanding_q <= 1'b0;

                if (node_rsp_mask == 16'h0000)
                    protocol_error <= 1'b1;

                if (descend) begin
                    remaining_q[rsp_level_q] <=
                        node_rsp_mask & ~(16'h0001 << selected_child);
                    parent_q[rsp_level_q] <= rsp_index_q;

                    for (integer i = 0; i < DEPTH; i = i + 1) begin
                        if (level_t'(i) > rsp_level_q)
                            remaining_q[i] <= 16'h0000;
                    end
                end
                else if (pop_found) begin
                    remaining_q[pop_level] <=
                        remaining_q[pop_level] & ~(16'h0001 << selected_child);

                    for (integer i = 0; i < DEPTH; i = i + 1) begin
                        if (level_t'(i) > pop_level)
                            remaining_q[i] <= 16'h0000;
                    end
                end

                if (next_exists && !req_fire) begin
                    req_pending_q <= 1'b1;
                    req_level_q   <= next_level;
                    req_index_q   <= next_index;
                end
            end

            // A held request has now left its holding register.
            if (req_pending_q && req_fire)
                req_pending_q <= 1'b0;

            // Request metadata becomes the metadata for the sole response.
            if (req_fire) begin
                outstanding_q <= 1'b1;
                rsp_level_q   <= node_req_level;
                rsp_index_q   <= node_req_index;
            end

            // Completion is tied to acceptance of the final link word.
            if (fifo_pop && out_last) begin
                busy <= 1'b0;
                done <= 1'b1;
            end
        end
    end

    // Two-entry fall-through-at-the-interface FIFO.  Push data is the accepted
    // node response; last is true exactly when no child/sibling remains.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fifo_count_q   <= 2'd0;
            fifo_data_q[0] <= 16'h0000;
            fifo_data_q[1] <= 16'h0000;
            fifo_last_q[0] <= 1'b0;
            fifo_last_q[1] <= 1'b0;
        end
        else begin
            case ({fifo_push, fifo_pop})
                2'b10: begin
                    if (fifo_count_q == 2'd0) begin
                        fifo_data_q[0] <= node_rsp_mask;
                        fifo_last_q[0] <= !next_exists;
                    end
                    else begin
                        fifo_data_q[1] <= node_rsp_mask;
                        fifo_last_q[1] <= !next_exists;
                    end
                    fifo_count_q <= fifo_count_q + 1'b1;
                end

                2'b01: begin
                    if (fifo_count_q == 2'd2) begin
                        fifo_data_q[0] <= fifo_data_q[1];
                        fifo_last_q[0] <= fifo_last_q[1];
                    end
                    fifo_count_q <= fifo_count_q - 1'b1;
                end

                2'b11: begin
                    if (fifo_count_q == 2'd1) begin
                        fifo_data_q[0] <= node_rsp_mask;
                        fifo_last_q[0] <= !next_exists;
                    end
                    else begin
                        fifo_data_q[0] <= fifo_data_q[1];
                        fifo_last_q[0] <= fifo_last_q[1];
                        fifo_data_q[1] <= node_rsp_mask;
                        fifo_last_q[1] <= !next_exists;
                    end
                    // Occupancy is unchanged.
                end

                default: ;
            endcase
        end
    end

    // synthesis translate_off
    initial begin
        if (DEPTH < 1)
            $fatal(1, "hier16_dfs_encoder: DEPTH must be at least 1");
        if (DEPTH > 7)
            $warning("hier16_dfs_encoder: DEPTH>7 is outside the validated target range");
    end

    always_ff @(posedge clk) begin
        if (rst_n) begin
            if (node_rsp_valid && !outstanding_q)
                $error("hier16_dfs_encoder: response arrived without a request");
            if (out_valid && !busy)
                $error("hier16_dfs_encoder: output valid while not busy");
        end
    end
    // synthesis translate_on

endmodule
