`timescale 1ns/1ps

// Ping-pong coarse activity directory for sparse hierarchy builds.
//
// One directory bit represents 16 consecutive common rows of the striped
// leaf store.  The event router may update all 16 spatial leaf banks in one
// cycle; their accepted rows are decoded and OR-reduced into two set-only
// directory vectors.  The directory therefore adds only 2/32/512 bits for
// SIDE 64/256/1024 while allowing the builder to skip groups known to contain
// no leaf activity.
module hier16_dirty_directory #(
    parameter integer DEPTH = 3
) (
    input  logic clk,
    input  logic rst_n,

    input  logic [15:0]                         set_valid,
    input  logic [15:0]                         set_ready,
    input  logic [15:0]                         set_frame,
    input  logic [15:0][4*(DEPTH-2)-1:0]       set_row,

    input  logic                                 clear_valid,
    input  logic                                 clear_frame,

    input  logic                                 query_frame,
    output logic [((1 << (4*(DEPTH-2)))/16)-1:0] query_groups,

    // A clear and an accepted update to the same frame in one cycle violates
    // bank ownership.  Clear wins so recovery cannot leave stale directory
    // state; the wrapper latches this event as a frame-local error.
    output logic                                 access_conflict
);

    localparam integer ROW_W       = 4*(DEPTH-2);
    localparam integer ROWS        = 1 << ROW_W;
    localparam integer GROUP_COUNT = ROWS/16;

    logic [GROUP_COUNT-1:0] groups0_q;
    logic [GROUP_COUNT-1:0] groups1_q;
    logic [GROUP_COUNT-1:0] set_groups0;
    logic [GROUP_COUNT-1:0] set_groups1;

    always_comb begin : form_set_masks
        integer group_index;
        set_groups0 = '0;
        set_groups1 = '0;

        for (integer bank = 0; bank < 16; bank = bank + 1) begin
            if (set_valid[bank] && set_ready[bank]) begin
                if (ROW_W == 4)
                    group_index = 0;
                else
                    group_index = set_row[bank] >> 4;

                if (set_frame[bank])
                    set_groups1[group_index] = 1'b1;
                else
                    set_groups0[group_index] = 1'b1;
            end
        end
    end

    assign query_groups = query_frame ? groups1_q : groups0_q;
    assign access_conflict = clear_valid &&
        ((clear_frame && (|set_groups1)) ||
         (!clear_frame && (|set_groups0)));

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            groups0_q <= '0;
            groups1_q <= '0;
        end
        else begin
            if (clear_valid && !clear_frame)
                groups0_q <= '0;
            else if (|set_groups0)
                groups0_q <= groups0_q | set_groups0;

            if (clear_valid && clear_frame)
                groups1_q <= '0;
            else if (|set_groups1)
                groups1_q <= groups1_q | set_groups1;
        end
    end

    // synthesis translate_off
    initial begin
        if ((DEPTH < 3) || (DEPTH > 5))
            $fatal(1, "hier16_dirty_directory: supported DEPTH is 3..5");
        if ((ROWS % 16) != 0)
            $fatal(1, "hier16_dirty_directory: row count must divide by 16");
    end

    always_ff @(posedge clk) begin
        if (rst_n && access_conflict)
            $error("hier16_dirty_directory: clear/update ownership collision");
    end
    // synthesis translate_on

endmodule
