"""Step 1, the progression: what the model proposes is checked, what the user types is used as written."""
import sys
from pathlib import Path

import pytest

import harmony
import progression as pg

sys.path.insert(0, str(Path(__file__).parent))
from test_protocol import Backend, backend  # noqa: E402,F401


def test_words_are_a_request_and_chords_are_a_progression():
    assert pg.literal("Dm7 G7 | Cmaj7") == [["Dm7", "G7"], ["Cmaj7"]]
    assert pg.literal("Am F C G") == [["Am"], ["F"], ["C"], ["G"]]
    assert pg.literal("a gentle lullaby") is None and pg.literal("") is None


def test_a_progression_is_cut_or_repeated_to_the_bars():
    assert pg.fit_to([["C"], ["G"]], 5) == [["C"], ["G"], ["C"], ["G"], ["C"]]
    assert pg.fit_to([["C"], ["G"], ["Am"]], 2) == [["C"], ["G"]]
    assert pg.as_text([["Dm7", "G7"], ["Cmaj7"]]) == "Dm7 G7 | Cmaj7"


def test_the_key_is_found_from_the_chords():
    assert pg.infer_key([["Am"], ["F"], ["C"], ["G"]]) == (9, "minor")
    assert pg.infer_key([["Dm7", "G7"], ["Cmaj7"]]) == (0, "major")


@pytest.mark.parametrize("key,symbol,expected", [
    ((0, "major"), "Dm7", "ii7"), ((0, "major"), "G7", "V7"), ((0, "major"), "Bbmaj7", "bVIImaj7"),
    ((0, "major"), "Bdim", "vii°"), ((0, "minor"), "Fm", "iv"), ((0, "minor"), "Abmaj7", "VImaj7"),
])
def test_roman_numerals(key, symbol, expected):
    assert pg.roman(key, symbol) == expected


def test_block_chords_fill_each_bar_and_change_at_the_half_bar():
    notes = pg.voicings([["Dm7", "G7"], ["Cmaj7"]], 4.0)
    assert {round(s, 3) for _p, s, _d in notes} == {0.0, 2.0, 4.0}
    assert max(s + d for _p, s, d in notes) == 8.0
    first = {p % 12 for p, s, _d in notes if s == 0.0}
    assert first <= set(harmony.parse("Dm7").pcs)


def test_proposals_keep_the_readable_distinct_ones_with_their_key(out_dir, monkeypatch):
    monkeypatch.setattr(pg, "ask", lambda llm, msgs, n: '{"key": "D minor", "options": [{"name": "A", "progression": "Dm7 G7 | Cmaj7 | Am7 | D7", "why": "w"},'
                        '{"name": "B", "progression": "Xx9 | Dm", "why": "bad"}, {"name": "C", "progression": "Dm | Bb | F | C", "why": "w"},'
                        '{"name": "D", "progression": "Dm | Bb | F | C", "why": "same"}]}')
    seen = []
    out = pg.propose("calm and hopeful", 4, "4/4", "7B", 3, on_option=seen.append, log=lambda s: None)
    assert [o["progression"] for o in out] == ["Dm7 G7 | Cmaj7 | Am7 | D7", "Dm | Bb | F | C"]
    assert out[0]["key"] == [2, "minor"] and out[0]["bars"][0][0]["roman"] == "i7"
    assert all(Path(o["path"]).exists() for o in out) and seen == out


def test_a_fixed_key_is_kept_whatever_the_model_names(out_dir, monkeypatch):
    monkeypatch.setattr(pg, "ask", lambda *a: '{"key": "G major", "options": [{"name": "A", "progression": "C | F", "why": ""}]}')
    out = pg.propose("x", 2, "4/4", "7B", 1, key=(0, "major"), log=lambda s: None)
    assert out[0]["key"] == [0, "major"]


def test_typed_chords_are_used_as_written_without_the_model(out_dir, monkeypatch):
    monkeypatch.setattr(pg, "ask", lambda *a: pytest.fail("the model must not be asked for chords the user typed"))
    out = pg.propose("Am F C G", 4, "4/4", "7B", 3, log=lambda s: None)
    assert len(out) == 1 and out[0]["progression"] == "Am | F | C | G" and out[0]["key"] == [9, "minor"]


def test_an_answer_with_nothing_readable_is_an_error(out_dir, monkeypatch):
    monkeypatch.setattr(pg, "ask", lambda *a: "sorry, I cannot")
    with pytest.raises(ValueError, match="progression"):
        pg.propose("x", 4, "4/4", "7B", 3, log=lambda s: None)


def test_the_app_asks_for_progressions_and_gets_options_back(backend):
    backend.send(cmd="progressions", prompt="calm and hopeful", bars=4, sig="4/4", count=3, key=[2, "auto"], mode="minor")
    ev = backend.until({"progressions_done", "error"})
    assert ev[-1]["type"] == "progressions_done", ev[-1]
    options = [e for e in ev if e["type"] == "progression"]
    assert [o["progression"] for o in options] == ["Dm7 G7 | Cmaj7 | Am7 | D7", "Dm | Bb | F | C"]
    assert all(Path(o["path"]).exists() and o["tempo"] == 80 and o["key"] == [2, "minor"] for o in options)


def test_typed_chords_win_over_mood_words_sent_with_them(out_dir, monkeypatch):
    monkeypatch.setattr(pg, "ask", lambda *a: pytest.fail("the model must not be asked"))
    out = pg.propose("Mood and style: calm. Am F C G", 4, "4/4", "7B", 3, text="Am F C G", log=lambda s: None)
    assert [o["progression"] for o in out] == ["Am | F | C | G"]
