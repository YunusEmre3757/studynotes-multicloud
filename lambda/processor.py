"""AWS Lambda: runs when a note is uploaded to the private S3 bucket.

Trigger: S3 ObjectCreated event (not HTTP). It reads the uploaded file,
extracts simple metadata and marks the note as "processed" in DynamoDB.
Key format written by the API: notes/<note_id>/<file_name>
"""
import os
import re
import urllib.parse
from datetime import datetime, timezone

import boto3

s3 = boto3.client("s3")
table = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])

PDF_PAGE = re.compile(rb"/Type\s*/Page(?!s)")


def describe(body: bytes, content_type: str) -> dict:
    if body.startswith(b"%PDF"):
        return {"kind": "pdf", "pages": max(1, len(PDF_PAGE.findall(body)))}
    if content_type.startswith("text/"):
        text = body.decode("utf-8", errors="ignore")
        return {"kind": "text", "words": len(text.split())}
    if content_type.startswith("image/"):
        return {"kind": "image"}
    return {"kind": "other"}


def handler(event, context):
    for record in event.get("Records", []):
        bucket = record["s3"]["bucket"]["name"]
        key = urllib.parse.unquote_plus(record["s3"]["object"]["key"])
        parts = key.split("/")
        if len(parts) < 3 or parts[0] != "notes":
            print(f"skip {key}")
            continue
        note_id = parts[1]

        obj = s3.get_object(Bucket=bucket, Key=key)
        body = obj["Body"].read()
        info = describe(body, obj.get("ContentType", ""))

        table.update_item(
            Key={"id": note_id},
            UpdateExpression="SET #s = :s, size_bytes = :b, info = :i, processed_at = :t",
            ExpressionAttributeNames={"#s": "status"},
            ExpressionAttributeValues={
                ":s": "processed",
                ":b": len(body),
                ":i": info,
                ":t": datetime.now(timezone.utc).isoformat(),
            },
        )
        print(f"processed {key}: {info}")
    return {"ok": True}
