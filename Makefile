.PHONY: test integration smoke live fmt check

# Both run against a throwaway XDG tree: a bug can never touch real user data (the choices file,
# a .nvim.lua, the :trust list), and nothing from the user's config or site dir leaks onto the
# runtimepath, so local runs match CI. tests/deps.lua finds popup, conform and plenary.
HERMETIC = tmp=$$(mktemp -d) && \
	  XDG_CONFIG_HOME=$$tmp/config XDG_DATA_HOME=$$tmp/data XDG_STATE_HOME=$$tmp/state \
	  XDG_CACHE_HOME=$$tmp/cache XDG_CONFIG_DIRS=$$tmp/config-dirs XDG_DATA_DIRS=$$tmp/data-dirs \
	  nvim --headless -u NONE -l tests/run.lua

test:
	@$(HERMETIC) spec; rc=$$?; rm -rf $$tmp; exit $$rc

integration:
	@$(HERMETIC) integration; rc=$$?; rm -rf $$tmp; exit $$rc

smoke:
	@for t in tests/smoke/*.sh; do [ -e "$$t" ] || continue; echo "== $$t"; bash "$$t" || exit 1; done

# Needs the owner's real config (NVIM_CONFIG_REPO=<checkout with scripts/live_lib.sh>); never in CI.
live:
	@for t in tests/live/*.sh; do [ -e "$$t" ] || continue; echo "== $$t"; bash "$$t" || exit 1; done

fmt:
	stylua .

check:
	stylua --check .
