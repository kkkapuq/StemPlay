# 시스템 아키텍처 및 오디오 엔진

상태: MVP 목표 구조. 6스템 분리·재생 경로 구현, 오디오인터페이스에서 반주와 실연 베이스의 동시 출력 확인. 이전 대화의 계층 구조와 사전 분리 원칙을 보존했으며, 인터페이스·상태·저장 규칙은 이번 보완안이다.

## 전체 구조

```mermaid
flowchart TD
    UI[SwiftUI Presentation] --> APP[Application Services]
    APP --> DOMAIN[Domain Models / Protocols]
    APP --> AUDIO[Audio Infrastructure]
    APP --> AI[AI Infrastructure]
    APP --> STORE[Local Storage]
    AI --> WAV[Prepared WAV stems]
    STORE --> WAV
    WAV --> AUDIO
```

Domain은 프로젝트·스템·믹서 상태와 포트를 정의하고, Infrastructure가 해당 포트를 구현한다. 그림의 서비스→구현 연결은 런타임 위임 관계이며 구체 구현은 조립 지점에서 주입한다.

| 계층 | 책임 | 예정 구성 |
| --- | --- | --- |
| Presentation | 화면, 사용자 입력, 상태 표시 | SwiftUI, StemPlayApp.swift |
| Application | import/separate/play/save 유스케이스와 작업 생명주기 | ImportService, SeparationService, PlaybackService |
| Domain | Project, Stem, MixerState, 추상 인터페이스 | StemSeparator, ProjectRepository, PlaybackEngine |
| Infrastructure/Audio | 재생 그래프·장치·입력 | AudioEngine.swift |
| Infrastructure/AI | 모델 준비·추론·진행·취소 | DemucsSeparator.swift |
| Infrastructure/Storage | WAV/JSON·검증·원자적 저장 | LocalProjectRepository.swift |
| Resources / Tests | 리소스 및 검증 자산 | 구현 승인 후 생성 |

현재 구조는 StemPlayApp.swift(화면·파일 선택), PlayerSession.swift(가져오기·재생·모니터 상태 조율), MixerState.swift(스템 역할·볼륨·Mute), StemFiles.swift(WAV 열기·검증), SongSeparator.swift(로컬 분리 프로세스), Tools/M03/separate.py(추론·WAV 생성), StemMixer.swift(동기 재생)로 구성된다. ProjectStore.swift가 6스템·테이크 검증과 곡별 자동 저장 및 패키지 복원을 담당한다. 표의 파일명은 목표 구조의 예시다.

## 가져오기와 연주 녹음

가져오기는 원본의 SHA-256과 분리 설정으로 기존 작업을 찾는다. 새 MP4·M4A라면 MediaAudio가 AVAssetReader로 첫 오디오 트랙만 임시 44.1 kHz 스테레오 Float32 WAV로 변환한다. 변환과 분리는 재생 전 작업이며 장치 입력에 접근하지 않는다. 영상은 보관하지 않는다.

연주 녹음은 재생 준비 후 사용자 조작으로만 시작한다. 선택한 입력 채널에서 모노 WAV를 만들며 원곡, 분리된 스템, 이전 테이크는 덮어쓰지 않는다. 녹음과 다시 듣기는 곡별 자동 저장 작업과 이동식 문서에서 공통으로 사용한다.

## 분리와 재생의 경계

분리 흐름: 입력 검사 → PCM 디코딩 → 모델 요구 포맷 변환 → 청크 추론·결합 → 6스템 정렬·길이 검증 → 임시 디렉터리에 WAV 저장 → manifest와 함께 완료 상태로 반영.

재생 흐름: 완료된 WAV 열기 → 공통 시간축에 예약 → 스템 gain/Mute/Solo → 악기 입력과 믹싱 → 출력. 재생에 원본 재분리나 모델 실행은 필요하지 않다.

