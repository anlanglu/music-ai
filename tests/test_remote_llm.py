"""Hosted models (the MTPLX router): the request that is sent, the reply that is read, and the errors that are explained."""
import json
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

import pytest

import claude_llm
import models
import remote_llm
import text2music as t


class Router:
    """A stand-in for the router: records requests, replies from a queue of (status, body)."""
    def __init__(self, replies):
        self.replies, self.seen = list(replies), []
        outer = self

        class H(BaseHTTPRequestHandler):
            def do_POST(self):
                outer.seen.append((self.path, dict(self.headers), json.loads(self.rfile.read(int(self.headers["Content-Length"])))))
                self._send(*outer.replies.pop(0))

            def do_GET(self):
                self._send(200, {"data": [{"id": "the-model"}]})

            def _send(self, code, body):
                data = json.dumps(body).encode()
                self.send_response(code)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def log_message(self, *a):
                pass

        self.server = HTTPServer(("127.0.0.1", 0), H)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.base = f"http://127.0.0.1:{self.server.server_port}"


def reply(content, finish="stop"):
    return 200, {"choices": [{"message": {"role": "assistant", "content": content, "reasoning_content": "hmm"}, "finish_reason": finish}]}


@pytest.fixture
def router(monkeypatch):
    def make(*replies):
        r = Router(replies)
        monkeypatch.setenv("MTPLX_BASE", r.base)
        monkeypatch.setenv("MTPLX_KEY", "mtr_test")
        return r
    yield make


def test_the_dropdown_ids_are_remote_and_the_others_are_not():
    assert remote_llm.is_remote("remote-27b") and not remote_llm.is_remote("7B") and not claude_llm.is_claude("remote-27b")


def test_a_request_goes_to_the_models_path_with_the_key_and_gets_the_content_back(router):
    r = router(reply('{"ok": 1}'))
    model, tok = models._get_llm("remote-27b")
    msgs = tok.apply_chat_template([{"role": "user", "content": "hi"}], add_generation_prompt=True)
    assert t._generate(model, tok, msgs, 700, 0.8, 0.95) == '{"ok": 1}'
    path, headers, body = r.seen[0]
    assert path == "/mtplx-27b/v1/chat/completions" and headers["Authorization"] == "Bearer mtr_test"
    assert body["model"] == "the-model" and body["messages"] == msgs and body["temperature"] == 0.8 and body["top_p"] == 0.95
    assert body["max_tokens"] == 700 + remote_llm.THINKING_ROOM
    assert body["chat_template_kwargs"] == {"enable_thinking": False}, "thinking is off unless MTPLX_THINK is set"


def test_thinking_can_be_turned_back_on(router, monkeypatch):
    r = router(reply("x"))
    monkeypatch.setenv("MTPLX_THINK", "1")
    remote_llm.complete(remote_llm.RemoteModel("remote-27b"), [{"role": "user", "content": "x"}])
    assert "chat_template_kwargs" not in r.seen[0][2]


def test_thinking_left_in_the_content_is_removed(router):
    router(reply("<think>let me see</think>\n{\"ok\": 2}"))
    assert remote_llm.complete(remote_llm.RemoteModel("remote-9b"), [{"role": "user", "content": "x"}]) == '{"ok": 2}'


def test_a_busy_router_is_asked_again(router, monkeypatch):
    monkeypatch.setattr(remote_llm.time, "sleep", lambda s: None)
    r = router((503, {}), (503, {}), reply("done"))
    assert remote_llm.complete(remote_llm.RemoteModel("remote-flashnext"), [{"role": "user", "content": "x"}]) == "done"
    assert len(r.seen) == 3


def test_a_wrong_key_says_so(router):
    router((401, {}))
    with pytest.raises(RuntimeError, match="401.*key"):
        remote_llm.complete(remote_llm.RemoteModel("remote-27b"), [{"role": "user", "content": "x"}])


def test_an_answer_cut_off_while_thinking_is_explained(router):
    router(reply("", finish="length"))
    with pytest.raises(RuntimeError, match="thinking"):
        remote_llm.complete(remote_llm.RemoteModel("remote-27b"), [{"role": "user", "content": "x"}])


def test_an_unreachable_host_mentions_tailscale(monkeypatch):
    monkeypatch.setenv("MTPLX_BASE", "http://127.0.0.1:1")
    monkeypatch.setenv("MTPLX_KEY", "k")
    monkeypatch.setattr(remote_llm, "_model_id", lambda *a: "m")
    with pytest.raises(RuntimeError, match="Tailscale"):
        remote_llm.complete(remote_llm.RemoteModel("remote-27b"), [{"role": "user", "content": "x"}])


def test_without_settings_it_says_what_to_set(monkeypatch, tmp_path):
    monkeypatch.delenv("MTPLX_BASE", raising=False)
    monkeypatch.setattr(remote_llm, "OPENCODE_CONFIG", str(tmp_path / "none.jsonc"))
    with pytest.raises(RuntimeError, match="MTPLX_BASE"):
        remote_llm.settings("remote-27b")


def test_the_address_and_key_can_come_from_the_opencode_config(monkeypatch, tmp_path):
    monkeypatch.delenv("MTPLX_BASE", raising=False)
    cfg = tmp_path / "o.jsonc"
    cfg.write_text('// comment\n{"providers": {"mtplx-35b": {"settings": {"baseURL": "https://h.ts.net/mtplx-35b/v1/", "apiKey": "mtr_x"},'
                   ' "models": {"the-35b": {}}}}}')
    monkeypatch.setattr(remote_llm, "OPENCODE_CONFIG", str(cfg))
    assert remote_llm.settings("remote-35b") == ("https://h.ts.net/mtplx-35b/v1/chat/completions", "the-35b", "mtr_x")
