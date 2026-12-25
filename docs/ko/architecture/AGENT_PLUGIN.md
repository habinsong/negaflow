# 에이전트 플러그인 구조

[문서 홈](../README.md)

에이전트 플러그인은 AI 모델이 negaflow를 조작하게 해 줍니다. 대화창과 계정, 모델 연결은 별도 프로젝트 [`negaflow-mcp`](https://github.com/habinsong/negaflow-mcp)에 있습니다. 앱은 로컬 제어 통로를 열고 요청받은 일을 합니다.

## 찾기와 승인

플러그인은 스캐너 플러그인과 나란히 `Plugins/agent`에 놓이고 매니페스트 필드도 같습니다. `kind`만 `"agent"`입니다. 파일 안전 검사와 승인, SHA-256 해시는 [스캐너 플러그인 규칙](SCANNER_PLUGINS.md)을 따르며 승인 기록은 `agent-plugin-trust.json`에 따로 둡니다.

- 올바른 플러그인이 없으면 둥근 **N** 버튼이 나오지 않습니다.
- 승인하기 전에는 제어 통로가 열리지 않습니다.
- 업데이트하면 해시가 바뀌므로 다시 승인을 받습니다.

플러그인은 별도 프로세스로 돕니다. 탭을 옮기거나 negaflow를 닫아도 끝나지 않습니다.

## 제어 통로

| | macOS | Windows |
|---|---|---|
| 통로 | Unix 소켓 `~/Library/Application Support/negaflow/Agent/control.sock` | 명명된 파이프 `negaflow-agent-<사용자 이름>` |
| 접근 | 권한 `0600`, 상대 프로세스도 같은 사용자여야 함 | 같은 사용자만 |

요청과 응답은 한 줄에 JSON 하나입니다.

```json
{"id": 1, "op": "tool", "name": "develop_set", "args": {"each": [{"photo": "3f2a9c01", "seen": "…", "set": {"exposure": 0.3}}]}, "conversation": "…"}
{"id": 1, "ok": true, "body": {"photos": [{"id": "3f2a9c01", "n": 1, "settings": {"exposure": 0.3}, …}]}, "images": ["<base64 jpeg>"]}
{"id": 1, "ok": false, "error": "…"}
```

| `op` | 하는 일 |
|---|---|
| `hello` | 프로토콜 버전, 앱 버전, 언어와 모양. 대화창은 `window`를 켜서 확인 요청을 받음 |
| `tool` | 도구 15개 중 하나를 실행 |
| `turn.begin`, `turn.end` | 사용자 요청 하나의 시작과 끝, 권한 지정 |
| `turn.revertible`, `turn.revert` | 요청 단위로 편집을 되돌림 |
| `approval.answer` | 확인 요청에 대한 사용자의 답 |
| `decide.answer` | `decide` 이벤트로 물은 사진에 대화창의 모델이 정한 값 |

언어나 화면 모드가 바뀌면 앱이 열린 대화창에 `{"event": "application"}`을 보냅니다.

`job`이나 `develop_set`이 기다리는 동안 앱은 대화창과 요청한 쪽에 `{"event": "progress", "tool": "scan", "done": 3, "total": 12, "fraction": 0.45}`를 보냅니다. `tool`이 없으면 기다림이 끝난 것입니다.

`develop_set`은 `each`에 사진마다 값을 하나씩 받습니다. `same`은 `photos` 전체에 같은 값을 넣습니다. `photo_view`와 사진의 모습을 바꾸는 도구는 다 그린 뒤에 번호 붙은 판과 사진마다의 밝기, 색, 기본값과 다른 설정을 돌려줍니다. 64장을 넘거나 60초가 지나면 아직 그리는 것에 `rendering`이 붙습니다.

`develop_set`의 `asks`에는 사진(`photos`)과 그 사진에 대한 말(`ask`)을 짝지어 적습니다. 여러 번 적힌 사진은 마지막 말만 따릅니다. 앱은 이 사진을 8묶음 안팎으로, 64장을 넘으면 8장까지씩 나눠 묶음마다 `{"event": "decide", "decision": "…", "ask": "…", "body": {…}, "images": […]}`를 대화창에 보냅니다. 대화창은 `each`나 `error`, `stopped`로 답합니다. 앱은 되돌리기 한 단계로 넣고, 값을 받지 못한 사진은 `missed`에 적습니다. 멈춘 답변이면 아무것도 바꾸지 않습니다. 대화창이 없으면 `asks`는 오류를 돌려줍니다.

## 권한

| 단계 | 도구 | 확인 |
|---|---|---|
| 읽기 | 목록, 보기, 측정 | 묻지 않음 |
| 변경 | 현상, 변형, 내보내기, 인화, 스캔 | 모든 변경을 확인할 때만 |
| 위험 | 컬렉션, 롤, 프리셋 삭제 | 자동 권한이 아니면 물음 |
| 파괴 | 원본 이동·이름 변경·휴지통, 라이브러리에서 사진이나 폴더 제거 | 항상 물음 |

읽기 전용 대화에서는 읽기 도구만 돕니다. 다른 MCP 앱이 대화창 없이 부르면 negaflow가 직접 확인창을 띄웁니다.

도구는 화면과 같은 코드 경로를 씁니다. 그래서 편집이 앱의 실행 취소 기록에 남고 원본 파일은 그대로입니다. 앱이나 연결된 스캐너가 지원하지 않는 일은 오류로 돌려줍니다.

내보내기와 함께 보낸 설정은 그 내보내기에만 쓰며 앱의 내보내기 설정은 그대로입니다.
