import json
import os
import time
import boto3

athena = boto3.client("athena")
s3 = boto3.client("s3")

DATA_BUCKET = os.environ["DATA_BUCKET"]
GLUE_DATABASE = os.environ["GLUE_DATABASE"]
ATHENA_WORKGROUP = os.environ["ATHENA_WORKGROUP"]


def run_athena_query(sql: str) -> str:
    resp = athena.start_query_execution(
        QueryString=sql,
        QueryExecutionContext={"Database": GLUE_DATABASE},
        WorkGroup=ATHENA_WORKGROUP,
    )
    qid = resp["QueryExecutionId"]

    while True:
        status_resp = athena.get_query_execution(QueryExecutionId=qid)
        state = status_resp["QueryExecution"]["Status"]["State"]
        if state == "SUCCEEDED":
            return qid
        if state in ("FAILED", "CANCELLED"):
            reason = status_resp["QueryExecution"]["Status"].get(
                "StateChangeReason", "Unknown error"
            )
            raise RuntimeError(f"Athena query {qid} {state}: {reason}\nSQL:\n{sql}")
        time.sleep(1.5)


def delete_s3_prefix(bucket: str, prefix: str) -> int:
    paginator = s3.get_paginator("list_objects_v2")
    deleted = 0
    for page in paginator.paginate(Bucket=bucket, Prefix=prefix):
        contents = page.get("Contents", [])
        if not contents:
            continue
        s3.delete_objects(
            Bucket=bucket,
            Delete={"Objects": [{"Key": obj["Key"]} for obj in contents]},
        )
        deleted += len(contents)
    return deleted


