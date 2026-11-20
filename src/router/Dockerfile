# Canary front door + shadow mirror. Build context is the repo root.
ARG PYTHON_IMAGE=python:3.11.9-slim
FROM ${PYTHON_IMAGE}

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PYTHONPATH=/app

WORKDIR /app
COPY src/router/requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r /app/requirements.txt

COPY src/common /app/common
COPY src/router/app.py /app/app.py

RUN useradd --uid 65532 --no-create-home --shell /usr/sbin/nologin app \
 && mkdir -p /var/log/shadow && chown -R 65532 /var/log/shadow
USER 65532

EXPOSE 8080
CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8080", "--log-level", "info"]
