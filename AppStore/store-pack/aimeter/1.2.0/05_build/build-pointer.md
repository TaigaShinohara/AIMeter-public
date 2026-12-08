# ビルド参照

- 対象プロジェクト：`AppStore/AIMeterStore.xcodeproj`
- 設定ファイル：`AppStore/Configuration/Store.xcconfig` + 未追跡の `AppStore/Configuration/Store.local.xcconfig`
- バージョン / ビルド番号：`1.2.0` / `1`
- 実行対象OS：macOS 14.0 以降
- ツールチェーン：Xcode 27.2
- 確認済み（2026-12-08、commit `01726a9` のソース）：署名付き Release Archive が成功。universal（x86_64 + arm64）、署名検証、entitlements、本体と Widget の `PrivacyInfo.xcprivacy`、quarantine 属性なし、dSYM あり
- Archive は一時領域に作ったもので保存していない。提出時はマージ後の `main` から作り直す
- 未実施：配布用証明書での書き出し、アップロード（完了後にチェックサムと受付情報を記録）
