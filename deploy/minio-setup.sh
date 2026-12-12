#!/usr/bin/env bash
# Creates the profile-photo bucket and a MinIO user that can only use it.
# Runs on the MinIO host; talks to the MinIO container with its own root
# credentials (they never leave the container). The new user's secret comes
# from the environment (S3_SECRET), e.g. piped in over ssh:
#
#   { echo "S3_SECRET='...'"; cat deploy/minio-setup.sh; } | ssh host bash -s
set -euo pipefail
: "${S3_SECRET:?set S3_SECRET}"
CONTAINER=${MINIO_CONTAINER:-mediabase-minio}
BUCKET=${S3_BUCKET:-manmokale-avatars}
S3_USER=${S3_USER:-manmokale}
POLICY="${BUCKET}-rw"

docker exec -i "$CONTAINER" sh -s <<SCRIPT
set -e
mc alias set local http://localhost:9000 "\$MINIO_ROOT_USER" "\$MINIO_ROOT_PASSWORD" >/dev/null
mc mb --ignore-existing local/$BUCKET

# Anyone may GET an object (keys are unguessable); nobody may list the bucket.
cat > /tmp/pub.json <<'JSON'
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"AWS":["*"]},"Action":["s3:GetObject"],"Resource":["arn:aws:s3:::$BUCKET/*"]}]}
JSON
mc anonymous set-json /tmp/pub.json local/$BUCKET

# The backend's user: read/write/delete objects in this bucket only.
cat > /tmp/rw.json <<'JSON'
{"Version":"2012-10-17","Statement":[
 {"Effect":"Allow","Action":["s3:GetBucketLocation","s3:ListBucket"],"Resource":["arn:aws:s3:::$BUCKET"]},
 {"Effect":"Allow","Action":["s3:GetObject","s3:PutObject","s3:DeleteObject"],"Resource":["arn:aws:s3:::$BUCKET/*"]}]}
JSON
mc admin policy create local $POLICY /tmp/rw.json >/dev/null
mc admin user add local $S3_USER '$S3_SECRET' >/dev/null
mc admin policy attach local $POLICY --user $S3_USER >/dev/null 2>&1 || true   # already attached
rm -f /tmp/pub.json /tmp/rw.json
echo "bucket=$BUCKET user=$S3_USER policy=$POLICY: ready"
mc anonymous get local/$BUCKET
SCRIPT
