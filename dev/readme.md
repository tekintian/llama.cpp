


docker run -d -p 8080:8080 \
  -v /srv/llama/models:/models:ro \
  -e MODEL_PATH=/models/xxx.gguf \
  -e CTX_SIZE=4096 \
  your-llama-server:alpine




