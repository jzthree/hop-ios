# hop-ios — build, test, and install without remembering flags.
#   make test       run the unit suite in the simulator
#   make install    build signed and install to the connected iPhone
#   make install-when-home   install as soon as the phone is back on home Wi-Fi
#   make sim        install + launch in the simulator (auth via daemon token)
#   make shot       screenshot the simulator to /tmp/hop-ios.png
DEVICE ?= FA720813-48B6-5E57-984D-C76733368A9D
SIMNAME ?= iPhone 17 Pro
SIM ?= 56F2687C-0938-490F-ABC4-18461A4D8F36
BUNDLE = io.zhoulab.hop.spike
PROJECT = HopSpike.xcodeproj
SCHEME = HopSpike
APP = build/Build/Products/Release-iphoneos/HopSpike.app
DEBUG_APP = build/Build/Products/Debug-iphoneos/HopSpike.app
SIMAPP = build-sim/Build/Products/Debug-iphonesimulator/HopSpike.app
# The daemon accepts its own session secret as a Bearer token for local IPC
# (since hop2 0.11.48 it is NOT a valid cookie any more — mint a device token
# with `hop auth token --label sim` for HOP_DEV_COOKIE instead).
# Every install should be identifiable on the device — "1.0 (1)" forever meant
# you couldn't tell whether the phone had the build with the fix in it.
BUILDNO = $(shell git rev-list --count HEAD)
GITDESC = $(shell git describe --always --dirty)
VERSION_FLAGS = CURRENT_PROJECT_VERSION=$(BUILDNO) HOP_GIT_DESCRIBE=$(GITDESC)

# Prefer a minted device token (`hop auth token --label sim --days 90 > ...`,
# token line saved to ~/.hop2/.dev-token-sim, mode 600); fall back to the
# daemon's session secret, which local IPC still honours.
TOKEN = $(shell cat ~/.hop2/.dev-token-sim 2>/dev/null || python3 -c "import json,os;print(json.load(open(os.path.expanduser('~/.hop2/.tunnel-state')))['sessionSecret'])" 2>/dev/null)
# The daemon every sim launch and UI test talks to. The capture rig
# (WallCapture, HOP_DEV_SERVER) points the debug build at its own
# 127.0.0.1 daemon and that URL PERSISTS in the sim container — the next
# `make uitest` then bounced every test off a dead port with "Could not
# connect" (2026-09-26, three runs lost). Pin it before each launch.
SERVER ?= https://hop.zhoulab.io
# NOT `simctl spawn defaults write`: that lands in the sim's root domain,
# and the app reads its own container plist. Passing HOP_DEV_SERVER makes the
# app write the value through its own @AppStorage, which is the one it reads.
define reset-sim-server
	-xcrun simctl boot $(SIM) 2>/dev/null
	-xcrun simctl terminate $(SIM) $(BUNDLE) 2>/dev/null
	-SIMCTL_CHILD_HOP_DEV_SERVER=$(SERVER) SIMCTL_CHILD_HOP_DEV_COOKIE=$(TOKEN) xcrun simctl launch $(SIM) $(BUNDLE) >/dev/null 2>&1 && sleep 2
	-xcrun simctl terminate $(SIM) $(BUNDLE) 2>/dev/null
endef
# The e2e fixture, addressed by STABLE internal name and resolved to whatever
# the daemon displays for it right now. Display names churn (three incidents:
# Orion->hop-ios, Solstice->hop, Meridian->nebula) and every churn used to
# read as a scroll regression until someone re-pointed a string.
FIXTURE_INTERNAL ?= Meridian
FIXTURE = $(shell python3 -c "import json,os,urllib.request;st=json.load(open(os.path.expanduser('~/.hop2/.tunnel-state')));r=urllib.request.Request('http://127.0.0.1:%d/api/sessions'%st['port'],headers={'Authorization':'Bearer '+st['sessionSecret']});d=json.load(urllib.request.urlopen(r,timeout=5));ses=d.get('sessions',d);print(next((x['name'] for x in ses if x.get('internalName')=='$(FIXTURE_INTERNAL)'),'$(FIXTURE_INTERNAL)'))" 2>/dev/null || echo $(FIXTURE_INTERNAL))

.PHONY: gen build test uitest sim install install-when-home shot archive testflight ship clean

gen:
	xcodegen

# Release, not Debug. Swift Debug is -Onone: the terminal parser, the scroll
# maths and SwiftUI's diffing all run unoptimised, and this is the build that
# lives on a phone all day. APS_ENVIRONMENT is forced back to development
# because a locally-signed install is a development one — Release only flips it
# to production for TestFlight, and a production token cannot be pushed to by a
# development APNs connection.
# $(BUILD_AUTH): with ISSUER set, development signing can mint/refresh the
# profile through the App Store Connect API key — required whenever the
# ENTITLEMENTS change (associated-domains did this first), because the cached
# profile no longer matches and Xcode has no signed-in account to fix it.
BUILD_AUTH = $(if $(ISSUER),$(ASC_AUTH),)

