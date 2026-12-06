# OrbitDesk

macOS 14以降で動く、デスクトップ用のファイル・Dockビューアです。メインディスプレイの壁紙の上で、ファイルのプレビューやDockアイコンが動きます。ほかのアプリのウインドウはその手前に表示されます。

![Dockのアプリアイコンが壁紙の上で楕円の軌道を回る様子](Preview/OrbitDemo.webp)

「回転」モードで、Dockのアプリアイコンが壁紙の上を回る様子です。

## ダウンロード

[Releases](https://github.com/ahwenu/orbit-desk/releases/latest) から `OrbitDesk-<バージョン>.dmg` をダウンロードして開き、「OrbitDesk インストーラ」をダブルクリックしてください。すでにインストールされている場合は、削除する版とインストールする版、削除対象のパスが表示されます。「はい、削除して入れ替える」を選ぶと、現在のアプリを終了してゴミ箱に移し、新しい版を起動します。「いいえ、残す」を選ぶと更新を取り消します。複数のコピーがある場合は、すべての確認を終えてから入れ替えを始めます。

配布用DMGはDeveloper IDで署名し、Appleの公証チケットを添付しています。

1.10.3以降は起動時に、このMacとユーザーの「アプリケーション」フォルダ直下のOrbitDeskを確認します。同じ配布元の新しい版があれば、その版を起動します。バージョンが同じ場合はビルド番号で比較します。最新版を開いたときに旧版が動いていれば、通常の終了を待ってからメニューバーとデスクトップの表示を引き継ぎます。

1.10.4以降をインストールして一度起動すると、「旧版の起動を最新版に切り替える」が有効になります。メニューバーからOrbitDesk本体を終了した後も、起動ヘルパーがmacOSのアプリ起動通知を受け取ります。1.10.2以前のコピーを直接開いた場合は、旧版のプロセスが一度起動し、インストール済みの最新版に引き継いで通常終了します。旧版のファイルはそのまま残ります。「ログイン時に起動」はデスクトップ表示用の別設定です。ヘルパーはメニューバーからオフにできます。「許可が必要」と表示されたら、その項目からシステム設定の「ログイン項目」を開いて許可してください。

## 使い方

初回起動時は、Dockに並んだアプリのアイコンが壁紙の上を流れます。アイコンをクリックすると拡大し、ダブルクリックするとそのアプリが開きます。表示はメニューバーのOrbitDeskアイコンから変更でき、次回起動時にも引き継がれます。

「斜めタイル」モードでアイコンを選択した状態の[スクリーンショット](Preview/TilesFocus.webp)と、右斜め下への移動から画面中央での拡大までを収録した[動作デモ](Preview/TilesDemo.webp)も確認できます。

- 「動きのモード」から「斜めタイル」を選ぶと、Dockのアプリアイコンが角丸の正方形で画面の端まで並びます。アイコンは22度傾いた列に沿って、左上から右下へ流れます。アイコンの角や透過部分には壁紙が見えます。アプリの数が少ないときは同じアイコンを繰り返します。
- 斜めタイルの「タイルの流れ方」で「右下に流す」「左上に流す」を選べます。「行を半個ずつずらす」をオンにすると、どちらの方向でも隣の行とアイコン半個分ずれた配置になります。
- メニューの「流すDockアプリを選ぶ…」を開き、「選んだアプリ」で流したいアプリにチェックを付けて「適用」を押してください。名前で検索したり、「次へ」で別のページを開いたりできます。「すべて」に戻すと、新しくDockに加わったアプリも流れます。
- 「動きのモード」の「回転」では、アイコンが奥行きのある楕円に沿って巡ります。デスクトップのプレビューを見たいときは「回転対象」から「デスクトップのファイル」を選んでください。初めてこの表示を使うときは、デスクトップフォルダへのアクセスを求められる場合があります。
- プレビューをクリックすると、徐々に大きくなりながら画面の中央へ移動し、選択前の幅と高さの約4倍で止まります。名前は通常、画像の下に表示されます。小さい画面では画像と名前が収まる大きさに調整します。ダブルクリックすると、macOSに設定したアプリで開きます。フォルダはFinderで開きます。
- 別のファイルを選ぶと、前のプレビューは元のサイズに縮んで流れに戻ります。Escキーやメニューの「選択を解除」でも戻せます。
- 移動中または拡大中のプレビューを右クリック（またはControl＋クリック）すると、そのファイルの操作メニューが開きます。「開く」「クイックルック」「名前を変更」「複製」「圧縮」「タグ」「ゴミ箱に入れる」などを利用できます。
- Finder拡張やクイックアクションは「Finderのすべての項目を表示…」から利用できます。Finderのメニューを直接開くには、macOSのアクセシビリティ設定でOrbitDeskを許可してください。「Finderで選択」を押してから右クリックする方法もあります。
- 一度選んだ後は、矢印キーで別のファイルを選択できます。Returnで開き、Escで選択を解除できます。
- 表示しきれない項目は、回転モードでは軌道の奥で、タイルモードでは画面の外で順番に入れ替わります。ファイルを選択している間も、ほかの項目は動き続けます。
- インストール後はログイン時に自動起動します。メニューバーの軌道アイコンをクリックすると、バージョンとビルド番号を確認でき、「ログイン時に起動」も切り替えられます。
- 「ウィンドウによる自動停止」で「一部が隠れたら停止」と「全面が隠れたら停止」を個別に選べます。メニューバーとDockを除いた表示領域を、現在のスペースにある通常のウィンドウがどこまで覆っているかで判定します。複数枚で覆った場合も合算します。初期状態ではどちらの場合も動きます。
- 「ファイル名・アプリ名を表示」は初期状態でオンです。オフにすると回転中、タイル表示中、選択して拡大したときのすべてで名前が隠れます。この設定は次回起動時も引き継がれます。
- メニューバーの軌道アイコンで項目の総数を確認したり、動きを一時停止・再開したりできます。

表示中はFinderのデスクトップアイコンを隠します。切り替えが必要なときにはFinderへ通常の終了を要求し、バックグラウンドで再起動します。「OrbitDesk を終了」を選ぶと、起動前のFinder設定に戻ります。ファイルの位置・内容・非表示属性は変更しません。

デスクトップに追加したファイルや内容の更新は自動で反映されます。サムネイルにはQuick Lookを使用し、プレビューを取得できない形式はFinderのファイルアイコンで表示します。

## ビルド

Xcodeで `OrbitDesk.xcodeproj` を開き、OrbitDeskスキームの実行先に「My Mac」を選んで実行してください。ターミナルからRelease版をビルドすることもできます。

```sh
xcodebuild -project OrbitDesk.xcodeproj -scheme OrbitDesk -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath build build
```

実行ファイルは `build/Build/Products/Release/OrbitDesk.app` に出力されます。

### 配布用のdmg

`scripts/make-dmg.sh` を実行すると、Release版をビルドして、更新確認付きインストーラを含む `dist/OrbitDesk-<バージョン>.dmg` を作ります。背景画像は `scripts/dmg/background.py` が毎回描き直します。

Developer IDで署名・公証するときは、`scripts/release.env.example` を `scripts/release.env` にコピーして、自分の署名IDとnotarytoolのプロファイル名を書いてください。`scripts/release.env` と鍵・証明書のファイルは `.gitignore` で除外しているため、リポジトリには入りません。設定しなければ、署名なしのdmgを作ります。

<details>
<summary>設定画面とメニューで使う画像素材</summary>

内蔵のImageGenで生成した透過画像から、[未選択](Resources/PickerCheckOff.png)、[選択中](Resources/PickerCheckOn.png)、[通常ボタン](Resources/PickerButton.png)、[強調ボタン](Resources/PickerPrimary.png)を切り出しています。各Dock項目の名前とアイコンは、このMacから取得します。

生成時のプロンプト

> An actual transparent 2 by 2 UI asset sprite sheet, evenly divided into four cells with the controls isolated in each cell, generous transparent margins and no text anywhere. Objects drawn front-on, orthographic, minimal contemporary macOS desktop preferences controls. Top left: one simple empty rounded-square checkbox with an opaque porcelain white interior and thin medium slate-gray border, no checkmark. Top right: same size rounded-square checkbox filled deep system-blue, centered bold white tick. Bottom left: a wide horizontal rounded rectangle neutral silver-gray button backplate, nearly flat with subtle border, blank, ~4:1 width:height. Bottom right: same wide horizontal rounded rectangle button backplate filled rich deep system-blue for a white label to be overlaid. Clean tiny-scale silhouettes with crisp edges, subtle modeling, no cast shadows, no glow, no letters or numbers. Each object fits well inside its own quarter with no crossover. Isolated transparent background throughout, no outer frame. One coherent neutral functional interface asset set.

「斜めタイル」の[メニューアイコン](Resources/TileMotion.png)も内蔵のImageGenで生成しています。

> A single monochrome macOS menu template glyph on a truly transparent background. It means 'staggered tiles moving diagonally'. Only four solid black small squares with slightly rounded corners arranged in a staggered two-by-two formation, with the lower row shifted left by about half a tile. Flat front view, readable bold silhouette at 16 pixels, large transparent gutters between the four squares, no shadows, gradients, outlines, lettering, arrows, border, backdrop or additional elements. Center the combined mark with compact margins. Square image.

</details>

## ライセンス

[MIT License](LICENSE) です。改変や再配布は自由に行えます。

改変版を配布するときは、公式版と区別できるように、アプリ名とバンドルID（`project.yml` の `PRODUCT_BUNDLE_IDENTIFIER`）を変更し、ご自身の署名を使ってください。

© 2026 AHWENU'S COFFEE
