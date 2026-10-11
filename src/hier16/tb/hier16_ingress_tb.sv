`timescale 1ns/1ps

// Focused self-checking testbench for:
//   hier16_batch_fifo -> hier16_event_router
//
// The cases exercise atomic FIFO ordering, duplicate/same-row merge,
// same-bank/different-row serialization, independent bank backpressure,
// empty batches, and EOW/frame completion metadata.
module hier16_ingress_tb #(
    parameter integer DEPTH      = 3,
    parameter integer LANES      = 16,
    parameter integer FIFO_DEPTH = 4
);

    localparam integer COORD_W     = 2*DEPTH;
    localparam integer ROW_W       = 4*(DEPTH-2);
    localparam integer NUM_BATCHES = 7;

    logic clk = 1'b0;
    logic rst_n = 1'b0;
    always #5 clk = ~clk;

    logic                          in_valid;
    logic                          in_ready;
    logic                          in_frame;
    logic                          in_eow;
    logic [LANES-1:0]              in_lane_valid;
    logic [LANES-1:0][COORD_W-1:0] in_x;
    logic [LANES-1:0][COORD_W-1:0] in_y;

    logic                          fifo_valid;
    logic                          fifo_ready;
    logic                          fifo_frame;
    logic                          fifo_eow;
    logic [LANES-1:0]              fifo_lane_valid;
    logic [LANES-1:0][COORD_W-1:0] fifo_x;
    logic [LANES-1:0][COORD_W-1:0] fifo_y;

    logic [15:0]            set_valid;
    logic [15:0]            set_ready = 16'h0000;
    logic [15:0]            set_frame;
    logic [15:0][ROW_W-1:0] set_row;
    logic [15:0][15:0]      set_mask;

    logic batch_done;
    logic done_eow;
    logic done_frame;

    hier16_batch_fifo #(
        .DEPTH      (DEPTH),
        .LANES      (LANES),
        .FIFO_DEPTH (FIFO_DEPTH)
    ) u_fifo (
        .clk            (clk),
        .rst_n          (rst_n),
        .in_valid       (in_valid),
        .in_ready       (in_ready),
        .in_frame       (in_frame),
        .in_eow         (in_eow),
        .in_lane_valid  (in_lane_valid),
        .in_x           (in_x),
        .in_y           (in_y),
        .out_valid      (fifo_valid),
        .out_ready      (fifo_ready),
        .out_frame      (fifo_frame),
        .out_eow        (fifo_eow),
        .out_lane_valid (fifo_lane_valid),
        .out_x          (fifo_x),
        .out_y          (fifo_y)
    );

    hier16_event_router #(
        .DEPTH (DEPTH),
        .LANES (LANES)
    ) u_router (
        .clk           (clk),
        .rst_n         (rst_n),
        .in_valid      (fifo_valid),
        .in_ready      (fifo_ready),
        .in_frame      (fifo_frame),
        .in_eow        (fifo_eow),
        .in_lane_valid (fifo_lane_valid),
        .in_x          (fifo_x),
        .in_y          (fifo_y),
        .set_valid     (set_valid),
        .set_ready     (set_ready),
        .set_frame     (set_frame),
        .set_row       (set_row),
        .set_mask      (set_mask),
        .batch_done    (batch_done),
        .done_eow      (done_eow),
        .done_frame    (done_frame)
    );

    // Input batches.  This focused test uses DEPTH=3, so a coordinate is:
    //   x = {row.x_digit, bank.x_digit, pixel.x_digit}
    //   y = {row.y_digit, bank.y_digit, pixel.y_digit}
    logic                          batch_frame      [0:NUM_BATCHES-1];
    logic                          batch_eow        [0:NUM_BATCHES-1];
    logic [LANES-1:0]              batch_lane_valid [0:NUM_BATCHES-1];
    logic [LANES-1:0][COORD_W-1:0] batch_x          [0:NUM_BATCHES-1];
    logic [LANES-1:0][COORD_W-1:0] batch_y          [0:NUM_BATCHES-1];

    // Independent expected merged groups.  A batch has at most LANES unique
    // {bank,row} groups.
    logic       expected_valid [0:NUM_BATCHES-1][0:LANES-1];
    logic [3:0] expected_bank  [0:NUM_BATCHES-1][0:LANES-1];
    logic [3:0] expected_row   [0:NUM_BATCHES-1][0:LANES-1];
    logic [15:0] expected_mask [0:NUM_BATCHES-1][0:LANES-1];
    logic       expected_seen  [0:NUM_BATCHES-1][0:LANES-1];
    integer     expected_groups[0:NUM_BATCHES-1];
    integer     expected_left  [0:NUM_BATCHES-1];

    task automatic put_lane(
        input integer batch_number,
        input integer lane_number,
        input logic [3:0] bank,
        input logic [3:0] row,
        input logic [3:0] pixel
    );
        begin
            batch_lane_valid[batch_number][lane_number] = 1'b1;
            batch_x[batch_number][lane_number] =
                {row[1:0], bank[1:0], pixel[1:0]};
            batch_y[batch_number][lane_number] =
                {row[3:2], bank[3:2], pixel[3:2]};
        end
    endtask

    task automatic build_batches;
        begin
            for (integer batch = 0; batch < NUM_BATCHES; batch = batch + 1) begin
                batch_frame[batch]      = 1'b0;
                batch_eow[batch]        = 1'b0;
                batch_lane_valid[batch] = '0;
                batch_x[batch]          = '0;
                batch_y[batch]          = '0;
            end

            // Batch 0: three pixels plus a duplicate collapse into one mask;
            // an independent bank can update in parallel.
            batch_frame[0] = 1'b0;
            put_lane(0, 0, 4'd5, 4'd2, 4'd0);
            put_lane(0, 1, 4'd5, 4'd2, 4'd1);
            put_lane(0, 2, 4'd5, 4'd2, 4'd1);
            put_lane(0, 3, 4'd5, 4'd2, 4'd15);
            put_lane(0, 4, 4'd9, 4'd2, 4'd2);

            // Batch 1: three distinct rows in bank 3 must serialize.  Lanes
            // sharing rows 1 and 7 must merge before their handshakes.
            batch_frame[1] = 1'b0;
            put_lane(1, 0, 4'd3, 4'd1, 4'd0);
            put_lane(1, 1, 4'd3, 4'd7, 4'd4);
            put_lane(1, 2, 4'd3, 4'd1, 4'd8);
            put_lane(1, 3, 4'd3, 4'd2, 4'd15);
            put_lane(1, 4, 4'd3, 4'd7, 4'd5);
            put_lane(1, 5, 4'd4, 4'd7, 4'd3);

            // Batch 2: all 16 spatial banks are independently active.
            batch_frame[2] = 1'b0;
            batch_eow[2]   = 1'b1;
            for (integer lane = 0; lane < 16; lane = lane + 1)
                put_lane(2, lane, lane[3:0], ((3*lane) & 15), (15-lane));

            // Batch 3: an empty window must still preserve its EOW/frame tag.
            batch_frame[3] = 1'b1;
            batch_eow[3]   = 1'b1;

            // Batch 4: frame zero resumes after the empty frame-one window.
            batch_frame[4] = 1'b0;
            put_lane(4, 0, 4'd0, 4'd0, 4'd0);
            put_lane(4, 1, 4'd0, 4'd0, 4'd3);
            put_lane(4, 2, 4'd0, 4'd15, 4'd4);
            put_lane(4, 3, 4'd8, 4'd8, 4'd8);
            put_lane(4, 4, 4'd8, 4'd8, 4'd9);

            batch_frame[5] = 1'b0;
            batch_eow[5]   = 1'b1;
            put_lane(5, 0, 4'd15, 4'd15, 4'd15);
            put_lane(5, 1, 4'd15, 4'd15, 4'd15);
            put_lane(5, 2, 4'd14, 4'd0, 4'd0);

            // Batch 6: all lanes merge into one full 16-bit word.
            batch_frame[6] = 1'b1;
            batch_eow[6]   = 1'b1;
            for (integer lane = 0; lane < 16; lane = lane + 1)
                put_lane(6, lane, 4'd6, 4'd9, lane[3:0]);
        end
    endtask

    task automatic build_expected;
        integer found;
        logic [3:0] bank;
        logic [3:0] row;
        logic [3:0] pixel;
        logic [COORD_W-1:0] lane_x;
        logic [COORD_W-1:0] lane_y;
        begin
            for (integer batch = 0; batch < NUM_BATCHES; batch = batch + 1) begin
                expected_groups[batch] = 0;
                for (integer group = 0; group < LANES; group = group + 1) begin
                    expected_valid[batch][group] = 1'b0;
                    expected_bank[batch][group]  = 4'd0;
                    expected_row[batch][group]   = 4'd0;
                    expected_mask[batch][group]  = 16'h0000;
                    expected_seen[batch][group]  = 1'b0;
                end

                for (integer lane = 0; lane < LANES; lane = lane + 1) begin
                    if (batch_lane_valid[batch][lane]) begin
                        // This derivation is deliberately direct and separate
                        // from the router's leaf-index function.
                        // Copy through scalar temporaries because older
                        // Icarus releases reject a variable packed-array index
                        // followed immediately by another part-select.
                        lane_x = batch_x[batch][lane];
                        lane_y = batch_y[batch][lane];
                        bank  = {lane_y[3:2], lane_x[3:2]};
                        row   = {lane_y[5:4], lane_x[5:4]};
                        pixel = {lane_y[1:0], lane_x[1:0]};

                        found = -1;
                        for (integer group = 0;
                             group < expected_groups[batch];
                             group = group + 1) begin
                            if (found < 0 &&
                                expected_bank[batch][group] == bank &&
                                expected_row[batch][group] == row)
                                found = group;
                        end

                        if (found < 0) begin
                            found = expected_groups[batch];
                            expected_groups[batch] = expected_groups[batch] + 1;
                            expected_valid[batch][found] = 1'b1;
                            expected_bank[batch][found]  = bank;
                            expected_row[batch][found]   = row;
                        end
                        expected_mask[batch][found] |= (16'h0001 << pixel);
                    end
                end

                expected_left[batch] = expected_groups[batch];
            end
        end
    endtask

    task automatic send_batch(input integer batch_number);
        logic accepted;
        begin
            @(negedge clk);
            in_frame      = batch_frame[batch_number];
            in_eow        = batch_eow[batch_number];
            in_lane_valid = batch_lane_valid[batch_number];
            in_x          = batch_x[batch_number];
            in_y          = batch_y[batch_number];
            in_valid      = 1'b1;

            accepted = 1'b0;
            while (!accepted) begin
                @(posedge clk);
                if (in_ready)
                    accepted = 1'b1;
            end

            @(negedge clk);
            in_valid = 1'b0;
        end
    endtask

    integer ready_cycle;
    always @(negedge clk) begin
        if (!rst_n) begin
            ready_cycle = 0;
            set_ready = 16'h0000;
        end
        else begin
            ready_cycle = ready_cycle + 1;
            if (ready_cycle < 18) begin
                // Force the router and then the FIFO to fill and backpressure
                // the source before allowing any leaf update to retire.
                set_ready = 16'h0000;
            end
            else begin
                for (integer bank = 0; bank < 16; bank = bank + 1) begin
                    set_ready[bank] = (((ready_cycle + 3*bank) % 7) != 0) &&
                                      (((ready_cycle + bank) % 11) != 4);
                end
            end
        end
    end

    integer current_batch;
    integer completed_batches;
    integer input_accept_count;
    integer accepted_updates;
    integer max_parallel_updates;
    integer eow_done_count;
    logic saw_input_backpressure;
    logic saw_bank_stall;
    logic saw_done_with_next_output;

    logic                          input_stalled_q;
    logic                          input_stalled_frame_q;
    logic                          input_stalled_eow_q;
    logic [LANES-1:0]              input_stalled_lane_valid_q;
    logic [LANES-1:0][COORD_W-1:0] input_stalled_x_q;
    logic [LANES-1:0][COORD_W-1:0] input_stalled_y_q;

    // Scoreboard.  batch_done is registered, so it identifies the batch that
    // completed on the preceding edge.  The router may already expose outputs
    // from the concurrently loaded next batch; advance first, then check them.
    always @(posedge clk) begin : scoreboard
        integer match;
        integer parallel_updates;

        if (!rst_n) begin
            current_batch             = 0;
            completed_batches         = 0;
            input_accept_count        = 0;
            accepted_updates          = 0;
            max_parallel_updates      = 0;
            eow_done_count            = 0;
            saw_input_backpressure    = 1'b0;
            saw_bank_stall            = 1'b0;
            saw_done_with_next_output = 1'b0;
            input_stalled_q           = 1'b0;

            for (integer batch = 0; batch < NUM_BATCHES; batch = batch + 1) begin
                expected_left[batch] = expected_groups[batch];
                for (integer group = 0; group < LANES; group = group + 1)
                    expected_seen[batch][group] = 1'b0;
            end
        end
        else begin
            if (input_stalled_q) begin
                if (!in_valid ||
                    in_frame      !== input_stalled_frame_q ||
                    in_eow        !== input_stalled_eow_q ||
                    in_lane_valid !== input_stalled_lane_valid_q ||
                    in_x          !== input_stalled_x_q ||
                    in_y          !== input_stalled_y_q)
                    $fatal(1, "input batch changed while valid && !ready");
            end

            input_stalled_q = in_valid && !in_ready;
            if (input_stalled_q) begin
                input_stalled_frame_q      = in_frame;
                input_stalled_eow_q        = in_eow;
                input_stalled_lane_valid_q = in_lane_valid;
                input_stalled_x_q          = in_x;
                input_stalled_y_q          = in_y;
                saw_input_backpressure     = 1'b1;
            end

            if (in_valid && in_ready) begin
                if (input_accept_count >= NUM_BATCHES)
                    $fatal(1, "input accepted too many batches");
                if (in_frame      !== batch_frame[input_accept_count] ||
                    in_eow        !== batch_eow[input_accept_count] ||
                    in_lane_valid !== batch_lane_valid[input_accept_count] ||
                    in_x          !== batch_x[input_accept_count] ||
                    in_y          !== batch_y[input_accept_count])
                    $fatal(1, "input batch %0d was not accepted atomically",
                           input_accept_count);
                input_accept_count = input_accept_count + 1;
            end

            if (done_eow && !batch_done)
                $fatal(1, "done_eow asserted without batch_done");
            if (done_frame && !batch_done)
                $fatal(1, "done_frame asserted without batch_done");

            if (batch_done) begin
                if (current_batch >= NUM_BATCHES)
                    $fatal(1, "too many batch_done pulses");
                if (expected_left[current_batch] != 0)
                    $fatal(1, "batch %0d completed with %0d groups pending",
                           current_batch, expected_left[current_batch]);
                if (done_eow !== batch_eow[current_batch] ||
                    done_frame !== batch_frame[current_batch])
                    $fatal(1, "batch %0d completion tag mismatch", current_batch);

                if (done_eow)
                    eow_done_count = eow_done_count + 1;
                if (|set_valid)
                    saw_done_with_next_output = 1'b1;

                completed_batches = completed_batches + 1;
                current_batch = current_batch + 1;
            end

            if ((^set_valid) === 1'bx)
                $fatal(1, "set_valid contains X");

            parallel_updates = 0;
            for (integer bank = 0; bank < 16; bank = bank + 1) begin
                if (set_valid[bank]) begin
                    if (current_batch >= NUM_BATCHES)
                        $fatal(1, "update emitted after the final batch");
                    if (set_frame[bank] !== batch_frame[current_batch])
                        $fatal(1, "bank %0d frame mismatch in batch %0d",
                               bank, current_batch);
                    if (set_mask[bank] == 16'h0000)
                        $fatal(1, "bank %0d emitted an empty update", bank);

                    match = -1;
                    for (integer group = 0; group < LANES; group = group + 1) begin
                        if (match < 0 &&
                            expected_valid[current_batch][group] &&
                            !expected_seen[current_batch][group] &&
                            expected_bank[current_batch][group] == bank[3:0] &&
                            expected_row[current_batch][group] == set_row[bank])
                            match = group;
                    end

                    if (match < 0)
                        $fatal(1, "unexpected bank=%0d row=%0d in batch %0d",
                               bank, set_row[bank], current_batch);
                    if (set_mask[bank] !== expected_mask[current_batch][match])
                        $fatal(1,
                               "mask mismatch batch=%0d bank=%0d row=%0d got=%h expected=%h",
                               current_batch, bank, set_row[bank], set_mask[bank],
                               expected_mask[current_batch][match]);

                    if (!set_ready[bank])
                        saw_bank_stall = 1'b1;
                    else begin
                        expected_seen[current_batch][match] = 1'b1;
                        expected_left[current_batch] =
                            expected_left[current_batch] - 1;
                        accepted_updates = accepted_updates + 1;
                        parallel_updates = parallel_updates + 1;
                    end
                end
            end

            if (parallel_updates > max_parallel_updates)
                max_parallel_updates = parallel_updates;
        end
    end

    initial begin : stimulus
        integer expected_total_updates;
        integer expected_eow_count;

        if (DEPTH != 3)
            $fatal(1, "hier16_ingress_tb is a focused DEPTH=3 test");
        if (LANES < 16)
            $fatal(1, "hier16_ingress_tb requires at least 16 lanes");

        in_valid      = 1'b0;
        in_frame      = 1'b0;
        in_eow        = 1'b0;
        in_lane_valid = '0;
        in_x          = '0;
        in_y          = '0;

        build_batches();
        build_expected();

        expected_total_updates = 0;
        expected_eow_count = 0;
        for (integer batch = 0; batch < NUM_BATCHES; batch = batch + 1) begin
            expected_total_updates = expected_total_updates +
                                     expected_groups[batch];
            if (batch_eow[batch])
                expected_eow_count = expected_eow_count + 1;
        end

        repeat (5) @(posedge clk);
        #1 rst_n = 1'b1;

        for (integer batch = 0; batch < NUM_BATCHES; batch = batch + 1)
            send_batch(batch);

        wait (completed_batches == NUM_BATCHES);
        repeat (3) @(posedge clk);

        if (input_accept_count != NUM_BATCHES)
            $fatal(1, "accepted %0d/%0d input batches",
                   input_accept_count, NUM_BATCHES);
        if (accepted_updates != expected_total_updates)
            $fatal(1, "accepted %0d updates, expected %0d",
                   accepted_updates, expected_total_updates);
        if (eow_done_count != expected_eow_count)
            $fatal(1, "observed %0d EOW completions, expected %0d",
                   eow_done_count, expected_eow_count);
        if (!saw_input_backpressure)
            $fatal(1, "FIFO never backpressured the source");
        if (!saw_bank_stall)
            $fatal(1, "no spatial-bank output was stalled");
        if (!saw_done_with_next_output)
            $fatal(1, "same-cycle completion/next-batch loading was not observed");
        if (max_parallel_updates < 2)
            $fatal(1, "parallel bank issue was not observed");
        if (|set_valid || batch_done)
            $fatal(1, "ingress remained active after final completion");

        $display("ALL INGRESS TESTS PASSED: batches=%0d updates=%0d max_parallel=%0d",
                 NUM_BATCHES, accepted_updates, max_parallel_updates);
        $finish;
    end

    initial begin : timeout
        repeat (5000) @(posedge clk);
        $fatal(1, "hier16_ingress_tb timeout");
    end

endmodule