StemSeparator의 개념 계약은 입력 파일, 모델 식별자, 출력 임시 위치, 취소 토큰을 받아 상태 이벤트와 결과 6개를 반환하는 것이다. 결과에는 역할, 상대 경로, sample rate, channel count, frame count, 모델 버전이 포함된다. 출력 역할은 vocals, drums, bass, guitar, piano, other이며 각 역할이 정확히 하나씩 있어야 한다. htdemucs_6s의 각 출력을 역할명으로 식별해 같은 이름의 WAV에 일대일 저장한다. Piano와 Other는 각각 독립된 믹서 상태를 저장·복원한다. 기타를 포함한 기존 Other를 복제하면 같은 소리가 두 번 믹싱되므로 완료 상태로 처리할 수 없다. 실제 Swift API 서명은 미정이다.

M0.3은 별도 로컬 Python MLX worker로 검증한다. worker 사용 시 프로세스 인자로 경로를 전달하고 shell 문자열 보간을 피한다. 진행 이벤트와 진단 로그를 분리하고 취소 시 하위 프로세스까지 종료·임시 파일 정리한다. 1.0 개인 빌드는 아래 구조로 실행기를 포함한다.

### 독립형 분리 실행기

- [SongSeparator](../Sources/StemPlay/Infrastructure/AI/SongSeparator.swift)는 빌드 시 넣은 `StemPlayStandalone` 값으로 실행 경로를 정한다. 개발용은 기존 `.build/m03-env`를 사용한다. 독립형은 앱에 포함한 실행기와 모델을 확인한 뒤 실행한다. 누락 시 재설치를 안내하며 개발 환경이나 네트워크로 전환하지 않는다.
- [패키징 도구](../Tools/Package/build.py)는 고정한 패키지의 파일 목록과 검증된 모델 두 파일만 사용한다. Python 표준 라이브러리와 패키지는 `Contents/Resources/Python`, CPython과 필요한 동적 라이브러리는 `Contents/Frameworks`, 모델은 `Contents/Resources/Models`에 둔다. 번들 안에서 상대 경로로 연결한 뒤 변경한 실행 코드부터 서명한다.
- [StemPlaySeparator](../Tools/Package/Separator.m)는 별도 프로세스에서 CPython을 UTF-8 격리 모드로 초기화한다. 앱 안의 모듈 경로만 지정하고 바이트코드 캐시와 사용자 패키지 로딩을 끈다. [분리 스크립트](../Tools/M03/separate.py)는 작업별 임시 폴더에서 내장 가중치를 링크로 참조한다. 해시 검증 기록을 이 폴더에 작성한 뒤 정리해 앱 서명과 사용자 프로젝트를 보존한다.
- 독립형 앱은 개발용과 같은 번들 ID, 저장 경로 및 v1·v2 포맷을 쓴다. 배포 이미지에는 사용자 프로젝트와 테스트용 음원을 포함하지 않는다.

## 오디오 그래프

```mermaid
flowchart TD
    STEMS[Six WAV player nodes] --> GAINS[Stem volume × backing Master, Mute and Solo]
    GAINS --> MIX[Main mixer]
    INPUT[Input-only AUHAL] --> BRIDGE[Mono ring buffer] --> SOURCE[AVAudioSourceNode] --> MON[Monitor gain and switch]
    INPUT --> TAP[Selected channel and input timestamp] --> WAV[Take WAV]
    MON --> LIVE[Instrument output volume] --> MIX
    TAKE[Selected take] --> PLAYBACK[Per-take playback volume] --> MIX
    CLICK[Click player and independent volume] --> MIX
    MIX --> OUT[Selected output device]
    OUT --> HEAR[Headphones / 오디오인터페이스]
    OUT -. macOS multi-output .-> LOOP[Virtual loopback] --> OBS[OBS]
```

입력과 스템은 같은 최종 믹스에 포함되어야 한다.

**B안 · 반주·악기·테이크 음량 분리** — 공통 출력의 게인은 그대로 둔다. 반주 여섯 노드의 볼륨은 각 기준값 × 반주 Master × 기존 반주 여유 계수(0.25)다. Mute·Solo로 제외한 스템은 무음이다. 화면은 기준값 × Master를 표시하고 개별 조절 시 Master로 나눠 기준값을 갱신한다. 0%에서는 역산하지 않는다.

