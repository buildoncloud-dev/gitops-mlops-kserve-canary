# Feast online-store service. Build context is the repo root.
# Requires src/feature_repo/registry.db (created by `feast apply`, see scripts/seed.sh).
ARG PYTHON_IMAGE=python:3.11.9-slim
FROM ${PYTHON_IMAGE}

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    FEAST_USAGE=False \
    FEAST_TELEMETRY=False \
    HOME=/tmp

WORKDIR /app
COPY src/feature_service/requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r /app/requirements.txt

COPY src/common /app/common
COPY src/feature_repo /app/feature_repo
COPY src/feature_service/app.py /app/app.py
# The in-cluster feature repo points Redis at the EndpointSlice bridge.
RUN cp /app/feature_repo/feature_store.k8s.yaml /app/feature_repo/feature_store.yaml \
 && test -s /app/feature_repo/registry.db

RUN useradd --uid 65532 --no-create-home --shell /usr/sbin/nologin app && chown -R 65532 /app
USER 65532

EXPOSE 8080
CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8080", "--log-level", "info", "--app-dir", "/app"]
