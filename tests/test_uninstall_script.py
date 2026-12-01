"""The uninstaller script that ships on the disk image, run against a pretend home folder with the system commands stubbed."""
import subprocess
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parent.parent / "MusicAI" / "Uninstall Composer.command"


@pytest.fixture
def mac(tmp_path):
    (tmp_path / "bin").mkdir()
    for cmd, code in [("osascript", 1), ("defaults", 0), ("security", 0), ("pluginkit", 0), ("pkgutil", 1)]:
        stub = tmp_path / "bin" / cmd
        stub.write_text(f'#!/bin/sh\necho "{cmd} $@" >> "{tmp_path}/calls"\nexit {code}\n')
        stub.chmod(0o755)
    home = tmp_path / "home"
    for d in ("Library/Application Support/Composer/huggingface", "Library/Logs/Composer", "Music/Composer/song"):
        (home / d).mkdir(parents=True)
    (home / "Library/Application Support/Composer/huggingface/w").write_text("x")
    (home / "Music/Composer/song/a.mid").write_text("m")
    app = tmp_path / "Applications" / "Composer.app" / "Contents" / "PlugIns" / "ComposerAU.appex"
    app.mkdir(parents=True)
    return tmp_path


def run(mac, *flags):
    env = {"HOME": str(mac / "home"), "PATH": f"{mac}/bin:/usr/bin:/bin", "COMPOSER_APP": str(mac / "Applications" / "Composer.app")}
    return subprocess.run(["/bin/zsh", str(SCRIPT), *flags], env=env, capture_output=True, text=True, timeout=60)


def test_it_removes_the_app_and_what_it_downloaded_but_keeps_the_sessions(mac):
    r = run(mac, "--yes")
    assert r.returncode == 0 and "was uninstalled" in r.stdout
    assert not (mac / "Applications" / "Composer.app").exists()
    assert not (mac / "home/Library/Application Support/Composer").exists() and not (mac / "home/Library/Logs/Composer").exists()
    assert (mac / "home/Music/Composer/song/a.mid").exists(), "the user's music is only deleted when they say so"
    calls = (mac / "calls").read_text()
    assert "defaults delete local.musicai.texttomusic" in calls and "security delete-generic-password -s Composer" in calls
    assert "pluginkit -r" in calls


def test_it_deletes_the_sessions_when_asked_and_can_run_twice(mac):
    run(mac, "--yes")
    r = run(mac, "--yes", "--delete-sessions")
    assert r.returncode == 0 and not (mac / "home/Music/Composer").exists()


def test_answering_no_changes_nothing(mac):
    env = {"HOME": str(mac / "home"), "PATH": f"{mac}/bin:/usr/bin:/bin", "COMPOSER_APP": str(mac / "Applications" / "Composer.app")}
    r = subprocess.run(["/bin/zsh", str(SCRIPT)], env=env, input="n\n", capture_output=True, text=True, timeout=60)
    assert "Nothing was changed" in r.stdout and (mac / "Applications" / "Composer.app").exists()