실시간 악기는 Matrix Mixer 교차점에 Gain(0~1), 좌우 출력에 악기 출력 볼륨(0~2)을 적용한다. 입력 경로는 무음으로 준비하고 모니터를 켤 때만 두 값을 적용한다. 선택한 테이크는 전용 플레이어의 볼륨을 사용한다. 입력 콜백은 세 음량 설정에 앞서 원본을 기록한다.

v1·v2의 `project.json`에 `masterVolume`과 `monitorVolume`을 저장한다. `tracks.*.volume`은 기존 기준값이다. 각 테이크의 `playbackVolume`은 v1에서 `practice.json`, v2에서 `project.json`의 `practice`에 저장한다. `monitorVolume`만 0~2로 검증하고 나머지 음량은 0~1을 유지한다. 위 믹서와 테이크에서 누락된 선택 음량은 1로 해석한다.

선택한 입력 채널 한 개만 순환 버퍼를 통해 Apple Matrix Mixer의 양쪽 출력으로 보낸다. 모니터가 켜져 있으면 반주 정지 후에도 입력 엔진을 유지한다.

### A–B 구간 반복 재생

- `PracticeState.playbackLoop`는 v1의 `practice.json`과 v2의 `project.json` 안 `practice`에 선택 필드로 저장한다. A와 B는 원곡 프레임이다. 열 때 `0 ≤ A < B ≤ 곡 길이`를 벗어난 쌍은 무시한다. 반복 활성 여부와 상세 설정 펼침은 저장하지 않는다.
- `PlayerSession`은 Shift로 임시 선택한 녹음 구간과 저장한 반복 구간을 구분한다. 재생 예약과 재생선에 같은 범위를 사용한다. 임시 선택이 있으면 그 경계를 우선하고, 없으면 활성화한 저장 구간을 사용한다. 임시 선택 해제 시 공통 시계에서 현재 위치를 읽어 일반 재생으로 다시 예약한다. ‘반복 저장’은 마디 맞춤을 적용한 뒤 임시 선택을 저장 구간으로 옮긴다. 녹음 예약에는 반복 범위를 전달하지 않는다. 임시 선택이 있으면 그 구간을 한 번 녹음하고 저장한 반복만 켜져 있으면 현재 위치부터 한 번 녹음한다.
- [LoopPlayback](../Sources/StemPlay/Infrastructure/Audio/LoopPlayback.swift)은 첫 회에 현재 위치부터 B 직전까지, 이후 A부터 B 직전까지 스템과 테이크를 미리 예약한다. 첫 스템이 예약한 묶음의 마지막 조각을 렌더링하면 직렬 제어 큐에서 다음 묶음을 추가한다. 반복 경계에서 엔진을 정지하거나 UI 타이머로 재시작하지 않는다. 탐색·정지·재설정 때는 이전 예약 작업을 무효화하고 노드를 비운다.
- 모든 플레이어는 공통 시작 시각을 사용한다. 테이크는 구간과 겹치는 부분만 원래 녹음 배율과 파일 샘플레이트로 변환해 배치한다. 반주·테이크의 시간 변환기를 반복마다 초기화하지 않는다. 클릭은 각 박의 원곡 프레임을 먼저 정한 다음 누적 원곡 프레임과 재생 배율로 출력 시각을 계산한다. 재생선은 무음 시계의 경과 프레임에 배율을 적용하고 구간 길이로 나눈 나머지로 표시한다.
- 화면은 [LoopControls](../Sources/StemPlay/Presentation/LoopControls.swift)의 A/B 손잡이와 타임라인에 같은 확대 범위를 전달한다. 이동 중에는 경계만 미리 표시하고 놓을 때 한 번 적용한다. 마디 맞춤은 저장된 박자 기준을 사용할 수 있을 때 기본으로 켠다.

### 메트로놈 C안

