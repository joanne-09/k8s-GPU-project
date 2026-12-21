# Same torch/torchvision/cuDNN as the host conda env, so bare metal vs container differs only by containerization.
FROM docker.io/pytorch/pytorch:2.10.0-cuda12.8-cudnn9-runtime
WORKDIR /app
COPY bench.py .
COPY serve.py .
ENTRYPOINT ["python", "-u", "bench.py"]
