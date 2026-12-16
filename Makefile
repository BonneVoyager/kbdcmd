.PHONY: build build-cli install setup setup-regrant update clean reset-permissions signing-cert
.PHONY: agent agent-check agent-test agent-dictation-test agent-smoke agent-voice-eval agent-smoke-apple agent-install

build:
	./bundle.sh

agent:
	swift build --product kbdcmd-agent

agent-check:
	swift build --target AgentKit

agent-test:
	swift run kbdcmd-agent-tests

agent-dictation-test: agent
	KBDCMD_TEST_AGENT="$(CURDIR)/.build/debug/kbdcmd-agent" swift run kbdcmd-tests --filter 'AgentPrompt|FnStateMachineTests|TranscribeShortcutTests|AudioCaptureTests'

agent-smoke: agent
	.build/debug/kbdcmd-agent --scenarios AgentDevelopment/scenarios/tasks.json --planner rules
	.build/debug/kbdcmd-agent --scenarios AgentDevelopment/scenarios/universal.json --planner rules
	.build/debug/kbdcmd-agent --scenarios AgentDevelopment/scenarios/voice.json --planner rules
	.build/debug/kbdcmd-agent --scenarios AgentDevelopment/scenarios/voice-variations.json --planner rules
	.build/debug/kbdcmd-agent --scenarios AgentDevelopment/scenarios/daily.json --planner rules
	.build/debug/kbdcmd-agent --scenarios AgentDevelopment/scenarios/shortcuts.json --planner rules
	.build/debug/kbdcmd-agent --scenarios AgentDevelopment/scenarios/conversation.json --planner rules
	.build/debug/kbdcmd-agent --scenarios AgentDevelopment/scenarios/telegram.json --planner rules

agent-voice-eval: agent
	KBDCMD_TEST_AGENT="$(CURDIR)/.build/debug/kbdcmd-agent" KBDCMD_VOICE_EVAL=1 swift run kbdcmd-tests --filter AgentVoiceReplayTests

agent-smoke-apple: agent
	@set -e; for suite in tasks universal planning language variations outcomes telegram; do \
		echo "Apple planner · $$suite"; \
		.build/debug/kbdcmd-agent --planner apple --scenarios "AgentDevelopment/scenarios/$$suite.json"; \
	done

agent-install: agent
	./scripts/install-agent.sh

signing-cert:
	./make-signing-cert.sh

build-cli:
	swift build -c release --product kbdcmd
	mkdir -p "$$HOME/bin"
	@set -eu; \
		staged=$$(mktemp "$$HOME/bin/.kbdcmd.XXXXXX"); \
		trap 'rm -f "$$staged"' EXIT; \
		install -m 755 .build/release/kbdcmd "$$staged"; \
		/usr/bin/codesign --force --sign - --identifier org.libred.kbdcmd.cli \
			--options runtime --timestamp=none --entitlements kbdcmd-cli.entitlements "$$staged"; \
		/usr/bin/codesign --verify --strict "$$staged"; \
		mv -f "$$staged" "$$HOME/bin/kbdcmd"

install: build
	./install.sh

setup: install
	open /Applications/Kbdcmd.app

# Register the replacement before tccutil looks it up by bundle ID.
setup-regrant: install
	@/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
		-f /Applications/Kbdcmd.app
	tccutil reset Accessibility org.libred.kbdcmd
	tccutil reset Microphone org.libred.kbdcmd
	tccutil reset ScreenCapture org.libred.kbdcmd
	open /Applications/Kbdcmd.app

update:
	KBDCMD_REQUIRE_CERT=1 ./bundle.sh
	./install.sh --preserve-permissions
	open /Applications/Kbdcmd.app

clean:
	swift package clean
	rm -rf .build/

reset-permissions:
	tccutil reset Accessibility org.libred.kbdcmd

reset-mic-permission:
	tccutil reset Microphone org.libred.kbdcmd
