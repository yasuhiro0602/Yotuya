# 上智生のミカタ — ネイティブ版（Capacitor）準備フォルダ

> 2026-12-01（第41弾）: チーム決定でアプリ名を「上智生のミカタ」に戻した（capacitor.config.ts appName、Android app_name / title_activity_main、iOS CFBundleDisplayName、manifest、index.html 内表示名）。appId は仮置き com.yotuya.mikata のまま。アイコン画像（四谷の/ミカタ文字入り）は未差し替え — 要ユーザー判断。

2026-11-28 の決定：**Web版は試作用のみでリリースしない。リリースはストアアプリ（App Store / Google Play）**。
このフォルダは、そのストア版の「無料でできる準備」だけを済ませた土台。
アカウント登録・支払い・署名・Mac が要るビルドはまだ一切やっていない。

## 現在の状態（2026-11-28 時点）

- Capacitor **8.6.3**（@capacitor/core / ios / android / cli）+ TypeScript をインストール済み
- `npx cap add android` 成功（Gradle 同期まで完了）
- `npx cap add ios` 成功（Capacitor 8 は Swift Package Manager 方式なので、この Linux 環境でもプロジェクト生成が通った。**ただし実際の iOS ビルドは Mac + Xcode が必須**で、ここでは未実施）
- `npx cap sync` 成功（両プラットフォームへ www をコピー済み）
- appId / appName は両プラットフォームの生成物に反映済み（Android `applicationId "com.yotuya.mikata"`、iOS `PRODUCT_BUNDLE_IDENTIFIER = com.yotuya.mikata`、表示名「上智生のミカタ」）
- **2026-11-28 追加適用**：背景位置情報プラグイン `@capacitor-community/background-geolocation` **1.3.2** をインストールし、iOS / Android の位置情報権限設定を適用済み（詳細は後述「2026-11-28 に適用したもの」）。CI ビルドのドラフトを `ci/` に作成済み

## フォルダ構成

```
native/
├─ package.json / package-lock.json   Capacitor 8.6.3
├─ capacitor.config.ts                appId / appName / webDir の設定
├─ sync-www.sh                        マスター → www/ へのコピースクリプト
├─ ci/                                CIビルドのドラフト（ios-build.yml / android-build.yml）
├─ www/                               Web資産の置き場（生成物・手で編集しない）
├─ android/                           Android プロジェクト（cap add 生成）
└─ ios/                               iOS プロジェクト（cap add 生成）
```

## www/ の中身と更新方法

マスター（`../index.html` ほか）が更新されたら、ここで2コマンド：

```sh
./sync-www.sh     # ../ から資産を www/ にコピーし直す
npx cap sync      # www/ を android/ ios/ の各プロジェクトへ反映
```

`sync-www.sh` がコピーする資産（試作デプロイ `../deploy/deploy_prototype.py` と同じ集合）：

- `../index.html`（現行マスター、MD5 `f45c11b9…`）
- `../splash.jpg`（起動スプラッシュ画像。index.html が相対パス `splash.jpg` で参照）
- `../friend-versions/courses-light.js`
- `../courses-rich-1.js` ～ `courses-rich-4.js`
- `../icons/icon-{192,512,180}.png`

### あえて入れていないもの

- **`sw.js`（Service Worker）**：Capacitor 内では Service Worker は使わない（ネイティブシェルがローカルから直接配信する）。入れると古いキャッシュが残る事故の元になるので除外。
- **`manifest.webmanifest`**：PWA 用マニフェストはネイティブシェルでは無視されるため除外（害はないが意味もない）。
- 注意：現行 `index.html` は `sw.js` の登録と manifest の読み込みを試みる。ネイティブ内では 404 / 登録失敗になるだけで動作には影響しない見込みだが、実機確認時にコンソールで気になるようなら、マスター側で「Capacitor 環境では登録しない」分岐を足す（このフォルダの作業ではマスターに触っていない）。

## 起動スプラッシュ（第12弾・2026-11-28）

- Web/試作では、`index.html` の先頭オーバーレイが `splash.jpg`（1号館イラスト、848×964、エンジ地）を全画面表示し、初回描画の完了後にフェードアウトする（最小表示1.2s・タップで即解除・4sで強制解除）。
- この `splash.jpg` は、将来のネイティブ起動画面（launch screen）の原画でもある。`@capacitor/assets` による起動画面画像の生成は、アプリアイコンの決定と合わせて後日行う（今回は未生成）。

## プレースホルダの決定事項

