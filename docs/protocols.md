# 7 プロトコルの変換 API

[接続契約](integration.md) の生成側が呼ぶ公開シグネチャを示す。
`Bytes`、`Instant`、`Dynamic` はそれぞれ `Std.Bytes`、`Std.Instant`、`Std.Dynamic` から import する。
`ResolvedElement` は xml-emela v0.2.1 の XmlEmela、`Value` は cbor-emela v0.1.0 の CborEmela から import する。
利用側では `import SmithyEmelaRuntime.Protocol.Query.{Aws, Ec2}` のようにプロトコルを取り込む。
Http、Scalar、Auth は引き続き SmithyEmelaRuntime の直下から取り込む。
どの関数も通信、認証情報の探索、モデルの実行時ロードを行わない。

## 共通の処理順

1. 生成器は操作のプロトコルに応じて呼び出す関数を決める。
   型ごとの非公開関数は shape ID、プロトコル、方向で共有し、メンバーごとの通信名や日時指定は呼び出し元で適用する。
2. 送信時は生成コードが型付き値を本文用の木またはフォーム項目に変換する。
   コアがバイト列に符号化し、変換失敗は署名前に `Input` とする。
   HTTP の入出力と署名の順序は [実行時の契約](runtime.md#操作の実行順) に従う。
3. 受信時はステータスとプロトコルを確認し、必要な場合だけ本文を一度解析する。
   生成コードは同じ木から識別子とメンバーを読む。
   XML と CBOR は非ストリーム本文全体を木にする。
   例えば XML の `<Item><Name>本</Name></Item>` は Item 要素と Name 子要素を経て、生成側で `Item(name: "本")` になる。
4. RPC v2 CBOR 以外は 2xx が成功経路。
   成功出力または特定済みのモデルエラーの復元に失敗したら `Decode(status)` とする。
   エラー識別子が不明・曖昧なら `UnknownServiceError(status, Some(code))`、識別不能なら `UnknownServiceError(status, None)` とする。
   既知のエラーは HTTP ステータスが同じでも該当する型だけを復元する。

## 生成する型別の変換規則

生成器は [上流の型規則](https://github.com/kanaru0928/smithy-emela/blob/56cef141e077e5a043e5a57d68eb6e14416ef4a5/docs/generation.md#型と命名の規則) で対象の型を確定する。
コアに shape ID のレジストリを持たせず、送信・正常応答・エラーで同じ shape が現れれば同じ変換関数を使う。

| モデルの位置 | 送信 | 受信 |
| --- | --- | --- |
| 独自の単純型 | value を取り出して対象型の規則で変換 | 値の検証後に専用型で包む |
| 任意メンバー | None は送らない。空文字・ゼロ・false は送る | 欠落はモデルの有効な既定値を適用し、それ以外は None。必須で既定値がなければ失敗 |
| list、map | 順序を維持し、map のキーにはモデル上の文字列を使う | sparse の null は位置やキーを保った None。非 sparse の null は要素型が null を許容しない限り失敗 |
| document | JSON の null とキーの欠落を区別する | Dynamic の値を保持し、整数を Float に丸めない |
| enum、intEnum | 名前を生成し直さず元の文字列または整数 | 未知値は元の値を Unknown に保持 |
| 構造体 | 各メンバーを選択された位置へ 1 回出力 | 未定義のキーを無視し、既知メンバーは型を検査する |
| union | 選択中のタグ 1 つ。Unit の JSON 値は空オブジェクト | JSON・CBOR の未定義の予約キー `__type` を除き、タグ数が 1 でなければ失敗。未知タグと値は保持 |

未知の union の値は、JSON は Dynamic のまま、XML はその子要素を XmlEmela.write で書き出して UTF-8 に符号化したバイト列、CBOR は子値を CborEmela.encode したバイト列として Dynamic の Binary に保持する。
後者 2 形式で同じプロトコルに再送するときは対象パーサーで復元し、XML の要素名はタグ名と照合する。
別プロトコルへの変換や、元の空白・バイト配置の再現は保証しない。
未知の構造体フィールドを捨てる処理と、未知の union タグを保持する処理を共有しない。

生成時に表現できない bigInteger、bigDecimal、未対応の discriminated union、ストリーム、イベントストリーム、必須の未対応のチェックサム・圧縮・ホスト変更は、選択済み操作と対象 shape または trait の ID を示して診断する。
省略すると通信が変わる trait を黙って無視しない。

## 独立 Pome の境界

XmlEmela と CborEmela はモデルの名前、リストの平坦化、エラーの種類を知らない。
両方とも `max_bytes` は符号化済みバイト数、`max_depth` は根を 1 とした深さ。
XML または CBOR を使うサービスの設定生成関数で上限を指定できるようにし、未指定時は本文 16 MiB、深さ 128 を初期値とする。
生成された handler が設定値を parse と encode の両方に渡す。
これは Smithy の規定値ではない。
非正値は設定時に拒否し、上限ちょうどは許可する。
HTTP 受信中の上限と、取得済み本文に対する解析上限は区別する。
件数や長さを検査する前に宣言値を使って配列を確保しない。
加算前に残量と比較し、符号化時は出力を追加する前に残量を検査する。
上限超過も下記の用途別エラーに変換する。

### XmlEmela

[xml-emela の公開 API](https://github.com/kanaru0928/xml-emela/tree/v0.2.1) を使用する。
生成側で入力のバイト数を検査し、`Bytes.decode_utf8` に成功した文字列を `XmlEmela.parse_resolved(source, limits)` に渡す。
出力には `Bytes.encode_utf8(XmlEmela.write(root, limits))` を使う。
両方向の上限は `Limits(max_bytes:, max_depth:)` で指定する。
不正な UTF-8、SyntaxError、WriteError は呼び出し側で処理方向に応じたエラーに変換する。

- 要素は `ResolvedElement`、名前は `Name(uri, local)` で表す。
  名前空間なしは空文字列で、元の接頭辞は保持しない。
  属性は Name をキーとする Map、子は ResolvedChild と ResolvedText の順序付きリストである。
- 生成側ではテキストだけの要素の空白を保持し、子要素間の整形用空白を無視する。
  非空白テキストと子要素の混在は構造化データとして拒否する。
  文字列の空要素は空文字で、要素の欠落とは異なる。
- DTD、外部実体、未宣言の接頭辞、展開後に重複する属性は拒否される。
  出力時はライブラリが名前空間宣言の生成とエスケープを行う。

### CborEmela

```emela
pub error InvalidCbor
pub enum Value {
  NullValue
  Boolean(value: Bool)
  Integer(value: Int64)
  Single(value: Float)
  Double(value: Float)
  Binary(value: Bytes)
  Text(value: String)
  ArrayValue(items: List[Value])
  ObjectValue(fields: List[(String, Value)])
  Tagged(tag: Int64, item: Value)
}
pub fn parse(body: Bytes, max_bytes: Int, max_depth: Int) -> Value fails InvalidCbor
pub fn encode(value: Value, max_bytes: Int, max_depth: Int) -> Bytes fails InvalidCbor
```

- [RFC 8949](https://www.rfc-editor.org/rfc/rfc8949) のうち、文字列キーの map と符号付き 64 ビット整数で扱える部分を対象とする。
  主要型 0 と 1 は Int64 として読み、負数は `-1 - n` で復元する。
  不正な長さ、範囲外の整数、非文字列キー、重複キー、切れた項目、末尾の余分な項目は拒否する。
- 主要型 2〜5 は確定長と不定長を読み、出力は確定長で書く。
  不定長文字列は同じ主要型の確定長チャンクのみ許可し、各テキストチャンクの UTF-8 を検証する。
  break は不定長の終端のみ許可する。
  map の値の欠落を拒否する。
- 整数・長さは最短表現、複数バイトはビッグエンディアンで書く。
  浮動小数点は IEEE 754 の 16、32、64 ビットを読み、半精度は Single に展開する。
  出力は Single が 32、Double が 64 ビット。
  負のゼロ、非有限値を保持する。
  undefined は NullValue に読み替え、出力しない。
  タグの子も深さに数える。
- 例として `A1 61 78 42 00 FF` はキー x と 2 バイトの値、`BF 61 78 01 FF` は不定長 map、`F9 3C 00` は 1.0 になる。
  `BF 61 78 FF` と `61 FF` は InvalidCbor とする。

## restJson1

[Http、Scalar、RestJson1 のシグネチャと境界条件](rest-json.md) を使う。
REST のバインディングを使うのは restJson1 と restXml のみ。
HTTP 本文に割り当てたメンバーがなく、ペイロードもなければ空本文とする。
document メンバーが定義され、任意値をすべて省略したときは空オブジェクトを送る。
受信時に本文から読むメンバーがなければヘッダーだけでも成功できる。

## awsJson1_0 と awsJson1_1

`src/protocol/aws_json.emel` の AwsJson で [1.0](https://smithy.io/2.0/aws/protocols/aws-json-1_0-protocol.html) と [1.1](https://smithy.io/2.0/aws/protocols/aws-json-1_1-protocol.html) を切り替える。

```emela
pub enum Version {
  Json10
  Json11
}
pub fn headers(version: Version, service: String, operation: String, query_compatible: Bool) -> List[(String, String)]
```

- POST で接続先に `/` を結合する。
  サービス・操作は namespace を除いた元の shape 名。
  `headers` は Content-Type と X-Amz-Target を [バージョンごとの値](runtime.md#プロトコルごとに変わる生成処理) で返す。
  Query 互換のときだけ `X-Amzn-Query-Mode: true` を追加する。
- HTTP バインディングと `@jsonName` を適用せず、元のメンバー名でオブジェクトを構築する。
  入力なしも `{}` を送る。
  Unit 出力では空本文と余分な返却フィールドを許容する。
  JSON の読み書きとエラー識別には RestJson1 の 3 関数を共用する。
  日時は明示指定がなければ epoch-seconds とする。
- 1.0 の完全な shape ID と 1.1 の短い名前は両版で受理する。
  Query 互換の `X-Amzn-Query-Error` は Query 固有のコードと障害区分を示すため、モデル型を特定する JSON の判別子を上書きしない。

## restXml

`src/protocol/rest_xml.emel` の RestXml は [restXml](https://smithy.io/2.0/aws/protocols/aws-restxml-protocol.html) の包絡と要素の選択を担当する。

```emela
pub fn children(parent: ResolvedElement, local: String, uri: Option[String]) -> List[ResolvedElement]
pub fn error_element(root: ResolvedElement, no_wrapping: Bool) -> Option[ResolvedElement]
pub fn error_code(element: ResolvedElement) -> Option[String]
```

- 生成側が body 用の根を作り、XmlEmela.write を呼ぶ。
  根は対象の構造体の `@xmlName` または shape 名、子はメンバーの `@xmlName` または元のメンバー名を使う。
  名前空間は明示された `@xmlNamespace` と親からの継承を反映する。
  `@xmlAttribute` は属性とする。
  直接の string と blob は UTF-8 と生バイト列の経路を使う。
  XML 本文では明示的な Content-Type がなければ `application/xml` とする。
- 通常の list は外側のメンバー要素に `member` を繰り返し、map は `entry` 内に `key` と `value` を置く。
  各位置の xmlName を適用する。
  flattened は外側のコンテナを省き、親直下に要素を繰り返す。
  flattened list では要素側に xmlName があればその名前、なければリストを参照するメンバー名を使う。
  空の通常コレクションは空要素、空の flattened は出力なし。
- 数値、真偽値、列挙値はテキスト、日時の既定は date-time、blob は Base64。
  `children` は直下だけを対象とし、uri が None なら local のみ、Some なら URI も比較する。
  同じ名前の反復要素を保持し、単一値の重複は復号失敗とする。
- `error_element` は既定で ErrorResponse 直下の Error、noErrorWrapping の場合は根の Error を選ぶ。
  `error_code` はその直下に一意な空でない Code があれば返す。
  一致しなければ None。
  未知の要素から再帰的に Code を拾わない。

## awsQuery と ec2Query

`src/protocol/query.emel` の Query で [AWS Query](https://smithy.io/2.0/aws/protocols/aws-query-protocol.html) と [EC2 Query](https://smithy.io/2.0/aws/protocols/aws-ec2-query-protocol.html) を扱う。

```emela
pub enum Style {
  Aws
  Ec2
}
pub error InvalidEnvelope
pub fn encode_form(action: String, version: String, fields: List[(String, String)]) -> Bytes
pub fn result(style: Style, operation: String, root: ResolvedElement) -> ResolvedElement fails InvalidEnvelope
pub fn error_element(style: Style, root: ResolvedElement) -> Option[ResolvedElement]
```

- POST、パス `/`、Content-Type は `application/x-www-form-urlencoded`。
  生成側は入れ子のメンバー名をドットでつないで未符号化のペアを作る。
  `encode_form` は Action と Version を先頭に加え、名前と値を UTF-8 で RFC 3986 に従って個別に符号化し、`=` と `&` で結んでバイト列を返す。
  空白は `%20`、プラスは `%2B` とする。
  番号は 1 始まり。
- AWS は xmlName または元の名前。
  通常リストは `L.member.1`、flattened は `L.1`。
  空リストは `L=` を出す。
  map はキー昇順で `M.entry.1.key` と `M.entry.1.value`、flattened は entry を抜く。
  要素・キー・値の xmlName を該当箇所に反映する。
  空 map は送らない。
- EC2 は ec2QueryName をそのまま使い、なければ xmlName、元のメンバー名の順に選び先頭を大文字にする。
  リストは `L.1`。
  空リストは送らない。
  要素側の xmlName は使わない。
  EC2 でサポートしない map は生成時に診断する。
- 日時は既定で date-time、blob は Base64、欠落は送信しない。
  XML 応答は XmlEmela.parse_resolved で読み、AWS の `result` は `{Operation}Response/{Operation}Result`、EC2 は `{Operation}Response` 自体を返す。
  Unit の場合は結果要素を要求しない。
  必要な包絡の不一致は InvalidEnvelope とする。
  ResponseMetadata と requestId を出力メンバーに混ぜない。
- AWS のエラーは ErrorResponse/Error、EC2 は Response/Errors/Error を選ぶ。
  該当要素がなければ None。
  RestXml.error_code で Code を読み、AWS では `@awsQueryError` の code を元の shape 名より優先して照合する。

## rpcv2Cbor

`src/protocol/rpc_v2_cbor.emel` の RpcV2Cbor は [RPC v2 CBOR](https://smithy.io/2.0/additional-specs/protocols/smithy-rpc-v2-cbor.html) を扱う。

```emela
pub error InvalidRpc
pub fn path(service: String, operation: String) -> String
pub fn headers(has_input: Bool, query_compatible: Bool) -> List[(String, String)]
pub fn check_protocol(protocol: Option[String]) -> () fails InvalidRpc
pub fn timestamp(value: Instant) -> Value fails InvalidRpc
pub fn read_timestamp(value: Value) -> Instant fails InvalidRpc
pub fn error_id(value: Value) -> Option[String]
```

- POST のパスは `/service/{service}/operation/{operation}`。
  両方とも元の shape 名を使う。
  常に `Smithy-Protocol: rpc-v2-cbor` と `Accept: application/cbor` を送る。
  Unit 入力は本文と Content-Type を省略する。
  空の構造体は map として送る。
  本文があれば Content-Type は `application/cbor`。
  X-Amz-Target は付けない。
  Query 互換指定時だけ `X-Amzn-Query-Mode: true` を付ける。
- 構造体と union は元のメンバー名をキーにした map、blob は Binary。
  `timestamp` は timestampFormat を無視し、タグ 1 に epoch-seconds を格納する。
  秒単位なら Integer、それ以外は Double を使う。
  `read_timestamp` はタグ 1 の整数または浮動小数点数を受理し、最も近いミリ秒で復元して同じ精度で再表現できることを検査する。
  非有限の時刻、範囲外、精度を失う送受信は InvalidRpc とする。
- 本文の前に `check_protocol` で応答の Smithy-Protocol を検査する。
  欠落・不一致なら残りのヘッダーと本文を解釈せず、200 は Decode、他は UnknownServiceError で code は None とする。
  一致しても成功は 200 だけ。
  Unit 出力は値を読まない。
- それ以外は `error_id` で最上位 map の `__type` から完全な shape ID を取得し、namespace を保持して照合する。
  `code`、`Code`、X-Amzn-Errortype は参照しない。
  不正なエラー本文や不完全な ID は識別不能とする。
