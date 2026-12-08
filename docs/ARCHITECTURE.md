# 시스템 아키텍처 및 오디오 엔진

상태: MVP 목표 구조. 6스템 분리·재생 경로 구현, Scarlett에서 반주와 실연 베이스의 동시 출력 확인. 이전 대화의 계층 구조와 사전 분리 원칙을 보존했으며, 인터페이스·상태·저장 규칙은 이번 보완안이다.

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

현재 구현은 StemPlayApp.swift(가져오기·믹서 UI), SongSeparator.swift(로컬 분리 프로세스), Tools/M03/separate.py(추론·WAV 생성), StemMixer.swift(동기 재생)로 구성된다. 표의 저장·복원 서비스는 후속 구현 대상이다.

## 분리와 재생의 경계

분리 흐름: 입력 검사 → PCM 디코딩 → 모델 요구 포맷 변환 → 청크 추론·결합 → 6스템 정렬·길이 검증 → 임시 디렉터리에 WAV 저장 → manifest와 함께 완료 상태로 반영.

재생 흐름: 완료된 WAV 열기 → 공통 시간축에 예약 → 스템 gain/Mute/Solo → 악기 입력과 믹싱 → 출력. 재생에 원본 재분리나 모델 실행은 필요하지 않다.

StemSeparator의 개념 계약은 입력 파일, 모델 식별자, 출력 임시 위치, 취소 토큰을 받아 상태 이벤트와 결과 6개를 반환하는 것이다. 결과에는 역할, 상대 경로, sample rate, channel count, frame count, 모델 버전이 포함된다. 출력 역할은 vocals, drums, bass, guitar, piano, other이며 각 역할이 정확히 하나씩 있어야 한다. htdemucs_6s의 각 출력을 역할명으로 식별해 같은 이름의 WAV에 일대일 저장한다. Piano와 Other는 각각 독립된 믹서 상태를 저장·복원한다. 기타를 포함한 기존 Other를 복제하면 같은 소리가 두 번 믹싱되므로 완료 상태로 처리할 수 없다. 실제 Swift API 서명은 미정이다.

M0.3은 별도 로컬 Python MLX worker로 검증한다. worker 사용 시 프로세스 인자로 경로를 전달하고 shell 문자열 보간을 피한다. 진행 이벤트와 진단 로그를 분리하고 취소 시 하위 프로세스까지 종료·임시 파일 정리한다. worker의 앱 번들링은 미검증이다.

## 오디오 그래프

```mermaid
flowchart TD
    STEMS[Six WAV player nodes] --> GAINS[Per-stem gain and mute]
    GAINS --> MIX[Master mixer]
    INPUT[Selected instrument input] --> MON[Monitor gain and switch]
    MON --> MIX
    MIX --> OUT[Selected output device]
    OUT --> HEAR[Headphones / Scarlett]
    OUT -. verified route .-> OBS[OBS capture]
```

OBS 연결은 추상 경로다. 이 그림이 임의 장치 다중 출력이나 자동 Loopback을 보장하지 않는다. 입력과 스템은 같은 최종 믹스에 포함되어야 한다.

M0.2에서는 시스템 기본 입력이 Scarlett일 때 입력 노드를 Apple Matrix Mixer에 연결한다. 물리 입력 1·2 중 선택한 채널만 양쪽 출력에 보내고 나머지 교차점의 게인은 0으로 둔다. 모니터가 켜져 있으면 반주 정지 후에도 입력 엔진을 유지한다.

### 동기화와 탐색

- 스템당 AVAudioPlayerNode를 두고 하나의 엔진·공통 시간 원점으로 예약하는 설계를 검증한다.
- 재생 위치는 정규화된 sample frame을 기준으로 한다. UI 타이머는 표시만 담당한다.
- 탐색 시 모든 플레이어의 예약을 무효화하고 동일 프레임부터 다시 예약한다. 이전 completion이 새 상태를 덮어쓰지 않도록 세대 식별자를 둔다.
- 일시정지/재개·끝 도달·장치 재구성에서도 동일 시간축을 복원한다.
- 모델 출력 길이·시간 오프셋을 검증한다. 청크 결합 시 경계 왜곡과 padding/trim을 검사하고 스템마다 독립 정규화하지 않는다.
- 장시간 파일은 스트리밍 예약을 검토한다. 전체 곡을 모든 스템에 대해 RAM에 적재하는 구조는 피한다.

### 포맷과 지연

