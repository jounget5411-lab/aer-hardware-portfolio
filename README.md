# 이벤트 카메라용 디지털 회로 설계

**2026 전국 대학생 AI 반도체 회로 설계 경진대회 3등** · Digital 트랙 · 3인 팀

이벤트 카메라는 밝기가 바뀐 픽셀의 위치를 전송합니다. 1차에서는 인접한 픽셀의 주소를 묶어 전송량을 줄였고, 2차에서는 카메라가 회전하는 동안 수신한 좌표로 지도를 만드는 전용 회로를 설계했습니다.

| 과제 | 담당 업무 | 주요 결과 |
|---|---|---|
| [2차 · 회전 추정 및 지도 생성 ASIC](event-camera-asic/) | 공통 RTL 개발과 SRAM 통합 참여, 기능 검증, 배치·배선별 타이밍 분석 | 8,192점 지도 저장. 팀 최종본의 100 MHz 배선 후 분석에서 SS setup 및 FF hold 위반 0건 |
| [1차 · AER 주소 압축](#1차-과제) | Hier16 구조 제안 및 RTL 구현, 공통 기능 검증과 합성 비교 | 60개 기능 시험 통과. 1,024 × 1,024 입력의 5개 패턴 합계에서 Tile 대비 전송 비트 36.6% 감소 |

## 2차 과제

### [카메라의 회전을 보정해 지도를 갱신하는 회로](event-camera-asic/)

[![카메라 회전 추정값으로 좌표를 보정해 누적한 지도](event-camera-asic/world-map.png)](event-camera-asic/)

추적 엔진이 기존 지도를 읽는 동안 작성 엔진은 다른 메모리에 새 지도를 만듭니다. 지도 갱신 시점을 맞추기 위해 한 번에 삽입할 후보 수를 조정했습니다. 물리 설계 단계에서는 홀드 보정이 중단된 지점의 셀 점유율을 조사해, 전체 배치 밀도만으로 파악하기 어려웠던 국소적인 공간 부족을 확인했습니다.

[지도 버퍼 교대 과정 · 배선안 분석 · 팀 최종 타이밍 결과 보기 →](event-camera-asic/)

## 1차 과제

### 2차원 공간 특성을 활용한 AER 주소 압축

픽셀마다 주소를 보내는 AER(Address-Event Representation) 방식은 가까운 픽셀에서 변화가 동시에 발생하면 상위 주소를 반복해 전송합니다. 이를 줄이기 위해 화면을 단계마다 16개 영역으로 나누고, 변화가 있는 영역만 비트맵으로 표시하는 **Hier16**을 설계했습니다.

**담당**　16개 메모리 뱅크와 이중 버퍼를 갖춘 Hier16을 구현하고, 팀원이 구현한 기본 AER 및 4×4 Tile과 같은 입력으로 기능과 합성 결과를 비교했습니다.

`SystemVerilog` · `Xcelium` · `Genus` · `Innovus`

### 1차 회로 구조

![Tile과 Hier16의 데이터 경로, Hier16 독립 decoder](assets/system-flow.svg)

Hier16은 최대 16개 입력 좌표를 bank별로 모으고, 닫힌 window의 계층 비트맵을 고정 16-bit stream으로 전송합니다. Tile은 4개 행을 buffer에 읽어 nonempty 4×4 영역만 선택합니다. 두 구조는 같은 활성 픽셀 집합을 대상으로 하지만 저장 구조와 출력 word 폭이 다릅니다.

### 핵심 설계와 문제 해결

- **픽셀 주소 압축** 한 요청의 winner를 고르는 초기 arbiter 구조에서 출발해, 여러 픽셀이 공유하는 공간 정보를 bitmap으로 보내는 구조로 확장했습니다. Tile은 위치를 명시하고, Hier16은 DFS 순서로 위치를 복원합니다.
- **입력과 출력의 분리** atomic batch FIFO, 같은 bank·row의 OR merge, bank 충돌의 직렬화, ping-pong memory로 입력과 tree build/send를 연결했습니다. stall 중 데이터 안정성과 frame 경계도 검증 대상으로 삼았습니다.
- **구조별 손익** 배열 크기와 활성 픽셀의 분포를 바꿔 가며 두 구조의 전송량과 처리 사이클을 비교했습니다.

### 1차 검증 결과

| 범위 | 확인한 내용 |
|---|---|
| RTL 기능 검증 | 64·256·1024 × 4개 구성 × 5개 directed pattern, 제출 당시 Xcelium **60-case PASS** 기록 보존 |
| 전송 payload | 5개 pattern 합계에서 Hier16은 Tile 대비 **256: 24.7% / 1024: 36.6% 감소** |
| 합성·물리구현 | 64·256 Genus 보고서, 64의 세 대표 구조 setup·hold 양수 및 DRC 0 기록 |
| 독립 reference | recursive encoder·iterative encoder·decoder의 **39개 exact case 재실행 PASS** |

위 payload 비교는 서로 다른 native word 폭의 RTL 결과이며 metadata·공통 PHY를 포함한 비교가 아닙니다. 256 P&R은 미완료, 1024 PPA는 외삽 단계입니다. 1024의 흩어진 sparse pattern에서는 Hier16의 배출 cycle이 더 많았습니다. [측정 조건과 한계](docs/results.md)를 함께 정리했습니다.

### 1차 상세 자료와 소스

| 자료 | 내용 |
|---|---|
| [설계 구조](docs/architecture.md) | window 의미, memory bank, sparse builder, DFS protocol |
| [결과와 구조 선택](docs/results.md) | 실제 보고서 조건·해상도별 판단·후속 과제 |
| [검증과 재현](docs/verification.md) | 제출 당시 검증과 이번 확인의 구분, 실행 방법 |
| [코드 지도](docs/code-map.md) | [Hier16](src/hier16) · [Tile](src/tile) · TB / reference / scripts |
| [소스·결과 출처](docs/provenance.md) | 제출 원본과 byte 비교, 보존·편집 범위 |
| [이전 뉴로모픽 설계 경험](docs/related-experience.md) | 2025 인공 소뇌 아키텍처 탐구 — 별도 프로젝트 |

[전체 포트폴리오로 돌아가기](https://github.com/jounget5411-lab/portfolio)
