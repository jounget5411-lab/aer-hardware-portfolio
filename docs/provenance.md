# 소스와 결과 출처

## 보존한 자료

현재 저장소의 Tile·Hier16 RTL은 **2026년 1차 제출용 source-only 묶음**에서 가져왔습니다. Hier16의 13개 RTL 본체는 따로 보존된 개발 workspace의 13개 파일과 byte-for-byte 일치했습니다. 그 개발본에 있던 7개 TB, Python reference, 회귀 scripts를 같은 프로젝트 경로로 함께 보존했습니다.

`source-manifest.json`에는 원본 파일의 SHA-256과 이 저장소에 보존한 SHA-256을 기록했습니다. 소스는 수정하지 않았습니다. 보고서·로그는 개발 서버의 사용자·절대 경로와 host ID를 가리고 수치·run 이름·도구 버전을 유지했습니다. 따라서 해당 증거 파일의 published hash는 원본 hash와 다를 수 있습니다.

| 종류 | 저장소 위치 | 원본 계보 |
|---|---|---|
| 최종 RTL | [src/hier16](../src/hier16) · [src/tile](../src/tile) | 1차 제출 RTL 묶음 |
| TB·reference·scripts | [src/hier16](../src/hier16) | Hier16 개발 workspace |
| benchmark | [evidence/benchmark](../evidence/benchmark) | 제출 직전 Xcelium stdout 보존본 |
| 합성 | [evidence/synthesis](../evidence/synthesis) | Genus 대표 run의 area·timing 보고서 |
| 물리구현 | [evidence/physical](../evidence/physical) | Innovus 대표 run의 setup·hold·DRC 보고서 |

## 결과와 코드의 대응

제출 문서만 확보했을 때와 달리 현재는 원 RTL, TB, 원 로그·report를 확인했습니다. 다만 실행 command·constraint·모든 탐색 run·게이트 넷리스트·PDK를 이 저장소에 전부 복제한 ASIC archive는 아닙니다. [검증 문서](verification.md)의 실행은 behavioral memory 기능 검증이며 당시 합성·물리구현을 재현한다는 의미가 아닙니다.

Tile 임계경로 최적화 전의 원 RTL은 보존 자료에 남아 있지 않았습니다. 전후 보고서만으로 exact source diff를 만들어 내지 않았고, 그 최적화의 모든 수치를 대표 결과로 추가하지 않았습니다. lsb-tree router, retiming 등 비채택 후보의 결과를 최종 제출 소스의 성과로 섞지 않았습니다.

PDK·standard-cell model·도구 설치 파일·서버 접속 설정·중간 실행 바이너리는 포함하지 않았습니다. 포트폴리오 설명과 SVG는 보존된 설계 기록을 바탕으로 새로 작성했습니다.

[처음으로](../README.md)
