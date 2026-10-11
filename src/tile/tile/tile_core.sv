// rtl/tile/tile_core.sv
// 코어 B — 2D 타일 기반 밀도 적응 readout.
// 스트라이프 중재 -> 4행 순차 읽기(버퍼 적재) -> 타일열 스캔 -> 밀도 판정 -> 인코딩
//
// ── 왜 스트라이프 버퍼인가 ──
// 2D 타일을 물리적으로 읽으려면 원래 m x T 개의 배선이 필요하다(설계 스펙 §3.0).
// 대신 행을 한 번에 하나씩 병렬로 읽어 T=4 행짜리 레지스터 버퍼에 쌓고, 버퍼
// 안에서 타일을 잘라낸다. 배선은 baseline 과 똑같이 128비트 하나면 된다.
// 대가는 스트라이프당 4사이클의 읽기 지연이다.
//
// ── 워드 수 규칙 (골든 모델과 반드시 일치해야 함) ──
// model/aer_model.py 의 tile_packed_words:
//     per_word   = payload(16) / pos_bits(4) = 4
//     mask_words = ceil(mask_bits(16) / 16)  = 1
//     k >= DENSITY_TH(4) 면 MASK 1워드, 아니면 ceil(k/4) 워드
// k <= 3 일 때 ceil(k/4) = 1 이므로 → **비어 있지 않은 타일은 언제나 정확히 1워드**.
// MASK/SINGLE 선택은 워드의 '내용'만 바꾸고 '개수'는 바꾸지 않는다.
// 그래서 이 FSM 은 타일당 워드를 하나만 낸다.
//
// drain_en: 0 이면 중재를 정지시켜 event_latch 에 이벤트만 쌓이게 한다
//           (골든이 정적 프레임 모델이라 주입과 배출이 겹치면 안 된다 —
//            baseline_core.sv 의 같은 주석 참고).
module tile_core
  import aer_pkg::*;
