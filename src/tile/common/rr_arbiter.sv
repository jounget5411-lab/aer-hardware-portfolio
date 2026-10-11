// rtl/common/rr_arbiter.sv
// 라운드로빈 중재기 — Boahen(2004) 아비터 트리를 동기로 이식한 판.
// N 은 임의의 값이면 된다 (2의 거듭제곱이 아니어도 동작한다).
//
// ── 왜 다시 썼나 ──
// 초판은 평면 우선순위 인코더였다:
//     for (i = 0; i < N; i = i + 1)
//       if (req2[ptr+i+1] && !grant_vld) ...   <- !grant_vld 가 N번을 직렬로 엮음
// `!grant_vld` 가 반복 전체에 직렬 의존성을 만들어 합성기가 트리가 아니라
// **리플 체인**으로 펼쳤다. 실측(baseline, N=128)에서 임계 경로 4,707 ps 중
// **2,532 ps(54%)** 를 이것이 먹었다 — Boahen 원안의 7단보다도 깊었다.
//
// ── 구조 ──
// 트리는 두 갈래로 쓴다:
//   above = ptr 보다 큰 인덱스의 요청만 남긴 것
//   1) above 의 최하위 셋 비트를 트리로 찾는다  -> 있으면 그것이 승자
//   2) 없으면 랩어라운드: req 전체의 최하위 셋 비트
// 이것은 "ptr+1 부터 순회하며 첫 요청자" 와 **정확히 같다**. 즉 평면 라운드로빈
// 의미를 그대로 보존한다 — 서비스 순서도, D6 에서 측정한 지연 특성도 같다.
//
// 노드마다 토글 비트를 두는 원안 방식도 가능하지만 그쪽은 **서비스 속도가
// 불균등**해진다(희소한 서브트리의 클라이언트가 더 자주 받는다). 굶주림은
// 없지만 평면 RR 과 동작이 달라져 D6 결론과 테스트벤치를 다시 맞춰야 한다.
// 마스크 방식은 트리 인코더를 2개 쓰는 대신 그 문제가 없다.
//
// ── 원안에서 걷어낸 것 ──
// Boahen 의 노드는 뮤텍스(교차결합 NAND + 메타안정 필터)로 **진짜 동시 도착**을
// 해소한다. 동기 설계에는 그 문제가 없다 — 모든 요청이 클록 엣지에 정렬되므로
// "동시"라는 상태가 존재하지 않는다. 뮤텍스는 RTL 로 합성되지도 않는다.

// 최하위 셋 비트의 인덱스를 트리로 찾는다. 상태 없음, 순수 조합.
// 깊이는 상향 OR 트리 log2(N) + 하향 선택 log2(N).
module lsb_tree #(
    parameter int N = 32
) (
    input  wire [N-1:0]              in,
    output logic [(N>1?$clog2(N):1)-1:0] idx,
    output logic                     vld
);
  localparam int IDW = (N > 1) ? $clog2(N) : 1;
  // N 이 2의 거듭제곱이 아니어도 되도록 다음 거듭제곱까지 패딩한 트리를 만든다.
  // 남는 잎은 0 으로 묶여 절대 선택되지 않으므로 합성에서 그대로 잘려 나간다.
  // ($clog2 는 올림이므로 1<<$clog2(N) 이 N 이상인 최소 거듭제곱이다.)
  localparam int NP = 1 << ((N > 1) ? $clog2(N) : 1);

  // 힙 인덱싱: 노드 1 = 루트, 노드 i 의 자식은 2i·2i+1, 잎은 NP..2NP-1.
  logic [2*NP-1:0] nany;  // nany[i] = 서브트리 i 에 1 이 있다
  logic [2*NP-1:0] ngr;   // ngr[i]  = 서브트리 i 가 선택됐다


  // 상향
  // ⚠ always_comb 안에서 상수 인덱스 대입(nany[0] = ...)을 쓰면 Icarus 가
  //   "sorry: constant selects in always_* processes" 를 뱉는다. 변수 인덱스
  //   (nany[2*i])는 괜찮다. 그래서 벡터 전체를 '0 으로 깐 뒤 루프로만 채운다.
  always_comb begin : p_nany
    integer i;
    nany = '0;                       // 패딩된 잎(N..NP-1)은 여기서 0 으로 남는다
    for (i = 0; i < N; i = i + 1)
      nany[NP+i] = in[i];
    for (i = NP-1; i >= 1; i = i - 1)
      nany[i] = nany[2*i] | nany[2*i+1];
  end

  assign vld = nany[1];

  // 하향 — 왼쪽(낮은 인덱스)에 있으면 무조건 왼쪽. 그래서 "최하위" 가 나온다.
  // 노드 i 의 부모는 i/2 < i 이므로 오름차순이면 부모가 먼저 확정된다.
  // 루트(ngr[1])는 별도 wire 로 둔다 — 위와 같은 상수 인덱스 제약 때문이다.
  wire root_sel = nany[1];
  logic pg;                 // 부모의 선택 여부

  always_comb begin : p_ngr
    integer i;
    ngr = '0;
    for (i = 1; i < NP; i = i + 1) begin
      pg = (i == 1) ? root_sel : ngr[i];
      ngr[2*i]   = pg &  nany[2*i];
      ngr[2*i+1] = pg & ~nany[2*i];
    end
  end

  // 잎의 one-hot 을 이진 인덱스로. 비트마다 OR 트리.
  // (i >> k) & 1 로 자리를 판별한다 — integer 상수 부분선택(i[k])을 쓰면
  // Icarus 가 "sorry: constant selects in always_*" 를 뱉는다.
  always_comb begin : p_idx
    integer i, k;
    idx = '0;
    for (k = 0; k < IDW; k = k + 1)
      for (i = 0; i < N; i = i + 1)      // 패딩 잎은 볼 필요 없다
        if (((i >> k) & 1) != 0)
          idx[k] = idx[k] | ngr[NP+i];
  end
endmodule


module rr_arbiter #(
    parameter int N = 32
) (
    input  wire                  clk,
    input  wire                  rst_n,
    input  wire [N-1:0]          req,
    input  wire                  take,       // 1이면 이번 승인을 소비하고 포인터 이동
    output logic [(N>1?$clog2(N):1)-1:0] grant_id,
    output logic                         grant_vld
);
  localparam int IDW = (N > 1) ? $clog2(N) : 1;

  logic [IDW-1:0] ptr;        // 마지막으로 승인한 인덱스
  logic [N-1:0]   above;      // ptr 보다 큰 인덱스의 요청만
  integer j;

  always_comb
    for (j = 0; j < N; j = j + 1)
      above[j] = req[j] & (j > ptr);

  logic [IDW-1:0] id_hi, id_lo;
  logic           vld_hi, vld_lo;

  lsb_tree #(.N(N)) u_hi (.in(above), .idx(id_hi), .vld(vld_hi));
  lsb_tree #(.N(N)) u_lo (.in(req),   .idx(id_lo), .vld(vld_lo));

  // ptr 위쪽에 있으면 그것, 없으면 랩어라운드해서 전체 최하위
  assign grant_vld = vld_lo;
  assign grant_id  = vld_hi ? id_hi : id_lo;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)                 ptr <= '0;
    else if (take && grant_vld) ptr <= grant_id;
  end
endmodule
