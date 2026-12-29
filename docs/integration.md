# 生成器と各 Pome の接続契約

この文書はこのリポジトリから見た実装仕様である。
[現在のコアの実装範囲](design.md) と、ここで定義する外部 Pome への要求を区別する。
コアの現行依存は [Pome.toml](../Pome.toml) を参照する。
外部 Pome は以下の論理モジュール名で識別し、未公開のリポジトリや版を依存に書かない。

## 配布と依存方向

| 所有者 | 提供するもの | 直接参照するもの |
| --- | --- | --- |
| XmlEmela | XML の読み書き | 標準、regex-emela |
| CborEmela | CBOR の読み書き | 標準 |
| SmithyEmelaRuntime | 共通エラー、Auth、Http、Scalar、プロトコル変換 | 標準と XmlEmela、CborEmela。HTTP 通信実装、AWS、サービス型を参照しない |
| 汎用 HTTP Pome | HttpClient のリクエスト、応答、送信 effect と各環境用 handler | 標準と必要な実行環境の通信機能。Smithy の型を参照しない |
| AWS ランタイム | AwsRuntime の認証情報、接続先、署名 | コア、Url、取得元に必要な通信機能。生成サービスを参照しない |
| 利用側 Pome | 生成された型、effect、設定、handler | コアと、生成コードが直接参照する Pome。契約だけならコアのみ |

