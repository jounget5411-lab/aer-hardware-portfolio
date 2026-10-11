`timescale 1ns/1ps

// End-to-end radix-16 occupancy readout system.
//
//   atomic coordinate batches
//       -> batch FIFO / 16-bank event router
//       -> ping-pong 4x4 leaf occupancy memories
//       -> frozen-bank streaming summary builder
//       -> radix-16 DFS encoder
//
// Input ordering is preserved between accepted batches and discarded within
// one batch, where coordinates are a set.  An accepted in_eow batch includes
// all of its lanes in the closing window.  A second EOW is backpressured until
// the first frozen bank has completed build/send/recovery; non-EOW capture may
// continue into the other bank.
module hier16_readout_system #(
    parameter integer DEPTH            = 3,
    parameter integer LANES            = 16,
    parameter integer BATCH_FIFO_DEPTH = 8,
    parameter integer ENABLE_METRICS   = 1,
    parameter integer ENABLE_STALLED_PAYLOAD_CHECK = 1
) (
    input  logic clk,
    input  logic rst_n,
    input  logic status_clear,

    input  logic                          in_valid,
    output logic                          in_ready,
    input  logic [LANES-1:0]              in_lane_valid,
    input  logic [LANES-1:0][2*DEPTH-1:0] in_x,
    input  logic [LANES-1:0][2*DEPTH-1:0] in_y,
    input  logic                          in_eow,

    // Explicit frame metadata precedes the first payload word.  Empty frames
    // have frame_nonempty=0 and no payload words.
    output logic        frame_valid,
    input  logic        frame_ready,
    output logic        frame_nonempty,
    output logic [31:0] frame_id,

    output logic [15:0] out_data,
    output logic        out_valid,
    input  logic        out_ready,
    output logic        out_last,

    output logic        init_done,
    output logic        service_busy,
    output logic        frame_accepted,
    output logic [31:0] accepted_frame_id,
    output logic        frame_done,
    output logic [31:0] completed_frame_id,
    output logic        input_backpressure_seen,
    output logic        source_protocol_error,

    // Metrics latched when frame_done pulses.  Metadata sideband cycles are
    // explicit and are included in service cycles, not payload words.
    output logic [31:0] last_occurrences,
    output logic [31:0] last_unique_pixels,
    output logic [31:0] last_build_cycles,
    output logic [31:0] last_send_cycles,
    output logic [31:0] last_payload_words,
    output logic [31:0] last_service_cycles
);

    localparam integer LEVEL_W = (DEPTH > 1) ? $clog2(DEPTH) : 1;
    localparam integer INDEX_W = 4*(DEPTH-1);
    localparam integer ROW_W   = 4*(DEPTH-2);
    localparam integer ROWS    = 1 << ROW_W;
    localparam integer DIR_GROUPS = ROWS/16;

    typedef enum logic [3:0] {
        ST_INIT,
        ST_IDLE,
        ST_WAIT_EOW,
        ST_WAIT_PIPE,
        ST_BUILD,
        ST_META,
        ST_START,
        ST_SEND,
        ST_RECOVER
    } service_state_t;

    service_state_t state_q;

    logic capture_frame_q;
    logic frozen_frame_q;
    logic frozen_nonempty_q;
    logic [31:0] frozen_frame_id_q;
    logic [31:0] next_frame_id_q;
    logic [1:0] bank_nonempty_q;
    logic [31:0] bank_occurrences_q [0:1];

    logic [ROW_W-1:0] scrub_row_q;
    logic scrub_valid;
    logic scrub_both;
    logic scrub_frame;

    logic fifo_in_valid;
    logic fifo_in_ready;
    logic fifo_out_valid;
    logic fifo_out_ready;
    logic fifo_out_frame;
    logic fifo_out_eow;
    logic [LANES-1:0] fifo_out_lane_valid;
    logic [LANES-1:0][2*DEPTH-1:0] fifo_out_x;
    logic [LANES-1:0][2*DEPTH-1:0] fifo_out_y;

    logic router_in_ready;
    logic [15:0] router_set_valid;
    logic [15:0] router_set_ready;
    logic [15:0] router_set_frame;
    logic [15:0][ROW_W-1:0] router_set_row;
    logic [15:0][15:0] router_set_mask;
    logic router_batch_done;
    logic router_done_eow;
    logic router_done_frame;

    logic [1:0] leaf_set_pending_frame;
    logic leaf_capture_enable;
    logic leaf_access_conflict;

    logic [DIR_GROUPS-1:0] dirty_groups;
    logic dirty_clear_valid;
    logic dirty_access_conflict;
    logic directory_nonempty_mismatch;

    logic builder_start_valid;
    logic builder_start_ready;
    logic builder_busy;
    logic builder_done;
    logic builder_root_nonempty;
    logic builder_scan_req_valid;
    logic builder_scan_req_ready;
    logic builder_scan_req_frame;
    logic [ROW_W-1:0] builder_scan_req_row;
    logic builder_scan_rsp_valid;
    logic [ROW_W-1:0] builder_scan_rsp_row;
    logic [15:0][15:0] builder_scan_rsp_data;
    logic [DEPTH-2:0] summary_wr_valid;
    logic [DEPTH-2:0][INDEX_W-1:0] summary_wr_index;
    logic [DEPTH-2:0][15:0] summary_wr_data;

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

    logic encoder_start_valid;
    logic encoder_start_ready;
    logic encoder_busy;
    logic encoder_done;
    logic encoder_protocol_error;
    logic backend_protocol_error;
    logic node_req_valid;
    logic node_req_ready;
    logic [LEVEL_W-1:0] node_req_level;
    logic [INDEX_W-1:0] node_req_index;
    logic node_rsp_valid;
    logic node_rsp_ready;
    logic [15:0] node_rsp_mask;

    logic input_fire;
    logic frame_meta_fire;
    logic builder_start_fire;
    logic encoder_start_fire;
    logic out_fire;
    logic input_has_event;
    logic [31:0] input_lane_count;
    logic [8:0] scan_pixel_count;
    logic [4:0] scan_bank_count [0:15];
    logic [5:0] scan_pair_count [0:7];
    logic [6:0] scan_quad_count [0:3];
    logic [7:0] scan_oct_count  [0:1];

    logic eow_drained_q;
    logic frame_error_q;

    // The input contract requires the complete atomic beat to remain stable
    // after valid is presented until it is accepted.  These shadows implement
    // a synthesizable protocol check; a violation is externally visible but
    // does not taint the frozen frame because the changed beat was not accepted.
    logic                          input_stalled_q;
    logic                          stalled_input_eow_q;
    logic [LANES-1:0]              stalled_input_lane_valid_q;
    logic [LANES-1:0][2*DEPTH-1:0] stalled_input_x_q;
    logic [LANES-1:0][2*DEPTH-1:0] stalled_input_y_q;
    logic                          input_stall_violation;

    logic eow_tag_mismatch;
    logic builder_root_mismatch;
    logic active_encoder_error;
    logic active_backend_error;
    logic frame_error_event;
    logic frame_error_effective;

    logic [31:0] current_occurrences_q;
    logic [31:0] current_unique_q;
    logic [31:0] current_build_cycles_q;
    logic [31:0] current_send_cycles_q;
    logic [31:0] current_payload_words_q;
    logic [31:0] current_service_cycles_q;

    // Balanced 16-bit population count used only by the observability metric.
    // Keeping the structure explicit avoids synthesizing the former 256-term
    // serial accumulator on the builder-response timing path.
    function automatic logic [4:0] popcount16(input logic [15:0] value);
        logic [1:0] pair [0:7];
        logic [2:0] quad [0:3];
        logic [3:0] octet [0:1];
        begin
            for (integer i = 0; i < 8; i = i + 1)
                pair[i] = {1'b0, value[2*i]} +
                          {1'b0, value[2*i+1]};
            for (integer i = 0; i < 4; i = i + 1)
                quad[i] = {1'b0, pair[2*i]} +
                          {1'b0, pair[2*i+1]};
            for (integer i = 0; i < 2; i = i + 1)
                octet[i] = {1'b0, quad[2*i]} +
                           {1'b0, quad[2*i+1]};
            popcount16 = {1'b0, octet[0]} + {1'b0, octet[1]};
        end
    endfunction

    assign input_has_event = |in_lane_valid;
    generate
        if (ENABLE_METRICS) begin : g_metric_comb
            always_comb begin
                input_lane_count = 32'd0;
                for (integer lane = 0; lane < LANES; lane = lane + 1)
                    input_lane_count = input_lane_count + in_lane_valid[lane];
            end

            always_comb begin
                for (integer bank = 0; bank < 16; bank = bank + 1)
                    scan_bank_count[bank] =
                        popcount16(builder_scan_rsp_data[bank]);
                for (integer pair = 0; pair < 8; pair = pair + 1)
                    scan_pair_count[pair] =
                        {1'b0, scan_bank_count[2*pair]} +
                        {1'b0, scan_bank_count[2*pair+1]};
                for (integer quad = 0; quad < 4; quad = quad + 1)
                    scan_quad_count[quad] =
                        {1'b0, scan_pair_count[2*quad]} +
                        {1'b0, scan_pair_count[2*quad+1]};
                for (integer octet = 0; octet < 2; octet = octet + 1)
                    scan_oct_count[octet] =
                        {1'b0, scan_quad_count[2*octet]} +
                        {1'b0, scan_quad_count[2*octet+1]};
                scan_pixel_count = {1'b0, scan_oct_count[0]} +
                                   {1'b0, scan_oct_count[1]};
            end
        end
        else begin : g_no_metric_comb
            assign input_lane_count = 32'd0;
            assign scan_pixel_count = 9'd0;
            for (genvar bank = 0; bank < 16; bank = bank + 1)
                assign scan_bank_count[bank] = 5'd0;
            for (genvar pair = 0; pair < 8; pair = pair + 1)
                assign scan_pair_count[pair] = 6'd0;
            for (genvar quad = 0; quad < 4; quad = quad + 1)
                assign scan_quad_count[quad] = 7'd0;
            for (genvar octet = 0; octet < 2; octet = octet + 1)
                assign scan_oct_count[octet] = 8'd0;
        end
    endgenerate

    // An EOW reserves the other frame bank immediately at the input
    // handshake.  Normal event batches may continue while service is active.
    assign in_ready = init_done && fifo_in_ready &&
                      (!in_eow || (state_q == ST_IDLE));
    assign input_fire = in_valid && in_ready;
    assign fifo_in_valid = in_valid && init_done &&
                           (!in_eow || (state_q == ST_IDLE));

    generate
        if (ENABLE_STALLED_PAYLOAD_CHECK) begin : g_stalled_payload_check
            assign input_stall_violation = input_stalled_q &&
                (!in_valid ||
                 (in_eow        != stalled_input_eow_q) ||
                 (in_lane_valid != stalled_input_lane_valid_q) ||
                 (in_x          != stalled_input_x_q) ||
                 (in_y          != stalled_input_y_q));

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    stalled_input_eow_q        <= 1'b0;
                    stalled_input_lane_valid_q <= '0;
                    stalled_input_x_q          <= '0;
                    stalled_input_y_q          <= '0;
                end
                else if (!input_stalled_q && in_valid && !in_ready) begin
                    stalled_input_eow_q        <= in_eow;
                    stalled_input_lane_valid_q <= in_lane_valid;
                    stalled_input_x_q          <= in_x;
                    stalled_input_y_q          <= in_y;
                end
            end
        end
        else begin : g_basic_valid_hold_check
            // Core PPA build keeps the cheap valid-withdrawal check while
            // omitting the wide coordinate/mask shadow and comparator.
            assign input_stall_violation = input_stalled_q && !in_valid;
        end
    endgenerate

    // Frame-local faults are independent of the externally visible sticky
    // status.  status_clear must never make an unsafe frame bank reusable.
    assign eow_tag_mismatch = (state_q == ST_WAIT_EOW) &&
                              router_batch_done && router_done_eow &&
                              (router_done_frame != frozen_frame_q);
    assign builder_root_mismatch = (state_q == ST_BUILD) && builder_done &&
                                   (builder_root_nonempty !=
                                    frozen_nonempty_q);
    assign directory_nonempty_mismatch =
        (state_q == ST_WAIT_PIPE) && eow_drained_q &&
        !leaf_set_pending_frame[frozen_frame_q] &&
        ((|dirty_groups) != frozen_nonempty_q);
    assign active_encoder_error = (state_q == ST_SEND) &&
                                  encoder_protocol_error;
    assign active_backend_error = ((state_q == ST_START) ||
                                   (state_q == ST_SEND)) &&
                                  backend_protocol_error;
    assign frame_error_event = eow_tag_mismatch || builder_root_mismatch ||
                               directory_nonempty_mismatch ||
                               leaf_access_conflict || dirty_access_conflict ||
                               active_encoder_error || active_backend_error;
    assign frame_error_effective = frame_error_q || frame_error_event;

    hier16_batch_fifo #(
        .DEPTH      (DEPTH),
        .LANES      (LANES),
        .FIFO_DEPTH (BATCH_FIFO_DEPTH)
    ) u_batch_fifo (
        .clk            (clk),
        .rst_n          (rst_n),
        .in_valid       (fifo_in_valid),
        .in_ready       (fifo_in_ready),
        .in_frame       (capture_frame_q),
        .in_eow         (in_eow),
        .in_lane_valid  (in_lane_valid),
        .in_x           (in_x),
        .in_y           (in_y),
        .out_valid      (fifo_out_valid),
        .out_ready      (fifo_out_ready),
        .out_frame      (fifo_out_frame),
        .out_eow        (fifo_out_eow),
        .out_lane_valid (fifo_out_lane_valid),
        .out_x          (fifo_out_x),
        .out_y          (fifo_out_y)
    );

    assign fifo_out_ready = router_in_ready;

    hier16_event_router #(
        .DEPTH (DEPTH),
        .LANES (LANES)
    ) u_event_router (
        .clk           (clk),
        .rst_n         (rst_n),
        .in_valid      (fifo_out_valid),
        .in_ready      (router_in_ready),
        .in_frame      (fifo_out_frame),
        .in_eow        (fifo_out_eow),
        .in_lane_valid (fifo_out_lane_valid),
        .in_x          (fifo_out_x),
        .in_y          (fifo_out_y),
        .set_valid     (router_set_valid),
        .set_ready     (router_set_ready),
        .set_frame     (router_set_frame),
        .set_row       (router_set_row),
        .set_mask      (router_set_mask),
        .batch_done    (router_batch_done),
        .done_eow      (router_done_eow),
        .done_frame    (router_done_frame)
    );

    assign leaf_capture_enable = init_done;

    hier16_leaf_store #(
        .DEPTH (DEPTH)
    ) u_leaf_store (
        .clk               (clk),
        .rst_n             (rst_n),
        .capture_enable    (leaf_capture_enable),
        .set_valid         (router_set_valid),
        .set_ready         (router_set_ready),
        .set_frame         (router_set_frame),
        .set_row           (router_set_row),
        .set_mask          (router_set_mask),
        .set_pending_frame (leaf_set_pending_frame),
        .access_conflict   (leaf_access_conflict),
        .scan_req_valid    (builder_scan_req_valid &&
                            builder_scan_req_ready),
        .scan_frame        (builder_scan_req_frame),
        .scan_row          (builder_scan_req_row),
        .scan_rsp_valid    (builder_scan_rsp_valid),
        .scan_rsp_row      (builder_scan_rsp_row),
        .scan_rsp_data     (builder_scan_rsp_data),
        .leaf_req_valid    (leaf_req_valid),
        .leaf_frame        (leaf_req_frame),
        .leaf_index        (leaf_req_index),
        .leaf_rsp_data     (leaf_rsp_data),
        .scrub_valid       (scrub_valid),
        .scrub_both        (scrub_both),
        .scrub_frame       (scrub_frame),
        .scrub_row         (scrub_row_q)
    );

    // A 16-row coarse directory makes the post-window builder proportional
    // to occupied spatial groups instead of forcing a full leaf-store scan on
    // every sparse frame.  Directory ownership follows the same frame tags as
    // the leaf updates and is released only when the leaf bank is safe.
    assign dirty_clear_valid =
        ((state_q == ST_SEND) && encoder_done) ||
        ((state_q == ST_RECOVER) && !leaf_access_conflict &&
         (scrub_row_q == ROW_W'(ROWS-1)));

    hier16_dirty_directory #(
        .DEPTH (DEPTH)
    ) u_dirty_directory (
        .clk             (clk),
        .rst_n           (rst_n),
        .set_valid       (router_set_valid),
        .set_ready       (router_set_ready),
        .set_frame       (router_set_frame),
        .set_row         (router_set_row),
        .clear_valid     (dirty_clear_valid),
        .clear_frame     (frozen_frame_q),
        .query_frame     (frozen_frame_q),
        .query_groups    (dirty_groups),
        .access_conflict (dirty_access_conflict)
    );

    assign builder_scan_req_ready = (state_q == ST_BUILD);
    assign builder_start_valid = (state_q == ST_WAIT_PIPE) &&
                                 eow_drained_q &&
                                 !leaf_set_pending_frame[frozen_frame_q] &&
                                 frozen_nonempty_q;
    assign builder_start_fire = builder_start_valid && builder_start_ready;

    hier16_tree_builder #(
        .DEPTH (DEPTH)
    ) u_tree_builder (
        .clk                 (clk),
        .rst_n               (rst_n),
        .start_valid         (builder_start_valid),
        .start_ready         (builder_start_ready),
        .start_frame         (frozen_frame_q),
        .start_dirty_groups  (dirty_groups),
        .busy                (builder_busy),
        .done                (builder_done),
        .root_nonempty       (builder_root_nonempty),
        .leaf_scan_req_valid (builder_scan_req_valid),
        .leaf_scan_req_ready (builder_scan_req_ready),
        .leaf_scan_req_frame (builder_scan_req_frame),
        .leaf_scan_req_row   (builder_scan_req_row),
        .leaf_scan_rsp_valid (builder_scan_rsp_valid),
        .leaf_scan_rsp_row   (builder_scan_rsp_row),
        .leaf_scan_rsp_data  (builder_scan_rsp_data),
        .summary_wr_valid    (summary_wr_valid),
        .summary_wr_index    (summary_wr_index),
        .summary_wr_data     (summary_wr_data)
    );

    hier16_summary_store #(
        .DEPTH (DEPTH)
    ) u_summary_store (
        .clk              (clk),
        .rst_n            (rst_n),
        .summary_wr_valid (summary_wr_valid),
        .summary_wr_index (summary_wr_index),
        .summary_wr_data  (summary_wr_data),
        .rd_req_valid     (summary_req_valid),
        .rd_req_ready     (summary_req_ready),
        .rd_req_level     (summary_req_level),
        .rd_req_index     (summary_req_index),
        .rd_rsp_valid     (summary_rsp_valid),
        .rd_rsp_ready     (summary_rsp_ready),
        .rd_rsp_data      (summary_rsp_data)
    );

    hier16_node_backend #(
        .DEPTH (DEPTH)
    ) u_node_backend (
        .clk                 (clk),
        .rst_n               (rst_n),
        .enable              ((state_q == ST_START) ||
                              (state_q == ST_SEND)),
        .frozen_frame        (frozen_frame_q),
        .node_req_valid      (node_req_valid),
        .node_req_ready      (node_req_ready),
        .node_req_level      (node_req_level),
        .node_req_index      (node_req_index),
        .node_rsp_valid      (node_rsp_valid),
        .node_rsp_ready      (node_rsp_ready),
        .node_rsp_mask       (node_rsp_mask),
        .summary_req_valid   (summary_req_valid),
        .summary_req_ready   (summary_req_ready),
        .summary_req_level   (summary_req_level),
        .summary_req_index   (summary_req_index),
        .summary_rsp_valid   (summary_rsp_valid),
        .summary_rsp_ready   (summary_rsp_ready),
        .summary_rsp_data    (summary_rsp_data),
        .leaf_req_valid      (leaf_req_valid),
        .leaf_req_frame      (leaf_req_frame),
        .leaf_req_index      (leaf_req_index),
        .leaf_rsp_data       (leaf_rsp_data),
        .protocol_error      (backend_protocol_error)
    );

    assign frame_valid    = (state_q == ST_META);
    assign frame_nonempty = frozen_nonempty_q;
    assign frame_id       = frozen_frame_id_q;
    assign frame_meta_fire = frame_valid && frame_ready;

    assign encoder_start_valid = (state_q == ST_START);
    assign encoder_start_fire  = encoder_start_valid && encoder_start_ready;

    hier16_dfs_encoder #(
        .DEPTH (DEPTH)
    ) u_encoder (
        .clk            (clk),
        .rst_n          (rst_n),
        .start_valid    (encoder_start_valid),
        .start_ready    (encoder_start_ready),
        .start_nonempty (frozen_nonempty_q),
        .busy           (encoder_busy),
        .done           (encoder_done),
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
        .protocol_error (encoder_protocol_error)
    );

    assign out_fire = out_valid && out_ready;
    assign service_busy = (state_q != ST_IDLE) && (state_q != ST_INIT);

    always_comb begin
        scrub_valid = 1'b0;
        scrub_both  = 1'b0;
        scrub_frame = frozen_frame_q;

        if (state_q == ST_INIT) begin
            scrub_valid = 1'b1;
            scrub_both  = 1'b1;
        end
        else if (state_q == ST_RECOVER) begin
            scrub_valid = 1'b1;
            scrub_both  = 1'b0;
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_q                    <= ST_INIT;
            init_done                  <= 1'b0;
            capture_frame_q            <= 1'b0;
            frozen_frame_q             <= 1'b0;
            frozen_nonempty_q          <= 1'b0;
            frozen_frame_id_q          <= 32'd0;
            next_frame_id_q            <= 32'd0;
            bank_nonempty_q            <= 2'b00;
            scrub_row_q                <= '0;
            eow_drained_q              <= 1'b0;
            frame_error_q              <= 1'b0;

            input_stalled_q            <= 1'b0;

            frame_accepted             <= 1'b0;
            accepted_frame_id          <= 32'd0;
            frame_done                 <= 1'b0;
            completed_frame_id         <= 32'd0;
            input_backpressure_seen    <= 1'b0;
            source_protocol_error      <= 1'b0;

        end
        else begin
            frame_accepted <= 1'b0;
            frame_done     <= 1'b0;

            if (status_clear) begin
                input_backpressure_seen <= 1'b0;
                source_protocol_error   <= 1'b0;
            end

            if (in_valid && !in_ready)
                input_backpressure_seen <= 1'b1;

            if (input_stall_violation)
                source_protocol_error <= 1'b1;

            input_stalled_q <= in_valid && !in_ready;

            // A newly accepted EOW starts a fresh frame-local error epoch.
            // A simultaneous fault wins over the clear.
            if (input_fire && in_eow)
                frame_error_q <= 1'b0;
            if (frame_error_event) begin
                frame_error_q         <= 1'b1;
                source_protocol_error <= 1'b1;
            end

            // Track the occupancy semantics at accepted input boundaries.
            if (input_fire) begin
                if (in_eow) begin
                    frozen_frame_q    <= capture_frame_q;
                    frozen_nonempty_q <= bank_nonempty_q[capture_frame_q] ||
                                         input_has_event;
                    frozen_frame_id_q <= next_frame_id_q;
                    accepted_frame_id <= next_frame_id_q;
                    next_frame_id_q   <= next_frame_id_q + 1'b1;
                    frame_accepted    <= 1'b1;

                    bank_nonempty_q[capture_frame_q] <=
                        bank_nonempty_q[capture_frame_q] ||
                        input_has_event;

                    capture_frame_q <= ~capture_frame_q;
                    bank_nonempty_q[~capture_frame_q] <= 1'b0;
                    eow_drained_q <= 1'b0;
                    state_q <= ST_WAIT_EOW;
                end
                else if (input_has_event) begin
                    bank_nonempty_q[capture_frame_q] <= 1'b1;
                end
            end

            case (state_q)
                ST_INIT: begin
                    if (scrub_row_q == ROW_W'(ROWS-1)) begin
                        scrub_row_q <= '0;
                        init_done   <= 1'b1;
                        state_q     <= ST_IDLE;
                    end
                    else begin
                        scrub_row_q <= scrub_row_q + 1'b1;
                    end
                end

                ST_WAIT_EOW: begin
                    if (router_batch_done && router_done_eow) begin
                        eow_drained_q <= 1'b1;
                        state_q <= ST_WAIT_PIPE;
                    end
                end

                ST_WAIT_PIPE: begin
                    if (eow_drained_q &&
                        !leaf_set_pending_frame[frozen_frame_q]) begin
                        // Never expose metadata for a snapshot whose capture
                        // bookkeeping is already known to be inconsistent.
                        if (frame_error_effective) begin
                            scrub_row_q <= '0;
                            state_q <= ST_RECOVER;
                        end
                        else if (!frozen_nonempty_q)
                            state_q <= ST_META;
                        else if (builder_start_fire)
                            state_q <= ST_BUILD;
                    end
                end

                ST_BUILD: begin
                    if (builder_done) begin
                        // A root/build/storage mismatch is detected before
                        // metadata, so a corrupt partial tree is quarantined.
                        if (frame_error_effective) begin
                            scrub_row_q <= '0;
                            state_q <= ST_RECOVER;
                        end
                        else begin
                            state_q <= ST_META;
                        end
                    end
                end

                ST_META: begin
                    if (frame_meta_fire)
                        state_q <= ST_START;
                end

                ST_START: begin
                    if (encoder_start_fire)
                        state_q <= ST_SEND;
                end

                ST_SEND: begin
                    if (encoder_done) begin
                        if (frame_error_effective) begin
                            scrub_row_q <= '0;
                            state_q <= ST_RECOVER;
                        end
                        else begin
                            completed_frame_id <= frozen_frame_id_q;
                            frame_done         <= 1'b1;

                            bank_nonempty_q[frozen_frame_q] <= 1'b0;
                            state_q <= ST_IDLE;
                        end
                    end
                end

                ST_RECOVER: begin
                    // A same-frame collision can make the selected scrub write
                    // lose to a higher-priority memory operation.  Require one
                    // complete conflict-free sweep before releasing the bank.
                    if (leaf_access_conflict || dirty_access_conflict) begin
                        scrub_row_q <= '0;
                    end
                    else if (scrub_row_q == ROW_W'(ROWS-1)) begin
                        scrub_row_q <= '0;
                        bank_nonempty_q[frozen_frame_q] <= 1'b0;

                        // An erroneous frame is complete only after its bank
                        // has been scrubbed and is safe to reuse.  The final
                        // scrub cycle is included in the service metric.
                        completed_frame_id <= frozen_frame_id_q;
                        frame_done         <= 1'b1;

                        state_q <= ST_IDLE;
                    end
                    else begin
                        scrub_row_q <= scrub_row_q + 1'b1;
                    end
                end

                default: ;
            endcase
        end
    end

    // Research observability is useful in simulation but materially distorts
    // an ASIC core-area comparison. Keep the default enabled for cycle-exact
    // regression; ENABLE_METRICS=0 structurally removes the counters/popcount
    // tree and ties the public metric ports low.
    generate
        if (ENABLE_METRICS) begin : g_metrics
            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    bank_occurrences_q[0]    <= 32'd0;
                    bank_occurrences_q[1]    <= 32'd0;
                    current_occurrences_q    <= 32'd0;
                    current_unique_q         <= 32'd0;
                    current_build_cycles_q   <= 32'd0;
                    current_send_cycles_q    <= 32'd0;
                    current_payload_words_q  <= 32'd0;
                    current_service_cycles_q <= 32'd0;
                    last_occurrences         <= 32'd0;
                    last_unique_pixels       <= 32'd0;
                    last_build_cycles        <= 32'd0;
                    last_send_cycles         <= 32'd0;
                    last_payload_words       <= 32'd0;
                    last_service_cycles      <= 32'd0;
                end
                else begin
                    if ((state_q != ST_IDLE) && (state_q != ST_INIT))
                        current_service_cycles_q <=
                            current_service_cycles_q + 1'b1;
                    if (builder_busy)
                        current_build_cycles_q <=
                            current_build_cycles_q + 1'b1;
                    if (encoder_busy)
                        current_send_cycles_q <=
                            current_send_cycles_q + 1'b1;
                    if (out_fire)
                        current_payload_words_q <=
                            current_payload_words_q + 1'b1;
                    if (builder_scan_rsp_valid && (state_q == ST_BUILD))
                        current_unique_q <=
                            current_unique_q + scan_pixel_count;

                    // Later assignments intentionally preserve the original
                    // nonblocking priority when EOW coincides with counters.
                    if (input_fire) begin
                        if (in_eow) begin
                            current_occurrences_q <=
                                bank_occurrences_q[capture_frame_q] +
                                input_lane_count;
                            current_unique_q         <= 32'd0;
                            current_build_cycles_q   <= 32'd0;
                            current_send_cycles_q    <= 32'd0;
                            current_payload_words_q  <= 32'd0;
                            current_service_cycles_q <= 32'd0;

                            bank_occurrences_q[capture_frame_q] <=
                                bank_occurrences_q[capture_frame_q] +
                                input_lane_count;
                            bank_occurrences_q[~capture_frame_q] <=
                                32'd0;
                        end
                        else if (input_has_event) begin
                            bank_occurrences_q[capture_frame_q] <=
                                bank_occurrences_q[capture_frame_q] +
                                input_lane_count;
                        end
                    end

                    case (state_q)
                        ST_SEND: begin
                            if (encoder_done && !frame_error_effective) begin
                                last_occurrences   <= current_occurrences_q;
                                last_unique_pixels <= current_unique_q;
                                last_build_cycles  <= current_build_cycles_q;
                                last_send_cycles   <= current_send_cycles_q;
                                last_payload_words <= current_payload_words_q;
                                last_service_cycles <=
                                    current_service_cycles_q;
                                bank_occurrences_q[frozen_frame_q] <= 32'd0;
                            end
                        end

                        ST_RECOVER: begin
                            if (!(leaf_access_conflict ||
                                  dirty_access_conflict) &&
                                (scrub_row_q == ROW_W'(ROWS-1))) begin
                                last_occurrences   <= current_occurrences_q;
                                last_unique_pixels <= current_unique_q;
                                last_build_cycles  <= current_build_cycles_q;
                                last_send_cycles   <= current_send_cycles_q;
                                last_payload_words <= current_payload_words_q;
                                last_service_cycles <=
                                    current_service_cycles_q + 1'b1;
                                bank_occurrences_q[frozen_frame_q] <= 32'd0;
                            end
                        end

                        default: ;
                    endcase
                end
            end
        end
        else begin : g_no_metrics
            assign last_occurrences   = 32'd0;
            assign last_unique_pixels = 32'd0;
            assign last_build_cycles  = 32'd0;
            assign last_send_cycles   = 32'd0;
            assign last_payload_words = 32'd0;
            assign last_service_cycles = 32'd0;
        end
    endgenerate

    // synthesis translate_off
    initial begin
        if (DEPTH < 3 || DEPTH > 5)
            $fatal(1, "hier16_readout_system: supported DEPTH is 3..5");
        if (LANES < 1)
            $fatal(1, "hier16_readout_system: LANES must be positive");
    end

    always_ff @(posedge clk) begin
        if (rst_n) begin
            if ((state_q != ST_IDLE) && input_fire && in_eow)
                $error("hier16_readout_system: accepted EOW without a free bank");
            if ((state_q == ST_BUILD || state_q == ST_META ||
                 state_q == ST_START || state_q == ST_SEND) &&
                leaf_set_pending_frame[frozen_frame_q])
                $error("hier16_readout_system: frozen-frame capture update remains pending");
            if (out_valid && (state_q != ST_SEND))
                $error("hier16_readout_system: payload outside SEND state");
            if (builder_done && !builder_root_nonempty && frozen_nonempty_q)
                $error("hier16_readout_system: nonempty capture built an empty root");
        end
    end
    // synthesis translate_on

endmodule
