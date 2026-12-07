# プライバシー申告への回答（App Store Connect / PrivacyInfo.xcprivacy）

`04_declarations/data-map.yaml` と一致させること。

## 1. App Store Connect「App Privacy（プライバシーの栄養ラベル）」
- **質問：** 「あなたまたはサードパーティのパートナーはこのアプリからデータを収集していますか？」
- **回答：** **いいえ、このアプリからデータを収集しません**
- **根拠：**
  - すべての集計処理はユーザーのMac内で完結し、開発者サーバーや第三者解析サーバーへの送信を行わない。
  - 任意のOpenAI連携は、ユーザー自身が保有するAdmin Keyを用いて `api.openai.com`（公式API）へ直接照会するものであり、開発者によるデータ収集に該当しない。
  - 第三者の解析SDK・広告SDK・クラッシュ収集SDKは一切組み込まれていない。

## 2. `PrivacyInfo.xcprivacy`（`AppStore/Resources/` に作成済み・本体と Widget へ同梱）
- `NSPrivacyTracking`: `false`
- `NSPrivacyTrackingDomains`: `[]`
- `NSPrivacyCollectedDataTypes`: `[]`
- `NSPrivacyAccessedAPITypes`（Required Reason APIs）:
  - **File timestamp (`NSPrivacyAccessedAPICategoryFileTimestamp`)**
    - 使用箇所：`stat` / `fstat` / `fstatat` / `lstat` / `fgetattrlist` / `contentModificationDateKey`（`LocalUsageCollector.swift`、`Store*` の収集・照合処理、`BoundedInput.swift` ほか）
    - 理由コード：`3B52.1`（利用者がアクセスを許可したファイル・フォルダ）、`C617.1`（アプリコンテナ・App Group コンテナ内）
  - **UserDefaults (`NSPrivacyAccessedAPICategoryUserDefaults`)**：理由コード `CA92.1`（アプリ自身の設定の読み書き）
  - **System boot time (`NSPrivacyAccessedAPICategorySystemBootTime`)**：理由コード `35F9.1`（アプリ内の経過時間・タイムアウト計測）

補足（2026-12-07 確認）：Apple の [Describing use of required reason API](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api) が理由の記述を求める対象は iOS / iPadOS / tvOS / visionOS / watchOS で、macOS は挙げられていません。Mac App Store 版では必須ではありませんが、実装の使用実態に合わせて宣言しています。理由コードの定義は [NSPrivacyAccessedAPIType](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype) を参照してください。
