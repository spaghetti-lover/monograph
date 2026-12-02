#!/bin/sh
# Monograph installer.
#
#   ./install.sh               build a release and install the plugin and the skin
#   ./install.sh --local       build with config.local.json (your defaults and add-ons)
#   ./install.sh --no-skin     install the plugin only
#   ./install.sh --full        the complete look: Monograph with its add-ons, the
#                              companion plugins in extras/ (bot mascots, bot
#                              panel, model icons, live status, context ring,
#                              image cards, live titles), and the settings
#                              (skin on, tool calls hidden)
#   ./install.sh --uninstall   put back what was there before Monograph
#   ./install.sh --verify      check the installed files against the install
#                              record and this Hermes against the one Monograph
#                              was last checked with; changes nothing, no network
#   ./install.sh --update      fetch this checkout's upstream, fast-forward to it
#                              and install again with the options of the last
#                              install (add --dry-run to only list what is new)
#   ./install.sh --help
#
# Installs into $HERMES_HOME (default ~/.hermes):
#   desktop-plugins/monograph/plugin.js   the plugin (Hermes loads it on its own)
#   skins/monograph.yaml                  the colours-only skin
# and keeps its records in $HERMES_HOME/monograph-install/:
#   original/   each file as it was before the first install (or a note that
#               there was none), which --uninstall puts back
#   installed/  a copy of what was installed last, to tell later edits apart
#   previous/   the version the last update replaced
#   record      the options and the commit of the last install
#
# Safe to run again: a file that would not change is left alone. Without
# --full it never edits Hermes' config; it prints the one command that turns
# the skin on.
set -eu

repo=$(cd "$(dirname "$0")" && pwd)
home=${HERMES_HOME:-$HOME/.hermes}
state="$home/monograph-install"
stamp=$(date +%Y%m%d-%H%M%S)

mode=install
build=release
skin=yes
full=no
dry=no

for arg in "$@"; do
  case "$arg" in
    --uninstall) mode=uninstall ;;
    --verify) mode=verify ;;
    --update) mode=update ;;
    --dry-run) dry=yes ;;
    --local) build=local ;;
    --no-skin) skin=no ;;
    --full) full=yes ;;
    -h | --help)
      awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
      exit 0
      ;;
    *)
      echo "install.sh: unknown option $arg (see --help)" >&2
      exit 64
      ;;
  esac
done

say() { printf '%s\n' "$*"; }
fail() {
  printf 'install.sh: %s\n' "$*" >&2
  exit 1
}

# The files, as "relative path in the Hermes home".
PLUGIN_REL=desktop-plugins/monograph/plugin.js
SKIN_REL=skins/monograph.yaml

# ── Preflight ───────────────────────────────────────────────────────────────
# A Hermes home holds config.yaml once Hermes has run, or the hermes-agent
# checkout of a source install. Anything else is not one, and nothing is
# written into it.
if [ ! -d "$home" ] || { [ ! -f "$home/config.yaml" ] && [ ! -d "$home/hermes-agent" ]; }; then
  fail "no Hermes home at $home (no config.yaml, no hermes-agent). Install Hermes and start it once, or point HERMES_HOME at your Hermes home. Nothing was changed."
fi

# The commit of this checkout, and of the Hermes source next to the home (a
# source install has one). Empty when there is no git or no checkout.
commit_of() { git -C "$1" rev-parse --short=10 HEAD 2> /dev/null || true; }
record_get() { [ -f "$state/record" ] && sed -n "s/^$1=//p" "$state/record" | head -1 || true; }

# Monograph leans on hooks in Hermes' own markup, so "compatible" means: the
# hooks were all found in a given Hermes commit. selectors.lock.json holds the
# commit that was last checked; say whether this Hermes is that one.
compat_note() {
  locked=$(sed -n 's/.*"commit": *"\([0-9a-f]*\)".*/\1/p' "$repo/selectors.lock.json" 2> /dev/null | head -1)
  hermes_repo=${MG_HERMES_REPO:-$home/hermes-agent}
  have=$(commit_of "$hermes_repo")
  if [ -z "$locked" ] || [ -z "$have" ]; then
    say "Hermes:  could not compare versions (no Hermes source checkout, or no selectors.lock.json)."
  elif [ "$locked" = "$have" ]; then
    say "Hermes:  $have, the commit Monograph was last checked with."
  else
    say "Hermes:  $have. Monograph was last checked with $locked; the doctor line says what, if anything, is missing in yours."
  fi
}

