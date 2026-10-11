# 결과와 구조 선택

이 문서는 **RTL simulation, 합성, 물리구현, 계산·외삽**을 구분합니다. 기본 근거는 2026년 8월 27일 제출 준비 시점의 보고서와 로그입니다. 포트폴리오 정리 과정에서 새로운 ASIC 실행을 수행한 것은 아닙니다.

## 1. RTL payload와 배출 cycle

동일한 다섯 directed pattern(가로·세로·대각선 edge, sparse, blob)을 사용했습니다. 테스트 이름이 같아도 배열 크기에 따라 실제 입력 수가 확대됩니다. 입력 좌표와 decoder 복원 대상은 binary occupancy입니다.

| 배열 | Tile payload bit | Hier16 payload bit | Hier16 bit 감소 | Tile drain cycle | Hier16 1-lane drain cycle |
|---|---:|---:|---:|---:|---:|
| 64×64 | 1,504 | 1,104 | 26.6% | 238 | 199 |
| 256×256 | 8,092 | 6,096 | 24.7% | 1,052 | 756 |
| 1024×1024 | 65,626 | 41,584 | 36.6% | 5,728 | 6,563 |

자료: [64](../evidence/benchmark/64x64) · [256](../evidence/benchmark/256x256) · [1024](../evidence/benchmark/1024x1024). Hier16 cycle은 **각 로그의 1-lane 입력 모드로 통일**했습니다. 제출 발표표는 64에 1L, 256·1024에 16L cycle을 혼용했으므로 그대로 옮기지 않았습니다. Hier16 TB의 물리 입력 port는 16 lanes이며 +lanes=1에서 beat당 입력을 하나로 제한합니다.

native word는 Tile 32·34·38 bit, Hier16 16 bit입니다. metadata, serializer, PHY, protocol overhead를 포함한 동일 physical link 비교는 아닙니다. 위 합계는 실제 DVS workload 평균이 아니라 선택한 다섯 자극의 합입니다.

1024에서 Hier16의 edge 세 종류와 blob 합은 1,656 cycle인 반면, sparse는 4,907 cycle입니다. sparse tree scan이 3,652 cycle을 차지했습니다. 따라서 **bit는 감소하지만 모든 입력의 latency가 개선되는 것은 아닙니다.**

## 2. Genus 합성 보고서

도구는 Genus 23.14-s090_1, library 표기는 slow_vdd1v0, operating condition은 PVT_0P9V_125C입니다. 보고서의 timing-library cell area와 시험한 target period를 기록했습니다.

| 배열·구조 | 실제 top / 구성 | 시험 통과 target | Cell area (µm²) | 근거 |
|---|---|---:|---:|---|
| 64 Tile | `top_tile` full wrapper | 2.7 ns | 56,051.389 | [원 보고서](../evidence/synthesis/tile_full_rtl64_sion_xrun_2p7) |
| 64 Hier16 | `hier16_nm`, DEPTH 3 / LANES 1 | 3.2 ns | 86,313.550 | [원 보고서](../evidence/synthesis/hier16_nm_scal_d3_l1_3p2) |
| 256 Tile | `tile_core` bare core | 3.3 ns | 864,747.616 | [원 보고서](../evidence/synthesis/tile_bare_rtl_sion_scal_n256_3p3) |
| 256 Hier16 | `hier16_nm`, DEPTH 4 / LANES 1 | 3.8 ns | 1,041,730.529 | [원 보고서](../evidence/synthesis/hier16_nm_scal_d4_l1_3p8) |

`1/target period`는 nominal frequency일 뿐 post-route·실리콘 최대 주파수가 아닙니다. wrapper·FIFO·ping-pong memory 등 top 경계가 완전히 같지 않으므로 수치 차이를 구조 자체의 동등 조건 PPA 우열로 확정하지 않습니다. 1024 합성은 완료되지 않았으며 당시 발표의 1024 면적·주파수·누설 값은 외삽입니다.

## 3. Innovus 물리구현 기록

64의 대표 run은 각각 완화한 target과 top 경계에서 마감했습니다. 자료는 Innovus 자체 분석 결과입니다.

| 대표 run | Setup slack | Hold slack | DRC |
|---|---:|---:|---:|
| baseline 64, 4.1 ns | +0.016 ns | +0.031 ns | 0 |
| Tile 64, 3.8 ns | +0.005 ns | +0.030 ns | 0 |
| Hier16 64, 4.6 ns | +0.019 ns | +0.029 ns | 0 |
| Tile 256, 4.7 ns | +0.001 ns | +0.014 ns | 5 |
| Hier16 256, 5.4 ns | −0.033 ns | +0.025 ns | 10 |

[원 setup·hold·DRC 보고서](../evidence/physical). 256은 timing·DRC 마감 완료 결과가 아닙니다. 합성보다 주기를 완화했고 I/O delay를 그대로 유지한 조건도 있어, 합성 target의 post-route 통과로 연결하지 않습니다. 별도 STA와 SDF 역주석 검증을 완료한 결과도 아닙니다.

## 4. 구조 선택과 다음 단계

- **64:** 배출 시간이 비슷한 조건에서 Tile의 단순성과 작은 회로 비용을 우선했습니다.
- **256:** Hier16의 payload 감소와 배출 시간 이점을 선택하되 면적 증가와 미완료 P&R을 함께 기록했습니다.
- **1024:** clustered traffic과 link bit가 우선이면 Hier16이 유력합니다. random sparse latency가 우선이면 Tile 또는 flat-address fallback을 검토해야 합니다.

compiled SRAM, 공통 serializer/PHY, 실제 DVS trace, sparse fallback, 더 촘촘한 dirty directory는 후속 과제입니다. 개선 예상치를 실제 RTL·PPA 성과로 넣지 않았습니다.

[처음으로](../README.md)
