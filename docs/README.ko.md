<p align="center"><a href="../README.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.en.md">English</a> · <strong>한국어</strong></p>

<p align="center">
  <img src="images/readme/welcome-ko.webp" alt="README에 오신 걸 환영해요!" width="430">
</p>

<h1 align="center">Whale Girl · 쿠지라짱 (鲸鲸)</h1>

<p align="center">내 컴퓨터에서 실행되는 위챗 AI 친구예요. 이야기를 기억하고 어울리는 이모티콘도 보내 줘요.</p>

<p align="center">
  <a href="https://github.com/Banan1cee/whale_girl/releases/latest"><img src="https://img.shields.io/github/v/release/Banan1cee/whale_girl" alt="GitHub Release"></a>
  <a href="https://github.com/Banan1cee/whale_girl/actions/workflows/tests.yml"><img src="https://github.com/Banan1cee/whale_girl/actions/workflows/tests.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="https://github.com/Banan1cee/whale_girl/stargazers"><img src="https://img.shields.io/github/stars/Banan1cee/whale_girl?style=flat-square&amp;label=Stars" alt="GitHub Stars"></a>
  <a href="../LICENSE"><img src="https://img.shields.io/badge/License-AGPL%20v3-blue.svg" alt="AGPL-3.0-only"></a>
</p>

<p align="center"><a href="https://github.com/Banan1cee/whale_girl/releases/latest"><strong>Windows용 다운로드</strong></a> · <a href="https://wgirl.zyyc.cc/">홈페이지</a> · <a href="接入微信.md">설정 안내</a> · <a href="https://github.com/Banan1cee/whale_girl/issues">문제 신고</a></p>

## 쿠지라짱이 집에 돌아왔어요

<img align="right" width="166" src="images/readme/thanks.webp" alt="늘 함께해 주셔서 고마워요">

저장소가 열리지 않던 때는 솔직히 마음이 불안했어요. 주소가 바뀌어도 얼마나 많은 분이 쿠지라짱을 다시 찾아 주실지, 이 작은 고래를 계속 함께 키워 주실지 알 수 없었거든요.

특히 문제가 생겼을 때 그냥 떠나지 않고 다시 찾아와 알려 주신 분들께 감사드려요. 고쳤다고 생각한 문제도 패치를 설치하고 몇 번씩 시험한 뒤, 스크린샷과 로그를 들고 돌아와 “첫 메시지는 가요. 그런데 조금 지나면 또 멈춰요”라고 알려 주셨죠. 처음 온 분들을 위해 설치 파일을 찾아 주고 설정을 하나씩 도와준 분도, 임시 저장소까지 따라와 코드를 쓰고 PR을 보내 준 분도 계셨어요.

다들 물고기 한 마리 키워 보고 싶어서 오셨을 텐데, 어느새 저와 함께 그 물고기를 고치고 계셨네요. 그동안 곁을 지켜 주셔서 정말 고맙습니다.

드디어 쿠지라짱을 집에 데려왔어요. 이 저장소를 다시 열 수 있어서 기쁩니다. 무엇보다 여기에서 여러분을 다시 만나서 더 기뻐요.

— Banan1cee

