# Architecture du module agent

[Accueil de la documentation](../README.md)

Le module agent permet à un modèle d'IA d'utiliser negaflow. La fenêtre de conversation, les comptes et les modèles se trouvent dans un projet séparé, [`negaflow-mcp`](https://github.com/habinsong/negaflow-mcp). L'application ouvre un canal de contrôle local et exécute les demandes.

## Détection et approbation

Le module est placé dans `Plugins/agent`, à côté des modules de scanner, avec les mêmes champs de manifeste et `kind` réglé sur `"agent"`. Les contrôles de fichiers, l'approbation et les empreintes SHA-256 suivent les [règles des modules de scanner](SCANNER_PLUGINS.md). Les approbations sont conservées à part dans `agent-plugin-trust.json`.

- Sans module valide, le bouton rond **N** n'apparaît pas.
- Tant que le module n'est pas approuvé, le canal de contrôle reste fermé.
- Une mise à jour change les empreintes : l'application redemande l'approbation.

Le module tourne dans son propre processus. Changer d'onglet ou fermer negaflow ne l'arrête pas.

## Canal de contrôle

| | macOS | Windows |
|---|---|---|
| Canal | Socket Unix `~/Library/Application Support/negaflow/Agent/control.sock` | Canal nommé `negaflow-agent-<nom d'utilisateur>` |
| Accès | Mode `0600`, et le processus distant doit appartenir au même utilisateur | Le même utilisateur uniquement |

Chaque demande et chaque réponse tient sur une ligne de JSON.

```json
{"id": 1, "op": "tool", "name": "develop_set", "args": {"each": [{"photo": "3f2a9c01", "seen": "…", "set": {"exposure": 0.3}}]}, "conversation": "…"}
{"id": 1, "ok": true, "body": {"photos": [{"id": "3f2a9c01", "n": 1, "settings": {"exposure": 0.3}, …}]}, "images": ["<base64 jpeg>"]}
{"id": 1, "ok": false, "error": "…"}
```

| `op` | Rôle |
|---|---|
| `hello` | Version du protocole, version de l'application, langue et apparence. Une fenêtre de conversation active `window` pour recevoir les demandes de confirmation |
| `tool` | Exécute un des 15 outils |
| `turn.begin`, `turn.end` | Délimite une demande de l'utilisateur et fixe son autorisation |
| `turn.revertible`, `turn.revert` | Annule les modifications d'une demande |
| `approval.answer` | La réponse de l'utilisateur à une demande de confirmation |
| `decide.answer` | Les valeurs choisies par le modèle de la fenêtre de discussion pour les photos d’un événement `decide` |

Lorsque la langue ou l’apparence change, l’app envoie `{"event": "application"}` à la fenêtre de discussion ouverte.

Pendant que `job` ou `develop_set` attend, l’app envoie à la fenêtre de discussion et à l’appelant `{"event": "progress", "tool": "scan", "done": 3, "total": 12, "fraction": 0.45}`. Un événement sans `tool` signifie que l’attente est terminée.

`develop_set` prend une entrée par photo dans `each` ; `same` applique les mêmes valeurs à toutes les `photos`. `photo_view` et les outils qui modifient l’aspect répondent une fois le rendu terminé, avec des planches numérotées et, pour chaque photo, la luminosité, la couleur et les réglages différents des valeurs par défaut. Au-delà de 64 photos ou après 60 secondes, `rendering` signale ce qui est encore en cours de rendu.

Dans `develop_set`, `asks` associe des `photos` à la phrase qui les concerne (`ask`) ; une photo citée plusieurs fois suit la dernière phrase. L’app répartit toutes ces photos en huit groupes environ, ou par groupes de huit au plus au-delà de 64 photos, et envoie à la fenêtre de discussion un `{"event": "decide", "decision": "…", "ask": "…", "body": {…}, "images": […]}` par groupe. La fenêtre répond par `each`, `error` ou `stopped`. L’app applique le tout en une seule étape d’annulation, indique dans `missed` les photos sans valeurs et ne change rien si la réponse a été arrêtée. Sans fenêtre de discussion, `asks` renvoie une erreur.

## Autorisations

| Niveau | Outils | Confirmation |
|---|---|---|
| Lecture | Parcourir, afficher, mesurer | Jamais |
| Modification | Développement, transformation, export, tirage, numérisation | Seulement si chaque modification est confirmée |
| Risque | Supprimer une collection, une pellicule ou un préréglage | Sauf en autorisation automatique |
| Destruction | Déplacer, renommer ou mettre à la corbeille un original, retirer des photos ou des dossiers de la photothèque | Toujours |

Une conversation en lecture seule n'a accès qu'aux outils de lecture. Si une autre app MCP appelle sans fenêtre de conversation, negaflow pose lui-même la question.

Les outils passent par le même code que l'écran : les modifications entrent dans l'historique d'annulation et les fichiers d'origine restent inchangés. Ce que l'application ou le scanner connecté ne prend pas en charge est renvoyé comme erreur.

Les réglages envoyés avec un export ne valent que pour cet export ; les réglages d’export de l’app restent inchangés.