def lambda_handler(event, context):
    tables = ["raw_ord_tx", "cust_mst", "ord_summary_legacy"]

    # 1. Drop existing tables and clean warehouse prefixes for idempotency
    for table in tables:
        run_athena_query(f"DROP TABLE IF EXISTS {GLUE_DATABASE}.{table}")
        delete_s3_prefix(DATA_BUCKET, f"warehouse/{table}/")

    # 2. Create Apache Iceberg tables on Amazon S3
    #    Note: All column names are lowercase snake_case so Glue catalog schema
    #    and Parquet column names match identically (required by AWS Context).
    ddl_statements = [
        f"""
        CREATE TABLE {GLUE_DATABASE}.raw_ord_tx (
            tx_id string,
            ord_id string,
            cust_no string,
            prd_cd string,
            ord_dt date,
            sts_cd string,
            amt_gross double,
            disc_amt double,
            chnl_cd string
        )
        LOCATION 's3://{DATA_BUCKET}/warehouse/raw_ord_tx/'
        TBLPROPERTIES (
            'table_type' = 'ICEBERG',
            'format' = 'parquet'
        )
        """,
        f"""
        CREATE TABLE {GLUE_DATABASE}.cust_mst (
            cust_no string,
            cust_nm string,
            email_addr string,
            seg_cd string,
            last_login_dt date,
            signup_dt date,
            region_cd string,
            is_emp boolean
        )
        LOCATION 's3://{DATA_BUCKET}/warehouse/cust_mst/'
        TBLPROPERTIES (
            'table_type' = 'ICEBERG',
            'format' = 'parquet'
        )
        """,
        f"""
        CREATE TABLE {GLUE_DATABASE}.ord_summary_legacy (
            ord_month string,
            total_sales double,
            order_cnt bigint
        )
        LOCATION 's3://{DATA_BUCKET}/warehouse/ord_summary_legacy/'
        TBLPROPERTIES (
            'table_type' = 'ICEBERG',
            'format' = 'parquet'
        )
        """,
    ]

    for ddl in ddl_statements:
        run_athena_query(ddl)

    # 3. Insert PoC sample rows designed to demonstrate business metadata & context impact
    insert_statements = [
        f"""
        INSERT INTO {GLUE_DATABASE}.cust_mst VALUES
            ('C001', '佐藤 健太', 'k.sato@example.com', 'G', DATE '2026-11-28', DATE '2025-01-10', 'KNT', false),
            ('C002', '鈴木 美咲', 'm.suzuki@example.com', 'G', DATE '2026-11-25', DATE '2025-03-15', 'KNS', false),
            ('C003', '高橋 翔太', 's.takahashi@example.com', 'S', DATE '2026-11-20', DATE '2025-06-01', 'KNT', false),
            ('C004', '田中 優衣', 'y.tanaka@example.com', 'S', DATE '2026-11-18', DATE '2025-08-20', 'KNS', false),
            ('C005', '伊藤 大輔', 'd.ito@example.com', 'B', DATE '2026-11-10', DATE '2025-10-05', 'OTH', false),
            ('C006', '渡辺 彩香', 'a.watanabe@example.com', 'B', DATE '2026-11-29', DATE '2026-01-12', 'KNT', false),
            ('C007', '山本 陸', 'r.yamamoto@example.com', 'S', DATE '2026-09-15', DATE '2025-04-01', 'KNT', false),
            ('C008', '中村 結衣', 'y.nakamura@example.com', 'B', DATE '2026-10-10', DATE '2025-11-20', 'KNS', false),
            ('C009', '小林 誠', 'm.kobayashi@novamart.internal', 'G', DATE '2026-11-30', DATE '2024-04-01', 'KNT', true),
            ('C010', '加藤 テスト', 'test.kato@novamart.internal', 'G', DATE '2026-11-29', DATE '2024-04-01', 'KNT', true)
        """,
        f"""
        INSERT INTO {GLUE_DATABASE}.raw_ord_tx VALUES
            ('TX001', 'ORD-101', 'C001', 'P-A01', DATE '2026-11-02', '02', 121000.0, 11000.0, 'EC'),
            ('TX002', 'ORD-101', 'C001', 'P-A02', DATE '2026-11-02', '02',  55000.0,     0.0, 'EC'),
            ('TX003', 'ORD-102', 'C001', 'P-B01', DATE '2026-11-15', '01',  88000.0,     0.0, 'B2B'),
            ('TX004', 'ORD-103', 'C002', 'P-A01', DATE '2026-11-05', '02', 165000.0, 11000.0, 'B2B'),
            ('TX005', 'ORD-103', 'C002', 'P-C01', DATE '2026-11-05', '02',  33000.0,     0.0, 'B2B'),
            ('TX006', 'ORD-104', 'C003', 'P-B01', DATE '2026-11-08', '02',  77000.0, 11000.0, 'EC'),
            ('TX007', 'ORD-105', 'C004', 'P-C01', DATE '2026-11-12', '01',  44000.0,     0.0, 'EC'),
            ('TX008', 'ORD-106', 'C007', 'P-A02', DATE '2026-11-18', '02',  55000.0,     0.0, 'EC'),
            ('TX009', 'ORD-107', 'C005', 'P-A01', DATE '2026-11-10', '09', 220000.0,     0.0, 'EC'),
            ('TX010', 'ORD-108', 'C002', 'P-B01', DATE '2026-11-20', '09', 110000.0,     0.0, 'B2B'),
            ('TX011', 'ORD-109', 'C009', 'P-A01', DATE '2026-11-03', '02', 330000.0,     0.0, 'INT'),
            ('TX012', 'ORD-110', 'C009', 'P-B01', DATE '2026-11-22', '02', 110000.0,     0.0, 'INT'),
            ('TX013', 'ORD-111', 'C010', 'P-A01', DATE '2026-11-25', '99', 990000.0,     0.0, 'EC'),
            ('TX014', 'ORD-112', 'C003', 'P-C01', DATE '2026-10-20', '02',  66000.0,     0.0, 'EC'),
            ('TX015', 'ORD-113', 'C004', 'P-A02', DATE '2026-10-25', '02',  99000.0,     0.0, 'B2B')
        """,
        f"""
        INSERT INTO {GLUE_DATABASE}.ord_summary_legacy VALUES
            ('2026-10',  480000.0,  5),
            ('2026-11', 1250000.0, 13)
        """,
    ]

    for stmt in insert_statements:
        run_athena_query(stmt)

    result = {
        "status": "SUCCEEDED",
        "database": GLUE_DATABASE,
        "bucket": DATA_BUCKET,
        "tables_seeded": tables,
    }
    print(json.dumps(result, ensure_ascii=False))
    return result
