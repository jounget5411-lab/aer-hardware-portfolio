`timescale 1ns/1ps

// Reset-abort smoke tests for the complete DEPTH=3 system.  Reset is allowed
// to discard an in-progress frame; both physical leaf banks must be scrubbed
// before input reopens, with no stale metadata or payload afterward.
module hier16_readout_reset_tb;

    localparam integer DEPTH   = 3;
    localparam integer LANES   = 16;
    localparam integer COORD_W = 2*DEPTH;

    logic clk = 1'b0;
    logic rst_n = 1'b0;
    always #5 clk = ~clk;

    logic status_clear;
    logic in_valid;
    logic in_ready;
    logic [LANES-1:0] in_lane_valid;
    logic [LANES-1:0][COORD_W-1:0] in_x;
    logic [LANES-1:0][COORD_W-1:0] in_y;
    logic in_eow;
    logic frame_valid;
    logic frame_ready;
    logic frame_nonempty;
    logic [31:0] frame_id;
    logic [15:0] out_data;
    logic out_valid;
    logic out_ready;
    logic out_last;
    logic init_done;
    logic service_busy;
    logic frame_accepted;
    logic [31:0] accepted_frame_id;
    logic frame_done;
    logic [31:0] completed_frame_id;
    logic input_backpressure_seen;
    logic source_protocol_error;
    logic [31:0] last_occurrences;
    logic [31:0] last_unique_pixels;
    logic [31:0] last_build_cycles;
    logic [31:0] last_send_cycles;
    logic [31:0] last_payload_words;
    logic [31:0] last_service_cycles;

    hier16_readout_system #(
        .DEPTH            (DEPTH),
        .LANES            (LANES),
        .BATCH_FIFO_DEPTH (4)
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
        .frame_valid             (frame_valid),
        .frame_ready             (frame_ready),
        .frame_nonempty          (frame_nonempty),
        .frame_id                (frame_id),
        .out_data                (out_data),
        .out_valid               (out_valid),
        .out_ready               (out_ready),
        .out_last                (out_last),
        .init_done               (init_done),
        .service_busy            (service_busy),
        .frame_accepted          (frame_accepted),
        .accepted_frame_id       (accepted_frame_id),
        .frame_done              (frame_done),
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

    task automatic drive_idle;
        begin
            in_valid      = 1'b0;
            in_lane_valid = '0;
            in_x          = '0;
            in_y          = '0;
            in_eow        = 1'b0;
        end
    endtask

    task automatic reset_and_reinitialize;
        integer timeout;
        begin
            @(negedge clk);
            rst_n = 1'b0;
            drive_idle();
            repeat (3) @(posedge clk);
            @(negedge clk);
            rst_n = 1'b1;

            timeout = 0;
            while (!init_done && (timeout < 100)) begin
                @(negedge clk);
                timeout = timeout + 1;
            end
            if (!init_done)
                $fatal(1, "initialization timeout after reset");
            if (frame_valid || out_valid || service_busy)
                $fatal(1, "stale service output survived reset/init");
        end
    endtask

    task automatic send_beat(
        input logic has_pixel,
        input integer y,
        input integer x,
        input logic close_window
    );
        begin
            @(negedge clk);
            in_valid      = 1'b1;
            in_eow        = close_window;
            in_lane_valid = '0;
            in_x          = '0;
            in_y          = '0;
            if (has_pixel) begin
                in_lane_valid[0] = 1'b1;
                in_x[0] = COORD_W'(x);
                in_y[0] = COORD_W'(y);
            end

            while (!in_ready)
                @(negedge clk);
            @(posedge clk);
            @(negedge clk);
            drive_idle();
        end
    endtask

    task automatic expect_empty_frame;
        integer timeout;
        begin
            send_beat(1'b0, 0, 0, 1'b1);
            timeout = 0;
            while (!frame_valid && (timeout < 200)) begin
                @(negedge clk);
                timeout = timeout + 1;
            end
            if (!frame_valid || frame_nonempty || (frame_id != 32'd0))
                $fatal(1, "post-reset empty metadata mismatch");

            timeout = 0;
            while (!frame_done && (timeout < 50)) begin
                @(negedge clk);
                timeout = timeout + 1;
                if (out_valid)
                    $fatal(1, "empty post-reset frame emitted payload");
            end
            if (!frame_done || (completed_frame_id != 32'd0) ||
                (last_payload_words != 0) || source_protocol_error)
                $fatal(1, "post-reset empty completion mismatch");
        end
    endtask

    task automatic expect_bottom_right_single;
        integer timeout;
        integer words;
        begin
            send_beat(1'b1, 63, 63, 1'b1);
            timeout = 0;
            while (!frame_valid && (timeout < 200)) begin
                @(negedge clk);
                timeout = timeout + 1;
            end
            if (!frame_valid || !frame_nonempty || (frame_id != 32'd0))
                $fatal(1, "post-reset single metadata mismatch");

            words = 0;
            timeout = 0;
            while (!frame_done && (timeout < 200)) begin
                @(negedge clk);
                timeout = timeout + 1;
                if (out_valid && out_ready) begin
                    if (out_data != 16'h8000)
                        $fatal(1, "single path word[%0d]=%h", words, out_data);
                    if (out_last != (words == DEPTH-1))
                        $fatal(1, "single path last mismatch word=%0d", words);
                    words = words + 1;
                end
            end

            if (!frame_done || (completed_frame_id != 32'd0) ||
                (words != DEPTH) || (last_occurrences != 1) ||
                (last_unique_pixels != 1) ||
                (last_payload_words != DEPTH) || source_protocol_error)
                $fatal(1, "post-reset single completion mismatch words=%0d", words);
        end
    endtask

    initial begin
        status_clear = 1'b0;
        frame_ready  = 1'b1;
        out_ready    = 1'b1;
        drive_idle();

        // Reset with unclosed captured occupancy.  The next empty frame must
        // not inherit that bit.
        reset_and_reinitialize();
        send_beat(1'b1, 5, 7, 1'b0);
        repeat (6) @(posedge clk);
        reset_and_reinitialize();
        expect_empty_frame();

        // Reset after EOW while build/service owns the frozen bank.
        send_beat(1'b1, 9, 11, 1'b1);
        wait (frame_accepted);
        repeat (5) @(posedge clk);
        if (!service_busy)
            $fatal(1, "service was not active before mid-build reset");
        reset_and_reinitialize();
        expect_empty_frame();

        // Reset while a payload word is stalled.  No stalled data may survive;
        // a fresh single-pixel frame must encode normally from frame id zero.
        out_ready = 1'b0;
        send_beat(1'b1, 17, 19, 1'b1);
        wait (out_valid);
        if (!service_busy)
            $fatal(1, "service not active at stalled payload reset");
        reset_and_reinitialize();
        out_ready = 1'b1;
        expect_bottom_right_single();

        $display("ALL READOUT RESET-ABORT TESTS PASSED");
        $finish;
    end

    initial begin
        #1000000;
        $fatal(1, "readout reset-abort timeout");
    end

endmodule
