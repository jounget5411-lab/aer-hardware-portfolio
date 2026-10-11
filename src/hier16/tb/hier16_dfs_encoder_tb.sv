`timescale 1ns/1ps

// Self-checking testbench for hier16_dfs_encoder.
// Override at compile time, for example:
//   iverilog -g2012 -P hier16_dfs_encoder_tb.DEPTH=5 ...
module hier16_dfs_encoder_tb #(
    parameter integer DEPTH = 3
);

    localparam integer LEVEL_W = (DEPTH > 1) ? $clog2(DEPTH) : 1;
    localparam integer INDEX_W = (DEPTH > 1) ? 4*(DEPTH-1) : 1;
    localparam integer SIDE = 1 << (2*DEPTH);
    localparam integer PIXELS = SIDE*SIDE;
    localparam integer TOTAL_NODES = ((1 << (4*DEPTH)) - 1) / 15;

    logic clk = 1'b0;
    logic rst_n = 1'b0;
    always #5 clk = ~clk;

    logic start_valid;
    logic start_ready;
    logic start_nonempty;
    logic busy;
    logic done;

    logic                     node_req_valid;
    logic                     node_req_ready;
    logic [LEVEL_W-1:0]       node_req_level;
    logic [INDEX_W-1:0]       node_req_index;
    logic                     node_rsp_valid;
    logic                     node_rsp_ready;
    logic [15:0]              node_rsp_mask;

    logic [15:0] out_data;
    logic        out_valid;
    logic        out_ready;
    logic        out_last;
    logic        protocol_error;

    hier16_dfs_encoder #(
        .DEPTH (DEPTH)
    ) dut (
        .clk            (clk),
        .rst_n          (rst_n),
        .start_valid    (start_valid),
        .start_ready    (start_ready),
        .start_nonempty (start_nonempty),
        .busy           (busy),
        .done           (done),
        .node_req_valid (node_req_valid),
        .node_req_ready (node_req_ready),
        .node_req_level (node_req_level),
        .node_req_index (node_req_index),
        .node_rsp_valid (node_rsp_valid),
        .node_rsp_ready (node_rsp_ready),
        .node_rsp_mask  (node_rsp_mask),
        .out_data       (out_data),
        .out_valid      (out_valid),
        .out_ready      (out_ready),
        .out_last       (out_last),
        .protocol_error (protocol_error)
    );

    // Frozen reference tree.  This is deliberately a simulation model, not a
    // claim that a flat TOTAL_NODES-word mux is the intended physical storage.
    logic [15:0] node_mem [0:TOTAL_NODES-1];
    logic [PIXELS-1:0] event_map;
    logic [PIXELS-1:0] decoded_map;

    function automatic int unsigned level_base(input int unsigned level);
        int unsigned power;
        begin
            power = 1;
            for (int i = 0; i < level; i++)
                power *= 16;
            level_base = (power - 1) / 15;
        end
    endfunction

    // One-entry elastic, one-cycle-latency node-memory response stage.
    logic        mem_rsp_valid_q;
    logic [15:0] mem_rsp_mask_q;
    logic        mem_accept_enable;
    logic        mem_req_fire;
    logic        mem_rsp_fire;

    assign node_rsp_valid = mem_rsp_valid_q;
    assign node_rsp_mask  = mem_rsp_mask_q;
    assign node_req_ready = mem_accept_enable &&
                            (!mem_rsp_valid_q || node_rsp_ready);
    assign mem_req_fire   = node_req_valid && node_req_ready;
    assign mem_rsp_fire   = node_rsp_valid && node_rsp_ready;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            mem_rsp_valid_q <= 1'b0;
            mem_rsp_mask_q  <= 16'h0000;
        end
        else begin
            unique case ({mem_req_fire, mem_rsp_fire})
                2'b10: mem_rsp_valid_q <= 1'b1;
                2'b01: mem_rsp_valid_q <= 1'b0;
                2'b11: mem_rsp_valid_q <= 1'b1;
                default: ;
            endcase

            if (mem_req_fire)
                mem_rsp_mask_q <=
                    node_mem[level_base(node_req_level) + node_req_index];
        end
    end

    task automatic clear_tree;
        begin
            event_map = '0;
            for (int i = 0; i < TOTAL_NODES; i++)
                node_mem[i] = 16'h0000;
        end
    endtask

    // Set one unique pixel and all radix-16 masks on its root-to-leaf path.
    task automatic set_pixel(input int unsigned y, input int unsigned x);
        int unsigned node_index;
        int unsigned shift;
        int unsigned child;
        begin
            if (y >= SIDE || x >= SIDE)
                $fatal(1, "set_pixel out of range: y=%0d x=%0d SIDE=%0d", y, x, SIDE);

            event_map[y*SIDE + x] = 1'b1;
            node_index = 0;

            for (int level = 0; level < DEPTH; level++) begin
                shift = 2*(DEPTH-1-level);
                child = ((((y >> shift) & 3) << 2) |
                         ((x >> shift) & 3));
                node_mem[level_base(level) + node_index][child] = 1'b1;
                node_index = (node_index << 4) | child;
            end
        end
    endtask

    // Full activity has a particularly cheap exact construction.
    task automatic set_full;
        begin
            event_map = '1;
            for (int i = 0; i < TOTAL_NODES; i++)
                node_mem[i] = 16'hffff;
        end
    endtask

    logic [15:0] expected_words[$];

    task automatic append_expected(
        input int unsigned level,
        input int unsigned node_index
    );
        logic [15:0] mask;
        begin
            mask = node_mem[level_base(level) + node_index];
            expected_words.push_back(mask);
            if (level < DEPTH-1) begin
                for (int child = 0; child < 16; child++) begin
                    if (mask[child])
                        append_expected(level+1, (node_index << 4) | child);
                end
            end
        end
    endtask

    function automatic int unsigned path_y(input int unsigned path_code);
        int unsigned y;
        int unsigned digit;
        begin
            y = 0;
            for (int level = 0; level < DEPTH; level++) begin
                digit = (path_code >> (4*(DEPTH-1-level))) & 15;
                y = (y << 2) | (digit >> 2);
            end
            path_y = y;
        end
    endfunction

    function automatic int unsigned path_x(input int unsigned path_code);
        int unsigned x;
        int unsigned digit;
        begin
            x = 0;
            for (int level = 0; level < DEPTH; level++) begin
                digit = (path_code >> (4*(DEPTH-1-level))) & 15;
                x = (x << 2) | (digit & 3);
            end
            path_x = x;
        end
    endfunction

    int decode_level[$];
    int decode_index[$];
    int accepted_words;
    int last_count;
    bit case_active;
    bit stalled_q;
    logic [15:0] stalled_data_q;
    logic        stalled_last_q;
    bit          req_stalled_q;
    logic [LEVEL_W-1:0] req_stalled_level_q;
    logic [INDEX_W-1:0] req_stalled_index_q;

    // Independent stream decoder and handshake checker.
    always @(posedge clk) begin : stream_monitor
        int level;
        int node_index;
        int full_path;
        int y;
        int x;
        bit expected_last;

        if (!rst_n) begin
            accepted_words = 0;
            last_count = 0;
            stalled_q = 1'b0;
            req_stalled_q = 1'b0;
        end
        else begin
            if (stalled_q) begin
                if (!out_valid || out_data !== stalled_data_q ||
                    out_last !== stalled_last_q)
                    $fatal(1, "output changed while valid && !ready");
            end

            stalled_q = out_valid && !out_ready;
            if (stalled_q) begin
                stalled_data_q = out_data;
                stalled_last_q = out_last;
            end

            if (req_stalled_q) begin
                if (!node_req_valid ||
                    node_req_level !== req_stalled_level_q ||
                    node_req_index !== req_stalled_index_q)
                    $fatal(1, "node request changed while valid && !ready");
            end

            req_stalled_q = node_req_valid && !node_req_ready;
            if (req_stalled_q) begin
                req_stalled_level_q = node_req_level;
                req_stalled_index_q = node_req_index;
            end

            if (mem_rsp_fire && node_rsp_mask == 16'h0000)
                $fatal(1, "memory returned a zero node for an advertised path");

            if (out_valid && out_ready) begin
                if (!case_active)
                    $fatal(1, "word accepted outside an active test case");
                if (accepted_words >= expected_words.size())
                    $fatal(1, "DUT emitted too many words");
                if (out_data !== expected_words[accepted_words])
                    $fatal(1, "word %0d mismatch: got=%h expected=%h",
                           accepted_words, out_data,
                           expected_words[accepted_words]);

                expected_last = (accepted_words == expected_words.size()-1);
                if (out_last !== expected_last)
                    $fatal(1, "word %0d last mismatch: got=%0b expected=%0b",
                           accepted_words, out_last, expected_last);
                if (out_last)
                    last_count++;

                if (decode_level.size() == 0)
                    $fatal(1, "decoder stack underflow");

                level = decode_level.pop_back();
                node_index = decode_index.pop_back();

                if (level < DEPTH-1) begin
                    // Reverse push makes the next pop visit child 0 first.
                    for (int child = 15; child >= 0; child--) begin
                        if (out_data[child]) begin
                            decode_level.push_back(level+1);
                            decode_index.push_back((node_index << 4) | child);
                        end
                    end
                end
                else begin
                    for (int child = 0; child < 16; child++) begin
                        if (out_data[child]) begin
                            full_path = (node_index << 4) | child;
                            y = path_y(full_path);
                            x = path_x(full_path);
                            decoded_map[y*SIDE + x] = 1'b1;
                        end
                    end
                end

                accepted_words++;
            end
        end
    end

    task automatic run_case(input string name, input bit use_stalls);
        int elapsed;
        int timeout;
        int expected_elapsed;
        begin
            expected_words.delete();
            decoded_map = '0;
            decode_level.delete();
            decode_index.delete();
            accepted_words = 0;
            last_count = 0;
            stalled_q = 1'b0;
            req_stalled_q = 1'b0;

            if (|event_map) begin
                append_expected(0, 0);
                decode_level.push_back(0);
                decode_index.push_back(0);
            end

            case_active = 1'b1;
            out_ready = 1'b1;
            // Stall the first node request in backpressure cases so the
            // request-holding path is exercised deterministically.
            mem_accept_enable = !use_stalls;
            @(negedge clk);
            start_nonempty = |event_map;
            start_valid = 1'b1;
            @(posedge clk);
            if (!start_ready)
                $fatal(1, "%s: encoder was not ready at start", name);
            @(negedge clk);
            start_valid = 1'b0;

            elapsed = 0;
            timeout = expected_words.size()*12 + 100;
            while (!done && elapsed < timeout) begin
                if (use_stalls) begin
                    out_ready = ((elapsed % 7) != 2) &&
                                ((elapsed % 11) != 5) &&
                                ((elapsed % 13) != 9);
                    mem_accept_enable = ((elapsed % 5) != 1) &&
                                        ((elapsed % 9) != 4);
                end
                else begin
                    out_ready = 1'b1;
                    mem_accept_enable = 1'b1;
                end
                @(negedge clk);
                elapsed++;
            end

            if (!done)
                $fatal(1, "%s: timeout after %0d cycles", name, elapsed);
            if (accepted_words != expected_words.size())
                $fatal(1, "%s: got %0d words, expected %0d",
                       name, accepted_words, expected_words.size());
            if ((expected_words.size() == 0 && last_count != 0) ||
                (expected_words.size() != 0 && last_count != 1))
                $fatal(1, "%s: last_count=%0d", name, last_count);
            if (decoded_map !== event_map)
                $fatal(1, "%s: decoded bitmap differs from source", name);
            if (decode_level.size() != 0 || decode_index.size() != 0)
                $fatal(1, "%s: decoder stack not empty", name);
            if (protocol_error)
                $fatal(1, "%s: DUT reported a zero/inconsistent node", name);

            // With an always-ready one-cycle memory and link, the first word
            // arrives two edges after start and every later word is accepted
            // on the next edge: N words therefore take N+1 measured cycles.
            if (!use_stalls) begin
                expected_elapsed = expected_words.size() == 0
                                 ? 0 : expected_words.size() + 1;
                if (elapsed != expected_elapsed)
                    $fatal(1, "%s: no-stall latency=%0d, expected=%0d",
                           name, elapsed, expected_elapsed);
            end

            $display("PASS depth=%0d side=%0d case=%-18s events=%0d words=%0d bits=%0d elapsed=%0d stalls=%0b",
                     DEPTH, SIDE, name, $countones(event_map),
                     accepted_words, 16*accepted_words, elapsed, use_stalls);

            case_active = 1'b0;
            out_ready = 1'b0;
            mem_accept_enable = 1'b0;
            @(posedge clk);
        end
    endtask

    task automatic add_random_unique(input int unsigned count, input int unsigned seed_in);
        int unsigned seed;
        int unsigned position;
        int unsigned inserted;
        begin
            seed = seed_in;
            inserted = 0;
            while (inserted < count) begin
                // Full-period 32-bit LCG; unlike repeatedly passing a fixed
                // seed to $urandom, this is deterministic across simulators.
                seed = seed * 32'd1664525 + 32'd1013904223;
                position = seed % PIXELS;
                if (!event_map[position]) begin
                    set_pixel(position / SIDE, position % SIDE);
                    inserted++;
                end
            end
        end
    endtask

    initial begin
        start_valid = 1'b0;
        start_nonempty = 1'b0;
        out_ready = 1'b0;
        mem_accept_enable = 1'b0;
        case_active = 1'b0;
        clear_tree();

        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);

        clear_tree();
        run_case("empty", 1'b0);

        clear_tree();
        set_pixel(0, 0);
        run_case("single_topleft", 1'b0);

        clear_tree();
        set_pixel(SIDE-1, SIDE-1);
        run_case("single_bottomright", 1'b1);

        // Exactly three root children, each containing one path.
        clear_tree();
        set_pixel(0, 0);
        set_pixel(0, SIDE/4);
        set_pixel(SIDE/4, 0);
        run_case("three_root_paths", 1'b0);
        if (accepted_words != 3*DEPTH-2)
            $fatal(1, "three_root_paths expected %0d words, got %0d",
                   3*DEPTH-2, accepted_words);

        clear_tree();
        for (int y = 0; y < 4; y++)
            for (int x = 0; x < 4; x++)
                set_pixel(y, x);
        run_case("aligned_4x4", 1'b1);

        clear_tree();
        for (int y = 0; y < 16; y++)
            for (int x = 0; x < 16; x++)
                set_pixel(y, x);
        run_case("aligned_16x16", 1'b0);

        clear_tree();
        for (int x = 0; x < SIDE; x++)
            set_pixel(SIDE/2, x);
        run_case("one_row", 1'b0);

        clear_tree();
        for (int y = 0; y < SIDE; y++)
            set_pixel(y, SIDE/2);
        run_case("one_column", 1'b1);

        clear_tree();
        add_random_unique((PIXELS < 4096) ? PIXELS/4 : 1024, 32'h2026_0822);
        run_case("random_unique", 1'b1);

        clear_tree();
        set_full();
        run_case("full", 1'b0);
        if (accepted_words != TOTAL_NODES)
            $fatal(1, "full expected %0d words, got %0d",
                   TOTAL_NODES, accepted_words);

        $display("ALL TESTS PASSED: DEPTH=%0d SIDE=%0d", DEPTH, SIDE);
        $finish;
    end

endmodule
