#!/bin/bash
# LocalStack ready-hook: create the buckets the platform expects.
# Runs inside the LocalStack container; awslocal is preinstalled.
set -euo pipefail
awslocal s3 mb s3://mlflow 2>/dev/null || true
awslocal s3 mb s3://feast 2>/dev/null || true
awslocal s3 ls