[Emela のモジュール規則](https://github.com/emela-lang/emela/blob/aa404b0/spec/language/04-modules.md) により、生成コードが XmlEmela や CborEmela の型を直接構築する場合は利用側にもその依存を宣言する。
コアを 1 Pome とするため、JSON のみの利用でもコアの依存解決には XML と CBOR の依存が必要になる。
外部の構文解析エラーが入力値を持っていても、コアは値を含まない用途別エラーに置き換える。
パーサーは SDK の再試行、認証、モデルエラーを扱わない。

## 操作の選択

[生成設定の現行仕様](https://github.com/kanaru0928/smithy-emela/blob/56cef141e077e5a043e5a57d68eb6e14416ef4a5/docs/generation.md) に追加する入力を以下の形で定義する。
これは上流への変更要求で、現行版では未知キーになる。

```json
{
  "service": "com.amazonaws.lambda#AWSGirApiService",
  "protocol": "aws.protocols#restJson1",
  "operations": ["com.amazonaws.lambda#GetFunction"]
}
```

- `operations` は省略可能な空でない文字列配列。
  要素はサービスに属する操作の完全な shape ID とする。
  省略時だけ従来どおり全操作とする。
  null、空配列、重複、相対名、非操作、サービス外の ID は診断する。
- モデル自体を組み立て、サービスとプロトコルを確定し、`TopDownIndex.getContainedOperations` の結果から選択する。
  選択後にだけ未対応機能を検査し、`OperationShape.getErrors(service)` でサービス共通エラーも含める。
  入出力とエラーからメンバー・コレクションを再帰的にたどり、生成用の型と変換関数を決める。
- 操作 ID 順で出力し、設定の配列順を入れ替えても出力を変えない。
  設定不正や未対応機能を検出した場合は対象 ID と原因を報告し、新たな出力は 0 件とする。
  上流の既存の名前衝突回避規則を適用し、コアの型と衝突したモデル型はモジュールで修飾する。

## URL の構文と結合

Url を独立 Pome とする場合の契約を以下に示す。
現在は Http がコアの [Internal.Endpoint](../src/internal/endpoint.emel) に URL の検証と結合を委ねる。
`authority` はポートを含み、`path` は符号化されたままの空文字列または絶対パスとする。

```emela
pub error InvalidUrl
pub type Endpoint(scheme: String, authority: String, path: String)
pub fn parse_endpoint(text: String) -> Endpoint fails InvalidUrl
```

[RFC 3986 の構文](https://www.rfc-editor.org/rfc/rfc3986#section-3) に従ってスキーム、authority、パスを分離する。
HTTP(S) のスキームは大小文字を区別せずに検査し、元の表記を残す。
ホストには ASCII で表した reg-name、IPv4、角括弧付き IPv6 を使い、国際化ドメインは ASCII 表記で渡す。
ポート指定時は十進の 0〜65535、パスの各文字は pchar またはスラッシュ、パーセントの直後は 16 進 2 桁とする。
空ホスト、ユーザー情報、クエリ・フラグメントの区切り、空白、制御文字、バックスラッシュを拒否する。
入力の前後を trim しない。
独立させる場合は Internal.Endpoint の接続先の構文検査を Url に移し、公開関数の引数と戻り値は維持する。
解析失敗は `Http.join_endpoint` で `InvalidEndpoint` に変換する。
既存のポート、パス内部のスラッシュ、エスケープの大文字小文字を保存する。
展開済みパスを相対 URL として再解決しない。

検査例は `https://[::1]:8443/a%2fb` の authority が `[::1]:8443`、path が `/a%2fb`。
`https://[::1`、`https://h:65536`、`https://h/%GG` は失敗とする。

## 汎用 HTTP の境界

HttpClient の最低限の契約を示す。
`Bytes` は `Std.Bytes` の型である。

```emela
pub type Request(method: String, url: String, headers: List[(String, String)], body: Bytes)
pub type Response(status: Int, headers: List[(String, String)], body: Bytes)
pub error SendFailed
pub effect HttpTransport {
  suspend fn send(request: Request) -> Response fails SendFailed
}
```

- ヘッダーは重複と順序を保つ。
  空本文は長さ 0 の Bytes とする。
  Content-Type は生成側で選び、必要な Content-Length はバイト数と一致させる。
  自動 JSON 化、文字列化、URL の再符号化を禁止する。
- リダイレクト先への再送と自動再試行を行わず、最終応答の 3xx、4xx、5xx も Response にする。
  応答全体を取得できなかった場合（タイムアウト、途中切断、通信層の受信上限超過を含む）は SendFailed とし、生成側が Transport に変える。
  完全な応答を受け取ってからの復号失敗は Decode とする。
- 通信実装が署名済みの URL やヘッダーを維持できない場合は送信を拒否する。
  テスト用 handler は Request を順番に記録し、指定した Response または SendFailed を 1 件ずつ返す。
  HTTP Pome の試験ではローカルのエコーサーバーで `00 FF 80` の完全一致も確認する。

## AWS と生成コードの境界

AwsRuntime が公開する型と関数を示す。
`Provider` はコアの Auth、`Bytes` と `Instant` は標準の型を指す。
認証情報の内部表現は AWS 側に閉じ、取得元の文字列や秘密値を表示対象にしない。

```emela
pub opaque type Credentials(access_key: String, secret_key: String, token: Option[String], expires: Option[Instant])
pub error EndpointFailure
pub error SigningFailure
pub type Resolved(url: String, headers: List[(String, String)], region: String, signing_name: String)
pub fn default_provider() -> Provider[Credentials]
pub fn expires_at(value: Credentials) -> Option[Instant]
pub fn resolve(service_id: String, region: String, parameters: List[(String, String)]) -> Resolved fails EndpointFailure
pub fn sign(credentials: Credentials, endpoint: Resolved, now: Instant, method: String, url: String, headers: List[(String, String)], body: Bytes) -> List[(String, String)] fails SigningFailure
```

1. 生成側は [Auth.resolve](runtime.md#設定生成と認証) で設定を作る。
   AWS 側の既定 Provider は環境変数、共有プロファイル、ECS、EC2 の順に探索する。
   取得元が未設定の場合だけ次へ進み、不完全な指定、取得失敗、失効済みの値は ConfigError とする。
   取得元は試験用の値や応答に差し替える。
   アプリは `expires_at` と運用上の更新時刻を使って同じ設定生成関数を再度呼ぶ。
2. 生成側はサービスの完全な ID、設定のリージョン、モデルのエンドポイント規則に必要なパラメーターを渡す。
   キーは規則上の名前、文字列は元の値、真偽値は `true` と `false`、未指定は省略する。
   AWS 側は対象モデル版のサービス別ルールで接続先、追加ヘッダー、署名リージョンと署名サービス名を決める。
   例として Lambda の signing_name は `lambda` になる。
   誤ったパラメーターによる EndpointFailure は Input とする。
3. 生成側で URL と本文を組み立て、追加ヘッダーを統合して署名直前の時刻を渡す。
   `sign` は SigV4 の署名を含む送信ヘッダー全体を返す。
   既知の期限切れ、認証情報の適用失敗、SigningFailure は Auth に変換する。
   署名後は同じメソッド、URL、ヘッダー、本文で 1 回だけ送る。
4. AWS の署名アルゴリズムとエンドポイント規則の実装は AWS Pome に置く。
   コアの結合試験では決められた時刻と偽の署名関数で引数を記録し、署名対象と送信値を比較する。
   エンドポイント解決失敗なら署名・送信 0 回、署名失敗なら署名 1 回・送信 0 回を確認する。

認証方式は無認証、HTTP Bearer、AWS SigV4 を対象とする。
Bearer は解決済みの空でないトークンを `Authorization: Bearer <token>` に適用し、CR/LF や重複する認証ヘッダーがあれば送信しない。
必須の認証方式やエンドポイント機能に対応できない操作を無認証として生成しない。
AWS のサービス別情報をコアに埋め込まない。
