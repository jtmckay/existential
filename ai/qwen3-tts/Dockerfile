# Qwen3-TTS: no published image, so it is built here from its repo at a pinned commit.
FROM docker.io/nvidia/cuda:13.0.2-base-ubuntu24.04
RUN apt-get update && apt-get install -y --no-install-recommends \
        python3 python3-venv python3-dev build-essential git ca-certificates ffmpeg libsndfile1 sox curl \
    && rm -rf /var/lib/apt/lists/*
ARG TORCH_INDEX=https://download.pytorch.org/whl/cu130
# Bump via ./existential.sh run check-versions (QwenLM/Qwen3-TTS has no releases).
ARG QWEN3_TTS_REF=022e286b98fbec7e1e916cb940cdf532cd9f488e
RUN python3 -m venv /venv \
    && /venv/bin/pip install --no-cache-dir torch torchaudio --index-url "$TORCH_INDEX" \
    && /venv/bin/pip install --no-cache-dir "git+https://github.com/QwenLM/Qwen3-TTS.git@${QWEN3_TTS_REF}"
ENV PATH=/venv/bin:$PATH HF_HOME=/root/.cache/huggingface
EXPOSE 8000
# Without FlashAttention 2 in the image, --no-flash-attn.
CMD ["qwen-tts-demo", "Qwen/Qwen3-TTS-12Hz-1.7B-VoiceDesign", "--device", "cuda:0", "--dtype", "bfloat16", \
     "--no-flash-attn", "--ip", "0.0.0.0", "--port", "8000"]
