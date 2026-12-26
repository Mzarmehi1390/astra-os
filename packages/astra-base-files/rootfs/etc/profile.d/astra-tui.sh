# Launch the Astra Control Center on the primary console (tty1) after login.
# ASTRA_NO_TUI=1 keeps a normal login shell. Shells spawned by the Control
# Center itself (direct child or via runuser/su) must not relaunch the TUI.
if [ -t 0 ] && [ -t 1 ] && [ -x /usr/bin/astra-tui ] \
   && [ -z "${ASTRA_NO_TUI:-}" ] && [ -z "${ASTRA_SHELL_SESSION:-}" ] \
   && [ "$(tty 2>/dev/null || true)" = "/dev/tty1" ]; then
  _astra_parent="$(ps -o comm= -p "$PPID" 2>/dev/null | tr -d ' ' || true)"
  case "$_astra_parent" in
    astra-tui|runuser|su) ;;
    *)
      # One-time first-boot setup runs before the Control Center on an
      # installed tty1 login; cancelling leaves the marker for the next login.
      if [ -f /etc/astra/first-boot ] && [ -x /usr/bin/astra-firstboot ]; then
        if [ "$(id -u)" -eq 0 ]; then
          /usr/bin/astra-firstboot || true
        elif command -v sudo >/dev/null 2>&1 && sudo -n /usr/bin/astra-firstboot --check >/dev/null 2>&1; then
          sudo -n /usr/bin/astra-firstboot || true
        fi
      fi
      if [ "$(id -u)" -eq 0 ]; then
        exec /usr/bin/astra-tui
      elif command -v sudo >/dev/null 2>&1 && sudo -n /usr/bin/astra-tui --check >/dev/null 2>&1; then
        exec sudo -n /usr/bin/astra-tui
      else
        exec /usr/bin/astra-tui
      fi
      ;;
  esac
  unset _astra_parent
fi
