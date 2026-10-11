// rtl/common/sync_2ff.sv
// 2단 플립플롭 동기화기. 비동기(별도 클록 또는 클록 없음) 외부 신호 d 를 이
// 클록 도메인으로 안전하게 들여온다 — 이 설계에서 유일하게 진짜 비동기인 경계
// (aer_tx 의 외부 ack)를 건너기 위한 용도다.
//
// q 의 리셋값 0: aer_tx 는 rst_n 해제 직후 X_IDLE 이고 ry/rx 도 0으로 리셋되므로,
// 수신기가 아직 아무 요청도 못 받은 시점의 실제 ack 도 0이라고 가정하는 것이
// 합당하다. 그 가정이 성립하는 한(수신기가 리셋/유휴 상태에서 ack=0 을 유지하는
// 한) m,q 를 함께 0으로 리셋해도 첫 전송에서 가짜 ack_s=1 로 인한 오동작은
// 생기지 않는다 — 외부 수신기가 리셋 중에도 ack=1 을 강제하는 비정상 상황은
// 이 모듈이 아니라 링크 프로토콜 자체의 전제이므로 여기서 방어할 수 없다.
module sync_2ff (
    input  wire clk,
    input  wire rst_n,
    input  wire d,
    output logic q
);
  logic m;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      m <= 1'b0;
      q <= 1'b0;
    end else begin
      m <= d;
      q <= m;
    end
endmodule
