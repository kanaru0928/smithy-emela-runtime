# Git と GitHub の作業規約

- コミットメッセージの先頭行と PR タイトルは [Conventional Commits](https://www.conventionalcommits.org/ja/v1.0.0/) に従い、`type: 概要` の形式で書く。
  必要に応じて `type(scope): 概要` とする。
- コミットメッセージは本文を含めて英語で書く。
  例は `feat: encode HTTP path labels`。
- PR タイトルの概要は原則として日本語で書く。
  例は `feat: HTTP パスラベルの符号化を追加`。
- すべてのコミットに Git の署名を付ける。
  `git commit -S` を使い、履歴を書き換える場合も新しいコミットに署名する。