- **appId = `com.yotuya.mikata` は 2026-12-04 に確定**（チームが Apple Developer ポータルで App ID `com.yotuya.mikata` を実際に作成済み）。**一度提出すると変更できない**（事実上、別アプリとして出し直しになる）。同日、全発生箇所の監査を実施：capacitor.config.ts / Android namespace・applicationId・MainActivity パッケージと配置パス / iOS PRODUCT_BUNDLE_IDENTIFIER（Debug・Release）/ 生成済み capacitor.config.json はすべて `com.yotuya.mikata` で一致。Capacitor 雛形のまま残っていた Android テストスタブ2件（`com.getcapacitor.myapp`、計測テストの assert は `com.getcapacitor.app`）も `com.yotuya.mikata` 配下へ移動・修正した。
- appName = 「上智生のミカタ」（確定でよい想定）。

## バックグラウンド位置情報（閉じていても出席）の調査結果

「アプリを閉じている間にキャンパス到着を検知して出席を記録する」ためのプラグイン比較（2026-11-28 に npm / 各公式ドキュメントで確認）：

| プラグイン | バージョン | 料金 | 特徴 |
|---|---|---|---|
| **@capacitor-community/background-geolocation** | 1.3.2（MIT） | **無料** | バックグラウンドで位置更新を受け取るシンプルな watcher 型。Capacitor 8 対応（v1.2.27〜）。ネイティブジオフェンスは無し（半径判定は JS 側で haversine 計算＝Web版の既存ロジックを流用できる）。精度は下の2つより控えめとの評判 |
| @capgo/background-geolocation | 8.6.5（npm 上のライセンス表記は MPL-2.0 ※公式サイトは MIT と記載していて食い違いあり） | 無料 | 高精度＋**ネイティブジオフェンス（入退場検知）が iOS/Android 両対応**。Capacitor 8 専用（peer: @capacitor/core >=8）。単一ベンダー（Capgo）製 |
| @transistorsoft/capacitor-background-geolocation | 9.8.1（商用ライセンス） | **有料** | 最も高機能（モーション検知、アプリ終了・再起動後も継続、HTTP 同期内蔵）。ただし **v9 から iOS/Android 両方でリリースビルドにライセンスキーが必須**。価格：Starter **$399**（1アプリ・買い切り・更新1年）／ Venture $599 ／ Pro $749 ／ Studio $999。デバッグビルドは無料、30日トライアルキーあり |

### 推奨

**第一候補：@capacitor-community/background-geolocation（無料）**。
理由：構築期は ¥0 の原則に合う／我々の要件は「キャンパス半径内にいるか」の判定だけで、連続の高精度追跡やサーバー同期は要らない／Web版で実績のある haversine 判定（GEO_CAMPUS）をそのまま使える。
実機で「終了状態からの復帰が弱い」と分かったら、ネイティブジオフェンスを持つ **@capgo/background-geolocation（無料）への差し替え**を検討する。Transistorsoft は $399 が必要になるので、無料勢で不足が実証された場合のみ。

インストール（**2026-11-28 に実行済み：バージョン 1.3.2**）：

```sh
npm install @capacitor-community/background-geolocation
npx cap sync
```

### 正直な制約（盛らないためのメモ）

- iOS：ユーザーがアプリを**強制終了**した場合、連続位置情報型プラグインは基本的に再起動されない。OS のリージョン監視（ジオフェンス）は終了状態からでもアプリを起こせるが、それはネイティブジオフェンス対応プラグイン（Capgo / Transistorsoft）の領域。
- Android：フォアグラウンドサービス型はバックグラウンドでも動き続けるが、強制停止されると止まる。
- 両 OS とも、バックグラウンド位置情報には権限「常に許可（Always）」が要り、ストア審査では利用目的の説明を求められる（後述）。

### ネイティブ設定（2026-11-28 に適用済み）

以下の設定は **2026-11-28 に生成済みプロジェクトへ適用済み**。適用後に `npx cap sync` を再実行し、Info.plist / AndroidManifest の手動編集が消えずに残ることを確認した（Capacitor の sync はこの2ファイルを上書きしない）。実機での動作検証はまだ。

**iOS — `ios/App/App/Info.plist` に追加**

```xml
<key>NSLocationWhenInUseUsageDescription</key>
<string>授業の出席記録をサポートするため、キャンパス内にいるかの判定に位置情報を使います。</string>
<key>NSLocationAlwaysAndWhenInUseUsageDescription</key>
<string>アプリを閉じている間も、キャンパスに着いたタイミングで出席記録をサポートするために位置情報を使います。位置情報がサーバーに送られたり、保存されたりすることはありません。</string>
<key>UIBackgroundModes</key>
<array>
  <string>location</string>
</array>
```

**Android — `android/app/src/main/AndroidManifest.xml` に追加**