- `TempoAnalyzer`는 재생 파일과 별도 핸들로 최대 8개 구간을 읽는다. 기존 기준 BPM이 없으면 추정하고, Drums와 필요시 6스템의 어택으로 박 위치를 찾는다. Bass의 어택도 첫 박 판정에 사용한다. 분석은 첫 사용 시 비동기로 실행하고 취소하거나 곡을 바꾸면 결과를 버린다.
- `BeatGrid`는 원곡 프레임 기준의 첫 마디 위치와 BPM으로 각 박을 계산한다. 못갖춘마디는 최대 세 박을 음수 인덱스로 표현한다. 화면 눈금과 클릭은 같은 기준을 사용한다. 사용자 보정은 자동 결과와 분리하며 기존 재생 배율과 테이크 위치는 바꾸지 않는다.
- `ClickTrack`은 제어 경로에서 55 ms 길이의 강박과 약박을 합성하고 별도 AVAudioPlayerNode로 메인 믹서에 직접 연결한다. 반주 속도 변환기와 입력 녹음 경로를 거치지 않는다. 반주와 같은 시작 시각에 예약하고 각 박의 원곡 프레임과 구간 시작의 차이를 재생 배율로 나눈 뒤 한 번만 반올림한다. 구간 끝을 넘는 클릭은 자른다.
- 준비된 클릭의 ON/OFF와 음량은 플레이어 게인만 변경한다. 각 박 앞에 여유가 있으면 무음 버퍼를 예약해 음량 변화가 다음 어택 전에 반영되도록 한다. 재생 중 박자 기준이나 강조가 바뀌면 공통 시계에 맞춰 클릭만 다시 예약한다. UI 타이머는 소리를 발생시키지 않는다.
- v1의 `practice.json`과 v2의 `project.json` 안 `practice`에 선택 필드 `metronome`을 둔다. 자동·수동 기준, 보정(±2,000 ms), 강조와 음량(0~1)을 검증한다. 기본 음량은 0.65이며 켜짐 여부는 저장하지 않는다. 녹음·테이크 편집 도중 바뀐 음량은 처리가 끝난 최신 프로젝트에 병합한다.

### 동기화와 탐색

- 스템당 AVAudioPlayerNode를 두고 하나의 엔진·공통 시간 원점으로 예약하는 설계를 검증한다.
- 재생 위치는 정규화된 sample frame을 기준으로 한다. UI 타이머는 표시만 담당한다.
- 탐색 시 모든 플레이어의 예약을 무효화하고 동일 프레임부터 다시 예약한다. 이전 completion이 새 상태를 덮어쓰지 않도록 세대 식별자를 둔다.
- PlayerSession은 일시정지 시 기준 노드의 재생 프레임을 보존한다. 재개·탐색은 여섯 scheduleSegment에 같은 시작 프레임과 공통 시작 시각을 적용한다. Monitor가 켜져 있으면 반주를 멈춰도 엔진은 유지한다.
- 자연 종료는 끝 위치를 유지하고 다음 재생 시 처음으로 돌아간다. 명시적 정지는 즉시 처음으로 돌아간다. 장치 변경 시 재생 위치를 보존하고 수동 재개를 기다린다.
- 모델 출력 길이·시간 오프셋을 검증한다. 청크 결합 시 경계 왜곡과 padding/trim을 검사하고 스템마다 독립 정규화하지 않는다.
- 장시간 파일은 스트리밍 예약을 검토한다. 전체 곡을 모든 스템에 대해 RAM에 적재하는 구조는 피한다.

### 포맷과 지연

기존 엔진 목표는 48 kHz, 128 samples다. 모델 요구 sample rate는 모델 확인 후 별도로 정하며 엔진 설정을 그대로 강요하지 않는다. 모델 포맷 → 저장 포맷 → 장치 포맷 변환은 명시적으로 관리한다. WAV PCM 형식·bit depth는 저장량/품질 PoC 후 고정한다.

128 / 48000 = 약 2.67 ms는 버퍼 한 개의 시간이다. 왕복 지연에는 입력·출력 버퍼, 하드웨어, 변환 등이 포함된다. 128을 장치가 수락하는지와 부하 시 안정성을 확인하고 필요하면 256/512 등 검증된 설정으로 전환한다. 고정 지연 보장은 없다.

### 실시간 처리와 입력

오디오 콜백에서 추론·파일 I/O·락 대기·메모리 할당·UI 호출을 하지 않는다. 제어 변경은 오디오 제어 직렬 문맥에서 반영하고 gain 변화에는 짧은 ramp 적용을 검증한다. 최종 합산 시 clipping을 확인하고 headroom을 둔다. 리미터 추가는 확정 사항이 아니다.

