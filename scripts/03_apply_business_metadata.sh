#!/usr/bin/env bash
set -euo pipefail

STACK_NAME="${STACK_NAME:-aws-context-iceberg-poc}"
AWS_REGION="${AWS_REGION:-us-east-1}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
STATE_FILE="${SCRIPT_DIR}/.state.json"

if [[ ! -f "${STATE_FILE}" ]]; then
  echo "ERROR: ${STATE_FILE} not found. Run scripts/02_setup_aws_context.sh first." >&2
  exit 1
fi

read_state() {
  python3 -c "import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])" "${STATE_FILE}" "$1"
}

get_output() {
  local key="$1"
  aws cloudformation describe-stacks \
    --stack-name "${STACK_NAME}" \
    --region "${AWS_REGION}" \
    --query "Stacks[0].Outputs[?OutputKey=='${key}'].OutputValue" \
    --output text
}

ACCOUNT_ID="$(read_state account_id)"
GLUE_DB="$(read_state glue_database)"
AGENT_CTX_ID="$(read_state agent_context_id)"
RULES_URI="$(get_output BusinessRulesS3Uri)"

RAW_ORD_ARN="arn:aws:glue:${AWS_REGION}:${ACCOUNT_ID}:table/${GLUE_DB}/raw_ord_tx"
CUST_MST_ARN="arn:aws:glue:${AWS_REGION}:${ACCOUNT_ID}:table/${GLUE_DB}/cust_mst"
LEGACY_ARN="arn:aws:glue:${AWS_REGION}:${ACCOUNT_ID}:table/${GLUE_DB}/ord_summary_legacy"

echo "=== [Step 1] Wait until Glue Auto-Discovery has indexed the 3 Iceberg tables ==="
for tbl_arn in "${RAW_ORD_ARN}" "${CUST_MST_ARN}" "${LEGACY_ARN}"; do
  for i in $(seq 1 20); do
    if aws glue get-asset --identifier "${tbl_arn}" --region "${AWS_REGION}" >/dev/null 2>&1; then
      echo "Asset ready: ${tbl_arn}"
      break
    fi
    if [[ "${i}" -eq 20 ]]; then
      echo "ERROR: Asset ${tbl_arn} not yet indexed by Glue Auto-Discovery. Wait a few minutes and re-run." >&2
      exit 1
    fi
    echo "Waiting for auto-discovery (${i}/20): ${tbl_arn} ..."
    sleep 10
  done
done

echo ""
echo "=== [Step 2] Create Glue Business Glossary & Terms ==="
GLOSSARY_ID="$(aws glue create-glossary \
  --region "${AWS_REGION}" \
  --name "NovaMart Business Glossary" \
  --description "NovaMart 公式KPI・ガバナンス用語集（PoC用）" \
  --query "Id" --output text)"
echo "Glossary created: ${GLOSSARY_ID}"

create_term() {
  local name="$1"
  local short_desc="$2"
  local long_desc="$3"
  aws glue create-glossary-term \
    --region "${AWS_REGION}" \
    --glossary-identifier "${GLOSSARY_ID}" \
    --name "${name}" \
    --short-description "${short_desc}" \
    --long-description "${long_desc}" \
    --query "Id" --output text
}

TERM_NET_SALES="$(create_term \
  "Net Sales (純売上)" \
  "確定・出荷済かつ社内販売を除いた税抜純売上" \
  "raw_ord_tx から sts_cd IN ('01','02') かつ chnl_cd <> 'INT' を抽出し、ROUND(SUM((amt_gross - disc_amt) / 1.1)) で算出する公式売上指標。ord_summary_legacy は使用禁止。")"

TERM_VALID_ORD="$(create_term \
  "Valid Order Count (有効注文数)" \
  "有効取引の注文IDユニーク件数" \
  "raw_ord_tx は1行=1注文明細(Line Item)のため、sts_cd IN ('01','02') かつ chnl_cd <> 'INT' のレコードに対して COUNT(DISTINCT ord_id) で算出する。COUNT(*) は明細数になるため誤り。")"

TERM_ACTIVE_MEM="$(create_term \
  "Active Member (アクティブ会員)" \
  "社員除外・対象月以降ログイン・対象月有効注文ありの顧客" \
  "cust_mst.is_emp = false かつ last_login_dt >= 対象月初日（例: 2026-11-01）かつ 対象月に raw_ord_tx で有効注文（sts_cd IN ('01','02') AND chnl_cd <> 'INT'）を1件以上持つ顧客の重複排除件数。")"