build: gen
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Release \
	  -destination 'generic/platform=iOS' -allowProvisioningUpdates $(BUILD_AUTH) \
	  -derivedDataPath build $(VERSION_FLAGS) APS_ENVIRONMENT=development build

# The unoptimised build, for when something needs a debugger attached.
build-debug: gen
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
	  -destination 'generic/platform=iOS' -allowProvisioningUpdates \
	  -derivedDataPath build $(VERSION_FLAGS) build

install-debug: build-debug
	@xcrun devicectl device install app --device $(DEVICE) "$(DEBUG_APP)"

test: gen
	@TEST_RUNNER_HOP_DEV_TOKEN=$(TOKEN) xcodebuild test -project $(PROJECT) -scheme $(SCHEME) \
	  -destination 'id=$(SIM)' \
	  -derivedDataPath build-sim CODE_SIGNING_ALLOWED=NO

# Real gestures against the real app: the only automated way to catch the
# class of bug (no scrolling, taps not focusing) that unit tests and
# screenshots both miss. TEST_RUNNER_ prefixed vars reach the test runner.
# Full output is kept, always. These tests drive a LIVE fleet, so a rare flake
# is expected — and a flake you can't name is a flake you can't fix. Filtering
# xcodebuild's output through grep at the call site loses the test's identity
# exactly when it matters.
uitest: gen
	$(reset-sim-server)
	@TEST_RUNNER_HOP_DEV_COOKIE=$(TOKEN) TEST_RUNNER_HOP_E2E_FIXTURE="$(FIXTURE)" TEST_RUNNER_HOP_E2E_FIXTURE_INTERNAL="$(FIXTURE_INTERNAL)" xcodebuild test \
	  -project $(PROJECT) -scheme HopSpikeUI \
	  -destination 'id=$(SIM)' \
	  -derivedDataPath build-sim CODE_SIGNING_ALLOWED=NO $(VERSION_FLAGS) > build-sim/uitest.log 2>&1; \
	  status=$$?; \
	  grep -E "Executed [0-9]+ tests" build-sim/uitest.log | tail -1; \
	  grep -E "' failed \(|XCTAssert" build-sim/uitest.log | head -5; \
	  echo "full log: build-sim/uitest.log"; exit $$status

simbuild: gen
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
	  -destination 'id=$(SIM)' \
	  -derivedDataPath build-sim CODE_SIGNING_ALLOWED=NO $(VERSION_FLAGS) build

# Wi-Fi installs are flaky (DeviceLocked / immediate disconnect): retry, and
# use a cable for a one-shot install.
install: build
	@for i in $$(seq 1 15); do \
	  out=$$(xcrun devicectl device install app --device $(DEVICE) "$(APP)" 2>&1); \
	  if echo "$$out" | grep -qE "App installed|installationURL|Complete!"; then \
	    echo "installed (attempt $$i)"; \
	    xcrun devicectl device process launch --terminate-existing --device $(DEVICE) io.zhoulab.hop.spike >/dev/null 2>&1 \
	      && echo "relaunched (stale instance terminated)" \
	      || echo "relaunch skipped (phone locked?) — old instance may still be running"; \
	    exit 0; \
	  fi; \
	  echo "attempt $$i: $$(echo "$$out" | grep -oE 'DeviceLocked|disconnected immediately' | head -1)"; sleep 8; \
	done; echo "install failed — unlock the phone or plug in a cable"; exit 1

# The phone is away: install the newest commit as soon as it is back on home
# Wi-Fi or a cable (one waiter; log in build/install-waiter.log).
install-when-home:
	@DEVICE=$(DEVICE) sh tools/install-when-home.sh

