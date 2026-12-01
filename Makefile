# Developer shortcuts. Everything runs through the project's own virtual environment.
PY := .venv/bin/python

.PHONY: dist test test-full lint app clean

test:        ## fast test suite (no model downloads needed): about 3 seconds
	$(PY) -m pytest tests -q

test-full:   ## also sweep the melody finishing steps over ~100,000 settings combinations (about 15 seconds)
	$(PY) -m pytest tests -q --full

lint:        ## find unused names, shadowing and other likely bugs
	$(PY) -m ruff check .

app:         ## build Composer.app
	zsh MusicAI/build_app.sh

clean:       ## remove caches and build products (never touches output/)
	find . -name __pycache__ -type d -not -path './.venv/*' -prune -exec rm -rf {} +
	rm -rf .pytest_cache MusicAI/.build

dist:        ## a self-contained Composer.app with a .dmg and a .pkg, in dist/ (DISTRIBUTING.md)
	zsh MusicAI/build_dist.sh
