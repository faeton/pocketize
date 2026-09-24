APP        := build/Pocketize.app
INSTALL_DIR ?= $(HOME)/Applications
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

.PHONY: app universal install uninstall run zip release icon clean quick-action

app:
	scripts/build-app.sh

universal:
	scripts/build-app.sh --universal

install: app
	mkdir -p "$(INSTALL_DIR)"
	rm -rf "$(INSTALL_DIR)/Pocketize.app"
	cp -R $(APP) "$(INSTALL_DIR)/"
	$(LSREGISTER) -f "$(INSTALL_DIR)/Pocketize.app"
	/System/Library/CoreServices/pbs -update
	@echo "Installed to $(INSTALL_DIR)/Pocketize.app"

uninstall:
	rm -rf "$(INSTALL_DIR)/Pocketize.app"
	/System/Library/CoreServices/pbs -update

run: app
	open $(APP)

zip: universal
	cd build && ditto -c -k --keepParent Pocketize.app Pocketize-$$(cat ../VERSION).zip

# Signed + notarized + stapled universal build, e.g.
#   make release SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=pocketize
release:
	@test -n "$(SIGN_IDENTITY)" || (echo "Set SIGN_IDENTITY to your Developer ID Application identity" && exit 1)
	SIGN_IDENTITY="$(SIGN_IDENTITY)" scripts/build-app.sh --universal
	NOTARY_PROFILE="$(NOTARY_PROFILE)" scripts/notarize.sh

icon:
	swift scripts/make-icon.swift Resources/AppIcon.png
	sips -z 1024 1024 Resources/AppIcon.png >/dev/null

clean:
	rm -rf .build build

# Optional: Finder's right-click "Quick Actions" menu (the app itself adds a Services entry).
quick-action:
	rm -rf "$(HOME)/Library/Services/Optimize for iPhone.workflow"
	cp -R "extras/Optimize for iPhone.workflow" "$(HOME)/Library/Services/"
	/System/Library/CoreServices/pbs -update
	@echo "Installed Quick Action: right-click files > Quick Actions > Optimize for iPhone"