기존 엔진 목표는 48 kHz, 128 samples다. 모델 요구 sample rate는 모델 확인 후 별도로 정하며 엔진 설정을 그대로 강요하지 않는다. 모델 포맷 → 저장 포맷 → 장치 포맷 변환은 명시적으로 관리한다. WAV PCM 형식·bit depth는 저장량/품질 PoC 후 고정한다.

128 / 48000 = 약 2.67 ms는 버퍼 한 개의 시간이다. 왕복 지연에는 입력·출력 버퍼, 하드웨어, 변환 등이 포함된다. 128을 장치가 수락하는지와 부하 시 안정성을 확인하고 필요하면 256/512 등 검증된 설정으로 전환한다. 고정 지연 보장은 없다.

### 실시간 처리와 입력

오디오 콜백에서 추론·파일 I/O·락 대기·메모리 할당·UI 호출을 하지 않는다. 제어 변경은 오디오 제어 직렬 문맥에서 반영하고 gain 변화에는 짧은 ramp 적용을 검증한다. 최종 합산 시 clipping을 확인하고 headroom을 둔다. 리미터 추가는 확정 사항이 아니다.

마이크 권한은 실제 입력 사용 시 요청한다. 입력 채널 매핑(예: Scarlett의 악기 채널→stereo 출력)을 장치별로 검증한다. 모니터링은 기본 꺼짐이며 하드웨어 direct monitor와 앱 monitor를 동시에 켜서 이중 음성이 생기지 않도록 안내한다. 분리와 재생 동시 실행 여부는 부하 검증 전까지 보장하지 않는다.

## 장치와 OBS

기존 제안 순서는 Scarlett Solo 4세대 Loopback 또는 macOS 오디오 캡처, 이후 BlackHole·다중 출력 장치 검토다. 사용자 장치는 Scarlett Solo 4세대이며 Loopback을 통한 OBS 전달은 미검증이다. macOS/OBS 버전별 캡처 가능 범위도 검증 대상이다.

Core Audio 장치 식별과 AVAudioEngine의 입출력 장치 적용 API, 서로 다른 장치의 clock/sample rate, 장치 변경 시 엔진 재구성을 PoC로 확인한다. 서로 다른 입출력을 임의로 선택해도 자동으로 동작한다고 가정하지 않는다. Aggregate/Multi-Output 또는 별도 Audio Unit 경로가 필요하면 검증 결과를 기록한다.

OBS 테스트는 헤드폰 모니터링, 반주+악기 수신, 중복 경로 없음, 피드백 없음, 장치 재연결 복구를 포함한다. BlackHole은 검증된 경로에서 필요할 때만 사용하며 MVP 필수 설치로 단정하지 않는다.

## 저장 형식 — 보완안

프로젝트 디렉터리에 `project.json`, `stems/vocals.wav`, `stems/drums.wav`, `stems/bass.wav`, `stems/guitar.wav`, `stems/piano.wav`, `stems/other.wav`를 둔다. 원본 복사는 선택 정책으로 추후 확정하며 재생은 보관된 스템으로 독립 가능해야 한다.

manifest 필드: schemaVersion, projectID, name, source 표시 정보/해시, modelID/version, stem 상대 경로와 오디오 형식·frame count, 각 gain/mute/solo, monitor 설정. 장치 ID는 선택 힌트이며 로딩 시 현재 연결과 권한을 다시 검사한다. 모니터링은 재개 시 안전하게 꺼진 상태로 시작한다.

임시 폴더에 결과를 완성한 뒤 동일 볼륨 내 원자적 교체를 검토한다. 저장 실패 시 이전 manifest를 보존하고, 경로가 프로젝트 밖으로 벗어나지 않도록 검사한다. schema version 미지원·파일 누락·디스크 부족은 사용자에게 복구 가능한 오류로 표시한다. 입력 원본은 삭제하지 않는다.

## 상태 전이 — 보완안

```mermaid
stateDiagram-v2
    [*] --> Empty
    Empty --> Preparing: import
    Preparing --> Separating: validated
    Separating --> Ready: all stems committed
    Preparing --> Failed: error
    Separating --> Failed: error
    Separating --> Cancelled: cancel completed
    Cancelled --> Empty: cleanup
    Failed --> Empty: retry preparation
    Ready --> Playing: play
    Playing --> Ready: pause or end
```

실제 저장/탐색/장치 상태는 이 단순 상태도와 별도 관리한다. 취소 완료 전까지 Cancelled로 확정하지 않고, 이전 정상 프로젝트가 있으면 실패한 새 작업과 분리해 보존한다.
