# StemPlay

음원을 로컬에서 미리 스템으로 분리한 뒤, 각 파트의 볼륨을 조절하며 악기를 연습하는 무료 macOS 앱.

**현재 앱은 원곡을 로컬에서 6스템으로 분리한 뒤 동기화 재생하며 각 트랙의 볼륨·음소거(M)·Solo(S)를 지원한다. Scarlett Solo 4th Gen 헤드폰에서 Bass 스템을 음소거한 반주와 직접 연주하는 베이스를 함께 확인했다.**

## 해결하려는 문제

실시간 AI 분리에서 생기는 처리 지연을 연주 중에 부담하지 않도록, 파일을 먼저 분리하고 생성된 WAV를 동기화 재생한다. 예를 들어 베이스 파트를 끄고 Scarlett Solo에 연결한 베이스를 반주와 함께 모니터링한다. 사전 분리는 AI 추론 지연을 재생 경로에서 제거하지만, 장치·버퍼·입력 모니터링 지연까지 0으로 만들지는 않는다.

## 범위와 설계 상태

- 사용자 확정: 완전 무료, 서버 없는 로컬 처리, macOS only, MVP 우선.
- 기존 설계안 유지: Swift/SwiftUI, AVAudioEngine/Core Audio, MLX+HTDemucs 후보, WAV와 JSON 저장.
- 기존 목표 환경: macOS 15 이상, Apple Silicon 우선. 실제 최소 버전과 Intel 지원은 검증 전이다.
- P0: 파일 가져오기, 원곡 하나에서 Vocals · Drums · Bass · Guitar · Piano · Other 6트랙 자동 분리, 진행 상태·취소, 동기화 재생·탐색, 볼륨·Mute·Solo, 악기 입력 모니터링, 출력 장치, 프로젝트 저장·복원.
- P1: 파형, 구간 반복, EQ, Audio Unit 효과.
- P2: BPM·피치, 녹음. 원래 언급된 실시간 입력 AI 분리·영상 입력은 장기 검토이며 이번 MVP에 포함하지 않는다.

`other`는 기타 전용 트랙이 아니다. MVP는 Piano와 Other를 각각 저장한다. 대표곡 분리 품질과 모델 재배포 조건은 검증 중이다.

## 기본 폴더 구조

```text
Sources/StemPlay/
├── Presentation/       화면과 사용자 입력
├── Application/        가져오기·분리·재생·저장 작업 조율
├── Domain/             프로젝트·스템·믹서 모델과 인터페이스
└── Infrastructure/
    ├── Audio/          재생과 오디오 장치 제어
    ├── AI/             모델 준비와 스템 분리
    └── Storage/        WAV와 프로젝트 정보 저장·복원
```

현재 화면은 Presentation, 가져오기·재생·모니터 조율은 Application의 PlayerSession, 스템별 볼륨·Mute 상태는 Domain의 MixerState가 담당한다. Infrastructure/Storage는 현재 WAV 열기와 검증만 담당한다. 자동 저장·재사용과 레벨 미터 전환은 [M1 계획](docs/ROADMAP.md)에 포함된다.

## 6스템 재생 앱 실행 방법

macOS 15 이상에서 프로젝트 루트의 `make run`로 실행한다.

1. **원곡 열기…**에서 WAV 또는 MP3 한 곡을 선택한다. 로컬 분리가 자동으로 시작되며 작업 중에는 취소할 수 있다.
2. **6 stems · 재생 준비**가 표시되면 ▶로 재생하고 같은 버튼으로 일시정지·재개한다. 왼쪽에 경과/전체 시간이 표시된다. 탐색 바를 놓으면 재생 중에는 새 위치에서 이어지고 멈춘 상태에서는 위치만 바뀐다. 오른쪽 ■는 처음으로 정지한다. 곡이 끝나면 ▶로 처음부터 다시 재생한다. 이미 분리한 WAV 폴더는 열기 버튼의 메뉴에서 **스템 폴더 열기…**로 가져온다. 새로 만든 WAV는 `.build/imports/<작업 ID>/tracks/`에 저장한다.
3. S를 켜면 선택한 트랙들만 들린다. M이 우선하며 마지막 S를 끄면 기존 볼륨과 M 설정으로 돌아간다. 악기 모니터는 독립적이다. 스템별 슬라이더를 조절하고 베이스 음소거를 켰다가 끈다. 나머지 반주가 계속 흐르고 베이스가 현재 박자에 맞춰 돌아오는지 듣는다.
4. Scarlett을 사용할 때는 헤드폰을 인터페이스에 연결하고 낮은 볼륨에서 시작한다. 재생 중 앱의 출력 장치 이름과 실제 헤드폰 소리를 모두 확인한다.

