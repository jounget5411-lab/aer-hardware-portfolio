// rtl/common/aer_tx.sv
// 3-wire(Ry/Rx/Ack) 핸드셰이크를 동기 FSM 으로 구현. ack 는 반드시 sync_2ff 를
// 거친 ack_s 만 본다 — 원 신호 ack 는 이 always_ff 안에서 절대 참조하지 않는다
// (raw ack 를 직접 보면 메타안정성이 FSM 상태로 그대로 번진다).
//
// ── ry/rx 에 대한 설계 평가 (재설계하지 않고 그대로 구현 — 아래는 보고용 관찰) ──
// docs/rtl-kickoff.md 및 docs/superpowers/specs/...-design.md §6.2 는 ry 를
// "타일 주소 유효(버스트 내내 유지)", rx 를 "셀 데이터 유효(워드마다 펄스)"로
// 정의하고, Boahen 원안처럼 rx 비활성 구간엔 주소 버스가 타일주소로 돌아간다고
// 적어 두었다. 즉 스펙이 그리는 그림은 "ry 를 켠 채로 여러 rx 펄스를 보내고,
// addr 버스는 rx 상태에 따라 타일주소/셀데이터를 번갈아 싣는" 2단계 버스트
// 프로토콜이다.
//
// 이 모듈이 실제로 하는 일은 다르다: w_vld/w_data 로 들어오는 32비트 워드
// 하나하나를 완전히 독립된 4-phase 트랜잭션으로 취급한다 — ry 와 rx 를 같은
// 엣지에 함께 세우고(X_IDLE→X_REQ), ack_s 를 보고 rx 만 먼저 내리고
// (X_REQ→X_WAIT_LO), ack_s 가 다시 내려가면 ry 도 내린다(X_WAIT_LO→X_IDLE).
// addr 은 트랜잭션 내내 같은 32비트 워드를 유지할 뿐, rx 상태에 따라
// 타일주소/셀데이터를 바꿔 싣는 멀티플렉싱은 없다. baseline_core 의 한 행이
// FIRST+CONT 워드 여러 개로 나오더라도(이게 바로 스펙이 말하는 "버스트"에
// 대응한다), 이 FSM 은 그 경계를 모른다 — w_data 의 타입 필드를 해석하지
// 않으므로 각 워드를 독립적으로 취급할 수밖에 없다.
//
// 그 결과 ry 와 rx 는 "언제 내려가는가"만 다를 뿐(rx 가 먼저, ry 가 나중)
// 서로 다른 정보를 실어 나르지 않는다 — 유효한 4-phase req/ack 핸드셰이크이긴
// 하지만, 스펙이 그린 "행/타일 단위로 ry 를 유지하며 rx 만 워드마다 펄스"하는
// 2단계 버스트 프로토콜의 충실한 구현은 아니다. 기능적으로는 워드 손실이나
// 오염 없이 정확히 동작하지만(테스트로 확인함), 버스트 안의 CONT 워드마다도
// ry/rx 를 처음부터 다시 올렸다 내리므로 스펙이 기대하는 것보다 워드당
// 핸드셰이크 오버헤드(왕복마다 최소 sync_2ff 2사이클 대기)가 더 크다.
// 이 gap 을 메우려면 aer_tx 가 w_data 의 타입 필드(B_FIRST/B_CONT 또는
// aer_pkg 의 pkt_type_e)를 해석해 버스트 경계를 알아야 하는데, 이는 이
// 모듈의 책임 범위를 넘는 설계 변경이라 판단해 직접 고치지 않았다.
// → 코디네이터 판단 필요.
module aer_tx
  import aer_pkg::*;
(
    input  wire                clk,
    input  wire                rst_n,
    input  wire                w_vld,
    input  wire [WORD_W-1:0]   w_data,
    output logic               w_rdy,
    output logic [WORD_W-1:0]  addr,
    output logic               ry,
    output logic               rx,
    input  wire                ack
);
  logic ack_s;
  sync_2ff s (.clk(clk), .rst_n(rst_n), .d(ack), .q(ack_s));

  typedef enum logic [1:0] { X_IDLE, X_REQ, X_WAIT_LO } xs_e;
  xs_e st;

  // 새 워드는 X_IDLE 에서만 받는다 — 한 번에 addr 레지스터 하나만 쓰므로
  // 트랜잭션 도중(X_REQ/X_WAIT_LO) w_rdy 는 반드시 낮아야 새치기로 인한
  // addr 오염을 막는다.
  assign w_rdy = (st == X_IDLE);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st   <= X_IDLE;
      ry   <= 1'b0;
      rx   <= 1'b0;
      addr <= '0;
    end else case (st)
      X_IDLE:     if (w_vld) begin addr <= w_data; ry <= 1'b1; rx <= 1'b1; st <= X_REQ; end
      X_REQ:      if (ack_s) begin rx <= 1'b0; st <= X_WAIT_LO; end
      X_WAIT_LO:  if (!ack_s) begin ry <= 1'b0; st <= X_IDLE; end
      default:    st <= X_IDLE;
    endcase
  end
endmodule
