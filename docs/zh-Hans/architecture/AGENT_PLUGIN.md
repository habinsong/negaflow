# 智能体插件结构

[文档首页](../README.md)

智能体插件让 AI 模型操作 negaflow。对话窗口、账户和模型连接都在独立项目 [`negaflow-mcp`](https://github.com/habinsong/negaflow-mcp) 中。应用打开一个本地控制通道，并执行收到的请求。

## 查找与批准

插件放在 `Plugins/agent`，与扫描仪插件并列，清单字段也相同，只是 `kind` 为 `"agent"`。文件安全检查、批准和 SHA-256 哈希遵循[扫描仪插件的规则](SCANNER_PLUGINS.md)，批准记录单独保存在 `agent-plugin-trust.json`。

- 没有有效插件时，不显示圆形 **N** 按钮。
- 批准之前，控制通道不会打开。
- 更新后哈希改变，应用会再次请求批准。

插件在自己的进程中运行。切换标签页或关闭 negaflow 都不会结束它。

## 控制通道

| | macOS | Windows |
|---|---|---|
| 通道 | Unix 套接字 `~/Library/Application Support/negaflow/Agent/control.sock` | 命名管道 `negaflow-agent-<用户名>` |
| 访问 | 权限 `0600`，对方进程必须属于同一用户 | 仅限同一用户 |

每个请求和每个响应都是一行 JSON。

```json
{"id": 1, "op": "tool", "name": "develop_set", "args": {"photos": ["3f2a9c01"], "adjust": {"exposure": 0.3}}, "conversation": "…"}
{"id": 1, "ok": true, "body": {"photos": 1, "rendering": true, "settings": {"exposure": 0.3}}}
{"id": 2, "ok": true, "body": {}, "images": ["<base64 jpeg>"]}
{"id": 1, "ok": false, "error": "…"}
```

| `op` | 作用 |
|---|---|
| `hello` | 协议版本、应用版本、语言和外观。对话窗口设置 `window` 以接收确认请求 |
| `tool` | 运行 15 个工具中的一个 |
| `turn.begin`、`turn.end` | 标记一次用户请求的开始和结束，并指定权限 |
| `turn.revertible`、`turn.revert` | 按请求撤销编辑 |
| `approval.answer` | 用户对确认请求的回答 |

## 权限

| 级别 | 工具 | 确认 |
|---|---|---|
| 读取 | 浏览、查看、测量 | 不询问 |
| 更改 | 显影、变换、导出、打印、扫描 | 仅在确认每项更改时询问 |
| 有风险 | 删除收藏集、胶卷或预设 | 非自动权限时询问 |
| 破坏性 | 移动、重命名原始文件或移到废纸篓，从图库移除照片或文件夹 | 始终询问 |

只读对话只能使用读取类工具。其他 MCP 应用在没有对话窗口的情况下调用时，由 negaflow 自己弹出确认。

工具与界面走同一条代码路径，因此编辑进入应用的撤销记录，原始文件保持不变。应用或已连接的扫描仪不支持的操作会以错误返回。
