FROM python:3.12-slim
ENV PYTHONDONTWRITEBYTECODE=1
ENV PYTHONUNBUFFERED=1
WORKDIR /app
COPY requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt
COPY main.py migrate_flycorex.py ./
COPY assets ./assets
USER 10001:10001
CMD ["python", "-u", "main.py"]
