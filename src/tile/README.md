# Tile source

2026 1차 제출 소스를 수정 없이 보존했습니다. `AER_ARRAY_N` define으로 64·256·1024를 선택하며, define을 생략하면 원본의 기본값은 128입니다.

- `tile/tile_core.sv`: core top
- `top_tile.sv`: transmit wrapper top
- `common/aer_pkg.sv`: 배열·주소·packet field
- `filelist.f`: source compile 순서

`filelist.f`는 이 디렉터리에서 읽는 상대 경로입니다. Xcelium 구문 확인 예:

```sh
xrun -64bit -sv +define+AER_ARRAY_N=256 -f filelist.f -top top_tile
```

위 명령은 self-checking testbench를 실행하는 명령이 아닙니다. 제출 당시 benchmark 로그와 포트폴리오 정리 중 확인 범위는 [검증 문서](../../docs/verification.md)를 참고하세요.
