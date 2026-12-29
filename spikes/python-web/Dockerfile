FROM python:3.14-slim-trixie
RUN pip install --no-cache-dir flask==3.1.* gunicorn==23.*
COPY app.py /app/app.py
WORKDIR /app
USER 10001
ENV HOME=/tmp
CMD ["sh", "-c", "exec gunicorn -w 1 --worker-tmp /dev/shm -b 0.0.0.0:$PORT app:app"]
