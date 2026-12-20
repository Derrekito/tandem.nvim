LIVE = test-live-pi test-live-grok test-live-opencode test-live-agy test-live-claude

.PHONY: test test-live $(LIVE)

# No model calls.
test:
	nvim --headless --noplugin -u tests/minimal_init.lua \
		-c "PlenaryBustedDirectory tests/ {minimal_init='tests/minimal_init.lua'}"

# Talk to the real agents, with your logins. Costs tokens.
test-live: $(LIVE)

$(LIVE): test-live-%:
	TANDEM_LIVE=1 nvim --headless --noplugin -u tests/minimal_init.lua \
		-c "PlenaryBustedDirectory tests/$*_live_spec.lua {minimal_init='tests/minimal_init.lua', timeout=600000}"

# Check syntax on commit and run the tests on push. Once per clone.
hooks:
	git config core.hooksPath .githooks

.PHONY: hooks