# Build and install with YOUR OWN Apple ID — for anyone who is not on the
# team this project is signed with. A free Apple ID works:
#   make install-personal TEAM=<your team id> DEVICE=<your iPhone's id>
# TEAM: your signing certificate's team (OU) —
#   security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject
# No certificate yet? Xcode → Settings → Accounts → your Apple ID → Manage
# Certificates → + → Apple Development, then run that again.
# DEVICE: xcrun devicectl list devices (the Identifier column).
# The bundle id is made unique to your team, and push notifications and
# passkey login are left out — a free account cannot sign them. Free-account
# builds expire after 7 days: run it again to renew.
PERSONAL_BUNDLE = io.hop.personal.$(shell echo '$(TEAM)' | tr 'A-Z' 'a-z')
PERSONAL_APP = build-personal/Build/Products/Release-iphoneos/HopSpike.app
install-personal: gen
	@test -n "$(TEAM)" || (echo "TEAM=<your team id> required — see the comment above install-personal"; exit 1)
	@test -n "$(filter-out FA720813-48B6-5E57-984D-C76733368A9D,$(DEVICE))" || (echo "DEVICE=<your iPhone id> required — xcrun devicectl list devices"; exit 1)
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Release \
	  -destination 'generic/platform=iOS' -allowProvisioningUpdates \
	  -derivedDataPath build-personal $(VERSION_FLAGS) \
	  DEVELOPMENT_TEAM=$(TEAM) PRODUCT_BUNDLE_IDENTIFIER=$(PERSONAL_BUNDLE) \
	  CODE_SIGN_ENTITLEMENTS=Personal.entitlements build
	xcrun devicectl device install app --device $(DEVICE) "$(PERSONAL_APP)"
	-xcrun devicectl device process launch --terminate-existing --device $(DEVICE) $(PERSONAL_BUNDLE)

# Delivery over cellular. `make install` needs the phone on the Mac's network;
# TestFlight installs from anywhere, including 5G, and is the same explicit App
# ID that Push needs — so it unblocks APNs at the same time.
#
# REQUIRES, once, in Xcode or the developer portal (account-level, so not done
# from here): register io.zhoulab.hop.spike as an explicit App ID, create the
# app record in App Store Connect, and let Xcode make a distribution
# certificate. After that `make testflight` is the whole loop; internal testers
# get the build as soon as processing finishes, with no review.
# The App Store Connect API key does double duty: it lets xcodebuild CREATE the
# distribution profile (Xcode itself has no account signed in — "No Accounts" is
# why plain -allowProvisioningUpdates fails) and then upload the build.
#
#   make testflight ISSUER=<issuer-uuid>
#
# ISSUER comes from App Store Connect -> Users and Access -> Integrations ->
# App Store Connect API, shown as "Issuer ID" above the key list. The key
# itself (AuthKey_CCFL4WD4V4.p8) is already in ~/.appstoreconnect/private_keys.
# TEMPORARY (Jian, 2026-12-30): TestFlight goes through the roomxlab team
# (UYLV63P822) while the membership of 5AD7QB9795 is lapsed: "i will not
# release the app under roomxlab but we can use its testflight temporarily".
# Its own bundle ID, since io.zhoulab.hop.spike belongs to the other team, so
# the TestFlight app sits beside the one `make install` puts on the phone.
# Back to zhoulab: TF_TEAM=5AD7QB9795 TF_BUNDLE=io.zhoulab.hop.spike
# ASC_KEY_ID=CCFL4WD4V4 ISSUER=254072af-7f14-4065-acd8-d09fe4924553.
TF_TEAM ?= UYLV63P822
TF_BUNDLE ?= com.roomxlab.hop
ISSUER ?= 750e1cbe-d529-4bd2-a07d-abe9b20fb07d
ASC_KEY_ID ?= D385ZQSZ6W
ASC_KEY_PATH ?= $(HOME)/.appstoreconnect/private_keys/AuthKey_$(ASC_KEY_ID).p8
ASC_AUTH = -authenticationKeyPath $(ASC_KEY_PATH) \
           -authenticationKeyID $(ASC_KEY_ID) \
           -authenticationKeyIssuerID $(ISSUER)

archive: gen
	xcodebuild archive -project $(PROJECT) -scheme $(SCHEME) \
	  -destination 'generic/platform=iOS' -allowProvisioningUpdates $(ASC_AUTH) \
	  DEVELOPMENT_TEAM=$(TF_TEAM) PRODUCT_BUNDLE_IDENTIFIER=$(TF_BUNDLE) \
	  -archivePath build/HopSpike.xcarchive $(VERSION_FLAGS)

testflight: archive
	@test -n "$(ISSUER)" || (echo "ISSUER=<uuid> required — see the comment above this target"; exit 1)
	@sed 's/TF_TEAM/$(TF_TEAM)/' ExportOptions.plist > build/ExportOptions.plist
	xcodebuild -exportArchive -archivePath build/HopSpike.xcarchive \
	  -exportOptionsPlist build/ExportOptions.plist -allowProvisioningUpdates \
	  $(ASC_AUTH) -exportPath build/export

# The whole away-from-home loop: archive, upload, wait for processing, add to
# the Internal tester group (which does NOT get builds automatically). The
# phone's TestFlight app then offers the update over any network.
# Build number = a timestamp (yymmddHHMM), not the commit count: uncommitted
# work keeps the count still, and App Store Connect rejects a reused number.
SHIPNO := $(shell date +%y%m%d%H%M)
ship:
	$(MAKE) testflight BUILDNO=$(SHIPNO)
	ASC_KEY_ID=$(ASC_KEY_ID) ISSUER=$(ISSUER) TF_BUNDLE=$(TF_BUNDLE) node tools/testflight-publish.mjs $(SHIPNO)

