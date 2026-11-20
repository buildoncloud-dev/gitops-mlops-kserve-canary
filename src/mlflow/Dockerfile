# MLflow tracking server with the two drivers the upstream image does not
# guarantee: psycopg2 (Postgres backend store) and boto3 (MinIO artifact store).
ARG MLFLOW_IMAGE=ghcr.io/mlflow/mlflow:v2.16.2
FROM ${MLFLOW_IMAGE}

USER root
RUN pip install --no-cache-dir \
      "boto3==1.35.0" \
      "psycopg2-binary==2.9.9"
USER 1000

# Server entrypoint is supplied by docker-compose (explicit flags > env magic).
EXPOSE 5000
