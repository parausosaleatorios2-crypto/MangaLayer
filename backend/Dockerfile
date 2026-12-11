# CPU image: full API + classical engine (works on any server, no GPU needed)
FROM python:3.12-slim
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 MANGALAYER_DATA_DIR=/data
RUN useradd -m -u 10001 app && mkdir /data && chown app /data
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY mangalayer ./mangalayer
USER app
EXPOSE 8000
CMD ["uvicorn", "mangalayer.api:app", "--host", "0.0.0.0", "--port", "8000", "--proxy-headers"]
