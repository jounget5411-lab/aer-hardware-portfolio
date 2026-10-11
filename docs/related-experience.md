# 이전 경험: 인공 소뇌 디지털 아키텍처

2025년 별도 AI 반도체 과제에서는 소뇌의 적응 학습을 회로로 표현하는 아키텍처를 탐구했습니다. LIF neuron과 conductance-based synapse의 식을 Euler update로 이산화하고, 16-bit fixed-point·LFSR 기반 randomized rounding, PF-PkC 가소성, spike FF·MUX·TDM을 이용한 연결 구조를 정리했습니다. 생물학적 모델을 연산기·상태 memory·bit width·cycle budget의 문제로 바꿔 보는 경험이었습니다.

완료 범위는 **1차 문헌 조사, 아키텍처 수립, 일부 RTL 구현**입니다. 보존 발표자료에는 `STDP_PF_PkC.v` 구현이 명시되어 있으나 이번 자료 조사에서 해당 원 RTL은 확보하지 못했습니다. 전체 시스템 통합·소뇌핵 제어·최종 합성·PPA 검증은 수행하지 않았습니다. 참고 논문의 40 MHz·9,504 neurons 등 수치는 이 프로젝트가 달성한 성과가 아닙니다. 따라서 2026 AER의 검증·합성 결과와 분리해 이전 설계 경험으로 기록합니다.

[처음으로](../README.md)
