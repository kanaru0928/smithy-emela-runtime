# 自作 API 向けの restJson1 実装契約

[設計の全体像](design.md) と [検証用の Catalog](examples/catalog/catalog.smithy) を併せて読む。
共通エラー型は [実装済み](../src/lib.emel)。
以下のサブモジュールの宣言は関数本体を省略した Emela 0.29.2 のシグネチャである。
コアの `src/http.emel` は利用側から `SmithyEmelaRuntime.Http` として参照する。
restJson1 の本文変換には `SmithyEmelaRuntime.Protocol.RestJson1` を使う。

## HTTP バインディング

`src/http.emel` に置く。
`Map` は `Std.Map` の型を使う。
入力を変更せず、通信や認証情報の取得を行わない。

```emela
pub error InvalidEndpoint
pub error InvalidLabel
pub error InvalidHeader
pub enum LabelKind {
  Normal
  Greedy
}

pub fn encode_label(value: String, kind: LabelKind) -> String fails InvalidLabel
pub fn join_endpoint(endpoint: String, path: String) -> String fails InvalidEndpoint
pub fn encode_query(fixed: String, explicit: List[(String, List[String])], extra: Map[String, List[String]]) -> String
pub fn validate_header(name: String, value: String) -> () fails InvalidHeader
pub fn header_values(headers: List[(String, String)], name: String) -> List[String] fails InvalidHeader
pub fn join_values(values: List[String]) -> String fails InvalidHeader
pub fn split_values(value: String) -> List[String] fails InvalidHeader
pub fn split_dates(value: String) -> List[String] fails InvalidHeader
```

### パスと接続先

