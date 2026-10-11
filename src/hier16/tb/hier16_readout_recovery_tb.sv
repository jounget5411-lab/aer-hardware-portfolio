`timescale 1ns/1ps

// Frame-local quarantine/recovery fault injection for the complete DEPTH=3
// system.  The forced conflict is not reachable under legal ownership; it
// verifies that a pre-metadata storage fault cannot expose a corrupt frame and
// that clearing sticky status cannot release the bank before a full scrub.
module hier16_readout_recovery_tb;

    localparam integer DEPTH   = 3;
    localparam integer LANES   = 16;
    localparam integer COORD_W = 2*DEPTH;
    localparam logic [3:0] ST_BUILD   = 4'd4;
    localparam logic [3:0] ST_RECOVER = 4'd8;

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

    task automatic send_single_eow(input integer y, input integer x);
        begin
            @(negedge clk);
            in_valid         = 1'b1;
            in_eow           = 1'b1;
            in_lane_valid    = '0;
            in_lane_valid[0] = 1'b1;
            in_x             = '0;
            in_y             = '0;
            in_x[0]          = COORD_W'(x);
            in_y[0]          = COORD_W'(y);
            while (!in_ready)
                @(negedge clk);
            @(posedge clk);
            @(negedge clk);
            drive_idle();
        end
    endtask

    initial begin
        integer recover_cycles;
        integer timeout;
        integer words;

        status_clear = 1'b0;
        frame_ready  = 1'b1;
        out_ready    = 1'b1;
        drive_idle();

        repeat (4) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;
        wait (init_done);

        // Freeze a nonempty frame and inject one impossible storage ownership
        // conflict while its summaries are being built.
        send_single_eow(3, 5);
        wait (dut.state_q == ST_BUILD);
        @(negedge clk);
        force dut.leaf_access_conflict = 1'b1;
        @(posedge clk);
        @(negedge clk);
        release dut.leaf_access_conflict;

        wait (dut.state_q == ST_RECOVER);
        if (!source_protocol_error)
            $fatal(1, "injected storage conflict did not set sticky status");

        // Clear only the user-visible sticky bit during recovery.  The private
        // frame_error_q must still keep the bank quarantined through all rows.
        status_clear = 1'b1;
        @(posedge clk);
        @(negedge clk);
        status_clear = 1'b0;

        recover_cycles = 0;
        while (!frame_done && (recover_cycles < 100)) begin
            if (frame_valid || out_valid)
                $fatal(1, "corrupt pre-metadata frame became externally visible");
            @(negedge clk);
            recover_cycles = recover_cycles + 1;
        end
        if (!frame_done || (completed_frame_id != 32'd0))
            $fatal(1, "recovery did not complete faulty frame");
        if (recover_cycles < 15)
            $fatal(1, "status_clear released recovery too early: %0d cycles",
                   recover_cycles);
        if ((last_payload_words != 0) || (last_send_cycles != 0))
            $fatal(1, "faulty pre-metadata frame emitted payload metrics");
        if (source_protocol_error)
            $fatal(1, "status_clear did not clear visible sticky status");

        // The alternate capture bank and frame sequencing must still work.
        // Bottom-right produces 16'h8000 at every radix-16 level.
        send_single_eow(63, 63);
        timeout = 0;
        while (!frame_valid && (timeout < 200)) begin
            @(negedge clk);
            timeout = timeout + 1;
        end
        if (!frame_valid || !frame_nonempty || (frame_id != 32'd1))
            $fatal(1, "post-recovery metadata mismatch");

        words = 0;
        timeout = 0;
        while (!frame_done && (timeout < 200)) begin
            @(negedge clk);
            timeout = timeout + 1;
            if (out_valid && out_ready) begin
                if ((out_data != 16'h8000) ||
                    (out_last != (words == DEPTH-1)))
                    $fatal(1, "post-recovery payload[%0d]=%h last=%0b",
                           words, out_data, out_last);
                words = words + 1;
            end
        end

        if (!frame_done || (completed_frame_id != 32'd1) ||
            (words != DEPTH) || (last_occurrences != 1) ||
            (last_unique_pixels != 1) ||
            (last_payload_words != DEPTH) || source_protocol_error)
            $fatal(1, "post-recovery clean frame failed words=%0d", words);

        $display("ALL READOUT FRAME-RECOVERY TESTS PASSED recovery_cycles=%0d",
                 recover_cycles);
        $finish;
    end

    initial begin
        #1000000;
        $fatal(1, "readout frame-recovery timeout");
    end

endmodule
