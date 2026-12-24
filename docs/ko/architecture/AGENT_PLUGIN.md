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
{"id": 1, "op": "tool", "name": "develop_set", "args": {"photos": ["3f2a9c01"], "adjust": {"exposure": 0.3}}, "conversation": "…"}
{"id": 1, "ok": true, "body": {"photos": 1, "rendering": true, "settings": {"exposure": 0.3}}}
{"id": 2, "ok": true, "body": {}, "images": ["<base64 jpeg>"]}
{"id": 1, "ok": false, "error": "…"}
```

| `op` | 하는 일 |
|---|---|
| `hello` | 프로토콜 버전, 앱 버전, 언어와 모양. 대화창은 `window`를 켜서 확인 요청을 받음 |
| `tool` | 도구 15개 중 하나를 실행 |
| `turn.begin`, `turn.end` | 사용자 요청 하나의 시작과 끝, 권한 지정 |
| `turn.revertible`, `turn.revert` | 요청 단위로 편집을 되돌림 |
| `approval.answer` | 확인 요청에 대한 사용자의 답 |

## 권한

| 단계 | 도구 | 확인 |
|---|---|---|
| 읽기 | 목록, 보기, 측정 | 묻지 않음 |
| 변경 | 현상, 변형, 내보내기, 인화, 스캔 | 모든 변경을 확인할 때만 |
| 위험 | 컬렉션, 롤, 프리셋 삭제 | 자동 권한이 아니면 물음 |
| 파괴 | 원본 이동·이름 변경·휴지통, 라이브러리에서 사진이나 폴더 제거 | 항상 물음 |

읽기 전용 대화에서는 읽기 도구만 돕니다. 다른 MCP 앱이 대화창 없이 부르면 negaflow가 직접 확인창을 띄웁니다.

도구는 화면과 같은 코드 경로를 씁니다. 그래서 편집이 앱의 실행 취소 기록에 남고 원본 파일은 그대로입니다. 앱이나 연결된 스캐너가 지원하지 않는 일은 오류로 돌려줍니다.
