`timescale 1ns/1ps

// Converts one atomic coordinate batch into at most one set-only update per
// spatial leaf bank per cycle.
//
// Lanes that target the same {spatial_bank,row} are OR-merged.  If a batch has
// several rows for one spatial bank, those rows are serialized; independent
// spatial banks can still update concurrently.  Completion is reported only
// after every valid lane in the batch has participated in an accepted update.
module hier16_event_router #(
    parameter integer DEPTH = 3,
    parameter integer LANES = 16
) (
    input  logic clk,
    input  logic rst_n,

    input  logic                          in_valid,
    output logic                          in_ready,
    input  logic                          in_frame,
    input  logic                          in_eow,
    input  logic [LANES-1:0]              in_lane_valid,
    input  logic [LANES-1:0][2*DEPTH-1:0] in_x,
    input  logic [LANES-1:0][2*DEPTH-1:0] in_y,

    output logic [15:0] set_valid,
    input  logic [15:0] set_ready,
    output logic [15:0] set_frame,
    output logic [15:0][((DEPTH > 2) ? 4*(DEPTH-2) : 1)-1:0] set_row,
    output logic [15:0][15:0] set_mask,

    output logic batch_done,
    output logic done_eow,
    output logic done_frame
);

    localparam integer COORD_W      = 2*DEPTH;
    localparam integer LEAF_INDEX_W = 4*(DEPTH-1);
    localparam integer ROW_W        = (DEPTH > 2) ? 4*(DEPTH-2) : 1;

    typedef logic [LEAF_INDEX_W-1:0] leaf_index_t;
    typedef logic [ROW_W-1:0]        row_t;

    logic active_q;
    logic frame_q;
    logic eow_q;

    logic [LANES-1:0]       pending_q;
    logic [LANES-1:0][3:0]  lane_bank_q;
    logic [LANES-1:0][ROW_W-1:0] lane_row_q;
    logic [LANES-1:0][15:0] lane_mask_q;

    leaf_index_t in_leaf_index [0:LANES-1];
    logic [LANES-1:0][3:0]  in_lane_bank;
    logic [LANES-1:0][ROW_W-1:0] in_lane_row;
    logic [LANES-1:0][15:0] in_lane_mask;

    logic [15:0] bank_found;
    logic [15:0][ROW_W-1:0] selected_row;
    logic [LANES-1:0] accepted_lane;
    logic [LANES-1:0] pending_after_accept;
    logic batch_complete;
    logic in_fire;

    function automatic leaf_index_t coordinate_leaf_index(
        input logic [COORD_W-1:0] y,
        input logic [COORD_W-1:0] x
    );
        leaf_index_t result;
        begin
            result = '0;
            // Coordinate chunk zero is the final pixel digit.  Chunk one is
            // therefore the low nibble of the leaf-word index, as required by
            // spatial_bank = leaf_index[3:0].
            for (integer chunk = 1; chunk < DEPTH; chunk = chunk + 1)
                result[4*(chunk-1) +: 4] =
                    {y[2*chunk +: 2], x[2*chunk +: 2]};
            coordinate_leaf_index = result;
        end
    endfunction

    function automatic logic [15:0] coordinate_pixel_mask(
        input logic [COORD_W-1:0] y,
        input logic [COORD_W-1:0] x
    );
        logic [3:0] pixel_bit;
        begin
            pixel_bit = {y[1:0], x[1:0]};
            coordinate_pixel_mask = 16'h0001 << pixel_bit;
        end
    endfunction

    // Decode incoming coordinates in parallel.  Invalid lanes are harmless;
    // their decoded metadata is ignored when pending_q is loaded.
    always_comb begin
        for (integer lane = 0; lane < LANES; lane = lane + 1) begin
            in_leaf_index[lane] = coordinate_leaf_index(in_y[lane], in_x[lane]);
            in_lane_bank[lane]  = in_leaf_index[lane][3:0];
            in_lane_row[lane]   = row_t'(in_leaf_index[lane] >> 4);
            in_lane_mask[lane]  = coordinate_pixel_mask(in_y[lane], in_x[lane]);
        end
    end

    // Choose the lowest-numbered pending lane for each bank.  Its row becomes
    // that bank's candidate row for this cycle.
    always_comb begin
        bank_found   = '0;
        selected_row = '0;

        for (integer bank = 0; bank < 16; bank = bank + 1) begin
            for (integer lane = 0; lane < LANES; lane = lane + 1) begin
                if (!bank_found[bank] && pending_q[lane] &&
                    lane_bank_q[lane] == bank[3:0]) begin
                    bank_found[bank]      = 1'b1;
                    selected_row[bank]    = lane_row_q[lane];
                end
            end
        end
    end

    // Merge all lanes matching the selected {bank,row}.  Every bank is an
    // independent elastic output: a stalled bank holds its candidate stable,
    // while accepted updates in other banks can retire.
    always_comb begin
        set_valid = '0;
        set_frame = '0;
        set_row   = selected_row;
        set_mask  = '0;

        for (integer bank = 0; bank < 16; bank = bank + 1) begin
            set_valid[bank] = active_q && bank_found[bank];
            set_frame[bank] = frame_q;

            for (integer lane = 0; lane < LANES; lane = lane + 1) begin
                if (pending_q[lane] &&
                    lane_bank_q[lane] == bank[3:0] &&
                    lane_row_q[lane] == selected_row[bank])
                    set_mask[bank] |= lane_mask_q[lane];
            end
        end
    end

    // A lane retires only as part of its spatial bank's accepted merged
    // update.  Thus duplicates and same-row lanes all retire together.
    always_comb begin
        accepted_lane = '0;
        for (integer lane = 0; lane < LANES; lane = lane + 1) begin
            if (pending_q[lane] &&
                set_valid[lane_bank_q[lane]] &&
                set_ready[lane_bank_q[lane]] &&
                lane_row_q[lane] == set_row[lane_bank_q[lane]])
                accepted_lane[lane] = 1'b1;
        end
    end

    assign pending_after_accept = pending_q & ~accepted_lane;
    assign batch_complete = active_q && (pending_after_accept == '0);

    // When the current batch completes on this edge, the next FIFO entry can
    // be loaded on the same edge.  Outputs during the edge still describe only
    // the old batch, preserving atomicity and its completion tag.
    assign in_ready = !active_q || batch_complete;
    assign in_fire  = in_valid && in_ready;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            active_q   <= 1'b0;
            frame_q    <= 1'b0;
            eow_q      <= 1'b0;
            pending_q  <= '0;
            batch_done <= 1'b0;
            done_eow   <= 1'b0;
            done_frame <= 1'b0;

            for (integer lane = 0; lane < LANES; lane = lane + 1) begin
                lane_bank_q[lane] <= '0;
                lane_row_q[lane]  <= '0;
                lane_mask_q[lane] <= '0;
            end
        end
        else begin
            batch_done <= 1'b0;
            done_eow   <= 1'b0;
            done_frame <= 1'b0;

            if (active_q) begin
                if (batch_complete) begin
                    batch_done <= 1'b1;
                    done_eow   <= eow_q;
                    done_frame <= frame_q;

                    if (in_fire) begin
                        active_q  <= 1'b1;
                        frame_q   <= in_frame;
                        eow_q     <= in_eow;
                        pending_q <= in_lane_valid;
                        for (integer lane = 0; lane < LANES; lane = lane + 1) begin
                            lane_bank_q[lane] <= in_lane_bank[lane];
                            lane_row_q[lane]  <= in_lane_row[lane];
                            lane_mask_q[lane] <= in_lane_mask[lane];
                        end
                    end
                    else begin
                        active_q  <= 1'b0;
                        pending_q <= '0;
                    end
                end
                else begin
                    pending_q <= pending_after_accept;
                end
            end
            else if (in_fire) begin
                active_q  <= 1'b1;
                frame_q   <= in_frame;
                eow_q     <= in_eow;
                pending_q <= in_lane_valid;
                for (integer lane = 0; lane < LANES; lane = lane + 1) begin
                    lane_bank_q[lane] <= in_lane_bank[lane];
                    lane_row_q[lane]  <= in_lane_row[lane];
                    lane_mask_q[lane] <= in_lane_mask[lane];
                end
            end
        end
    end

    // synthesis translate_off
    initial begin
        if (DEPTH < 3)
            $fatal(1, "hier16_event_router: DEPTH must be at least 3");
        if (LANES < 1)
            $fatal(1, "hier16_event_router: LANES must be at least 1");
    end

    logic [15:0] stalled_q;
    logic [15:0] stalled_frame_q;
    logic [15:0][ROW_W-1:0] stalled_row_q;
    logic [15:0][15:0] stalled_mask_q;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            stalled_q <= '0;
        end
        else begin
            for (integer bank = 0; bank < 16; bank = bank + 1) begin
                if (stalled_q[bank]) begin
                    if (!set_valid[bank] ||
                        set_frame[bank] !== stalled_frame_q[bank] ||
                        set_row[bank]   !== stalled_row_q[bank] ||
                        set_mask[bank]  !== stalled_mask_q[bank])
                        $error("hier16_event_router: bank %0d update changed while stalled", bank);
                end

                stalled_q[bank] <= set_valid[bank] && !set_ready[bank];
                if (set_valid[bank] && !set_ready[bank]) begin
                    stalled_frame_q[bank] <= set_frame[bank];
                    stalled_row_q[bank]   <= set_row[bank];
                    stalled_mask_q[bank]  <= set_mask[bank];
                end
            end
        end
    end
    // synthesis translate_on

endmodule