```xml
<uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" />
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" />
<uses-permission android:name="android.permission.ACCESS_BACKGROUND_LOCATION" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_LOCATION" />
<uses-permission android:name="android.permission.POST_NOTIFICATIONS" />
```

補足：
- プラグイン自体がマニフェストマージで FINE/COARSE やフォアグラウンドサービス宣言を持ち込む分もある。最終形は `npx cap sync` 後のマージ結果で確認すること。
- `FOREGROUND_SERVICE_LOCATION` は Android 14（targetSdk 34+）で必須。`POST_NOTIFICATIONS` は Android 13+ で常駐通知を出すために必要（プラグイン README 記載）。
- community プラグインの README には、Android でバックグラウンド更新が5分で止まるのを防ぐため `capacitor.config.ts` に `android: { useLegacyBridge: true }` を入れる案内がある。入れるかどうかは実機検証で決める（Capacitor 8 での要否は未検証）。
- Google Play ではバックグラウンド位置情報の**申告フォーム＋デモ動画**が審査で必須。App Store でも目的説明（後述の審査メモ）を用意する。

## ジオフェンス設計スケッチ（自動出席）

Web版（第7弾）の定数とルールをそのまま土台にする：

- キャンパス中心：**緯度 35.6847 / 経度 139.7323、半径 約350m**（Web版の `GEO_CAMPUS` と同一。四谷キャンパス＝紀尾井町7-1 の概算位置）
- 流れ：
  1. OS（ジオフェンス／バックグラウンド watcher）が「キャンパス圏内に入った」を検知してアプリを起こす
  2. 位置情報設定が ON かつ権限が「常に許可」のときだけ判定する（初期状態は OFF、Web版と同じ）
  3. 今日の時間割（IN_TT）から「今の時限の授業」を特定する
  4. キャンパス内 かつ 授業時間内 かつ 手動記録が無い かつ 休講でない（effChange 判定） かつ オンデマンド科目でない → `sessState[code][idx] = "a"` を既存の `__save()` 経路で記録する（Web版 `maybeAutoRecordAttendance` と同じ上書き禁止ルール）
- **座標そのものは保存も送信もしない**（端末内で距離判定にだけ使う）。位置情報オプションB（自分の位置だけ・共有なし）の決定どおり。

## 2026-11-28 に適用したもの

- **プラグイン**：`@capacitor-community/background-geolocation` **1.3.2** を `npm install` し、`npx cap sync` で iOS / Android 両方に認識された（sync ログで両プラットフォームのプラグイン一覧に表示）。
- **iOS 権限**（`ios/App/App/Info.plist`）：`NSLocationWhenInUseUsageDescription` / `NSLocationAlwaysAndWhenInUseUsageDescription`（上記の日本語文言）と `UIBackgroundModes = [location]` を追加。plist としてパースできることを検証済み。
- **Android 権限**（`android/app/src/main/AndroidManifest.xml`）：`ACCESS_COARSE_LOCATION` / `ACCESS_FINE_LOCATION` / `ACCESS_BACKGROUND_LOCATION` / `FOREGROUND_SERVICE` / `FOREGROUND_SERVICE_LOCATION` / `POST_NOTIFICATIONS` を追加（従来は INTERNET のみ）。XML としてパースできることを検証済み。
- **sync 耐性**：権限適用後に `npx cap sync` を再実行し、両ファイルの手動編集がそのまま残ることを確認した。
- **CI ドラフト**（`ci/`）：GitHub Actions 用に2本を作成（まだリポジトリには置いていない）。
  - `ci/ios-build.yml`：macOS ランナーで依存インストール → `sync-www.sh` + `cap sync ios` → 署名なし（`CODE_SIGNING_ALLOWED=NO`）でコンパイル確認。署名シークレットを入れる場所はコメントで明示。
  - `ci/android-build.yml`：ubuntu ランナーで JDK 17 + Android SDK（platform 36）を用意 → sync → デバッグ APK と**未署名**リリース AAB をビルドし artifact 化。署名シークレットを入れる場所はコメントで明示。

## 提出可能ビルドまでのチェックリスト（2026-11-28 時点）

### ユーザーが必要なもの

- [ ] **Apple Developer Program 登録**：年 **¥12,800**（提出の段で支払う）
- [ ] **Google Play デベロッパー登録**：**$25**（1回のみ）
- [x] **appId の最終決定**：`com.yotuya.mikata` で確定（2026-12-04、Apple App ID 作成済み）。**提出後は変更不可**
- [ ] **ストア用アイコンの決定**：候補4案（起業チャットで提示済み）から1つ選ぶ
- [ ] **署名まわりの用意**：Apple 証明書＋プロビジョニングプロファイル、Android アップロードキーの作成と、GitHub Secrets への登録（CI のコメント参照）
- [ ] **実機テスト**：ユーザーの iPhone で、キャンパスでの到着検知・権限ダイアログ・電池消費を確認
- [ ] **審査まわりの素材**：プライバシーポリシーの公開、バックグラウンド位置情報の正当化メモ、Google Play の申告フォーム＋デモ動画

