# Mac App Store用プロジェクト

このプロジェクトは AIMeter の Mac App Store 版の構成です。コンパイルを停止していたビルドガード（`StoreBuildGuard.swift`）は、実署名・Sandbox での実証が完了したため解除済みです（PR #26）。Store ターゲットは Release 構成でビルドできることを確認済みです。配布と審査提出は、手順書04の承認ゲートに従って別途進めます。GitHub 配布用のビルド手順とは独立しています。

本体と Widget は既存の Swift ソースとローカル Swift Package の共通モジュールを参照します。識別子は確定し、Apple Developer へ登録済みです。

`Configuration/Store.xcconfig` の値は意図的にすべて空です。署名して実行・配布するには、Git 管理外の `Configuration/Store.local.xcconfig` を作り、次の7項目をすべて設定します。

| キー | 値・条件 |
| --- | --- |
| `AIMETER_STORE_APP_BUNDLE_ID` | `com.taigashinohara.aimeter` |
| `AIMETER_STORE_WIDGET_BUNDLE_ID` | `com.taigashinohara.aimeter.widget` |
| `AIMETER_STORE_DEVELOPMENT_TEAM` | 自分の10桁の Team ID |
| `AIMETER_STORE_APP_GROUP` | `group.com.taigashinohara.aimeter`（`group.` または Team ID で始まる） |
| `AIMETER_STORE_KEYCHAIN_SERVICE` | `com.taigashinohara.aimeter`（直接配布版の `com.local.AIMeter` は不可） |
| `AIMETER_STORE_WIDGET_KIND` | Store 版専用の識別子。例 `com.taigashinohara.aimeter.widget`（`com.local.AIMeter.widget` は不可） |
| `AIMETER_STORE_URL_SCHEME` | `aimeter-store`（英字で始まり、`aimeter` は不可） |

Team ID 以外の5つの識別子の条件に反する値や空欄があると、起動時の配布設定の検証が失敗します。Team ID は署名に必要です。

ローカル検証はリポジトリのルートで `make verify` を実行します。署名なしの Release ビルド（合成の識別子を使い、`Store.local.xcconfig` に依存しません）と、Xcode プロジェクトのソース参照の照合を含みます。参照の照合だけなら `python3 scripts/check_store_project.py` です。

権限ファイルには sandbox、ユーザー選択の読取、ブックマーク、通信、App Group を記載しています。従来版との Keychain、Widget、共有ファイル、更新処理の分離は成立しており、実署名（TeamIdentifier 付き）・Sandbox・App Group 共有領域への Widget スナップショット保存は 2026-11-17 に実証済みです。読み取り元フォルダの選択は、同一性記録と対で保存する security-scoped bookmark で行い、アクセス時は二段照合でフォルダのすり替えを検知します。収集の接続は Codex / Claude / Copilot / Gemini の縦切りまで完了しています（設計は docs/STORE_CONNECTION_DESIGN.md）。

本体と Widget のビルド条件には `AIMETER_APP_STORE` を指定しています。ローカル Swift Package の `AIMeterCore` へは Xcode のビルド設定が伝播しないため、`Package.swift` がマニフェスト評価時の環境変数 `AIMETER_APP_STORE=1` を検出した場合に限り、同じ define を `AIMeterCore` へ追加します（直接配布ビルドでは未設定のため挙動は変わりません）。この経路は実際の Xcode ビルドで意図どおり働くことを確認済みです。本体と Widget はそれぞれ起動時に Store の配布設定を必須として検証します。

2026-12-08 に署名付き Release Archive の成功を確認しました。未検証・残件は次のとおりです：配布用署名での書き出しと App Store Connect への提出（手順書04、提出確定は本人の承認ゲート）、実環境での Widget 表示、実際のフォルダ選択パネルと再起動後の復元、OpenAI Keychain のダミー保存確認、Tests/StoreSandboxQA ハーネスによる範囲外アクセスの検証、Intel Mac と macOS 14。登録・審査提出・公開は承認ゲートなしに進めません。
