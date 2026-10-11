// rtl/common/event_latch.sv
// 이벤트 sticky 플래그 배열. set 과 clear 가 겹치면 set 이 이긴다.
module event_latch
  import aer_pkg::*;
(
    input  wire                  clk,
    input  wire                  rst_n,
    // 이벤트 주입
    input  wire                  ev_vld,
    input  wire [ROW_BITS-1:0]   ev_row,
    input  wire [COL_BITS-1:0]   ev_col,
    // 읽은 뒤 클리어
    input  wire                  clr_vld,
    input  wire [ROW_BITS-1:0]   clr_row,
    input  wire [ARRAY_W-1:0]    clr_mask,
    // 읽기 포트
    input  wire [ROW_BITS-1:0]   rd_row,
    output logic [ARRAY_W-1:0]   rd_data,
    // 요청 신호
    output logic [ARRAY_H-1:0]   row_any,
    output logic [N_STRIPES-1:0] strp_any
);
  // ── 크기 적합성 검사 (elaborate 시점) ──
  // 조건이 깨지면 없는 모듈을 인스턴스화해 멈춘다. 모듈 이름이 곧 에러 메시지다.
  // Icarus 와 Genus 모두 "Unknown module type: ..." 으로 알려준다.
  // event_latch 에 둔 이유는 두 코어가 모두 이 모듈을 쓰기 때문이다.
  generate
    if (ADDR_SLACK < 0) begin : g_chk_addr
      ERROR_addr_field_too_small__see_aer_pkg_ADDR_SLACK u_err ();
    end
    if (MASK_SLACK < 0) begin : g_chk_mask
      ERROR_tile_mask_wider_than_payload__see_aer_pkg_MASK_SLACK u_err ();
    end
  endgenerate

  logic [ARRAY_W-1:0] flags [ARRAY_H];
  logic [ARRAY_W-1:0] set_bit;

  assign rd_data = flags[rd_row];
  assign set_bit = ({{(ARRAY_W-1){1'b0}}, 1'b1} << ev_col);

  always_comb begin : p_any
    integer i, s, k;
    for (i = 0; i < ARRAY_H; i = i + 1)
      row_any[i] = |flags[i];
    for (s = 0; s < N_STRIPES; s = s + 1) begin
      strp_any[s] = 1'b0;
      for (k = 0; k < STRIPE_H; k = k + 1)
        strp_any[s] = strp_any[s] | row_any[s*STRIPE_H + k];
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin : p_flags
    integer i;
    if (!rst_n) begin
      for (i = 0; i < ARRAY_H; i = i + 1)
        flags[i] <= {ARRAY_W{1'b0}};
    end else begin
      if (clr_vld) begin
        // 같은 행에 set 이 동시에 오면 그 비트는 살린다
        flags[clr_row] <= (flags[clr_row] & ~clr_mask)
                        | ((ev_vld && ev_row == clr_row) ? set_bit
                                                         : {ARRAY_W{1'b0}});
      end
      if (ev_vld && !(clr_vld && ev_row == clr_row))
        flags[ev_row] <= flags[ev_row] | set_bit;
    end
  end
endmodule
