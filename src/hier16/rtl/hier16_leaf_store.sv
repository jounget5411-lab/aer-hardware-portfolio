`timescale 1ns/1ps

// Two frame banks x sixteen spatial banks of 16-bit leaf occupancy words.
// leaf_index is a radix-16 path. Its low digit selects the spatial bank and
// the remaining digits select the row within that bank.
//
// access_conflict is a combinational aggregate of all spatial-bank conflicts
// plus a global same-frame scan/leaf collision. On that illegal collision the
// destructive leaf request has priority and the scan request is suppressed.
module hier16_leaf_store #(
    parameter integer DEPTH = 3
) (
    input  logic clk,
    input  logic rst_n,

    input  logic                         capture_enable,
    input  logic [15:0]                  set_valid,
    output logic [15:0]                  set_ready,
    input  logic [15:0]                  set_frame,
    input  logic [15:0][4*(DEPTH-2)-1:0] set_row,
    input  logic [15:0][15:0]            set_mask,
    output logic [1:0]                   set_pending_frame,

    input  logic                         scan_req_valid,
    input  logic                         scan_frame,
    input  logic [4*(DEPTH-2)-1:0]       scan_row,
    output logic                         scan_rsp_valid,
    output logic [4*(DEPTH-2)-1:0]       scan_rsp_row,
    output logic [15:0][15:0]            scan_rsp_data,

    input  logic                         leaf_req_valid,
    input  logic                         leaf_frame,
    input  logic [4*(DEPTH-1)-1:0]       leaf_index,
    output logic [15:0]                  leaf_rsp_data,

    input  logic                         scrub_valid,
    input  logic                         scrub_both,
    input  logic                         scrub_frame,
    input  logic [4*(DEPTH-2)-1:0]       scrub_row,

    output logic                         access_conflict
);

    localparam integer ROW_W = 4*(DEPTH-2);

    logic [15:0][15:0] bank_scan_data;
    logic [15:0][15:0] bank_leaf_data;
    logic [15:0][1:0]  bank_pending;
    logic [15:0]       bank_set_valid;
    logic [15:0]       bank_set_ready;
    logic [15:0]       bank_access_conflict;

    logic [3:0]        leaf_bank_q;
    logic [ROW_W-1:0] leaf_row;
    logic             scan_leaf_same_frame;
    logic             scan_issue;

    assign leaf_row = leaf_index >> 4;

    // A same-frame global scan and destructive leaf request cannot both use
    // every selected physical RAM correctly. Leaf has priority and the scan
    // response is suppressed; access_conflict tells the controller to recover.
    assign scan_leaf_same_frame = scan_req_valid && leaf_req_valid &&
                                  (scan_frame == leaf_frame);
    assign scan_issue = scan_req_valid && !scan_leaf_same_frame;

    always_comb begin
        set_pending_frame = 2'b00;
        for (integer i = 0; i < 16; i = i + 1)
            set_pending_frame |= bank_pending[i];
    end

    // A leaf command accesses only one spatial RAM, but frame ownership is
    // global. Block same-frame capture updates in all 16 spatial banks so a
    // sender can never race capture elsewhere in the frozen frame.
    always_comb begin
        bank_set_valid = '0;
        set_ready      = '0;

        for (integer i = 0; i < 16; i = i + 1) begin
            if (!(leaf_req_valid && (leaf_frame == set_frame[i]))) begin
                bank_set_valid[i] = set_valid[i];
                set_ready[i]      = bank_set_ready[i];
            end
        end
    end

    always_comb begin
        for (integer i = 0; i < 16; i = i + 1)
            scan_rsp_data[i] = bank_scan_data[i];
        leaf_rsp_data = bank_leaf_data[leaf_bank_q];
    end

    assign access_conflict = scan_leaf_same_frame ||
                             (|bank_access_conflict);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            scan_rsp_valid <= 1'b0;
            scan_rsp_row   <= '0;
            leaf_bank_q    <= 4'd0;
        end
        else begin
            scan_rsp_valid <= scan_issue;
            if (scan_issue)
                scan_rsp_row <= scan_row;
            if (leaf_req_valid)
                leaf_bank_q <= leaf_index[3:0];
        end
    end

    generate
        for (genvar b = 0; b < 16; b = b + 1) begin : g_spatial_bank
            hier16_leaf_spatial_bank #(
                .ROW_W (ROW_W)
            ) u_bank (
                .clk               (clk),
                .rst_n             (rst_n),
                .capture_enable    (capture_enable),
                .set_valid         (bank_set_valid[b]),
                .set_ready         (bank_set_ready[b]),
                .set_frame         (set_frame[b]),
                .set_row           (set_row[b]),
                .set_mask          (set_mask[b]),
                .set_pending_frame (bank_pending[b]),
                .scan_req_valid    (scan_issue),
                .scan_frame        (scan_frame),
                .scan_row          (scan_row),
                .scan_data         (bank_scan_data[b]),
                .leaf_req_valid    (leaf_req_valid &&
                                    (leaf_index[3:0] == b[3:0])),
                .leaf_frame        (leaf_frame),
                .leaf_row          (leaf_row),
                .leaf_data         (bank_leaf_data[b]),
                .scrub_valid       (scrub_valid),
                .scrub_both        (scrub_both),
                .scrub_frame       (scrub_frame),
                .scrub_row         (scrub_row),
                .access_conflict   (bank_access_conflict[b])
            );
        end
    endgenerate

    // synthesis translate_off
    initial begin
        if (DEPTH < 3 || DEPTH > 5)
            $fatal(1, "hier16_leaf_store: supported DEPTH is 3..5");
    end

    always_ff @(posedge clk) begin
        if (rst_n && scan_leaf_same_frame)
            $error("hier16_leaf_store: same-frame scan and leaf requests collided");
    end
    // synthesis translate_on

endmodule
