# smithy-emela-runtime の設計

`smithy-emela-runtime` は Emela 0.29.2 向けの独立した Pome として、サービス間で共有できる通信形式の変換、共通エラー型、認証情報の取得契約を提供する。
[smithy-emela の設計](https://github.com/kanaru0928/smithy-emela/blob/56cef141e077e5a043e5a57d68eb6e14416ef4a5/docs/design.md) に合わせ、モデルを解釈するのは生成時だけとする。
AWS の対応単位は [生成器で明示選択した非ストリーム操作](runtime.md#aws-の対象操作) とする。
通常の blob は対象に含める。
上流の [EmelaPlugin](https://github.com/kanaru0928/smithy-emela/blob/56cef141e077e5a043e5a57d68eb6e14416ef4a5/src/main/scala/io/github/kanaru0928/smithy/emela/EmelaPlugin.scala) はまだファイルを出力しない。
コアには [共通エラー型](../src/lib.emel)、[Provider](../src/auth.emel)、[HTTP バインディング](../src/http.emel)、[日時と数値](../src/scalar.emel)、[restJson1 の本文変換とエラー識別](../src/protocol/rest_json1.emel) を実装した。
[AWS JSON](../src/protocol/aws_json.emel) のヘッダー生成、[Query](../src/protocol/query.emel) のフォーム符号化、[RPC v2 CBOR](../src/protocol/rpc_v2_cbor.emel) のパス生成とヘッダー処理も利用できる。
[RestXml](../src/protocol/rest_xml.emel) と Query は XML の木から結果やエラーを取り出す。
RpcV2Cbor はタグ付き日時と完全なエラー ID を扱う。
型ごとの本文変換と HTTP の送受信は生成側の責務である。
以下は生成器とコアが満たすべき契約である。

- [Pome 間の接続契約](integration.md) に依存方向、生成設定、HTTP と AWS の境界を定めた。
- [7 プロトコルの変換 API](protocols.md) に形式別の公開関数、XML と CBOR の木、エラー判定を定めた。
- [設計完了の判定と適合試験](verification.md) から実装時に使う公式の固定データを参照できる。
- [実行時の契約](runtime.md) に設定生成、認証、操作の処理順、AWS の実モデルを使う適合条件をまとめた。
- [restJson1 の実装契約](rest-json.md) に公開関数、下位エラー、Catalog と GetUser の入出力を定めた。

## 依存関係

| 担当 | 入力と出力 |
| --- | --- |
| 生成器 | Smithy モデルから操作、バインディング、プロトコル、認証方式を決め、型とサービスの 2 モジュールを出力する |
| 生成されたサービス | 操作別の非公開関数で入力からリクエストを構築し、応答から出力型またはエラー型を復元する |
| コア | ラベルの値やヘッダー、本文などを通信規則に従って変換する。サービス固有の型を参照しない |
| 汎用 HTTP ライブラリ | メソッド、URL、ヘッダー、バイト列を送信し、ステータス、ヘッダー、バイト列を返す。4xx と 5xx も応答として返す |
| `aws-emela-runtime` | コアに依存し、AWS の認証情報の自動探索、エンドポイント解決、署名を行う |

利用側は生成コードが直接 import する Pome を直接依存に加える。
契約だけを生成する場合も共通エラー型のためにコアを直接依存に加える。
この場合は HTTP 用の設定や handler を生成せず、モックでも通信環境を要求しない。
コアから AWS ランタイムへの依存は持たせない。

## 生成コードから呼び出す API

コアは値ごとの変換関数を公開し、汎用 HTTP ライブラリに依存しない。
生成コードが変換結果を組み合わせて汎用 HTTP ライブラリのリクエストを構築する。
応答も生成コードが分解し、必要な値だけをコアに渡す。
コア独自のリクエスト型や応答型は設けない。

| 生成コードが渡す値 | コアが返す値 | 生成コードでの用途 |
| --- | --- | --- |
| ラベルの元の文字列と通常・貪欲の区別 | 符号化した文字列 | URI テンプレートに埋め込む |
| 接続先と展開済みのパス | 既存パスを保持して結合した URL | 符号化済みのラベルを再符号化せず、クエリを付ける |
| エラーヘッダーの値と本文の判別子候補 | 正規化したエラー名、または候補なし | 操作とサービスで定義されたエラーに照合する |

## GetUser の処理順

[上流の HTTP モデル](https://github.com/kanaru0928/smithy-emela/blob/56cef141e077e5a043e5a57d68eb6e14416ef4a5/docs/examples/users/http.smithy) に `aws.protocols#restJson1` を指定した場合を示す。

1. アプリケーションが `UserServiceClientConfig` に `https://example.test/api/` を設定し、`UserService` の `get_user` に ID を渡す。
2. 生成された handler は `id` を通常ラベルとしてコアに渡す。
   コアが `a/b c` を `a%2Fb%20c` に変換し、生成コードはこれを `/users/{id}` に埋め込む。
3. handler は接続先と展開済みのパスをコアの関数で結合し、`GET https://example.test/api/users/a%2Fb%20c` を空の本文で 1 回だけ送る。
   入力検証に失敗した場合は送信しない。
4. 200 と `{"user":{"id":"a/b c","name":"Kanaru"}}` を受け取ると、生成コードが必須の `user` を復号し、`email` を `None` として `resume(output)` する。
5. 404 でコアが `X-Amzn-Errortype` から `UserNotFound` を取り出した場合、生成コードは本文の `message` を復号して `fail UserNotFound(...)` とする。
   同じ 404 でも判別子がなければ、`ClientError` の `kind` を `UnknownServiceError(status: 404, code: None)` とする。

## restJson1 の変換規則

[HTTP クライアント仕様](https://github.com/kanaru0928/smithy-emela/blob/56cef141e077e5a043e5a57d68eb6e14416ef4a5/docs/http.md) に従う。
メンバーの転送先と変換形式は生成コードが選び、同じメンバーを複数の場所に送らない。

| 対象 | コアが保証する動作 |
| --- | --- |
| 接続先 | ホストを持つ絶対 HTTP(S) URL を受け付ける。ユーザー情報、クエリ、フラグメントを拒否し、既存パスを保って結合境界だけをスラッシュ 1 個にする |
| ラベル | UTF-8 の非予約文字以外を `%HH` にする。貪欲ラベルだけは `/` を残す。空値と、パス階層を変える `.`、`..` セグメントを拒否する |
| クエリ | 固定部分を保ち、動的な名前と値を個別に符号化する。リストは入力順に同じキーを繰り返す。map は固定キーと個別指定を除きキー昇順にする |
| ヘッダー | 名前は大小文字を区別せず、送信値の CR/LF を拒否する。リストの引用と分割では引用内や HTTP 日付内のカンマを区切りと誤認しない |
| 本文 | 直接の blob は生バイト列、文字列は UTF-8、JSON 内の blob は Base64 とする。既定の `application/json` は JSON 本文がある場合だけ補う |
| 日時 | 明示形式を優先する。既定は JSON で epoch-seconds、パスとクエリで date-time、ヘッダーで http-date。ミリ秒未満を黙って丸めない |
| 数値 | 整数は対象のビット幅を検査し、long は Float を経由させない。JSON の非有限値には文字列 `NaN`、`Infinity`、`-Infinity` を使う |

生成コードは `@jsonName` または元のメンバー名を使い、キーの欠落と JSON の null を区別する。
構造体の未知キーは無視し、未知の列挙値と union の未知タグ・値は保持する。
union のキー数が 1 以外なら復号失敗とする。
`@httpResponseCode` には実際のステータスを渡す。

## 共通エラー型

コアは全 SDK で次の型を共有する。
呼び出し側は `escape` でモデルエラーと `ClientError` を区別し、後者の原因を `kind` で判定できる。

```emela
pub enum ClientErrorKind {
  Input
  Auth
  Transport
  Decode(status: Int)
  UnknownServiceError(status: Int, code: Option[String])
}

pub error ClientError(operation: String, kind: ClientErrorKind)
```

モデルエラーは引き続き各 SDK の型モジュールに生成する。
サービスモジュールはコアの `ClientError` を import し、各操作の `fails` にはモデルエラーを shape ID 順に並べ、最後に `ClientError` を加える。
例えば GetUser の契約は次のようになる。

```emela
pub effect UserService {
  suspend fn get_user(input: GetUserInput) -> GetUserOutput
    fails UserNotFound | ClientError
}
```

[上流の参照版](https://github.com/kanaru0928/smithy-emela/blob/56cef141e077e5a043e5a57d68eb6e14416ef4a5/docs/examples/users/src/user_service_types.emel) は SDK ごとに `ClientError(message: String)` を定義している。
移行時は生成側でこの定義を削除し、利用側でも import 元、コンストラクター、`escape` のパターンを更新する。
利用側では `import SmithyEmelaRuntime.{ClientError, ClientErrorKind}` を使い、必要な列挙子も名前で import する。

### 生成された handler が失敗を分類する基準

コアの変換関数は操作名やモデルエラーの一覧を必要としない。
生成された handler が処理段階に応じて失敗を分類し、`operation` に Smithy の操作名（例 `GetUser`）を設定する。
以下の表では `kind` の引数名を省略する。

| 処理段階 | 判定 | 結果 |
| --- | --- | --- |
| 送信前 | 接続先、ラベル、入力の符号化が不正 | `Input` |
| 送信前 | 既知の期限切れ、認証情報の適用失敗、署名失敗 | `Auth` |
| 送信時 | 通信に失敗し HTTP 応答を取得できない | `Transport` |
| 応答の識別 | プロトコル上のエラー応答でモデルエラーを一意に特定できない | `UnknownServiceError(status, code)` |
| 応答の復号 | 成功出力または特定済みのモデルエラーに復号できない | `Decode(status)` |

`Input` と `Auth` では送信しない。
サーバーからの 401 や 403 は非 2xx の応答として扱う。
応答全体を取得する前のタイムアウトは `Transport` とし、自動再試行は行わない。

`status` には実際のステータスを使う。
`code` は正規化したエラー識別子を取得できれば `Some`、取得できなければ `None` とする。
`ClientError` に URL、入力値、認証情報、応答本文、下位ライブラリの例外文を転記しない。

## restJson1 の応答判定

### プロトコルの規則とコアの責務

[restJson1 の仕様](https://smithy.io/2.0/aws/protocols/aws-restjson1-protocol.html#operation-error-serialization) はクライアントに 3 種類の識別子の受け入れを要求し、旧形式の正規化を推奨している。
候補が競合した場合の優先順位はプロジェクトの方針であり、[smithy-go の実装](https://github.com/aws/smithy-go/blob/75fdc14479ad6586c0bb94e851477ad962faa7e5/transport/http/protocol/internal/json/error.go#L46-L66) に合わせる。

1. コアはヘッダー `X-Amzn-Errortype`、JSON の `__type`、`code` の順で最初の非空文字列を選ぶ。
2. 最初の `:` 以降を取り除き、次に最初の `#` までを取り除く。
   `example.users#UserNotFound:details` は `UserNotFound` になる。

### 生成 SDK の判定手順

2xx では出力型を復号し、成功したら `resume(output)` する。
Unit 出力で本文が空なら JSON を解析せず `resume(())` する。

非 2xx では、まずコアが抽出した名前を操作固有とサービス共通のモデルエラーに照合する。
生成時に shape ID で重複を除き、元の shape 名が一意に一致した型だけを復号する。
ステータスから型を推測しない。

このとき、識別子を探す処理と、特定した型の復号を分ける。
例えば本文が HTML でも、ヘッダーでエラーを識別できればその型の復号に進む。
識別子が得られなければ、本文の解析に失敗しても元のステータスを持つ `UnknownServiceError` を返す。

| 応答のテストケース | 期待結果 |
| --- | --- |
| 200、正常な GetUser の本文 | `GetUserOutput` |
| 200、必須の user が欠落、または壊れた JSON | `Decode(200)` |
| 204、Unit 出力で空本文 | `()` |
| 404、UserNotFound を識別し message を復号できた | モデルエラー `UserNotFound` |
| 404、ヘッダーは UserNotFound だが本文が不正 | `Decode(404)` |
| 404、判別子なし | `UnknownServiceError(404, None)` |
| 400、未知の `example#NewError:details` | `UnknownServiceError(400, Some("NewError"))` |
| 503、判別子のない HTML 本文 | `UnknownServiceError(503, None)` |

## 認証

コアは取得する認証情報の型 `T` をパラメーターとする `Provider[T]` の契約を公開する。
認証付きサービスでは [設定生成時](runtime.md#設定生成と認証) に一度だけ Provider を呼ぶ。
取得に失敗したら `ConfigError` を返し、成功したら解決済みの値を `ClientConfig` に保持する。
AWS ランタイムが期限の通知と再取得を支援し、アプリが [設定の再生成と切り替え](runtime.md#長時間稼働時の設定の切り替え) を行う。
操作時に暗黙の再取得は行わない。
AWS 固有の認証情報型は `aws-emela-runtime` で定義する。
取得方法には固定値、環境変数、利用者定義の実装を用意する。
認証不要のサービスでは Provider を要求せず、認証情報の探索も行わない。

Provider は認証情報を返すところまでを担当する。
生成された SDK が認証方式に従ってリクエストに適用し、AWS の場合は AWS ランタイムに署名を委譲する。
環境変数、共有プロファイル、ECS、EC2 を使う AWS の自動探索も AWS ランタイムに閉じる。

## 実装の検証と完了条件

[上流の受け入れ条件](https://github.com/kanaru0928/smithy-emela/blob/56cef141e077e5a043e5a57d68eb6e14416ef4a5/docs/verification.md) に合わせる。
送信と受信にそれぞれ独立した固定データを用意し、同じ実装による往復だけで合否を決めない。

| 検証単位 | 入力と期待結果 |
| --- | --- |
| コアの単体テスト | 通常ラベル `a/b c` → `a%2Fb%20c`、貪欲ラベル → `a/b%20c`。貪欲ラベル `a/../b` は拒否 |
| クエリとヘッダー | 個別指定と map の同名キーを二重送信しない。リストの順序、引用符内のカンマ、日付、CR/LF の拒否を確認 |
| 本文の変換 | `1.25` 秒 → 1250 ms、`"AQI="` → `01 02`、`"Infinity"` → 正の無限大。直接の blob `00 FF 80` は同じ 3 バイトを保つ |
| 共通エラー型 | 契約のみの 2 つの SDK を HTTP 依存なしで組み込み、同じ `escape` で両方の `ClientError` を処理する |
| 失敗の分類 | 上記の各ケースで操作名、原因、ステータス、識別子を検査する。入力不正と認証失敗では送信 0 回、通信失敗では 1 回を確認する |
| エラー名の抽出 | ヘッダーと本文が競合すればヘッダーを優先し、空文字なら次の候補を使う。本文では `__type` を `code` より優先する。名前空間と詳細を除去する |
| 生成 SDK とテスト用 HTTP handler | GetUser の URL、空本文、送信回数、成功値、404、壊れた JSON、必須値欠落、503、通信失敗を検証。別の操作で 204 と同じ 400 を使う複数エラーを検証 |
| コアの依存関係 | 汎用 HTTP ライブラリと AWS ランタイムを依存に含めず、値の変換と独自の認証情報型を使う `Provider[T]` を検証する |
| 認証と依存関係 | 自作 API は AWS ランタイムなしでコンパイルする。AWS はテスト用 Provider から署名処理までを実際の認証情報なしで検証する |

コアの実装後は `emela check` と `emela test` を実行する。
結合試験では上流が出力した 2 モジュールを利用側の Pome に組み込み、実際に生成した handler を通す。
現行の手書きの `Std.Http` 版だけでは結合試験の合格としない。

[生成対象](https://github.com/kanaru0928/smithy-emela/blob/56cef141e077e5a043e5a57d68eb6e14416ef4a5/docs/generation.md) は restJson1、restXml、awsJson1_0、awsJson1_1、awsQuery、ec2Query、rpcv2Cbor の 7 種類。
各プロトコルで送信内容、正常応答、モデルエラーを検証する。
REST のメソッドと URI の規則は RPC に適用せず、CBOR は UTF-8 に変換せずに送受信する。
