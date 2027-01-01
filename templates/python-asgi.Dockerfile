FROM python:3.13-slim
WORKDIR /app
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 PORT=8080
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt uvicorn
COPY . .
RUN useradd --system --no-create-home app
USER app
EXPOSE 8080
CMD exec uvicorn __APP__ --host 0.0.0.0 --port $PORT
