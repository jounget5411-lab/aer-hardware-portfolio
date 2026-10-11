// syn/wrappers/hier16_nm.sv
// hier16_readout_system 을 ENABLE_METRICS=0 으로 박아 놓은 합성용 래퍼.
//
// ── 왜 필요한가 ──
// ENABLE_METRICS 는 `define 이 아니라 모듈 파라미터다. read_hdl -define 으로
// 넘길 수 없고, Genus 의 elaborate -parameters 문법은 버전마다 달라 여기서
// 검증할 수 없다. 파라미터를 박은 래퍼를 top 으로 쓰면 툴 버전과 무관하다.
//
// ── 왜 계측을 꺼야 하는가 ──
// 우리 baseline/tile 코어에는 계측 카운터가 아예 없다. 팀원 설계만
// 12 x 32비트 카운터와 팝카운트 Wallace 트리를 달고 합성하면 면적 비교가
// 왜곡된다. 팀원도 RTL 주석에 그렇게 적어 뒀다:
//     "Research observability is useful in simulation but materially
//      distorts an ASIC core-area comparison."
// 즉 ENABLE_METRICS=0 이 공정한 비교 조건이다.
//
// 3.0ns 실측에서 계측 경로가 최악(-243 ps)이었고 라우터가 5 ps 뒤(-238)였다.
// 그래서 라우터만 트리로 고쳤을 때 fmax 가 안 움직였다 — 둘 다 빼야 한다.
// 이 래퍼가 그 나머지 절반이다.
//
// ── 아직 켜 둔 것 ──
// ENABLE_STALLED_PAYLOAD_CHECK 는 1 로 뒀다. 입력이 스톨된 동안 값이 바뀌지
// 않았는지 보는 프로토콜 검사기이고, source_protocol_error 를 만든다.
// 이것도 관측용이고 stalled_input_x/y_q 등으로 약 210 플롭을 쓴다.
// 다만 한 번에 변수 하나만 바꿔야 원인 귀속이 되므로 여기서는 손대지 않는다.
// 이것까지 재고 싶으면 아래 파라미터를 0 으로 바꿔 별도 구성으로 돌릴 것.
//
// 최상위 이름이 hier16_nm 이므로 CFG=hier16_nm / hier16_tree_nm 에서
// set top hier16_nm 으로 쓴다. 파일은 rtl_tak/ 와 rtl_tak_tree/ 어느 쪽에도
// 넣지 않는다 — 두 트리를 팀원 원본 그대로 유지하기 위해서다.

`timescale 1ns/1ps

// ── 이 사본이 hier16_nm.sv 와 다른 점 ──
// DEPTH 를 컴파일 시 define 으로 받는다. 크기별 래퍼 파일을 복제하지 않으려는
// 것이다. 모듈 이름은 그대로 hier16_nm 이라 CFG 도 그대로 쓴다.
//   -define HIER16_DEPTH=4  ->  4**4 = 256x256
//   -define HIER16_DEPTH=5  ->  4**5 = 1024x1024
`ifndef HIER16_DEPTH
  `define HIER16_DEPTH 3
`endif

// ── LANES 도 define 으로 받는다 ──
// 면적 비교를 정당하게 하려면 입력 레인 폭을 맞춰야 한다. hier16 을 LANES=16
// 으로 합성하면 배치 FIFO 8단 + 16레인 이벤트 라우터가 면적에 포함되는데,
// 비교 대상인 tile 은 1레인이라 그 하드웨어가 아예 없다. 즉 지금까지의
// 면적 비교는 hier16 에 불리하고 tile 의 처리율에는 불리했다.
//   -define HIER16_LANES=1   ->  판독 구조만의 순수 면적 비교
`ifndef HIER16_LANES
  `define HIER16_LANES 16
`endif

module hier16_nm #(
    parameter integer DEPTH            = `HIER16_DEPTH,
    parameter integer LANES            = `HIER16_LANES,
    parameter integer BATCH_FIFO_DEPTH = 8,
    parameter integer ENABLE_STALLED_PAYLOAD_CHECK = 1
) (
    input  logic clk,
    input  logic rst_n,
    input  logic status_clear,

    input  logic                          in_valid,
    output logic                          in_ready,
    input  logic [LANES-1:0]              in_lane_valid,
    input  logic [LANES-1:0][2*DEPTH-1:0] in_x,
    input  logic [LANES-1:0][2*DEPTH-1:0] in_y,
    input  logic                          in_eow,

    output logic        frame_valid,
    input  logic        frame_ready,
    output logic        frame_nonempty,
    output logic [31:0] frame_id,

    output logic [15:0] out_data,
    output logic        out_valid,
    input  logic        out_ready,
    output logic        out_last,

    output logic        init_done,
    output logic        service_busy,
    output logic        frame_accepted,
    output logic [31:0] accepted_frame_id,
    output logic        frame_done,
    output logic [31:0] completed_frame_id,
    output logic        input_backpressure_seen,
    output logic        source_protocol_error
);

    // 계측 포트는 여기서 끊는다. ENABLE_METRICS=0 이면 내부 generate 가
    // 카운터와 팝카운트 트리를 구조적으로 제거하고 이 포트들을 0 으로 묶는다.
    // 밖으로 내보내지 않으므로 합성에서 그대로 사라진다.
    /* verilator lint_off UNUSED */
    logic [31:0] nc_occurrences, nc_unique_pixels, nc_build_cycles;
    logic [31:0] nc_send_cycles, nc_payload_words, nc_service_cycles;
    /* verilator lint_on UNUSED */

    hier16_readout_system #(
        .DEPTH            (DEPTH),
        .LANES            (LANES),
        .BATCH_FIFO_DEPTH (BATCH_FIFO_DEPTH),
        .ENABLE_METRICS   (0),
        .ENABLE_STALLED_PAYLOAD_CHECK (ENABLE_STALLED_PAYLOAD_CHECK)
    ) u_sys (
        .clk                     (clk),
        .rst_n                   (rst_n),
        .status_clear            (status_clear),

        .in_valid                (in_valid),
        .in_ready                (in_ready),
        .in_lane_valid           (in_lane_valid),
        .in_x                    (in_x),
        .in_y                    (in_y),
        .in_eow                  (in_eow),

        .frame_valid             (frame_valid),
        .frame_ready             (frame_ready),
        .frame_nonempty          (frame_nonempty),
        .frame_id                (frame_id),

        .out_data                (out_data),
        .out_valid               (out_valid),
        .out_ready               (out_ready),
        .out_last                (out_last),

        .init_done               (init_done),
        .service_busy            (service_busy),
        .frame_accepted          (frame_accepted),
        .accepted_frame_id       (accepted_frame_id),
        .frame_done              (frame_done),
        .completed_frame_id      (completed_frame_id),
        .input_backpressure_seen (input_backpressure_seen),
        .source_protocol_error   (source_protocol_error),

        .last_occurrences        (nc_occurrences),
        .last_unique_pixels      (nc_unique_pixels),
        .last_build_cycles       (nc_build_cycles),
        .last_send_cycles        (nc_send_cycles),
        .last_payload_words      (nc_payload_words),
        .last_service_cycles     (nc_service_cycles));

endmodule
