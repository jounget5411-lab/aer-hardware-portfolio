`timescale 1ns/1ps

// End-to-end, self-checking regression for the complete radix-16 readout.
//
// The golden model is intentionally independent of the implementation:
// coordinates are inserted into a flat occupancy bitmap and a simple radix-16
// tree, then recursively serialized.  The DUT stream must match that model
// word-for-word, and a separate synthesizable decoder must reconstruct the
// original occupancy bitmap under independent link and leaf backpressure.
//
// Example:
//   iverilog -g2012 -P hier16_readout_system_tb.DEPTH=5 ...
module hier16_readout_system_tb #(
    parameter integer DEPTH = 3,
    parameter integer RUN_FULL = 1,
    parameter integer DUT_ENABLE_METRICS = 1,
    parameter integer DUT_ENABLE_STALLED_PAYLOAD_CHECK = 1
);

    localparam integer LANES       = 16;
    localparam integer COORD_W     = 2*DEPTH;
    localparam integer INDEX_W     = 4*(DEPTH-1);
    localparam integer SIDE        = 1 << COORD_W;
    localparam integer PIXELS      = SIDE*SIDE;
    localparam integer ROWS        = 1 << (4*(DEPTH-2));
    localparam integer DIR_GROUPS  = ROWS/16;
    localparam integer TOTAL_NODES = ((1 << (4*DEPTH)) - 1) / 15;

    logic clk = 1'b0;
    logic rst_n = 1'b0;
    always #5 clk = ~clk;

    logic status_clear;

    logic                           in_valid;
    logic                           in_ready;
    logic [LANES-1:0]               in_lane_valid;
    logic [LANES-1:0][COORD_W-1:0] in_x;
    logic [LANES-1:0][COORD_W-1:0] in_y;
    logic                           in_eow;

    logic        src_frame_valid;
    logic        src_frame_ready;
    logic        src_frame_nonempty;
    logic [31:0] src_frame_id;
    logic [15:0] src_out_data;
    logic        src_out_valid;
    logic        src_out_ready;
    logic        src_out_last;

    logic        init_done;
    logic        service_busy;
    logic        frame_accepted;
    logic [31:0] accepted_frame_id;
    logic        src_frame_done;
    logic [31:0] completed_frame_id;
    logic        input_backpressure_seen;
    logic        source_protocol_error;
    logic [31:0] last_occurrences;
    logic [31:0] last_unique_pixels;
    logic [31:0] last_build_cycles;
    logic [31:0] last_send_cycles;
    logic [31:0] last_payload_words;
    logic [31:0] last_service_cycles;

    hier16_readout_system #(
        .DEPTH            (DEPTH),
        .LANES            (LANES),
        .BATCH_FIFO_DEPTH (8),
        .ENABLE_METRICS   (DUT_ENABLE_METRICS),
        .ENABLE_STALLED_PAYLOAD_CHECK
                           (DUT_ENABLE_STALLED_PAYLOAD_CHECK)
    ) dut (
        .clk                     (clk),
        .rst_n                   (rst_n),
        .status_clear            (status_clear),
        .in_valid                (in_valid),
        .in_ready                (in_ready),
        .in_lane_valid           (in_lane_valid),
        .in_x                    (in_x),
        .in_y                    (in_y),
        .in_eow                  (in_eow),
        .frame_valid             (src_frame_valid),
        .frame_ready             (src_frame_ready),
        .frame_nonempty          (src_frame_nonempty),
        .frame_id                (src_frame_id),
        .out_data                (src_out_data),
        .out_valid               (src_out_valid),
        .out_ready               (src_out_ready),
        .out_last                (src_out_last),
        .init_done               (init_done),
        .service_busy            (service_busy),
        .frame_accepted          (frame_accepted),
        .accepted_frame_id       (accepted_frame_id),
        .frame_done              (src_frame_done),
        .completed_frame_id      (completed_frame_id),
        .input_backpressure_seen (input_backpressure_seen),
        .source_protocol_error   (source_protocol_error),
        .last_occurrences        (last_occurrences),
        .last_unique_pixels      (last_unique_pixels),
        .last_build_cycles       (last_build_cycles),
        .last_send_cycles        (last_send_cycles),
        .last_payload_words      (last_payload_words),
        .last_service_cycles     (last_service_cycles)
    );

    // Independent receiver.  Three gates inject deterministic, unrelated
    // stalls at the metadata link, payload link, and decoded-leaf consumer.
    logic frame_gate;
    logic stream_gate;
    logic leaf_gate;
    logic use_stalls;
    integer stall_cycle;

    logic        dec_frame_ready;
    logic        dec_stream_ready;
    logic        dec_leaf_valid;
    logic [INDEX_W-1:0] dec_leaf_index;
    logic [15:0] dec_leaf_mask;
    logic        dec_leaf_last;
    logic [31:0] dec_leaf_frame_id;
    logic        dec_frame_done;
    logic [31:0] dec_frame_done_id;
    logic        decoder_protocol_error;

    assign src_frame_ready = dec_frame_ready && frame_gate;
    assign src_out_ready   = dec_stream_ready && stream_gate;

    hier16_dfs_decoder #(
        .DEPTH (DEPTH)
    ) u_decoder (
        .clk             (clk),
        .rst_n           (rst_n),
        .frame_valid     (src_frame_valid && frame_gate),
        .frame_ready     (dec_frame_ready),
        .frame_nonempty  (src_frame_nonempty),
        .frame_id        (src_frame_id),
        .stream_valid    (src_out_valid && stream_gate),
        .stream_ready    (dec_stream_ready),
        .stream_data     (src_out_data),
        .stream_last     (src_out_last),
        .leaf_valid      (dec_leaf_valid),
        .leaf_ready      (leaf_gate),
        .leaf_index      (dec_leaf_index),
        .leaf_mask       (dec_leaf_mask),
        .leaf_last       (dec_leaf_last),
        .leaf_frame_id   (dec_leaf_frame_id),
        .frame_done      (dec_frame_done),
        .frame_done_id   (dec_frame_done_id),
        .protocol_error  (decoder_protocol_error)
    );

    always @(negedge clk) begin
        if (!rst_n || !use_stalls) begin
            stall_cycle = 0;
            frame_gate  = 1'b1;
            stream_gate = 1'b1;
            leaf_gate   = 1'b1;
        end
        else begin
            stall_cycle = stall_cycle + 1;
            frame_gate  = ((stall_cycle % 5) != 1);
            stream_gate = ((stall_cycle % 7) != 2) &&
                          ((stall_cycle % 11) != 6);
            leaf_gate   = ((stall_cycle % 9) != 3) &&
                          ((stall_cycle % 13) != 8);
        end
    end

    // ---------------------------------------------------------------------
    // Independent golden tree and capture-window accounting.
    // ---------------------------------------------------------------------
    logic [15:0] golden_nodes [0:TOTAL_NODES-1];
    logic [PIXELS-1:0] capture_map;
    logic [PIXELS-1:0] expected_map;
    logic [PIXELS-1:0] decoded_map;
    logic [DIR_GROUPS-1:0] capture_dirty_groups;
    logic [15:0] expected_words[$];

    integer capture_occurrences;
    integer capture_unique;
    integer expected_occurrences;
    integer expected_unique;
    integer expected_leaf_words;
    integer expected_dirty_group_count;
    integer next_expected_frame_id;
    integer expected_frame_id;
    logic   expected_nonempty;

    function automatic integer level_base(input integer level);
        integer power;
        begin
            power = 1;
            for (integer i = 0; i < level; i = i + 1)
                power = power * 16;
            level_base = (power - 1) / 15;
        end
    endfunction

    task automatic clear_capture;
        begin
            capture_map         = '0;
            capture_occurrences = 0;
            capture_unique      = 0;
            capture_dirty_groups = '0;
            for (integer i = 0; i < TOTAL_NODES; i = i + 1)
                golden_nodes[i] = 16'h0000;
        end
    endtask

    task automatic account_pixel(input integer y, input integer x);
        integer node_index;
        integer shift;
        integer child;
        begin
            if ((y < 0) || (y >= SIDE) || (x < 0) || (x >= SIDE))
                $fatal(1, "account_pixel out of range y=%0d x=%0d", y, x);

            capture_occurrences = capture_occurrences + 1;
            if (!capture_map[y*SIDE+x]) begin
                capture_map[y*SIDE+x] = 1'b1;
                capture_unique = capture_unique + 1;
            end

            node_index = 0;
            for (integer level = 0; level < DEPTH; level = level + 1) begin
                shift = 2*(DEPTH-1-level);
                child = ((((y >> shift) & 3) << 2) |
                          ((x >> shift) & 3));
                golden_nodes[level_base(level)+node_index][child] = 1'b1;
                node_index = (node_index << 4) | child;
            end

            // Full path drops pixel digit, spatial-bank digit, then selects
            // the coarse 16-row builder group.  For DEPTH=3 this is group 0.
            capture_dirty_groups[node_index >> 12] = 1'b1;
        end
    endtask

    task automatic append_expected(
        input integer level,
        input integer node_index
    );
        logic [15:0] mask;
        begin
            mask = golden_nodes[level_base(level)+node_index];
            if (mask == 16'h0000)
                $fatal(1, "golden model reached zero node level=%0d index=%0d",
                       level, node_index);
            expected_words.push_back(mask);
            if (level == DEPTH-1)
                expected_leaf_words = expected_leaf_words + 1;
            else begin
                for (integer child = 0; child < 16; child = child + 1) begin
                    if (mask[child])
                        append_expected(level+1,
                                        (node_index << 4) | child);
                end
            end
        end
    endtask

    function automatic integer path_y(input integer path_code);
        integer result;
        integer digit;
        begin
            result = 0;
            for (integer level = 0; level < DEPTH; level = level + 1) begin
                digit = (path_code >> (4*(DEPTH-1-level))) & 15;
                result = (result << 2) | (digit >> 2);
            end
            path_y = result;
        end
    endfunction

    function automatic integer path_x(input integer path_code);
        integer result;
        integer digit;
        begin
            result = 0;
            for (integer level = 0; level < DEPTH; level = level + 1) begin
                digit = (path_code >> (4*(DEPTH-1-level))) & 15;
                result = (result << 2) | (digit & 3);
            end
            path_x = result;
        end
    endfunction

    // ---------------------------------------------------------------------
    // Atomic-batch source driver.
    // ---------------------------------------------------------------------
    task automatic batch_begin;
        begin
            in_lane_valid = '0;
            in_x          = '0;
            in_y          = '0;
        end
    endtask

    task automatic batch_add(
        input integer lane,
        input integer y,
        input integer x
    );
        begin
            if ((lane < 0) || (lane >= LANES))
                $fatal(1, "batch_add lane out of range: %0d", lane);
            if (in_lane_valid[lane])
                $fatal(1, "batch_add overwrote lane %0d", lane);
            in_lane_valid[lane] = 1'b1;
            in_x[lane] = COORD_W'(x);
            in_y[lane] = COORD_W'(y);
            account_pixel(y, x);
        end
    endtask

    task automatic batch_send(input logic close_window);
        integer wait_cycles;
        begin
            @(negedge clk);
            in_eow   = close_window;
            in_valid = 1'b1;
            #1;

            wait_cycles = 0;
            while (!in_ready) begin
                @(negedge clk);
                #1;
                wait_cycles = wait_cycles + 1;
                if (wait_cycles > 2000000)
                    $fatal(1, "input batch timeout close=%0b", close_window);
            end

            // ready is high for the complete atomic beat; it is accepted at
            // the following rising edge.  Hold every field through that edge.
            @(posedge clk);
            @(negedge clk);
            in_valid      = 1'b0;
            in_eow        = 1'b0;
            in_lane_valid = '0;
            in_x          = '0;
            in_y          = '0;
        end
    endtask

    // ---------------------------------------------------------------------
    // Per-frame monitors.
    // ---------------------------------------------------------------------
    string current_case;
    logic  case_active;
    logic  accepted_seen;
    logic  metadata_seen;
    logic  src_done_seen;
    logic  dec_done_seen;
    integer source_word_count;
    integer source_last_count;
    integer decoded_leaf_count;
    integer decoded_last_count;
    logic overlap_capture_fire_seen;

    logic src_stalled_q;
    logic [15:0] src_stalled_data_q;
    logic src_stalled_last_q;
    logic input_stalled_q;
    logic [LANES-1:0] input_stalled_lane_valid_q;
    logic [LANES-1:0][COORD_W-1:0] input_stalled_x_q;
    logic [LANES-1:0][COORD_W-1:0] input_stalled_y_q;
    logic input_stalled_eow_q;

    always @(posedge clk) begin : end_to_end_monitor
        integer full_path;
        integer decoded_y;
        integer decoded_x;
        logic expected_last_word;

        if (!rst_n) begin
            accepted_seen            = 1'b0;
            metadata_seen            = 1'b0;
            src_done_seen             = 1'b0;
            dec_done_seen             = 1'b0;
            source_word_count         = 0;
            source_last_count         = 0;
            decoded_leaf_count        = 0;
            decoded_last_count        = 0;
            overlap_capture_fire_seen = 1'b0;
            src_stalled_q             = 1'b0;
            input_stalled_q           = 1'b0;
        end
        else begin
            if (src_stalled_q) begin
                if (!src_out_valid ||
                    (src_out_data !== src_stalled_data_q) ||
                    (src_out_last !== src_stalled_last_q))
                    $fatal(1, "source payload changed while stalled");
            end
            src_stalled_q = src_out_valid && !src_out_ready;
            if (src_stalled_q) begin
                src_stalled_data_q = src_out_data;
                src_stalled_last_q = src_out_last;
            end

            if (input_stalled_q) begin
                if (!in_valid ||
                    (in_lane_valid !== input_stalled_lane_valid_q) ||
                    (in_x !== input_stalled_x_q) ||
                    (in_y !== input_stalled_y_q) ||
                    (in_eow !== input_stalled_eow_q))
                    $fatal(1, "input batch changed while stalled");
            end
            input_stalled_q = in_valid && !in_ready;
            if (input_stalled_q) begin
                input_stalled_lane_valid_q = in_lane_valid;
                input_stalled_x_q          = in_x;
                input_stalled_y_q          = in_y;
                input_stalled_eow_q        = in_eow;
            end

            if (in_valid && in_ready && service_busy && !in_eow)
                overlap_capture_fire_seen = 1'b1;

            if (frame_accepted) begin
                if (!case_active)
                    $fatal(1, "frame accepted outside case");
                if (accepted_seen)
                    $fatal(1, "%s: frame accepted more than once", current_case);
                if (accepted_frame_id != expected_frame_id)
                    $fatal(1, "%s: accepted id=%0d expected=%0d",
                           current_case, accepted_frame_id, expected_frame_id);
                accepted_seen = 1'b1;
            end

            if (src_frame_valid && src_frame_ready) begin
                if (!case_active)
                    $fatal(1, "metadata accepted outside case");
                if (metadata_seen)
                    $fatal(1, "%s: duplicate metadata", current_case);
                if ((src_frame_id != expected_frame_id) ||
                    (src_frame_nonempty != expected_nonempty))
                    $fatal(1, "%s: metadata mismatch id=%0d/%0d nonempty=%0b/%0b",
                           current_case, src_frame_id, expected_frame_id,
                           src_frame_nonempty, expected_nonempty);
                metadata_seen = 1'b1;
            end

            if (src_out_valid && src_out_ready) begin
                if (!case_active)
                    $fatal(1, "payload accepted outside case");
                if (source_word_count >= expected_words.size())
                    $fatal(1, "%s: too many payload words", current_case);
                if (src_out_data !== expected_words[source_word_count])
                    $fatal(1, "%s: payload[%0d]=%h expected=%h",
                           current_case, source_word_count, src_out_data,
                           expected_words[source_word_count]);

                expected_last_word =
                    (source_word_count == expected_words.size()-1);
                if (src_out_last !== expected_last_word)
                    $fatal(1, "%s: payload[%0d] last=%0b expected=%0b",
                           current_case, source_word_count, src_out_last,
                           expected_last_word);
                if (src_out_last)
                    source_last_count = source_last_count + 1;
                source_word_count = source_word_count + 1;
            end

            if (dec_leaf_valid && leaf_gate) begin
                if (!case_active)
                    $fatal(1, "decoded leaf accepted outside case");
                if (dec_leaf_frame_id != expected_frame_id)
                    $fatal(1, "%s: decoded leaf frame id=%0d expected=%0d",
                           current_case, dec_leaf_frame_id,
                           expected_frame_id);
                if (dec_leaf_mask == 16'h0000)
                    $fatal(1, "%s: decoder emitted zero leaf", current_case);

                for (integer child = 0; child < 16; child = child + 1) begin
                    if (dec_leaf_mask[child]) begin
                        full_path = (dec_leaf_index << 4) | child;
                        decoded_y = path_y(full_path);
                        decoded_x = path_x(full_path);
                        if (decoded_map[decoded_y*SIDE+decoded_x])
                            $fatal(1, "%s: duplicate decoded pixel y=%0d x=%0d",
                                   current_case, decoded_y, decoded_x);
                        decoded_map[decoded_y*SIDE+decoded_x] = 1'b1;
                    end
                end

                if (dec_leaf_last)
                    decoded_last_count = decoded_last_count + 1;
                decoded_leaf_count = decoded_leaf_count + 1;
            end

            if (src_frame_done) begin
                if (!case_active)
                    $fatal(1, "source done outside case");
                if (completed_frame_id != expected_frame_id)
                    $fatal(1, "%s: source done id=%0d expected=%0d",
                           current_case, completed_frame_id,
                           expected_frame_id);
                if (src_done_seen)
                    $fatal(1, "%s: duplicate source done", current_case);
                src_done_seen = 1'b1;
            end

            if (dec_frame_done) begin
                if (!case_active)
                    $fatal(1, "decoder done outside case");
                if (dec_frame_done_id != expected_frame_id)
                    $fatal(1, "%s: decoder done id=%0d expected=%0d",
                           current_case, dec_frame_done_id,
                           expected_frame_id);
                if (dec_done_seen)
                    $fatal(1, "%s: duplicate decoder done", current_case);
                dec_done_seen = 1'b1;
            end
        end
    end

    task automatic close_case(
        input string name,
        input logic with_stalls
    );
        begin
            if (case_active)
                $fatal(1, "cannot close %s while %s is active",
                       name, current_case);

            current_case         = name;
            expected_map         = capture_map;
            expected_occurrences = capture_occurrences;
            expected_unique      = capture_unique;
            expected_nonempty    = (capture_unique != 0);
            expected_frame_id    = next_expected_frame_id;
            next_expected_frame_id = next_expected_frame_id + 1;

            expected_words.delete();
            expected_leaf_words = 0;
            expected_dirty_group_count = $countones(capture_dirty_groups);
            if (expected_nonempty)
                append_expected(0, 0);

            decoded_map       = '0;
            accepted_seen     = 1'b0;
            metadata_seen     = 1'b0;
            src_done_seen      = 1'b0;
            dec_done_seen      = 1'b0;
            source_word_count  = 0;
            source_last_count  = 0;
            decoded_leaf_count = 0;
            decoded_last_count = 0;
            use_stalls         = with_stalls;
            case_active        = 1'b1;

            batch_send(1'b1);
            clear_capture();
        end
    endtask

    task automatic finish_case;
        integer timeout;
        integer elapsed;
        begin
            timeout = expected_words.size()*12 + ROWS*8 + 2000;
            elapsed = 0;
            while (!(src_done_seen && dec_done_seen) &&
                   (elapsed < timeout)) begin
                @(negedge clk);
                elapsed = elapsed + 1;
            end

            if (!(src_done_seen && dec_done_seen))
                $fatal(1, "%s: completion timeout after %0d cycles",
                       current_case, elapsed);
            if (!accepted_seen || !metadata_seen)
                $fatal(1, "%s: missing accepted/metadata pulse", current_case);
            if (source_word_count != expected_words.size())
                $fatal(1, "%s: source words=%0d expected=%0d",
                       current_case, source_word_count,
                       expected_words.size());
            if (decoded_leaf_count != expected_leaf_words)
                $fatal(1, "%s: decoded leaves=%0d expected=%0d",
                       current_case, decoded_leaf_count,
                       expected_leaf_words);
            if (decoded_map !== expected_map)
                $fatal(1, "%s: reconstructed occupancy mismatch", current_case);

            if (expected_nonempty) begin
                if ((source_last_count != 1) || (decoded_last_count != 1))
                    $fatal(1, "%s: last counts source=%0d decoder=%0d",
                           current_case, source_last_count,
                           decoded_last_count);
            end
            else if ((source_last_count != 0) ||
                     (decoded_last_count != 0)) begin
                $fatal(1, "%s: empty frame produced last marker", current_case);
            end

            if (source_protocol_error || decoder_protocol_error)
                $fatal(1, "%s: protocol error source=%0b decoder=%0b",
                       current_case, source_protocol_error,
                       decoder_protocol_error);
            if (DUT_ENABLE_METRICS) begin
                if (last_occurrences != expected_occurrences)
                    $fatal(1, "%s: occurrences=%0d expected=%0d",
                           current_case, last_occurrences,
                           expected_occurrences);
                if (last_unique_pixels != expected_unique)
                    $fatal(1, "%s: unique=%0d expected=%0d",
                           current_case, last_unique_pixels, expected_unique);
                if (last_payload_words != expected_words.size())
                    $fatal(1, "%s: metric words=%0d expected=%0d",
                           current_case, last_payload_words,
                           expected_words.size());
                // The integrated leaf store returns one 256-bit common row
                // per cycle. A nonempty sparse build therefore consumes 16
                // rows per 64x64 group plus DEPTH-1 pipeline/flush cycles.
                if (expected_nonempty &&
                    (last_build_cycles !=
                     16*expected_dirty_group_count + DEPTH-1))
                    $fatal(1, "%s: build cycles=%0d expected=%0d",
                           current_case, last_build_cycles,
                           16*expected_dirty_group_count + DEPTH-1);
                if (expected_nonempty &&
                    (last_send_cycles < expected_words.size()+1))
                    $fatal(1, "%s: send cycles=%0d shorter than startup+words=%0d",
                           current_case, last_send_cycles,
                           expected_words.size()+1);
                if (expected_nonempty && !use_stalls &&
                    (last_send_cycles != expected_words.size()+1))
                    $fatal(1, "%s: no-stall send cycles=%0d expected=%0d",
                           current_case, last_send_cycles,
                           expected_words.size()+1);
                if (!expected_nonempty &&
                    ((last_build_cycles != 0) || (last_send_cycles != 0)))
                    $fatal(1, "%s: empty frame used build/send cycles",
                           current_case);
            end
            else if ((last_occurrences != 0) ||
                     (last_unique_pixels != 0) ||
                     (last_build_cycles != 0) ||
                     (last_send_cycles != 0) ||
                     (last_payload_words != 0) ||
                     (last_service_cycles != 0)) begin
                $fatal(1, "%s: disabled metric output was not tied low",
                       current_case);
            end

            $display("PASS depth=%0d side=%0d case=%-24s occurrences=%0d unique=%0d groups=%0d words=%0d leaves=%0d build=%0d send=%0d service=%0d stalls=%0b",
                     DEPTH, SIDE, current_case, expected_occurrences,
                     expected_unique, expected_dirty_group_count,
                     source_word_count,
                     decoded_leaf_count, last_build_cycles,
                     last_send_cycles, last_service_cycles, use_stalls);

            case_active = 1'b0;
            use_stalls  = 1'b0;
            @(posedge clk);
        end
    endtask

    task automatic add_aligned_square(
        input integer origin_y,
        input integer origin_x,
        input integer size
    );
        integer lane;
        begin
            lane = 0;
            batch_begin();
            for (integer y = origin_y; y < origin_y+size; y = y + 1) begin
                for (integer x = origin_x; x < origin_x+size; x = x + 1) begin
                    batch_add(lane, y, x);
                    lane = lane + 1;
                    if (lane == LANES) begin
                        batch_send(1'b0);
                        batch_begin();
                        lane = 0;
                    end
                end
            end
            if (lane != 0)
                batch_send(1'b0);
        end
    endtask

    task automatic add_deterministic_random(input integer count);
        logic [31:0] seed;
        integer position;
        integer inserted;
        integer lane;
        begin
            seed     = 32'h2026_0822 ^ DEPTH;
            inserted = 0;
            lane     = 0;
            batch_begin();
            while (inserted < count) begin
                seed = seed * 32'd1664525 + 32'd1013904223;
                position = seed % PIXELS;
                if (!capture_map[position]) begin
                    batch_add(lane, position/SIDE, position%SIDE);
                    lane = lane + 1;
                    inserted = inserted + 1;
                    if (lane == LANES) begin
                        batch_send(1'b0);
                        batch_begin();
                        lane = 0;
                    end
                end
            end
            if (lane != 0)
                batch_send(1'b0);
        end
    endtask

    task automatic add_full_frame;
        begin
            // Each input beat is exactly one 4x4 leaf.  This simultaneously
            // exercises all pixel bits and the router's same-row OR merge.
            for (integer leaf_y = 0; leaf_y < SIDE; leaf_y = leaf_y + 4) begin
                for (integer leaf_x = 0; leaf_x < SIDE; leaf_x = leaf_x + 4) begin
                    batch_begin();
                    for (integer dy = 0; dy < 4; dy = dy + 1)
                        for (integer dx = 0; dx < 4; dx = dx + 1)
                            batch_add(4*dy+dx, leaf_y+dy, leaf_x+dx);
                    batch_send(1'b0);
                end
            end
        end
    endtask

    initial begin
        status_clear       = 1'b0;
        in_valid           = 1'b0;
        in_lane_valid      = '0;
        in_x               = '0;
        in_y               = '0;
        in_eow             = 1'b0;
        frame_gate         = 1'b1;
        stream_gate        = 1'b1;
        leaf_gate          = 1'b1;
        use_stalls         = 1'b0;
        stall_cycle        = 0;
        case_active        = 1'b0;
        next_expected_frame_id = 0;
        overlap_capture_fire_seen = 1'b0;
        clear_capture();
        batch_begin();

        repeat (4) @(posedge clk);
        // Deassert asynchronous reset away from the active edge.  This also
        // models the normal hardware rule that reset release is synchronized.
        @(negedge clk);
        rst_n = 1'b1;

        // Startup must scrub both physical frame banks before accepting data.
        wait (init_done);
        @(posedge clk);

        // Empty frame: metadata only, no builder scan and no payload.
        batch_begin();
        close_case("empty", 1'b0);
        finish_case();

        // The closing batch is part of the closing window.
        batch_begin();
        batch_add(0, 0, 0);
        close_case("event_on_eow", 1'b0);
        finish_case();

        // Sixteen lanes merge into one leaf-memory RMW operation.
        batch_begin();
        for (integer y = 0; y < 4; y = y + 1)
            for (integer x = 0; x < 4; x = x + 1)
                batch_add(4*y+x, y, x);
        close_case("one_full_4x4_leaf", 1'b1);
        finish_case();

        // Duplicate coordinates count as occurrences but not unique pixels.
        // Coordinates in the same spatial bank but different rows also force
        // the router's serialized, lossless remainder path.
        batch_begin();
        for (integer lane = 0; lane < 8; lane = lane + 1)
            batch_add(lane, 5, 7);
        batch_add(8,  0,  0);
        batch_add(9,  16, 0);
        batch_add(10, 32 % SIDE, 0);
        batch_add(11, SIDE-1, SIDE-1);
        batch_add(12, SIDE/2, SIDE/2);
        close_case("duplicates_and_bank_conflicts", 1'b1);
        finish_case();

        // ROI-local activity should share most upper prefixes.
        add_aligned_square(SIDE/2, SIDE/2, 16);
        batch_begin();
        close_case("aligned_16x16_roi", 1'b0);
        finish_case();

        // Capture the next window while the frozen bank is being built and
        // sent.  Only the second EOW is deferred; ordinary batches continue.
        add_aligned_square(0, 0, 16);
        batch_begin();
        close_case("overlap_frame_a", 1'b1);

        // close_case cleared the golden capture model, matching the bank flip.
        add_aligned_square(SIDE-16, SIDE-16, 16);
        if (!overlap_capture_fire_seen)
            $fatal(1, "no batch was accepted into the alternate bank while busy");

        // Merely presenting the EOW qualifier (without valid) lets us verify
        // that the second window boundary is not advertised ready while the
        // first frozen bank is still owned by build/send.
        @(negedge clk);
        in_eow = 1'b1;
        #1;
        if (in_ready)
            $fatal(1, "second EOW was advertised ready while service was busy");
        repeat (3) begin
            @(negedge clk);
            #1;
            if (in_ready)
                $fatal(1, "second EOW became ready before bank release");
        end
        in_eow = 1'b0;
        finish_case();

        batch_begin();
        close_case("overlap_frame_b", 1'b1);
        finish_case();

        add_deterministic_random((PIXELS < 4096) ? PIXELS/8 : 512);
        batch_begin();
        close_case("random_unique", 1'b1);
        finish_case();

        // Exact worst case: all hierarchy nodes are active.  This is kept in
        // the same regression for all three target sizes, including the full
        // 1024x1024 / 69,905-word stream.
        if (RUN_FULL) begin
            add_full_frame();
            batch_begin();
            close_case("full_frame", 1'b0);
            finish_case();
            if (source_word_count != TOTAL_NODES)
                $fatal(1, "full frame words=%0d expected TOTAL_NODES=%0d",
                       source_word_count, TOTAL_NODES);
        end

        $display("ALL END-TO-END TESTS PASSED depth=%0d side=%0d", DEPTH, SIDE);
        $finish;
    end

    initial begin
        // Independent deadlock watchdog, generous enough for the 1024 full
        // frame even with the deliberately simple event source.
        #100000000;
        $fatal(1, "global simulation timeout DEPTH=%0d", DEPTH);
    end

endmodule
