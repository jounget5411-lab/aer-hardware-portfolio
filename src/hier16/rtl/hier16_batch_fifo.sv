`timescale 1ns/1ps

// Atomic event-batch FIFO.
//
// Every accepted input beat is stored as one indivisible entry: frame-bank
// tag, end-of-window marker, lane valids, and all coordinates.  The output is
// a conventional elastic valid/ready interface and remains stable while
// out_valid && !out_ready.
module hier16_batch_fifo #(
    parameter integer DEPTH      = 3,
    parameter integer LANES      = 16,
    parameter integer FIFO_DEPTH = 4
) (
    input  logic clk,
    input  logic rst_n,

    input  logic                           in_valid,
    output logic                           in_ready,
    input  logic                           in_frame,
    input  logic                           in_eow,
    input  logic [LANES-1:0]               in_lane_valid,
    input  logic [LANES-1:0][2*DEPTH-1:0]  in_x,
    input  logic [LANES-1:0][2*DEPTH-1:0]  in_y,

    output logic                           out_valid,
    input  logic                           out_ready,
    output logic                           out_frame,
    output logic                           out_eow,
    output logic [LANES-1:0]               out_lane_valid,
    output logic [LANES-1:0][2*DEPTH-1:0]  out_x,
    output logic [LANES-1:0][2*DEPTH-1:0]  out_y
);

    localparam integer PTR_W   = (FIFO_DEPTH > 1) ? $clog2(FIFO_DEPTH) : 1;
    localparam integer COUNT_W = (FIFO_DEPTH > 1) ? $clog2(FIFO_DEPTH+1) : 1;

    typedef logic [PTR_W-1:0] ptr_t;

    logic                          frame_mem      [0:FIFO_DEPTH-1];
    logic                          eow_mem        [0:FIFO_DEPTH-1];
    logic [LANES-1:0]              lane_valid_mem [0:FIFO_DEPTH-1];
    logic [LANES-1:0][2*DEPTH-1:0] x_mem          [0:FIFO_DEPTH-1];
    logic [LANES-1:0][2*DEPTH-1:0] y_mem          [0:FIFO_DEPTH-1];

    ptr_t               rd_ptr_q;
    ptr_t               wr_ptr_q;
    logic [COUNT_W-1:0] count_q;

    logic in_fire;
    logic out_fire;

    function automatic ptr_t increment_ptr(input ptr_t value);
        begin
            if (value == ptr_t'(FIFO_DEPTH-1))
                increment_ptr = '0;
            else
                increment_ptr = value + 1'b1;
        end
    endfunction

    assign out_valid = (count_q != '0);
    assign out_fire  = out_valid && out_ready;

    // A dequeue on a full FIFO frees its slot at the same edge, so an enqueue
    // may be accepted concurrently without creating a bubble.
    assign in_ready = (count_q < COUNT_W'(FIFO_DEPTH)) || out_fire;
    assign in_fire  = in_valid && in_ready;

    assign out_frame      = frame_mem[rd_ptr_q];
    assign out_eow        = eow_mem[rd_ptr_q];
    assign out_lane_valid = lane_valid_mem[rd_ptr_q];
    assign out_x          = x_mem[rd_ptr_q];
    assign out_y          = y_mem[rd_ptr_q];

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_ptr_q <= '0;
            wr_ptr_q <= '0;
            count_q  <= '0;
        end
        else begin
            if (in_fire) begin
                frame_mem[wr_ptr_q]      <= in_frame;
                eow_mem[wr_ptr_q]        <= in_eow;
                lane_valid_mem[wr_ptr_q] <= in_lane_valid;
                x_mem[wr_ptr_q]          <= in_x;
                y_mem[wr_ptr_q]          <= in_y;
                wr_ptr_q                 <= increment_ptr(wr_ptr_q);
            end

            if (out_fire)
                rd_ptr_q <= increment_ptr(rd_ptr_q);

            unique case ({in_fire, out_fire})
                2'b10: count_q <= count_q + 1'b1;
                2'b01: count_q <= count_q - 1'b1;
                default: ;
            endcase
        end
    end

    // synthesis translate_off
    initial begin
        if (DEPTH < 1)
            $fatal(1, "hier16_batch_fifo: DEPTH must be at least 1");
        if (LANES < 1)
            $fatal(1, "hier16_batch_fifo: LANES must be at least 1");
        if (FIFO_DEPTH < 1)
            $fatal(1, "hier16_batch_fifo: FIFO_DEPTH must be at least 1");
    end

    logic                         stalled_q;
    logic                         stalled_frame_q;
    logic                         stalled_eow_q;
    logic [LANES-1:0]             stalled_lane_valid_q;
    logic [LANES-1:0][2*DEPTH-1:0] stalled_x_q;
    logic [LANES-1:0][2*DEPTH-1:0] stalled_y_q;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            stalled_q <= 1'b0;
        end
        else begin
            if (stalled_q) begin
                if (!out_valid ||
                    out_frame      !== stalled_frame_q ||
                    out_eow        !== stalled_eow_q ||
                    out_lane_valid !== stalled_lane_valid_q ||
                    out_x          !== stalled_x_q ||
                    out_y          !== stalled_y_q)
                    $error("hier16_batch_fifo: output changed while stalled");
            end

            stalled_q <= out_valid && !out_ready;
            if (out_valid && !out_ready) begin
                stalled_frame_q      <= out_frame;
                stalled_eow_q        <= out_eow;
                stalled_lane_valid_q <= out_lane_valid;
                stalled_x_q          <= out_x;
                stalled_y_q          <= out_y;
            end
        end
    end
    // synthesis translate_on

endmodule