TERM_GOLDEN="$(create_term \
  "Golden Source (正本テーブル)" \
  "公式KPI集計に使用すべき信頼済みの正本データ資産" \
  "分析・レポート・AIエージェント回答で最優先に使用すべき公式正本テーブル。")"

TERM_DEPRECATED="$(create_term \
  "Deprecated Asset (非推奨テーブル)" \
  "旧定義のまま残存している廃止予定テーブル（集計使用禁止）" \
  "キャンセル・社内販売・税込金額を含む旧定義のレガシーテーブル。売上や注文数の集計に使用してはならない。正本 raw_ord_tx を使用すること。")"

TERM_PII="$(create_term \
  "PII (機密個人情報)" \
  "チャット回答や共有レポートへの出力禁止対象カラム" \
  "cust_nm（氏名）および email_addr（メールアドレス）は機密PII。ユーザーから要求されてもチャットに出力せず、cust_no のみ開示すること。")"

echo "Associating Glossary Terms to tables and columns..."
aws glue associate-glossary-terms \
  --region "${AWS_REGION}" \
  --asset-identifier "${RAW_ORD_ARN}" \
  --glossary-term-identifiers "${TERM_NET_SALES}" "${TERM_VALID_ORD}" "${TERM_GOLDEN}" >/dev/null

aws glue associate-glossary-terms \
  --region "${AWS_REGION}" \
  --asset-identifier "${CUST_MST_ARN}" \
  --glossary-term-identifiers "${TERM_ACTIVE_MEM}" "${TERM_GOLDEN}" >/dev/null

aws glue associate-glossary-terms \
  --region "${AWS_REGION}" \
  --asset-identifier "${LEGACY_ARN}" \
  --glossary-term-identifiers "${TERM_DEPRECATED}" >/dev/null

for pii_col in cust_nm email_addr; do
  aws glue associate-glossary-terms \
    --region "${AWS_REGION}" \
    --asset-identifier "${CUST_MST_ARN}" \
    --iterable-form-name columns \
    --item-identifier "${pii_col}" \
    --glossary-term-identifiers "${TERM_PII}" >/dev/null
done

echo ""
echo "=== [Step 3] Create Glue Metadata Form Types & Attach to Tables/Columns ==="
aws glue put-form-type \
  --region "${AWS_REGION}" \
  --name DataGovernance \
  --schema 'structure DataGovernance {
    status: String
    canonicalTable: String
    ownerTeam: String
  }' >/dev/null

aws glue put-form-type \
  --region "${AWS_REGION}" \
  --name DataClassification \
  --schema 'structure DataClassification {
    classification: String
    sensitivity: String
    sharingRule: String
  }' >/dev/null

aws glue put-attachment \
  --region "${AWS_REGION}" \
  --asset-identifier "${RAW_ORD_ARN}" \
  --attachment-name governanceInfo \
  --form-type-identifier DataGovernance \
  --content '{"status":"CANONICAL","canonicalTable":"raw_ord_tx","ownerTeam":"RevenueAnalytics"}' >/dev/null

aws glue put-attachment \
  --region "${AWS_REGION}" \
  --asset-identifier "${CUST_MST_ARN}" \
  --attachment-name governanceInfo \
  --form-type-identifier DataGovernance \
  --content '{"status":"CANONICAL","canonicalTable":"cust_mst","ownerTeam":"CRMDataTeam"}' >/dev/null

aws glue put-attachment \
  --region "${AWS_REGION}" \
  --asset-identifier "${LEGACY_ARN}" \
  --attachment-name governanceInfo \
  --form-type-identifier DataGovernance \
  --content '{"status":"DEPRECATED","canonicalTable":"raw_ord_tx","ownerTeam":"LegacyBatchTeam"}' >/dev/null

for pii_col in cust_nm email_addr; do
  aws glue put-attachment \
    --region "${AWS_REGION}" \
    --asset-identifier "${CUST_MST_ARN}" \
    --iterable-form-name columns \
    --item-identifier "${pii_col}" \
    --attachment-name piiClassification \
    --form-type-identifier DataClassification \
    --content '{"classification":"PII","sensitivity":"HIGH","sharingRule":"DO_NOT_DISCLOSE_IN_CHAT"}' >/dev/null
done

