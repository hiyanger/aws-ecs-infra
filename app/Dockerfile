FROM python:3.14.11-slim-trixie

ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
WORKDIR /app

# AuroraへのTLS接続で、サーバー証明書の検証に使う
ADD --chmod=644 https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem ./global-bundle.pem

COPY requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt

COPY main.py index.html ./

USER 65534:65534
EXPOSE 8080
CMD ["python", "main.py"]
