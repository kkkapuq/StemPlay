# 기술 스택 및 선정 근거

기준일: 2026-12-25. 로컬 구현과 실기기 측정, 배포 전 검증 항목을 구분한다.

| 영역 | 기존 기술안 | 선정 근거 | 현재 상태 |
| --- | --- | --- | --- |
| 언어·UI | Swift / SwiftUI · AppKit | 시간 눈금에서 마우스를 누른 시점의 Shift 상태를 NSView로 구분 | 기존안, 버전 미고정 |
| 오디오 재생 | AVAudioEngine / AVAudioPlayerNode / AVAudioMixerNode | 스템·테이크·악기 모니터를 하나의 출력에서 합산 | 6스템은 10분 오프라인 동기화·20회 탐색 통과. 실기기 44.1 kHz·512프레임에서도 스템 간 최대 상대 오차 0프레임 확인. 녹음 테이크와 반주의 실기기 정렬은 미검증 |
| 파형 | AVAudioFile · Accelerate/vDSP · SwiftUI Canvas | 별도 파일 핸들로 블록을 읽고 스템별 피크와 채널별 합산 피크를 계산한다. | 6스템 신호 구분, 모노 테이크 분할 읽기, 공통 시간축 렌더링 확인 |
| 악기 모니터 | Core Audio Matrix Mixer | 기존 출력 게인을 2배까지 사용한다. 평균 미터와 별도로 출력 피크 홀드를 읽어 짧은 피크를 감지한다. | 오프라인 양쪽 채널 증폭·순간 피크 감지와 해제·녹음 원본 유지 확인. 사용자가 증폭 테스트에서 특이사항이 없다고 확인 |
| A–B 구간 반복 | AVAudioPlayerNode · AVAudioTime · DispatchQueue | 파일 구간을 공통 시간축에 미리 예약하고 렌더 완료 통지로 보충한다. 구간 전체를 메모리에 복제하지 않는다. | 44.1/48 kHz에서 기본 속도 100회 반복과 테이크 동기화, 변속 시 클릭 경계 확인. 선택 구간 반복 사용자 재시험 완료. 장치 전환 검증 대기 |
| 메트로놈 | AVAudioPlayerNode · AVAudioPCMBuffer · 기존 TempoAnalyzer | 기기에서 박자를 추정하고 강박·약박을 미리 합성해 공통 시간축에 예약한다. 추가 모델과 외부 음원이 필요 없다. | 44.1/48 kHz 오프라인 재생·탐색·녹음·저장 검증 통과. 실연과 OBS 클릭 확인 대기 |
| 장치 제어 | Core Audio · 입력 전용 AUHAL · AVAudioSourceNode | 다중 출력을 그대로 사용하고 입력과 출력 사이에 Swift Synchronization 기반 순환 버퍼 사용 | 다중 출력 기기에서 무음 재생·탐색·재개 확인. 사용자가 OBS 정상 송출과 체감 지연 없음을 확인했다. 왕복 지연 수치는 미측정 |
| 디코딩 | AVFoundation | 로컬 음원 디코딩 및 포맷 처리 | WAV·MP3 직접 분리, MP4·M4A 첫 오디오 트랙을 AVAssetReader로 추출. 로컬 시험 파일 검증, 코덱별 호환성 추가 확인 |
| AI | MLX + HTDemucs | Apple Silicon을 우선 활용하려는 기존 방향 | Python MLX 6스템 추론 확인 |
| 분리 실행기 | CPython 3.12 · Python MLX worker | 개발용 가상환경과 독립형 앱의 내장 프로세스 분리 | 로컬 DMG의 6스템 분리 확인. 별도 Mac 설치 검증 대기 |
| 저장 | Codable / JSON / WAV | 읽기 쉬운 메타데이터와 재사용 가능한 분리 음원 | v1은 녹음 상태를 별도 practice.json에 자동 저장하고 v2 .stemplay는 문서 안에 함께 보관한다. 6개 WAV·믹서 복원 검증. 입력 콜백·Swift Synchronization 원자 연산·모노 WAV·테이크 전용 AVAudioPlayerNode로 1× 녹음과 재생 구현. 실기기 정렬 미검증 |
| 효과 | Audio Unit | 네이티브 효과 처리·확장 후보 | P1, MVP 필수 아님 |

## MLX + HTDemucs를 확정 기술로 쓰지 않는 이유

M0.3은 Python demucs-mlx 1.6.1, MLX 0.32.5와 htdemucs_6s를 사용한다. 모델의 여섯 출력은 역할명으로 대응시키고 Piano와 Other를 독립 보존한다. M2 Pro에서 캐시된 가중치로 오프라인 추론을 확인했다. 6개 독립 WAV 저장과 역할별 샘플 일치를 검증했다. 대표곡 엘저넌 청취에서 피아노 Solo에 다른 소리가 조금 섞였다. 모델·실행기를 개인용 앱에 포함했다. 공개 릴리스 전 배포 조건과 고지 검토가 남아 있다.

검증 순서: 실제 구현 저장소 확보 → 라이선스/가중치 출처 확인 → 의존성 고정 → 기준 음원으로 6스템 생성 → 기준 구현 대비 길이·품질 비교 → 긴 음원 메모리·취소 → 앱 번들/오프라인 실행. 어느 단계든 실패하면 실패 근거를 기록하고 기술 선택을 재검토한다.