### コード側で残っているもの

- [ ] **ジオフェンス JS ブリッジを `index.html` に実装**（マスター側の別ジョブ。パレット第10弾が着地してから着手）：プラグインの watcher → `GEO_CAMPUS` 半径判定 → 既存の `sessState` / `__save()` 経路で出席記録
- [ ] **ネイティブ版の Google ログイン方式**：WebView 内 OAuth ブロック回避（ネイティブ認証プラグイン or カスタムタブ方式）の決定と実装。あわせて **Sign in with Apple** の併設（App Store 審査必須）
- [ ] **アイコン／スプラッシュの一式生成**：アイコン決定後に `@capacitor/assets` 等で生成
- [ ] **CI の実配置と初回実行**：`ci/*.yml` を Yotuya リポジトリの `.github/workflows/` に置き、コンパイルが通ることを確認（iOS は共有スキーム "App" の有無もこのとき確認）
- [ ] **`useLegacyBridge` の要否**を実機で検証（community プラグイン README の案内。Capacitor 8 での要否は未検証）
- [ ] 必要なら `index.html` の `sw.js` 登録を Capacitor 環境ではスキップする分岐（マスター側。実機コンソールで問題になった場合のみ）

## 残りのステップ（ユーザー作業 or お金が要るもの）

1. **appId の確定**（提出後は変更不可。ここが決まらないと署名・申請が進まない）
2. **Apple Developer Program**：年 **¥12,800**。提出の段になったら登録（今は払わない）
3. **Google Play デベロッパー登録**：**$25**（1回のみ）
4. **iOS ビルド環境**：ユーザーは Windows + iPhone のみで Mac が無いため、**GitHub Actions の macOS ランナー**でクラウドビルドする想定（無料枠で足りる見込み。要・実測）。Android は Windows でもビルド可能
5. **実機テスト**：自動出席は実機でしか検証できない（キャンパスでの到着検知、権限ダイアログ、電池消費）
6. **ストア審査対策**
   - バックグラウンド位置情報の正当化メモ（「出席記録サポートのため。座標は保存・送信しない」）＋ プライバシーポリシーページ
   - Google ログインを出すなら **Sign in with Apple の併設が App Store 審査で必須**（開発計画フェーズ4の既定事項）
   - Firebase 認証まわり：ネイティブ WebView 内の Google ログインは Google 側の制限（埋め込み WebView での OAuth ブロック）に当たる可能性がある。ビルド段階で、ネイティブ認証プラグイン or カスタムタブ方式への切り替えを検討する（この準備段階では未対応の既知事項）
   - アプリアイコン／スプラッシュの生成（`@capacitor/assets` 等で icon-512 から。未実施）
7. Transistorsoft を採用する場合のみ：ライセンス **$399〜** の購入判断

## やっていないこと（この準備の範囲外）

- どちらのプラットフォームも実ビルド（Android は SDK、iOS は Mac が要る。CI ドラフトは作成済みだが未実行）
- 署名・証明書・ストア申請の一切
- マスター `../index.html` と `../deploy/` への変更（一切触っていない）

## 2026-11-28 Batch 15: 名称変更とアイコン生成

- アプリ名を「四谷のミカタ」に変更（capacitor.config.ts の appName、Android `app_name` / `title_activity_main`、iOS `CFBundleDisplayName`）。appId は仮置き `com.yotuya.mikata` のまま。
- アイコン原画は `assets/icon.png`（1024×1024、PIL で作成した「四谷のミカタ」版）、スプラッシュ原画は `assets/splash.jpg`。
- `@capacitor/assets` 4.0.0 を devDependency に追加し `generate` 実行済み（Android 87件・iOS 10件・PWA 7件）。この環境では npm の chown が EPERM になるため `--no-bin-links` でインストールし、`node node_modules/@capacitor/assets/bin/capacitor-assets generate` で直接実行した。
- 既知の化粧直し事項（ストア提出前のポリッシュで対応）: Android のレガシー版ランチャーアイコンはツール既定の icon-only モードで生成され、周囲に黒のパディングが入る。Adaptive Icon は背景/前景とも原画からの inset 生成。専用の前景・背景アートを用意すれば解消できる。
