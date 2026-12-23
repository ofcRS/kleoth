# Sourced by make-app-demos.sh and smoke-test.sh: a bundle id of its own for each run's KleothDemo.app.
#
# The id names the copy's defaults, saved state, caches and privacy grants. With one id for every run, the first to
# end deleted them under the others. The id ends with the script's process number, so what a killed run left behind
# can be told from a run that is still going.

DEMO_ID="dev.kleoth.demo.$$"

demo_traces() { # <id or pattern>: everything macOS and the app keep under it
  local caches; caches="$(getconf DARWIN_USER_CACHE_DIR)"
  find "$HOME/Library/Preferences" "$HOME/Library/Saved Application State" "$HOME/Library/Caches" \
       "$HOME/Library/HTTPStorages" "$caches" "$(getconf DARWIN_USER_TEMP_DIR)" \
       -maxdepth 1 \( -name "$1" -o -name "$1.plist" -o -name "$1.savedState" -o -name "$1.search" \) 2>/dev/null || true
}

forget_demo_identity() { # <id>
  tccutil reset All "$1" >/dev/null 2>&1 || true
  defaults delete "$1" >/dev/null 2>&1 || true
  demo_traces "$1" | while IFS= read -r trace; do rm -rf "$trace"; done
}

# What killed runs left. A number in use again is left for a later run.
forget_dead_demo_runs() {
  local id
  demo_traces 'dev.kleoth.demo.[0-9]*' | sed -E 's#.*/(dev\.kleoth\.demo\.[0-9]+).*#\1#' | sort -u | while IFS= read -r id; do
    kill -0 "${id##*.}" 2>/dev/null || forget_demo_identity "$id"
  done
}
