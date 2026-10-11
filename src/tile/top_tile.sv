// rtl/top/top_tile.sv
// 코어 B(tile) 합성 최상위 래퍼. top_baseline.sv 의 대칭형 —
// baseline_core 자리에 tile_core 가 들어간 것 외에는 동일하다.
// 코어마다 래퍼를 따로 두는 이유는 top_baseline.sv 주석 참고 (스펙 §2).
module top_tile
  import aer_pkg::*;
(
    input  wire                clk,
    input  wire                rst_n,
    input  wire                drain_en,
    input  wire                ev_vld,
    input  wire [ROW_BITS-1:0] ev_row,
    input  wire [COL_BITS-1:0] ev_col,
    output wire [WORD_W-1:0]   addr,
    output wire                ry,
    output wire                rx,
    input  wire                ack,
    output wire                idle
);
  wire              core_vld, core_rdy;
  wire [WORD_W-1:0] core_data;
  wire              core_idle;

  wire              fifo_vld, fifo_rdy;
  wire [WORD_W-1:0] fifo_data;

  tile_core u_core (
    .clk      (clk),
    .rst_n    (rst_n),
    .drain_en (drain_en),
    .ev_vld   (ev_vld),
    .ev_row   (ev_row),
    .ev_col   (ev_col),
    .w_vld    (core_vld),
    .w_data   (core_data),
    .w_rdy    (core_rdy),
    .idle     (core_idle)
  );

  out_fifo #(.W(WORD_W), .DEPTH(16)) u_fifo (
    .clk     (clk),
    .rst_n   (rst_n),
    .wr_vld  (core_vld),
    .wr_rdy  (core_rdy),
    .wr_data (core_data),
    .rd_vld  (fifo_vld),
    .rd_rdy  (fifo_rdy),
    .rd_data (fifo_data)
  );

  aer_tx u_tx (
    .clk   (clk),
    .rst_n (rst_n),
    .w_vld (fifo_vld),
    .w_data(fifo_data),
    .w_rdy (fifo_rdy),
    .addr  (addr),
    .ry    (ry),
    .rx    (rx),
    .ack   (ack)
  );

  // top_baseline 과 같은 의미: 코어가 놀고 있고 FIFO 가 비었고 송신도 대기 중.
  assign idle = core_idle && !fifo_vld && fifo_rdy;
endmodule
