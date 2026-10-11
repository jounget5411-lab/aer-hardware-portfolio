# 검증 상태와 재현 방법

## 제출 당시 기록과 이번 확인

| 구분 | 도구·대상 | 판정 |
|---|---|---|
| 제출 직전 benchmark | Xcelium 23.09-s013, 64·256·1024 × baseline·Tile·Hier16 1L·Hier16 16L × 5 directed patterns | 보존 stdout에서 **60-case PASS** 확인 |
| 이번 reference 재실행 | Python, recursive·iterative encoder와 independent decoder | **39 exact cases PASS** |
| 이번 ingress simulation | 새로 생성된 VVP, FIFO/router self-checking TB | 7 batches·28 updates·max parallel 12, simulation PASS |
| 이번 Icarus compiler 종료 | Icarus Verilog 14.0 development build | 유효 VVP 생성 후 Windows access-violation exit `-1073741819` 반환 |
| 이번 전체 RTL 회귀 | 원본 script는 compiler nonzero에서 정지 | **전체 재실행 PASS로 표기하지 않음** |
| 이번 ASIC 실행 | Xcelium·Genus·Innovus | 새로 실행하지 않음. 보존 보고서만 검토 |

ingress VVP의 실행 성공과 compiler의 비정상 종료를 별도 기록했습니다. compile failure를 무시하는 우회 script는 추가하지 않았습니다. 보존된 full regression 결과와 현재 환경에서 새로 실행한 검증을 동일한 결과로 섞지 않습니다.

## Python reference

저장소 root에서:

```sh
python src/hier16/analysis/hier16_reference.py
```

seed는 `20260822`입니다. 64·256·1024의 empty, single pixel, ROI, edge, deterministic random, full occupancy를 포함한 39개 case에서 세 구현의 stream과 복원 픽셀 집합을 비교합니다. 결과는 [CSV](../src/hier16/results/hier16_reference_results.csv)에 저장합니다.

full occupancy의 exact payload word 수는 273·4,369·69,905이며 이 수치는 encoding 결과입니다. build latency나 ASIC 면적·전력을 뜻하지 않습니다.

## 보존된 RTL testbench

| TB | 검사 대상 |
|---|---|
| [ingress](../src/hier16/tb/hier16_ingress_tb.sv) | atomic FIFO, OR merge, bank 충돌, backpressure |
| [standalone encoder](../src/hier16/tb/hier16_dfs_encoder_tb.sv) | DFS exact order, memory/output stalls, full occupancy |
| [decoder error](../src/hier16/tb/hier16_dfs_decoder_error_tb.sv) | malformed stream과 frame boundary 재동기화 |
| [backend error](../src/hier16/tb/hier16_node_backend_error_tb.sv) | stale/dual response와 request slot recovery |
| [reset](../src/hier16/tb/hier16_readout_reset_tb.sv) | capture/build/stalled-send 중 reset-abort |
| [recovery](../src/hier16/tb/hier16_readout_recovery_tb.sv) | storage fault quarantine, scrub, status-clear 독립성 |
| [system](../src/hier16/tb/hier16_readout_system_tb.sv) | capture→build→send→decode, 독립 occupancy golden model |

지원되는 Icarus와 Python이 있는 PowerShell 환경에서:

```powershell
Set-Location src/hier16
.\scripts\run_focused_regressions.ps1
.\scripts\run_system_regression.ps1 -Depths 3,4,5 -Quick
```

`-Quick`은 full-frame system case를 생략합니다. 전체 full occupancy까지 실행하려면 `-Quick`을 빼야 합니다. 현재 설치된 development build는 위 compiler 종료 이슈로 script가 중단되므로, 이번 확인을 이 명령의 성공 기록으로 제공하지 않습니다.

Linux Xcelium 환경에서는 `src/hier16`에서:

```sh
bash scripts/run_xrun_regression.sh
```

이 script도 return code와 PASS marker를 확인합니다. behavioral memory를 사용하는 기능 회귀이며, target PDK macro adapter·model을 연결한 compiled-SRAM 검증과는 구분합니다. 제출 benchmark와 standalone/system 회귀는 stimulus·metric 목적이 다르므로 random word 수가 같을 필요는 없습니다.

[처음으로](../README.md)
