# 開発に参加する

この公開リポジトリをcloneし、その作業ディレクトリを独立したプロジェクトとして開いてください。Codexを使う場合も、公開用cloneのルートをプロジェクトとして開き、対象remoteとbranchを確認してから変更します。別の非公開リポジトリの作業ディレクトリ、Git履歴、設定、資格情報は持ち込みません。

## 開発環境と確認

macOS 27 SDKを含むXcode、Git、Python 3.9以降を使用します。実行対象はmacOS 14以降ですが、最低対応OSとIntelでの動作は各環境で別に確認してください。外部Swiftパッケージは使っていません。

ビルド前に実行中のビルド、メモリ、出力先の空き容量を確認します。並行ビルドを増やさず、変更の影響に応じて次を実行してください。

```sh
make verify
```

`make verify` は差分の空白確認、App Store 用プロジェクトのソース参照照合、Python テスト、`swift test -j 2`、Store 構成（`AIMETER_APP_STORE`）の署名なし Release ビルドを順に実行します。`swift test` だけでは `#if AIMETER_APP_STORE` の側はコンパイルされません。コミット済みでcleanなcheckoutですべて通ると、そのコミットの成功記録を `.build/verification/` に残します。作業中にテストだけを回すときは `make test` を使います。

`Sources/AIMeter` や `Sources/AIMeterWidgetExtension` にファイルを追加・削除した場合は、`AppStore/AIMeterStore.xcodeproj` の参照も更新してください。

テスト入力は一時ディレクトリの合成データと専用UserDefaultsを使います。個人ログ、会話本文、利用量JSON、既存APIキーをfixtureにしないでください。実Antigravityの接続テストは通常実行ではスキップし、明示的に実接続を確認する場合だけ有効にします。

アプリバンドルの確認には `./scripts/build_app.sh` を使います。毎回新しい `.build/local-packages` 配下へ生成し、設置・起動・Widget登録は行いません。`./run.sh` は設置・起動を伴うため、合成テストの代わりにはなりません。UIの変更では、長文、明暗、公式値・目安・未取得、数値表示OFF/ON、アクセシビリティも確認してください。

GitHub Actionsは使用していません。テスト結果はPRへ記載し、未実施項目と未確認の実環境条件を明記します。

## 変更とPull Request

1. 公開側の `main` を確認し、既存差分を保持して作業用ブランチを作ります。
2. 変更の目的に必要なファイルだけを編集します。生成物、個人パス、資格情報、内部の作業記録は追加しません。
3. 関連するテスト・ビルドと差分確認を行い、対象の変更だけをコミットします。作者名とメールは公開されるため、必要に応じてGitHub noreplyを使用してください。
4. PRには問題、変更後の動作、検証結果、未確認事項を記載します。公開済みのライセンス・著作権表示を維持してください。

不具合報告にはmacOS・アプリ版または公開コミット、再現手順、期待した動作、実際の動作を含めます。合成データで再現し、個人ログやAPIキーを添付しないでください。脆弱性は [SECURITY.md](SECURITY.md) の非公開窓口を使います。

## 配布物

アプリの配布先は [GitHub Releases](https://github.com/TaigaShinohara/AIMeter-public/releases) です。配布状況と動作確認の範囲は各Releaseを参照してください。ローカル用ZIPと公式の署名・公証済み配布ZIPは区別します。ソース変更のマージはRelease公開を意味しません。

公式配布には [リリース手順](docs/RELEASING.md) に沿ったUniversal build、署名・公証、実環境確認、公開判断が必要です。更新先と署名の信頼先を変えるforkでは、更新コード・テスト・ドキュメントを一緒に変更してください。作者の署名用秘密鍵や認証情報を開発参加の条件にはしません。
