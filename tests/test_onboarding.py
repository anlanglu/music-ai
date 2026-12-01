"""First-run setup: what is ready, trying a host, saving settings, downloading."""
import sys
from pathlib import Path

import pytest

import onboarding
from config import ANT, LLMS

sys.path.insert(0, str(Path(__file__).parent))
from test_protocol import Backend, backend  # noqa: E402,F401
from test_remote_llm import Router  # noqa: E402


def fake_cache(root, repo, files):
    snap = root / ("models--" + repo.replace("/", "--")) / "snapshots" / "abc"
    snap.mkdir(parents=True)
    for f in files:
        (snap / f).write_text("x")


@pytest.fixture
def hub(tmp_path, monkeypatch):
    from huggingface_hub import constants
    monkeypatch.setattr(constants, "HF_HUB_CACHE", str(tmp_path))
    return tmp_path


def test_a_model_counts_as_downloaded_when_its_weights_are_cached(hub):
    assert not onboarding.downloaded(LLMS["7B"])
    fake_cache(hub, LLMS["7B"], ["config.json"])
    assert not onboarding.downloaded(LLMS["7B"]), "a config with no weights is not a model"
    fake_cache(hub, LLMS["3B"], ["config.json", "model.safetensors"])
    assert onboarding.downloaded(LLMS["3B"])


def test_status_lists_every_model_and_what_is_set(hub, monkeypatch):
    monkeypatch.delenv("MTPLX_BASE", raising=False)
    monkeypatch.setattr(onboarding.claude_llm, "cli_path", lambda: None)
    s = onboarding.status()
    assert [m["key"] for m in s["local"]] == ["3B", "7B", "14B", "mistral24"] and not any(m["downloaded"] for m in s["local"])
    assert s["music"][0]["repo"] == ANT.format(size="small") and not s["remote"]["configured"] and not s["claude"]["found"]


def test_settings_from_the_app_reach_the_remote_models(monkeypatch):
    import os

    import remote_llm
    monkeypatch.setattr(os, "environ", dict(os.environ))          # what configure sets must not leak into other tests
    monkeypatch.setattr(remote_llm, "_model_id", lambda *a: "the-model")
    onboarding.configure({"MTPLX_BASE": " https://h.ts.net ", "MTPLX_KEY": "mtr_x"})
    assert remote_llm.settings("remote-27b")[0] == "https://h.ts.net/mtplx-27b/v1/chat/completions"
    onboarding.configure({"MTPLX_KEY": ""})
    assert "MTPLX_KEY" not in os.environ


def test_a_working_host_lists_its_models(monkeypatch):
    r = Router([])
    ok, message, up = onboarding.probe_remote(r.base, "mtr_x")
    assert ok and "remote-27b" in up and "Connected" in message


def test_a_bad_address_or_unreachable_host_is_explained():
    assert not onboarding.probe_remote("nonsense", "k")[0]
    ok, message, _ = onboarding.probe_remote("http://127.0.0.1:1", "k")
    assert not ok and "Tailscale" in message


def test_a_rejected_key_is_not_called_a_missing_host(monkeypatch):
    import urllib.error

    def refuse(req, timeout=0):
        raise urllib.error.HTTPError(req.full_url, 401, "no", {}, None)
    monkeypatch.setattr("urllib.request.urlopen", refuse)
    ok, message, _ = onboarding.probe_remote("https://h.ts.net", "bad")
    assert not ok and "rejected the key" in message


def test_downloading_reports_progress_and_finishes(hub, monkeypatch):
    import huggingface_hub

    class F:
        def __init__(self, name, size):
            self.rfilename, self.size = name, size
    info = type("I", (), {"siblings": [F("config.json", 10), F("model.safetensors", 90), F("README.md", 5000)]})()
    monkeypatch.setattr(huggingface_hub.HfApi, "model_info", lambda self, repo, files_metadata=False: info)
    monkeypatch.setattr(huggingface_hub, "snapshot_download", lambda repo, allow_patterns=None: seen_patterns.append(allow_patterns))
    seen_patterns, ticks = [], []
    onboarding.download(LLMS["7B"], lambda done, total: ticks.append((done, total)))
    assert ticks[-1] == (100, 100), "the total counts only the files that are fetched (the README is not)"
    assert seen_patterns == [onboarding.LLM_FILES]


def test_the_app_can_ask_for_status_and_try_a_host(backend):
    backend.send(cmd="setup_status")
    ev = backend.until({"setup_status", "error"})[-1]
    assert ev["type"] == "setup_status" and {"local", "music", "remote", "claude"} <= set(ev["data"]) and ev["free_gb"] > 0
    backend.send(cmd="setup_test", item="remote", base="nonsense", key="k")
    ev = backend.until({"setup_result", "error"})[-1]
    assert ev["type"] == "setup_result" and ev["item"] == "remote" and not ev["ok"]
    backend.send(cmd="setup_download", repo="someone/else")
    assert backend.until({"error", "setup_result"})[-1]["type"] == "error"      # only the models Composer uses
