// rtl/common/out_fifo.sv
// 단일 클록 동기 FIFO (코어와 aer_tx 는 모두 같은 clk 를 쓴다 — CDC 는 ack 한
// 신호뿐이고 그건 sync_2ff 의 몫이다). 포인터에 인덱스 폭보다 1비트 더 넣어
// full 과 empty 를 구분하는 표준 기법(Cliff Cummings 류)을 쓴다.
//
// ⚠ DEPTH 는 반드시 2의 거듭제곱이어야 한다. wp/rp 는 AW+1 비트 폭이고 자연히
// mod 2^(AW+1) 로 감싸 도는데, 이게 "mod (2*DEPTH) 만큼 돌았다"는 뜻이 되려면
// 2^AW == DEPTH 여야 하기 때문이다. DEPTH 가 2의 거듭제곱이 아니면
// wp[AW-1:0]/rp[AW-1:0] 가 DEPTH 이상까지 올라가 mem[] 인덱스 범위를 벗어난다
// (rr_arbiter.sv 의 N-거듭제곱 요구사항과 같은 종류의 제약).
//
// rd_data 는 조합 논리로 mem[rp] 를 그대로 내보낸다(first-word fall-through) —
// rd_vld 가 서는 즉시 rd_data 를 읽을 수 있어 pop 에 별도의 파이프라인 지연이
//없다. FIFO 가 비어 있을 때 rd_data 는 정의되지 않은 이전 값(또는 리셋 후
// 아직 한 번도 안 쓴 X)을 가리킬 수 있지만, 이는 안전하다 — 하류(aer_tx)는
// 항상 rd_vld(=w_vld) 를 보고 나서만 rd_data(=w_data) 를 래치하도록 되어 있어
// empty 구간의 값을 절대 사용하지 않는다.
module out_fifo #(
    parameter int W     = 32,
    parameter int DEPTH = 16                // 2의 거듭제곱이어야 함 — 위 주석 참고
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire          wr_vld,
    output logic         wr_rdy,
    input  wire  [W-1:0] wr_data,
    output logic         rd_vld,
    input  wire          rd_rdy,
    output logic [W-1:0] rd_data
);
  localparam int AW = $clog2(DEPTH);

  logic [W-1:0] mem [DEPTH];
  logic [AW:0]  wp, rp;

  wire full  = (wp[AW] != rp[AW]) && (wp[AW-1:0] == rp[AW-1:0]);
  wire empty = (wp == rp);

  assign wr_rdy  = !full;
  assign rd_vld  = !empty;
  assign rd_data = mem[rp[AW-1:0]];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wp <= '0;
      rp <= '0;
    end else begin
      // 두 if 는 서로 독립이다 — 같은 사이클에 쓰기와 읽기가 동시에 나도
      // (가득 차지도 비지도 않은 일반 상태라면) 둘 다 진행된다.
      if (wr_vld && wr_rdy) begin
        mem[wp[AW-1:0]] <= wr_data;
        wp <= wp + 1'b1;
      end
      if (rd_vld && rd_rdy) rp <= rp + 1'b1;
    end
  end
endmodule
