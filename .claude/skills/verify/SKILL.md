---
name: verify
description: PFile の変更を Simulator か実機で動かして確かめる。動作や画面が変わる変更をコミットする前と、PR に変更前後のスクリーンショットを貼るときに使う。
---

# PFile の動作確認

## 1. どこで確かめるかを決める

- SMB の接続、共有フォルダの取得、NAS 上のファイルの閲覧と再生、VLCKit の再生経路の切り替えは、Simulator では `#if targetEnvironment(simulator)` のスタブになり動かない。これらに触れる変更は ios:ios-device-check skill で実機で確かめる
- Simulator の接続追加画面は、接続テストを常に成功として扱い、保存時の接続テストも飛ばす（`ConnectionAddViewModel.swift`）。接続の成否は Simulator で確かめない
- それ以外（ローカルフォルダの閲覧、画像、PDF、リスト、視聴履歴、削除候補、設定、画面の配置）は ios:ios-sim-check skill で Simulator を借りて確かめる

## 2. テストとビルド

- `PFile.xcodeproj` と `Packages/MobileVLCKitBinary/Artifacts/` は git に入っていない。新しい worktree では、ビルドの前に `xcodegen generate` と `sh scripts/prepare-mobilevlckit-binary.sh` を打つ
- `make test` は台を名前（iPad mini (A17 Pro)）で決めるので、その台がない Mac では動かず、ほかのセッションとも台がぶつかる。ios:ios-sim-check で借りた台の UDID を指定して xcodebuild を直接打つ
- 変更に近いテストを先に流す

```sh
xcodebuild -project PFile.xcodeproj -scheme PFile -destination 'platform=iOS Simulator,id=<UDID>' -configuration Debug -derivedDataPath <DerivedData> CODE_SIGNING_ALLOWED=NO test -only-testing:PFileTests/<テストクラス名>
```

- `project.yml` を変えたときも、ビルドの前に `xcodegen generate` を打つ

## 3. Simulator で起動する

ios:ios-sim-check の手順で台を借り、アプリを入れる。このリポジトリでの値は次のとおり。

- スキームは `PFile`、構成は `Debug`、バンドル ID は `jp.pky.pfile`
- ビルドには `CODE_SIGNING_ALLOWED=NO` を付ける。入れる `.app` は `<DerivedData>/Build/Products/Debug-iphonesimulator/PFile.app`

Debug の Simulator では、サイドバーに「Simulator Videos」が出て、Mac のフォルダをそのまま開く（`HomeView.swift`）。開くフォルダは環境変数 `PFILE_SIMULATOR_VIDEOS_ROOT` で決まり、指定がなければ `/Volumes/videos` になる。

- `/Volumes/videos` は開かない。削除候補からの削除は、開いたフォルダの実ファイルを消す（`LocalFileRepository.swift`）
- 確認用のフォルダ（以下 `<フィクスチャ>`）を一時フォルダの下に新しく作り、確認に要るファイルだけを入れる。実在の動画名は使わない
- 動画は ffmpeg で作る

```sh
ffmpeg -f lavfi -i testsrc=duration=10:size=1280x720:rate=30 -pix_fmt yuv420p <フィクスチャ>/sample-720p.mp4
```

- 起動の前に、Simulator の launchd に環境変数を設定する。設定は台を再起動するまで残る

```sh
xcrun simctl spawn <UDID> launchctl setenv PFILE_SIMULATOR_VIDEOS_ROOT <フィクスチャ>
xcrun simctl launch <UDID> jp.pky.pfile
```

- サイドバーの「Simulator Videos」の下に `<フィクスチャ>` のパスが出ていれば起動できている。タップするとフィクスチャのファイルが一覧に出る

## 4. 操作して確かめる

- 画面要素に accessibilityIdentifier がないので、mobile_list_elements_on_screen のラベルで要素を探してタップする
- 変更した画面まで操作し、変更した操作を1回通して、結果の画面のスクリーンショットを撮る
- 確認が済んだら `xcrun simctl spawn <UDID> launchctl unsetenv PFILE_SIMULATOR_VIDEOS_ROOT` で環境変数を外し、ios:ios-sim-check の手順で台を返し、`<フィクスチャ>` を消す

## 5. 報告する

- 打ったコマンド、操作の手順、見えた結果（スクリーンショットのパス）を書く。書けないときは成功と報告しない
- 実機でしか動かない部分を Simulator で済ませたときは、その部分を未確認と書く
