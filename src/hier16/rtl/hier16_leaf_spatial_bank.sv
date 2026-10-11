`timescale 1ns/1ps

// One of the 16 spatial banks that hold 4x4 leaf occupancy words.
//
// mem0 and mem1 are independent physical frame SRAMs. Each memory has one
// selected synchronous read and one selected write per cycle, matching a 1R1W
// macro boundary. Normal ping-pong operation can therefore perform
// capture RMW traffic on one frame while scanning or destructively reading the
// other frame.
//
// access_conflict is combinational and is high during any cycle containing an
// illegal same-physical-frame command combination. Accepted capture commits
// have write priority, followed by destructive leaf clears and then scrub.
// Illegal collisions require recovery; no caller should rely on the losing
// command's result.
module hier16_leaf_spatial_bank #(
    parameter integer ROW_W = 4
) (
    input  logic                 clk,
    input  logic                 rst_n,

    input  logic                 capture_enable,
    input  logic                 set_valid,
    output logic                 set_ready,
    input  logic                 set_frame,
    input  logic [ROW_W-1:0]     set_row,
    input  logic [15:0]          set_mask,
    output logic [1:0]           set_pending_frame,

    // Builder scan read. Data is available one cycle after the request.
    input  logic                 scan_req_valid,
    input  logic                 scan_frame,
    input  logic [ROW_W-1:0]     scan_row,
    output logic [15:0]          scan_data,

    // Sender leaf read. The word is returned one cycle later. Clear is issued
    // from a one-cycle pipeline so the SRAM never relies on same-address
    // read-during-write behavior.
    input  logic                 leaf_req_valid,
    input  logic                 leaf_frame,
    input  logic [ROW_W-1:0]     leaf_row,
    output logic [15:0]          leaf_data,

    // Startup/recovery scrub. scrub_both is used only before capture starts.
    input  logic                 scrub_valid,
    input  logic                 scrub_both,
    input  logic                 scrub_frame,
    input  logic [ROW_W-1:0]     scrub_row,

    output logic                 access_conflict
);

    localparam integer ROWS = 1 << ROW_W;

    localparam logic [1:0] READ_NONE = 2'd0;
    localparam logic [1:0] READ_SET  = 2'd1;
    localparam logic [1:0] READ_SCAN = 2'd2;
    localparam logic [1:0] READ_LEAF = 2'd3;

    // One-stage capture read-modify-write pipeline.
    logic             set_pipe_valid_q;
    logic             set_pipe_frame_q;
    logic [ROW_W-1:0] set_pipe_row_q;
    logic [15:0]      set_pipe_mask_q;

    // Last committed capture value forwards across same-row read-during-write.
    logic             forward_valid_q;
    logic             forward_frame_q;
    logic [ROW_W-1:0] forward_row_q;
    logic [15:0]      forward_data_q;

    logic set_fire;
    logic set_fire0;
    logic set_fire1;
    logic set_pipe0;
    logic set_pipe1;
    logic scan0;
    logic scan1;
    logic leaf0;
    logic leaf1;
    logic leaf_clear0;
    logic leaf_clear1;
    logic scrub0;
    logic scrub1;

    logic             read0_enable;
    logic [ROW_W-1:0] read0_row;
    logic [1:0]       read0_owner;
    logic             read1_enable;
    logic [ROW_W-1:0] read1_row;
    logic [1:0]       read1_owner;

    logic [15:0] read0_data_q;
    logic [15:0] read1_data_q;
    logic [1:0]  read0_owner_q;
    logic [1:0]  read1_owner_q;
    logic        leaf_data_frame_q;

    logic             leaf_clear_valid_q;
    logic             leaf_clear_frame_q;
    logic [ROW_W-1:0] leaf_clear_row_q;

    logic             write0_enable;
    logic [ROW_W-1:0] write0_row;
    logic [15:0]      write0_data;
    logic             write1_enable;
    logic [ROW_W-1:0] write1_row;
    logic [15:0]      write1_data;

    logic        forward_match;
    logic [15:0] set_read_data;
    logic [15:0] set_write_base;
    logic [15:0] set_write_data;

    logic read_conflict0;
    logic read_conflict1;
    logic write_conflict0;
    logic write_conflict1;
    logic ownership_conflict0;
    logic ownership_conflict1;
    logic same_address_rdw0;
    logic same_address_rdw1;

    assign scan0 = scan_req_valid && !scan_frame;
    assign scan1 = scan_req_valid &&  scan_frame;
    assign leaf0 = leaf_req_valid && !leaf_frame;
    assign leaf1 = leaf_req_valid &&  leaf_frame;
    assign leaf_clear0 = leaf_clear_valid_q && !leaf_clear_frame_q;
    assign leaf_clear1 = leaf_clear_valid_q &&  leaf_clear_frame_q;
    assign scrub0 = scrub_valid && (scrub_both || !scrub_frame);
    assign scrub1 = scrub_valid && (scrub_both ||  scrub_frame);

    // New capture reads are backpressured whenever another known read or scrub
    // targets the same physical frame. A previous capture commit is allowed:
    // this is the normal one-update-per-cycle RMW pipeline.
    assign set_ready = capture_enable &&
                       !(scan_req_valid && (scan_frame == set_frame)) &&
                       !(leaf_req_valid && (leaf_frame == set_frame)) &&
                       !(leaf_clear_valid_q &&
                         (leaf_clear_frame_q == set_frame)) &&
                       !(scrub_valid &&
                         (scrub_both || (scrub_frame == set_frame)));
    assign set_fire = set_valid && set_ready;
    assign set_fire0 = set_fire && !set_frame;
    assign set_fire1 = set_fire &&  set_frame;
    assign set_pipe0 = set_pipe_valid_q && !set_pipe_frame_q;
    assign set_pipe1 = set_pipe_valid_q &&  set_pipe_frame_q;

    assign set_pending_frame[0] = set_pipe0;
    assign set_pending_frame[1] = set_pipe1;

    assign set_read_data = set_pipe_frame_q ? read1_data_q : read0_data_q;
    assign forward_match = forward_valid_q &&
                           (forward_frame_q == set_pipe_frame_q) &&
                           (forward_row_q == set_pipe_row_q);
    assign set_write_base = forward_match ? forward_data_q : set_read_data;
    assign set_write_data = set_write_base | set_pipe_mask_q;

    // One selected read for each physical frame. Leaf has priority over scan
    // only to define behavior when an illegal direct-bank collision occurs;
    // leaf_store suppresses such same-frame scan/leaf combinations globally.
    always_comb begin
        read0_enable = 1'b0;
        read0_row    = '0;
        read0_owner  = READ_NONE;

        if (leaf0) begin
            read0_enable = 1'b1;
            read0_row    = leaf_row;
            read0_owner  = READ_LEAF;
        end
        else if (scan0) begin
            read0_enable = 1'b1;
            read0_row    = scan_row;
            read0_owner  = READ_SCAN;
        end
        else if (set_fire0) begin
            // A back-to-back same-row update obtains its base from the
            // forwarding register. Suppressing this redundant physical read
            // avoids a same-address collision with the pending SRAM write.
            read0_enable = !(set_pipe0 && (set_pipe_row_q == set_row));
            read0_row    = set_row;
            read0_owner  = READ_SET;
        end

        read1_enable = 1'b0;
        read1_row    = '0;
        read1_owner  = READ_NONE;

        if (leaf1) begin
            read1_enable = 1'b1;
            read1_row    = leaf_row;
            read1_owner  = READ_LEAF;
        end
        else if (scan1) begin
            read1_enable = 1'b1;
            read1_row    = scan_row;
            read1_owner  = READ_SCAN;
        end
        else if (set_fire1) begin
            read1_enable = !(set_pipe1 && (set_pipe_row_q == set_row));
            read1_row    = set_row;
            read1_owner  = READ_SET;
        end
    end

    // Exactly one prioritized write for each physical frame. Capture commit
    // wins because it represents an already accepted input transaction.
    always_comb begin
        write0_enable = 1'b0;
        write0_row    = '0;
        write0_data   = 16'h0000;

        if (set_pipe0) begin
            write0_enable = 1'b1;
            write0_row    = set_pipe_row_q;
            write0_data   = set_write_data;
        end
        else if (leaf_clear0) begin
            write0_enable = 1'b1;
            write0_row    = leaf_clear_row_q;
            write0_data   = 16'h0000;
        end
        else if (scrub0) begin
            write0_enable = 1'b1;
            write0_row    = scrub_row;
            write0_data   = 16'h0000;
        end

        write1_enable = 1'b0;
        write1_row    = '0;
        write1_data   = 16'h0000;

        if (set_pipe1) begin
            write1_enable = 1'b1;
            write1_row    = set_pipe_row_q;
            write1_data   = set_write_data;
        end
        else if (leaf_clear1) begin
            write1_enable = 1'b1;
            write1_row    = leaf_clear_row_q;
            write1_data   = 16'h0000;
        end
        else if (scrub1) begin
            write1_enable = 1'b1;
            write1_row    = scrub_row;
            write1_data   = 16'h0000;
        end
    end

    // Multi-read and multi-write requests are physical conflicts. A scan
    // overlapping a pending capture commit or scrub on the same frame is also
    // an ownership violation even though a 1R1W macro has separate ports.
    assign read_conflict0 = (leaf0 && scan0) ||
                            (leaf0 && set_fire0) ||
                            (scan0 && set_fire0);
    assign read_conflict1 = (leaf1 && scan1) ||
                            (leaf1 && set_fire1) ||
                            (scan1 && set_fire1);

    assign write_conflict0 = (set_pipe0 && leaf_clear0) ||
                             (set_pipe0 && scrub0) ||
                             (leaf_clear0 && scrub0);
    assign write_conflict1 = (set_pipe1 && leaf_clear1) ||
                             (set_pipe1 && scrub1) ||
                             (leaf_clear1 && scrub1);

    assign ownership_conflict0 = scan0 &&
                                 (set_pipe0 || leaf_clear0 || scrub0);
    assign ownership_conflict1 = scan1 &&
                                 (set_pipe1 || leaf_clear1 || scrub1);

    assign same_address_rdw0 = read0_enable && write0_enable &&
                               (read0_row == write0_row);
    assign same_address_rdw1 = read1_enable && write1_enable &&
                               (read1_row == write1_row);

    assign access_conflict = read_conflict0 || read_conflict1 ||
                             write_conflict0 || write_conflict1 ||
                             ownership_conflict0 || ownership_conflict1 ||
                             same_address_rdw0 || same_address_rdw1;

    // Explicit technology boundary. In an ASIC build the generic wrappers
    // are replaced by PDK-specific compiled-SRAM adapters. SRAM contents are
    // never reset through a reset pin; the lifecycle controller scrubs them.
    hier16_sram_1r1w #(
        .WIDTH  (16),
        .WORDS  (ROWS),
        .ADDR_W (ROW_W)
    ) u_mem0 (
        .clk     (clk),
        .rd_en   (rst_n && read0_enable),
        .rd_addr (read0_row),
        .rd_data (read0_data_q),
        .wr_en   (rst_n && write0_enable),
        .wr_addr (write0_row),
        .wr_data (write0_data)
    );

    hier16_sram_1r1w #(
        .WIDTH  (16),
        .WORDS  (ROWS),
        .ADDR_W (ROW_W)
    ) u_mem1 (
        .clk     (clk),
        .rd_en   (rst_n && read1_enable),
        .rd_addr (read1_row),
        .rd_data (read1_data_q),
        .wr_en   (rst_n && write1_enable),
        .wr_addr (write1_row),
        .wr_data (write1_data)
    );

    // Capture pipeline, response routing tags, and forwarding state are small
    // registers rather than RAM contents, so they retain the asynchronous
    // interface reset used by the rest of the design.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            set_pipe_valid_q <= 1'b0;
            set_pipe_frame_q <= 1'b0;
            set_pipe_row_q   <= '0;
            set_pipe_mask_q  <= 16'h0000;

            forward_valid_q <= 1'b0;
            forward_frame_q <= 1'b0;
            forward_row_q   <= '0;
            forward_data_q  <= 16'h0000;

            read0_owner_q <= READ_NONE;
            read1_owner_q <= READ_NONE;
            leaf_data_frame_q <= 1'b0;

            leaf_clear_valid_q <= 1'b0;
            leaf_clear_frame_q <= 1'b0;
            leaf_clear_row_q   <= '0;
        end
        else begin
            read0_owner_q <= READ_NONE;
            read1_owner_q <= READ_NONE;

            if (read0_enable)
                read0_owner_q <= read0_owner;
            if (read1_enable)
                read1_owner_q <= read1_owner;

            // node_backend owns the leaf response valid/ready state and may
            // hold it under downstream backpressure. Remember which physical
            // read register contains that response so leaf_data remains stable
            // until a later accepted leaf request replaces it.
            if (leaf_req_valid)
                leaf_data_frame_q <= leaf_frame;

            // Decouple the destructive clear from the SRAM read edge. This
            // preserves the existing one-cycle response while avoiding any
            // dependency on a macro's same-address read/write behavior.
            leaf_clear_valid_q <= leaf_req_valid;
            if (leaf_req_valid) begin
                leaf_clear_frame_q <= leaf_frame;
                leaf_clear_row_q   <= leaf_row;
            end

            // Capture commit is highest priority, so this forwarding record
            // always describes the value actually selected for the write port.
            if (set_pipe_valid_q) begin
                forward_valid_q <= 1'b1;
                forward_frame_q <= set_pipe_frame_q;
                forward_row_q   <= set_pipe_row_q;
                forward_data_q  <= set_write_data;
            end
            else begin
                forward_valid_q <= 1'b0;
            end

            set_pipe_valid_q <= set_fire;
            if (set_fire) begin
                set_pipe_frame_q <= set_frame;
                set_pipe_row_q   <= set_row;
                set_pipe_mask_q  <= set_mask;
            end
        end
    end

    // Route the two registered physical-memory reads back to their clients.
    // The corresponding request/valid pipeline in leaf_store qualifies data.
    always_comb begin
        scan_data = 16'h0000;
        leaf_data = leaf_data_frame_q ? read1_data_q : read0_data_q;

        if (read0_owner_q == READ_SCAN)
            scan_data = read0_data_q;
        else if (read1_owner_q == READ_SCAN)
            scan_data = read1_data_q;

    end

    // synthesis translate_off
    initial begin
        if (ROW_W < 1)
            $fatal(1, "hier16_leaf_spatial_bank: ROW_W must be positive");
    end

    always_ff @(posedge clk) begin
        if (rst_n && access_conflict)
            $error("hier16_leaf_spatial_bank: illegal same-frame access collision");
    end
    // synthesis translate_on

endmodule
