# ctunes — Plex music client
#
# Device targets auto-detect the first connected iPhone. Override with:
#   make run DEVICE=<udid>

PROJECT   := App/ctunes.xcodeproj
SCHEME    := ctunes
BUNDLE_ID := com.colbyr.ctunes
DD        := build/DerivedData
SIM       ?= iPhone 17

DEVICE ?= $(shell xcrun devicectl list devices 2>/dev/null \
	| awk -F'   +' '/iPhone/ && /connected|available/ {sub(/ \(UDID\)/, "", $$2); print $$2; exit}')

DEVICE_APP := $(DD)/Build/Products/Debug-iphoneos/$(SCHEME).app
SIM_APP    := $(DD)/Build/Products/Debug-iphonesimulator/$(SCHEME).app

XCB := xcodebuild -scheme $(SCHEME) -project $(PROJECT) -derivedDataPath $(DD)

.PHONY: test live-test token feedback testflight autofix-install autofix-uninstall autofix-now autofix-dry autofix-herdr build device install launch run sim sim-run devices clean

## Run PlexKit tests natively on macOS — no simulator, ~5s
test:
	swift test

## Also run the live tests against the real server, using the token in
## 1Password (read through the vault's service account, no prompt).
live-test:
	@PLEX_LIVE=1 \
	 PLEX_DEV_TOKEN="$$(scripts/plex-token.sh)" \
	 PLEX_DEV_CLIENT_ID="$$(scripts/plex-token.sh clientIdentifier)" \
	 swift test

## Store a fresh dev token in 1Password (your own session: the service account
## is read-only)
token:
	python3 scripts/plex-dev-login.py

## TestFlight feedback (comments, screenshots, crash logs) from App Store
## Connect, saved under build/feedback/. FEEDBACK_ARGS='--days 7' narrows it.
feedback:
	@scripts/testflight-feedback.py $(FEEDBACK_ARGS)

## Archive a Release build and upload it to App Store Connect. Xcode bumps
## the build number on upload; internal testers get it once it processes.
## Signs in with the App Store Connect API key from 1Password, not Xcode's
## Apple Account, whose session expires.
testflight: test
	scripts/testflight.sh

## Hourly autofix (scripts/autofix/): a LaunchAgent that reads TestFlight
## feedback, App Store reviews and Linear, fixes what is small, ships a
## TestFlight build and reports in Linear. Install it from an ordinary
## Terminal: it has to live in the login session to reach the keychain.
AUTOFIX_LABEL := com.colbyr.ctunes.autofix
AUTOFIX_PLIST := $(HOME)/Library/LaunchAgents/$(AUTOFIX_LABEL).plist
AUTOFIX_HOME  := $(HOME)/.local/share/ctunes-autofix

autofix-install:
	@mkdir -p "$(AUTOFIX_HOME)"
	@sed -e 's|__RUN__|$(CURDIR)/scripts/autofix/run.sh|' -e 's|__HOME__|$(AUTOFIX_HOME)|' \
	  scripts/autofix/autofix.plist > "$(AUTOFIX_PLIST)"
	@launchctl bootout gui/$$(id -u)/$(AUTOFIX_LABEL) 2>/dev/null || true
	launchctl bootstrap gui/$$(id -u) "$(AUTOFIX_PLIST)"
	@echo "Installed: runs hourly. Logs in $(AUTOFIX_HOME)/logs"

autofix-uninstall:
	-launchctl bootout gui/$$(id -u)/$(AUTOFIX_LABEL)
	rm -f "$(AUTOFIX_PLIST)"

## Show each run in Herdr: run this from a terminal in the Herdr tab the runs
## should appear in, and it remembers that tab.
autofix-herdr:
	@test -n "$$HC_TERMINAL_ID" || { echo "Run this inside a Herdr terminal, in the tab for the runs."; exit 1; }
	@mkdir -p "$(AUTOFIX_HOME)"
	@hc get "$$HC_TERMINAL_ID" --json | python3 -I -c 'import json,sys; d=json.load(sys.stdin); l=d["labels"]; print("HERDR_SPACE=" + l["herdr.space"]); print("HERDR_TAB=" + l["herdr.tab"]); print("# " + l.get("where", ""))' > "$(AUTOFIX_HOME)/herdr.env"
	@echo "Runs will appear in: $$(sed -n 's/^# //p' "$(AUTOFIX_HOME)/herdr.env")"

## Start a run now, under launchd, as the hourly one would
autofix-now:
	launchctl kickstart gui/$$(id -u)/$(AUTOFIX_LABEL)

## A run now (in Herdr when set up) that pushes, uploads and files nothing
autofix-dry:
	AUTOFIX_DRY_RUN=1 scripts/autofix/run.sh

## Build the package alone
build:
	swift build

## Build the app for the connected device
device: guard-device
	$(XCB) -destination 'id=$(DEVICE)' -allowProvisioningUpdates build

install: device
	xcrun devicectl device install app --device $(DEVICE) $(DEVICE_APP)

launch:
	xcrun devicectl device process launch --device $(DEVICE) $(BUNDLE_ID)

## Full device loop: build, install, launch
run: install launch

## Build and run in the simulator
sim:
	$(XCB) -destination 'platform=iOS Simulator,name=$(SIM)' build

sim-run: sim
	xcrun simctl boot '$(SIM)' 2>/dev/null || true
	xcrun simctl install booted $(SIM_APP)
	xcrun simctl launch booted $(BUNDLE_ID)

## Run in the simulator already signed in, using the 1Password token.
## DEBUG-only hook; the env var does nothing in a release build.
sim-run-live: sim
	xcrun simctl boot '$(SIM)' 2>/dev/null || true
	xcrun simctl install booted $(SIM_APP)
	@SIMCTL_CHILD_CTUNES_DEV_TOKEN="$$(scripts/plex-token.sh)" \
	 xcrun simctl launch booted $(BUNDLE_ID)

## List attached devices
devices:
	@xcrun devicectl list devices 2>/dev/null | grep -v DVTDeviceOperation

clean:
	rm -rf $(DD) .build

guard-device:
	@test -n "$(DEVICE)" || { echo "No iPhone connected. Plug one in or pass DEVICE=<udid>."; exit 1; }