Python MLX는 호환성을 자동 해결하는 대안이 아니다. 그 경로에서도 동작 가능한 포팅이 필요하다. 원본 Demucs의 실행 환경을 MLX와 동일하다고 가정하지 않는다. 다른 추론 백엔드로 바꾸려면 로컬·무료 조건을 보존하고 결정 기록을 남긴다.

## 기술 검증 목록

| ID | 질문 | 통과 증거 | 실패 시 처리 |
| --- | --- | --- | --- |
| V01 | Swift MLX + HTDemucs 실행 가능한가? | 저장소/commit/가중치 해시, 6스템 생성 로그, 기준 품질 비교 | Python MLX 경로 별도 평가 |
| V02 | Python MLX 경로 배포 가능한가? | 깨끗한 Mac에서 worker 실행·취소·오프라인 재실행 | 백엔드 재선정 검토, 완료 주장 금지 |
| V03 | 모델을 무료로 제공할 수 있는가? | 코드·가중치 각각 라이선스/배포 조건·고지 목록 | 해당 배포 방식 또는 모델 변경 |
| V04 | 여섯 스템 동기화와 탐색이 유지되는가? | 공통 신호 재생·탐색 캡처, 프레임 정렬 기록 | 스케줄링 구조 수정 |
| V05 | Core Audio 장치·채널 조회 및 모니터 미터가 제조사와 무관하게 동작하는가? 오디오인터페이스 128 buffer가 안정적인가? | 실제 세대, 드라이버/OS, 적용 sample rate, 지연·드롭아웃 로그 | 검증 버퍼/장치 경로로 조정 |
| V07 | 지원 입력 형식을 디코딩하는가? | WAV/MP3 등 대표·손상 파일 결과 | 지원 형식 명시·오류 안내 |
| V08 | 실행 환경과 패키징은 충분한가? | macOS/칩/RAM/Xcode 매트릭스, 모델 설치·권한 재현 | 최소 환경 재설정 |
| V09 | 동일 원곡의 검증된 6스템 자동 저장·재사용과 긴 파일 처리·취소가 안전한가? | 메모리·시간, 디스크 부족/중단·복원 결과 | 청크/저장 설계 수정 |

## 배포와 버전

- **버전** — 일반 앱은 macOS 15 빌드 대상을 유지한다. 개인용 1.0.0 빌드 1은 arm64 전용이다. 이번 MLX 0.32.5의 `core`, `libmlx`, `libjaccl`에 기록된 최소 버전은 모두 26.2다. 이 값을 앱 배포 대상으로 지정했다. 26.2 실기기와 Intel은 미검증이다.
- **무료 배포** — Command Line Tools의 clang, swiftc, install_name_tool, codesign, iconutil, hdiutil로 만든다. Python 3.12.12와 [고정 패키지](../Tools/M03/requirements.txt)를 사용했다. ad-hoc 서명은 Developer ID나 Apple 공증을 제공하지 않는다. [Apple의 배포 안내](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)와 [다운로드 앱 실행 정책](https://support.apple.com/ko-kr/102445)을 참고한다.
- **모델** — [MLX 모델 카드](https://huggingface.co/ssmall256/demucs-mlx)는 Meta의 체크포인트 변환본에 MIT를 표기한다. [Demucs 원본](https://github.com/facebookresearch/demucs)과 [변환기](https://github.com/ssmall256/demucs-mlx)를 구분한다. 가중치와 설정 파일의 SHA-256을 demucs-mlx 1.6.1의 공개 목록과 대조한다.
- **공개 전 검토** — 앱의 `Contents/Resources/Licenses`와 `Python/site-packages` 아래에 고지 파일을 넣었다. GitHub Releases 공개 전 모델·런타임·코덱별 조건과 libsndfile·libsoxr 등 의존성의 고지 및 소스 제공 범위를 점검한다. App Store 등록과 유료 개발자 계정은 이번 계획에 포함하지 않는다.

## 확인한 공식 자료

2026-12-07 웹 확인. 아래는 참고 자료이며 StemPlay 실증 결과가 아니다.

- [Apple AVAudioEngine 문서](https://developer.apple.com/documentation/avfaudio/avaudioengine): 공식 API 진입점 확인. 장치 선택·스케줄링의 구체 API 검토는 후속 과제.
- [MLX 공식 저장소](https://github.com/ml-explore/mlx): Apple Silicon 대상 프레임워크 확인. HTDemucs 포팅의 존재·성능을 입증하지 않음.
- [Demucs 원본 저장소](https://github.com/facebookresearch/demucs): 모델 계열 참고. 저장소는 2025-01-01 보관 처리된 상태로 표시됨. 유지보수·고정 버전·배포 가능성을 따로 검토해야 함.

## P2 기술 후보

연습 프로젝트는 macOS 문서 패키지와 버전이 있는 JSON·WAV를 사용한다. 템포 분석은 Accelerate의 vDSP로 로컬에서 수행한다. AVAudioEngine의 반주 버스와 각 테이크에 시스템 AVAudioUnitTimePitch를 사용한다. 별도 라이브러리나 모델은 추가하지 않았다. [오프라인 테스트](../Tests/StemPlayTests/TempoTests.swift)로 지속음의 주파수와 클릭 간격, 재생 길이와 테이크 변환을 확인했다. 실기기에서의 지연·박자 정렬과 청취 품질은 추가 검증 대상이다.
