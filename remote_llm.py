"""The language models hosted on another computer (the MTPLX router, reached over Tailscale) as melody LLMs.
They speak the OpenAI chat API: one path per model, a bearer key, and a reply whose JSON is in `content` (the
model's thinking comes back separately, in `reasoning_content`).

Where the address and key come from: the MTPLX_BASE and MTPLX_KEY environment variables, else the OpenCode config
the mtplx-client installer writes (~/.config/opencode/opencode.jsonc), so there is nothing to type in twice."""
import json
import os
import re
import time
import urllib.error
import urllib.request

REMOTE_MODELS = {   # dropdown id -> (label, the router's provider id)
    "remote-9b": ("Qwen3.5 9B", "mtplx"),
    "remote-27b": ("Qwen3.8 27B", "mtplx-27b"),
    "remote-35b": ("Qwen3.6 35B-A3B", "mtplx-35b"),
    "remote-inkling": ("Inkling 2 Mini", "mtplx-inkling"),
    "remote-flashnext": ("Qwen3.8 Flash-Next 125B", "mtplx-flashnext"),
}
OPENCODE_CONFIG = "~/.config/opencode/opencode.jsonc"
THINKING_ROOM = 1024        # spare tokens on top of the answer, in case a model thinks anyway (that counts against max_tokens)
RETRIES = 6                 # a 503 means the router is swapping models in (Flash-Next evicts the others): wait and ask again


def is_remote(key):
    return str(key) in REMOTE_MODELS


def settings(key):
    """(chat-completions url, model id, api key) for a dropdown id."""
    pid = REMOTE_MODELS[key][1]
    base, secret = os.environ.get("MTPLX_BASE"), os.environ.get("MTPLX_KEY")
    if base and secret:
        return f"{base.rstrip('/')}/{pid}/v1/chat/completions", _model_id(base, pid, secret), secret
    try:
        with open(os.path.expanduser(OPENCODE_CONFIG)) as f:
            cfg = json.loads(re.sub(r"^\s*//.*$", "", f.read(), flags=re.M))
        p = cfg["providers"][pid]
        return p["settings"]["baseURL"].rstrip("/") + "/chat/completions", next(iter(p["models"])), p["settings"]["apiKey"]
    except (OSError, ValueError, KeyError, StopIteration):
        raise RuntimeError(f"No address and key for {REMOTE_MODELS[key][0]}. Set MTPLX_BASE (https://<host>.ts.net) and "
                           f"MTPLX_KEY, or run the mtplx-client installer so OpenCode's config has them.") from None


def _model_id(base, pid, secret):
    req = urllib.request.Request(f"{base.rstrip('/')}/{pid}/v1/models", headers={"Authorization": f"Bearer {secret}"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)["data"][0]["id"]


class RemoteModel:
    def __init__(self, name):
        self.name = name


def complete(model, msgs, max_tokens=1500, temp=None, top_p=None, timeout=900):
    """One reply for a chat message list. `timeout` is long because requests queue behind other users' on the host."""
    url, mid, secret = settings(model.name)
    body = {"model": mid, "messages": msgs, "max_tokens": min(16384, max_tokens + THINKING_ROOM)}
    if not os.environ.get("MTPLX_THINK"):     # reading a request and writing notes gains little from long reasoning, and it is slow
        body["chat_template_kwargs"] = {"enable_thinking": False}
    if temp is not None:
        body["temperature"] = temp
    if top_p is not None:
        body["top_p"] = top_p
    req = urllib.request.Request(url, data=json.dumps(body).encode(), method="POST",
                                 headers={"Authorization": f"Bearer {secret}", "Content-Type": "application/json",
                                          "x-mtplx-client": "composer"})
    label = REMOTE_MODELS[model.name][0]
    for attempt in range(RETRIES):
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                msg = json.load(r)["choices"][0]
            break
        except urllib.error.HTTPError as e:
            if e.code == 503 and attempt < RETRIES - 1:
                time.sleep(10 * (attempt + 1))
                continue
            raise RuntimeError(f"{label} on the host answered {e.code}" + (" (is the key right?)" if e.code in (401, 403) else "")) from None
        except (urllib.error.URLError, TimeoutError, OSError) as e:
            raise RuntimeError(f"Couldn't reach {label} on the host ({getattr(e, 'reason', e)}). Is Tailscale connected?") from None
    text = re.sub(r"<think>.*?</think>", "", msg["message"].get("content") or "", flags=re.S).strip()
    if not text:
        raise RuntimeError(f"{label} used its whole answer budget thinking and replied with nothing"
                           if msg.get("finish_reason") == "length" else f"{label} replied with nothing")
    return text
