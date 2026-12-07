# 手順書：アプリ本体の Mac App Store 対応の仕上げ（AI Meter / Mac App Store）

## 目的と完了条件
- ビルドガード（`StoreBuildGuard.swift`）の解除と `PrivacyInfo.xcprivacy` の同梱は完了している。残る収集の接続と実機検証を終える。
- 完了条件：
  1. `make verify`（Store 構成の署名なしビルドとソース参照の照合を含む）が通ること。
  2. 実署名済み Sandbox 環境で、初回未許可起動・フォルダ選択・部分許可・キャンセル・再起動復元・Widget表示・OpenAI Keychain保守がクラッシュなく通ること。

## 前提
- `handoff/01-developer-ids-and-signing.md` が完了していること。
- 参照設計書：`docs/APP_STORE_DESIGN.md`、`docs/APP_STORE_SOURCE_AUDIT.md`、`AppStore/README.md`

## 手順
1. `make verify` を実行する。
2. 収集の接続範囲を確認する。実装上、読み取り先を扱うのは Codex / Claude / Copilot / Gemini（chats）で、設定画面から選べることを1件ずつ確かめる（2026-12-07 時点のコードでは、組み込みの「Google Gemini」の画面に読み取り先の選択がなく、未解決）。Grok Bot / Windsurf / Cursor は未接続。
3. 実署名済みビルドを起動し、ログがない空状態（審査環境の想定）と合成データでの動作、WidgetKit（小・中・大）の更新を確認する。
4. Archive 時に Xcode の Privacy Report を確認する。

## 詰まったら
- Sandbox 上でアクセス成立が確認できない入力経路がある場合は、無理に広範な権限を追加せず、`docs/APP_STORE_DESIGN.md` の方針どおり Store 版では非対応として切り離す。

## 完了したら
- テスト・実機検証で合格した範囲（および未検証範囲があればそれ）と、Release Archive が成功した事実を報告する。
