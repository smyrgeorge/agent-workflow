EMACS ?= emacs
DEPS_DIR ?= .deps
# Agent UI: its clone in .deps/, or your working copy (make AGENT_UI=~/dev/agent-ui test).
AGENT_UI ?= $(DEPS_DIR)/agent-ui
DEPS ?= $(AGENT_UI) $(DEPS_DIR)/agent-shell $(DEPS_DIR)/acp $(DEPS_DIR)/shell-maker \
        $(DEPS_DIR)/vui $(DEPS_DIR)/yaml
# Optional: its tests use them when they're there (the issue picker with vertico, as in Doom;
# compat: vertico's, on Emacs 29).
TEST_DEPS ?= $(DEPS_DIR)/compat $(DEPS_DIR)/vertico $(DEPS_DIR)/orderless
LOAD_PATH = -L . $(addprefix -L ,$(DEPS))

ELS = $(filter-out agent-workflow-autoloads.el,$(sort $(wildcard agent-workflow*.el)))
TEST_FILES = tests/agent-workflow-test-helper.el $(sort $(wildcard tests/*-tests.el))

BATCH = $(EMACS) -Q --batch --eval '(setq load-prefer-newer t)' $(LOAD_PATH)

.PHONY: all deps media-deps compile lint package-lint checkdoc melpazoid test media clean

all: compile lint test

# The dependencies, cloned once into .deps/ (or point DEPS at your own).
deps:
	@mkdir -p $(DEPS_DIR)
	@test -d $(AGENT_UI) || git clone --depth 1 https://github.com/smyrgeorge/agent-ui $(AGENT_UI)
	@test -d $(DEPS_DIR)/agent-shell || git clone --depth 1 https://github.com/xenodium/agent-shell $(DEPS_DIR)/agent-shell
	@test -d $(DEPS_DIR)/acp || git clone --depth 1 https://github.com/xenodium/acp.el $(DEPS_DIR)/acp
	@test -d $(DEPS_DIR)/shell-maker || git clone --depth 1 https://github.com/xenodium/shell-maker $(DEPS_DIR)/shell-maker
	@test -d $(DEPS_DIR)/vui || git clone --depth 1 https://github.com/d12frosted/vui.el $(DEPS_DIR)/vui
	@test -d $(DEPS_DIR)/yaml || git clone --depth 1 https://github.com/zkry/yaml.el $(DEPS_DIR)/yaml
	@test -d $(DEPS_DIR)/package-lint || git clone --depth 1 https://github.com/purcell/package-lint $(DEPS_DIR)/package-lint
	@test -d $(DEPS_DIR)/compat || git clone --depth 1 https://github.com/emacs-compat/compat $(DEPS_DIR)/compat
	@test -d $(DEPS_DIR)/vertico || git clone --depth 1 https://github.com/minad/vertico $(DEPS_DIR)/vertico
	@test -d $(DEPS_DIR)/orderless || git clone --depth 1 https://github.com/oantolin/orderless $(DEPS_DIR)/orderless

# The screenshots' theme (scripts/media.sh).
media-deps: deps
	@test -d $(DEPS_DIR)/doom-themes || git clone --depth 1 https://github.com/doomemacs/themes $(DEPS_DIR)/doom-themes

# Every file byte-compiled, a warning an error.
compile:
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(ELS)

lint: package-lint checkdoc

# Agent UI isn't on MELPA yet: its dependency taken as installable, the
# rest checked against MELPA's index (scripts/package-lint-batch.el).
package-lint:
	$(BATCH) -L $(DEPS_DIR)/package-lint \
	  --eval "(require 'package)" \
	  --eval "(add-to-list 'package-archives '(\"melpa\" . \"https://melpa.org/packages/\") t)" \
	  --eval "(package-initialize)" \
	  --eval "(unless package-archive-contents (package-refresh-contents))" \
	  --eval "(require 'package-lint)" \
	  --eval "(setq package-lint-main-file \"agent-workflow.el\")" \
	  -l scripts/package-lint-batch.el \
	  -f package-lint-batch-and-exit $(ELS)

# The checks MELPA's reviewers run on its recipe (needs Docker), as CI does
# (scripts/melpazoid.sh: Agent UI, not on MELPA yet, installed from
# AGENT_UI first): a warning fails it.
melpazoid:
	DEPS_DIR=$(DEPS_DIR) AGENT_UI=$(AGENT_UI) scripts/melpazoid.sh

checkdoc:
	$(BATCH) -l scripts/checkdoc-batch.el $(ELS)

# Its tests run runs on throwaway Beads projects: bd (Beads' command) and
# git on PATH; without bd, those are skipped.
test:
	$(BATCH) -L tests $(addprefix -L ,$(wildcard $(TEST_DEPS))) \
	  --eval '(setq ert-load-file-name "test-results")' \
	  $(addprefix --load ,$(TEST_FILES)) \
	  -f ert-run-tests-batch-and-exit

# The README's screenshots, made again (macOS; see scripts/media.sh).
media:
	scripts/media.sh

clean:
	rm -f *.elc tests/*.elc test-results.xml