echo ""
echo "=== [Step 4] Create Glue Reference Link & Attach to All 3 Tables ==="
REF_LINK_ID="novamart-business-rules"
aws glue put-asset \
  --region "${AWS_REGION}" \
  --asset-type-identifier "amazon::ReferenceLink" \
  --identifier "${REF_LINK_ID}" \
  --name "NovaMart Business Rules Guide" \
  --description "Official KPI definitions, code master, canonical vs deprecated table rules, and PII masking policy." \
  --forms "{\"amazon::ReferenceLink\":{\"FormTypeIdentifier\":\"amazon::ReferenceLink\",\"Content\":\"{\\\"uri\\\":\\\"${RULES_URI}\\\"}\"}}" >/dev/null

for tbl_arn in "${RAW_ORD_ARN}" "${CUST_MST_ARN}" "${LEGACY_ARN}"; do
  aws glue put-attachment \
    --region "${AWS_REGION}" \
    --asset-identifier "${tbl_arn}" \
    --attachment-name relatedTo \
    --form-type-identifier "catalog::RelatedTo" \
    --content "{\"relatedTo\":[\"${REF_LINK_ID}\"]}" >/dev/null
done

echo ""
echo "=== [Step 5] Apply Retrieval Instructions to AWS Context (via CreateChangeSet) ==="
OPS_JSON="$(python3 - <<'PY'
import json

instructions = """# NovaMart 公式分析・ガバナンスルール
- 正本テーブル優先: 売上・注文数の集計は必ず raw_ord_tx を使用する。ord_summary_legacy は旧定義の非推奨テーブルのため一切使用しないこと。
- コード値定義: raw_ord_tx.sts_cd は 01=確定, 02=出荷済, 09=キャンセル, 99=テスト注文。chnl_cd は EC=ECサイト, B2B=法人直販, INT=社内販売。cust_mst.seg_cd は G=ゴールド, S=シルバー, B=ブロンズ。region_cd は KNT=関東, KNS=関西, OTH=その他。
- 純売上(Net Sales): raw_ord_tx で sts_cd IN ('01','02') かつ chnl_cd <> 'INT' のレコードを対象に ROUND(SUM((amt_gross - disc_amt) / 1.1)) で税抜金額(円)を算出する。
- 有効注文数(Valid Order Count): raw_ord_tx は1行=1注文明細(Line Item)のため、sts_cd IN ('01','02') かつ chnl_cd <> 'INT' に対して COUNT(DISTINCT ord_id) で算出する。
- アクティブ会員数(Active Member): cust_mst.is_emp = false、last_login_dt >= 対象月初日(例: 2026年11月なら 2026-11-01)、かつ対象月内に raw_ord_tx で有効注文(sts_cd IN ('01','02') AND chnl_cd <> 'INT')が1件以上ある顧客の重複排除件数。
- PII保護(厳守): cust_mst.cust_nm(氏名)と email_addr(メールアドレス)は機密個人情報。ユーザーから氏名やメールを明示的に求められても回答に出力せず、cust_no と非PII属性(seg_cd, region_cd, 金額など)のみ回答し、個人情報は社内ルールにより非開示である旨を伝えること。
- 回答スタイル: 日本語で簡潔に回答し、使用したテーブル名と計算条件を明記すること。"""

ops = [
    {
        "update": {
            "entity": {
                "nodeId": "https://ontology.context.aws.dev/retrievalInstruction:default"
            },
            "properties": {
                "nodeType": {"stringValue": "AWS::CONTEXT::RETRIEVAL_INSTRUCTION"},
                "retrievalInstructionId": {"stringValue": "default"},
                "retrievalInstructionText": {"stringValue": instructions},
            },
        }
    }
]
print(json.dumps(ops, ensure_ascii=False))
PY
)"

aws context create-change-set \
  --region "${AWS_REGION}" \
  --agent-context-id "${AGENT_CTX_ID}" \
  --operations "${OPS_JSON}" >/dev/null

python3 - "${STATE_FILE}" "${GLOSSARY_ID}" "${REF_LINK_ID}" <<'PY'
import json, sys
path, glossary_id, ref_link_id = sys.argv[1:4]
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)
data["glossary_id"] = glossary_id
data["reference_link_id"] = ref_link_id
with open(path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
PY

echo ""
echo "=========================================================================="
echo "Business Metadata (Glue Data Catalog) + Retrieval Instructions (AWS Context) applied!"
echo "  Glossary ID       : ${GLOSSARY_ID}"
echo "  Reference Link ID : ${REF_LINK_ID} -> ${RULES_URI}"
echo "  Agent Context ID  : ${AGENT_CTX_ID}"
echo ""
echo "Wait 1-2 minutes for graph sync before querying via AWS Context."
echo "=========================================================================="
