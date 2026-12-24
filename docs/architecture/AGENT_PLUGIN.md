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
{"id": 1, "op": "tool", "name": "develop_set", "args": {"photos": ["3f2a9c01"], "adjust": {"exposure": 0.3}}, "conversation": "…"}
{"id": 1, "ok": true, "body": {"photos": 1, "rendering": true, "settings": {"exposure": 0.3}}}
{"id": 2, "ok": true, "body": {}, "images": ["<base64 jpeg>"]}
{"id": 1, "ok": false, "error": "…"}
```

| `op` | Work |
|---|---|
| `hello` | Protocol version, app version, language and appearance. A chat window sets `window` to receive approval requests |
| `tool` | Runs one of the 15 tools |
| `turn.begin`, `turn.end` | Marks one user request and sets its permission |
| `turn.revertible`, `turn.revert` | Lists and undoes the edits of a request |
| `approval.answer` | The user's answer to an approval request |

## Permissions

| Effect | Tools | Approval |
|---|---|---|
| Read | Browsing, viewing, measuring | Never |
| Change | Develop, transform, export, print, scan | When every change is confirmed |
| Risky | Deleting a collection, roll or preset | Unless the permission is automatic |
| Destructive | Moving, renaming or trashing originals, removing photos or folders from the library | Always |

A read-only conversation can only use reading tools. If another MCP app calls without a chat window, negaflow shows the question itself.

Tools go through the same code paths as the screen, so edits enter the app undo history, and original files stay unchanged. What the app or the connected scanner does not support is returned as an error.