- 生成側はラベルごとに 1 回だけ `encode_label` を呼ぶ。
  通常ラベルは値全体、貪欲ラベルは `/` で区切った各部分について単独の `.` と `..` を拒否する。
  値全体が空ならどちらも拒否する。
  `Std.Bytes.encode_utf8` で得たオクテットのうち [RFC 3986 の非予約文字](https://www.rfc-editor.org/rfc/rfc3986#section-2.3) と貪欲ラベルの `/` だけを残し、残りは大文字で `%HH` にする。
- `join_endpoint` の第 2 引数は `/` から始まる展開済みパスとする。
  接続先はホストを含む絶対 HTTP(S) URL とし、ユーザー情報、クエリ、フラグメント、不正なポートや不正なパーセント表記は拒否する。
  既存パス末尾の区切りを取り除き、展開済みパスをそのまま足す。
  内部の連続スラッシュを畳まず、復号や再符号化をしない。
  クエリは結合後に付ける。

### クエリ

`encode_query` は先頭の `?` を含まない文字列を受け取り、同じ形式で返す。
結果が空なら生成側は `?` を付けない。

1. `fixed` はモデル上の固定部分であり、順序、値なしのキー、符号化を保持する。
2. `explicit` は個別指定の名前と値の列を生成側がモデルの宣言順に渡す。
   単一値は要素 1 個のリストにする。
   未指定のメンバーも空リストで名前を渡し、動的 map からの上書きを防ぐ。
3. `extra` は固定キーと個別指定を除外してから元のキーの昇順に走査する。
   固定キーは比較時だけパーセント復号し、`+` を空白扱いしない。
4. 動的な名前と値はパスと同じ非予約文字だけを残し、個別に符号化する。
   値の順序を保って `name=value` を繰り返し、各項目を `&` で結ぶ。
   空リストは省略し、空文字列は `name=` とする。

[Smithy の httpQueryParams 規則](https://smithy.io/2.0/spec/http-bindings.html#httpqueryparams-trait) に従い、明示的なバインディングを優先する。
Catalog の検証時に Smithy が指摘するキーの競合は、この動作を確認するためのものである。

### ヘッダー

`validate_header` は空名、HTTP の token に使えない名前、値の CR/LF を拒否する。
`header_values` は ASCII の大小文字を区別せずに一致する行を受信順で返す。
該当なしは空リストとし、同名の行を map で上書きしない。
`@httpPrefixHeaders` は生成側で接頭辞を付けてから検証し、受信時は接頭辞を取り除いた残りをキーにする。

`join_values` は空文字、両端に空白やタブがある値、カンマや引用符を含む値を二重引用符で囲み、引用内のバックスラッシュと二重引用符をエスケープして `, ` で連結する。
`split_values` は引用外のカンマだけで分割し、引用外の両端の空白とタブを除き、引用内のエスケープを戻す。
閉じていない引用や末尾の孤立したエスケープは失敗とする。
HTTP 日付のリストには専用の `split_dates` を使い、曜日直後のカンマを残して各日付を検証する。
送信時の日付は個別の行で渡す。

単一値のヘッダーは一致する行がなければ欠落とし、複数行なら復号に失敗する。
リストは各行を分割してから受信順に連結する。
単一の文字列中のカンマを分割しない。
生成側は明示ヘッダーを優先し、同名の prefix map エントリーを二重に送らない。

### ペイロードの選択

生成側は `@httpPayload` の有無と対象型で次の経路を選ぶ。
明示された Content-Type を尊重し、対象の `@mediaType` があればそれを既定値より優先する。
本文の既定値は文字列が `text/plain`、blob が `application/octet-stream`、JSON が `application/json` とする。
送信する Content-Length は文字数ではなくバイト数で計算する。

| 対象 | 送信と受信 |
| --- | --- |
| string または文字列 enum | JSON の引用符なしの UTF-8。未知の列挙値は元の文字列として保持する |
| 非ストリーム blob | 長さ 0 も有効な生バイト列。Base64 に変換しない |
| structure、union、document | 対象値自体を JSON として処理し、メンバー名でもう一度包まない |
| payload なし | document バインディングのメンバーをオブジェクト化し、対象メンバーがなければ本文を付けない |

未指定の任意 payload には本文を付けない。
受信時の空本文では、任意の構造化 payload は None、必須の構造化 payload は Decode とする。
必須の string と blob はそれぞれ空文字と長さ 0 の値を返す。
本文が空でヘッダーとステータスだけを要求する出力ではパーサーを呼ばない。

## 日時と数値

`src/scalar.emel` に置く。
`Instant` と `Dynamic` はそれぞれ `Std.Instant` と `Std.Dynamic` の型とする。

```emela
pub error InvalidScalar
pub enum TimestampFormat {
  DateTime
  HttpDate
  EpochSeconds
}
pub fn format_timestamp(value: Instant, format: TimestampFormat) -> String fails InvalidScalar
pub fn parse_timestamp(value: String, format: TimestampFormat) -> Instant fails InvalidScalar
pub fn encode_float(value: Float) -> Dynamic
pub fn decode_float(value: Dynamic) -> Float fails InvalidScalar
```

- 生成側が明示形式または [転送先ごとの既定形式](design.md#restjson1-の変換規則) を選ぶ。
  date-time は UTC の RFC 3339 で送信し、受信時はオフセットを反映する。
  http-date は英語の曜日と月を使う GMT の IMF-fixdate とし、送信値が秒単位で表せない場合は失敗する。
- epoch-seconds は秒の十進表現を返す。
  JSON では `Std.Dynamic.Number.parse` で数値にし、受信は `Number.to_string` の指数表記も扱う。
  `Int64` のミリ秒に正確に変換できない値を拒否する。
  検証値は `-0.001` → −1 ms、`1.2500` → 1250 ms、`0.0001` → 失敗。
- 有限の浮動小数点数は JSON 数値とする。
  非有限値に対応する文字列は `NaN`、`Infinity`、`-Infinity` のみとする。
  整数は生成側で `Dynamic.int` または `Dynamic.int64` を使い、byte と short は範囲を追加検査する。
  `9007199254740993` を long として完全一致で検査する。

## JSON とエラー識別

`src/protocol/rest_json1.emel` に置く。
`Bytes` は `Std.Bytes` の型を使う。

```emela
pub error InvalidDocument
pub fn parse_document(body: Bytes) -> Dynamic fails InvalidDocument
pub fn encode_document(value: Dynamic) -> Bytes fails InvalidDocument
pub fn error_code(header: Option[String], document: Option[Dynamic]) -> Option[String]
```

- `parse_document` は `Bytes.decode_utf8` と `Std.Json.parse` を順に適用する。
  不正な UTF-8、空本文、JSON 構文エラーは `InvalidDocument` とする。
  JSON の null は `Dynamic` の値として保持する。
  `encode_document` は JSON 表現可能な値を `Std.Json.to_string` と `Bytes.encode_utf8` で送信用に変換する。
  JSON 内の blob は Base64 文字列にし、直接の blob ペイロードではこの経路を通らない。
- 生成側は `Dynamic.lookup` で未指定と明示的な null を判別し、[上流の省略可能性](https://github.com/kanaru0928/smithy-emela/blob/56cef141e077e5a043e5a57d68eb6e14416ef4a5/docs/generation.md#省略可能性) に従って既定値と `Option` を適用する。
  型ごとの再帰的な変換関数は生成側で共有する。
- 非 2xx ではヘッダー値と一度だけ解析した本文を `error_code` に渡す。
  解析できない本文は `None` として扱い、ヘッダーの判定を妨げない。
  本文の非オブジェクト、文字列以外の候補は無視する。
  [優先順位と正規化](design.md#restjson1-の応答判定) を適用し、正規化後に空なら `None` とする。
  モデルへの照合に失敗しても下位候補で再判定しない。

### 生成側での失敗の変換

| 呼び出し箇所 | 下位の失敗 | SDK での処理 |
| --- | --- | --- |
| 送信値の構築 | InvalidEndpoint、InvalidLabel、InvalidHeader、InvalidScalar、InvalidDocument | 送信前に `Input` |
| 認証の適用 | 署名失敗、期限切れ、認証ヘッダーの値が不正 | 送信前に `Auth` |
| 正常出力または特定済みのモデルエラーの復号 | InvalidHeader、InvalidDocument、InvalidScalar、型や必須メンバーの不一致 | `Decode(status)` |
| エラー名の探索だけに使う JSON の解析 | InvalidDocument | ヘッダーだけで識別を続ける |

操作名を知る生成側で `escape` し、下位エラーを操作の `fails` に公開しない。

## Catalog の運用シナリオ

[モデル](examples/catalog/catalog.smithy) と [設定](examples/catalog/smithy-build.json) を同じディレクトリで使う。
プロトコルは設定で `aws.protocols#restJson1` を指定し、モデルの `@httpBearerAuth` が認証方式を決める。
テスト用の固定トークンを渡し、送信時に Authorization が 1 件だけ付くことと認証情報がエラーに含まれないことを全操作で確認する。

| 操作 | 検証する入力 | 送信または復号時の期待値 |
| --- | --- | --- |
| ListItems | tags が `["a b","x/y"]`、limit が 2、filters が `{"z":"1","view":"other","tag":"other","a":""}` | `GET /items?view=full&tag=a%20b&tag=x%2Fy&limit=2&a=&z=1`、空本文 |
| ListItems | 1 ページ目に `next: "a+b="` | 呼び出し側が次の入力に cursor を渡すと `cursor=a%2Bb%3D`。トークンのない応答で終了 |
| PutItem | id が `a/b`、etag が `v1`、metadata が `{"team":"blue"}`、item の id が `a/b`、displayName が `A` | `PUT /items/a%2Fb`、`If-Match: v1`、`x-meta-team: blue`、JSON は `{"item":{"id":"a/b","display_name":"A"}}`。入れ子の id は別メンバー |
| PutItem | 201 と ETag、item を含む JSON | 実ステータス 201、etag、item を別々に復号 |
| PutItem | 400、本文に message と `__type` を含む | `Conflict` と `InvalidItem` を個別に検証。403 の `Denied` はサービス共通 |
| Download | key が `a/b c`、応答が `00 FF 80` | `GET /files/a/b%20c`、3 バイトが完全一致 |
| DeleteItem | 204、空本文 | JSON を解析せず Unit を返す |

Item の受信テストには次の固定 JSON を使う。

```json
{
  "id": "i1",
  "revision": 9007199254740993,
  "updated": 1.25,
  "hash": "AQI=",
  "state": "archived",
  "detail": {"future": {"v": 1}},
  "attributes": {"empty": null},
  "extra": true
}
```

revision は正確な Int64、updated は 1250 ms、hash は `01 02`、state は未知値、detail は未知タグとその値、attributes はキーを保持した `None` になる。
displayName は `None`、extra は無視する。
detail を `{}` または `{"count":1,"text":"two"}` に置き換えた場合は復号失敗とする。

## 受け入れテスト

### コア単体

各行の期待値を固定し、変換関数自身で正解を作らない。
ラベルの入力は符号化前の文字列とする。

| 入力 | 通常ラベル | 貪欲ラベル |
| --- | --- | --- |
| `AZaz09-._~` | そのまま | そのまま |
| `a/b c` | `a%2Fb%20c` | `a/b%20c` |
| `猫+?#` | `%E7%8C%AB%2B%3F%23` | 同左 |
| `%2F` | `%252F` | 同左 |
| 空文字、`.`、`..` | 失敗 | 失敗 |
| `a/../b` | `a%2F..%2Fb` | 失敗 |
| `a//b` | `a%2F%2Fb` | `a//b` |

展開済みパスを `/users/a%2Fb` とする。

| 接続先 | 結果 |
| --- | --- |
| `https://example.test` | `https://example.test/users/a%2Fb` |
| `http://localhost:8080/api/` | `http://localhost:8080/api/users/a%2Fb` |
| `https://example.test/a//b%20c` | `https://example.test/a//b%20c/users/a%2Fb` |
| `/api`、`ftp://example.test`、`https:///api` | 失敗 |
| `https://u@example.test`、`https://example.test/?`、`https://example.test/#` | 失敗 |

次の各列はヘッダーと JSON の値を表す。
「なし」はキーの欠落を示す。

| X-Amzn-Errortype | `__type` | code | 期待する識別子 |
| --- | --- | --- | --- |
| `example#A:http://host` | `"B"` | `"C"` | `Some("A")` |
| 空文字 | `"B"` | `"C"` | `Some("B")` |
| なし | `null` | `"C"` | `Some("C")` |
| なし | `42` | `"example#C:detail"` | `Some("C")` |
| なし | なし | `""` | `None` |

### 生成器との結合

[上流の入力](https://github.com/kanaru0928/smithy-emela/blob/56cef141e077e5a043e5a57d68eb6e14416ef4a5/docs/examples/users/http.smithy) から生成したクライアントと、送信内容を記録できるテスト用 HTTP handler を使う。
認証情報や外部サーバーは使わない。
通常の入力は接続先 `https://example.test/api/`、ID `a/b c` とする。
送信時は `GET https://example.test/api/users/a%2Fb%20c`、本文 0 バイト、ID の二重送信なしを検査する。

| 条件 | 送信回数 | 期待結果 |
| --- | --- | --- |
| ID が空、または接続先が不正 | 0 | `Input` |
| 応答を取得できない | 1 | `Transport` |
| 200、`{"user":{"id":"a/b c","name":"Kanaru"}}` | 1 | id と name が一致し email は `None` |
| 200、`{}`、壊れた JSON、または不正な UTF-8（`FF`） | 1 | `Decode(200)` |
| 404、`x-amzn-errortype: example#UserNotFound:details`、`{"message":"missing"}` | 1 | `UserNotFound(message: "missing")` |
| 同じ 404 ヘッダー、本文が `{}` または HTML | 1 | `Decode(404)` |
| 404、ヘッダーなし、`{"message":"missing"}` | 1 | `UnknownServiceError(404, None)` |
| 400、`{"__type":"example#NewError:detail","code":"UserNotFound"}` | 1 | `UnknownServiceError(400, Some("NewError"))` |
| 503、識別子なし、HTML | 1 | `UnknownServiceError(503, None)` |

表の `ClientError` は `kind` のみを略記した。
共通エラーの全ケースで `operation` が `GetUser` であることも確認する。
