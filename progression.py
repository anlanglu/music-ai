"""Step 1, the chord progression: proposed by the language model from a mood, a key and a mode, or written by the user.

The model suggests; the code checks. Every chord it names is read by `harmony.parse` (a chord that can't be read is
dropped), each progression is cut or repeated to the number of bars asked for, and the chords' notes are checked against
the key. What the user types is used as it is when it is a progression, and is a request to the model when it is words.
"""
import time

import harmony
import keys
import midifiles
import plan
from config import bar_beats
from llmjson import extract_json

NUMERALS = ["I", "bII", "II", "bIII", "III", "IV", "#IV", "V", "bVI", "VI", "bVII", "VII"]
SYSTEM = """You are a harmony teacher helping a songwriter choose a chord progression. Reply with ONLY a JSON object, no prose:
{"reading": "<one sentence: what you understood the request to ask for (mood, style, era) and the harmonic ideas you chose>",
 "key": "<tonic> <mode>, e.g. D minor or G lydian",
 "options": [{"name": "<two to four words>", "progression": "<the chords>", "why": "<one sentence: what the progression does and why it fits>"}]}
Write chords as Dm7, Cmaj7, G7, Bbm7b5, F#dim7, Csus4, Fadd9, C/E. Separate bars with |, and put at most two chords in a bar
(a change at the half bar), for example: Dm7 G7 | Cmaj7 | Am7 D7. Every progression must have exactly the number of bars asked for.
Make the options clearly different from each other in shape and feel, not the same chords moved to another key. Keep to chords
of the key unless the mood calls for borrowed chords, and say so in "why"."""


def ask(llm, msgs, max_tokens):
    """The model's raw reply to a chat message list (a function of its own so tests can answer without a model)."""
    from models import _generate, _get_llm
    model, tok = _get_llm(llm)
    return _generate(model, tok, tok.apply_chat_template(msgs, add_generation_prompt=True, tokenize=False), max_tokens, 0.8, 0.95)


def literal(text):
    """The progression the text is, as [[chord, ...] per bar], or None when it is words (every word must be a chord)."""
    text = (text or "").strip()
    if not text:
        return None
    try:
        return harmony.parse_progression(text) or None
    except ValueError:
        return None


def fit_to(bars, n):
    """The progression cut or repeated from the start to fill `n` bars."""
    return [list(bars[i % len(bars)]) for i in range(n)] if bars else []


def as_text(bars):
    return " | ".join(" ".join(b) for b in bars)


def infer_key(bars):
    """The (tonic, mode) in whose scale most of the chords' notes sit; ties go to the key that starts on the first chord."""
    first = harmony.parse(bars[0][0]).root
    best = None
    for tonic in range(12):
        for mode in ("major", "minor"):
            scale = keys.scale_pcs((tonic, mode))
            miss = sum(len(harmony.fit(harmony.parse(c), scale)) for b in bars for c in b)
            rank = (miss, 0 if tonic == first else 1, 0 if mode == "minor" and tonic == first else 1)
            if best is None or rank < best[0]:
                best = (rank, (tonic, mode))
    return best[1]


def roman(key, symbol):
    """'Dm7' in C major -> 'ii7': the chord's place in the key (lower case for a minor third)."""
    chord = harmony.parse(symbol)
    rel = (chord.root - key[0]) % 12
    scale = plan.MODES.get(key[1], plan.DEG_MAJOR)
    name = NUMERALS[rel]
    if rel in scale:                       # a note of the key's own scale: named by its degree, with no b or #
        name = ["I", "II", "III", "IV", "V", "VI", "VII"][scale.index(rel)]
    minor = chord.intervals[1] == 3
    name = name.lower() if minor else name
    if minor and len(chord.intervals) > 2 and chord.intervals[2] == 6:
        name += "°"
    rest = symbol[2 if len(symbol) > 1 and symbol[1] in "#b♯♭" else 1:]
    for m in ("min", "mi", "m", "-") if minor else ():
        if rest.startswith(m) and not rest.startswith("maj"):
            rest = rest[len(m):]
            break
    if name.endswith("°"):
        rest = rest.removeprefix("dim").removeprefix("o").removeprefix("°")
    return name + rest.split("/")[0]


def voicings(bars, bar_len):
    """Block chords as [(pitch, start_beat, duration)]: a bass note and upper notes kept close to the chord before."""
    notes, prev = [], None
    for i, bar in enumerate(bars):
        each = bar_len / len(bar)
        for j, symbol in enumerate(bar):
            chord = harmony.parse(symbol)
            start = i * bar_len + j * each
            bass = 36 + (chord.bass if chord.bass is not None else chord.root) % 12
            upper = []
            for k, pc in enumerate(chord.pcs[:4]):
                target = prev[k] if prev and k < len(prev) else 60 + 4 * k
                upper.append(min((p for p in range(52, 82) if p % 12 == pc), key=lambda p: (abs(p - target), p)))
            upper.sort()
            prev = upper
            notes.extend((p, start, each) for p in [bass] + upper)
    return notes


