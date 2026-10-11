# 설계 구조

## 표현 단위를 바꾼 이유

전통적인 AER은 활성 픽셀마다 절대주소를 전달합니다. 행 단위 burst는 같은 행의 주소를 공유하지만, 세로·대각선처럼 여러 행에 걸친 입력에서는 그 이점이 줄어듭니다. 여기서는 2-D 영역을 공유 단위로 사용했습니다. 초기 3-RR/21-RR의 한 winner 선택에서 Tile, radix-4 탐구를 거쳐 최종 pure radix-16 구조로 발전했습니다.

## Hier16

`SIDE = 4^DEPTH`이며 DEPTH 3·4·5가 64·256·1024에 대응합니다. 각 node는 해당 영역을 4×4 child로 나누고, nonempty child를 16-bit mask로 표시합니다. child 번호는 `4*y_digit + x_digit`입니다.

1. `in_valid && in_ready`인 beat의 좌표와 EOW를 atomic batch FIFO에 저장합니다.
2. router는 최대 16개 좌표를 spatial bank·row·pixel bit로 분해합니다. 같은 bank·row는 OR merge하고, 같은 bank의 서로 다른 row는 보존한 뒤 직렬화합니다.
3. leaf occupancy와 coarse dirty directory를 갱신합니다. EOW에서 한 bank를 freeze하고, 다른 bank에서 다음 window를 받습니다.
4. builder가 dirty 영역을 읽어 bottom-up summary를 만듭니다.
5. sender가 lowest-child-first DFS preorder로 active node만 전송합니다. receiver가 같은 depth·child 순서·순회 규칙을 사용하므로 payload마다 절대주소를 넣지 않습니다.
6. 별도 decoder가 stream을 픽셀 집합으로 복원해 reference와 대조합니다.

16 input lanes는 16 output streams가 아닙니다. 입력은 bank 충돌에 따라 처리율이 달라지고 출력은 16-bit 단일 stream입니다. memory wrapper는 technology-neutral behavioral model이며, 이 저장 용량을 compiled SRAM의 실제 면적·전력으로 간주하지 않습니다.

## Tile

입력 이벤트를 pixel pending flags에 저장하고 4개 행으로 된 stripe를 buffer에 읽습니다. buffer의 점유를 계산해 nonempty 4×4 tile만 선택합니다. 활성도가 낮은 tile은 local position을 나열하는 SINGLE, 높은 tile은 16-bit MASK를 사용합니다. 현재 packet에서는 두 형식 모두 nonempty tile당 한 word입니다.

| 배열 | Tile native word 폭 |
|---|---:|
| 64×64 | 32 bit |
| 256×256 | 34 bit |
| 1024×1024 | 38 bit |

주소 필드 폭은 배열 크기에서 유도합니다. 256 이상을 32-bit 고정 field에 넣어 서로 다른 tile 주소를 잘라내는 동작을 피했습니다. 빈 tile skip은 빠르지만 배열 증가에 따라 OR reduction·selection·row mux 비용이 커집니다.

## window가 보존하는 정보

이 회로는 **한 window 안에서 한 번 이상 활성화된 픽셀의 위치 집합**을 보존합니다. 같은 픽셀의 반복 횟수, window 내부의 시간 순서, timestamp·polarity는 이 binary occupancy 표현에 포함되지 않습니다. 원래 DVS event stream의 모든 정보를 무손실 압축한다는 의미가 아닙니다.

accepted input에 대한 보존은 ready/valid 계약을 전제로 합니다. source는 ready가 내려간 동안 좌표와 EOW를 유지해야 합니다. 두 ping-pong bank가 모두 사용 중이면 다음 EOW를 backpressure합니다. 멈출 수 없는 센서의 입력률을 무제한 수용하는 구조는 아닙니다.

[처음으로](../README.md)
