# 2-D 공간 지역성을 활용한 AER 회로 설계

이벤트 센서의 판독 회로에서 인접한 픽셀의 주소를 반복해 보내는 비용을 줄이기 위해, **4×4 Tile과 radix-16 계층 비트맵(Hier16)**을 설계·비교했습니다. 같은 window의 활성 픽셀을 묶어 표현하고, 데이터 분포와 배열 크기에 따라 통신량·배출 시간·회로 비용이 어떻게 달라지는지 확인했습니다.

**2026 AI 반도체 회로설계 경진대회 · Digital 트랙 · 진행 중 / 1차 과제 기록**

SystemVerilog · FIFO / ready-valid · Memory banking · DFS · Xcelium · Genus · Innovus

## 전체 구조

![Tile과 Hier16의 데이터 경로, Hier16 독립 decoder](assets/system-flow.svg)

Hier16은 최대 16개 입력 좌표를 bank별로 모으고, 닫힌 window의 계층 비트맵을 고정 16-bit stream으로 전송합니다. Tile은 4개 행을 buffer에 읽어 nonempty 4×4 영역만 선택합니다. 두 구조는 같은 활성 픽셀 집합을 대상으로 하지만 저장 구조와 출력 word 폭이 다릅니다.

## 핵심 설계와 문제 해결

- **개별 주소에서 공간 묶음으로:** 한 요청의 winner를 고르는 초기 arbiter 구조에서 출발해, 여러 픽셀이 공유하는 공간 정보를 bitmap으로 보내는 구조로 확장했습니다. Tile은 위치를 명시하고, Hier16은 DFS 순서로 위치를 복원합니다.
- **입력과 배출의 분리:** atomic batch FIFO, 같은 bank·row의 OR merge, bank 충돌의 직렬화, ping-pong memory로 입력과 tree build/send를 연결했습니다. stall 중 데이터 안정성과 frame 경계도 검증 대상으로 삼았습니다.
- **수치로 바꾼 구조 선택:** Hier16의 전송 bit 감소만으로 모든 크기의 최적안이라 판단하지 않았습니다. 작은 배열은 Tile의 단순성을, 큰 배열은 공간 locality의 이점을 보되 흩어진 sparse 입력의 build 비용까지 비교했습니다.

## 확인된 결과

| 범위 | 확인한 내용 |
|---|---|
| RTL 기능 검증 | 64·256·1024 × 4개 구성 × 5개 directed pattern, 제출 당시 Xcelium **60-case PASS** 기록 보존 |
| 전송 payload | 5개 pattern 합계에서 Hier16은 Tile 대비 **256: 24.7% / 1024: 36.6% 감소** |
| 합성·물리구현 | 64·256 Genus 보고서, 64의 세 대표 구조 setup·hold 양수 및 DRC 0 기록 |
| 독립 reference | recursive encoder·iterative encoder·decoder의 **39개 exact case 재실행 PASS** |

위 payload 비교는 서로 다른 native word 폭의 RTL 결과이며 metadata·공통 PHY를 포함한 비교가 아닙니다. 256 P&R은 미완료, 1024 PPA는 외삽 단계입니다. 1024의 흩어진 sparse pattern에서는 Hier16의 배출 cycle이 더 많았습니다. [측정 조건과 한계](docs/results.md)를 함께 정리했습니다.

## 상세 자료와 소스

| 자료 | 내용 |
|---|---|
| [설계 구조](docs/architecture.md) | window 의미, memory bank, sparse builder, DFS protocol |
| [결과와 구조 선택](docs/results.md) | 실제 보고서 조건·해상도별 판단·후속 과제 |
| [검증과 재현](docs/verification.md) | 제출 당시 검증과 이번 확인의 구분, 실행 방법 |
| [코드 지도](docs/code-map.md) | [Hier16](src/hier16) · [Tile](src/tile) · TB / reference / scripts |
| [소스·결과 출처](docs/provenance.md) | 제출 원본과 byte 비교, 보존·편집 범위 |
| [이전 뉴로모픽 설계 경험](docs/related-experience.md) | 2025 인공 소뇌 아키텍처 탐구 — 별도 프로젝트 |

[전체 포트폴리오로 돌아가기](https://github.com/jounget5411-lab/portfolio)
