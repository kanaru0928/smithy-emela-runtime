# smithy-emela-runtime

[smithy-emela](https://github.com/kanaru0928/smithy-emela) が生成する Emela クライアント向けのコアランタイムです。
Emela 0.29.2 向けの Pome で、共通エラー型と以下のモジュールを提供します。

| モジュール | 提供する機能 |
| --- | --- |
| [SmithyEmelaRuntime.Http](src/http.emel) | パスラベルとクエリの符号化、接続先との結合、ヘッダーの検証と分割・連結 |
| [SmithyEmelaRuntime.Scalar](src/scalar.emel) | 日時と浮動小数点数の変換 |
| [SmithyEmelaRuntime.Protocol.RestJson1](src/protocol/rest_json1.emel) | JSON 本文の読み書きとエラー名の抽出 |
| [SmithyEmelaRuntime.Protocol.AwsJson](src/protocol/aws_json.emel) | AWS JSON 1.0・1.1 のヘッダー生成 |
| [SmithyEmelaRuntime.Protocol.RestXml](src/protocol/rest_xml.emel) | 名前空間を指定した子要素の選択、エラー要素とコードの抽出 |
| [SmithyEmelaRuntime.Protocol.Query](src/protocol/query.emel) | AWS Query・EC2 Query のフォーム符号化、正常応答とエラーの要素選択 |
| [SmithyEmelaRuntime.Protocol.RpcV2Cbor](src/protocol/rpc_v2_cbor.emel) | RPC v2 CBOR のパスとヘッダーの生成、応答のプロトコル検査、日時変換とエラー ID の抽出 |
| [SmithyEmelaRuntime.Auth](src/auth.emel) | 固定値、環境変数、独自関数から認証情報を取得する Provider |

プロトコル固有のモジュールは `import SmithyEmelaRuntime.Protocol.RestJson1` のように取り込みます。
`Internal` 配下のモジュールは実装用で、互換性の保証対象外です。
共通エラー型は `import SmithyEmelaRuntime.{ClientError, ClientErrorKind}` で取り込めます。

リポジトリのルートで `emela pome install` を実行して依存を取得します。
続けて `emela check` と `emela test` を実行すると、型検査とテストができます。

## 設計資料

- [コアと生成コードの責務、共通エラー](docs/design.md)
- [Pome の依存関係と生成器・HTTP・AWS の接続契約](docs/integration.md)
- [7 プロトコルの変換 API と XML・CBOR のデータ構造](docs/protocols.md)
- [設計の完了条件と公式テストの対応表](docs/verification.md)
- [設定生成と認証、AWS の対応条件](docs/runtime.md)
- [restJson1 の公開 API と受け入れテスト](docs/rest-json.md)
- [検索、更新、ダウンロード、削除を含む Smithy モデル](docs/examples/catalog/catalog.smithy)

## 生成コードとランタイムの役割

生成されたサービスモジュールは、Smithy モデルで定義した操作を Emela の `effect` として公開します。
コアは値ごとの変換関数を公開し、汎用 HTTP ライブラリには依存しません。
生成された `handler` が変換結果からリクエストを組み立て、応答から必要な値を取り出してコアに渡します。

例えば [restJson1 の GetUser](https://github.com/kanaru0928/smithy-emela/blob/main/docs/http.md) では、次のように処理を分担します。

- 生成コードは、入力の `id` をパス `/users/{id}` に埋め込むことを決めます。
  コアは通常のパスラベルの値 `a/b c` を `a%2Fb%20c` に符号化します。
- 汎用 HTTP ライブラリはリクエストを送信し、ステータス、ヘッダー、本文を返します。
  本文は送受信ともにバイト列として扱います。
- 404 も HTTP 応答として受け取ります。
  例えば `X-Amzn-Errortype` ヘッダーからコアが `UserNotFound` を読み取ると、生成コードが同名のモデルエラーに変換します。

## AWS の対応範囲

AWS では [生成器で明示選択した非ストリーム操作](docs/runtime.md#aws-の対象操作) を対象とします。
例えば S3 の ListObjectsV2 は対象に含め、GetObject や PutObject などストリームを使う操作は対象外とします。
操作の選択には上流の生成器の拡張が必要です。

## エラーの扱い

各 SDK は `UserNotFound` などのモデルエラーを個別の型として公開します。
それ以外の失敗にはコアの [共通エラー型](docs/design.md#共通エラー型) `ClientError` を使います。
例えば、404 でエラー名が分からない場合は `UnknownServiceError`、名前が `UserNotFound` と分かっていて本文を復号できない場合は `Decode` です。
利用者は複数の SDK に対して同じ `escape` で `ClientError` を捕捉し、`kind` から原因を判別できます。

## 認証と依存関係

認証が必要な場合は、サービス固有の設定を生成するときに `Provider[T]` を 1 回呼びます。
取得に失敗すると `ConfigError` を返します。
設定には取得済みの値を保存し、操作時の暗黙の更新は行いません。
AWS ランタイムは有効期限の通知と認証情報の再取得を支援し、アプリが設定を作り直して切り替えます。
`T` は取得する認証情報の型で、AWS 固有の型は AWS ランタイムが定義します。
認証が不要なサービスでは Provider を省略できます。

AWS の認証情報の自動探索、エンドポイント解決、リクエスト署名は、コアに依存する別の Pome `aws-emela-runtime` が担当します。
コアから AWS ランタイムへの依存はなく、自作 API で restJson1 を使うだけなら AWS ランタイムは不要です。

生成コードが直接 import する Pome は、利用側のプロジェクトの直接依存に指定します。
契約のみの生成でも共通エラー型を使うため、コアへの直接依存が必要です。
Scala と Smithy Build プラグインの JAR はコード生成時に使い、生成した SDK の実行時には不要です。

生成器を含む全体構成は [smithy-emela の設計](https://github.com/kanaru0928/smithy-emela/blob/main/docs/design.md) を参照してください。
