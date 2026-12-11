"""GLiNER2.5-Decide over HTTP.

POST /classify  {"text": "...", "labels": {"name": "description", ...}}
             -> {"label": "name", "confidence": 0.87}
GET  /health    -> {"status": "ok", "model": "..."} once the model is loaded

One request at a time; a decision takes well under a second on CPU.
"""
import json
import os
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

try:
    from gliner2 import AutoExtractor
except ImportError:  # older gliner2 releases name the loader GLiNER2
    from gliner2 import GLiNER2 as AutoExtractor

MODEL_ID = os.environ.get("GLINER_MODEL", "fastino/GLiNER2.5-Decide")
PORT = int(os.environ.get("PORT", "8090"))
model = AutoExtractor.from_pretrained(MODEL_ID)
lock = threading.Lock()


def classify(text, labels):
    if isinstance(labels, list):
        labels = {name: name for name in labels}
    if not text.strip() or len(labels) < 2:
        raise ValueError("need non-empty text and at least two labels")
    with lock:
        result = model.classify_text(
            text, {"decision": {"labels": labels}}, include_confidence=True
        )
    pick = result["decision"]
    if isinstance(pick, dict):
        return {"label": pick["label"], "confidence": float(pick["confidence"])}
    return {"label": pick, "confidence": None}


class Handler(BaseHTTPRequestHandler):
    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/health":
            self.reply(200, {"status": "ok", "model": MODEL_ID})
        else:
            self.reply(404, {"error": "not found"})

    def do_POST(self):
        if self.path != "/classify":
            return self.reply(404, {"error": "not found"})
        try:
            req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            self.reply(200, classify(req["text"], req["labels"]))
        except (KeyError, TypeError, ValueError) as e:
            self.reply(400, {"error": str(e)})


if __name__ == "__main__":
    print(f"{MODEL_ID} loaded; listening on :{PORT}")
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
