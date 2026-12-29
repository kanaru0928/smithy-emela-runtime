# 自作 API と AWS に共通する実行時の契約

[コアの設計](design.md) で定めた値単位の変換関数と共通エラー型を使い、生成したサービスを実行する。
対象サービスを 1 つ生成できても、他のサービスやプロトコルが動くことの証明にはならない。
合否はプロトコル、認証方式、操作が要求する機能ごとに記録する。

## 他言語の実装から採る考え方

| 実装 | 確認できる設計 | Emela での扱い |
| --- | --- | --- |
| Rust の [オーケストレーター](https://github.com/smithy-lang/smithy-rs/blob/753ea1a3e3cd61f75d3df2faa9c5fc10a35d95d9/rust-runtime/aws-smithy-runtime/src/client/orchestrator.rs) と [SdkError](https://github.com/smithy-lang/smithy-rs/blob/753ea1a3e3cd61f75d3df2faa9c5fc10a35d95d9/rust-runtime/aws-smithy-runtime-api/src/client/result.rs#L320-L337) | リクエスト構築、送信、応答処理を区別し、失敗段階を型で表す | 生成された handler が段階を管理し、モデルエラーと共通の ClientError を公開する |
| Go の [Stack](https://github.com/aws/smithy-go/blob/75fdc14479ad6586c0bb94e851477ad962faa7e5/middleware/stack.go#L9-L28) と [プロトコル実装](https://github.com/aws/smithy-go/tree/75fdc14479ad6586c0bb94e851477ad962faa7e5/transport/http/protocol) | 送信前の処理順とプロトコル別の変換を分ける | 順序は生成コードが固定し、再利用する変換はプロトコル別モジュールに置く |
| TypeScript の [middleware stack](https://github.com/smithy-lang/smithy-typescript/blob/6cb9562a69b9faf7c609dd5bdab55c56f15d13a4/packages/core/src/submodules/client/middleware-stack/MiddlewareStack.ts) と [Provider のキャッシュ](https://github.com/smithy-lang/smithy-typescript/blob/6cb9562a69b9faf7c609dd5bdab55c56f15d13a4/packages/core/src/submodules/config/property-provider/memoize.ts) | 呼び出し処理と有効期限に基づく値の更新を分離する | 設定の生成時に認証情報を取得し、操作はその設定の値を使う |

Emela ではサービスと通信実装を effect と handler で差し替えられる。
上記の処理順を表現するために、利用者が任意のミドルウェアを登録する仕組みを追加する必要はない。

## 設定生成と認証

以下は [認証モジュール](../src/auth.emel) の公開シグネチャで、利用側のモジュール名は `SmithyEmelaRuntime.Auth`。
`ConfigError` は設定生成時にだけ返す。
操作名を持たず、認証情報や取得元の例外文も保持しない。

```emela
pub error ConfigError
pub type Provider[T](load: fn() -> T fails ConfigError uses { ProcessHost, Async })
pub fn fixed[T](value: T) -> Provider[T]
pub fn environment(name: String) -> Provider[String]
pub fn resolve[T](provider: Provider[T]) -> T fails ConfigError uses { ProcessHost, Async }
```

1. アプリは固定値、環境変数名、または独自の取得関数から Provider を作る。
   この時点では取得関数を呼ばない。
   `environment` は取得時に `Std.Env` を使い、未設定または空文字なら失敗する。
2. 生成側の認証付き設定生成関数が `resolve` を 1 回呼び、認証方式に必要な値を検証して解決済みの `T` を設定に保持する。
   AWS の場合、`T` は AWS ランタイムが定義し、一時認証情報にはセッショントークンと取得できた有効期限を含める。
   取得もしくは検証に失敗した場合は `ConfigError` を返し、未認証の設定に切り替えない。
3. 認証不要の設定では Provider を受け取らず、取得用の effect も要求しない。
   操作の実行時にはどの設定でも Provider を再実行しない。
   API の送信先やラベルの不正は操作ごとの `Input` とする。

### 設定の寿命

[Rust の認証キャッシュ](https://github.com/smithy-lang/smithy-rs/blob/753ea1a3e3cd61f75d3df2faa9c5fc10a35d95d9/rust-runtime/aws-smithy-runtime/src/client/identity/cache/lazy.rs) や [AWS SDK for Go の CredentialsCache](https://github.com/aws/aws-sdk-go-v2/blob/f2a16bcdd62fa0e69a1c2a386c68e54150b63c9d/aws/credential_cache.go) は期限に応じて認証情報を再取得できる。
この設計では設定を作り直すまで同じ認証情報を使う。
環境変数を変更しても既存の設定には反映しない。
有効期限が既知なら送信前に現在時刻と比較し、期限以降は `Auth` を返す。
失効がサーバー応答で初めて判明した場合は、通常のサービスエラーとして復号する。

### 長時間稼働時の設定の切り替え

AWS ランタイムは取得できた有効期限をアプリに伝え、明示的な再生成要求に応じて認証情報を再取得する。
サービス固有の設定型は生成側が定義するため、再取得した値から新しい設定を組み立てるのは生成側の設定生成関数である。
コアと AWS ランタイムはアプリが使用中の設定を書き換えない。

1. アプリは期限や運用上の更新時刻に合わせて設定生成関数を再度呼ぶ。
   期限を取得できない場合も、アプリから同じ手順で更新できる。
2. 生成が成功したらアプリが新しい設定を使う handler に切り替える。
   処理中の操作は開始時の設定を使い、署名直前の期限確認もその設定に対して行う。
3. 生成が失敗したら呼び出し元に `ConfigError` を返す。
   既存の設定は変更せず、有効期限を過ぎていればその設定での新たな送信を拒否する。
   更新を再度試みる時刻はアプリが決める。

### 検証条件

| 手順 | 期待値 |
| --- | --- |
| 固定値の Provider を作り、設定を 1 回生成して 2 操作を実行 | 取得関数は計 1 回。操作ごとに認証を適用し、送信は計 2 回 |
| 取得関数が失敗 | 設定生成が ConfigError で失敗し、対象のサービスへの送信は 0 回 |
| テスト時計を有効期限ちょうどに進める | 送信なし、取得の再実行なし、操作名付きの Auth |
| 新しい認証情報で設定を再生成 | 新しい設定だけが新しい値を使う。既存の設定や処理中の操作は変更しない |
| 更新に失敗した後、旧設定の期限前と期限ちょうどに操作 | 更新は ConfigError。期限前は旧設定で送信でき、期限ちょうどは Auth。どちらの操作でも Provider 呼び出しは 0 回 |
| 認証不要のサービスを実行 | 取得も署名も 0 回。AWS ランタイムなしでビルド可能 |

## 操作の実行順

1. 生成された handler が入力とバインディングを検証し、サービス固有の設定と操作パラメーターから接続先を決定する。
   AWS のエンドポイント解決と署名用のリージョン・サービス名の決定は AWS ランタイムに委譲する。
2. 生成側がプロトコルに対応するコアの変換関数を呼び、メソッド、URL、ヘッダー、本文を確定する。
   通信ライブラリが必要とする型への変換は生成側で行う。
3. 認証方式に従って Bearer トークンを適用するか、AWS ランタイムにその送信内容の署名を依頼する。
   認証情報が同じでも署名を設定に保存しない。
   署名対象のパス、クエリ、ヘッダー、本文が送信まで変化しないことをテストする。
4. HTTP handler に 1 回送信を依頼する。
   現行契約では自動再試行を行わない。
   通信に失敗して応答を取得できなければ `Transport` を返す。
5. 選択したプロトコルで応答を復号し、出力、モデルエラー、または [共通エラー](design.md#共通エラー型) を返す。
   ページングトークンは操作の出力として利用者に返し、次のページは別の操作呼び出しで取得する。

## AWS の対象操作

7 プロトコルを対象とし、AWS では利用者が生成器で明示選択した非ストリーム操作をサポートする。
非ストリームの blob はバイト列で扱える。
`@streaming` の blob とイベントストリームは対象外とし、本文全体を読み込む実装への自動変換は行わない。

[上流の生成設定](https://github.com/kanaru0928/smithy-emela/blob/56cef141e077e5a043e5a57d68eb6e14416ef4a5/docs/generation.md) は現在、サービス全体を検査する。
生成器に追加する [`operations` の入力契約](integration.md#操作の選択) を次のように適用する。
実行時に操作を絞り込む仕組みは不要である。

1. Smithy モデル自体の検証後、指定サービスからリソース経由を含めて到達できる操作を列挙する。
   利用者が指定した操作を完全な shape ID で照合し、空の選択、未定義の操作、別サービスにしか属さない操作は生成前に診断する。
   選択指定を省略した既存設定では全操作の検査を維持する。
2. 選択された操作の入出力、操作固有とサービス共通のエラー、そこから参照する型をたどる。
   共有型と再帰参照は shape ID で重複を除く。
   サービスのプロトコル、認証、エンドポイント規則は保持する。
3. この範囲だけに生成器の対応可否検査を適用する。
   ストリームや [上流で未対応のホスト書き換え](https://github.com/kanaru0928/smithy-emela/blob/56cef141e077e5a043e5a57d68eb6e14416ef4a5/docs/http.md) などが必要なら、操作 ID と原因を示し、ファイルを部分出力しない。
4. 選択された操作だけを effect と handler に公開する。
   選択外の操作だけが使う型や補助関数は出力しない。

| 生成対象の指定 | 期待結果 |
| --- | --- |
| S3 の `com.amazonaws.s3#ListObjectsV2` のみ | GetObject や PutObject のストリームに影響されず、一覧操作を生成する |
| S3 の ListObjectsV2 と GetObject | GetObject の StreamingBlob を診断し、出力 0 件 |
| Lambda の GetFunction のみ | InvokeWithResponseStream のイベント型を含めずに生成する |
| Lambda の InvokeWithResponseStream | イベントストリームを診断し、出力 0 件 |
| 自作 Catalog の Download | 通常の blob として生成し、非 UTF-8 のバイト列を保持する |

## AWS の対応を確認するモデル

[AWS SDK for Go v2 が使用するモデル](https://github.com/aws/aws-sdk-go-v2/tree/f2a16bcdd62fa0e69a1c2a386c68e54150b63c9d/codegen/sdk-codegen/aws-models) に固定した検証表。
行は対応機能を示す例で、実装順や対応サービスの限定を意味しない。
複数のプロトコルを宣言するモデルでは生成設定に対象のプロトコルを明記する。

| プロトコル | 実モデルと操作 | 正常系で特に確認する点 |
| --- | --- | --- |
| restJson1 | Lambda GetFunction | FunctionName のパスと Qualifier のクエリ、JSON 出力 |
| restXml | S3 ListObjectsV2 | バケット、固定クエリ `list-type=2`、`continuation-token`、XML の一覧とエラー |
| awsJson1_0 | DynamoDB GetItem | 操作ターゲット、属性値の入れ子とバイナリ |
| awsJson1_1 | Secrets Manager GetSecretValue | 操作ターゲットと 1.1 用 Content-Type、機密値の非表示 |
| awsQuery | STS GetCallerIdentity | Action と Version を含むフォーム、XML の結果要素 |
| ec2Query | EC2 DescribeInstances | EC2 固有のリスト・フィルター名と XML 応答 |
| rpcv2Cbor | CloudWatch ListMetrics | RPC のパス、CBOR のバイト列とページングトークン |

各行で対象操作を明示選択し、生成されたサービスと型モジュールをコンパイルする。
未対応の通信規則に遭遇したら該当の操作と原因を記録し、その操作を未対応とする。
固定の時計、テスト用の認証情報、記録用の HTTP handler を使い、正常応答、モデルエラー、未知エラー、不正な本文を独立に試験する。
プロトコル別の期待値には [Smithy のプロトコルテスト](https://github.com/smithy-lang/smithy/tree/1.75.1/smithy-protocol-tests)、[AWS のプロトコルテスト](https://github.com/smithy-lang/smithy/tree/1.75.1/smithy-aws-protocol-tests/model)、AWS のモデルを用い、実際の AWS アカウントに接続しない。

### プロトコルごとに変わる生成処理

[Go の各プロトコル実装](https://github.com/aws/smithy-go/tree/75fdc14479ad6586c0bb94e851477ad962faa7e5/transport/http/protocol) を比較対象とする。
生成時にプロトコルを選び、実行時にモデルを走査しない。
次の表は通常のバッファ済み本文を対象とする。

| 形式 | 生成器が決定する値 | コアで共有する変換と試験 |
| --- | --- | --- |
| REST JSON / XML | HTTP メソッド、パス、転送先、ペイロード型 | パスとクエリの変換を共有する。XML では名前空間、属性、平坦化したリスト、空要素、エラー包絡を検証する |
| AWS JSON 1.0 / 1.1 | 元のサービス名と操作名、バージョン、Query 互換 trait | 通常の POST で `X-Amz-Target` を `サービス名.操作名` とし、Content-Type は `application/x-amz-json-1.0` または `application/x-amz-json-1.1`。入力なしの本文は `{}` |
| AWS Query / EC2 Query | Action、サービスの Version、メンバー名、リストや map の位置 | フォームのエスケープは共有する。リストの番号付け、パラメーター名、XML の結果・エラーの包絡は両プロトコルの固定データで別々に検証する |
| RPC v2 CBOR | サービス名、操作名、入出力 shape | `/service/{service}/operation/{operation}`、`Smithy-Protocol: rpc-v2-cbor`、CBOR 本文では `application/cbor`。バイナリと整数の精度を往復変換に頼らず検査する |

同一の CloudWatch モデルを異なる宣言済みプロトコルで生成し、操作の型と effect が変わらず、送信内容と復号経路が切り替わることを検査する。
生成器が使う通信名はモデルから取得し、Emela 側の識別子変更に連動させない。