### 오디오 장치 선택과 악기 모니터링

악기 입력 메뉴와 하단 출력 장치 메뉴에서 각각 시스템 기본 또는 특정 장치를 선택한다. 선택은 실행 중인 앱에만 적용된다. 장치 변경 시 반주가 일시정지되고 Monitor는 꺼진다. 특정 장치를 분리하면 다른 장치로 임의 전환하지 않는다. 재연결 후 장치와 채널을 확인하고 직접 다시 켠다. 서로 다른 장치 조합이 열리지 않으면 같은 인터페이스를 선택한다. 마이크와 스피커의 피드백을 막기 위해 헤드폰을 사용한다.

예를 들어 앱의 입력과 출력에서 모두 Scarlett Solo를 선택하고 헤드폰을 Scarlett에 연결한다. 채널 목록은 macOS에 노출된 논리 채널을 포함하므로 실제 악기를 연결한 잭에 대응하는 채널을 고른다. 입력 Gain을 낮춘 뒤 모니터를 켜고 처음 나타나는 마이크 접근 요청을 허용한다. Scarlett의 Direct Monitor를 끈 상태에서 연주하며 Gain을 올리고 ▶로 반주를 시작한다. 모니터를 끄면 반주는 계속되고 악기만 사라져야 한다. 입력 Gain은 소프트웨어 모니터 음량이다. 본체의 프리앰프 게인은 별도로 조절한다.

### M0.3 분리 환경 준비

현재 검증 Mac에는 실행기와 모델이 준비되어 있다. 새 Apple Silicon 개발 환경에서는 프로젝트 루트에서 다음 명령을 한 번 실행한다. 최초 준비에 인터넷이 필요하며 앱에서 곡을 분리할 때는 로컬 캐시를 사용한다.

```sh
python3.12 -m venv .build/m03-env
.build/m03-env/bin/pip install -r Tools/M03/requirements.txt
DEMUCS_MLX_CACHE_DIR="$PWD/.build/m03/weights" .build/m03-env/bin/python -c 'from demucs_mlx.api import Separator; Separator(model="htdemucs_6s").close()'
```

장치 없이 검증하려면 프로젝트 루트에서 `make test`를 실행한다. 테스트는 임시 WAV 6개를 생성하고 오프라인 믹서 출력을 프레임별로 비교한다. 드럼 볼륨을 절반으로 줄이고 베이스·기타·피아노의 음량과 음소거 상태를 바꿨을 때 각 스템의 신호 크기와 위치를 확인한다.

## 설계 문서

- [개발 원칙](AGENTS.md)
- [요구사항](docs/REQUIREMENTS.md)
- [아키텍처와 오디오 엔진](docs/ARCHITECTURE.md)
- [기술 스택과 검증 목록](docs/TECH_STACK.md)
- [개발 로드맵](docs/ROADMAP.md)
- [진행 상황과 결정 기록](docs/PROGRESS.md)

## 문서의 근거

2026-12-07 기존 「크로스플랫폼 음악 분리 앱 개발」 대화에서 검색으로 회수한 설계 내용을 바탕으로 작성했다. 사용자 확정 조건, 당시 제안, 이번 문서화에서 보완한 설계를 구분했다. 원문 전체를 직접 대조하지는 못했으므로 확인하지 못한 세부 사항은 확정 사실로 취급하지 않는다. 기술 문서 확인과 실제 동작 검증도 구분한다.

설계 문서 7개를 원본 폴더 `/Users/chohyungjoon/Documents/ChatGPT/StemPlay`에서 현재 프로젝트 폴더 `/Users/chohyungjoon/Desktop/workspace/projects/stemplay`로 복사했다. 반영 내역은 [진행 기록](docs/PROGRESS.md)에 기록했다.
