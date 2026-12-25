# Agent plugin architecture

[Docs home](../README.md)

The agent plugin lets an AI model operate negaflow. The chat window, accounts and models live in a separate project, [`negaflow-mcp`](https://github.com/habinsong/negaflow-mcp). The app opens a local control channel and carries out the requests.

## Finding and approving

The plugin sits in `Plugins/agent`, next to the scanner plugins, and uses the same manifest fields with `kind` set to `"agent"`. File safety checks, approval and SHA-256 hashes follow the [scanner plugin rules](SCANNER_PLUGINS.md). Approvals are kept separately in `agent-plugin-trust.json`.

- Without a valid plugin, the round **N** button is not shown.
- Until the plugin is approved, the control channel does not open.
- An update changes the hashes, so the app asks for approval again.

The plugin runs as its own process. Switching tabs or closing negaflow does not end it.

## Control channel

| | macOS | Windows |
|---|---|---|
| Channel | Unix socket `~/Library/Application Support/negaflow/Agent/control.sock` | Named pipe `negaflow-agent-<user name>` |
| Access | Mode `0600`, and the peer must be the same user | The same user only |

Each request and each reply is one line of JSON.

```json
{"id": 1, "op": "tool", "name": "develop_set", "args": {"each": [{"photo": "3f2a9c01", "seen": "…", "set": {"exposure": 0.3}}]}, "conversation": "…"}
{"id": 1, "ok": true, "body": {"photos": [{"id": "3f2a9c01", "n": 1, "settings": {"exposure": 0.3}, …}]}, "images": ["<base64 jpeg>"]}
{"id": 1, "ok": false, "error": "…"}
```

| `op` | Work |
|---|---|
| `hello` | Protocol version, app version, language and appearance. A chat window sets `window` to receive approval requests |
| `tool` | Runs one of the 15 tools |
| `turn.begin`, `turn.end` | Marks one user request and sets its permission |
| `turn.revertible`, `turn.revert` | Lists and undoes the edits of a request |
| `approval.answer` | The user's answer to an approval request |
| `decide.answer` | The values the chat window's model chose for the photos in a `decide` event |

The app sends an open chat window `{"event": "application"}` when the language or appearance changes.

While `job` or `develop_set` waits, the app sends the chat window and the caller `{"event": "progress", "tool": "scan", "done": 3, "total": 12, "fraction": 0.45}`. An event without `tool` means the wait is over.

`develop_set` takes one entry per photo in `each`; `same` applies one set of values to all `photos`. `photo_view` and the tools that change how photos look answer once rendering is finished, with numbered sheets and, for each photo, brightness, colour and the settings that differ from the default. Above 64 photos, or after 60 seconds, `rendering` marks what is still being drawn.

`asks` in `develop_set` is a list of `photos` with the `ask` that applies to them; a photo listed twice goes by the last entry. The app splits all of these photos into about eight groups, or into groups of up to eight above 64 photos, and sends the chat window one `{"event": "decide", "decision": "…", "ask": "…", "body": {…}, "images": […]}` per group. The window answers with `each`, or with `error` or `stopped`. The app applies everything as one undo step, lists photos without values in `missed`, and changes nothing if the reply was stopped. Without a chat window, `asks` returns an error.

## Permissions

| Effect | Tools | Approval |
|---|---|---|
| Read | Browsing, viewing, measuring | Never |
| Change | Develop, transform, export, print, scan | When every change is confirmed |
| Risky | Deleting a collection, roll or preset | Unless the permission is automatic |
| Destructive | Moving, renaming or trashing originals, removing photos or folders from the library | Always |

A read-only conversation can only use reading tools. If another MCP app calls without a chat window, negaflow shows the question itself.

Tools go through the same code paths as the screen, so edits enter the app undo history, and original files stay unchanged. What the app or the connected scanner does not support is returned as an error.

Settings sent with an export apply to that export only and leave the app's export settings unchanged.
