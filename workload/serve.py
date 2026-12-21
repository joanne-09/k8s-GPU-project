"""Minimal synthetic ResNet inference service with dynamic GPU batching."""

from __future__ import annotations

import json
import os
import queue
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import torch
import torchvision


MAX_BATCH = int(os.environ.get("MAX_BATCH", "1"))
MAX_WAIT_MS = float(os.environ.get("MAX_WAIT_MS", "0"))
PORT = int(os.environ.get("PORT", "8080"))
if MAX_BATCH < 1 or MAX_WAIT_MS < 0 or not 0 < PORT < 65536:
    raise ValueError("MAX_BATCH must be positive, MAX_WAIT_MS non-negative, and PORT valid")


class InferenceBatcher:
    def __init__(self) -> None:
        if not torch.cuda.is_available():
            raise RuntimeError("CUDA is unavailable")
        torch.manual_seed(0)
        torch.cuda.manual_seed_all(0)
        self.model = torchvision.models.resnet18(weights=None).cuda().eval()
        self.pending: queue.Queue[dict] = queue.Queue()
        self.worker = threading.Thread(target=self._run, daemon=True)
        self.worker.start()

        # Warm the configured shape before advertising readiness.
        with torch.inference_mode():
            for _ in range(10):
                self.model(torch.randn(MAX_BATCH, 3, 224, 224, device="cuda"))
            torch.cuda.synchronize()

    def submit(self) -> dict:
        item = {"event": threading.Event(), "result": None, "error": None}
        self.pending.put(item)
        if not item["event"].wait(timeout=120):
            raise TimeoutError("inference request timed out")
        if item["error"] is not None:
            raise RuntimeError(item["error"])
        return item["result"]

    def _run(self) -> None:
        while True:
            first = self.pending.get()
            batch = [first]
            deadline = time.monotonic() + MAX_WAIT_MS / 1000
            while len(batch) < MAX_BATCH:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    break
                try:
                    batch.append(self.pending.get(timeout=remaining))
                except queue.Empty:
                    break
            try:
                inputs = torch.randn(len(batch), 3, 224, 224, device="cuda")
                with torch.inference_mode():
                    outputs = self.model(inputs)
                torch.cuda.synchronize()
                predictions = outputs.argmax(dim=1).cpu().tolist()
                for item, prediction in zip(batch, predictions):
                    item["result"] = {"prediction": int(prediction), "batch_size": len(batch)}
                    item["event"].set()
            except Exception as exc:  # propagate a request-level error to each waiter
                for item in batch:
                    item["error"] = str(exc)
                    item["event"].set()


service = InferenceBatcher()


class Handler(BaseHTTPRequestHandler):
    def do_GET(self) -> None:
        if self.path != "/health":
            self.send_error(404)
            return
        self._json(200, {"ready": True, "max_batch": MAX_BATCH, "max_wait_ms": MAX_WAIT_MS})

    def do_POST(self) -> None:
        if self.path != "/infer":
            self.send_error(404)
            return
        size = int(self.headers.get("Content-Length", "0"))
        if size > 4096:
            self.send_error(413)
            return
        if size:
            self.rfile.read(size)
        try:
            result = service.submit()
            self._json(200, result)
        except TimeoutError as exc:
            self._json(504, {"error": str(exc)})
        except Exception as exc:
            self._json(500, {"error": str(exc)})

    def _json(self, code: int, payload: dict) -> None:
        data = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, fmt: str, *args) -> None:
        return


if __name__ == "__main__":
    print(f"Ready: max_batch={MAX_BATCH}, max_wait_ms={MAX_WAIT_MS}, port={PORT}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