마이크 권한은 실제 입력 사용 시 요청한다. 입력 채널 매핑(예: 오디오인터페이스의 악기 채널→stereo 출력)을 장치별로 검증한다. 모니터링은 기본 꺼짐이며 하드웨어 direct monitor와 앱 monitor를 동시에 켜서 이중 음성이 생기지 않도록 안내한다. 분리와 재생 동시 실행 여부는 부하 검증 전까지 보장하지 않는다.

## 오디오 장치


Core Audio 장치 식별과 AVAudioEngine의 입출력 장치 적용 API, 서로 다른 장치의 clock/sample rate, 장치 변경 시 엔진 재구성을 PoC로 확인한다. 서로 다른 입출력을 임의로 선택해도 자동으로 동작한다고 가정하지 않는다.

장치 테스트는 헤드폰 모니터링, 반주와 악기 동시 청취, 중복 경로 없음, 피드백 없음, 장치 재연결 복구를 포함한다.

F06은 Core Audio 장치 UID와 방향별 스트림 채널 수를 조회한다. 시스템 기본 모드와 명시적 UID를 구분하며 장치 목록을 1초 간격으로 확인한다. 선택한 출력은 재생 시, 입력은 권한 승인 후 모니터링 또는 녹음 시작 시 엔진에 적용한다. 시스템 기본값을 변경하지 않는다.

### 독립 입출력 · B안

- [AudioRoute](../Sources/StemPlay/Infrastructure/Audio/AudioDevice.swift)는 시스템의 출력 장치와 선택한 입력을 별도로 추적한다. AVAudioEngine은 출력 전용이다. 입력 노드를 열거나 새 통합 기기를 생성하지 않는다. 출력의 하위 장치 목록과 가상 입력이 겹치면 권한 요청·재생 중단 전에 경고한다. 인터페이스가 다중 출력에도 참여하는 정상 구성은 허용한다.
- [InstrumentInput](../Sources/StemPlay/Infrastructure/Audio/InstrumentInput.swift)은 권한 승인 후 입력 전용 AUHAL을 연다. 기기의 샘플레이트와 실제 채널 수를 사용하고 비인터리브 Float32 버퍼를 준비한다. 입력 콜백에서 선택 채널을 녹음 큐와 모니터 버퍼로 나눈다. 녹음에는 입력 장치의 원래 호스트 시각과 샘플 위치를 전달한다.
- [InstrumentBridge](../Sources/StemPlay/Infrastructure/Audio/InstrumentBridge.swift)의 단일 생산자·단일 소비자 순환 버퍼에서 AVAudioSourceNode가 필요한 양을 읽는다. 입력과 출력이 같은 장치거나 입력이 다중 출력의 주 장치이면 같은 클록으로 처리한다. 별도 클록에서는 버퍼 잔량으로 모니터만 최대 ±0.1% 미세 조정한다. 장치별 명목 샘플레이트 차이는 메인 믹서에서 변환한다. 부족하면 무음으로 채우고 초과 시 오래된 신호를 버린다. 녹음 큐의 불연속은 별도로 검출한다.
- 출력은 스템·테이크·악기 모니터를 합쳐 한 번만 전달한다. 다중 출력의 복제와 드리프트 보정은 기존 macOS 구성을 따른다. StemPlay는 OBS 설정이나 시스템 기본 장치, 샘플레이트를 쓰지 않는다. 장치 버퍼 요청은 입출력이 동일한 독립 물리 장치이고 시스템 기본 다중 출력의 구성원이 아닐 때만 수행한다.

입력 및 모니터 출력의 평균 레벨과 모니터 출력 피크는 기존 매트릭스 미터에서 읽는다. 양쪽에 같은 단일 채널을 보내므로 출력 0의 `kMatrixMixerParam_PostPeakHoldLevelLinear`가 1 이상이면 클리핑 위험을 표시한다. 50 ms마다 UI에서 조회하고 피크가 감쇠하거나 모니터가 꺼지면 경고를 지운다. 최종 믹스는 측정 대상에 포함하지 않는다. 장치 변경 후 모니터는 사용자가 다시 켠다.

## 저장 형식 — 보완안

