# データモデル

## iOS（ローカル）

### JournalEntry

| フィールド | 型 | 説明 |
|-----------|-----|------|
| id | UUID | |
| date | Date | |
| text | String | 日記本文 |
| tags | [String] | タグ一覧 |
| deletedAt | Date? | ソフトデリート用 |

### TaskItem

| フィールド | 型 | 説明 |
|-----------|-----|------|
| id | UUID | |
| title | String | |
| description | String? | |
| isCompleted | Bool | |
| createdAt | Date | |
| completedAt | Date? | |
| intent | String? | やる前の意図 |
| achievementVision | String? | 達成イメージ |
| notes | String? | メモ |
| fact | String? | やったこと（ふりかえり） |
| insight | String? | 気づいたこと（ふりかえり） |
| nextAction | String? | 次にやりたいこと（ふりかえり） |
| sortOrder | Int | 並び順 |
| deletedAt | Date? | ソフトデリート用 |

### CoachSession

| フィールド | 型 | 説明 |
|-----------|-----|------|
| id | UUID | |
| messages | [CoachMessage] | |
| summary | String? | セッション要約 |
| emotionLabel | String? | 検出された感情 |
| isActive | Bool | |
| createdAt | Date | |

### CoachMessage

| フィールド | 型 | 説明 |
|-----------|-----|------|
| id | UUID | |
| role | MessageRole | user / coach |
| content | String | |
| metadata | MessageMetadata? | 感情、Treow要素、提案アクション |
| createdAt | Date | |

### AuthUser

| フィールド | 型 | 説明 |
|-----------|-----|------|
| userId | String | |
| appleUserId | String | |
| email | String? | |
| fullName | String? | |
| createdAt | Date | |

## サーバーの保存先

Firestoreの主な保存先は次のとおりです。コレクションの定義は `api/app/services/firestore_client.py` で確認できます。

| パス | 内容 |
| --- | --- |
| `users/{userId}` | 利用者情報 |
| `journals/{journalId}` | 日記とメモ |
| `sessions/{sessionId}` | 相談のセッション |
| `sessions/{sessionId}/messages/{messageId}` | 質問と回答 |
| `tasks/{taskId}` | タスク |

日記の同期では、APIが認証情報から利用者を特定します。サーバーは記録の所有者を確認してから変更を反映します。

## 端末の保存先

| データ | 保存先 |
| --- | --- |
| 日記とメモ | `journals.json` |
| 「書く」での相談履歴（1.0.14の新画面） | `workspace-conversations.json` |
| タスク | `tasks.json` |
| タスクのアーカイブ | 日付別のJSONファイル |
| 認証トークン | Keychain |
| タグの一覧 | UserDefaults（`availableTags`） |
