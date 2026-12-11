FROM docker.io/library/python:3.12-slim
RUN pip install --no-cache-dir torch --index-url https://download.pytorch.org/whl/cpu \
 && pip install --no-cache-dir "gliner2[local,train]" sentencepiece protobuf \
 && python -c "import gliner2.inference.engine, gliner2.auto"
WORKDIR /app
COPY server.py .
EXPOSE 8090
CMD ["python", "-u", "server.py"]