M1 자동 저장은 빌드 폴더와 분리된 로컬 저장소를 사용한다. 원곡 내용 해시와 모델 버전·분리 설정으로 기존 결과를 찾고 manifest 및 여섯 WAV가 유효할 때만 재사용한다. 파일명만 같은 곡은 구분한다. 실패·취소된 작업은 재사용 대상에서 제외한다. ProjectStore는 원곡 바이트의 SHA-256과 고정 분리 레시피를 디렉터리 키로 사용한다. 임시 폴더에서 검증한 결과를 같은 볼륨의 최종 폴더로 이동한다. 믹서 변경은 직렬 쓰기 큐에서 project.json을 원자적으로 교체한다.

프로젝트 디렉터리에 `project.json`, `stems/vocals.wav`, `stems/drums.wav`, `stems/bass.wav`, `stems/guitar.wav`, `stems/piano.wav`, `stems/other.wav`를 둔다. 원본 복사는 선택 정책으로 추후 확정하며 재생은 보관된 스템으로 독립 가능해야 한다.

버전 1 manifest는 schemaVersion, projectID, name, sourceHash, separation 및 역할별 tracks를 기록한다. 각 트랙은 상대 경로, SHA-256, 샘플레이트, 채널 수, 프레임 수, volume/mute/solo를 가진다. 입력 장치와 모니터 Gain 저장은 후속 설계 항목이다. 모니터링은 재개 시 안전하게 꺼진 상태로 시작한다.

임시 폴더에 결과를 완성한 뒤 동일 볼륨 내 원자적 교체를 검토한다. 저장 실패 시 이전 manifest를 보존하고, 경로가 프로젝트 밖으로 벗어나지 않도록 검사한다. schema version 미지원·파일 누락·디스크 부족은 사용자에게 복구 가능한 오류로 표시한다. 입력 원본은 삭제하지 않는다.

## 상태 전이 — 보완안

```mermaid
stateDiagram-v2
    [*] --> Empty
    Empty --> Preparing: import
    Preparing --> Ready: verified saved project
    Preparing --> Separating: no reusable result
    Separating --> Ready: all stems committed
    Preparing --> Failed: error
    Separating --> Failed: error
    Separating --> Cancelled: cancel completed
    Cancelled --> Empty: cleanup
    Failed --> Empty: retry preparation
    Ready --> Playing: play
    Playing --> Paused: pause
    Paused --> Playing: resume
    Paused --> Ready: stop
    Playing --> Ready: stop or end
```

실제 저장/탐색/장치 상태는 이 단순 상태도와 별도 관리한다. 취소 완료 전까지 Cancelled로 확정하지 않고, 이전 정상 프로젝트가 있으면 실패한 새 작업과 분리해 보존한다.

## P2 연습 프로젝트 설계

SavedProject는 앱 내부 작업과 사용자가 저장한 문서에서 같은 연습 상태를 제공한다. v1은 기존 `project.json`에 믹서를 유지한다. 녹음이 없던 폴더는 빈 테이크 목록으로 시작하며, 첫 녹음부터 같은 폴더의 `takes/`에 연주 파일을 배치한다. 템포 등 연습 설정 또는 테이크가 바뀌면 `practice.json`을 원자적으로 교체한다. 분리 결과 삭제 시 녹음도 유실될 수 있으므로 곡 폴더 전체를 재생성 가능한 임시 캐시로 취급하지 않는다.

`.stemplay`는 선택적으로 저장하는 독립 문서다. 복사 시 현재 연습 상태를 v2 JSON에 포함하고 목록에 기록된 모든 테이크를 복사한다. 이후 원곡으로 여는 작업과 문서로 여는 작업 사이에 변경을 자동 전파하지 않는다.

v2는 `practice`에 `semitones = 0`, 재생 배율 `speed`, 선택적인 `tempo`, `takes` 목록과 선택한 테이크의 `selectedPath`를 저장한다. 단일 모드에서 선택 경로가 없으면 반주만 재생한다. 테이크마다 UUID 기반 상대 경로와 SHA-256, 모노 WAV의 프레임 수와 샘플레이트를 검사한다. 원본 v1 캐시와 별도로 대상 폴더에 임시 패키지를 만들고, WAV를 1 MiB씩 복사하면서 취소를 확인한다. JSON 작성 후 6개 WAV의 형식·길이·SHA-256을 검증하고 `renamex_np(RENAME_EXCL)`로 새 경로에 공개한다. 저장 성공 후 활성 경로를 전환하며 믹서 자동 저장은 해당 경로의 JSON을 원자적으로 교체한다.