def option_for(index, name, why, bars, key, sig):
    scale = keys.scale_pcs(key)
    return {"index": index, "name": name, "why": why, "key": list(key), "key_label": keys.key_label(key),
            "progression": as_text(bars),
            "bars": [[{"symbol": s, "roman": roman(key, s), "notes": harmony.parse(s).notes(), "outside": harmony.fit(harmony.parse(s), scale),
                       "remark": harmony.parse(s).remark} for s in b] for b in bars], "sig": sig}


def propose(prompt, bars, sig, llm, count, key=None, mode=None, bpm=80, log=print, on_option=None, text=None, before=None, scope="motif"):
    """Progression options for a request: the text itself when it is a progression, else what the model proposes.
    `text` is what the user typed on its own (the mood chips are only in `prompt`); chords are looked for in it.
    `before` is the chords the piece already has ([[chord, ...] per bar]): then these are the chords for the bars after them, and the
    audition plays both. `key` is (tonic, mode) when the user fixed it; `mode` alone fixes the mode and leaves the model the tonic.
    Each option is written to the session as block chords, and `on_option(info)` is told with {"path", ...}."""
    import sessions
    folder = sessions.ensure_session(prompt)
    stamp = time.strftime("%H%M%S")
    found = []        # (name, why, bars, key)
    typed = literal(prompt if text is None else text)
    if typed:
        shaped = fit_to(typed, bars) if len(typed) < bars else typed
        found.append(("Your progression", "As you wrote it.", shaped, key or infer_key(shaped)))
        log(f"  ▸ Your chords are used as written: {as_text(shaped)}")
    else:
        scale_line = (f"Key: {keys.key_label(key)} (scale: {keys.scale_names(key)}). Use this key." if key else
                      f"Choose a {mode} key that suits the mood." if mode else "Choose the key and mode that suit the mood.")
        user = (f"Request: {prompt.strip() or 'a pleasant, usable progression'}\n{scale_line}\n"
                f"Time signature {sig}. Each progression has exactly {bars} bars. Give {count} different options.")
        if before:
            user += (f"\nThe piece already has these {len(before)} bars of chords: {as_text(before)}.\nWrite the {bars} bars that come NEXT: "
                     f"continue them, so the new bars follow on from the last chord and belong to the same piece. Reply with the new bars only.")
        seen = set()
        for attempt in range(2):
            raw = ask(llm, [{"role": "system", "content": SYSTEM}, {"role": "user", "content": user}], 900 + 250 * count)
            data = extract_json(raw, "options")
            if data is None or not isinstance(data["options"], list):
                log("  ▸ The model's answer could not be read; asking again." if attempt == 0 else "  ▸ The model's answer could not be read.")
                continue
            if attempt == 0 and data.get("reading"):
                log(f"  ▸ The model understood: {data['reading']}")
            named = keys.parse_key(str(data.get("key", ""))) if not key else None
            for item in data["options"]:
                try:
                    shaped = fit_to(harmony.parse_progression(str(item["progression"])), bars)
                except (ValueError, KeyError, TypeError) as e:
                    log(f"  ▸ Dropped a progression that couldn't be read ({e}).")
                    continue
                text = as_text(shaped)
                if not shaped or text in seen:
                    continue
                seen.add(text)
                k = key or ((named[0], mode or named[1]) if named else None) or infer_key(shaped)
                found.append((str(item.get("name") or f"Option {len(found) + 1}")[:40], str(item.get("why") or ""), shaped, k))
            if len(found) >= count:
                break
        if not found:
            raise ValueError("The language model did not come back with a progression I could read. Try again, or type the chords.")
        found = found[:count]
    out = []
    for i, (name, why, shaped, k) in enumerate(found, 1):
        info = option_for(i, name, why, shaped, k, sig)
        path = folder / f"{stamp}-prog{'ext' if before else ''}-opt{i}.mid"
        heard = (before or []) + shaped      # a continuation is auditioned after the chords it continues
        midifiles.write_melody_midi(path, bpm, voicings(heard, bar_beats(sig)), 0, sig, total_beats=len(heard) * bar_beats(sig), dynamics=False)
        info["path"], info["tempo"], info["scope"] = path, bpm, scope
        log(f"      option {i}: {info['progression']}  ({info['key_label']})")
        if on_option:
            on_option(info)
        out.append(info)
    return out
