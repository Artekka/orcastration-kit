# Helpers shared by deploy.sh (build from source) and install-prebuilt.sh (download). Sourced, never run.

# ask_install_root: ask the human where the Station goes and print the answer on stdout. The question goes to stderr so a
# caller can capture the answer. There is NO default and no suggestion of a drive: the folder is the user's choice (never
# assume C:). It asks only when someone can answer: a terminal on stdin and stderr. With no terminal it returns 1 and the
# caller refuses with the usual "no install root" message. A relative answer is refused (a WSL path starts with /).
# Test seam: OBSERVATORY_PROMPT_NO_TTY_OK=1 reads the answer from stdin even when it is not a terminal.
ask_install_root() {
  if [ "${OBSERVATORY_PROMPT_NO_TTY_OK:-}" != 1 ]; then
    [ -t 0 ] && [ -t 2 ] || return 1
  fi
  local a
  printf 'Where should Orcastration Station be installed?\nGive a folder as a WSL path, on the Windows drive you want (for example /mnt/d/Apps/OrcastrationStation): ' >&2
  IFS= read -r a || return 1
  a="${a#"${a%%[![:space:]]*}"}"; a="${a%"${a##*[![:space:]]}"}"
  [ -n "$a" ] || return 1
  case "$a" in /*) ;; *) echo "that is not an absolute path: $a" >&2; return 1 ;; esac
  printf '%s' "$a"
}