Finder에서 하나의 문서로 다루는 `.stemplay` 패키지에 `project.json`, 기존 `stems/`, `takes/<UUID>.wav`를 둔다. 새 스키마는 테이크별 상대 경로·샘플레이트·길이·곡 기준 시작 프레임·녹음 당시 속도, 프로젝트의 현재 속도를 기록한다. v1은 기존 방식으로 읽고 별도 패키지로 저장한다. 테이크는 임시 파일에 기록한 뒤 완결된 파일을 배치하고 manifest를 마지막에 원자적으로 교체한다.

녹음은 입력 전용 AUHAL 콜백에서 선택 채널을 32개 블록(각 8,192샘플)의 순환 버퍼로 복사한다. 소비 작업이 별도로 WAV를 기록한다. 첫 입력의 호스트 시각과 반주 예약 시각을 비교해 앞부분을 자르거나 늦은 시작을 곡 프레임으로 환산한다. 이후 입력 샘플 위치가 불연속이거나 큐가 넘치면 새 테이크를 폐기한다. 재생 시 전용 노드가 공통 시작 시각에 맞춰 대기하거나 파일 중간부터 시작한다. 물리 입출력 지연은 아직 보정하지 않는다.

### 반주 트랙 표시 · C-2안 설계

접기·펼치기는 화면의 표시 상태다. 전체 반주 행과 하위 6스템은 같은 반주를 보여 주므로 전체 반주를 별도 음원으로 더해 재생하지 않는다. 하위 행을 숨겨도 오디오 연결과 녹음, 믹서 상태를 유지한다. 표시되는 모든 행은 같은 곡 시간축에서 재생선과 선택 구간을 그린다.

[WaveformReader](../Sources/StemPlay/Infrastructure/Audio/WaveformReader.swift)는 재생과 독립된 WAV 핸들로 최대 4,096개 구간의 피크를 계산한다. 파일마다 짧게 반환된 블록을 끝까지 채우고 같은 시각의 좌우 채널을 각각 합산해 전체 반주를 그린다. 믹서 값과 무관한 파형이며 선택한 테이크는 별도 작업에서 읽는다. 곡·테이크가 바뀌면 이전 분석을 취소한다.

### 녹음 범위와 저장 일관성 · C-2안 설계

