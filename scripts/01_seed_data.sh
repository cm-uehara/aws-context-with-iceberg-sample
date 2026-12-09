#!/usr/bin/env bash
set -euo pipefail

STACK_NAME="${STACK_NAME:-aws-context-iceberg-poc}"
AWS_REGION="${AWS_REGION:-us-east-1}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

echo "=== [Step 1] Fetch SAM stack outputs (stack=${STACK_NAME}, region=${AWS_REGION}) ==="
get_output() {
  local key="$1"
  aws cloudformation describe-stacks \
    --stack-name "${STACK_NAME}" \
    --region "${AWS_REGION}" \
    --query "Stacks[0].Outputs[?OutputKey=='${key}'].OutputValue" \
    --output text
}

BUCKET_NAME="$(get_output DataLakeBucketName)"
SEED_FN="$(get_output SeedIcebergFunctionName)"
GLUE_DB="$(get_output GlueDatabaseName)"

if [[ -z "${BUCKET_NAME}" || "${BUCKET_NAME}" == "None" ]]; then
  echo "ERROR: Stack '${STACK_NAME}' not found in ${AWS_REGION}. Run 'sam build && sam deploy' first." >&2
  exit 1
fi

echo "DataLakeBucket: ${BUCKET_NAME}"
echo "GlueDatabase:   ${GLUE_DB}"
echo "SeedFunction:   ${SEED_FN}"

echo ""
echo "=== [Step 2] Upload business rules guide Markdown to S3 ==="
aws s3 cp \
  "${ROOT_DIR}/guides/novamart-business-rules.md" \
  "s3://${BUCKET_NAME}/guides/novamart-business-rules.md" \
  --region "${AWS_REGION}"

echo ""
echo "=== [Step 3] Invoke SeedIcebergFunction to create Iceberg tables & sample rows ==="
OUT_FILE="$(mktemp)"
trap 'rm -f "${OUT_FILE}"' EXIT

aws lambda invoke \
  --function-name "${SEED_FN}" \
  --region "${AWS_REGION}" \
  --payload '{}' \
  --cli-binary-format raw-in-base64-out \
  "${OUT_FILE}" >/dev/null

cat "${OUT_FILE}"
echo ""

if grep -q '"errorMessage"' "${OUT_FILE}"; then
  echo "ERROR: SeedIcebergFunction failed. Check CloudWatch Logs for details." >&2
  exit 1
fi

echo ""
echo "=== Done! Iceberg tables seeded in ${GLUE_DB} on s3://${BUCKET_NAME}/warehouse/ ==="
