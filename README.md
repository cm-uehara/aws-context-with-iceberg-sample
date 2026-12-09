# AWS Glue Data Catalog ビジネスメタデータ + AWS Context 検証用コード

本リポジトリは、以下の DevelopersIO ブログ記事で使用した検証用の AWS SAM テンプレートおよびスクリプト一式です。

- ブログ記事: [S3上のIcebergテーブルにGlue Data CatalogのビジネスメタデータとAWS Contextを適用し、Claude Desktopから接続してみた](https://dev.classmethod.jp/articles/aws-context-with-iceberg-and-claude/)

## 前提条件

- 対象リージョン: `us-east-1`（AWS Context 対応リージョン）
- AWS CLI v2.43 以上（`aws context`、`aws glue put-catalog-discovery`、`aws glue create-glossary` 等に対応したバージョン）
- AWS SAM CLI
- Python 3.11 以上および `uv`（`uvx` による `mcp-proxy-for-aws-cli` の実行用）
- Claude Desktop（または任意の MCP クライアント）

## ファイル構成

| パス | 内容 |
| --- | --- |
| `template.yaml` | SAM テンプレート（S3 バケット、Glue DB、Athena v3 ワークグループ、AWS Context 用 IAM ロール 2 種、データ投入用 Lambda） |
| `samconfig.toml` | SAM デプロイ設定（デフォルト: `us-east-1`、スタック名 `aws-context-iceberg-poc`） |
| `functions/seed_iceberg/app.py` | Athena 経由で Iceberg テーブル 3 つを作成しサンプルデータを投入する Lambda 関数 |
| `guides/novamart-business-rules.md` | S3 へ配置して Glue Reference Link から参照させる社内ルール定義書 |
| `scripts/01_seed_data.sh` | 社内ルール定義書のアップロードと Iceberg テーブル・データ投入を実行 |
| `scripts/02_setup_aws_context.sh` | Glue Auto-Discovery の有効化と AWS Context（Connection / Agent Context）を作成 |
| `scripts/03_apply_business_metadata.sh` | Glue ビジネスメタデータ（Glossary / Metadata Forms / Reference Link）と AWS Context Retrieval Instructions を一括投入 |
| `scripts/99_cleanup.sh` | 作成した検証リソースを削除 |

## 使い方

### 1. デプロイとサンプルデータ投入

```bash
chmod +x scripts/*.sh
sam build
sam deploy

./scripts/01_seed_data.sh
```

### 2. Glue Auto-Discovery の有効化と AWS Context の作成

```bash
./scripts/02_setup_aws_context.sh
```

出力される `Agent Context ID` を控え、MCP クライアント（Claude Desktop 等）に AWS Context MCP サーバーを設定して Before 検証を行います。

`claude_desktop_config.json` の設定例：

```json
{
  "mcpServers": {
    "aws-agent-context": {
      "command": "uvx",
      "args": [
        "mcp-proxy-for-aws-cli@latest",
        "https://context-mcp.us-east-1.api.aws/mcp",
        "--service", "context-mcp",
        "--region", "us-east-1",
        "--read-timeout", "310",
        "--tool-timeout", "360"
      ],
      "env": {
        "AWS_PROFILE": "default",
        "AWS_REGION": "us-east-1"
      }
    }
  }
}
```

### 3. ビジネスメタデータと Retrieval Instructions の投入

```bash
./scripts/03_apply_business_metadata.sh
```

反映まで 1〜2 分ほど待ってから新しいチャットで同じ質問を投げ、After 検証を行います。

### 4. リソースの削除（クリーンアップ）

```bash
./scripts/99_cleanup.sh
```

アカウント単位で有効化した Glue Auto-Discovery を無効化する場合は、以下を実行してください。

```bash
aws glue put-catalog-discovery --mode OPTED_OUT --region us-east-1
```
