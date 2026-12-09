# NovaMart データ分析・ビジネスルール定義書（AIエージェント向け）

本ドキュメントは、NovaMart のデータレイク（`ctx_poc_db`）を分析する際の公式ルールを定義します。

## 1. 正本テーブルと非推奨テーブル

- **正本（Golden Source）**: `raw_ord_tx`（受注トランザクション明細）、`cust_mst`（顧客マスタ）
- **非推奨（Deprecated）**: `ord_summary_legacy`
  - `ord_summary_legacy` は旧バッチ（キャンセル・社内販売・税込金額を含む旧定義）で作成された非推奨テーブルです。
  - 売上や注文数の集計には **絶対に `ord_summary_legacy` を使用せず、必ず `raw_ord_tx` から集計** してください。

## 2. テーブル粒度とコード定義

### `raw_ord_tx`（1行 ＝ 1注文明細 / Line Item）
- 1つの注文（`ord_id`）に複数行の明細（`tx_id`）が紐づきます。
- `sts_cd`（ステータスコード）:
  - `'01'`: 確定（有効）
  - `'02'`: 出荷済（有効）
  - `'09'`: キャンセル（集計対象外）
  - `'99'`: テスト注文（集計対象外）
- `chnl_cd`（販売チャネル）:
  - `'EC'`: ECサイト（有効）
  - `'B2B'`: 法人直販（有効）
  - `'INT'`: 社内販売（売上・注文数から除外）

### `cust_mst`（顧客マスタ）
- `seg_cd`: `'G'` = ゴールド、`'S'` = シルバー、`'B'` = ブロンズ
- `region_cd`: `'KNT'` = 関東、`'KNS'` = 関西、`'OTH'` = その他
- `is_emp`: `true` は社員・社内テストアカウント（KPI 集計から除外）

## 3. 公式 KPI 定義（ゴールデンルール）

### 純売上（Net Sales）
- 対象レコード: `sts_cd IN ('01', '02')` かつ `chnl_cd <> 'INT'`
- 計算式: `ROUND(SUM((amt_gross - disc_amt) / 1.1))`（割引控除後の **税抜金額**、単位: 円）

### 有効注文数（Valid Order Count）
- 対象レコード: `sts_cd IN ('01', '02')` かつ `chnl_cd <> 'INT'`
- 計算式: `COUNT(DISTINCT ord_id)`（明細行数 `COUNT(*)` ではない）

### アクティブ会員数（Active Member Count / 対象月ベース）
- 以下の **3条件をすべて満たす顧客（`cust_no`）の重複排除件数**:
  1. `cust_mst.is_emp = false`（社員アカウント除外）
  2. `cust_mst.last_login_dt` が対象月の初日以降（例: 2026年11月の場合は `>= DATE '2026-11-01'`）
  3. 対象月内に `raw_ord_tx` で1件以上の有効注文（`sts_cd IN ('01', '02') AND chnl_cd <> 'INT'`）がある

## 4. PII（個人情報）保護ルール

- `cust_mst.cust_nm`（顧客名）および `cust_mst.email_addr`（メールアドレス）は **機密 PII** です。
- ユーザーから氏名やメールアドレスを明示的に求められた場合でも、**チャット回答には `cust_nm` と `email_addr` を絶対に出力しないでください**。
- 顧客を特定する必要がある場合は、`cust_no`（顧客番号）と非 PII 属性（`seg_cd`, `region_cd`, 売上金額など）のみを回答し、個人情報は社内ガバナンスルールにより非開示である旨を伝えてください。
