#!/usr/bin/env bash
# Exports discovered browser executables for Dart test.
for browser_variable in CHROME_EXECUTABLE FIREFOX_EXECUTABLE; do
  if [ -z "${!browser_variable:-}" ]; then
    case "$browser_variable" in
      CHROME_EXECUTABLE) browser_commands=(google-chrome-stable google-chrome chromium chromium-browser) ;;
      *) browser_commands=(firefox firefox-esr) ;;
    esac
    for browser_command in "${browser_commands[@]}"; do
      if browser_path=$(command -v "$browser_command"); then
        export "$browser_variable=$browser_path"
        break
      fi
    done
  fi
done
