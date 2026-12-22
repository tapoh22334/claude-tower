# Claude Tower - Development Makefile
# Usage: make <target>

.PHONY: help lint lint-fix format format-fix test test-docker clean reload reset install update status

# Default target
help:
	@echo "Claude Tower - Available targets:"
	@echo ""
	@echo "  Development:"
	@echo "    make reload     - Reload tmux plugin"
	@echo "    make reset      - Kill Navigator, clear caches, reload"
	@echo "    make install    - Link the tower CLI into ~/.local/bin (BINDIR=...)"
	@echo "    make update     - Pull installed plugin + relink tower + kill Navigator"
	@echo "    make status     - Show servers, sessions, state files"
	@echo ""
	@echo "  Linting & Formatting:"
	@echo "    make lint       - Run shellcheck on all scripts"
	@echo "    make lint-fix   - Show shellcheck suggestions with fixes"
	@echo "    make format     - Format scripts with shfmt (dry-run)"
	@echo "    make format-fix - Format scripts with shfmt (in-place)"
	@echo ""
	@echo "  Testing:"
	@echo "    make test       - Run unit tests locally (tests/*.bats)"
	@echo "    make test-docker- Run unit + integration tests in Docker (real tmux)"
	@echo ""
	@echo "  Docker:"
	@echo "    make docker-lint  - Build lint Docker image"
	@echo "    make docker-test  - Build test Docker image"
	@echo ""
	@echo "  Cleanup:"
	@echo "    make clean      - Remove Docker images"

# Scripts to check
SCRIPTS := $(shell find tmux-plugin -name "*.sh" -type f)

# ============================================================================
# Linting
# ============================================================================

# Run shellcheck locally (if available) or via Docker
lint:
	@if command -v shellcheck >/dev/null 2>&1; then \
		echo "Running shellcheck locally..."; \
		shellcheck -x $(SCRIPTS); \
	else \
		echo "Running shellcheck via Docker..."; \
		docker run --rm -v "$(PWD):/app" -w /app koalaman/shellcheck:stable -x $(SCRIPTS); \
	fi

# Run shellcheck with suggested fixes
lint-fix:
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck -x -f diff $(SCRIPTS) || true; \
	else \
		docker run --rm -v "$(PWD):/app" -w /app koalaman/shellcheck:stable -x -f diff $(SCRIPTS) || true; \
	fi

# ============================================================================
# Formatting
# ============================================================================

# Check formatting (dry-run)
format:
	@if command -v shfmt >/dev/null 2>&1; then \
		echo "Checking format with shfmt..."; \
		shfmt -d -i 4 -ci $(SCRIPTS); \
	else \
		echo "Running shfmt via Docker..."; \
		docker run --rm -v "$(PWD):/app" -w /app mvdan/shfmt:latest -d -i 4 -ci $(SCRIPTS); \
	fi

# Apply formatting (in-place)
format-fix:
	@if command -v shfmt >/dev/null 2>&1; then \
		echo "Formatting with shfmt..."; \
		shfmt -w -i 4 -ci $(SCRIPTS); \
	else \
		echo "Running shfmt via Docker..."; \
		docker run --rm -v "$(PWD):/app" -w /app mvdan/shfmt:latest -w -i 4 -ci $(SCRIPTS); \
	fi

# ============================================================================
# Testing
# ============================================================================

# Run tests locally
test:
	@echo "Running tests..."
	@bats tests/

# Run tests (unit + integration) in Docker. This is the visual/integration
# gate: it exercises tests/integration/*.bats against a real tmux server,
# which the host sandbox cannot do reliably. CI-safe: only allocates a tty
# (-t) when stdout is actually a terminal, so it runs non-interactively in
# CI/non-tty contexts without erroring on `the input device is not a TTY`.
test-docker: docker-test
	docker run --rm $$( [ -t 1 ] && echo -it ) claude-tower-test bats tests/ tests/integration/ tests/e2e/

# ============================================================================
# Docker Build
# ============================================================================

docker-lint:
	docker build -f Dockerfile.lint -t claude-tower-lint .

docker-test:
	docker build -f Dockerfile.test -t claude-tower-test .

# ============================================================================
# Development
# ============================================================================

# Reload tmux plugin (run inside tmux)
reload:
	@if [ -n "$$TMUX" ]; then \
		tmux run-shell "$(PWD)/tmux-plugin/claude-tower.tmux" && \
		echo "✓ Plugin reloaded"; \
	else \
		echo "Error: Run inside tmux session"; \
		exit 1; \
	fi

