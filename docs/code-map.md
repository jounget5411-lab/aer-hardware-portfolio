# 코드 지도

## Hier16

| 파일 | 내용 |
|---|---|
| [readout system](../src/hier16/rtl/hier16_readout_system.sv) | frame lifecycle, capture/build/send와 recovery 연결 |
| [batch FIFO](../src/hier16/rtl/hier16_batch_fifo.sv) | atomic coordinate batch 보존 |
| [event router](../src/hier16/rtl/hier16_event_router.sv) | bank별 OR merge, 충돌 직렬화 |
| [leaf store](../src/hier16/rtl/hier16_leaf_store.sv) | ping-pong spatial bank 집합 |
| [leaf spatial bank](../src/hier16/rtl/hier16_leaf_spatial_bank.sv) | bank memory, startup/recovery scrub |
| [dirty directory](../src/hier16/rtl/hier16_dirty_directory.sv) | sparse build 대상 기록 |
| [tree builder](../src/hier16/rtl/hier16_tree_builder.sv) | frozen leaf에서 bottom-up summary 구성 |
| [summary store](../src/hier16/rtl/hier16_summary_store.sv) · [node backend](../src/hier16/rtl/hier16_node_backend.sv) | level memory 접근과 request/response 처리 |
| [DFS encoder](../src/hier16/rtl/hier16_dfs_encoder.sv) · [decoder](../src/hier16/rtl/hier16_dfs_decoder.sv) | 고정폭 stream 생성·독립 복원 |
| [1R1W](../src/hier16/rtl/hier16_sram_1r1w.sv) · [1RW](../src/hier16/rtl/hier16_sram_1rw.sv) | technology-neutral SRAM 경계 |
| [합성 wrapper](../src/hier16/wrapper/hier16_nm_scal.sv) | DEPTH/LANES define, metrics-off top |

## Tile

| 파일 | 내용 |
|---|---|
| [tile core](../src/tile/tile/tile_core.sv) | stripe buffer, nonempty tile 선택과 packet 생성 |
| [package](../src/tile/common/aer_pkg.sv) | 해상도별 주소·packet field 폭 |
| [event latch](../src/tile/common/event_latch.sv) | pixel pending과 row 접근 |
| [arbiter](../src/tile/common/rr_arbiter.sv) | request 선택과 다음 pending 검색 |
| [FIFO](../src/tile/common/out_fifo.sv) · [transmitter](../src/tile/common/aer_tx.sv) · [top](../src/tile/top_tile.sv) | buffering과 송신 wrapper |

## 검증

[7개 self-checking TB](../src/hier16/tb)는 ingress, decoder 오류, node backend 오류, reset, recovery, standalone encoder, end-to-end system을 구분합니다. [Python reference](../src/hier16/analysis/hier16_reference.py)는 recursive/iterative encoder와 별도 decoder를 교차검증합니다. [회귀 scripts](../src/hier16/scripts)는 오류 exit에서 중단하는 원본을 보존했습니다.

소스는 제출 RTL 및 보존 개발본이며 포트폴리오를 위해 새로운 RTL을 만들어 넣지 않았습니다. [출처와 변경 여부](provenance.md), [검증 상태와 실행 조건](verification.md)을 함께 제공합니다.

[처음으로](../README.md)
