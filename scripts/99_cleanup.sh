#!/usr/bin/env bash
set -euo pipefail

STACK_NAME="${STACK_NAME:-aws-context-iceberg-poc}"
AWS_REGION="${AWS_REGION:-us-east-1}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
STATE_FILE="${SCRIPT_DIR}/.state.json"

echo "=== [Cleanup] Removing PoC resources (stack=${STACK_NAME}, region=${AWS_REGION}) ==="

if [[ -f "${STATE_FILE}" ]]; then
  read_opt() {
    python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d.get(sys.argv[2],''))" "${STATE_FILE}" "$1"
  }

  AGENT_CTX_ID="$(read_opt agent_context_id)"
  CONN_ID="$(read_opt connection_id)"
  GLOSSARY_ID="$(read_opt glossary_id)"
  REF_LINK_ID="$(read_opt reference_link_id)"

  if [[ -n "${AGENT_CTX_ID}" ]]; then
    echo "Deleting Agent Context: ${AGENT_CTX_ID}"
    aws context delete-agent-context --region "${AWS_REGION}" --agent-context-id "${AGENT_CTX_ID}" || true
    sleep 5
  fi

  if [[ -n "${CONN_ID}" ]]; then
    echo "Deleting AWS Context Connection: ${CONN_ID}"
    aws context delete-connection --region "${AWS_REGION}" --connection-id "${CONN_ID}" || true
  fi

  if [[ -n "${REF_LINK_ID}" ]]; then
    echo "Deleting Glue Reference Link asset: ${REF_LINK_ID}"
    aws glue delete-asset --region "${AWS_REGION}" --identifier "${REF_LINK_ID}" || true
  fi

  if [[ -n "${GLOSSARY_ID}" ]]; then
    echo "Deleting Glue Glossary: ${GLOSSARY_ID}"
    aws glue delete-glossary --region "${AWS_REGION}" --identifier "${GLOSSARY_ID}" || true
  fi
fi

BUCKET_NAME="$(aws cloudformation describe-stacks \
  --stack-name "${STACK_NAME}" \
  --region "${AWS_REGION}" \
  --query "Stacks[0].Outputs[?OutputKey=='DataLakeBucketName'].OutputValue" \
  --output text 2>/dev/null || true)"

if [[ -n "${BUCKET_NAME}" && "${BUCKET_NAME}" != "None" ]]; then
  echo "Emptying S3 bucket: s3://${BUCKET_NAME}"
  aws s3 rm "s3://${BUCKET_NAME}" --recursive --region "${AWS_REGION}" || true
fi

echo "Deleting SAM stack: ${STACK_NAME}"
(cd "${ROOT_DIR}" && sam delete --stack-name "${STACK_NAME}" --region "${AWS_REGION}" --no-prompts)

rm -f "${STATE_FILE}"
echo "=== Cleanup complete! ==="
