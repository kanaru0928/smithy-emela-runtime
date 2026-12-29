# 設計の完了判定と実装の受け入れ条件

## 設計を引き渡す条件

以下の各行で、入力と期待値、判断する担当、失敗時の挙動を追跡できることを設計完了の条件とする。
実装後に行う試験とは区別する。

| 確認対象 | 設計上の根拠 | 確認方法 |
| --- | --- | --- |
| 対応範囲 | [AWS の操作選択](runtime.md#aws-の対象操作)、[設定書式](integration.md#操作の選択) | 非ストリームを選択でき、同じサービスの対象外操作が選択時だけ診断される例がある |
| モジュールと依存 | [Pome 間の依存](integration.md#配布と依存方向) | URL、XML、CBOR、HTTP、AWS、コアを別 Pome として宣言できる |
| 値の変換 | [HTTP と JSON](rest-json.md)、[各プロトコル](protocols.md) | Emela 0.29.2 で公開宣言と実装済み API の整合性を確認する |
| 失敗と認証 | [共通エラー](design.md#共通エラー型)、[設定の寿命](runtime.md#設定の寿命) | 設定失敗、入力失敗、署名失敗、通信失敗、復号失敗、モデルエラー、未知エラーを判別できる |
| 運用 | [Catalog の例](rest-json.md#catalog-の運用シナリオ)、[AWS 実モデル](runtime.md#aws-の対応を確認するモデル) | ページング、更新、バイナリ、認証情報の切り替えを含む |
| 適合試験 | 以下の公式ケースと追加の境界値 | 全 7 プロトコルで送信、正常応答、モデルエラーを特定できる |

## 公式の固定データ

[Smithy 1.75.1 の AWS テスト](https://github.com/smithy-lang/smithy/tree/1.75.1/smithy-aws-protocol-tests/model) と [RPC v2 CBOR テスト](https://github.com/smithy-lang/smithy/tree/1.75.1/smithy-protocol-tests/model/rpcv2Cbor) を使う。
表は各ディレクトリ内の `ファイル名（.smithy を除く）/テスト ID` を示す。
同じ ID がある場合は、送信列では httpRequestTests、他の列では httpResponseTests を採用する。

| プロトコル | 送信 | 正常応答 | モデルエラー |
| --- | --- | --- | --- |
| restJson1 | http-headers/RestJsonInputAndOutputWithQuotedStringHeaders | errors/RestJsonGreetingWithErrorsNoPayload | errors/RestJsonInvalidGreetingError |
| restXml | document-lists/XmlLists | document-lists/XmlLists | errors/InvalidGreetingError |
| awsJson1_0 | empty-input-output/AwsJson10MustAlwaysSendEmptyJsonPayload | empty-input-output/AwsJson10HandlesEmptyOutputShape | errors/AwsJson10InvalidGreetingError |
| awsJson1_1 | empty-operation/json_1_1_client_sends_empty_payload_for_no_input_shape | empty-operation/handles_empty_output_shape | errors/AwsJson11InvalidGreetingError |
| awsQuery | input-lists/QueryLists | xml-errors/QueryGreetingWithErrors | xml-errors/QueryInvalidGreetingError |
| ec2Query | input-lists/Ec2Lists | xml-errors/Ec2GreetingWithErrors | xml-errors/Ec2InvalidGreetingError |
| rpcv2Cbor | empty-input-output/no_input | empty-input-output/no_output | errors/RpcV2CborInvalidGreetingError |

### 実装後の合格条件

1. 対象サービスと操作を指定して生成した 2 モジュールを利用側に組み込む。
   送信試験は params を入力とし、記録したメソッド、パス、クエリ、必須・禁止ヘッダー、本文をテスト定義と照合する。
   受信試験ではテストの code、headers、body を与え、params と同じ出力またはモデルエラーを得る。
   CBOR のテスト定義の本文は Base64 からバイト列へ戻して使う。
2. JSON はオブジェクトキー順を無視し数値の精度を維持する。
   XML は名前空間 URI とローカル名、属性、子要素の順序と値で比較する。
   CBOR は整数、浮動小数点、タグ、バイト列を区別し、確定長と不定長の等価な表現を許容する。
   署名後の送信値と直接の blob はバイト単位で比較する。
3. 表の 7 つのモデルエラーはいずれも InvalidGreeting に復元し、Message は `Hi` とする。
   同じ入力から識別子だけを未知の名前に変えた場合は UnknownServiceError、成功ケースを必須メンバーのある操作の不正な本文に差し替えた場合は Decode を検査する。
4. この表は最低限の回帰試験とする。
   対応範囲内の追加の公式クライアントケースも実行し、非対応 trait とサーバー専用ケースを区別して記録する。
   1 つのケースの成功でサービス全体を対応済みとしない。

### 追加の境界値

| 対象 | 入力 | 期待結果 |
| --- | --- | --- |
| REST | `@httpPayload` が string、blob、structure、union、document の各操作 | string は UTF-8、blob は生バイト列、残りはプロトコルの本文。ラベルとヘッダーを本文に含めない |
| RestXml | `<Error><Code>Gone</Code></Error>` | noErrorWrapping が true の場合だけ Gone |
| XmlEmela | 同じ URI に異なる prefix、同名の反復要素、属性値 `a&amp;b` | URI と local で照合、反復順保持、属性値は `a&b` |
| XmlEmela | 外部実体宣言、閉じタグ不一致、未宣言の prefix | SyntaxError。ファイルやネットワークにアクセスしない |
| AWS JSON | 同じ操作に対する 1.0 と 1.1 の空入力 | 本文はともに `{}`。Content-Type が切り替わり、ターゲットに namespace を含めない |
| Query | 空の ListArg と空の map | AWS のみ `ListArg=` が残り、どちらも map を省略する |
| Query | `QueryCustomizedError` の Code が Customized | 元の shape 名と異なっても awsQueryError の code で特定する |
| RPC v2 | Smithy-Protocol 欠落と偽のモデルエラー本文 | 400 は UnknownServiceError(400, None)、200 は Decode(200)。本文は解析しない |
| RPC v2 | 有効なプロトコルで 201、本文に code のみ | 成功扱いせず UnknownServiceError(201, None) |
| CborEmela | `C1 01`、`F9 3C 00`、`A1 61 78 42 00 FF` | タグ付き 1 秒、半精度 1.0、map の x が 2 バイト |
| XmlEmela と CborEmela | 設定したバイト数・深さの境界と 1 超過 | 境界は受理、超過は用途別エラー。宣言長による過大確保を行わない |
| HTTP | 取得前のタイムアウト、切断、完全な 503、壊れた 200 | 順に Transport、Transport、識別子がなければ UnknownServiceError、必須本文なら Decode。いずれも再送なし |

### 変更時の確認

Emela 0.29.2 でリポジトリのルートから `emela check` と `emela test` を行う。
[Catalog](examples/catalog/catalog.smithy) は Smithy 1.75.1 の ModelAssembler で単独検証する。
httpQuery と httpQueryParams の競合に関する NOTE は [クエリの優先順位](rest-json.md#クエリ) を試す意図的な入力である。
上流に操作選択と共通エラーの変更が入るまで、手書きの参照実装の成功を生成 SDK の合格として扱わない。
