# パック状態（2026-12-08 更新）

**総合状態：素材は揃った。提出には配布用署名での書き出し・アップロードと、実機の Widget 確認、本人のアカウント操作が残る。**

## 揃ったもの
- `00_manifest.yaml`（基本情報・連絡先・公開 URL）
- `01_copy/`（Mac App Store の上限内の文案。キーワードは 100 バイト以内）
- `02_images/icon/`、`02_images/screenshots/apple/macos/`（3 枚、2560×1600、透過なし、合成データ）
- `03_legal/`、`04_declarations/`、`06_review/`
- `05_build/build-pointer.md`（署名付き Archive の確認結果）

## 不足（提出前に必須）
- 配布用証明書での書き出しとアップロード
- チーム署名ビルドでの Widget 表示の確認

## 未確認
- App Store Connect のアプリレコード・カテゴリ・輸出コンプライアンスの画面照合
- メニューバーと Widget の画像（今回の 3 枚には含まない）

## 提出に使ってはいけない素材
- `docs/images/first-launch.png`（寸法と透過が要件に不適合）
- GitHub 直接配布版の `README.md` / `DISTRIBUTION_GUIDE.md` にある「App Sandbox 制限なし」「自動アップデート」前提の説明文
