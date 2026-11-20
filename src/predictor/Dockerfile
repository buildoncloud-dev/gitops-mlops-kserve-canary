# Custom KServe predictor. Build context is the repo root (needs src/common).
ARG PYTHON_IMAGE=python:3.11.9-slim
FROM ${PYTHON_IMAGE}

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

# libgomp1 is required by the scikit-learn wheels.
RUN apt-get update \
 && apt-get install -y --no-install-recommends libgomp1 \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY src/predictor/requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r /app/requirements.txt

COPY src/common /app/common
COPY src/predictor/app.py /app/app.py

RUN useradd --uid 65532 --no-create-home --shell /usr/sbin/nologin app \
 && mkdir -p /tmp/model && chown -R 65532 /tmp/model
USER 65532

EXPOSE 8080
CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8080", "--log-level", "info"]