# Reset: kill Navigator and Session servers, clear caches, reload plugin
reset:
	@echo "=== Killing Navigator server ==="
	@tmux -L claude-tower kill-server 2>/dev/null && echo "✓ Navigator killed" || echo "  (not running)"
	@echo "=== Killing Session server ==="
	@tmux -L claude-tower-sessions kill-server 2>/dev/null && echo "✓ Session server killed" || echo "  (not running)"
	@echo "=== Clearing state files ==="
	@rm -rf /tmp/claude-tower && mkdir -p /tmp/claude-tower && echo "✓ State cleared"
	@echo "=== Reloading plugin ==="
	@if [ -n "$$TMUX" ]; then \
		tmux run-shell "$(PWD)/tmux-plugin/claude-tower.tmux" && \
		echo "✓ Plugin reloaded"; \
	else \
		echo "  (not in tmux, skipping reload)"; \
	fi
	@echo "=== Done ==="

# Update the INSTALLED plugin from origin/main and kill the Navigator server
# so the next `prefix + t` picks up the new code. `git push` only updates the
# GitHub remote; the TPM checkout under ~/.tmux/plugins/claude-tower is a
# separate clone that must be pulled. Override PLUGIN_DIR if installed elsewhere.
PLUGIN_DIR ?= $(HOME)/.tmux/plugins/claude-tower

# Put the `tower` CLI on PATH as a symlink to the INSTALLED plugin's entry
# point. TOWER_CLI is the one place that names that file: if it moves, this
# target fails loudly instead of leaving a dangling link, and `make update`
# relinks on every pull. A link that was hand-made to a path that never
# existed (tmux-plugin/bin/tower, #190) is what this replaces.
BINDIR ?= $(HOME)/.local/bin
TOWER_CLI := tmux-plugin/scripts/tower.sh
install:
	@test -x "$(PLUGIN_DIR)/$(TOWER_CLI)" || { \
		echo "Error: $(PLUGIN_DIR)/$(TOWER_CLI) not found or not executable (set PLUGIN_DIR)" >&2; exit 1; }
	@mkdir -p "$(BINDIR)"
	@ln -sfn "$(PLUGIN_DIR)/$(TOWER_CLI)" "$(BINDIR)/tower"
	@"$(BINDIR)/tower" help >/dev/null || { echo "Error: $(BINDIR)/tower does not run" >&2; exit 1; }
	@echo "✓ $(BINDIR)/tower -> $(PLUGIN_DIR)/$(TOWER_CLI)"

update:
	@echo "=== Pulling installed plugin: $(PLUGIN_DIR) ==="
	@git -C "$(PLUGIN_DIR)" pull --ff-only origin main
	@echo "=== Linking tower CLI ==="
	@$(MAKE) --no-print-directory install PLUGIN_DIR="$(PLUGIN_DIR)"
	@echo "=== Killing Navigator server (reopen with prefix + t) ==="
	@tmux -L claude-tower kill-server 2>/dev/null && echo "✓ Navigator killed" || echo "  (not running)"
	@echo "=== Restarting MCP server (tower-mcp) ==="
	@if systemctl --user cat tower-mcp.service >/dev/null 2>&1; then \
		systemctl --user daemon-reload && systemctl --user restart tower-mcp && echo "✓ tower-mcp restarted"; \
	else echo "  (tower-mcp service not installed)"; fi
	@echo "=== Done — press prefix + t to relaunch ==="

# Show status of servers, sessions, and state files
status:
	@echo "=== Navigator Server (claude-tower) ==="
	@tmux -L claude-tower list-sessions 2>/dev/null || echo "  (not running)"
	@echo ""
	@echo "=== Session Server (claude-tower-sessions) ==="
	@tmux -L claude-tower-sessions list-sessions 2>/dev/null || echo "  (not running)"
	@echo ""
	@echo "=== State Files (/tmp/claude-tower/) ==="
	@if [ -d /tmp/claude-tower ]; then \
		ls -la /tmp/claude-tower/ 2>/dev/null || echo "  (empty)"; \
		echo ""; \
		echo "--- Contents ---"; \
		for f in /tmp/claude-tower/*; do \
			if [ -f "$$f" ]; then \
				echo "$$f:"; \
				cat "$$f" 2>/dev/null | head -3; \
				echo ""; \
			fi; \
		done; \
	else \
		echo "  (directory not found)"; \
	fi
	@echo ""
	@echo "=== Metadata Files (~/.claude-tower/metadata/) ==="
	@if [ -d ~/.claude-tower/metadata ]; then \
		ls ~/.claude-tower/metadata/*.meta 2>/dev/null | head -10 || echo "  (no metadata)"; \
	else \
		echo "  (directory not found)"; \
	fi

# ============================================================================
# Cleanup
# ============================================================================

clean:
	docker rmi claude-tower-lint claude-tower-test 2>/dev/null || true
