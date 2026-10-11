`timescale 1ns/1ps

// Radix-16 hierarchical-bitmap DFS stream decoder.
//
// A frame starts with an explicit metadata handshake.  Nonempty frames then
// contain one 16-bit mask per active hierarchy node in lowest-child-first DFS
// preorder.  Level and node address are reconstructed locally; they are not
// carried on the payload link.  Leaf-level masks are presented with their
// implicit leaf index to the downstream consumer.
//
// Child numbering is row-major:
//
//       0  1  2  3
//       4  5  6  7
//       8  9 10 11
//      12 13 14 15
//
// With SIDE = 4**DEPTH, DEPTH 3/4/5 selects 64/256/1024 pixels per
// dimension.  leaf_index is the radix-16 path excluding the final pixel
// digit, so its width is 8/12/16 bits respectively.
module hier16_dfs_decoder #(
    parameter integer DEPTH = 3
) (
    input  logic clk,
    input  logic rst_n,

    // Explicit frame metadata.  Payload must not precede this handshake.
    input  logic        frame_valid,
    output logic        frame_ready,
    input  logic        frame_nonempty,
    input  logic [31:0] frame_id,

    // Serialized DFS hierarchy stream.
    input  logic        stream_valid,
    output logic        stream_ready,
    input  logic [15:0] stream_data,
    input  logic        stream_last,

    // One output beat for every accepted leaf-level stream word.
    output logic        leaf_valid,
    input  logic        leaf_ready,
    output logic [4*(DEPTH-1)-1:0] leaf_index,
    output logic [15:0] leaf_mask,
    output logic        leaf_last,
    output logic [31:0] leaf_frame_id,

    // A one-cycle pulse after an empty metadata beat, after the final leaf is
    // accepted downstream, or after a malformed frame ends without a leaf.
    output logic        frame_done,
    output logic [31:0] frame_done_id,

    // Reset-only sticky error indication.  Keeping it sticky across frames
    // also records payload that arrived while no frame was active.
    output logic protocol_error
);

    localparam integer LEVEL_W = (DEPTH > 1) ? $clog2(DEPTH) : 1;
    localparam integer INDEX_W = 4*(DEPTH-1);

    typedef logic [LEVEL_W-1:0] level_t;
    typedef logic [INDEX_W-1:0] index_t;

    // A depth-sized frame stack replaces a potentially 61-entry descriptor
    // stack.  Entry l records the unvisited children of the node at level l
    // and that node's index.  Leaf level DEPTH-1 never needs an entry.
    logic [15:0] remaining_q [0:DEPTH-2];
    index_t      parent_q    [0:DEPTH-2];

    // Descriptor of the stream word currently expected from the link.
    logic   frame_active_q;
    logic   expect_word_q;
    level_t current_level_q;
    index_t current_index_q;
    logic [31:0] current_frame_id_q;

    // One-entry elastic leaf buffer.  A stalled leaf deliberately
    // backpressures the serialized stream, preserving order with little area.
    logic        leaf_valid_q;
    index_t      leaf_index_q;
    logic [15:0] leaf_mask_q;
    logic        leaf_last_q;
    logic [31:0] leaf_frame_id_q;

    logic frame_fire;
    logic stream_fire;
    logic leaf_fire;
    logic leaf_can_take;
    logic current_is_leaf;

    logic        descend;
    logic        pop_found;
    level_t      pop_level;
    logic [15:0] pop_mask;
    logic [15:0] selected_child_mask;
    logic [3:0]  selected_child;
    logic        next_exists;
    level_t      next_level;
    index_t      next_index;
    logic        expected_last;
    logic        stack_inconsistent;
    logic        early_last;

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

    assign frame_ready = !frame_active_q && !leaf_valid_q;
    assign frame_fire  = frame_valid && frame_ready;

    assign leaf_valid    = leaf_valid_q;
    assign leaf_index    = leaf_index_q;
    assign leaf_mask     = leaf_mask_q;
    assign leaf_last     = leaf_last_q;
    assign leaf_frame_id = leaf_frame_id_q;
    assign leaf_fire     = leaf_valid_q && leaf_ready;
    assign leaf_can_take = !leaf_valid_q || leaf_fire;

    // Internal masks can also be accepted only when the leaf buffer can
    // advance.  This conservative rule avoids letting internal traversal run
    // ahead of a stalled leaf and keeps all externally visible ordering exact.
    assign stream_ready = frame_active_q && expect_word_q && leaf_can_take;
    assign stream_fire  = stream_valid && stream_ready;

    assign current_is_leaf =
        (current_level_q == level_t'(DEPTH-1));

    // Find the deepest ancestor with an unvisited child.  The ascending loop
    // intentionally lets the deepest nonzero entry win.
    always_comb begin
        pop_found = 1'b0;
        pop_level = '0;
        pop_mask  = 16'h0000;

        for (integer i = 0; i < DEPTH-1; i = i + 1) begin
            if (remaining_q[i] != 16'h0000) begin
                pop_found = 1'b1;
                pop_level = level_t'(i);
                pop_mask  = remaining_q[i];
            end
        end
    end

    // Decode the next implicit descriptor from the current word and stack.
    // A zero internal word cannot descend, but backtracking is still attempted
    // so a malformed stream can make bounded progress after flagging an error.
    always_comb begin
        descend = !current_is_leaf && (stream_data != 16'h0000);

        selected_child_mask = descend ? stream_data : pop_mask;
        selected_child      = first_set16(selected_child_mask);

        next_exists = 1'b0;
        next_level  = '0;
        next_index  = '0;

        if (descend) begin
            next_exists = 1'b1;
            next_level  = current_level_q + 1'b1;
            next_index  = (current_index_q << 4) |
                          index_t'(selected_child);
        end
        else if (pop_found) begin
            next_exists = 1'b1;
            next_level  = pop_level + 1'b1;
            next_index  = (parent_q[pop_level] << 4) |
                          index_t'(selected_child);
        end

        expected_last = !next_exists;
    end

    assign early_last = stream_last && !expected_last;

    // A newly entered internal node must not already have live state at its
    // own or a deeper stack level.  Likewise, backtracking may only select an
    // ancestor of the current node.  Either violation means the local DFS
    // reconstruction has become inconsistent.
    always_comb begin
        stack_inconsistent = 1'b0;

        for (integer i = 0; i < DEPTH-1; i = i + 1) begin
            if ((level_t'(i) >= current_level_q) &&
                (remaining_q[i] != 16'h0000))
                stack_inconsistent = 1'b1;
        end

        if (pop_found && (pop_level >= current_level_q))
            stack_inconsistent = 1'b1;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            frame_active_q     <= 1'b0;
            expect_word_q      <= 1'b0;
            current_level_q    <= '0;
            current_index_q    <= '0;
            current_frame_id_q <= 32'd0;

            leaf_valid_q       <= 1'b0;
            leaf_index_q       <= '0;
            leaf_mask_q        <= 16'h0000;
            leaf_last_q        <= 1'b0;
            leaf_frame_id_q    <= 32'd0;

            frame_done         <= 1'b0;
            frame_done_id      <= 32'd0;
            protocol_error     <= 1'b0;

            for (integer i = 0; i < DEPTH-1; i = i + 1) begin
                remaining_q[i] <= 16'h0000;
                parent_q[i]    <= '0;
            end
        end
        else begin
            frame_done <= 1'b0;

            // Payload is legal only after nonempty metadata and while a word
            // is structurally expected.  Do not accept it merely to flag it;
            // holding ready low preserves the frame boundary for diagnosis.
            if (stream_valid && (!frame_active_q || !expect_word_q))
                protocol_error <= 1'b1;

            // A consumed leaf leaves the elastic output register.  A new leaf
            // accepted below has priority and can replace it in the same edge.
            if (leaf_fire)
                leaf_valid_q <= 1'b0;

            if (leaf_fire && leaf_last_q) begin
                frame_active_q <= 1'b0;
                expect_word_q  <= 1'b0;
                frame_done     <= 1'b1;
                frame_done_id  <= leaf_frame_id_q;
            end

            if (frame_fire) begin
                current_frame_id_q <= frame_id;
                current_level_q    <= '0;
                current_index_q    <= '0;
                expect_word_q      <= frame_nonempty;
                frame_active_q     <= frame_nonempty;

                for (integer i = 0; i < DEPTH-1; i = i + 1) begin
                    remaining_q[i] <= 16'h0000;
                    parent_q[i]    <= '0;
                end

                if (!frame_nonempty) begin
                    frame_done    <= 1'b1;
                    frame_done_id <= frame_id;
                end
            end

            if (stream_fire) begin
                // A zero node or inconsistent local stack has no trustworthy
                // continuation.  Abort immediately, discard this word, and
                // reopen the metadata boundary instead of deadlocking while
                // trying to infer structure from a corrupt packet.
                if ((stream_data == 16'h0000) || stack_inconsistent) begin
                    frame_active_q <= 1'b0;
                    expect_word_q  <= 1'b0;
                    frame_done     <= 1'b1;
                    frame_done_id  <= current_frame_id_q;
                    protocol_error <= 1'b1;

                    for (integer i = 0; i < DEPTH-1; i = i + 1) begin
                        remaining_q[i] <= 16'h0000;
                        parent_q[i]    <= '0;
                    end
                end
                // `last` is the physical packet boundary.  If it arrives
                // before the reconstructed DFS is complete, terminate the
                // damaged frame at that boundary.  A valid leaf on the final
                // beat is still delivered and marked final; an internal word
                // cannot produce useful decoded output and completes now.
                else if (early_last) begin
                    expect_word_q  <= 1'b0;
                    protocol_error <= 1'b1;

                    for (integer i = 0; i < DEPTH-1; i = i + 1) begin
                        remaining_q[i] <= 16'h0000;
                        parent_q[i]    <= '0;
                    end

                    if (current_is_leaf) begin
                        leaf_valid_q    <= 1'b1;
                        leaf_index_q    <= current_index_q;
                        leaf_mask_q     <= stream_data;
                        leaf_last_q     <= 1'b1;
                        leaf_frame_id_q <= current_frame_id_q;
                    end
                    else begin
                        frame_active_q <= 1'b0;
                        frame_done     <= 1'b1;
                        frame_done_id  <= current_frame_id_q;
                    end
                end
                else begin
                    // The remaining mismatch is a missing physical last on a
                    // structurally final word.  Finish by local structure so
                    // the next metadata frame can resynchronize.
                    if (stream_last != expected_last)
                        protocol_error <= 1'b1;

                    if (current_is_leaf) begin
                        leaf_valid_q    <= 1'b1;
                        leaf_index_q    <= current_index_q;
                        leaf_mask_q     <= stream_data;
                        leaf_last_q     <= expected_last;
                        leaf_frame_id_q <= current_frame_id_q;
                    end

                    if (descend) begin
                        remaining_q[current_level_q] <=
                            stream_data & ~(16'h0001 << selected_child);
                        parent_q[current_level_q] <= current_index_q;

                        for (integer i = 0; i < DEPTH-1; i = i + 1) begin
                            if (level_t'(i) > current_level_q) begin
                                remaining_q[i] <= 16'h0000;
                                parent_q[i]    <= '0;
                            end
                        end
                    end
                    else if (pop_found) begin
                        remaining_q[pop_level] <=
                            remaining_q[pop_level] &
                            ~(16'h0001 << selected_child);

                        for (integer i = 0; i < DEPTH-1; i = i + 1) begin
                            if (level_t'(i) > pop_level) begin
                                remaining_q[i] <= 16'h0000;
                                parent_q[i]    <= '0;
                            end
                        end
                    end

                    if (next_exists) begin
                        current_level_q <= next_level;
                        current_index_q <= next_index;
                    end
                    else begin
                        expect_word_q <= 1'b0;

                        // With zero masks handled above, a structurally final
                        // valid frame always ends at a leaf.
                        if (!current_is_leaf) begin
                            frame_active_q <= 1'b0;
                            frame_done     <= 1'b1;
                            frame_done_id  <= current_frame_id_q;
                            protocol_error <= 1'b1;
                        end
                    end
                end
            end
        end
    end

    // synthesis translate_off
    initial begin
        if ((DEPTH < 3) || (DEPTH > 5))
            $fatal(1,
                "hier16_dfs_decoder: DEPTH must be 3, 4, or 5");
    end

    always_ff @(posedge clk) begin
        if (rst_n) begin
            if (leaf_valid && leaf_last && expect_word_q)
                $error("hier16_dfs_decoder: final leaf buffered while another word is expected");
            if (frame_active_q && !expect_word_q && !leaf_valid_q)
                $error("hier16_dfs_decoder: active frame has neither expected input nor buffered leaf");
        end
    end
    // synthesis translate_on

endmodule
