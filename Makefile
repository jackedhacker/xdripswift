# xdrip personal build + TestFlight publish
# Store APP_PASSWORD in .env (gitignored) — it's loaded automatically
-include .env
export APP_PASSWORD

WORKSPACE    = xdrip.xcworkspace
SCHEME       = xdrip
TEAM_ID      = K7D633LQAJ
APPLE_ID     = jessechor@hotmail.com
ARCHIVE_PATH = $(HOME)/Library/Developer/Xcode/Archives/$(shell date +%Y-%m-%d)/xdrip.xcarchive
EXPORT_PATH  = $(HOME)/Library/Developer/Xcode/Archives/xdrip_export
EXPORT_PLIST = $(shell pwd)/scripts/export_options.plist
IPA          = $(EXPORT_PATH)/xdrip.ipa
VERSION_FILE = xDrip/Version.xcconfig

.PHONY: testflight build export upload bump version help clean

help:
	@echo ""
	@echo "xdrip build targets:"
	@echo "  make testflight              - Bump build, archive, export, upload to TestFlight"
	@echo "  make build                   - Archive only (no version bump)"
	@echo "  make export                  - Export IPA from last archive"
	@echo "  make upload                  - Upload last exported IPA to TestFlight"
	@echo "  make bump                    - Increment build number only"
	@echo "  make version                 - Show current version and build number"
	@echo "  make clean                   - Remove build artifacts"
	@echo ""
	@echo "  APP_PASSWORD must be set as env var (app-specific password from appleid.apple.com)"
	@echo ""

testflight: bump build export upload

version:
	@echo "Version: $$(grep XDRIP_MARKETING_VERSION $(VERSION_FILE) | awk '{print $$3}')"
	@echo "Build:   $$(grep CURRENT_PROJECT_VERSION $(VERSION_FILE) | awk '{print $$3}')"

bump:
	@CURRENT=$$(grep 'CURRENT_PROJECT_VERSION' $(VERSION_FILE) | awk '{print $$3}'); \
	NEW=$$(($$CURRENT + 1)); \
	sed -i '' "s/CURRENT_PROJECT_VERSION = $$CURRENT/CURRENT_PROJECT_VERSION = $$NEW/" $(VERSION_FILE); \
	echo "Build bumped: $$CURRENT → $$NEW"

build:
	@echo "→ Archiving $(SCHEME) (Release)..."
	xcodebuild \
		-workspace $(WORKSPACE) \
		-scheme $(SCHEME) \
		-configuration Release \
		-destination 'generic/platform=iOS' \
		archive \
		-archivePath $(ARCHIVE_PATH) \
		| grep -E "error:|warning: .*error|SUCCEEDED|FAILED"
	@echo "✓ Archive complete"

export:
	@echo "→ Exporting IPA..."
	@rm -rf $(EXPORT_PATH)
	xcodebuild -exportArchive \
		-archivePath $(ARCHIVE_PATH) \
		-exportOptionsPlist $(EXPORT_PLIST) \
		-exportPath $(EXPORT_PATH) \
		| grep -E "error:|SUCCEEDED|FAILED"
	@echo "✓ Export complete: $(IPA)"

upload:
	@if [ -z "$$APP_PASSWORD" ]; then \
		echo ""; \
		echo "Error: APP_PASSWORD not set."; \
		echo "Generate one at appleid.apple.com → Sign-In and Security → App-Specific Passwords"; \
		echo "Then run: APP_PASSWORD=xxxx-xxxx-xxxx-xxxx make upload"; \
		echo ""; \
		exit 1; \
	fi
	@echo "→ Uploading to TestFlight..."
	xcrun altool --upload-app \
		-f $(IPA) \
		-t ios \
		-u $(APPLE_ID) \
		--app-password $$APP_PASSWORD \
		2>&1
	@echo "✓ Upload complete. Check TestFlight in 5-15 minutes."

clean:
	@rm -rf $(ARCHIVE_PATH) $(EXPORT_PATH)
	@echo "✓ Build artifacts removed"