# ── Verify ──────────────────────────────────────────────────────────────────
if [ "$mode" = verify ]; then
  if [ ! -d "$state/installed" ]; then
    say "Not installed: no install record at $state."
    exit 1
  fi

  say "Verifying Monograph in $home"
  bad=0
  (cd "$state/installed" && find . -type f | sed 's|^\./||' | sort) > "$state/.verify.$$"
  while IFS= read -r rel; do
    if [ ! -f "$home/$rel" ]; then
      say "  MISSING   $home/$rel"
      bad=$((bad + 1))
    elif ! cmp -s "$home/$rel" "$state/installed/$rel"; then
      say "  CHANGED   $home/$rel  (not the file that was installed)"
      bad=$((bad + 1))
    fi
  done < "$state/.verify.$$"
  total=$(wc -l < "$state/.verify.$$" | tr -d ' ')
  rm -f "$state/.verify.$$"

  if [ "$bad" = 0 ]; then say "Files:   $total installed, all as installed."; else say "Files:   $bad of $total differ from what was installed. Run ./install.sh again to put them back (a changed file is kept in $state/replaced-<date>/)."; fi

  was=$(record_get commit)
  now=$(commit_of "$repo")
  if [ -n "$was" ] && [ -n "$now" ]; then
    if [ "$was" = "$now" ]; then say "Source:  installed from $was, this checkout's commit."; else say "Source:  installed from $was; this checkout is at $now. Run ./install.sh to install it."; fi
    [ "$(record_get dirty)" = yes ] && say "         The install was made with uncommitted changes in the checkout."
  else
    say "Source:  the install record names no commit (installed by an older install.sh, or not from git)."
  fi

  compat_note
  if command -v node > /dev/null 2>&1; then
    set +e
    doctor=$(cd "$repo" && node scripts/doctor.mjs 2>&1)
    code=$?
    set -e
    case $code in
      0 | 1) say "Doctor:  $(printf '%s\n' "$doctor" | head -1)" ;;
      *) say "Doctor:  skipped. $(printf '%s\n' "$doctor" | head -1 | sed 's/^doctor: //')" ;;
    esac
    [ "$code" = 1 ] && bad=$((bad + 1))
  fi

  [ "$bad" = 0 ] || exit 1
  exit 0
fi

# ── Update ──────────────────────────────────────────────────────────────────
# Only ever a fast-forward of a clean checkout: nothing of yours is merged,
# stashed or overwritten. The new commits are listed before they are run.
if [ "$mode" = update ]; then
  command -v git > /dev/null 2>&1 || fail "--update needs git. Nothing was changed."
  git -C "$repo" rev-parse --git-dir > /dev/null 2>&1 || fail "--update needs a git checkout; $repo is not one. Download the new version and run ./install.sh. Nothing was changed."
  [ -z "$(git -C "$repo" status --porcelain 2> /dev/null)" ] || fail "this checkout has uncommitted changes; commit or stash them first. Nothing was changed."
  upstream=$(git -C "$repo" rev-parse --abbrev-ref '@{u}' 2> /dev/null) || fail "this branch has no upstream to update from (git branch --set-upstream-to=origin/main). Nothing was changed."
  git -C "$repo" fetch --quiet || fail "could not fetch $upstream. Nothing was changed."

  behind=$(git -C "$repo" rev-list --count 'HEAD..@{u}')
  ahead=$(git -C "$repo" rev-list --count '@{u}..HEAD')
  if [ "$behind" = 0 ]; then
    say "Up to date with $upstream ($(commit_of "$repo"))."
  else
    say "$behind new on $upstream:"
    git -C "$repo" log --format='  %h %s' 'HEAD..@{u}'
    [ "$ahead" = 0 ] || fail "this checkout also has $ahead commit(s) that $upstream does not, so it cannot fast-forward. Rebase or merge by hand, then run ./install.sh. Nothing was changed."
  fi

  if [ "$dry" = yes ]; then
    say "Dry run: nothing was changed."
    exit 0
  fi

  # The options of the last install; an install made before the record
  # existed is read off what it put in place.
  last=$(record_get build)
  if [ -z "$last" ]; then
    if [ -d "$state/installed/desktop-plugins/bloub-bots" ]; then last=full; else last=release; fi
  fi
  lastskin=$(record_get skin)
  if [ -z "$lastskin" ]; then
    if [ -d "$state/installed" ] && [ ! -f "$state/installed/$SKIN_REL" ]; then lastskin=no; else lastskin=yes; fi
  fi

  if [ "$behind" = 0 ] && [ "$(record_get commit)" = "$(commit_of "$repo")" ] && [ "$(record_get dirty)" != yes ]; then
    say "The installed version is this commit. Nothing to do (./install.sh --verify checks the files)."
    exit 0
  fi

  [ "$behind" = 0 ] || git -C "$repo" merge --ff-only --quiet '@{u}' || fail "could not fast-forward to $upstream. Nothing was installed."

  set --
  case "$last" in full) set -- --full ;; local) set -- --local ;; esac
  [ "$lastskin" = yes ] || set -- "$@" --no-skin
  say "Installing $(commit_of "$repo") with the options of the last install:${*:+ $*}"
  # The installer that was just pulled, not the one that is running.
  exec sh "$repo/install.sh" "$@"
