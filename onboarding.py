"""First-run setup: which language models this Mac can use, and getting them ready.

Three ways to get a melody written, any of which can be skipped: a model downloaded to this Mac (MLX), models hosted on another
computer (the MTPLX router, over Tailscale: an address and a key), and Claude through the `claude` command-line tool. The music
model (the Anticipatory Music Transformer) is separate: extending and accompaniment need it, and it is small."""
import os
import shutil
import threading
from pathlib import Path

import claude_llm
import remote_llm
from config import ANT, LLMS

LOCAL_SIZES = {"3B": "1.8 GB", "7B": "4 GB", "14B": "8 GB", "mistral24": "10 GB"}
LOCAL_LABELS = {"3B": "Qwen 3B (light)", "7B": "Qwen 7B", "14B": "Qwen 14B", "mistral24": "Mistral Small 24B (heavy)"}
MUSIC_SIZES = {"small": "0.5 GB", "medium": "1.3 GB"}


def downloaded(repo):
    """True when the repo's weights are in the local cache (a snapshot with a config and a weights file)."""
    from huggingface_hub import constants
    snaps = Path(constants.HF_HUB_CACHE) / ("models--" + repo.replace("/", "--")) / "snapshots"
    return any((d / "config.json").exists() and (any(d.glob("*.safetensors")) or any(d.glob("*.bin")))
               for d in snaps.glob("*") if d.is_dir())


def status():
    """What is ready, for the Setup window."""
    path = claude_llm.cli_path()
    return {
        "local": [{"key": k, "label": LOCAL_LABELS[k], "repo": LLMS[k], "size": LOCAL_SIZES[k], "downloaded": downloaded(LLMS[k])}
                  for k in ("3B", "7B", "14B", "mistral24")],
        "music": [{"key": s, "label": f"Music model ({s})", "repo": ANT.format(size=s), "size": MUSIC_SIZES[s],
                   "downloaded": downloaded(ANT.format(size=s))} for s in ("small", "medium")],
        "remote": {"configured": bool(os.environ.get("MTPLX_BASE") and os.environ.get("MTPLX_KEY")),
                   "base": os.environ.get("MTPLX_BASE", "")},
        "claude": {"found": bool(path), "path": path or ""},
    }


def configure(env):
    """Settings for this run of the backend (the app keeps them and sends them again at every launch)."""
    for k in ("MTPLX_BASE", "MTPLX_KEY"):
        if k in env:
            if env[k]:
                os.environ[k] = str(env[k]).strip()
            else:
                os.environ.pop(k, None)


def probe_remote(base, key):
    """(ok, message, [model ids that answer]) for a host address and key."""
    import urllib.error
    import urllib.request
    base = (base or "").strip().rstrip("/")
    if not base.startswith(("http://", "https://")):
        return False, "The address should start with https:// (for example https://your-host.ts.net).", []
    up, wrong_key = [], False
    for dropdown, (_label, pid) in remote_llm.REMOTE_MODELS.items():
        req = urllib.request.Request(f"{base}/{pid}/v1/models", headers={"Authorization": f"Bearer {key.strip()}"})
        try:
            with urllib.request.urlopen(req, timeout=15):
                up.append(dropdown)
        except urllib.error.HTTPError as e:
            wrong_key = wrong_key or e.code in (401, 403)
        except (urllib.error.URLError, TimeoutError, OSError) as e:
            return False, f"Couldn't reach the host ({getattr(e, 'reason', e)}). Is Tailscale connected?", []
    if up:
        names = ", ".join(remote_llm.REMOTE_MODELS[k][0] for k in up)
        return True, f"Connected. Available: {names}.", up
    return False, ("The host rejected the key." if wrong_key else "The host answered, but none of the models is running."), []


def claude_check():
    path = claude_llm.cli_path()
    if not path:
        return False, "The `claude` tool wasn't found. Install Claude Code, then run `claude` once in Terminal to sign in."
    return True, f"Found at {path}. If it asks you to sign in, run `claude` once in Terminal."


def _hub_dir(repo):
    from huggingface_hub import constants
    return Path(constants.HF_HUB_CACHE) / ("models--" + repo.replace("/", "--")) / "blobs"


LLM_FILES = ["*.json", "model*.safetensors", "*.py", "tokenizer.model", "*.tiktoken", "*.txt", "*.jsonl"]   # what mlx_lm loads


def download(repo, emit):
    """Download a repo, calling emit(done_bytes, total_bytes) about twice a second. Raises on failure. Language models fetch only
    the files mlx_lm uses."""
    from fnmatch import fnmatch

    from huggingface_hub import HfApi, snapshot_download
    patterns = LLM_FILES if repo in LLMS.values() else None
    files = HfApi().model_info(repo, files_metadata=True).siblings
    total = sum(f.size or 0 for f in files if patterns is None or any(fnmatch(f.rfilename, p) for p in patterns))
    stop = threading.Event()

    def watch():
        blobs = _hub_dir(repo)
        while not stop.is_set():
            emit(sum(f.stat().st_size for f in blobs.glob("*") if f.is_file()) if blobs.exists() else 0, total)
            stop.wait(0.5)

    t = threading.Thread(target=watch, daemon=True)
    t.start()
    try:
        snapshot_download(repo, allow_patterns=patterns)
    finally:
        stop.set()
        t.join()
    emit(total, total)


def disk_free_gb(path="~"):
    return shutil.disk_usage(os.path.expanduser(path)).free / 1e9


__all__ = ["status", "configure", "probe_remote", "claude_check", "download", "disk_free_gb", "downloaded"]
