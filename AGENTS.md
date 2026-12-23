# swift-cloudflare-workers の開発規則

「このリポジトリの規則」より前は、[swift-cloudflare/.github の AGENTS.md](https://github.com/swift-cloudflare/.github/blob/main/AGENTS.md) の写し（2026-12-24）。共通の規則を変えるときは、正本を先に直す。

## リポジトリ

- `swift-cloudflare-workers`: Cloudflare Workers を Swift で書くためのライブラリ。
- `swift-webcrypto`: Swift の Wasm からホストの Web Crypto を呼ぶライブラリ。
- `.github`: 共通の規則、テンプレート、組織のプロフィール。

どれも公開のライブラリで、本番のサービスは持たない。

## 進め方

1. 始める前に `git fetch origin` し、最新の `main`、関連する issue と PR を確かめる。同じものがすでに実装されていないかを見る。
2. issue の受け入れ条件と依存関係を読む。issue がなければ作る。
3. Cloudflare、Swift、依存ライブラリの仕様は、現在の公式文書で確かめる。確かめられなかったことは書き残す。
4. 実装する。別の文脈を持つエージェントか人にレビューを頼む。自分で読み返すだけでは代わりにならない。
5. 暗号、認証、秘密情報、入力の検証（SQL の組み立てなど）に関わる変更は、セキュリティのレビューも別に受ける。
6. 指摘はコードと照らして確かめてから直す。採用しないときは理由を書く。ビルドとテストを実際に走らせる。AI のレビューだけで合格にしない。
7. PR に、変更点、実行したコマンドと結果、レビューの結果、残っていることを書く。実行していない検証を成功と書かない。

## 何をどこに書くか

- **コード**: どう動くか。構造と名前で表す。
- **テスト**: 何を保証するか。
- **コミットと PR**: なぜ必要か。
- **コードのコメント**: なぜ別の方法を採らないか、守るべき制約は何か。

README とコードのコメントは英語で書く。issue、PR、コミットメッセージ、テストの補足コメントは日本語で書く。

## 外部の不具合と回避策

外部のライブラリやツール（Swift コンパイラー、JavaScriptKit など）の不具合を見つけたら、まず自分たちのリポジトリに issue を作る。上流への報告はその後にする。

回避策を入れるときは、マージの前に issue へ `workaround` ラベルを付け、何を避けるか、どう避けるか、いつ外せるかを書く。コードのコメントに issue の番号を残す。PR では issue を参照するだけにし、自動で閉じる書き方をしない。恒久的な設計や普通の設定は、回避策として扱わない。

## セキュリティ

- 秘密情報（Cloudflare の API トークンなど）を、コード、設定、ログ、issue、PR、テストデータに残さない。
- 脆弱性は公開の issue に書かず、[SECURITY.md](https://github.com/swift-cloudflare/.github/blob/main/SECURITY.md) に従う。
- 課金の対象になるリソースの作成、本番へのデプロイ、権限やトークンの範囲の拡大は、先に所有者の承認を得る。

## GitHub Actions

- 外部の Action とコンテナーは、完全なハッシュで固定し、`# v1.2.3` のようにバージョンを添える。
- `permissions` は最小にする。`actions/checkout` には `persist-credentials: false` を付ける。
- `pull_request_target` で PR のコードを実行しない。`${{ github.event.* }}` などの外部の値は、`run:` に直接埋め込まず `env:` で渡す。
- actionlint と zizmor を CI で走らせる。

## GitHub での作業

- `main` に直接 push しない。`feature/`、`fix/`、`chore/`、`docs/` で始まるブランチから PR を出す。
- squash でマージする。PR の題と本文が `main` のコミットになるので、変更に合わせて直す。
- issue には受け入れ条件と依存関係を書き、依存関係は GitHub の機能でも設定する。
- issue は組織の GitHub Project で管理する。優先度と領域は Project のフィールドに入れる。
- ラベルは `bug`、`enhancement`、`documentation`、`workaround`、`release`、`status:blocked`、`needs:owner` を使う。`needs:owner` は所有者の判断を待つもので、自動で進めない。
- リリースは、CI が通った `main` のコミットにタグを付ける。破壊的変更は PR とリリースノートに書く。

## Codex のレビュー

組織に Codex の連携が入っているときは、PR のレビューが届いたことを確かめ、指摘ごとに直したコミットか採用しない理由を返信する。直した後は `@codex review` とコメントし、どのコミットが見られたかを確かめる。

連携がない、上限に達した、失敗したときは、そのことを PR に書く。指摘なしとは書かない。別の文脈でのレビューと、実際のビルドとテストの結果で判断する。

## 各リポジトリに置くもの

issue と PR のテンプレート、`CONTRIBUTING.md`、`SECURITY.md` は、公開の `swift-cloudflare/.github` から引き継がれる。次のものは引き継がれないので、各リポジトリに置く。

- `AGENTS.md`（共通の規則の写し、固有の規則、検証コマンド）
- `.github/CODEOWNERS`
- `.github/workflows/`、`.github/dependabot.yml`（`cooldown` を付ける）、`zizmor.yml`
- `LICENSE`

共通の規則を変えたら、各リポジトリに写しを直す PR を出す。

## このリポジトリの規則

- 中核の `CloudflareWorkers` は、通常の Wasm と Embedded Swift の両方でビルドできるように保つ。Foundation、キーパス、`Codable`、プロトコルへのキャストを使わない。
- D1 に渡す値は必ずバインドする。生の SQL を受け取る入口は、名前で分かるようにする。
- Wasm の `Int` は 32 ビット。時刻や件数など、超えうる値は `Int64` で扱う。
- ランタイムから受け取る値は、想定外でも Worker を止めずにエラーを投げる。
- バインディングの動作は、単体テストに加えて `Examples/Basic` の結合テストで、ローカルの wrangler に対して確かめる。

## 検証

`llvm-ar` が見つからないときは `~/.swiftly/bin` を `PATH` に入れる。

```bash
swift package --traits StructuredQueries --disable-sandbox --swift-sdk swift-6.4.4-RELEASE_wasm js test --environment node
```

```bash
cd Examples/Basic && npm ci && npm run build && npm test
```

```bash
cd Examples/Basic && SWIFT_SDK=swift-6.4.4-RELEASE_wasm-embedded npm run build && npm test
```
