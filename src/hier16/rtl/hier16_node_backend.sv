`timescale 1ns/1ps

// Normalizes internal-summary and frozen-leaf reads into the elastic node
// request/response contract consumed by hier16_dfs_encoder.
//
// Exactly one node request may be outstanding.  Its selected provider is
// latched when the request is accepted and remains authoritative until the
// response handshake.  This is important because the next DFS request may
// select the other provider in the very cycle that the current response is
// consumed.  Response routing must follow the old request tag, not the new
// combinational request level.
module hier16_node_backend #(
    parameter integer DEPTH = 3,
    parameter integer CHECK_ASSERTIONS = 1
) (
    input  logic clk,
    input  logic rst_n,
    input  logic enable,
    input  logic frozen_frame,

    input  logic                                      node_req_valid,
    output logic                                      node_req_ready,
    input  logic [((DEPTH > 1) ? $clog2(DEPTH) : 1)-1:0]
                                                     node_req_level,
    input  logic [4*(DEPTH-1)-1:0]                   node_req_index,
    output logic                                      node_rsp_valid,
    input  logic                                      node_rsp_ready,
    output logic [15:0]                              node_rsp_mask,

    output logic                                      summary_req_valid,
    input  logic                                      summary_req_ready,
    output logic [((DEPTH > 1) ? $clog2(DEPTH) : 1)-1:0]
                                                     summary_req_level,
    output logic [4*(DEPTH-1)-1:0]                   summary_req_index,
    input  logic                                      summary_rsp_valid,
    output logic                                      summary_rsp_ready,
    input  logic [15:0]                              summary_rsp_data,

    output logic                                      leaf_req_valid,
    output logic                                      leaf_req_frame,
    output logic [4*(DEPTH-1)-1:0]                   leaf_req_index,
    input  logic [15:0]                              leaf_rsp_data,

    // One-cycle/combinational indication of an impossible provider/request
    // condition.  Unexpected provider responses are drained so the backend
    // can reach an idle boundary instead of wedging until reset.
    output logic                                      protocol_error
);

    localparam integer LEVEL_W = (DEPTH > 1) ? $clog2(DEPTH) : 1;

    typedef enum logic {
        SRC_SUMMARY = 1'b0,
        SRC_LEAF    = 1'b1
    } response_source_t;

    logic             outstanding_q;
    response_source_t response_source_q;

    logic leaf_rsp_valid_q;
    logic leaf_req_ready;
    logic leaf_rsp_fire;
    logic leaf_req_fire;

    logic request_is_internal;
    logic request_is_leaf;
    logic request_level_valid;
    logic request_slot_available;
    logic selected_rsp_valid;
    logic unselected_rsp_valid;
    logic selected_rsp_fire;
    logic node_req_fire;

    assign request_is_internal = (node_req_level < LEVEL_W'(DEPTH-1));
    assign request_is_leaf     = (node_req_level == LEVEL_W'(DEPTH-1));
    assign request_level_valid = request_is_internal || request_is_leaf;

    // Only the provider tagged by the accepted request is allowed to drive or
    // consume the node response.  An unexpected response from the other
    // provider cannot steal the word or create a ready/valid circular wait.
    always_comb begin
        selected_rsp_valid   = 1'b0;
        unselected_rsp_valid = 1'b0;
        node_rsp_mask        = 16'h0000;

        if (outstanding_q) begin
            if (response_source_q == SRC_LEAF) begin
                selected_rsp_valid   = leaf_rsp_valid_q;
                unselected_rsp_valid = summary_rsp_valid;
                node_rsp_mask        = leaf_rsp_data;
            end
            else begin
                selected_rsp_valid   = summary_rsp_valid;
                unselected_rsp_valid = leaf_rsp_valid_q;
                node_rsp_mask        = summary_rsp_data;
            end
        end
    end

    assign node_rsp_valid    = outstanding_q && selected_rsp_valid;
    assign selected_rsp_fire = node_rsp_valid && node_rsp_ready;

    // The selected provider follows downstream ready.  An unselected or stale
    // provider is accepted unconditionally and discarded.  This path is never
    // used in legal traffic, but it guarantees that a detected dual/stale
    // response cannot permanently occupy the sole request slot.
    assign summary_rsp_ready = summary_rsp_valid &&
        ((outstanding_q && (response_source_q == SRC_SUMMARY)) ?
         node_rsp_ready : 1'b1);
    assign leaf_rsp_fire = leaf_rsp_valid_q &&
        ((outstanding_q && (response_source_q == SRC_LEAF)) ?
         node_rsp_ready : 1'b1);

    assign protocol_error =
        (summary_rsp_valid && leaf_rsp_valid_q) ||
        (!outstanding_q && (summary_rsp_valid || leaf_rsp_valid_q)) ||
        (outstanding_q && unselected_rsp_valid) ||
        (enable && node_req_valid && !request_level_valid) ||
        (!enable && (summary_rsp_valid || leaf_rsp_valid_q));

    // Normally a response handshake immediately frees the sole slot.  Permit
    // a dependent replacement request in that same cycle for one-word-per-
    // cycle traversal.  If the inactive provider illegally has a response,
    // drain the selected response but do not compound the protocol violation
    // by launching another request.
    assign request_slot_available =
        (!outstanding_q && !summary_rsp_valid && !leaf_rsp_valid_q) ||
        (selected_rsp_fire && !unselected_rsp_valid);

    assign summary_req_valid = enable && request_slot_available &&
                               node_req_valid && request_is_internal;
    assign summary_req_level = node_req_level;
    assign summary_req_index = node_req_index;

    assign leaf_req_ready = !leaf_rsp_valid_q || leaf_rsp_fire;
    assign leaf_req_valid = enable && request_slot_available &&
                            node_req_valid && request_is_leaf &&
                            leaf_req_ready;
    assign leaf_req_frame = frozen_frame;
    assign leaf_req_index = node_req_index;
    assign leaf_req_fire  = leaf_req_valid;

    always_comb begin
        node_req_ready = 1'b0;
        if (enable && request_slot_available && request_level_valid) begin
            if (request_is_internal)
                node_req_ready = summary_req_ready;
            else
                node_req_ready = leaf_req_ready;
        end
    end

    assign node_req_fire = node_req_valid && node_req_ready;

    // Outstanding ownership changes atomically on request/response
    // handshakes.  The 2'b11 case is the zero-bubble consume-and-replace path.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            outstanding_q     <= 1'b0;
            response_source_q <= SRC_SUMMARY;
        end
        else begin
            unique case ({node_req_fire, selected_rsp_fire})
                2'b10: begin
                    outstanding_q <= 1'b1;
                    if (request_is_leaf)
                        response_source_q <= SRC_LEAF;
                    else
                        response_source_q <= SRC_SUMMARY;
                end

                2'b01: begin
                    outstanding_q <= 1'b0;
                end

                2'b11: begin
                    outstanding_q <= 1'b1;
                    if (request_is_leaf)
                        response_source_q <= SRC_LEAF;
                    else
                        response_source_q <= SRC_SUMMARY;
                end

                default: ;
            endcase
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            leaf_rsp_valid_q <= 1'b0;
        end
        else begin
            unique case ({leaf_req_fire, leaf_rsp_fire})
                2'b10: leaf_rsp_valid_q <= 1'b1;
                2'b01: leaf_rsp_valid_q <= 1'b0;
                2'b11: leaf_rsp_valid_q <= 1'b1;
                default: ;
            endcase
        end
    end

    // synthesis translate_off
    initial begin
        if (DEPTH < 3 || DEPTH > 5)
            $fatal(1, "hier16_node_backend: supported DEPTH is 3..5");
    end

    always_ff @(posedge clk) begin
        if (CHECK_ASSERTIONS && rst_n) begin
            if (summary_rsp_valid && leaf_rsp_valid_q)
                $error("hier16_node_backend: two provider responses are live together");
            if (!outstanding_q &&
                (summary_rsp_valid || leaf_rsp_valid_q))
                $error("hier16_node_backend: response arrived without an outstanding request");
            if (outstanding_q && unselected_rsp_valid)
                $error("hier16_node_backend: inactive provider asserted a response");
            if (enable && node_req_valid &&
                !request_level_valid)
                $error("hier16_node_backend: request level is out of range");
            if (!enable && (summary_rsp_valid || leaf_rsp_valid_q))
                $error("hier16_node_backend: response remains while disabled");
        end
    end
    // synthesis translate_on

endmodule