sim: simbuild
	-xcrun simctl boot $(SIM) 2>/dev/null
	-xcrun simctl terminate $(SIM) $(BUNDLE) 2>/dev/null
	xcrun simctl install $(SIM) $(SIMAPP)
	SIMCTL_CHILD_HOP_DEV_SERVER=$(SERVER) SIMCTL_CHILD_HOP_DEV_COOKIE=$(TOKEN) $(if $(OPEN),SIMCTL_CHILD_HOP_DEV_OPEN=$(OPEN),) \
	  $(if $(GROUP),SIMCTL_CHILD_HOP_DEV_GROUP=$(GROUP),) $(if $(SCOPE),SIMCTL_CHILD_HOP_DEV_SCOPE=$(SCOPE),) \
	  $(if $(SHEET),SIMCTL_CHILD_HOP_DEV_SHEET=$(SHEET),) $(if $(VIEWER),SIMCTL_CHILD_HOP_DEV_VIEWER=$(VIEWER),) $(if $(FILTER),SIMCTL_CHILD_HOP_DEV_FILTER=$(FILTER),) $(if $(OFFLINE),SIMCTL_CHILD_HOP_DEV_OFFLINE=$(OFFLINE),) $(if $(COMPACT),SIMCTL_CHILD_HOP_DEV_COMPACT=$(COMPACT),) $(if $(ATTN),SIMCTL_CHILD_HOP_DEV_ATTENTION=$(ATTN),) $(if $(GONE),SIMCTL_CHILD_HOP_DEV_GONE=$(GONE),) \
	  xcrun simctl launch $(SIM) $(BUNDLE)

# The two lenses that found real bugs without a phone: the compiler's complete
# concurrency checking (a race on the socket's retired-generation guard, #112b)
# and Thread Sanitizer over the tests that actually open, close and reopen
# sockets. Neither is on by default; both are cheap to re-run.
# Clean first, always: warnings only re-emit for files that actually
# recompile, so an incremental pass on an unchanged tree reports ZERO — a
# false clean that looks like an improvement. Measured: baseline 6 read as 0.
strict:
	@rm -rf build-strict build-strict.log
	@xcodebuild -project $(PROJECT) -scheme HopSpike \
	  -destination 'id=$(SIM)' \
	  -derivedDataPath build-strict CODE_SIGNING_ALLOWED=NO \
	  SWIFT_STRICT_CONCURRENCY=complete build > build-strict.log 2>&1; \
	  status=$$?; \
	  if [ $$status -ne 0 ]; then \
	    echo "strict gate RED — BUILD FAILED (exit $$status)"; \
	    grep -E "error:" build-strict.log | sed 's/.*Sources/Sources/' | sort -u | head -10; \
	    exit $$status; \
	  fi; \
	  count=$$(grep -cE 'Sources/HopSpike/.*warning:' build-strict.log); \
	  echo "warnings in our sources: $$count"; \
	  grep -E "Sources/HopSpike/.*warning:" build-strict.log | sed 's/.*Sources/Sources/' | sort -u; \
	  [ "$$count" -eq 0 ] || { echo "strict gate RED — the baseline is ZERO (retired 2026-07-29)"; exit 1; }

tsan: gen
	@TEST_RUNNER_HOP_DEV_COOKIE=$(TOKEN) TEST_RUNNER_HOP_E2E_FIXTURE="$(FIXTURE)" TEST_RUNNER_HOP_E2E_FIXTURE_INTERNAL="$(FIXTURE_INTERNAL)" xcodebuild test \
	  -project $(PROJECT) -scheme HopSpikeUI \
	  -destination 'id=$(SIM)' \
	  -derivedDataPath build-tsan CODE_SIGNING_ALLOWED=NO -enableThreadSanitizer YES \
	  -only-testing:HopSpikeUITests/ScrollUITests/testReconnectKeepsTheSessionUsable \
	  -only-testing:HopSpikeUITests/ScrollUITests/testSwitchSessionFromTheTitleMenu \
	  -only-testing:HopSpikeUITests/ScrollUITests/testDragOnAgentSessionKeepsSessionUsable \
	  > build-tsan.log 2>&1; \
	  echo "races: $$(grep -c 'WARNING: ThreadSanitizer' build-tsan.log)"; \
	  grep -E "Executed [0-9]+ tests" build-tsan.log | tail -1

shot:
	xcrun simctl io $(SIM) screenshot /tmp/hop-ios.png && echo "wrote /tmp/hop-ios.png"

clean:
	rm -rf build build-sim $(PROJECT)