fi

# ── Uninstall ───────────────────────────────────────────────────────────────
if [ "$mode" = uninstall ]; then
  if [ ! -d "$state" ]; then
    say "Nothing to uninstall: no install record at $state. Nothing was changed."
    exit 0
  fi

  say "Uninstalling Monograph from $home"

  # Every file this installer put in place (Monograph, skin, extras).
  rels=$( { [ -d "$state/installed" ] && (cd "$state/installed" && find . -type f | sed 's|^\./||'); printf '%s\n%s\n' "$PLUGIN_REL" "$SKIN_REL"; } | sort -u)
  printf '%s\n' "$rels" | while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    dst="$home/$rel"

    # A file changed by hand since the install is kept, not lost.
    if [ -f "$dst" ] && [ -f "$state/installed/$rel" ] && ! cmp -s "$dst" "$state/installed/$rel"; then
      keep="$home/monograph-uninstalled-$stamp/$rel"
      mkdir -p "$(dirname "$keep")"
      cp -p "$dst" "$keep"
      say "  kept      $keep  (it had been changed since the install)"
    fi

    if [ -f "$state/original/$rel" ]; then
      mkdir -p "$(dirname "$dst")"
      cat "$state/original/$rel" > "$dst"
      say "  restored  $dst  (the file from before Monograph)"
    elif [ -f "$state/original/$rel.absent" ]; then
      if [ -e "$dst" ]; then
        rm -f "$dst"
        say "  removed   $dst"
      else
        say "  absent    $dst  (already gone)"
      fi
    else
      say "  untouched $dst  (Monograph never installed it)"
    fi
  done

  # Folders Monograph made go too, if nothing else has moved in. Deepest
  # first: the list holds each folder before its parent.
  if [ -f "$state/created-dirs" ]; then
    while IFS= read -r rel; do
      [ -n "$rel" ] && rmdir "$home/$rel" 2> /dev/null && say "  removed   $home/$rel/"
    done < "$state/created-dirs"
  fi
  rm -rf "$state"
  say "  removed   $state"

  if grep -Eq '^[[:space:]]*skin:[[:space:]]*["'\'']?monograph["'\'']?[[:space:]]*$' "$home/config.yaml" 2>/dev/null; then
    say ""
    say "Your config still names the monograph skin, which is gone now. To pick another:"
    say "  hermes config set display.skin default"
  fi

  say "Done. A running Hermes drops the plugin within a few seconds."
  exit 0
fi

# ── Install: build ──────────────────────────────────────────────────────────
command -v node > /dev/null 2>&1 || fail "node is not installed. It builds the plugin; install Node 18 or later and run again. Nothing was changed."
node -e 'process.exit(Number(process.versions.node.split(".")[0]) >= 18 ? 0 : 1)' ||
  fail "node $(node --version) is too old; Node 18 or later builds the plugin. Nothing was changed."

[ -f "$repo/build.mjs" ] && [ -d "$repo/src" ] && [ -f "$repo/skin/monograph.yaml" ] ||
  fail "this does not look like a Monograph checkout: $repo (no build.mjs, src/ or skin/). Nothing was changed."

# Build from a copy of the sources, so this checkout's own dist/ is neither
# read nor replaced.
stage=$(mktemp -d "${TMPDIR:-/tmp}/monograph-build.XXXXXX")
trap 'rm -rf "$stage"' EXIT
trap 'exit 130' INT TERM

cp -R "$repo/build.mjs" "$repo/package.json" "$repo/src" "$repo/skin" "$stage/"
mkdir -p "$stage/scripts"
cp "$repo/scripts/doctor.mjs" "$stage/scripts/"
cp "$repo/selectors.json" "$stage/"

if [ "$full" = yes ]; then
  # The add-ons that style the companion plugins.
  printf '{ "addons": ["bots", "owner-rows"] }\n' > "$stage/config.local.json"
  flag=""
  build=full
elif [ "$build" = local ]; then
  [ -f "$repo/config.local.json" ] || fail "--local needs config.local.json in $repo. Nothing was changed."
  cp "$repo/config.local.json" "$stage/"
  flag=""
else
  flag="--release"
fi

# HERMES_HOME points into the stage: build.mjs installs only when asked to,
# and this keeps even a mistake away from the real home.
if ! out=$(cd "$stage" && HERMES_HOME="$stage/no-install" node build.mjs $flag 2>&1); then
  printf '%s\n' "$out" >&2
  fail "the build failed (above). Nothing was changed."
fi

node --check "$stage/dist/plugin.js" 2> /dev/null || fail "the built plugin does not parse. Nothing was changed."
say "Built $(printf '%s\n' "$out" | sed -n '1s/^built dist\/plugin.js *//p')  ($build build)"

# ── Install: copy ───────────────────────────────────────────────────────────
say "Installing into $home"
mkdir -p "$state/original" "$state/installed"

install_file() {
  src=$1
  rel=$2
  dst="$home/$rel"

  if [ -f "$dst" ] && cmp -s "$src" "$dst"; then
    # Already the same file. If it was put there some other way (build.mjs
    # --install), it still counts as what was there before Monograph.
    if [ ! -e "$state/original/$rel" ] && [ ! -e "$state/original/$rel.absent" ]; then
      mkdir -p "$(dirname "$state/original/$rel")"
      cp -p "$dst" "$state/original/$rel"
    fi

    say "  unchanged $dst"
  else
    if [ -e "$dst" ]; then
      if [ ! -e "$state/original/$rel" ] && [ ! -e "$state/original/$rel.absent" ]; then
        # First install over a file that is not ours: it is what --uninstall
        # puts back.
        mkdir -p "$(dirname "$state/original/$rel")"
        cp -p "$dst" "$state/original/$rel"
        how="replaced  $dst  (the old file is kept in $state/original/)"
      elif [ -f "$state/installed/$rel" ] && cmp -s "$dst" "$state/installed/$rel"; then
        mkdir -p "$(dirname "$state/previous/$rel")"
        cp -p "$dst" "$state/previous/$rel"
        how="updated   $dst  (the version it replaced is in $state/previous/)"
      else
        keep="$state/replaced-$stamp/$rel"
        mkdir -p "$(dirname "$keep")"
        cp -p "$dst" "$keep"
        how="replaced  $dst  (it had been changed since the last install; kept in $state/replaced-$stamp/)"
      fi
    else
      if [ ! -e "$state/original/$rel" ] && [ ! -e "$state/original/$rel.absent" ]; then
        mkdir -p "$(dirname "$state/original/$rel")"
        : > "$state/original/$rel.absent"
      fi

      how="created   $dst"
    fi

    # Folders made here are noted, so that --uninstall can take them away.
    dir=$(dirname "$dst")
    while [ ! -d "$dir" ] && [ "$dir" != "$home" ]; do
      printf '%s\n' "${dir#"$home"/}" >> "$state/created-dirs"
      dir=$(dirname "$dir")
    done

    # Truncate and write rather than replace: Hermes' hot reload watches the
    # file itself.
    mkdir -p "$(dirname "$dst")"
    cat "$src" > "$dst"
    # A short write (full disk, a file swapped mid-copy) must not pass for an install.
    cmp -s "$src" "$dst" || fail "$dst is not the file that was built: the copy failed. Run ./install.sh again."
    say "  $how"
  fi

  mkdir -p "$(dirname "$state/installed/$rel")"
  cp "$src" "$state/installed/$rel"
}

install_file "$stage/dist/plugin.js" "$PLUGIN_REL"

if [ "$skin" = yes ]; then
  install_file "$stage/skin/monograph.yaml" "$SKIN_REL"
fi

if [ "$full" = yes ]; then
  [ -d "$repo/extras" ] || fail "--full needs extras/ in $repo."
  (cd "$repo/extras" && find . -type f | sed 's|^\./||' | sort) > "$stage/extras.list"
  while IFS= read -r rel; do
    install_file "$repo/extras/$rel" "$rel"
  done < "$stage/extras.list"

  say ""
  say "Settings"
  if command -v hermes > /dev/null 2>&1; then
    for py in live-status session-model-icons live-retitle; do
      if hermes plugins enable "$py" > /dev/null 2>&1; then say "  enabled   plugin $py"; else say "  could not enable plugin $py: run  hermes plugins enable $py"; fi
    done
    hermes config set display.skin monograph > /dev/null 2>&1 && say "  set       display.skin monograph"
    hermes config set display.tool_progress false > /dev/null 2>&1 && say "  set       display.tool_progress false  (tool calls hidden)"
    say "  Restart Hermes once so the Python plugins load."
  else
    say "  hermes is not on PATH. Run these yourself, then restart Hermes:"
    say "    hermes plugins enable live-status && hermes plugins enable session-model-icons && hermes plugins enable live-retitle"
    say "    hermes config set display.skin monograph && hermes config set display.tool_progress false"
  fi
fi

# What was installed, for --verify and --update.
src_commit=$(commit_of "$repo")
src_dirty=no
[ -n "$src_commit" ] && [ -n "$(git -C "$repo" status --porcelain 2> /dev/null)" ] && src_dirty=yes
printf 'build=%s\nskin=%s\ncommit=%s\ndirty=%s\ndate=%s\n' "$build" "$skin" "$src_commit" "$src_dirty" "$stamp" > "$state/record"
if [ "$src_dirty" = yes ]; then
  say ""
  say "Note: this checkout has uncommitted changes, and they were installed (commit $src_commit plus your edits)."
fi

# ── Doctor ──────────────────────────────────────────────────────────────────
# Which hooks the stylesheet leans on are still in this Hermes. Needs Hermes'
# desktop source (a source install has it); without it the check is skipped.
say ""
compat_note
set +e
doctor=$(cd "$stage" && node scripts/doctor.mjs 2>&1)
code=$?
set -e

case $code in
  0) say "Doctor: $(printf '%s\n' "$doctor" | head -1)" ;;
  1)
    say "Doctor: $(printf '%s\n' "$doctor" | head -1)"
    printf '%s\n' "$doctor" | sed -n '2,$p' | grep MISSING | sed 's/^ */  /'
    say "  Monograph is installed. The parts that lean on a missing hook keep Hermes' own look until Monograph catches up with this Hermes."
    ;;
  *) say "Doctor: skipped. $(printf '%s\n' "$doctor" | head -1 | sed 's/^doctor: //')" ;;
esac

# ── Next ────────────────────────────────────────────────────────────────────
say ""
say "Done. A running Hermes picks the plugin up within a few seconds; otherwise at its next start."

if [ "$skin" = yes ] && ! grep -Eq '^[[:space:]]*skin:[[:space:]]*["'\'']?monograph["'\'']?[[:space:]]*$' "$home/config.yaml" 2> /dev/null; then
  say "Turn the colours on:   hermes config set display.skin monograph"
fi

say "Check it later:        $repo/install.sh --verify"
say "Undo:                  $repo/install.sh --uninstall"