[지점 녹음과 구간 녹음](REQUIREMENTS.md#녹음-조작과-연주반주-파형)은 같은 곡 시간축을 사용한다. 지점 녹음은 직접 정지 시각과 곡 끝 중 이른 시각까지, 구간 녹음은 여기에 선택 종료점까지 고려한다. 경계는 시작 프레임을 포함하고 종료 프레임을 제외한다.

- 녹음 종료 기준은 곡의 공통 프레임이다. 화면 갱신 주기나 입력 블록 크기에 따라 테이크가 구간 밖으로 늘어나지 않도록 한다. 곡과 입력의 샘플레이트가 다르면 같은 시간 길이에 해당하는 입력 프레임으로 환산한다.
- 선택 범위는 사용자의 녹음 계획이다. 다시 듣기와 파형 배치는 저장된 시작 위치와 실제 녹음 길이를 따른다. 늦게 들어온 첫 입력이나 조기 정지로 비어 있는 부분은 무음으로 채우지 않는다.
- 녹음 중 스템 볼륨은 듣는 반주에만 반영한다. 곡별 자동 저장과 패키지 저장에서 최종 믹서 상태와 추가된 테이크가 서로의 변경을 덮어쓰지 않아야 한다. 녹음 전 대기 중인 저장을 마치고 녹음 동안 변경한 믹서는 테이크 저장 성공·실패가 결정된 후 최신 프로젝트에 합쳐 저장한다.

### BPM 단위 템포 조절

- [TempoAnalyzer](../Sources/StemPlay/Infrastructure/Audio/TempoAnalyzer.swift)는 곡별 첫 활성화 시 별도 파일 핸들로 드럼을 읽는다. 최대 30초 구간을 한 곳 또는 세 곳에서 골라 약 5ms마다 에너지 상승을 구하고 자기상관으로 55~200 BPM 범위의 반복 주기를 추정한다. 드럼이 불확실하면 6스템의 에너지를 합쳐 여러 박에 걸친 패턴도 검사한다. 여러 구간을 사용하면 과반의 값이 중앙값의 2.5% 이내여야 한다. 실패·취소 시 기본 속도로 두며 렌더 콜백에서 분석하지 않는다.
- [Tempo](../Sources/StemPlay/Domain/Tempo.swift)는 내부 기준값, 목표 BPM, 적용 여부를 저장한다. 켜면 목표를 내부 기준으로 나눈 배율, 끄면 1을 사용한다. v1의 `practice.json`과 v2의 `practice`에 같은 규칙을 적용한다. 기존 파일에서 템포 정보가 없으면 1배속으로 읽는다. 배율이 설정과 불일치하거나 허용 범위를 벗어나면 읽기를 거부한다.
- [StemMixer](../Sources/StemPlay/Infrastructure/Audio/StemMixer.swift)는 6스템을 합친 반주 버스와 테이크별 스테레오 버스에 각각 배율이 1이 아닐 때만 AVAudioUnitTimePitch를 연결한다. 테이크 배율은 현재 배율을 녹음 배율로 나눈 값이다. 실시간 모니터와 녹음 입력은 처리하지 않는다. 템포를 변경하면 현재 곡 프레임부터 재예약한다.
- 변환기가 앞서 읽은 입력량과 실제 출력 시간을 구분하기 위해 효과를 거치지 않는 무음 노드를 같은 시각에 예약한다. 원곡 구간의 프레임 수를 현재 배율로 나눈 길이로 종료를 예약한다. 녹음 중에는 배율을 고정한다. 입력 지연과 길이는 입력 초에 곡 샘플레이트와 녹음 배율을 곱해 곡 프레임으로 환산한다. 각 테이크에 녹음 배율과 당시 설정한 `recordedBPM`을 저장하며 기본 속도는 BPM을 생략한다.

### 다중 테이크 관리 C안

- [PracticeState](../Sources/StemPlay/Domain/PracticeState.swift)는 단일 선택 경로와 동시 모드, 테이크별 음소거·솔로·볼륨으로 청취 대상을 계산한다. 편집 선택과 실행 취소 기록은 PlayerSession에만 둔다. 원래 시작 프레임과 WAV 경로는 불변이다.
- 기존 v1의 `practice.json`과 v2의 `project.json`에 선택적 필드 `simultaneous`, `placement`, `removed`, `mute`, `solo`를 추가한다. 없으면 단일 모드와 원래 위치, 삭제·음소거·솔로 해제로 읽는다. 행을 제거해도 저장 목록과 패키지 복사 대상에는 WAV와 메타데이터를 유지한다. 이동·삭제·복원은 직렬 저장 큐에서 원자적으로 기록한 뒤 화면과 재생에 반영한다.
- 녹음마다 AVAudioPlayerNode와 스테레오 AVAudioMixerNode를 둔다. 모노 입력부터 연결한 다음 스테레오 출력을 연결해 재개방 시 중앙 음량이 달라지지 않도록 한다. 라이브 입력과 반주 Master를 거치지 않는다. 음소거된 테이크도 동일한 시계로 예약하여 플레이 중 M·S 변경을 적용한다. 새 녹음 중에는 이전 테이크를 예약하지 않는다.
- 실시간 출력은 공통 호스트 시각을 사용한다. 오프라인 렌더링은 그에 해당하는 시작 시각을 각 노드의 샘플레이트로 변환한다. 이동한 블록의 탐색 오프셋은 곡 프레임에서 배치 프레임을 뺀 뒤 녹음 샘플레이트로 환산한다.
- 타임라인은 눈금, 파형 본문, 블록 제목 줄의 이벤트를 분리한다. 눈금에만 AppKit 마우스 이벤트를 사용해 누를 때의 Shift 상태를 고정한다. 재생선은 이벤트를 가로채지 않는다.
