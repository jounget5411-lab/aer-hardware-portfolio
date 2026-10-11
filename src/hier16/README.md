# Hier16 source

`rtl/`과 `wrapper/`는 2026 1차 제출 소스입니다. 보존 개발본과 일치하는 RTL에 해당 개발본의 `tb/`, `analysis/`, `filelists/`, `scripts/`를 연결했습니다.

- `DEPTH=3/4/5`: 64×64 / 256×256 / 1024×1024
- `LANES=1~16`: 입력 좌표 lane 수
- `wrapper/hier16_nm_scal.sv`: metrics-off synthesis top `hier16_nm`
- `filelists/hier16_rtl.f`: behavioral RTL 및 independent decoder
- `scripts/`: 원본 focused·system·Xcelium 회귀 script

[실행 방법과 확인 상태](../../docs/verification.md)
