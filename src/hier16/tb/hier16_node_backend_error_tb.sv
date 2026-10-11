`timescale 1ns/1ps

// Focused provider-tag and stale-response drain tests.  Correct summary/leaf
// providers never create these conditions; this TB proves the synthesizable
// safety path cannot leave the sole request slot permanently occupied.
module hier16_node_backend_error_tb;

    localparam integer DEPTH   = 3;
    localparam integer LEVEL_W = $clog2(DEPTH);
    localparam integer INDEX_W = 4*(DEPTH-1);

    logic clk = 1'b0;
    logic rst_n = 1'b0;
    always #5 clk = ~clk;

    logic enable;
    logic frozen_frame;
    logic node_req_valid;
    logic node_req_ready;
    logic [LEVEL_W-1:0] node_req_level;
    logic [INDEX_W-1:0] node_req_index;
    logic node_rsp_valid;
    logic node_rsp_ready;
    logic [15:0] node_rsp_mask;

    logic summary_req_valid;
    logic summary_req_ready;
    logic [LEVEL_W-1:0] summary_req_level;
    logic [INDEX_W-1:0] summary_req_index;
    logic summary_rsp_valid;
    logic summary_rsp_ready;
    logic [15:0] summary_rsp_data;

    logic leaf_req_valid;
    logic leaf_req_frame;
    logic [INDEX_W-1:0] leaf_req_index;
    logic [15:0] leaf_rsp_data;
    logic protocol_error;

    hier16_node_backend #(
        .DEPTH            (DEPTH),
        .CHECK_ASSERTIONS (0)
    ) dut (
        .clk               (clk),
        .rst_n             (rst_n),
        .enable            (enable),
        .frozen_frame      (frozen_frame),
        .node_req_valid    (node_req_valid),
        .node_req_ready    (node_req_ready),
        .node_req_level    (node_req_level),
        .node_req_index    (node_req_index),
        .node_rsp_valid    (node_rsp_valid),
        .node_rsp_ready    (node_rsp_ready),
        .node_rsp_mask     (node_rsp_mask),
        .summary_req_valid (summary_req_valid),
        .summary_req_ready (summary_req_ready),
        .summary_req_level (summary_req_level),
        .summary_req_index (summary_req_index),
        .summary_rsp_valid (summary_rsp_valid),
        .summary_rsp_ready (summary_rsp_ready),
        .summary_rsp_data  (summary_rsp_data),
        .leaf_req_valid    (leaf_req_valid),
        .leaf_req_frame    (leaf_req_frame),
        .leaf_req_index    (leaf_req_index),
        .leaf_rsp_data     (leaf_rsp_data),
        .protocol_error    (protocol_error)
    );

    task automatic send_request(
        input logic [LEVEL_W-1:0] level,
        input logic [INDEX_W-1:0] index
    );
        begin
            @(negedge clk);
            node_req_level = level;
            node_req_index = index;
            node_req_valid = 1'b1;
            while (!node_req_ready)
                @(negedge clk);
            @(posedge clk);
            @(negedge clk);
            node_req_valid = 1'b0;
        end
    endtask

    initial begin
        enable            = 1'b1;
        frozen_frame      = 1'b1;
        node_req_valid    = 1'b0;
        node_req_level    = '0;
        node_req_index    = '0;
        node_rsp_ready    = 1'b0;
        summary_req_ready = 1'b1;
        summary_rsp_valid = 1'b0;
        summary_rsp_data  = 16'h5a5a;
        leaf_rsp_data     = 16'ha55a;

        repeat (3) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;

        // Legal summary request/response control case.
        send_request(LEVEL_W'(0), INDEX_W'(3));
        @(negedge clk);
        summary_rsp_valid = 1'b1;
        node_rsp_ready    = 1'b1;
        #1;
        if (!node_rsp_valid || !summary_rsp_ready ||
            (node_rsp_mask != 16'h5a5a) || protocol_error)
            $fatal(1, "legal summary response failed");
        @(posedge clk);
        @(negedge clk);
        summary_rsp_valid = 1'b0;
        node_rsp_ready    = 1'b0;

        // A provider response with no outstanding request is diagnosed and
        // drained in one handshake.  Once the provider drops valid, a new
        // request must be accepted without reset.
        summary_rsp_valid = 1'b1;
        #1;
        if (!summary_rsp_ready || !protocol_error || node_rsp_valid)
            $fatal(1, "stale summary response was not drained");
        @(posedge clk);
        @(negedge clk);
        summary_rsp_valid = 1'b0;
        #1;
        if (protocol_error)
            $fatal(1, "backend error indication did not clear with condition");

        // Launch a leaf request, then illegally assert a summary response at
        // the same time that the selected leaf response is live and stalled.
        send_request(LEVEL_W'(DEPTH-1), INDEX_W'(7));
        @(negedge clk);
        summary_rsp_valid = 1'b1;
        node_rsp_ready    = 1'b0;
        #1;
        if (!node_rsp_valid || (node_rsp_mask != 16'ha55a) ||
            !summary_rsp_ready || !protocol_error)
            $fatal(1, "dual-provider response handling failed");

        // The unselected summary response drains even though the selected
        // leaf is stalled.  Then the leaf can complete normally.
        @(posedge clk);
        @(negedge clk);
        summary_rsp_valid = 1'b0;
        node_rsp_ready    = 1'b1;
        #1;
        if (!node_rsp_valid || (node_rsp_mask != 16'ha55a) || protocol_error)
            $fatal(1, "selected leaf did not survive stale-response drain");
        @(posedge clk);
        @(negedge clk);
        node_rsp_ready = 1'b0;

        // Prove the request slot was recovered, not merely the visible valid.
        send_request(LEVEL_W'(0), INDEX_W'(9));
        @(negedge clk);
        summary_rsp_data  = 16'h0f0f;
        summary_rsp_valid = 1'b1;
        node_rsp_ready    = 1'b1;
        #1;
        if (!node_rsp_valid || (node_rsp_mask != 16'h0f0f) || protocol_error)
            $fatal(1, "request slot did not recover after provider fault");
        @(posedge clk);

        $display("ALL NODE-BACKEND ERROR-RECOVERY TESTS PASSED");
        $finish;
    end

    initial begin
        #100000;
        $fatal(1, "node-backend error-recovery timeout");
    end

endmodule
