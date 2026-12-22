#!/bin/zsh
launchctl bootout "gui/$(id -u)/local.scrollfix" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/local.scrollfix.plist"
rm -rf "$HOME/Applications/ScrollFix.app" "$HOME/Library/Application Support/scrollfix"
rm -f /tmp/scrollfix.log  # left by older versions
echo "Removed. Also remove ScrollFix from Privacy & Security → System & App Protection Override."
