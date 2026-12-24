# Agent-Plug-in-Struktur

[Dokumentationsstart](../README.md)

Mit dem Agent-Plug-in bedient ein KI-Modell negaflow. Gesprächsfenster, Konten und Modelle liegen in einem eigenen Projekt, [`negaflow-mcp`](https://github.com/habinsong/negaflow-mcp). Die App öffnet einen lokalen Steuerkanal und führt die Anfragen aus.

## Finden und freigeben

Das Plug-in liegt in `Plugins/agent` neben den Scanner-Plug-ins und nutzt dieselben Manifestfelder, nur mit `kind` gleich `"agent"`. Dateiprüfungen, Freigabe und SHA-256-Hashes folgen den [Regeln für Scanner-Plug-ins](SCANNER_PLUGINS.md). Freigaben stehen getrennt in `agent-plugin-trust.json`.

- Ohne gültiges Plug-in erscheint der runde **N**-Knopf nicht.
- Bis zur Freigabe bleibt der Steuerkanal geschlossen.
- Ein Update ändert die Hashes, deshalb fragt die App erneut.

Das Plug-in läuft als eigener Prozess. Ein Tabwechsel oder das Schließen von negaflow beendet es nicht.

## Steuerkanal

| | macOS | Windows |
|---|---|---|
| Kanal | Unix-Socket `~/Library/Application Support/negaflow/Agent/control.sock` | Named Pipe `negaflow-agent-<Benutzername>` |
| Zugriff | Modus `0600`, und die Gegenseite muss demselben Benutzer gehören | Nur derselbe Benutzer |

Jede Anfrage und jede Antwort ist eine Zeile JSON.

```json
{"id": 1, "op": "tool", "name": "develop_set", "args": {"photos": ["3f2a9c01"], "adjust": {"exposure": 0.3}}, "conversation": "…"}
{"id": 1, "ok": true, "body": {"photos": 1, "rendering": true, "settings": {"exposure": 0.3}}}
{"id": 2, "ok": true, "body": {}, "images": ["<base64 jpeg>"]}
{"id": 1, "ok": false, "error": "…"}
```

| `op` | Aufgabe |
|---|---|
| `hello` | Protokollversion, App-Version, Sprache und Erscheinungsbild. Ein Gesprächsfenster setzt `window`, um Rückfragen zu erhalten |
| `tool` | Führt eines der 15 Werkzeuge aus |
| `turn.begin`, `turn.end` | Rahmt eine Benutzeranfrage ein und legt ihre Berechtigung fest |
| `turn.revertible`, `turn.revert` | Macht die Änderungen einer Anfrage rückgängig |
| `approval.answer` | Die Antwort des Benutzers auf eine Rückfrage |

## Berechtigungen

| Stufe | Werkzeuge | Rückfrage |
|---|---|---|
| Lesen | Blättern, ansehen, messen | Nie |
| Ändern | Entwickeln, transformieren, exportieren, drucken, scannen | Nur wenn jede Änderung bestätigt wird |
| Riskant | Sammlung, Film oder Vorgabe löschen | Außer bei automatischer Berechtigung |
| Zerstörend | Originale bewegen, umbenennen oder in den Papierkorb legen, Fotos oder Ordner aus der Mediathek entfernen | Immer |

Ein Gespräch mit der Berechtigung „Nur lesen“ hat nur Lesewerkzeuge. Ruft eine andere MCP-App ohne Gesprächsfenster an, stellt negaflow die Rückfrage selbst.

Die Werkzeuge nutzen denselben Code wie die Oberfläche. Änderungen landen im Rückgängig-Verlauf der App, Originaldateien bleiben unverändert. Was die App oder der verbundene Scanner nicht unterstützt, kommt als Fehler zurück.
