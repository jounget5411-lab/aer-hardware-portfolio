// rtl_sion_scal/common/aer_pkg.sv
//
// ── 이 사본이 원본과 다른 점 ──
// 원본(rtl_sion/)은 WORD_W=32, ADDR_FIELD=10 이 **상수**였다. 그래서
// 256x256 부터 타일 주소(스트라이프+타일열)가 필드에 안 들어가고,
// event_latch 의 ADDR_SLACK 검사가 elaborate 단계에서 멈췄다.
//
// 여기서는 주소 필드와 워드 폭을 **배열 크기에서 유도**한다.
// 주소를 잘라 넣는 편법은 쓰지 않는다 — 잘라 넣으면 서로 다른 타일이
// 같은 주소로 디코드돼 스코어보드가 조용히 틀린 픽셀을 복원한다.
//
//     ADDR_FIELD = max(10, STRP_BITS + TCOL_BITS)
//     WORD_W     = TYPE_FIELD + ADDR_FIELD + PAY_FIELD + AUX_FIELD
//
// 크기별 결과:
//     64x64    : ADDR_NEED  8, ADDR_FIELD 10, WORD_W 32   (원본과 완전 동일)
//     128x128  : ADDR_NEED 10, ADDR_FIELD 10, WORD_W 32   (원본과 완전 동일)
//     256x256  : ADDR_NEED 12, ADDR_FIELD 12, WORD_W 34
//     1024x1024: ADDR_NEED 16, ADDR_FIELD 16, WORD_W 38
//
// 64/128 의 워드 폭이 32 로 그대로이므로 **기존 64x64 검증·합성 결과가
// 그대로 유효하다**. 이게 max(10, ...) 로 하한을 둔 이유다.
//
// ── 왜 워드를 바이트 정렬(40비트)로 올리지 않았나 ──
// 비교 지표가 bits/event 다. 40 으로 반올림하면 256 에서 6비트, 1024 에서
// 2비트를 공짜로 낭비한 채 비교하게 된다. 최소 폭이 가장 정직하다.
// 실제 칩 인터페이스에서 바이트 정렬이 필요하면 aer_tx 단계에서 패딩하면
// 되고, 그건 판독 구조의 효율과 무관한 별개 결정이다.
//
// ── 배열 크기를 바꾸는 법 ──
// 이 파일을 고치지 말고 컴파일 시 정의만 넘긴다:
//     xrun  -sv +define+AER_ARRAY_N=256 ...
//     genus: read_hdl -sv -define AER_ARRAY_N=256 {...}
`ifndef AER_ARRAY_N
  `define AER_ARRAY_N 128
`endif

package aer_pkg;

  // ── 배열 ──
  parameter int ARRAY_H    = `AER_ARRAY_N;
  parameter int ARRAY_W    = `AER_ARRAY_N;
  parameter int STRIPE_H   = 4;    // T — 버퍼 행 수 = 타일 높이
  parameter int TILE_W     = 4;    // W — 타일 폭
  parameter int DENSITY_TH = 4;    // 이 값 이상이면 MASK

  // ── 파생 ──
  localparam int N_STRIPES  = ARRAY_H / STRIPE_H;
  localparam int N_TILECOL  = ARRAY_W / TILE_W;
  localparam int TILE_PIX   = STRIPE_H * TILE_W;    // 16
  localparam int ROW_BITS   = $clog2(ARRAY_H);
  localparam int COL_BITS   = $clog2(ARRAY_W);
  localparam int STRP_BITS  = $clog2(N_STRIPES);
  localparam int TCOL_BITS  = $clog2(N_TILECOL);
  localparam int POS_BITS   = $clog2(TILE_PIX);     // 4

  // ── 패킷 (스펙 §5, 크기에 따라 유도) ──
  localparam int TYPE_FIELD = 3;
  localparam int PAY_FIELD  = 16;   // MASK 1워드 조건: >= TILE_PIX
  localparam int AUX_FIELD  = 3;

  // 타일 주소는 [스트라이프 | 타일열] 이다. 64/128 과 비트 호환을 유지하려고
  // 하한 10 을 둔다 — 그래야 기존 결과를 다시 재지 않아도 된다.
  localparam int ADDR_NEED  = STRP_BITS + TCOL_BITS;
  localparam int ADDR_FIELD = (ADDR_NEED > 10) ? ADDR_NEED : 10;

  localparam int WORD_W     = TYPE_FIELD + ADDR_FIELD + PAY_FIELD + AUX_FIELD;

  // ── 크기 적합성 (elaborate 시점 검사) ──
  // 이제 ADDR_SLACK 은 구조상 항상 >= 0 이지만, 검사는 남겨 둔다.
  // TILE_W/STRIPE_H 를 바꾸면 다시 음수가 될 수 있다.
  localparam int ADDR_SLACK = ADDR_FIELD - ADDR_NEED;

  // MASK 가 1워드에 들어가려면 마스크 비트가 payload 에 맞아야 한다 (D2 근거).
  localparam int MASK_BITS  = TILE_PIX;
  localparam int MASK_SLACK = PAY_FIELD - MASK_BITS;    // 음수면 안 된다

  typedef enum logic [2:0] {
    T_MASK_ON  = 3'b000,
    T_MASK_OFF = 3'b001,
    T_SGL_ON   = 3'b010,
    T_SGL_OFF  = 3'b011,
    T_COUNT    = 3'b100,
    T_FLAG     = 3'b101,
    T_CTX      = 3'b110   // 2차 좌표변환 예약
  } pkt_type_e;

  // [WORD_W-1 : WORD_W-3] type | addr | payload | [2:0] aux
  function automatic logic [WORD_W-1:0] pack_word(
      input logic [2:0]            ty,
      input logic [ADDR_FIELD-1:0] addr,
      input logic [PAY_FIELD-1:0]  payload,
      input logic [AUX_FIELD-1:0]  aux);
    pack_word = {ty, addr, payload, aux};
  endfunction

endpackage
