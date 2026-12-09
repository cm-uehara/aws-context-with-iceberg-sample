#!/usr/bin/env bash
set -euo pipefail

STACK_NAME="${STACK_NAME:-aws-context-iceberg-poc}"
AWS_REGION="${AWS_REGION:-us-east-1}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
STATE_FILE="${SCRIPT_DIR}/.state.json"

if ! aws context help >/dev/null 2>&1; then
  echo "ERROR: Your AWS CLI does not support 'aws context'. Upgrade to AWS CLI v2.43+." >&2
  exit 1
fi

if ! aws glue put-catalog-discovery --generate-cli-skeleton input >/dev/null 2>&1; then
  echo "ERROR: Your AWS CLI does not support 'aws glue put-catalog-discovery'. Upgrade to AWS CLI v2.43+." >&2
  exit 1
fi

get_output() {
  local key="$1"
  aws cloudformation describe-stacks \
    --stack-name "${STACK_NAME}" \
    --region "${AWS_REGION}" \
    --query "Stacks[0].Outputs[?OutputKey=='${key}'].OutputValue" \
    --output text
}

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
GLUE_DB="$(get_output GlueDatabaseName)"
INGESTION_ROLE_ARN="$(get_output ContextIngestionRoleArn)"
DATA_ACCESS_ROLE_ARN="$(get_output ContextDataAccessRoleArn)"

echo "=== [Step 1] Enable AWS Glue Data Catalog Auto-Discovery (${AWS_REGION}) ==="
aws glue put-catalog-discovery \
  --mode OPTED_IN \
  --region "${AWS_REGION}" >/dev/null
echo "Auto-discovery set to OPTED_IN."

echo ""
echo "=== [Step 2] Create AWS Context Connection to Glue Data Catalog ==="
CONN_NAME="novamart-glue-iceberg-${AWS_REGION}"
CONN_JSON="$(aws context create-connection \
  --region "${AWS_REGION}" \
  --name "${CONN_NAME}" \
  --data-source "{\"type\":\"GLUE_DATA_CATALOG\",\"location\":{\"arn\":\"arn:aws:glue:${AWS_REGION}:${ACCOUNT_ID}:catalog\"}}" \
  --scope "{\"selectors\":[{\"path\":[{\"level\":\"glueService\",\"id\":\"GLUE\"},{\"level\":\"glueDatabase\",\"id\":\"${GLUE_DB}\"}]}]}" \
  --access-config "{\"iamRole\":{\"roleArn\":\"${DATA_ACCESS_ROLE_ARN}\"}}" \
  --ingestion-config "{\"roleArn\":\"${INGESTION_ROLE_ARN}\"}" \
  --output json)"

CONN_ID="$(echo "${CONN_JSON}" | python3 -c 'import sys,json; print(json.load(sys.stdin)["id"])')"
CONN_ARN="$(echo "${CONN_JSON}" | python3 -c 'import sys,json; print(json.load(sys.stdin)["arn"])')"
echo "Connection created: id=${CONN_ID}"
echo "                    arn=${CONN_ARN}"

echo ""
echo "=== [Step 3] Create AWS Context Agent Context ==="
AGENT_CTX_NAME="novamart-iceberg-poc"
ONTOLOGY_ARN="arn:aws:context:${AWS_REGION}::ontology/data"

CTX_JSON="$(aws context create-agent-context \
  --region "${AWS_REGION}" \
  --name "${AGENT_CTX_NAME}" \
  --description "NovaMart PoC Agent Context over Amazon S3 Apache Iceberg tables in ${GLUE_DB}" \
  --connection-mappings "[{\"connectionId\":\"${CONN_ARN}\",\"ontologyMappings\":[{\"ontologyId\":\"${ONTOLOGY_ARN}\"}]}]" \
  --output json)"

AGENT_CTX_ID="$(echo "${CTX_JSON}" | python3 -c 'import sys,json; print(json.load(sys.stdin)["id"])')"
AGENT_CTX_ARN="$(echo "${CTX_JSON}" | python3 -c 'import sys,json; print(json.load(sys.stdin)["arn"])')"

python3 - "${STATE_FILE}" "${AWS_REGION}" "${ACCOUNT_ID}" "${GLUE_DB}" "${CONN_ID}" "${CONN_ARN}" "${AGENT_CTX_ID}" "${AGENT_CTX_ARN}" <<'PY'
import json, os, sys
path, region, account, db, conn_id, conn_arn, ctx_id, ctx_arn = sys.argv[1:9]
data = {}
if os.path.exists(path):
    with open(path, "r", encoding="utf-8") as f:
        data = json.load(f)
data.update({
    "region": region,
    "account_id": account,
    "glue_database": db,
    "connection_id": conn_id,
    "connection_arn": conn_arn,
    "agent_context_id": ctx_id,
    "agent_context_arn": ctx_arn,
})
with open(path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
PY

echo ""
echo "=========================================================================="
echo "AWS Context setup complete!"
echo "  Agent Context ID : ${AGENT_CTX_ID}"
echo "  Agent Context ARN: ${AGENT_CTX_ARN}"
echo "=========================================================================="
