# smithy-emela-runtime

[smithy-emela](https://github.com/kanaru0928/smithy-emela) が生成する Emela クライアント向けのコアランタイムです。
サービス間で共通のプロトコル処理と、認証情報を取得するための Provider の契約を提供する予定です。

現在は設計段階で、実装はありません。
Emela 0.29.2 を対象に、独立した Pome として配布する予定です。

## 生成コードとランタイムの役割

生成されたサービスモジュールは、Smithy モデルで定義した操作を Emela の `effect` として公開します。
HTTP 通信を行う `handler` は、操作ごとの入出力やエラーの定義に従ってコアの共通処理を呼び出します。

例えば [restJson1 の GetUser](https://github.com/kanaru0928/smithy-emela/blob/main/docs/http.md) では、次のように処理を分担します。

- 生成コードは、入力の `id` をパス `/users/{id}` に埋め込むことを決めます。
  コアは通常のパスラベルの値 `a/b c` を `a%2Fb%20c` に符号化します。
- 汎用 HTTP ライブラリはリクエストを送信し、ステータス、ヘッダー、本文を返します。
  本文は送受信ともにバイト列として扱います。
- 404 も HTTP 応答として受け取ります。
  例えば `X-Amzn-Errortype` ヘッダーからコアが `UserNotFound` を読み取ると、生成コードが同名のモデルエラーに変換します。

## 認証と依存関係

認証が必要な場合は、生成されたサービス固有の設定型に Provider を渡します。
認証が不要なサービスでは Provider を省略できます。

AWS の認証情報の自動探索、エンドポイント解決、リクエスト署名は、コアに依存する別の Pome `aws-emela-runtime` が担当します。
コアから AWS ランタイムへの依存はなく、自作 API で restJson1 を使うだけなら AWS ランタイムは不要です。

生成コードが直接 import する Pome は、利用側のプロジェクトの直接依存に指定します。
Scala と Smithy Build プラグインの JAR はコード生成時に使い、生成した SDK の実行時には不要です。

詳しくは [smithy-emela の設計](https://github.com/kanaru0928/smithy-emela/blob/main/docs/design.md) を参照してください。
