FROM python:3.15-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    DATA_DIR=/data

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app ./app
COPY admin ./admin
COPY migrations ./migrations
COPY alembic.ini .

# Kör inte som root
RUN useradd --system --uid 10001 korg && mkdir -p /data && chown korg /data
USER korg

EXPOSE 8000
# --proxy-headers: rätt klient-IP bakom en omvänd proxy (sätt FORWARDED_ALLOW_IPS till proxyns IP)
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--proxy-headers"]