> **기존 저장소가 복구됐어요.** [4.6.3.1](https://github.com/whalegirl12/whale_girl/releases/tag/windows-v4.6.3.1)은 임시 저장소의 마지막 버전이에요. 앞으로 업데이트 확인, 문제 신고, 코드 기여는 [Banan1cee/whale_girl](https://github.com/Banan1cee/whale_girl)에서 해 주세요.

## 시작하기

Windows 10 또는 11에서 [호환되는 위챗 버전](接入微信.md)에 로그인하세요. 처음에는 보조 계정으로 테스트해 보세요. 위챗과 Whale Girl은 같은 권한으로 실행하고, 설치 경로는 `D:\WhaleGirl`처럼 영문과 숫자로 지정하는 것이 좋습니다.

1. [릴리스 페이지](https://github.com/Banan1cee/whale_girl/releases/latest)에서 전체 설치 파일인 `whale-girl-<버전>-setup.exe`를 받아 실행하세요.
2. 바탕 화면에서 ‘鲸鲸’을 열고 ‘设置’에서 모델을 선택하세요. 필요한 경우 API 키를 입력합니다.
3. ‘微信桥接’에서 로그인한 계정을 선택하고 ‘启动’을 누르세요.
4. ‘状态’에서 코어와 브리지가 모두 실행 중인지 확인하세요. 다른 위챗 계정으로 “안녕!”이라고 보내 보세요.
5. 답장이 오면 ‘人设 → 添加主人’에서 방금 대화한 상대를 선택하세요. 주인은 여러 명 등록할 수 있습니다.

DeepSeek, GLM, SiliconFlow, Qwen, Doubao, OpenCode와 OpenAI 호환 API를 지원합니다. Ollama 같은 로컬 서비스에서 인증을 요구하지 않으면 키를 비워 두어도 됩니다.

> **이전 버전에서 업데이트하기**　4.6.3 이하에서는 ‘检查更新’을 누르세요. 업데이트가 보이지 않으면 `data/`와 `config.json`을 백업하고 앱을 완전히 종료한 뒤, [전체 설치 파일](https://github.com/Banan1cee/whale_girl/releases/latest)로 기존 폴더에 덮어쓰세요.

## 쿠지라짱은 뭘 할 수 있나요?

<img align="right" src="images/readme/cheer.webp" width="136" alt="기뻐하는 쿠지라짱">

**단체 채팅 예시**

> **나**　@쿠지라짱 나 면접 붙었어!<br>
> **쿠지라짱**　어제는 분명 안 될 거라더니? 오늘 축하 파티에 내 자리도 남겨 줘!

| 기능 | 설명 |
| --- | --- |
| 단체 채팅 | 멘션이나 이름을 알아듣고 대화에 맞춰 짧게 답합니다. 이야기가 끝나면 끼어들지 않습니다. |
| 기억 | 주인이 개인 채팅에서 알려 준 사실을 기억하고 오래된 단체 대화는 요약합니다. 이미지를 인식하지 못하면 추측을 피합니다. |
| 이모티콘 | 자동 전송은 기본적으로 꺼져 있습니다. 활성화하면 이미지 설명을 바탕으로 상황에 맞는 이모티콘을 고릅니다. |
| 모멘트 | 선택한 계정의 로컬 캐시를 읽습니다. 좋아요, 댓글, 문구 복사는 사용자가 직접 실행합니다. |
| 일기 | 하루에 최대 한 편을 `data/diary/YYYY/MM-DD.md`에 저장합니다. |
| 음성 | 받은 음성을 텍스트로 바꿉니다. BreezeBlue, MiniMax, SiliconFlow로 음성 답장도 보낼 수 있습니다. |
| 검색 | 모델 내장 검색, DeepSeek, 즈후, Bing, 360을 지원하며 인기 검색어와 링크 본문도 읽습니다. |
| 관리 | 등록된 주인은 개인 채팅에서 관리 암호를 확인한 뒤 발언 제한, 제한 해제, 모델 변경을 할 수 있습니다. |
| 캐릭터 | 성격, 말투, 알림, 먼저 말 걸기 등을 설정합니다. |
| 진단 | 로그, 계정, UI 자동화 상태와 업데이트를 확인합니다. |

<details>
<summary><strong>내 이모티콘을 가르쳐 주려면</strong></summary>

1. 코어를 시작하고 ‘表情包’를 켜세요. 이미지 파일을 추가하거나 분류 폴더에 넣고 의미를 직접 적습니다. 확인을 거쳐 이미지 인식 서비스로 설명을 만들 수도 있습니다.
2. 팩 ID, 버전, 작성자, 사용 허가 정보를 입력합니다. ZIP에는 원본, 설명, 검색용 벡터가 포함됩니다. 공유하기 전에 내용을 확인하세요. 내보내기만 해서는 공개되지 않습니다.
3. ZIP을 미리 본 뒤 설치하거나 ‘插件市场 → 表情包’에서 팩을 고르세요. 팩 하나에 1~200장, 이미지 한 장에 최대 4 MiB, ZIP 전체에 최대 16 MiB까지 허용됩니다.
4. 활성화한 팩과 개인 이미지를 함께 검색합니다. 업데이트할 때는 ID와 작성자를 유지하고 세 부분으로 된 버전 번호를 올리세요. 팩을 지워도 개인 이미지와 설명은 남습니다.

[이모티콘 팩 만들기와 공유](表情包制作与分享.md)

</details>

## 플러그인과 테마

[마켓](https://github.com/Muzi0336/WG-plugins)에서 설치하거나 ‘插件市场 → 从本地安装’에서 호환 ZIP을 가져올 수 있습니다. 설치한 플러그인 옆의 설정을 열어 기능을 조정하세요. 플러그인 권한은 4단계입니다. 테마는 별도로 관리되며 메뉴, 버튼, 배경화면 등을 바꿉니다. 설치 전 출처와 권한부터 확인하세요.

코딩 AI로 플러그인, 테마, 이모티콘 팩을 만들려면 그 AI 도구에 [whale-plugin-author](https://github.com/Muzi0336/WG-plugins/tree/main/scripts/skills/whale-plugin-author)를 설치하세요. [제작자 안내서](插件作者入门.md)에 설치 명령과 프롬프트 예시가 있습니다.

## 업데이트, 종료 및 복구

- ‘检查更新’을 누르면 `release-manifest.json`을 읽고 공식 설치 파일을 받은 뒤 SHA-256을 확인합니다. 업데이트 전 `data/`와 `config.json`을 백업하세요. 설치 폴더를 바꾼다면 데이터도 직접 옮겨야 합니다.
- ‘停止’를 누른 뒤 실행기를 닫으세요. 종료 후에도 프로세스가 남았다면 설치 폴더에서 `powershell -File scripts\stop-all.ps1`을 실행하세요. `data\PAUSED`가 생성되어 자동 재시작을 막습니다.
- `WhaleLauncher.exe`를 다시 열고 ‘启动’을 누르면 일시 정지가 해제됩니다.

<details>
<summary><strong>설치 파일 구성과 휴대폰 제어</strong></summary>

Windows 설치 파일에는 Node.js, Python 3.12, `wechatauto`, Flutter 런타임이 들어 있습니다. 음성 답장에는 Python/WinRT를 사용합니다. .NET 데스크톱 런타임을 따로 설치하거나 `npm install`을 실행할 필요가 없습니다. EXE, DLL, `launcher_runtime/`은 함께 두세요.

[휴대폰 콘솔](../tools/remote-console/README.md)은 별도 포트를 사용합니다. 두 기기를 같은 Tailscale 네트워크에 연결하고 PC의 위챗과 Whale Girl을 일반 사용자 권한으로 실행하세요. 실행기는 관리하는 코어와 [명명된 파이프](架构总览.md#本地连接)로 통신합니다.

</details>

## 설정

<img align="right" src="images/readme/settings.webp" width="120" alt="윙크하며 슬라이더를 조절하는 쿠지라짱">

`data/settings.json`이 `config.json`보다 우선합니다. ‘设置 → 管理员魔咒’에서 관리 암호를 설정하세요. 등록된 주인이 개인 채팅에서 인증하면 관리 명령을 사용할 수 있습니다. Windows 관리자 권한은 필요하지 않습니다. [설정 예시](../config/config.example.json)<br clear="right">

| 항목 | 용도 |
| --- | --- |
| `provider` / `deepseek.apiKey` | 모델 제공자와 API 키 |
| `persona.master.names` / `persona.master.wxids` | 주인 이름과 위챗 내부 ID(WXID) |
| `gateway.wechat.inboundToken` | 브리지 토큰. 기본값을 바꾸세요 |
| `group.requireAt` | 단체방에서 멘션이 필요한지 여부 |
| `chat.privateMaxChars` | 개인 답장 최대 글자 수 |
| `diary.enabled` / `diary.time` | 일기 활성화 및 생성 시각 |

## Linux와 Docker 미리보기

Linux 버전은 프로세스 관리자, CLI, Flutter와 웹 제어 화면, Xvfb, systemd, 두 가지 Docker 구성을 제공합니다. 지원 범위는 [Ubuntu 24.04 실기 검증 기록](linux-deployment.md)을 확인하세요.

`linux/amd64`용 Docker와 Compose를 준비하고 `compose.yaml`이 담긴 소스 압축을 풉니다. 기존 사용자는 먼저 [데이터 보존 방법](linux-deployment.md#docker-upgrade)을 확인하세요. 처음에는 브라우저에서 QR 로그인과 위챗 조작이 가능한 화면 제공 버전을 권장합니다.

- Windows에서는 Docker Desktop을 열고 `docker-start.cmd`를 두 번 클릭하세요.
- Linux에서는 프로젝트 루트에서 `sh docker-start.sh`를 실행하세요.

처음 빌드할 때 위챗과 의존성을 내려받습니다. `Y`를 눌러 페어링 키를 생성하고 터미널에 표시된 주소(기본 `http://127.0.0.1:8788/`)에서 `pairingKey`를 입력하세요. [원격 접속 및 경량 버전](linux-deployment.md#5-docker)

## 문서

상세 문서는 중국어로 제공됩니다.

- **사용 방법**　[설정과 관리 명령](设置说明.md) · [캐릭터 설정 공유](人设打包与分享.md) · [위챗 연결과 다중 계정](接入微信.md) · [일기와 문제 해결](日记功能.md) · [모멘트](朋友圈实现.md) · [검색 방식](搜索模块.md)
- **운영과 개발**　[로그 확인](功能日志.md) · [메모리 관리](记忆系统.md) · [아키텍처](架构总览.md) · [Linux 설치 및 검증](linux-deployment.md) · [빌드와 서명](打包与签名.md)
- **플러그인**　[플러그인 제작](插件作者入门.md) · [마켓 규칙](插件市场规范.md) · [플러그인 안전성 검사](插件安全检测.md) · [플러그인 설치](插件下载指南.md)
- **변경 기록**　[Windows 변경 기록](CHANGELOG.md) · [Linux 변경 기록](linux/CHANGELOG.md) · [Docker 변경 기록](docker/CHANGELOG.md)

## 개발

<img align="right" src="images/readme/coding.webp" width="118" alt="동그란 안경을 쓰고 코딩하는 쿠지라짱">

빌드와 릴리스 과정은 [기여 안내서](../CONTRIBUTING.md)에 있습니다. 코어는 CommonJS를 사용하며 런타임 npm 의존성이 없습니다. `npm test`와 `npm run ci`로 검증할 수 있습니다.

<details>
<summary><strong>프로젝트 구조와 로컬 데이터</strong></summary>

```text
whale-girl/
├─ server.js                # HTTP 서비스와 웹훅
├─ WhaleLauncher.exe        # 실행기
├─ src/                     # Node.js 코어
├─ bridge/                  # Windows 위챗 브리지
├─ bridge_linux/            # Linux 브리지
├─ linux/                   # Linux 프로세스 관리, CLI, systemd
├─ installer/linux/         # Linux 서버와 Docker
├─ launcher_flutter/        # Flutter 실행기
├─ launcher/                # 이전 WPF 구현
├─ installer/               # Windows 설치 프로그램
├─ config/                  # 설정 템플릿
├─ assets/                  # 캐릭터와 이모티콘
├─ scripts/                 # 빌드와 유지보수
├─ docs/                    # 안내서와 변경 기록
├─ website/                 # 공식 사이트
├─ vendor/                  # 고정 버전 wechatauto
└─ tests/                   # 자동 테스트
```

`data/`, `runtime/`, `artifacts/`, `config.json`은 로컬에서 생성되며 저장소에 포함하지 않습니다.

</details>

## 보안 및 개인정보

<img align="right" src="images/readme/privacy.webp" width="132" alt="자물쇠를 안고 쉿 하는 쿠지라짱">

- 클라우드 모델을 사용하면 답변에 필요한 대화 내용이 선택한 서비스 제공자에게 전송됩니다. [개인정보 처리방침](PRIVACY.md)
- 독립 HTTP 코어의 기본 주소는 `127.0.0.1:8787`입니다. 외부 접속용 로그인이 없으므로 인터넷에 공개하지 마세요.
- API 키, 위챗 ID, 그룹 ID, 대화 기록을 저장소에 올리지 마세요.
- 브리지는 UI 자동화와 로컬 데이터베이스 읽기를 사용합니다. 위챗 클라이언트를 수정하거나 코드를 주입하지 않지만, 위챗 약관에 위배되거나 계정이 제한될 수 있습니다. 공개 채팅방에서 자동 답장을 켤 때는 주의하세요.
- 마켓 등록이나 검사가 외부 플러그인의 안전을 보장하지는 않습니다. 정보 유출, 데이터 손상, 잘못된 메시지 전송, 계정 제한, 추가 비용이 발생할 수 있습니다. 출처와 권한을 확인하고 먼저 백업하세요. 문제가 생기면 플러그인을 끄고 ID와 버전을 알려 주세요. [면책 안내](插件免责声明.md)

## 다운로드 및 서명

[공식 릴리스](https://github.com/Banan1cee/whale_girl/releases/latest)에서 설치 파일과 `SHA256SUMS.txt`를 확인하세요. 아직 배포용 코드 서명이 완료되지 않아 Windows에 ‘알 수 없는 게시자’가 표시될 수 있습니다. [검증 방법](DOWNLOAD.md) · [서명 정책](CODE_SIGNING_POLICY.md)

## 감사의 말

- 아이콘은 上善无形의 오리지널 캐릭터를 바탕으로 만든 2차 창작물입니다. [저작자 표시](NOTICE.md)
- [wechatauto-replica](https://github.com/fanyuantaier/wechatauto-replica) (Apache-2.0)　Windows 위챗 4.x 자동화 라이브러리입니다. 고정 버전은 `vendor/wechatauto/`에 있습니다.
- [wxauto](https://github.com/cluic/wxauto) (Apache-2.0)　자동화 설계와 인터페이스에 영감을 준 프로젝트입니다.
- [VB-CABLE](https://vb-audio.com/Cable/)　음성 전송용 가상 오디오 케이블입니다. 공식 설치 프로그램만 포함합니다.

## 라이선스

[AGPL-3.0-only](../LICENSE)를 적용합니다. 상업적 사용이 가능합니다. 수정본을 배포하거나 네트워크로 서비스할 때는 라이선스에 따라 해당 버전의 전체 소스 코드를 제공하고 [저작자 표시](NOTICE.md)를 유지하세요.

---

<p align="center">
  <img src="images/readme/farewell.webp" width="150" alt="작은 고래와 함께 파도 위에서 손을 흔드는 쿠지라짱"><br>
  끝까지 읽어 줘서 고마워요. 단체 채팅방에서 또 만나요!
</p>
