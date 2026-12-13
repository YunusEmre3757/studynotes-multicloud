"""StudyNotes API (Azure Functions, Python v2 model).

Runs on Azure. Stores files in AWS S3 and metadata in AWS DynamoDB.
AWS credentials come from Azure Key Vault through Key Vault references,
so the code and the app settings never contain the secret values.
"""
import json
import os
import re
import uuid
from datetime import datetime, timezone

import azure.functions as func
import boto3
from boto3.dynamodb.conditions import Attr
from botocore.config import Config

from auth import AuthError, validate

app = func.FunctionApp(http_auth_level=func.AuthLevel.ANONYMOUS)

REGION = os.environ.get("AWS_REGION", "eu-north-1")
BUCKET = os.environ.get("NOTES_BUCKET", "")
TABLE = os.environ.get("NOTES_TABLE", "")
MAX_BYTES = 5 * 1024 * 1024
ALLOWED = ("application/pdf", "text/plain", "text/markdown", "image/png", "image/jpeg")

# Regional endpoint: presigned URLs signed for the global s3.amazonaws.com host
# get redirected to the regional host and then fail with SignatureDoesNotMatch.
s3 = boto3.client(
    "s3",
    region_name=REGION,
    endpoint_url=f"https://s3.{REGION}.amazonaws.com",
    config=Config(signature_version="s3v4", s3={"addressing_style": "virtual"}),
)
table = boto3.resource("dynamodb", region_name=REGION).Table(TABLE)


def reply(body, status=200):
    return func.HttpResponse(
        json.dumps(body, default=str), status_code=status, mimetype="application/json"
    )


def user_or_error(req: func.HttpRequest):
    try:
        return validate(req.headers.get("Authorization")), None
    except AuthError as exc:
        return None, reply({"error": str(exc)}, 401)


@app.route(route="health", methods=["GET"])
def health(req: func.HttpRequest) -> func.HttpResponse:
    return reply({"status": "ok", "time": datetime.now(timezone.utc).isoformat()})


@app.route(route="notes", methods=["GET"])
def list_notes(req: func.HttpRequest) -> func.HttpResponse:
    claims, err = user_or_error(req)
    if err:
        return err
    course = (req.params.get("course") or "").strip().upper()
    kwargs = {"FilterExpression": Attr("course").eq(course)} if course else {}
    items = table.scan(**kwargs).get("Items", [])
    items.sort(key=lambda n: n.get("created_at", ""), reverse=True)
    for n in items:
        n["mine"] = n.get("owner_id") == claims.get("oid")
    return reply(items)


@app.route(route="notes", methods=["POST"])
def create_note(req: func.HttpRequest) -> func.HttpResponse:
    claims, err = user_or_error(req)
    if err:
        return err
    upload = req.files.get("file")
    title = (req.form.get("title") or "").strip()[:120]
    course = (req.form.get("course") or "").strip().upper()[:20]
    if not upload or not title or not course:
        return reply({"error": "title, course and file are required"}, 400)

    data = upload.read()
    content_type = upload.content_type or "application/octet-stream"
    if len(data) > MAX_BYTES:
        return reply({"error": "file is larger than 5 MB"}, 400)
    if content_type not in ALLOWED:
        return reply({"error": f"type {content_type} is not allowed"}, 400)

    note_id = uuid.uuid4().hex
    file_name = re.sub(r"[^A-Za-z0-9._-]", "_", upload.filename or "note")[:80]
    key = f"notes/{note_id}/{file_name}"
    item = {
        "id": note_id,
        "title": title,
        "course": course,
        "file_name": file_name,
        "s3_key": key,
        "content_type": content_type,
        "status": "pending",
        "owner_id": claims.get("oid"),
        "owner_name": claims.get("name") or claims.get("preferred_username", "?"),
        "created_at": datetime.now(timezone.utc).isoformat(),
    }
    # Write the record first, then the file: the S3 upload triggers the Lambda,
    # which updates this record to "processed".
    table.put_item(Item=item)
    s3.put_object(Bucket=BUCKET, Key=key, Body=data, ContentType=content_type)
    return reply(item, 201)


@app.route(route="notes/{note_id}/download", methods=["GET"])
def download_note(req: func.HttpRequest) -> func.HttpResponse:
    _, err = user_or_error(req)
    if err:
        return err
    item = table.get_item(Key={"id": req.route_params["note_id"]}).get("Item")
    if not item:
        return reply({"error": "not found"}, 404)
    url = s3.generate_presigned_url(
        "get_object",
        Params={
            "Bucket": BUCKET,
            "Key": item["s3_key"],
            "ResponseContentDisposition": f'attachment; filename="{item["file_name"]}"',
        },
        ExpiresIn=300,
    )
    return reply({"url": url})


@app.route(route="notes/{note_id}", methods=["DELETE"])
def delete_note(req: func.HttpRequest) -> func.HttpResponse:
    claims, err = user_or_error(req)
    if err:
        return err
    item = table.get_item(Key={"id": req.route_params["note_id"]}).get("Item")
    if not item:
        return reply({"error": "not found"}, 404)
    if item.get("owner_id") != claims.get("oid"):
        return reply({"error": "only the owner can delete a note"}, 403)
    s3.delete_object(Bucket=BUCKET, Key=item["s3_key"])
    table.delete_item(Key={"id": item["id"]})
    return reply({"deleted": item["id"]})
