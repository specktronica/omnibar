.PHONY: build test run release publish brew-install remove clean

APP := build/Omnibar.app

build:
	./scripts/build.sh

test:
	./scripts/bootstrap.sh
	@xcodebuild -project Omnibar.xcodeproj -scheme Omnibar -destination 'platform=macOS' -derivedDataPath build/DerivedData test; \
	status=$$?; \
	LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"; \
	if [ -x "$$LSREGISTER" ]; then \
	  for product in build/DerivedData/Build/Products/*/Omnibar.app; do \
	    [ -e "$$product" ] || continue; \
	    "$$LSREGISTER" -u "$$product" 2>/dev/null || true; \
	  done; \
	fi; \
	rm -rf build/DerivedData/Build/Products/Debug/Omnibar.app; \
	exit $$status

run: build
	-killall Omnibar
	@while pgrep -x Omnibar >/dev/null; do sleep 0.1; done
	open "$(APP)"

# Developer ID sign, notarize, staple, zip to build/Omnibar-<version>.zip
release:
	./scripts/package.sh

# GitHub Release on v<version> + bump specktronica/homebrew-omnibar.
# Needs build/Omnibar-<version>.zip from `make release`.
publish:
	./scripts/publish.sh

# Install or upgrade the Homebrew cask (specktronica/omnibar/omnibar).
brew-install:
	command -v brew >/dev/null 2>&1 || { echo "Homebrew is required (https://brew.sh)." >&2; exit 1; }
	if brew list --cask omnibar >/dev/null 2>&1; then \
	  brew upgrade --cask specktronica/omnibar/omnibar; \
	else \
	  brew install --cask specktronica/omnibar/omnibar; \
	fi

# Quit, restore Dock, remove Applications copies, Xcode DerivedData products, Homebrew cask/tap, prefs, TCC.
remove:
	./scripts/remove.sh

# Delete build/ (app, DerivedData, release zips). Leaves an installed copy alone.
clean:
	./scripts/clean.sh
