`timescale 1ns/1ps

// Focused malformed-packet and resynchronization tests for the independent
// DFS receiver.  The normal end-to-end regression supplies only valid source
// streams, so packet-boundary recovery is exercised here explicitly.
module hier16_dfs_decoder_error_tb;

    localparam integer DEPTH   = 3;
    localparam integer INDEX_W = 4*(DEPTH-1);

    logic clk = 1'b0;
    logic rst_n = 1'b0;
    always #5 clk = ~clk;

    logic        frame_valid;
    logic        frame_ready;
    logic        frame_nonempty;
    logic [31:0] frame_id;
    logic        stream_valid;
    logic        stream_ready;
    logic [15:0] stream_data;
    logic        stream_last;
    logic        leaf_valid;
    logic        leaf_ready;
    logic [INDEX_W-1:0] leaf_index;
    logic [15:0] leaf_mask;
    logic        leaf_last;
    logic [31:0] leaf_frame_id;
    logic        frame_done;
    logic [31:0] frame_done_id;
    logic        protocol_error;

    hier16_dfs_decoder #(
        .DEPTH (DEPTH)
    ) dut (
        .clk             (clk),
        .rst_n           (rst_n),
        .frame_valid     (frame_valid),
        .frame_ready     (frame_ready),
        .frame_nonempty  (frame_nonempty),
        .frame_id        (frame_id),
        .stream_valid    (stream_valid),
        .stream_ready    (stream_ready),
        .stream_data     (stream_data),
        .stream_last     (stream_last),
        .leaf_valid      (leaf_valid),
        .leaf_ready      (leaf_ready),
        .leaf_index      (leaf_index),
        .leaf_mask       (leaf_mask),
        .leaf_last       (leaf_last),
        .leaf_frame_id   (leaf_frame_id),
        .frame_done      (frame_done),
        .frame_done_id   (frame_done_id),
        .protocol_error  (protocol_error)
    );

    task automatic apply_reset;
        begin
            @(negedge clk);
            rst_n          = 1'b0;
            frame_valid    = 1'b0;
            frame_nonempty = 1'b0;
            frame_id       = 32'd0;
            stream_valid   = 1'b0;
            stream_data    = 16'h0000;
            stream_last    = 1'b0;
            leaf_ready     = 1'b1;
            repeat (3) @(posedge clk);
            @(negedge clk);
            rst_n = 1'b1;
            #1;
            if (!frame_ready)
                $fatal(1, "decoder not ready after reset");
        end
    endtask

    task automatic send_metadata(
        input logic [31:0] id,
        input logic nonempty
    );
        begin
            @(negedge clk);
            frame_id       = id;
            frame_nonempty = nonempty;
            frame_valid    = 1'b1;
            while (!frame_ready)
                @(negedge clk);
            @(posedge clk);
            @(negedge clk);
            frame_valid = 1'b0;
        end
    endtask

    task automatic send_word(
        input logic [15:0] data,
        input logic last
    );
        begin
            @(negedge clk);
            stream_data  = data;
            stream_last  = last;
            stream_valid = 1'b1;
            while (!stream_ready)
                @(negedge clk);
            @(posedge clk);
            @(negedge clk);
            stream_valid = 1'b0;
            stream_last  = 1'b0;
            stream_data  = 16'h0000;
        end
    endtask

    task automatic accept_expected_leaf(
        input logic [31:0] expected_id,
        input logic [INDEX_W-1:0] expected_index,
        input logic [15:0] expected_mask
    );
        begin
            #1;
            if (!leaf_valid || !leaf_last ||
                (leaf_frame_id != expected_id) ||
                (leaf_index != expected_index) ||
                (leaf_mask != expected_mask))
                $fatal(1,
                    "leaf mismatch valid=%0b last=%0b id=%0d index=%0h mask=%0h",
                    leaf_valid, leaf_last, leaf_frame_id, leaf_index, leaf_mask);

            leaf_ready = 1'b1;
            @(posedge clk);
            @(negedge clk);
            #1;
            if (!frame_done || (frame_done_id != expected_id))
                $fatal(1, "missing frame_done after leaf id=%0d", expected_id);
        end
    endtask

    initial begin
        frame_valid    = 1'b0;
        frame_nonempty = 1'b0;
        frame_id       = 32'd0;
        stream_valid   = 1'b0;
        stream_data    = 16'h0000;
        stream_last    = 1'b0;
        leaf_ready     = 1'b1;

        // Valid one-path frame is the control case.
        apply_reset();
        send_metadata(32'd1, 1'b1);
        send_word(16'h0001, 1'b0);
        send_word(16'h0001, 1'b0);
        leaf_ready = 1'b0;
        send_word(16'h0005, 1'b1);
        accept_expected_leaf(32'd1, INDEX_W'(0), 16'h0005);
        if (protocol_error)
            $fatal(1, "valid control frame raised protocol_error");

        // Early last on an internal root aborts immediately and reopens the
        // metadata boundary.  No leaf can be reconstructed from this prefix.
        apply_reset();
        send_metadata(32'd2, 1'b1);
        send_word(16'h0003, 1'b1);
        #1;
        if (!protocol_error || !frame_done || (frame_done_id != 32'd2) ||
            leaf_valid || !frame_ready)
            $fatal(1, "internal early-last recovery failed");

        // Sticky error status does not prevent a clean metadata resync.
        send_metadata(32'd3, 1'b0);
        #1;
        if (!frame_done || (frame_done_id != 32'd3) || !protocol_error)
            $fatal(1, "empty-frame resync after early last failed");

        // If early last arrives on a valid leaf, preserve that leaf as the
        // final available decoded beat and discard the unreceived siblings.
        apply_reset();
        send_metadata(32'd4, 1'b1);
        send_word(16'h0003, 1'b0); // root child 0 and 1
        send_word(16'h0001, 1'b0); // descend through root child 0
        leaf_ready = 1'b0;
        send_word(16'h0002, 1'b1); // root child 1 is still pending
        #1;
        if (!protocol_error)
            $fatal(1, "leaf early-last did not raise protocol_error");
        accept_expected_leaf(32'd4, INDEX_W'(0), 16'h0002);
        #1;
        if (!frame_ready)
            $fatal(1, "decoder did not resynchronize after early leaf last");

        // Missing last on the structurally final leaf finishes by the local
        // DFS state while reporting the malformed physical boundary.
        apply_reset();
        send_metadata(32'd5, 1'b1);
        send_word(16'h0001, 1'b0);
        send_word(16'h0001, 1'b0);
        leaf_ready = 1'b0;
        send_word(16'h0008, 1'b0);
        #1;
        if (!protocol_error)
            $fatal(1, "missing last did not raise protocol_error");
        accept_expected_leaf(32'd5, INDEX_W'(0), 16'h0008);

        // A zero internal word cannot describe an active subtree.  Abort and
        // allow the next metadata frame instead of waiting indefinitely.
        apply_reset();
        send_metadata(32'd6, 1'b1);
        send_word(16'h0000, 1'b1);
        #1;
        if (!protocol_error || !frame_done || (frame_done_id != 32'd6) ||
            leaf_valid || !frame_ready)
            $fatal(1, "zero-node recovery failed");

        $display("ALL DECODER ERROR-RECOVERY TESTS PASSED");
        $finish;
    end

    initial begin
        #100000;
        $fatal(1, "decoder error-recovery timeout");
    end

endmodule