(
    input  wire                clk,
    input  wire                rst_n,
    input  wire                drain_en,
    input  wire                ev_vld,
    input  wire [ROW_BITS-1:0] ev_row,
    input  wire [COL_BITS-1:0] ev_col,
    output logic               w_vld,
    output logic [WORD_W-1:0]  w_data,
    input  wire                w_rdy,
    output logic               idle
);
  localparam int SGL_PER_WORD = PAY_FIELD / POS_BITS;      // 4
  localparam int RIXW         = $clog2(STRIPE_H);          // 2

  typedef enum logic [1:0] { S_IDLE, S_READ, S_SCAN, S_EMIT } st_e;
  st_e st;

  // ── 래치 ──
  logic [ARRAY_H-1:0]   row_any;
  logic [N_STRIPES-1:0] strp_any;
  logic [ARRAY_W-1:0]   rd_data;
  logic [ROW_BITS-1:0]  rd_row;
  logic                 clr_vld;
  logic [ARRAY_W-1:0]   clr_mask;

  event_latch lat (.clk(clk), .rst_n(rst_n),
    .ev_vld(ev_vld), .ev_row(ev_row), .ev_col(ev_col),
    .clr_vld(clr_vld), .clr_row(rd_row), .clr_mask(clr_mask),
    .rd_row(rd_row), .rd_data(rd_data),
    .row_any(row_any), .strp_any(strp_any));

  // ── 스트라이프 중재 ──
  logic [STRP_BITS-1:0] sid;
  logic                 svld, stake;

  rr_arbiter #(.N(N_STRIPES)) arb (.clk(clk), .rst_n(rst_n),
    .req(strp_any & {N_STRIPES{drain_en}}),
    .take(stake), .grant_id(sid), .grant_vld(svld));

  // ── 스트라이프 버퍼 (T x m 레지스터) ──
  logic [ARRAY_W-1:0]   sbuf [STRIPE_H];
  logic [STRP_BITS-1:0] cur_s;
  logic [RIXW-1:0]      rix;      // 읽는 중인 행 오프셋 0..3
  logic [TCOL_BITS:0]   tix;      // 스캔 중인 타일열 0..32 (32 = 끝)

  wire [TCOL_BITS-1:0] tc = tix[TCOL_BITS-1:0];

  assign idle   = (st == S_IDLE) && !svld;
  assign stake  = (st == S_IDLE) && svld;
  assign rd_row = (st == S_READ) ? {cur_s, rix} : {sid, {RIXW{1'b0}}};

  // ── 읽은 행을 같은 사이클에 클리어한다 ──
  // ★ 등록(registered) 클리어를 쓰면 안 된다. S_READ 는 매 사이클 rix 를 올리므로
  //   한 사이클 늦은 클리어는 rd_row 가 이미 다음 행으로 옮겨간 뒤에 도착해
  //   **엉뚱한 행을 지운다**. baseline_core 는 한 행에 머무르므로 등록 클리어가
  //   안전했지만 여기서는 아니다. 조합으로 만들어 읽는 그 행을 지운다.
  //   (event_latch 가 클록 엣지에 등록하므로 실제 클리어는 다음 엣지에 일어나되
  //    대상 행은 지금 읽고 있는 행으로 고정된다. 같은 사이클에 같은 행으로
  //    이벤트가 오면 event_latch 의 set-우선 로직이 살려준다.)
  //
  // ── (|rd_data) 를 뺀 이유 — 타이밍 ──
  // 원래는 `(st == S_READ) && (|rd_data)` 였다. 지울 게 없으면 클리어를
  // 토글하지 않으려는 전력 최적화였는데, **정확성에는 필요 없다**:
  // event_latch 는 `flags[clr_row] <= flags[clr_row] & ~clr_mask | ...` 로
  // 쓰므로 clr_mask 가 0 이면 그냥 무동작 쓰기다.
  //
  // 그런데 이 항이 임계 경로의 피드백 루프 안에 있었다. 64x64 3.0ns 합성에서
  // 잰 경로가 이렇다 (40단, 3,084 ps):
  //     flags -> 64:1 행 읽기 먹스 -> |rd_data (64입력 OR)
  //           -> clr_vld -> 팬아웃 64 브로드캐스트 -> 행 디코드 -> flags
  // 64입력 OR 리듀스와 그 브로드캐스트가 924 ps 를 먹고 있었다.
  // 대가는 S_READ 마다 클리어 인에이블이 토글하는 것 — 동적 전력이 조금 는다.
  assign clr_vld  = (st == S_READ);
  assign clr_mask = rd_data;

  // ── 현재 타일의 16비트 마스크와 개수 ──
  logic [TILE_PIX-1:0] tmask;
  logic [POS_BITS:0]   tcnt;

  always_comb begin : p_tmask
    integer b, p, i;
    tmask = '0;
    for (b = 0; b < STRIPE_H; b = b + 1)
      for (p = 0; p < TILE_W; p = p + 1)
        tmask[b*TILE_W + p] = sbuf[b][tc*TILE_W + p];
    tcnt = '0;
    for (i = 0; i < TILE_PIX; i = i + 1)
      if (tmask[i]) tcnt = tcnt + 1'b1;
  end

  // ── SINGLE payload: 활성 위치를 낮은 것부터 슬롯에 채운다 ──
  // baseline_core 의 슬롯 채우기와 같은 패턴(검증됨). k<=3 일 때만 쓰이지만
  // 슬롯은 4개 있으므로 남는 슬롯은 0 으로 남는다 — 유효 개수는 aux 로 보낸다.
  integer sslot, sq, scnt;
  logic [PAY_FIELD-1:0] sgl_pay;
  logic [TILE_PIX-1:0]  srest;

  always_comb begin
    sgl_pay = '0;
    srest   = tmask;
    scnt    = 0;
    for (sslot = 0; sslot < SGL_PER_WORD; sslot = sslot + 1) begin
      for (sq = 0; sq < TILE_PIX; sq = sq + 1) begin
        if (srest[sq] && scnt == sslot) begin
          sgl_pay[sslot*POS_BITS +: POS_BITS] = sq;
          srest[sq] = 1'b0;
          scnt      = scnt + 1;
        end
      end
    end
  end

  // ── 빈 타일 건너뛰기 ──
  // 초안은 S_SCAN 에서 타일열 32개를 한 칸씩 훑었다. 비어 있어도 1사이클씩
  // 쓰므로 스트라이프마다 최소 32사이클이 든다 — 희소 자극에서 baseline 대비
  // 5.8배 느렸다(측정값 924 vs 160). 어느 타일열이 비었는지 미리 뽑아
  // 다음 비어있지 않은 곳으로 바로 건너뛴다.
  logic [N_TILECOL-1:0] tile_any;
  integer ta_t, ta_b, ta_p;

  always_comb begin
    for (ta_t = 0; ta_t < N_TILECOL; ta_t = ta_t + 1) begin
      tile_any[ta_t] = 1'b0;
      for (ta_b = 0; ta_b < STRIPE_H; ta_b = ta_b + 1)
        for (ta_p = 0; ta_p < TILE_W; ta_p = ta_p + 1)
          tile_any[ta_t] = tile_any[ta_t] | sbuf[ta_b][ta_t*TILE_W + ta_p];
    end
  end

  // tix 이상에서 가장 낮은 비어있지 않은 타일열. 내림차순 순회라 낮은 쪽이 이긴다.
  logic [TCOL_BITS:0] next_t;
  logic               next_vld;
  integer             nt;

  // nt 는 integer 이므로 nt[TCOL_BITS:0] 같은 상수 부분선택을 쓰면 안 된다 —
  // Icarus 가 "sorry: constant selects in always_* processes" 를 뱉는다
  // (rr_arbiter 에서 같은 문제로 재작성한 전례). nt 범위가 0..31 이라
  // 6비트 next_t 에 그냥 대입하면 자연 절단되어 결과가 같다.
  always_comb begin
    next_vld = 1'b0;
    next_t   = N_TILECOL;
    for (nt = N_TILECOL-1; nt >= 0; nt = nt - 1)
      if (tile_any[nt] && nt >= tix) begin
        next_vld = 1'b1;
        next_t   = nt;
      end
  end

  // 타일 주소: [스트라이프(5) | 타일열(5)] 를 10비트 addr 필드에 넣는다
  wire [ADDR_FIELD-1:0] tile_addr =
      {{(ADDR_FIELD-STRP_BITS-TCOL_BITS){1'b0}}, cur_s, tc};

  // valid/ready 계약 — baseline_core 와 동일한 이유 (T6 에서 발견된 버그)
  wire out_stall = w_vld && !w_rdy;

  always_ff @(posedge clk or negedge rst_n) begin : p_tile_seq
    integer i;
    if (!rst_n) begin
      st <= S_IDLE; w_vld <= 1'b0; w_data <= '0;
      rix <= '0; tix <= '0; cur_s <= '0;
      for (i = 0; i < STRIPE_H; i = i + 1) sbuf[i] <= '0;
    end else begin
      if (w_vld && w_rdy) w_vld <= 1'b0;

      if (!out_stall) begin
        case (st)
          S_IDLE: if (svld) begin
            cur_s <= sid;
            rix   <= '0;
            st    <= S_READ;
            for (i = 0; i < STRIPE_H; i = i + 1) sbuf[i] <= '0;
          end

          S_READ: begin
            sbuf[rix] <= rd_data;
            if (rix == STRIPE_H-1) begin
              tix <= '0;
              st  <= S_SCAN;
            end else begin
              rix <= rix + 1'b1;
            end
          end

          S_SCAN: begin
            // 빈 타일열은 아예 들르지 않는다 — 다음 비어있지 않은 곳으로 점프.
            if (!next_vld) begin
              st <= S_IDLE;              // 이 스트라이프에 남은 타일 없음
            end else begin
              tix <= next_t;
              st  <= S_EMIT;
            end
          end

          S_EMIT: begin
            w_vld  <= 1'b1;
            // 밀도 판정: k >= DENSITY_TH 면 마스크 통째로, 아니면 위치 나열.
            // 어느 쪽이든 1워드다 (위 헤더 주석 참고).
            w_data <= (tcnt >= DENSITY_TH)
                    ? pack_word(T_MASK_ON, tile_addr, tmask, 3'b000)
                    : pack_word(T_SGL_ON,  tile_addr, sgl_pay,
                                {1'b0, tcnt[1:0] - 2'b01});   // aux = k-1
            tix <= tix + 1'b1;
            st  <= S_SCAN;
          end

          default: st <= S_IDLE;
        endcase
      end
    end
  end
endmodule
